# cubemx-zig

Write STM32 firmware in Zig on top of a CubeMX-generated C project without
rewriting CubeMX in Zig. CubeMX stays the source of truth for clocks, pins and
peripheral initialization; application logic, SIMD/vector code, comptime code
and interrupt callbacks live in Zig.

## Requirements

- Linux, Bash (no Python required)
- Zig 0.17.1 (for example `~/App/zig-x86_64-linux-0.17.1/zig`)
- ARM GNU toolchain and OpenOCD:

```bash
sudo dnf install -y arm-none-eabi-gcc-cs arm-none-eabi-binutils-cs arm-none-eabi-newlib openocd
```

Make sure Zig is on `PATH`:

```bash
export PATH="$HOME/App/zig-x86_64-linux-0.17.1:$PATH"
```

## Layout

```text
.
├── build.zig              # Zig build graph and generated metadata wiring
├── build.zig.zon
├── tools/
│   ├── project.zig        # CubeMX discovery and typed project loader
│   ├── arm.zig            # Toolchain flag parsing and ARM CPU/FPU mapping
│   └── c_source.zig       # Comment-aware main body and init-call parser
├── include/
│   └── cubemx_zig.h       # C header translated for Zig HAL bindings
├── src/
│   ├── app_spec.zig       # Canonical peripherals, result fields, constants
│   ├── main.zig           # Zig firmware entry point and HAL tests
│   ├── bridge_hooks.c     # App-owned C helpers and board IRQ glue
│   ├── irq_overrides.txt  # Vector symbols overridden by Zig exports
│   ├── logic.zig          # Pure vector/comptime logic (host-testable)
│   └── hal.zig            # `c = @import("hal.zig").c` bindings
├── scripts/
│   ├── flash.sh           # Flash ELF over ST-Link
│   ├── verify.sh          # Read zig_results over SWD and validate
│   ├── test-regen.sh      # Idempotence + regeneration simulation tests
│   ├── sync-init.sh       # Regenerate init.sh payload from init-files.txt
│   ├── check-init.sh      # Verify init.sh payload and repair behavior
│   └── init-files.txt     # Files embedded in init.sh
├── init.sh                # Generated self-contained Bash initializer/repair
└── cubemx/                # CubeMX-generated project (gitignored)
```

Generate the CubeMX project into `cubemx/project/` (or directly into
`cubemx/`). `build.zig` detects either layout.

## Quick start

Fresh project:

```bash
./init.sh
# Open STM32CubeMX, generate your project into cubemx/project/
zig build
```

`init.sh` creates the project files and stops immediately after telling you to
generate the CubeMX project. It never waits for CubeMX. If run again on an
already initialized directory it warns and asks before repairing; repair only
recreates missing folders/files and never overwrites existing Zig code.
`init.sh` is generated: after editing project files run
`bash scripts/sync-init.sh`, and `bash scripts/check-init.sh` verifies the
embedded archive and repair behavior.

## Build and test

```bash
zig build                    # builds zig-out/bin/firmware.elf
zig build test               # host tests for logic and build tools
bash scripts/test-regen.sh   # build, idempotence, regeneration, fallback tests
```

### How the CubeMX bridge works

`build.zig` never edits files inside `cubemx/`:

1. It reads the CubeMX `Core/Src/main.c` and copies the raw pre-loop body of
   `main()`, ignoring comments and strings while locating `while (1)`.
2. It writes a content-addressed bridge `cubemx_bridge.c` into the Zig cache.
   The bridge includes `main.c` with `main` renamed and exposes
   `cubemx_bridge_init()` with that body. App-owned helpers live in
   `src/bridge_hooks.c`.
3. It compiles the Zig application to an ARM object with Zig and links it with
   the CubeMX C sources, startup assembly and linker script using
   `arm-none-eabi-gcc`.
4. GNU `it.c` is compiled separately with IRQ names from
   `src/irq_overrides.txt` renamed (`TIM3_IRQHandler`, resolved to the Zig export).

`src/app_spec.zig` is the single source for peripheral options, the generated C
handle header, result fields/constants and the generated `verify_spec.sh` read
by `verify.sh`.

The fix-up is idempotent: an unchanged CubeMX project produces the same cached
bridge on every build, and a fresh CubeMX regeneration is picked up on the next
`zig build` automatically. `cubemx/` stays untouched.

## Using the HAL from Zig

`build.zig` runs `zig translate-c` on `include/cubemx_zig.h`, which includes the
CubeMX headers. No HAL constants, handle layouts or prototypes are duplicated
in Zig:

```zig
const c = @import("hal.zig").c;

c.cubemx_bridge_init();
const status = c.HAL_I2C_Mem_Write(
    &c.hi2c1,
    0x50 << 1,
    0x00,
    c.I2C_MEMADD_SIZE_8BIT,
    &payload,
    payload.len,
    100,
);
c.HAL_TIM_PWM_Start(&c.htim1, c.TIM_CHANNEL_1);
```

HAL callbacks/interrupts can be implemented in Zig by exporting the C symbol:

```zig
export fn TIM3_IRQHandler() callconv(.c) void {
    c.HAL_TIM_IRQHandler(&c.htim3);
}

export fn HAL_TIM_PeriodElapsedCallback(htim: *c.TIM_HandleTypeDef) callconv(.c) void {
    _ = htim;
    // application logic
}
```

The sample application exercises I2C1, SPI1, USART1, TIM1 PWM, ADC1, the TIM3
update interrupt + HAL callback, and a vector/comptime check.

## Flash and verify on hardware

Connect ST-Link V2 to SWD (`SWDIO`, `SWCLK`, `GND`, `3V3`) with the STM32
powered:

```bash
zig build flash     # or: bash scripts/flash.sh
zig build verify    # or: bash scripts/verify.sh
```

`verify.sh` attaches over SWD without resetting, reads the exported
`zig_results` struct from RAM and validates it:

- `magic`, `done`
- I2C status (with no slave attached, a HAL error/busy/timeout is expected —
  the call itself proves the HAL path ran)
- SPI status and received word
- UART status and transmitted length
- PWM start status and compare value
- ADC status and 12-bit value
- timer IRQ count and HAL callback count (proves the Zig interrupt path fired)
- Zig vector/comptime check

Target config defaults to `target/stm32f4x.cfg`; override with
`OPENOCD_TARGET=target/<chip>.cfg`.

## Other STM32 families

`tools/project.zig` discovers the CubeMX project root, HAL/CMSIS include paths,
sources, startup assembly and linker script from the generated tree. The MCU
define comes from the startup filename (`startup_stm32f411xe.s` ->
`STM32F411xE`) or `-Dmcu-define=...`. CPU/FPU flags come from the CubeMX CMake
or Makefile toolchain files and can be overridden with `-Darm-cpu=...`,
`-Darm-fpu=...` and `-Darm-float-abi=hard|softfp|soft`.

Peripherals listed in `src/app_spec.zig` are enabled from actual generated
`MX_*_Init` calls; unavailable peripherals are marked `SKIPPED` instead of
breaking the build. The sample application uses standard HAL names (`hi2c1`,
`hspi1`, `huart1`, `htim1`, `hadc1`, `htim3`), so another chip with those
peripherals works with minimal changes; missing modules are guarded in the
generated app header and `include/cubemx_zig.h`.
