# Plan 004: Derive peripheral feature flags from generated init calls

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. When done, update the status row for this plan
> in `plans/README.md` — unless a reviewer dispatched you and told you they
> maintain the index.
>
> **Drift check (run first)**: `git diff --stat 228b78a..HEAD -- build.zig scripts/test-regen.sh`
> Repo is uncommitted; compare live files against the excerpts below. On a
> mismatch, treat it as a STOP condition.

## Status

- **Priority**: P1
- **Effort**: M
- **Risk**: MED
- **Depends on**: 001, 002
- **Category**: bug
- **Planned at**: commit `228b78a`, 2026-12-31

## Why this matters

Peripheral availability is currently decided only from `project.ioc`:
`iocHas` returns `true` for every peripheral when `.ioc` is missing, and it
trusts IP entries even if the generated `main.c` has no matching init
function/handle. Zig code then references handles such as `hi2c1`/`hadc1` and
fails to compile or link instead of marking the feature `SKIPPED`. The
generated `main.c` is the authoritative record of what CubeMX actually
initialized. Deriving flags from its `MX_<peripheral>_*Init` calls makes
missing peripherals degrade to `SKIPPED` as the README promises.

## Current state

`build.zig` lines 118–126 (feature options):

```zig
    // Feature flags from project.ioc so the Zig app can skip missing peripherals.
    const options = b.addOptions();
    options.addOption(bool, "has_i2c1", iocHas(ioc, "I2C1"));
    options.addOption(bool, "has_spi1", iocHas(ioc, "SPI1"));
    options.addOption(bool, "has_usart1", iocHas(ioc, "USART1"));
    options.addOption(bool, "has_tim1", iocHas(ioc, "TIM1"));
    options.addOption(bool, "has_tim3", iocHas(ioc, "TIM3"));
    options.addOption(bool, "has_adc1", iocHas(ioc, "ADC1"));
```

`build.zig` lines 496–506:

```zig
fn iocHas(ioc: []const u8, peripheral: []const u8) bool {
    if (ioc.len == 0) return true;
    var lines = std.mem.tokenizeAny(u8, ioc, "\r\n");
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "Mcu.IP")) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (std.mem.eql(u8, line[eq + 1 ..], peripheral)) return true;
    }
    // Some CubeMX versions use MxCube IP entries without Mcu.IP* ordering.
    return false;
}
```

`build.zig` lines 127–135 (bridge generation order — note feature options are
currently created before `init_body` is extracted):

```zig
    // Build the C bridge from the generated main.c call sequence.
    const init_body = extractInitCalls(main_c) catch |err| {
        const fail = b.addFail(b.fmt("cannot parse init sequence from {s}: {t}", .{ main_c_rel, err }));
        b.getInstallStep().dependOn(&fail.step);
        return;
    };
    const bridge_src = std.mem.concat(alloc, u8, &.{ bridge_header, init_body, bridge_footer }) catch @panic("OOM");
```

Generated `cubemx/project/Core/Src/main.c` before `while (1)` contains:

```c
  HAL_Init();
  SystemClock_Config();
  MX_GPIO_Init();
  MX_ADC1_Init();
  MX_I2C1_Init();
  MX_SPI1_Init();
  MX_TIM1_Init();
  MX_TIM2_Init();
  MX_TIM3_Init();
  MX_USART1_UART_Init();
```

So init-call prefixes are `MX_<PERIPH>_` (e.g. `MX_USART1_UART_Init`, not
`MX_USART1_Init`).

`src/main.zig` lines 94–154 guard each HAL call with
`if (comptime features.has_<name>) { ... &c.<handle> ... } else { ... = SKIPPED; }`,
where `SKIPPED = 0xFFFF_FFFE`. `include/cubemx_zig.h` lines 17–32 declares
handles under `#ifdef HAL_*_MODULE_ENABLED`.

Zig's generated options file lives at `.zig-cache/o/<hash>/options.zig` and
contains lines like `pub const has_adc1: bool = true;` (verified format).
`scripts/test-regen.sh` is the test harness (rewritten by plan 002).

## Commands you will need

| Purpose | Command | Expected on success |
|---------|---------|---------------------|
| Build | `zig build` | exit 0 |
| Tests | `bash scripts/test-regen.sh` | exit 0 |
| Check options file | `grep -R "pub const has_adc1" .zig-cache` | shows `true`/`false` |

## Scope

**In scope** (modify only):
- `build.zig`
- `scripts/test-regen.sh` (add feature-flag regression cases)
- `init.sh` (regenerated via `bash scripts/sync-init.sh`)

**Out of scope**:
- `src/main.zig`, `src/hal.zig`, `include/cubemx_zig.h`, `scripts/verify.sh`
  — existing guards and sentinel already handle false flags; no change needed.
- `project.ioc` handling for non-sample peripheral names beyond the six flags
  listed; do not add new peripheral flags.
- MCU define detection (plan 003), CPU/FPU (plan 005), init body extraction
  algorithm (plan 006; this plan only moves `init_body` extraction earlier).

## Git workflow

- Do not commit/push unless instructed.

## Steps

### Step 1: Move `init_body` extraction before feature options

In `build.zig`, move the `extractInitCalls(main_c)` block (lines 127–132) to
before the `const options = b.addOptions();` block (currently line 119). The
failure handling stays identical. `bridge_src` creation stays where it is
after feature options, using the already computed `init_body`.

Do not rename `extractInitCalls`; plan 006 will change its implementation.

**Verify**: `zig build` → exit 0.

### Step 2: Replace `iocHas` with generated-init detection

Implement a helper:

```zig
fn hasInitPrefix(init_body: []const u8, peripheral: []const u8) bool {
    // init_body contains extracted calls; match `MX_<peripheral>_` as a token
    // anywhere at the start of a line (trimmed) or after whitespace.
    var lines = std.mem.tokenizeAny(u8, init_body, "\r\n");
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t");
        if (!std.mem.startsWith(u8, line, "MX_")) continue;
        if (line.len <= peripheral.len + 3) continue;
        if (!std.mem.startsWith(u8, line[3..], peripheral)) continue;
        if (line[3 + peripheral.len] != '_') continue;
        // Ensure it is a call, not a declaration/comment.
        if (std.mem.indexOfScalar(u8, line, '(') == null) continue;
        return true;
    }
    return false;
}
```

Then set the six options from `hasInitPrefix(init_body, "...")`:

```zig
    const options = b.addOptions();
    options.addOption(bool, "has_i2c1", hasInitPrefix(init_body, "I2C1"));
    options.addOption(bool, "has_spi1", hasInitPrefix(init_body, "SPI1"));
    options.addOption(bool, "has_usart1", hasInitPrefix(init_body, "USART1"));
    options.addOption(bool, "has_tim1", hasInitPrefix(init_body, "TIM1"));
    options.addOption(bool, "has_tim3", hasInitPrefix(init_body, "TIM3"));
    options.addOption(bool, "has_adc1", hasInitPrefix(init_body, "ADC1"));
```

- Remove `iocHas` entirely if it has no remaining callers.
- Also remove the now-unused `ioc` local/read in `build()` if no other code
  uses it (`const ioc = cwd.readFileAlloc(...)` around line 54); verify with
  `grep -n '\bioc\b' build.zig`. If `.ioc` is still needed elsewhere, leave it
  alone.
- Note: plan 006 will replace `init_body` with raw C body text; `hasInitPrefix`
  must keep working on that text (it matches lines starting `MX_...`).

**Verify**: `zig build` → exit 0; `grep -R "pub const has_" .zig-cache/o/*/options.zig | head` shows all six `true` for the sample (use the newest options file if several caches exist).

### Step 3: Add regression cases to `scripts/test-regen.sh`

Read the script (with plan 002 changes) first. Add a section:

```bash
echo "== feature flags from generated init calls =="
```

In a temp copy `$TMP/features` containing `build.zig`, `build.zig.zon`, `src`,
`include`, `scripts`, `cubemx/project`:

1. Remove the line containing `MX_ADC1_Init();` from
   `$TMP/features/cubemx/project/Core/Src/main.c`.
2. Run `(cd "$TMP/features" && "$ZIG" build)` → must succeed (ADC skipped, not
   compile/link failure).
3. Assert the newest generated options file shows `has_adc1` false while
   `has_i2c1` true:
   `grep -R -q 'pub const has_adc1: bool = false;' "$TMP/features/.zig-cache"`
   and
   `grep -R -q 'pub const has_i2c1: bool = true;' "$TMP/features/.zig-cache"`.
   If multiple cache entries exist, `grep -R` across `.zig-cache` is fine
   because the removed call must produce the false option; also ensure no
   stale true option passes accidentally: delete `$TMP/features/.zig-cache`
   before the build, or build in a fresh copy. Do delete cache before build.
4. Also assert the other five options are still true in that same options
   file.

Optionally add a `.ioc`-missing case: in `$TMP/features-ioc`, delete
`cubemx/project/project.ioc`, build succeeds with all six true. This ensures
build no longer depends on `.ioc`.

Keep the `set -e` safe: failing expected commands (if any) handled as in plan
002's tests; here builds are expected to succeed.

**Verify**: `bash scripts/test-regen.sh` → exit 0 and output includes
`== feature flags from generated init calls ==`.

### Step 4: Sync `init.sh`

Run `bash scripts/sync-init.sh && bash scripts/check-init.sh`.

**Verify**: both exit 0; `git diff --stat -- init.sh` shows updated embedded
`build.zig` and `scripts/test-regen.sh`.

## Test plan

- Temp-copy regression in `scripts/test-regen.sh`:
  - removing `MX_ADC1_Init();` makes `has_adc1=false`, other flags true, build
    succeeds;
  - deleting `project.ioc` still builds with flags from `main.c`.
- Pattern: follow temp-copy sections in `scripts/test-regen.sh`.
- Existing `zig build test`, idempotence, regeneration, and `check-init.sh`
  must pass.

## Done criteria

- [ ] `grep -n 'iocHas' build.zig` returns no matches
- [ ] `zig build` exits 0 and sample options file has all six `has_*` true
- [ ] Temp copy without `MX_ADC1_Init();`: build exits 0 and options show `has_adc1: bool = false;` and `has_i2c1: bool = true;`
- [ ] Temp copy without `project.ioc`: build exits 0
- [ ] `bash scripts/test-regen.sh` exits 0 and includes feature section
- [ ] `bash scripts/check-init.sh` exits 0
- [ ] No files outside scope modified
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- `extractInitCalls` output does not contain one call per line as assumed
  (for example if plan 006 already landed and changed the body format such
  that `MX_*` calls are not line-start tokens; in that case STOP and report
  the actual format — do not rewrite extraction here).
- `project.ioc` is used by other code that would become dead/needed.
- A temp-copy test modifies the real `cubemx/` folder.
- A verification fails twice after a reasonable fix attempt.

## Maintenance notes

- `hasInitPrefix` is intentionally simple; if a user puts `MX_ADC1_Init()`
  inside a comment in main.c, the line starts with `/*` or `//` and is not
  matched. Plan 006 replaces extraction with raw body copying; keep matching
  actual call lines (comments excluded if extraction strips them or if lines
  are commented out they won't start with `MX_`).
- Adding another supported peripheral requires a new `options.addOption` line
  in `build.zig` and guard in `src/main.zig`.
- Reviewer should check that the missing-handle failure path is truly skipped
  when an init call is absent, and that existing sample flags remain true.
