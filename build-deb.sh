#!/usr/bin/env bash
# =============================================================================
#  build-deb.sh - Compile SDL3 et produit des paquets .deb arm64
#
#  Cible principale : Orange Pi 6 Plus (SoC CIX P1 / CD8180, Cortex-A720 +
#  Cortex-A520, Armv9.2-A, NEON + SVE2 128 bits), Ubuntu 26.04 LTS aarch64.
#
#  Paquets produits (mêmes noms que ceux d'Ubuntu, version supérieure,
#  donc installés comme une mise à jour de la bibliothèque de la distribution) :
#    libsdl3-0     bibliothèque partagée        /usr/lib/aarch64-linux-gnu/libSDL3.so.0*
#    libsdl3-dev   en-têtes, CMake, pkg-config, libSDL3_test.a
#    libsdl3-tests (option --with-tests) tests installés (installed-tests)
#
#  Usage rapide, sur la carte :
#    ./build-scripts/build-deb.sh --install-deps      # une seule fois
#    ./build-scripts/build-deb.sh
#    sudo apt install ./dist/libsdl3-0_*.deb ./dist/libsdl3-dev_*.deb
#
#  Compilation croisée (machine x86_64) :
#    ./build-scripts/build-deb.sh --toolchain /chemin/toolchain-aarch64.cmake
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR=""
OUT_DIR=""
JOBS="$(nproc 2>/dev/null || echo 4)"
TOOLCHAIN=""
TUNE="cortex-a720"
WITH_TESTS=0
RUN_CHECKS=0
INSTALL_DEPS=0
REVISION="1"
WERROR=0
STRICT=0
MAINTAINER="${DEBFULLNAME:-${USER:-builder}} <${DEBEMAIL:-${USER:-builder}@localhost}>"

DEB_ARCH="arm64"
TRIPLET="aarch64-linux-gnu"

# Paquets -dev nécessaires sur Ubuntu 26.04 pour activer tous les backends Linux
BUILD_DEPS=(
    build-essential cmake ninja-build pkg-config dpkg-dev file
    libasound2-dev libpulse-dev libpipewire-0.3-dev libjack-jackd2-dev libsndio-dev
    libx11-dev libxext-dev libxrandr-dev libxcursor-dev libxfixes-dev libxi-dev
    libxss-dev libxtst-dev libxkbcommon-dev
    libwayland-dev wayland-protocols libdecor-0-dev
    libegl-dev libgles-dev libgl-dev libvulkan-dev libdrm-dev libgbm-dev
    libudev-dev libdbus-1-dev libibus-1.0-dev libusb-1.0-0-dev liburing-dev
    libfribidi-dev libthai-dev
)

# Bibliothèques chargées à l'exécution par dlopen() (invisibles pour
# dpkg-shlibdeps) : déclarées en Recommends, comme le fait Debian/Ubuntu.
RUNTIME_RECOMMENDS=(
    libasound2t64 libpulse0 libpipewire-0.3-0t64
    libwayland-client0 libwayland-cursor0 libwayland-egl1 libdecor-0-0 libxkbcommon0
    libx11-6 libxext6 libxcursor1 libxi6 libxfixes3 libxrandr2 libxss1 libxtst6
    libdrm2 libgbm1 libegl1 libgles2 libvulkan1
    libudev1 libdbus-1-3 libusb-1.0-0 liburing2 libibus-1.0-5 libfribidi0 libthai0
)

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[attention]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[erreur]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<EOF
Usage : $(basename "$0") [options]

  -s, --src DIR          sources SDL (défaut : ${SRC_DIR})
  -b, --build DIR        répertoire de build (défaut : <src>/build-deb)
  -o, --out DIR          répertoire des .deb (défaut : <src>/dist)
  -j, --jobs N           compilation parallèle (défaut : ${JOBS})
  -t, --toolchain FILE   fichier toolchain CMake (compilation croisée aarch64)
      --tune T           generic | cortex-a720 | native   (défaut : ${TUNE})
                           generic     : ISA Ubuntu arm64 de base (armv8-a)
                           cortex-a720 : ISA de base + ordonnancement A720 (-mtune)
                           native      : -mcpu=native (binaire lié au CPU de build)
      --with-tests       construit et empaquette libsdl3-tests
      --check            lance testautomation après compilation (implique --with-tests)
      --werror           avertissements du compilateur = erreurs
      --strict           échoue si un backend attendu (X11, Wayland, KMSDRM,
                         ALSA, PipeWire, PulseAudio, Vulkan, GLES) est absent
      --revision N       révision Debian (défaut : ${REVISION})
      --install-deps     installe les dépendances de compilation (sudo apt-get)
  -h, --help             cette aide

Variables : DEBFULLNAME, DEBEMAIL (champ Maintainer)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -s|--src)        SRC_DIR="$(cd -- "$2" && pwd)"; shift 2 ;;
        -b|--build)      BUILD_DIR="$2"; shift 2 ;;
        -o|--out)        OUT_DIR="$2"; shift 2 ;;
        -j|--jobs)       JOBS="$2"; shift 2 ;;
        -t|--toolchain)  TOOLCHAIN="$(readlink -f -- "$2")"; shift 2 ;;
        --tune)          TUNE="$2"; shift 2 ;;
        --with-tests)    WITH_TESTS=1; shift ;;
        --check)         RUN_CHECKS=1; WITH_TESTS=1; shift ;;
        --werror)        WERROR=1; shift ;;
        --strict)        STRICT=1; shift ;;
        --revision)      REVISION="$2"; shift 2 ;;
        --install-deps)  INSTALL_DEPS=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *)               usage >&2; die "option inconnue : $1" ;;
    esac
done

BUILD_DIR="${BUILD_DIR:-${SRC_DIR}/build-deb}"
OUT_DIR="${OUT_DIR:-${SRC_DIR}/dist}"
[[ -f "${SRC_DIR}/include/SDL3/SDL_version.h" ]] || die "sources SDL3 introuvables dans ${SRC_DIR}"
[[ "${JOBS}" =~ ^[0-9]+$ ]] || die "--jobs attend un nombre"
[[ "${REVISION}" =~ ^[0-9A-Za-z.+~]+$ ]] || die "--revision invalide"

# --------------------------------------------------------------------------
# Dépendances
# --------------------------------------------------------------------------
if [[ ${INSTALL_DEPS} -eq 1 ]]; then
    log "Installation des dépendances de compilation"
    SUDO=""; [[ $(id -u) -ne 0 ]] && SUDO="sudo"
    ${SUDO} apt-get update
    ${SUDO} apt-get install -y --no-install-recommends "${BUILD_DEPS[@]}"
fi

for tool in cmake dpkg-deb readelf; do
    command -v "${tool}" >/dev/null || die "outil manquant : ${tool} (lancez avec --install-deps)"
done

CROSS=0
if [[ -n "${TOOLCHAIN}" ]]; then
    [[ -f "${TOOLCHAIN}" ]] || die "toolchain introuvable : ${TOOLCHAIN}"
    CROSS=1
else
    HOST_ARCH="$(dpkg --print-architecture)"
    [[ "${HOST_ARCH}" == "${DEB_ARCH}" ]] || \
        die "machine ${HOST_ARCH} : compilez sur la carte arm64 ou passez --toolchain"
    if command -v dpkg-query >/dev/null; then
        missing=()
        for p in "${BUILD_DEPS[@]}"; do
            dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "ok installed" || missing+=("$p")
        done
        if [[ ${#missing[@]} -gt 0 ]]; then
            warn "paquets de développement absents : ${missing[*]}"
            warn "  -> les backends correspondants seront désactivés (relancez avec --install-deps)"
        fi
    fi
fi

GENERATOR="Unix Makefiles"
command -v ninja >/dev/null && GENERATOR="Ninja"

# --------------------------------------------------------------------------
# Version : x.y.z~gitAAAAMMJJ.<hash>-<rev>opi6 (> 3.4.2+ds-1ubuntu1 d'Ubuntu,
# < x.y.z final : une version officielle ultérieure la remplacera proprement)
# --------------------------------------------------------------------------
ver_field() { sed -n "s/^#define SDL_$1_VERSION[[:space:]]*\([0-9]*\).*/\1/p" "${SRC_DIR}/include/SDL3/SDL_version.h"; }
UPSTREAM="$(ver_field MAJOR).$(ver_field MINOR).$(ver_field MICRO)"
[[ "${UPSTREAM}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version SDL illisible (${UPSTREAM})"
GIT_SUFFIX=""
if git -C "${SRC_DIR}" rev-parse --git-dir >/dev/null 2>&1; then
    GIT_DATE="$(git -C "${SRC_DIR}" log -1 --format=%cd --date=format:%Y%m%d)"
    GIT_HASH="$(git -C "${SRC_DIR}" rev-parse --short=9 HEAD)"
    GIT_SUFFIX="~git${GIT_DATE}.${GIT_HASH}"
    git -C "${SRC_DIR}" diff --quiet HEAD -- 2>/dev/null || GIT_SUFFIX="${GIT_SUFFIX}.mod"
fi
DEB_VERSION="${UPSTREAM}${GIT_SUFFIX}-${REVISION}opi6"
log "SDL ${UPSTREAM} -> paquets version ${DEB_VERSION} (${DEB_ARCH})"

# --------------------------------------------------------------------------
# Drapeaux de compilation (durcissement Ubuntu via dpkg-buildflags si dispo)
# --------------------------------------------------------------------------
CFLAGS_BASE="-O2 -g"
LDFLAGS_BASE=""
if command -v dpkg-buildflags >/dev/null; then
    CFLAGS_BASE="$(DEB_HOST_ARCH=${DEB_ARCH} DEB_BUILD_MAINT_OPTIONS=hardening=+all dpkg-buildflags --get CFLAGS)"
    CPPFLAGS_BASE="$(DEB_HOST_ARCH=${DEB_ARCH} DEB_BUILD_MAINT_OPTIONS=hardening=+all dpkg-buildflags --get CPPFLAGS)"
    LDFLAGS_BASE="$(DEB_HOST_ARCH=${DEB_ARCH} DEB_BUILD_MAINT_OPTIONS=hardening=+all dpkg-buildflags --get LDFLAGS)"
    CFLAGS_BASE="${CFLAGS_BASE} ${CPPFLAGS_BASE}"
fi
# Les chemins de build ne doivent pas fuiter dans les binaires (reproductibilité)
CFLAGS_BASE="$(sed -E 's/-f(file|debug)-prefix-map=[^ ]+//g' <<<"${CFLAGS_BASE}") -ffile-prefix-map=${SRC_DIR}=."
case "${TUNE}" in
    generic)     TUNE_FLAGS="" ;;
    # -mtune n'ajoute aucune instruction : le paquet reste exécutable sur tout
    # arm64. NEON/SVE2 sont choisis à l'exécution par SDL (SDL_HasSVE2()).
    cortex-a720) TUNE_FLAGS="-mtune=cortex-a720" ;;
    native)      [[ ${CROSS} -eq 0 ]] || die "--tune native impossible en compilation croisée"
                 TUNE_FLAGS="-mcpu=native" ;;
    *)           die "--tune : generic, cortex-a720 ou native" ;;
esac
CFLAGS_ALL="${CFLAGS_BASE} ${TUNE_FLAGS}"

# --------------------------------------------------------------------------
# Configuration et compilation
# --------------------------------------------------------------------------
CMAKE_ARGS=(
    -S "${SRC_DIR}" -B "${BUILD_DIR}" -G "${GENERATOR}"
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_C_FLAGS_RELEASE="-DNDEBUG"
    -DCMAKE_CXX_FLAGS_RELEASE="-DNDEBUG"
    -DCMAKE_INSTALL_PREFIX=/usr
    -DCMAKE_INSTALL_LIBDIR="lib/${TRIPLET}"
    -DCMAKE_INSTALL_LIBEXECDIR="libexec"
    -DSDL_SHARED=ON
    -DSDL_STATIC=OFF
    -DSDL_TEST_LIBRARY=ON
    -DSDL_TESTS="$([[ ${WITH_TESTS} -eq 1 ]] && echo ON || echo OFF)"
    -DSDL_INSTALL_TESTS="$([[ ${WITH_TESTS} -eq 1 ]] && echo ON || echo OFF)"
    -DSDL_DEPS_SHARED=ON
    -DSDL_RPATH=OFF
    -DSDL_WERROR="$([[ ${WERROR} -eq 1 ]] && echo ON || echo OFF)"
    -DSDL_VENDOR_INFO="opi6 ${DEB_VERSION}"
)
[[ ${CROSS} -eq 1 ]] && CMAKE_ARGS+=(-DCMAKE_TOOLCHAIN_FILE="${TOOLCHAIN}")

log "Configuration CMake (${GENERATOR}, tune=${TUNE})"
rm -rf "${BUILD_DIR}"
# Drapeaux transmis par l'environnement : CMake les combine avec ceux d'un
# éventuel fichier toolchain (CMAKE_<LANG>_FLAGS_INIT) au lieu de les écraser.
CFLAGS="${CFLAGS_ALL}" CXXFLAGS="${CFLAGS_ALL}" LDFLAGS="${LDFLAGS_BASE}" \
    cmake "${CMAKE_ARGS[@]}" | sed -n '/Enabled backends/,/^-- *$/p'

BUILD_CONFIG="$(find "${BUILD_DIR}" -path '*build_config/SDL_build_config.h' | head -n1)"
[[ -f "${BUILD_CONFIG}" ]] || die "SDL_build_config.h généré introuvable"
check_backend() {  # $1 = macro, $2 = libellé, $3 = paquet -dev
    if ! grep -q "^#define $1 1" "${BUILD_CONFIG}"; then
        if [[ ${STRICT} -eq 1 ]]; then die "backend $2 absent (installez $3)"; fi
        warn "backend $2 absent (installez $3)"
    fi
}
check_backend SDL_VIDEO_DRIVER_X11      X11        libx11-dev
check_backend SDL_VIDEO_DRIVER_WAYLAND  Wayland    libwayland-dev
check_backend SDL_VIDEO_DRIVER_KMSDRM   KMSDRM     "libdrm-dev libgbm-dev"
check_backend SDL_AUDIO_DRIVER_ALSA     ALSA       libasound2-dev
check_backend SDL_AUDIO_DRIVER_PIPEWIRE PipeWire   libpipewire-0.3-dev
check_backend SDL_AUDIO_DRIVER_PULSEAUDIO PulseAudio libpulse-dev
check_backend SDL_VIDEO_VULKAN          Vulkan     libvulkan-dev
check_backend SDL_VIDEO_OPENGL_ES2      "OpenGL ES 2" libgles-dev
grep -q "SDL_DISABLE_SVE2 1" "${BUILD_CONFIG}" && warn "SVE2 désactivé : compilateur sans <arm_sve.h> ?"
grep -q "SDL_DISABLE_NEON 1" "${BUILD_CONFIG}" && warn "NEON désactivé !"

log "Compilation (${JOBS} tâches)"
cmake --build "${BUILD_DIR}" --parallel "${JOBS}"

if [[ ${RUN_CHECKS} -eq 1 ]]; then
    log "testautomation (pilotes vidéo/audio factices)"
    RUNNER=()
    [[ ${CROSS} -eq 1 ]] && RUNNER=(qemu-aarch64 -cpu neoverse-n2)
    ( cd "${BUILD_DIR}/test" &&
      SDL_VIDEO_DRIVER=dummy SDL_AUDIO_DRIVER=dummy LD_LIBRARY_PATH="${BUILD_DIR}" \
      "${RUNNER[@]}" ./testautomation >"${BUILD_DIR}/testautomation.log" 2>&1 ) \
      && log "testautomation : OK" \
      || warn "testautomation : échecs, voir ${BUILD_DIR}/testautomation.log"
fi

# --------------------------------------------------------------------------
# Installation dans un répertoire temporaire, puis découpage en paquets
# --------------------------------------------------------------------------
STAGE="${BUILD_DIR}/stage"
PKGROOT="${BUILD_DIR}/pkg"
rm -rf "${STAGE}" "${PKGROOT}"
log "Installation dans ${STAGE}"
DESTDIR="${STAGE}" cmake --install "${BUILD_DIR}" --strip >/dev/null

LIBDIR="usr/lib/${TRIPLET}"
SONAME_FILE="$(cd "${STAGE}/${LIBDIR}" && ls libSDL3.so.0.* | head -n1)"
[[ -n "${SONAME_FILE}" ]] || die "libSDL3.so.0.* absent de l'installation"
SONAME="$(readelf -d "${STAGE}/${LIBDIR}/${SONAME_FILE}" | sed -n 's/.*(SONAME).*\[\(.*\)\]/\1/p')"
[[ "${SONAME}" == "libSDL3.so.0" ]] || die "SONAME inattendu : ${SONAME}"
readelf -h "${STAGE}/${LIBDIR}/${SONAME_FILE}" | grep -q "AArch64" || die "la bibliothèque n'est pas AArch64"

move() {  # move <paquet> <chemin relatif ou motif glob>
    local pkg="$1" pat="$2" f
    shopt -s nullglob
    for f in "${STAGE}"/${pat}; do
        local rel="${f#"${STAGE}"/}"
        mkdir -p "${PKGROOT}/${pkg}/$(dirname "${rel}")"
        mv "${f}" "${PKGROOT}/${pkg}/${rel}"
    done
    shopt -u nullglob
}

move libsdl3-0   "${LIBDIR}/libSDL3.so.0*"
move libsdl3-dev "${LIBDIR}/libSDL3.so"
move libsdl3-dev "${LIBDIR}/libSDL3_test.a"
move libsdl3-dev "${LIBDIR}/cmake"
move libsdl3-dev "${LIBDIR}/pkgconfig"
move libsdl3-dev "usr/include"
if [[ ${WITH_TESTS} -eq 1 ]]; then
    move libsdl3-tests "usr/libexec/installed-tests"
    move libsdl3-tests "usr/share/installed-tests"
fi
rm -rf "${STAGE}/usr/share/licenses"   # remplacé par /usr/share/doc/<pkg>/copyright
leftover="$(find "${STAGE}" -type f -o -type l)"
[[ -z "${leftover}" ]] || die "fichiers installés non affectés à un paquet :
${leftover}"

# --------------------------------------------------------------------------
# Dépendances binaires
# --------------------------------------------------------------------------
LIB_PATH="${PKGROOT}/libsdl3-0/${LIBDIR}/${SONAME_FILE}"
DEPENDS=""
if [[ ${CROSS} -eq 0 ]] && command -v dpkg-shlibdeps >/dev/null; then
    tmpd="$(mktemp -d)"; mkdir -p "${tmpd}/debian"
    : > "${tmpd}/debian/control"
    DEPENDS="$(cd "${tmpd}" && dpkg-shlibdeps -O "${LIB_PATH}" 2>/dev/null | sed -n 's/^shlibs:Depends=//p')" || true
    rm -rf "${tmpd}"
fi
if [[ -z "${DEPENDS}" ]]; then
    # Repli (compilation croisée) : version glibc minimale lue dans les symboles
    GLIBC_MIN="$(readelf --dyn-syms -W "${LIB_PATH}" | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -n1)"
    DEPENDS="libc6 (>= ${GLIBC_MIN:-2.17})"
fi
RECOMMENDS="$(IFS=,; echo "${RUNTIME_RECOMMENDS[*]}" | sed 's/,/, /g')"
if [[ ${CROSS} -eq 0 ]] && command -v apt-cache >/dev/null; then
    # sur la carte : ne garder que les paquets connus d'apt
    kept=()
    for p in "${RUNTIME_RECOMMENDS[@]}"; do
        apt-cache show "$p" >/dev/null 2>&1 && kept+=("$p")
    done
    RECOMMENDS="$(IFS=,; echo "${kept[*]}" | sed 's/,/, /g')"
fi

# --------------------------------------------------------------------------
# Métadonnées Debian
# --------------------------------------------------------------------------
DATE_R="$(LC_ALL=C date -R)"
write_doc() {  # write_doc <paquet>
    local d="${PKGROOT}/$1/usr/share/doc/$1"
    mkdir -p "${d}"
    {
        echo "Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/"
        echo "Upstream-Name: SDL3"
        echo "Source: https://github.com/libsdl-org/SDL"
        echo
        echo "Files: *"
        echo "Copyright: 1997-2026 Sam Lantinga <slouken@libsdl.org>"
        echo "License: Zlib"
        sed 's/^$/./; s/^/ /' "${SRC_DIR}/LICENSE.txt"
    } > "${d}/copyright"
    {
        echo "libsdl3 (${DEB_VERSION}) unstable; urgency=medium"
        echo
        echo "  * Build locale pour Orange Pi 6 Plus (CIX P1 / CD8180), Ubuntu 26.04 arm64."
        echo "  * Correctif SVE2 : mélange alpha vers RGB565 exact (division par 255,"
        echo "    pixels alpha=0 inchangés, alpha=255 copiés à l'identique)."
        echo "  * SVE2 : arrondi au plus proche pour l'alpha de surface RGB565."
        echo "  * Blit 8888->8888 : NEON préféré à SVE2 quand le vecteur SVE fait"
        echo "    128 bits (Cortex-A720/A520), comme pour le blit avec alpha."
        echo
        echo " -- ${MAINTAINER}  ${DATE_R}"
    } | gzip -9n > "${d}/changelog.Debian.gz"
}

write_control() {  # write_control <paquet> <section> <multi-arch> <depends> <champs supplémentaires> <description>
    local pkg="$1" section="$2" ma="$3" deps="$4" extra="$5" desc="$6"
    local root="${PKGROOT}/${pkg}"
    mkdir -p "${root}/DEBIAN"
    local size; size="$(du -sk --exclude=DEBIAN "${root}" | cut -f1)"
    {
        echo "Package: ${pkg}"
        echo "Source: libsdl3"
        echo "Version: ${DEB_VERSION}"
        echo "Architecture: ${DEB_ARCH}"
        echo "Multi-Arch: ${ma}"
        echo "Maintainer: ${MAINTAINER}"
        echo "Installed-Size: ${size}"
        [[ -n "${deps}" ]] && echo "Depends: ${deps}"
        [[ -n "${extra}" ]] && printf '%s\n' "${extra}"
        echo "Section: ${section}"
        echo "Priority: optional"
        echo "Homepage: https://www.libsdl.org/"
        printf 'Description: %s\n' "${desc}"
    } > "${root}/DEBIAN/control"
    (cd "${root}" && find . -path ./DEBIAN -prune -o -type f -printf '%P\0' \
        | sort -z | xargs -0 -r md5sum) > "${root}/DEBIAN/md5sums"
}

write_doc libsdl3-0
write_control libsdl3-0 libs same "${DEPENDS}" "Recommends: ${RECOMMENDS}" \
"Simple DirectMedia Layer, version 3 (Orange Pi 6 Plus)
 SDL est une bibliothèque multiplateforme pour le multimédia, les jeux et
 les émulateurs (vidéo X11/Wayland/KMSDRM, audio PipeWire/PulseAudio/ALSA,
 Vulkan, OpenGL ES, manettes).
 .
 Construction ${UPSTREAM} (instantané de développement) optimisée pour le
 SoC CIX P1 (Cortex-A720/A520, NEON + SVE2), avec correctifs des blitters
 SVE2. Les pilotes sont chargés à l'exécution (dlopen)."
printf 'libSDL3 0 libsdl3-0 (>= %s~)\n' "${UPSTREAM}" > "${PKGROOT}/libsdl3-0/DEBIAN/shlibs"
echo "activate-noawait ldconfig" > "${PKGROOT}/libsdl3-0/DEBIAN/triggers"

write_doc libsdl3-dev
write_control libsdl3-dev libdevel same "libsdl3-0 (= ${DEB_VERSION})" "" \
"Simple DirectMedia Layer, version 3 - fichiers de développement
 En-têtes, fichiers CMake (find_package(SDL3)) et pkg-config (sdl3.pc),
 lien de développement libSDL3.so et bibliothèque statique SDL3_test."

if [[ ${WITH_TESTS} -eq 1 ]]; then
    write_doc libsdl3-tests
    write_control libsdl3-tests misc foreign "libsdl3-0 (= ${DEB_VERSION})" "" \
"Simple DirectMedia Layer, version 3 - tests automatiques et manuels
 Programmes de test SDL installés (format installed-tests), dont
 testautomation."
fi

# --------------------------------------------------------------------------
# Construction des .deb
# --------------------------------------------------------------------------
mkdir -p "${OUT_DIR}"
DEB_FILES=()
for pkg_dir in "${PKGROOT}"/*/; do
    pkg="$(basename "${pkg_dir}")"
    find "${pkg_dir}" -type d -exec chmod 0755 {} +
    find "${pkg_dir}" -type f ! -path '*/DEBIAN/*' -exec chmod go-w {} +
    chmod 0644 "${pkg_dir}"/DEBIAN/*
    deb="${OUT_DIR}/${pkg}_${DEB_VERSION}_${DEB_ARCH}.deb"
    dpkg-deb --root-owner-group -Zxz --build "${pkg_dir}" "${deb}" >/dev/null
    DEB_FILES+=("${deb}")
    log "créé : ${deb} ($(du -h "${deb}" | cut -f1))"
done

cat <<EOF

Paquets prêts dans ${OUT_DIR}.

Installation (remplace libsdl3-0/libsdl3-dev d'Ubuntu, version inférieure) :
  sudo apt install $(printf '%s ' "${DEB_FILES[@]}")
Empêcher apt de revenir à la version d'Ubuntu :
  sudo apt-mark hold $(printf '%s ' "${DEB_FILES[@]##*/}" | sed 's/_[^ ]*//g')
Revenir à la version d'Ubuntu :
  sudo apt-mark unhold libsdl3-0 libsdl3-dev
  sudo apt install --allow-downgrades libsdl3-0/resolute libsdl3-dev/resolute
Vérifier :
  pkg-config --modversion sdl3
EOF
