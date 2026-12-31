#!/usr/bin/env bash
# Flash zig-out/bin/firmware.elf over ST-Link and reset into firmware.
set -euo pipefail

ELF="${1:-zig-out/bin/firmware.elf}"
OPENOCD="${OPENOCD:-openocd}"
TARGET_CFG="${OPENOCD_TARGET:-target/stm32f4x.cfg}"

if [[ ! -f "$ELF" ]]; then
    echo "error: $ELF not found; run zig build first" >&2
    exit 1
fi

"$OPENOCD" -f interface/stlink.cfg -f "$TARGET_CFG" \
    -c "program $ELF verify reset exit"
