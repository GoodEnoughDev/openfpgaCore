#!/usr/bin/env bash
# Generates the audio coprocessor's CPU, a small VexiiRiscv (RV32IMC, no
# caches, 64 KB main region at 0, I/O at 0x10000), in the openfpgaos-vexii
# container, and prefixes its modules with AudioVexii_ so it can share a
# Quartus project with the main CPU.  Output: AudioVexii.v next to this file.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../../../.." && pwd)"
V="$REPO/src/fpga/vendor/vexriscv/VexiiRiscv"
mkdir -p "$REPO/tools/.vexii-home"
docker run --rm --user "$(id -u):$(id -g)" -v "$REPO:$REPO" \
    -v "$REPO/tools/.vexii-home:/vexiihome" --tmpfs /tmp:exec -e HOME=/vexiihome \
    -w "$V" openfpgaos-vexii bash -c 'sbt -Dsbt.server.forcestart=true --batch "Test/runMain vexiiriscv.Generate --xlen=32 --with-rvm --with-rvc --allow-bypass-from=0 --relaxed-src --relaxed-branch --with-btb --btb-sets=128 --with-ras --region base=0,size=10000,main=1,exe=1 --region base=10000,size=10000,main=0,exe=0"'
python3 -I "$HERE/rename_modules.py" "$V/VexiiRiscv.v" "$HERE/AudioVexii.v" AudioVexii_
rm -f "$V/VexiiRiscv.v"
