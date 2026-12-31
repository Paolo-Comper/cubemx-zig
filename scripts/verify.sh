#!/usr/bin/env bash
# Read back zig_results from RAM over SWD (ST-Link) and verify firmware ran.
# No Python, no external serial port required.
set -euo pipefail

ELF="${1:-zig-out/bin/firmware.elf}"
SPEC="${2:-${VERIFY_SPEC:-zig-out/verify_spec.sh}}"
OPENOCD="${OPENOCD:-openocd}"
TARGET_CFG="${OPENOCD_TARGET:-target/stm32f4x.cfg}"
NM="${ARM_NM:-arm-none-eabi-nm}"

if [[ ! -f "$ELF" ]]; then
    echo "error: $ELF not found; run zig build first" >&2
    exit 1
fi
if [[ ! -f "$SPEC" ]]; then
    echo "error: $SPEC not found; run zig build first" >&2
    exit 1
fi

# Generated from src/app_spec.zig by build.zig: constants, field order and
# peripheral names all come from one source.
source "$SPEC"

SYM_ADDR="$("$NM" "$ELF" | awk '$3 == "zig_results" { print "0x" $1; exit }')"
if [[ -z "$SYM_ADDR" ]]; then
    echo "error: symbol zig_results not found in $ELF" >&2
    exit 1
fi

# Attach without resetting so the firmware's RAM results survive.
# resume leaves the target running after readback.
# Use separate -c commands so OpenOCD processes target examination before halt.
OUT="$("$OPENOCD" -f interface/stlink.cfg -f "$TARGET_CFG" \
    -c "init" -c "halt" -c "mdw $SYM_ADDR $RESULT_COUNT" -c "resume" -c "shutdown" 2>&1)" || {
    echo "$OUT" >&2
    echo "error: OpenOCD readback failed (is the ST-Link connected?)" >&2
    exit 1
}

# mdw prints lines like: 0x20000000: 434d5a47 00000000 ...
WORDS=()
while read -r w; do
    [[ -n "$w" ]] && WORDS+=("$w")
done < <(printf '%s\n' "$OUT" | awk '
    /^0x[0-9a-fA-F]+:/ {
        for (i = 2; i <= NF; i++) {
            if ($i ~ /^[0-9a-fA-F]{1,8}$/) print $i
        }
    }')

if [[ ${#WORDS[@]} -lt "$RESULT_COUNT" ]]; then
    echo "$OUT" >&2
    echo "error: expected $RESULT_COUNT result words, got ${#WORDS[@]}" >&2
    exit 1
fi

dec() { printf '%u' "$((16#${1#0x}))"; }
word() { dec "${WORDS[$1]}"; }

declare -A WORD_INDEX=()
for i in "${!RESULT_NAMES[@]}"; do
    WORD_INDEX["${RESULT_NAMES[$i]}"]="$i"
done

field() {
    local name="$1"
    local index="${WORD_INDEX[$name]:-}"
    if [[ -z "$index" ]]; then
        echo "error: verify spec has no result field '$name'" >&2
        exit 1
    fi
    word "$index"
}

echo "SWD results from $ELF @ $SYM_ADDR:"
for ((i = 0; i < RESULT_COUNT; i++)); do
    printf '  %-22s = %u (0x%08x)\n' "${RESULT_NAMES[$i]}" "$(word "$i")" "$(word "$i")"
done

fail=0
check_eq() {
    local name="$1" got="$2" want="$3"
    if [[ "$got" != "$want" ]]; then
        echo "FAIL: $name = $got, expected $want" >&2
        fail=1
    fi
}

check_eq "magic" "$(field magic)" "$MAGIC"
check_eq "done" "$(field done)" "$DONE_MAGIC"
check_eq "zig_simd_check" "$(field zig_simd_check)" "$ZIG_CHECK_EXPECTED"

for ((i = 0; i < PERIPHERAL_COUNT; i++)); do
    kind="${P_KIND[$i]}"
    status_name="${P_STATUS_FIELD[$i]}"
    detail_name="${P_DETAIL_FIELD[$i]}"
    extra_name="${P_EXTRA_FIELD[$i]}"
    status="$(field "$status_name")"

    if [[ "$status" == "$SKIPPED" ]]; then
        echo "  $kind: skipped (not configured)"
        continue
    fi

    case "$kind" in
        i2c)
            # With no I2C slave on the bus HAL reports an error/timeout; any
            # result other than the initial sentinel proves the HAL call ran.
            if [[ "$status" == "$I2C_INITIAL_SENTINEL" ]]; then
                echo "FAIL: $status_name still sentinel" >&2
                fail=1
            fi
            ;;
        spi)
            check_eq "$status_name" "$status" 0
            ;;
        uart)
            check_eq "$status_name" "$status" 0
            check_eq "$detail_name" "$(field "$detail_name")" "$EXPECTED_UART_LEN"
            ;;
        pwm)
            check_eq "$status_name" "$status" 0
            check_eq "$detail_name" "$(field "$detail_name")" "$EXPECTED_PWM_COMPARE"
            ;;
        adc)
            check_eq "$status_name" "$status" 0
            adc_value="$(field "$detail_name")"
            if [[ "$adc_value" -gt "$ADC_MAX" ]]; then
                echo "FAIL: $detail_name=$adc_value exceeds $ADC_MAX" >&2
                fail=1
            fi
            ;;
        timer)
            check_eq "$status_name" "$status" 0
            irq_count="$(field "$detail_name")"
            cb_count="$(field "$extra_name")"
            if [[ "$irq_count" -lt "$TIMER_EVENTS_MIN" ]]; then
                echo "FAIL: $detail_name=$irq_count < $TIMER_EVENTS_MIN" >&2
                fail=1
            fi
            if [[ "$cb_count" -lt "$TIMER_EVENTS_MIN" ]]; then
                echo "FAIL: $extra_name=$cb_count < $TIMER_EVENTS_MIN" >&2
                fail=1
            fi
            ;;
        *)
            echo "FAIL: unknown verify kind '$kind' for $status_name" >&2
            fail=1
            ;;
    esac
done

if [[ "$fail" -ne 0 ]]; then
    echo "VERIFY FAILED" >&2
    exit 1
fi
echo "VERIFY PASSED"
