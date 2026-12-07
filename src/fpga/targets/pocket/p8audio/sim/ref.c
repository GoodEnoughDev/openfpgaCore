/* What the coprocessor must produce: the same commands on the host synth. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include "p8p/audio.h"
int main(int argc, char **argv) {
    int want = argc > 1 ? atoi(argv[1]) : 2400;
    static uint8_t ram[0x10000];
    uint32_t rng = 1;
    for (int sfx = 0; sfx < 64; ++sfx) {
        uint8_t *d = ram + 0x3200 + sfx * 68;
        for (int n = 0; n < 32; ++n) {
            rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
            uint8_t wave = (rng >> 8) & 7;
            d[n * 2] = (uint8_t)((rng & 0x3f) | (wave & 3) << 6);
            d[n * 2 + 1] = (uint8_t)((wave >> 2) | 0x0e | ((rng >> 4) & 0x70) | (sfx >= 8 ? 0x80 : 0));
        }
        d[64] = FILTERS; d[65] = sfx < 8 ? 2 : 4; d[66] = 0; d[67] = 32;
    }
    ram[0x5f41] = HWREVERB;
    p8p_audio_t *a = p8p_audio_create(ram);
    int16_t silence[512 * 2];
    p8p_audio_render(a, silence, 512);  /* what the coprocessor queues first */
    for (int i = 0; i < 512 && i < want; ++i) printf("%08x\n", (unsigned)(uint16_t)silence[2 * i]);
    want -= 512;
    for (int ch = 0; ch < 4; ++ch) p8p_audio_sfx(a, 8 + ch, ch, 0, 32);
    fprintf(stderr, "state size %zu\n", p8p_audio_state_size());
    for (int i = 0; i < want; ++i) {
        int16_t out[2];
        p8p_audio_render(a, out, 1);
        printf("%08x\n", (unsigned)(uint16_t)out[0]);
    }
    return 0;
}
