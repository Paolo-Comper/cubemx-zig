#!/usr/bin/env bash
# Build, check idempotence, then simulate a fresh CubeMX regeneration in a
# temporary copy. The pristine sample under cubemx/ is never modified.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ZIG="${ZIG:-zig}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/cubemx-zig-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

copy_project() {
    local dest="$1"
    mkdir -p "$dest/cubemx"
    cp -a "$ROOT/build.zig" "$ROOT/build.zig.zon" "$ROOT/src" "$ROOT/include" \
        "$ROOT/tools" "$ROOT/scripts" "$dest/"
    cp -a "$ROOT/cubemx/project" "$dest/cubemx/project"
}

build_ok() {
    local dir="$1"
    shift
    (cd "$dir" && "$ZIG" build "$@")
}

expect_fail_contains() {
    local dir="$1"
    shift
    local log
    log="$(mktemp "$TMP/fail.XXXXXX")"
    if (cd "$dir" && "$ZIG" build) > "$log" 2>&1; then
        echo "error: build unexpectedly succeeded in $dir" >&2
        exit 1
    fi
    local pattern
    for pattern in "$@"; do
        if ! grep -q -- "$pattern" "$log"; then
            cat "$log" >&2
            echo "error: failure output missing '$pattern'" >&2
            exit 1
        fi
    done
}

assert_cache_contains() {
    local dir="$1"
    local pattern="$2"
    if ! grep -R -q --include='cubemx_bridge.c' -- "$pattern" "$dir/.zig-cache"; then
        echo "error: generated bridge missing '$pattern'" >&2
        exit 1
    fi
}

assert_option() {
    local dir="$1"
    local pattern="$2"
    if ! grep -R -q --include='options.zig' -- "$pattern" "$dir/.zig-cache"; then
        echo "error: generated options missing '$pattern'" >&2
        exit 1
    fi
}

echo "== host tests =="
(cd "$ROOT" && "$ZIG" build test)

echo "== build from current generated project =="
build_ok "$ROOT"

bridge_snapshot() {
    find "$ROOT/.zig-cache" -name cubemx_bridge.c -type f -print0 \
        | sort -z | xargs -0 -r sha256sum
}
SNAP_BEFORE="$(bridge_snapshot)"
[[ -n "$SNAP_BEFORE" ]] || { echo "error: generated bridge not found" >&2; exit 1; }
CUBEMX_HASH_BEFORE="$(find "$ROOT/cubemx" -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | awk '{print $1}')"

echo "== rebuild: idempotence check =="
build_ok "$ROOT"
SNAP_AFTER="$(bridge_snapshot)"
CUBEMX_HASH_AFTER="$(find "$ROOT/cubemx" -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | awk '{print $1}')"
[[ "$SNAP_BEFORE" == "$SNAP_AFTER" ]] || { echo "error: bridge changed on second build" >&2; exit 1; }
[[ "$CUBEMX_HASH_BEFORE" == "$CUBEMX_HASH_AFTER" ]] || { echo "error: cubemx folder was modified" >&2; exit 1; }
echo "ok: second build changed nothing, cubemx untouched"

echo "== regeneration simulation in temp copy =="
copy_project "$TMP"
awk '
/^int main\(/ && !done_main {
    print "static volatile unsigned test_marker;"
    print "static void TestMarker(void)"
    print "{"
    print "    test_marker = 1;"
    print "}"
    print ""
    done_main = 1
}
/^[[:space:]]*while \(1\)/ && !done_loop {
    print "  TestMarker();"
    done_loop = 1
}
{ print }
' "$TMP/cubemx/project/Core/Src/main.c" > "$TMP/main.c.tmp"
mv "$TMP/main.c.tmp" "$TMP/cubemx/project/Core/Src/main.c"
build_ok "$TMP"
assert_cache_contains "$TMP" 'TestMarker();'
echo "ok: build succeeds after simulated regeneration"
echo "ok: regenerated bridge contains changed generated source"

echo "== mcu define detection fallbacks =="
MCU="$TMP/mcu"
copy_project "$MCU"
rm "$MCU/cubemx/project/cmake/stm32cubemx/CMakeLists.txt"
build_ok "$MCU"
[[ -f "$MCU/zig-out/bin/firmware.elf" ]] || { echo "error: startup-fallback build produced no firmware" >&2; exit 1; }
build_ok "$MCU" -Dmcu-define=STM32F411xE
MCU_BAD="$TMP/mcu-bad"
copy_project "$MCU_BAD"
rm "$MCU_BAD/cubemx/project/cmake/stm32cubemx/CMakeLists.txt"
mv "$MCU_BAD/cubemx/project/startup_stm32f411xe.s" "$MCU_BAD/cubemx/project/startup_unused.s"
expect_fail_contains "$MCU_BAD" 'cannot determine STM32 device define' '-Dmcu-define='
echo "ok: mcu define fallbacks and explicit override work"

echo "== feature flags from generated init calls =="
FEAT="$TMP/features"
copy_project "$FEAT"
sed -i '/MX_ADC1_Init();/d' "$FEAT/cubemx/project/Core/Src/main.c"
build_ok "$FEAT"
assert_option "$FEAT" 'pub const has_adc1: bool = false;'
assert_option "$FEAT" 'pub const has_i2c1: bool = true;'
FEAT_IOC="$TMP/features-ioc"
copy_project "$FEAT_IOC"
rm "$FEAT_IOC/cubemx/project/project.ioc"
build_ok "$FEAT_IOC"
assert_option "$FEAT_IOC" 'pub const has_adc1: bool = true;'
FEAT_COMMENT="$TMP/features-comment"
copy_project "$FEAT_COMMENT"
sed -i 's/^\([[:space:]]*\)MX_SPI1_Init();/\1\/* MX_SPI1_Init(); *\//' \
    "$FEAT_COMMENT/cubemx/project/Core/Src/main.c"
build_ok "$FEAT_COMMENT"
assert_option "$FEAT_COMMENT" 'pub const has_spi1: bool = false;'
echo "ok: feature flags follow real generated init calls, not project.ioc or comments"

echo "== ARM CPU/FPU target mapping =="
TGT="$TMP/target"
copy_project "$TGT"
sed -i 's/-mcpu=cortex-m4 -mfpu=fpv4-sp-d16/-mcpu=cortex-m7 -mfpu=fpv5-d16/' \
    "$TGT/cubemx/project/cmake/gcc-arm-none-eabi.cmake"
build_ok "$TGT"
TGT_BAD="$TMP/target-bad"
copy_project "$TGT_BAD"
sed -i 's/-mcpu=cortex-m4/-mcpu=cortex-m99/' \
    "$TGT_BAD/cubemx/project/cmake/gcc-arm-none-eabi.cmake"
expect_fail_contains "$TGT_BAD" 'unsupported ARM target flags' '-mcpu=cortex-m99'
TGT_FPU="$TMP/target-fpu"
copy_project "$TGT_FPU"
sed -i 's/-mfpu=fpv4-sp-d16/-mfpu=fpv9-xx/' \
    "$TGT_FPU/cubemx/project/cmake/gcc-arm-none-eabi.cmake"
expect_fail_contains "$TGT_FPU" 'unsupported ARM target flags' '-mfpu=fpv9-xx'
TGT_NOFPU="$TMP/target-nofpu"
copy_project "$TGT_NOFPU"
sed -i 's/-mfpu=fpv4-sp-d16 //' \
    "$TGT_NOFPU/cubemx/project/cmake/gcc-arm-none-eabi.cmake"
expect_fail_contains "$TGT_NOFPU" 'unsupported ARM target flags' '-mfloat-abi=hard'
TGT_MAKE="$TMP/target-make"
copy_project "$TGT_MAKE"
rm "$TGT_MAKE/cubemx/project/cmake/gcc-arm-none-eabi.cmake"
printf 'CPU = -mcpu=cortex-m4\nFPU = -mfpu=fpv4-sp-d16\nFLOAT-ABI = -mfloat-abi=hard\n' > "$TGT_MAKE/cubemx/project/Makefile"
build_ok "$TGT_MAKE"
echo "ok: CPU/FPU mapping handles M7 double FPU, names bad flags, reads Makefile"

echo "== init body extraction =="
BODY="$TMP/body"
copy_project "$BODY"
awk '
/^int main\(/ && !done_main {
    print "static volatile unsigned body_marker;"
    print "static void BodyMarker(void)"
    print "{"
    print "    body_marker = 1;"
    print "}"
    print ""
    done_main = 1
}
/^[[:space:]]*while \(1\)/ && !done_loop {
    print "  /* comment with while (1) must not truncate extraction */"
    print "  BodyMarker("
    print "  );"
    print "  body_marker = 2;"
    done_loop = 1
}
{ print }
' "$BODY/cubemx/project/Core/Src/main.c" > "$BODY/main.c.tmp"
mv "$BODY/main.c.tmp" "$BODY/cubemx/project/Core/Src/main.c"
build_ok "$BODY"
assert_cache_contains "$BODY" 'body_marker = 2;'
assert_cache_contains "$BODY" 'BodyMarker('
assert_cache_contains "$BODY" 'MX_USART1_UART_Init'
BODY_BAD="$TMP/body-bad"
copy_project "$BODY_BAD"
sed -i 's/^\([[:space:]]*\)while (1)/\1while (0)/' "$BODY_BAD/cubemx/project/Core/Src/main.c"
expect_fail_contains "$BODY_BAD" 'NoMainLoop'
echo "ok: pre-loop body is copied with comments and multi-line statements"

echo "== init.sh payload and repair checks =="
bash "$ROOT/scripts/check-init.sh"
