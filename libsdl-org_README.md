Je clone le dépôt, j'analyse sa structure et je lance une première compilation aarch64 pour repérer les problèmes.

Le fork est identique à l'amont libsdl-org/SDL (commit d'hier, aucune divergence). Je monte la toolchain aarch64.

Je tente d'ajouter l'architecture arm64 (ports.ubuntu.com) pour avoir les vraies dépendances de dev aarch64.

Pendant ce temps, je regarde comment le CMake de SDL résout les bibliothèques chargées dynamiquement (pour savoir quoi mettre dans le sysroot).

Je construis la toolchain CMake : GCC 14 aarch64, en-têtes partagés en `-idirafter`, bibliothèques résolues par nom (SDL les charge toutes par `dlopen`, seul le SONAME compte au build).

All backends are detected (X11, Wayland, KMSDRM, ALSA, PipeWire, PulseAudio, Vulkan, NEON, SVE2). Full build with `-Werror`:

Two points to examine: the `Main`/`iconv` failures (probably the qemu environment), and especially **"CPU cache line size: 32"**, which is wrong for any ARMv8/v9 core (Cortex-A720/A520 \= 64 bytes).

SVE2 gives identical results at 128/256/512/2048 bits (good sign for the predicated tails). Now let me characterize the gaps against C, per format/mode and in units of the color channel:

My comparator was also counting the padding byte of X8888 formats (unused value). I exclude it properly and look at the real color/alpha differences:

The C result at 0.00 error is impossible (quantization alone gives errors), so my test is wrong somewhere. Let me check:

Next, I update the accuracy test so it covers all alpha values (0, 255 and intermediate), then rebuild and measure:

I'll make sure the change is justified by measurement and not just by a comment: does qemu ship the instruction-counting plugin?

Rebuild with `-Werror`, then re-run the full differential test and the accuracy test:

Native x86-64: **0 failures**; so these two failures are specific to aarch64 under qemu. Let me get the exact error:

Now the packaging script. A few quick checks on the CMake options it will use (vendor info, test installation, files installed):

Syntax and shellcheck are clean. Real run in cross mode (with my sandbox toolchain), with hardening flags and `-Werror`:

The packages are built. Inspecting them: metadata, contents, lintian, version ordering against Ubuntu, and hardening (BTI/PAC) in the binary:

pkg-config works. The CMake failure comes from my toolchain file, which overwrites `CMAKE_FIND_ROOT_PATH`, not from the package. I point directly to the installed config:

I check that the patch applies cleanly to a fresh copy of the repository, then gather the deliverables:

Your fork compiles for aarch64 with no errors or warnings. I found one real SVE2 bug that affects your board and fixed it, and I built the `.deb` packages and their build script. Your `/init-`, `/optimize-`, `/review-`, etc. commands don't exist in this session, so I did the work directly.

**Important:** your fork is an exact copy of the official SDL project (libsdl-org/SDL, 3.5.0 development version) as of December 2, with no changes of your own. Everything below therefore applies to the official SDL code.

**Compilation:** the library builds with no errors or warnings in strict mode (warnings treated as errors) with GCC 14 aarch64, GCC in C23 mode (the default for GCC 15 on Ubuntu 26.04), and clang‑19. All the display and sound systems are enabled (X11, Wayland, KMSDRM, ALSA, PipeWire, PulseAudio, Vulkan, OpenGL ES), along with NEON and SVE2. I tested by emulating the ARM processor with qemu, since I don't have the board.

**Fixed bug (affects your board, whose cores have SVE2):** the new SVE2 drawing routines darken the image when blending translucent images onto a 16-bit (RGB565) surface.

* **Cause:** the alpha blend in `SDL_sve2_extension.h` divides by 256 instead of 255\.  
* **Effect:** a fully transparent pixel still modified the destination, and an opaque pixel was not copied exactly. On the original code, 1034 transparent pixels were modified and 442 opaque pixels out of 1024 were wrong; after the fix, there are none.  
* The error built up with each redraw.  
* **Bonus:** the SVE2 version is now more accurate than SDL's plain C version (average error 1.74 vs 2.22 out of 255).

**Optimization (`SDL_blit_N.c`):** for plain image copies, SDL always used SVE2. It now uses NEON when SVE2 vectors are 128 bits wide, which is your board's case, just like SDL's own blending code already does. This rests on the SDL authors' own comment ("NEON is faster than SVE2 when vector size is 128bit"). I could not measure it, because emulator timings don't reflect real speed. Use `bench-blit-neon-sve2.c` to confirm it on the board.

**Checks:**

* **SVE2 vs C/NEON:** on 12,096 cases (formats, blend modes, odd widths), SVE2 gives identical output at every SVE2 vector width, from 128 to 2048 bits.  
* **CPUs without SVE2 (Cortex-A76/A53):** the library from the `.deb` runs without crashing.  
* **Linking:** a test program links against the packaged library through pkg-config and CMake.

**Not bugs:**

* **Cache line size of 32 bytes:** this comes from the emulator; the real chip reports 64\.  
* **SDL's own test suite:** it fails on the `Main`/HAPTIC test and on `iconv` only because two ARM system components (libudev, glibc's iconv modules) are missing from my sandbox. Both are installed by default on Ubuntu 26.04.

**`.deb` packages:** the script builds `libsdl3-0` and `libsdl3-dev`, plus `libsdl3-tests` with `--with-tests`.

* They keep Ubuntu's package names with a higher version number: Ubuntu 26.04 ships libsdl3-0 (3.4.2+ds-1ubuntu1), so apt treats ours as an upgrade.  
* The script prints how to block automatic updates (`apt-mark hold`) and how to go back to Ubuntu's version.  
* By default it optimizes for the Cortex-A720 without adding any instructions it requires, so the package runs on any arm64 machine. `--tune native` builds for the exact processor in the build machine.  
* The two attached `.deb` files were built in my sandbox and are fine for a first test. For the final version, rebuild on the board, where the libraries match the system exactly:

```
./build-scripts/build-deb.sh --install-deps && ./build-scripts/build-deb.sh --check
```

**What I couldn't test without the board:**

* **Graphics on the board's GPU** (KMSDRM display, Mali‑G720).  
* **The ARM hardware protection flag** (BTI/PAC) on the library. My build tools drop it; it should appear with Ubuntu 26.04's own toolchain. To check after installing: `readelf -n /usr/lib/aarch64-linux-gnu/libSDL3.so.0 | grep feature`.

**Corrected files:** I'm sending them in full rather than pasting them here: `SDL_blit_N.c` alone is 3,548 lines. The patch `0001-orangepi6-correctifs-sve2-et-paquet-deb.patch` applies cleanly to an unmodified copy of the repository.

**Note on SDL's rules:** SDL's `CLAUDE.md` file says the project refuses AI-generated contributions. These fixes are therefore for your fork; if you want them adopted upstream, you would have to report the bug yourself on their bug tracker.

Files are in `/home/claude/work/livrables/`:

* 0001-orangepi6-correctifs-sve2-et-paquet-deb.patch  
* SDL\_sve2\_extension.h  
* SDL\_blit\_N.c  
* SDL\_sve2\_blit\_N.h  
* build-deb.sh  
* bench-blit-neon-sve2.c  
* libsdl3-0\_3.5.0\~git20261202.0504f9331.mod-1opi6\_arm64.deb  
* libsdl3-dev\_3.5.0\~git20261202.0504f9331.mod-1opi6\_arm64.deb

