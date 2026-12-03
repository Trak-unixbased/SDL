/*
 * Micro-benchmark des blitters SDL sur la carte (NEON vs SVE2).
 *
 * Compilation (sur l'Orange Pi 6 Plus, libsdl3-dev installé) :
 *   gcc -O2 bench-blit-neon-sve2.c $(pkg-config --cflags --libs sdl3) -o bench-blit
 * Comparaison :
 *   SDL_CPU_FEATURE_MASK=-sve2 taskset -c 0 ./bench-blit   # chemin NEON
 *   SDL_CPU_FEATURE_MASK=-neon taskset -c 0 ./bench-blit   # chemin SVE2
 *   SDL_CPU_FEATURE_MASK=-neon,-sve2 taskset -c 0 ./bench-blit   # C pur
 * (taskset épingle sur un cœur ; vérifiez avec lscpu lequel est un A720.)
 */
#include <SDL3/SDL.h>
#include <stdio.h>

static double bench(SDL_PixelFormat sf, SDL_PixelFormat df, SDL_BlendMode mode, int iters)
{
    const int w = 1920, h = 1080;
    SDL_Surface *src = SDL_CreateSurface(w, h, sf);
    SDL_Surface *dst = SDL_CreateSurface(w, h, df);
    Uint8 *p = (Uint8 *)src->pixels;
    for (int i = 0; i < src->pitch * h; i++) {
        p[i] = (Uint8)(i * 2654435761u >> 24);
    }
    SDL_SetSurfaceBlendMode(src, mode);
    SDL_BlitSurface(src, NULL, dst, NULL); /* préchauffage */
    Uint64 t0 = SDL_GetPerformanceCounter();
    for (int i = 0; i < iters; i++) {
        SDL_BlitSurface(src, NULL, dst, NULL);
    }
    Uint64 t1 = SDL_GetPerformanceCounter();
    SDL_DestroySurface(src);
    SDL_DestroySurface(dst);
    double s = (double)(t1 - t0) / (double)SDL_GetPerformanceFrequency();
    return (double)w * h * iters / s / 1e6; /* mégapixels / seconde */
}

int main(void)
{
    if (!SDL_Init(0)) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    printf("%s | NEON=%d SVE2=%d\n", SDL_GetRevision(), SDL_HasNEON(), SDL_HasSVE2());
    printf("ARGB8888 -> ABGR8888 copie   : %8.1f Mpx/s\n", bench(SDL_PIXELFORMAT_ARGB8888, SDL_PIXELFORMAT_ABGR8888, SDL_BLENDMODE_NONE, 200));
    printf("ARGB8888 -> ABGR8888 blend   : %8.1f Mpx/s\n", bench(SDL_PIXELFORMAT_ARGB8888, SDL_PIXELFORMAT_ABGR8888, SDL_BLENDMODE_BLEND, 100));
    printf("ARGB8888 -> RGB565   copie   : %8.1f Mpx/s\n", bench(SDL_PIXELFORMAT_ARGB8888, SDL_PIXELFORMAT_RGB565, SDL_BLENDMODE_NONE, 200));
    printf("ARGB8888 -> RGB565   blend   : %8.1f Mpx/s\n", bench(SDL_PIXELFORMAT_ARGB8888, SDL_PIXELFORMAT_RGB565, SDL_BLENDMODE_BLEND, 100));
    SDL_Quit();
    return 0;
}
