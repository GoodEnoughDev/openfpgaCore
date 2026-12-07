#!/usr/bin/env bash
# Builds the coprocessor firmware from pico8pocket (P8P=checkout), the
# Verilator model of p8audio and the host reference, runs them through the
# real main-CPU driver and compares every output frame.
#   P8P=~/pico8pocket FILTERS=212 HWREVERB=0 FRAMES=2400 CONSUME=1 ./run.sh
# CONSUME=2083 pops one frame per 2083 cycles, 48 kHz at 100 MHz.
set -euo pipefail
cd "$(dirname "$0")"
P=${P8P:?set P8P to a pico8pocket checkout}
FILTERS=${FILTERS:-212}; HWREVERB=${HWREVERB:-0}; FRAMES=${FRAMES:-2400}; CONSUME=${CONSUME:-1}
[[ -f ../AudioVexii.v ]] || ../generate_cpu.sh
mkdir -p build
X="riscv64-unknown-elf-gcc -march=rv32imc_zicsr -mabi=ilp32 -ffreestanding -fno-builtin -nostdlib -O2 -w -I../fw/include -I$P/include"
$X -T ../fw/link.ld ../fw/crt0.S $P/src/coproc/firmware.c ../fw/libc.c $P/src/runtime/audio.c -lgcc -o build/fw.elf
riscv64-unknown-elf-objcopy -O binary build/fw.elf build/fw.bin
riscv64-unknown-elf-size build/fw.elf | tail -1
cc -O2 -w -I$P/include -DFILTERS=$FILTERS -DHWREVERB=$HWREVERB ref.c $P/src/runtime/audio.c -o build/ref
build/ref $FRAMES > build/ref.txt 2> build/ref.log
STATE=$(awk '{print $3}' build/ref.log)
# Verilator 5.020 can abort on exit after a successful --build; trust the binary.
verilator --cc --exe --build -j 32 -O3 -Wno-fatal -Wno-lint -Wno-style --top-module p8audio \
    -CFLAGS "-I$P/include -DFILTERS=$FILTERS -DHWREVERB=$HWREVERB -DSTATE_SIZE=$STATE" \
    $PWD/../p8audio.v $PWD/../AudioVexii.v $PWD/tb_p8audio.cpp $P/src/runtime/audio_coproc.c \
    --Mdir build/obj > build/verilator.log 2>&1 || true
[[ build/obj/Vp8audio -nt ../p8audio.v ]] || { tail -30 build/verilator.log; exit 1; }
build/obj/Vp8audio build/fw.bin $FRAMES $CONSUME > build/sim.txt
if cmp -s build/ref.txt build/sim.txt; then echo "MATCH: $FRAMES frames identical"; else echo "MISMATCH"; diff build/ref.txt build/sim.txt | head -5; exit 1; fi
