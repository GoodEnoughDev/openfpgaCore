// Drives p8audio through the real main-CPU driver (audio_coproc.c): loads
// the firmware, fills sound RAM, starts four SFX, then collects output
// frames, checks status and a save/load round trip.  Prints the frames.
#include "Vp8audio.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
extern "C" {
#include "p8p/audio_coproc.h"
#include "p8p/audio_coproc_driver.h"
}
static Vp8audio *top;
static unsigned long long cycle;
static std::vector<int> frames;
static int consume_every = 1;
static bool consuming = false;  // off until the commands are in, so timing is deterministic   // pop a frame every N cycles (2083 = 48 kHz at 100 MHz)
static void tick() {
    top->clk = 0; top->eval();
    bool take = consuming && top->out_valid && (cycle % consume_every) == 0;
    top->out_ready = take;
    int16_t head = (int16_t)top->out_data;  // sample before the clock edge pops it
    top->clk = 1; top->eval();
    if (take) frames.push_back(head);
    top->out_ready = 0;
    ++cycle;
}
static uint32_t bus_read(void *, uint32_t offset) {
    top->host_re = 1; top->host_addr = offset; tick(); top->host_re = 0;
    return top->host_rdata;
}
static void bus_write(void *, uint32_t offset, uint32_t value) {
    top->host_we = 1; top->host_addr = offset; top->host_wdata = value; tick(); top->host_we = 0;
}
int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    const char *fw_path = argc > 1 ? argv[1] : "fw.bin";
    int want = argc > 2 ? atoi(argv[2]) : 2400;
    if (argc > 3) consume_every = atoi(argv[3]);
    FILE *f = fopen(fw_path, "rb");
    if (!f) { perror(fw_path); return 2; }
    static uint8_t fw[0x8000];
    size_t size = fread(fw, 1, sizeof fw, f);
    fclose(f);
    top = new Vp8audio;
    top->reset = 1; for (int i = 0; i < 8; ++i) tick(); top->reset = 0;
    p8p_coproc_bus_t bus = {bus_read, bus_write, nullptr};
    p8p_coproc_t *c = p8p_coproc_open(&bus, fw, size);
    if (!c) { fprintf(stderr, "open failed\n"); return 3; }
    // Let the firmware start and fill the 512-frame FIFO (256 samples).
    while (p8p_coproc_status(c, P8P_STATUS_SAMPLES) < 256) {}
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
    for (int ch = 0; ch < 4; ++ch) {
        int got = p8p_coproc_sfx(c, ram, 8 + ch, ch, 0, 32);
        if (got != ch) { fprintf(stderr, "sfx reply %d, want %d\n", got, ch); return 4; }
    }
    // The firmware has filled the 512-frame FIFO with silence and is waiting;
    // the SFX start right after those frames.
    consuming = true;
    unsigned long long start = cycle;
    while ((int)frames.size() < want && cycle - start < 2000000000ull) tick();
    int busy = p8p_coproc_status(c, P8P_STATUS_BUSY);
    int samples = p8p_coproc_status(c, P8P_STATUS_SAMPLES);
    fprintf(stderr, "status: sfx %d %d %d %d note %d samples %d busy %d cycles\n",
            p8p_coproc_status(c, P8P_STATUS_SFX), p8p_coproc_status(c, P8P_STATUS_SFX + 1),
            p8p_coproc_status(c, P8P_STATUS_SFX + 2), p8p_coproc_status(c, P8P_STATUS_SFX + 3),
            p8p_coproc_status(c, P8P_STATUS_NOTE), samples, busy);
    uint8_t state[768];
    int r = p8p_coproc_save_state(c, state, STATE_SIZE);
    int l = p8p_coproc_load_state(c, ram, state, STATE_SIZE);
    fprintf(stderr, "save %d load %d (state %d bytes)\n", r, l, (int)STATE_SIZE);
    for (int i = 0; i < want; ++i) printf("%08x\n", (unsigned)(uint16_t)frames[i]);
    return 0;
}
