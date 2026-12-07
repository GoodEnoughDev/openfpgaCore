# p8 — PICO-8 variant (pico8pocket): os20's dual-issue CPU and 2D video,
# no GPU (pico8pocket never calls of_gpu_*), plus the PICO-8 audio
# coprocessor (p8audio/: a small RV32IMC core running the PICO-8 synth,
# mixed into the HW mixer's output).  Fork-only.
# Before the first build: p8audio/generate_cpu.sh (writes AudioVexii.v).
DEFS := INCLUDE_ANALOGIZER INCLUDE_HW_MIXER INCLUDE_PALETTE INCLUDE_4PLAYER \
        INCLUDE_BANK_ROW_TRACK INCLUDE_SAVESTATE EXCLUDE_GPU INCLUDE_P8AUDIO
