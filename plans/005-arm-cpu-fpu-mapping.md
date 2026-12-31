# Plan 005: Map ARM CPU and FPU flags explicitly or fail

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

- **Priority**: P2
- **Effort**: M
- **Risk**: MED
- **Depends on**: 001, 002
- **Category**: bug
- **Planned at**: commit `228b78a`, 2026-12-31

## Why this matters

`resolveArmTarget` adds `vfp4d16sp` (single precision) for any `-mfpu` value
and silently falls back to `cortex_m4` for unknown CPUs. On Cortex-M7 with
`fpv5-d16` (double precision), Zig code is compiled with a different floating
point ABI/feature set than the C HAL, risking corrupted float arguments and
missing instructions; on unsupported cores the fallback silently emits
Cortex-M4 code. This plan maps GCC `-mcpu`/`-mfpu` values to exact Zig target
features and fails with a clear message for anything unsupported (with
explicit build-option overrides for non-CMake projects).

## Current state

`build.zig` lines 317–397:

```zig
fn detectCpuFlags(io: std.Io, alloc: std.mem.Allocator, root: []const u8) [][]const u8 {
    var flags: std.ArrayList([]const u8) = .empty;
    var found = false;
    const files = [_][]const u8{
        "cmake/gcc-arm-none-eabi.cmake",
    };
    for (files) |rel| {
        const p = std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, rel }) catch @panic("OOM");
        const data = std.Io.Dir.cwd().readFileAlloc(io, p, alloc, .limited(max_file_size)) catch continue;
        var lines = std.mem.tokenizeAny(u8, data, "\r\n");
        while (lines.next()) |line| {
            if (std.mem.indexOf(u8, line, "TARGET_FLAGS")) |idx| {
                if (std.mem.indexOfScalarPos(u8, line, idx, '"')) |q1| {
                    if (std.mem.indexOfScalarPos(u8, line, q1 + 1, '"')) |q2| {
                        var toks = std.mem.tokenizeAny(u8, line[q1 + 1 .. q2], " \t");
                        while (toks.next()) |t| {
                            if (std.mem.startsWith(u8, t, "-m")) {
                                flags.append(alloc, alloc.dupe(u8, t) catch @panic("OOM")) catch @panic("OOM");
                                found = true;
                            }
                        }
                    }
                }
            }
        }
        if (found) break;
    }
    if (!found) {
        flags.appendSlice(alloc, &.{ "-mcpu=cortex-m4", "-mfloat-abi=soft" }) catch @panic("OOM");
    }
    return flags.toOwnedSlice(alloc) catch @panic("OOM");
}

fn resolveArmTarget(b: *std.Build, flags: [][]const u8) std.Build.ResolvedTarget {
    var cpu_name: []const u8 = "cortex_m4";
    var has_fpu = false;
    var hard_float = false;
    for (flags) |f| {
        if (std.mem.startsWith(u8, f, "-mcpu=")) {
            const raw = f["-mcpu=".len..];
            if (std.mem.startsWith(u8, raw, "cortex-")) {
                cpu_name = b.dupe(b.fmt("cortex_{s}", .{raw["cortex-".len..]}));
            }
        } else if (std.mem.startsWith(u8, f, "-mfpu=")) {
            const raw = f["-mfpu=".len..];
            if (!std.mem.eql(u8, raw, "none")) has_fpu = true;
        } else if (std.mem.eql(u8, f, "-mfloat-abi=hard")) {
            hard_float = true;
        }
    }
    var add_features = std.Target.Cpu.Feature.Set.empty;
    if (has_fpu) {
        // fpv4-sp-d16 is the common Cortex-M4/M7 FPU; feature selection is
        // harmless if the selected core has no such feature.
        add_features.addFeature(@intFromEnum(std.Target.arm.Feature.vfp4d16sp));
    }
    const Cpu = std.Target.arm.cpu;
    const cpu_model: *const std.Target.Cpu.Model = if (std.mem.eql(u8, cpu_name, "cortex_m0"))
        &Cpu.cortex_m0
    else if (std.mem.eql(u8, cpu_name, "cortex_m0plus"))
        &Cpu.cortex_m0plus
    else if (std.mem.eql(u8, cpu_name, "cortex_m3"))
        &Cpu.cortex_m3
    else if (std.mem.eql(u8, cpu_name, "cortex_m4"))
        &Cpu.cortex_m4
    else if (std.mem.eql(u8, cpu_name, "cortex_m7"))
        &Cpu.cortex_m7
    else if (std.mem.eql(u8, cpu_name, "cortex_m33"))
        &Cpu.cortex_m33
    else if (std.mem.eql(u8, cpu_name, "cortex_m55"))
        &Cpu.cortex_m55
    else
        &Cpu.cortex_m4;
    return b.resolveTargetQuery(.{
        .cpu_arch = .arm,
        .os_tag = .freestanding,
        .abi = if (hard_float) .eabihf else .eabi,
        .cpu_model = .{ .explicit = cpu_model },
        .cpu_features_add = add_features,
    });
}
```

Sample `cubemx/project/cmake/gcc-arm-none-eabi.cmake` line 36:

```cmake
set(TARGET_FLAGS "-mcpu=cortex-m4 -mfpu=fpv4-sp-d16 -mfloat-abi=hard ")
```

Zig 0.17.1 `std.Target.arm` facts (verified from
`/home/paolo/App/zig-x86_64-linux-0.17.1/lib/std/Target/arm.zig`):
- CPU models exist: `cortex_m0`, `cortex_m0plus`, `cortex_m1`, `cortex_m3`,
  `cortex_m4`, `cortex_m7`, `cortex_m23`, `cortex_m33`, `cortex_m35p`,
  `cortex_m52`, `cortex_m55`, `cortex_m85`.
- FPU feature enum includes `vfp4d16sp`, `vfp4d16`, `fp_armv8d16sp`,
  `fp_armv8d16`, `fp_armv8sp`, `fp_armv8`.
- Mapping used by this plan:
  `-mfpu=fpv4-sp-d16` → `vfp4d16sp`;
  `-mfpu=fpv4-d16` → `vfp4d16`;
  `-mfpu=fpv5-sp-d16` → `fp_armv8d16sp`;
  `-mfpu=fpv5-d16` → `fp_armv8d16`;
  `-mfpu=none` or absent → no FPU feature added.

`build.zig` line 138 calls `const target = resolveArmTarget(b, cpu_flags);`.

## Commands you will need

| Purpose | Command | Expected on success |
|---------|---------|---------------------|
| Build sample | `zig build` | exit 0 |
| Tests | `bash scripts/test-regen.sh` | exit 0 |
| Sync templates | `bash scripts/sync-init.sh && bash scripts/check-init.sh` | exit 0 |

## Scope

**In scope** (modify only):
- `build.zig`
- `scripts/test-regen.sh` (add target-mapping regression cases)
- `init.sh` (regenerated via `bash scripts/sync-init.sh`)

**Out of scope**:
- `src/**`, `include/**`, scripts other than test-regen.
- Changing MCU device define detection (plan 003).
- Adding new OpenOCD target defaults; `-Dopenocd-target` remains as is.
- Supporting exotic FPU modes beyond the table above; unsupported FPU must
  fail with a clear error, not be approximated.

## Git workflow

- Do not commit/push unless instructed.

## Steps

### Step 1: Extend flag detection with Makefile and explicit options

In `build.zig`:

- Add build options near the others:
  - `const arm_cpu_opt = b.option([]const u8, "arm-cpu", "Override -mcpu value (e.g. cortex-m4)");`
  - `const arm_fpu_opt = b.option([]const u8, "arm-fpu", "Override -mfpu value (e.g. fpv4-sp-d16)");`
  - `const arm_float_opt = b.option([]const u8, "arm-float-abi", "Override float ABI: hard, softfp or soft");`
- In `detectCpuFlags`:
  - Keep CMake `TARGET_FLAGS` parsing.
  - If no `-mcpu` flags found, also check `b.fmt("{s}/Makefile", .{root})` for
    lines assigning `CPU`, `FPU`, `FLOAT-ABI` (tokens such as
    `CPU = -mcpu=cortex-m4`); append tokens starting with `-m`.
  - If overrides are provided, remove any existing flag with the same prefix
    (`-mcpu=`, `-mfpu=`, `-mfloat-abi=`) and append:
    - `-mcpu=<arm_cpu_opt>` if present,
    - `-mfpu=<arm_fpu_opt>` if present,
    - `-mfloat-abi=<arm_float_opt>` if present (validate it is `hard`,
      `softfp`, or `soft`; otherwise return error).
  - Remove the silent fallback
    `&.{"-mcpu=cortex-m4", "-mfloat-abi=soft"}`. If still no `-mcpu=` flag,
    return an error (`error.MissingCpuFlag`).
  - Change signature to return an error union, e.g.
    `fn detectCpuFlags(io: std.Io, alloc: std.mem.Allocator, root: []const u8, cpu_opt: ?[]const u8, fpu_opt: ?[]const u8, float_opt: ?[]const u8) ![][]const u8`.
- At the call site (line 58), wrap failure with `b.addFail`:

```zig
const cpu_flags = detectCpuFlags(io, alloc, cubemx_root, arm_cpu_opt, arm_fpu_opt, arm_float_opt) catch |err| {
    const fail = b.addFail(b.fmt(
        "cannot determine ARM CPU flags for {s} ({t}); pass -Darm-cpu=... [-Darm-fpu=...] [-Darm-float-abi=hard|softfp|soft]",
        .{ cubemx_root, err },
    ));
    b.getInstallStep().dependOn(&fail.step);
    return;
};
```

**Verify**: `zig build` on sample exits 0 with flags
`-mcpu=cortex-m4 -mfpu=fpv4-sp-d16 -mfloat-abi=hard` (from CMake file).

### Step 2: Replace silent CPU/FPU fallbacks with explicit mapping

Change `resolveArmTarget` to return an error union (e.g.
`!std.Build.ResolvedTarget`) and implement:

- Parse flags into `mcpu: ?[]const u8`, `mfpu: ?[]const u8`,
  `float_abi: []const u8 = "soft"`, scanning `-mcpu=`, `-mfpu=`,
  `-mfloat-abi=`. If multiple `-mcpu=` flags appear, use the last.
- If `mcpu` is null, return `error.MissingCpu`.
- CPU mapping table matching exact `-mcpu` suffix (strip `cortex-` prefix,
  replace `-` with `_` if needed):
  - `cortex-m0` → `&Cpu.cortex_m0`
  - `cortex-m0plus` → `&Cpu.cortex_m0plus`
  - `cortex-m1` → `&Cpu.cortex_m1`
  - `cortex-m3` → `&Cpu.cortex_m3`
  - `cortex-m4` → `&Cpu.cortex_m4`
  - `cortex-m7` → `&Cpu.cortex_m7`
  - `cortex-m23` → `&Cpu.cortex_m23`
  - `cortex-m33` → `&Cpu.cortex_m33`
  - `cortex-m35p` → `&Cpu.cortex_m35p`
  - `cortex-m52` → `&Cpu.cortex_m52`
  - `cortex-m55` → `&Cpu.cortex_m55`
  - `cortex-m85` → `&Cpu.cortex_m85`
  - Anything else → return `error.UnsupportedCpu`. Do NOT fall back to
    `cortex_m4`.
- FPU mapping from `mfpu`:
  - null or `none` → no feature added
  - `fpv4-sp-d16` → add `std.Target.arm.Feature.vfp4d16sp`
  - `fpv4-d16` → add `.vfp4d16`
  - `fpv5-sp-d16` → add `.fp_armv8d16sp`
  - `fpv5-d16` → add `.fp_armv8d16`
  - Anything else → return `error.UnsupportedFpu`.
  Use `add_features.addFeature(@intFromEnum(std.Target.arm.Feature.<name>))`.
- Float ABI: if `-mfloat-abi=hard` → `.eabihf`; `softfp` or `soft` or absent
  → `.eabi`. If hard ABI is requested with no FPU (`mfpu` null/`none`), return
  `error.HardFloatWithoutFpu` (fail instead of mismatching ABI).
- Keep `cpu_arch = .arm`, `os_tag = .freestanding`, `.cpu_model = .{ .explicit = model }`,
  `.cpu_features_add = add_features`.

At line 138, handle the error with `b.addFail` message including the flags,
e.g.:

```zig
const target = resolveArmTarget(b, cpu_flags) catch |err| {
    const fail = b.addFail(b.fmt("unsupported ARM target flags: {t}", .{err}));
    b.getInstallStep().dependOn(&fail.step);
    return;
};
```

**Verify**:
- `zig build` on sample → exit 0.
- Temp copy test: copy the project into a temp directory, edit
  `cubemx/project/cmake/gcc-arm-none-eabi.cmake` line 36 to
  `set(TARGET_FLAGS "-mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard ")`,
  run `zig build` in that temp directory → exit 0.
- Temp copy with `-mcpu=cortex-m99` → `zig build` exits non-zero and stderr
  contains `unsupported ARM target flags` (or `UnsupportedCpu`).
- Temp copy with `-mfpu=fpv9-xx` → exits non-zero with unsupported FPU error.

### Step 3: Add regression cases to `scripts/test-regen.sh`

Read the script after plan 002. Add a section:

```bash
echo "== ARM CPU/FPU target mapping =="
```

In temp copy `$TMP/target` containing repo files and `cubemx/project`:

1. Edit `$TMP/target/cubemx/project/cmake/gcc-arm-none-eabi.cmake` with `sed`
   to replace `-mcpu=cortex-m4 -mfpu=fpv4-sp-d16` by
   `-mcpu=cortex-m7 -mfpu=fpv5-d16`; build → exit 0.
2. In another temp copy `$TMP/target-bad`, replace `-mcpu=cortex-m4` by
   `-mcpu=cortex-m99`; run build capturing output and status; assert exits
   non-zero and output contains `unsupported ARM target flags`. Handle `set -e`
   safely (`if (cd ... && "$ZIG" build) >"$log" 2>&1; then fail; fi`).
3. In another temp copy `$TMP/target-fpu`, replace `-mfpu=fpv4-sp-d16` by
   `-mfpu=fpv9-xx`; assert build fails with unsupported FPU message.
4. Optionally test Makefile fallback: remove
   `cmake/gcc-arm-none-eabi.cmake`, add `Makefile` with lines
   `CPU = -mcpu=cortex-m4`, `FPU = -mfpu=fpv4-sp-d16`,
   `FLOAT-ABI = -mfloat-abi=hard`; build → exit 0.
5. All edits in `$TMP`; real `cubemx/` untouched.

**Verify**: `bash scripts/test-regen.sh` → exit 0 and output includes
`== ARM CPU/FPU target mapping ==`.

### Step 4: Sync `init.sh`

Run `bash scripts/sync-init.sh && bash scripts/check-init.sh`.

**Verify**: both exit 0; `git diff --stat -- init.sh` shows updated embedded
files.

## Test plan

- Temp-copy cases in `scripts/test-regen.sh`: M7 + fpv5-d16 builds; unknown
  CPU fails clearly; unknown FPU fails clearly; optional Makefile fallback
  builds.
- Existing sample (`cortex-m4`, `fpv4-sp-d16`, hard) build and `zig build test`
  must remain green.

## Done criteria

- [ ] `grep -n 'has_fpu' build.zig` no longer gates on single generic `vfp4d16sp` only; grep shows explicit FPU mapping table
- [ ] `zig build` exits 0 on sample
- [ ] `bash scripts/test-regen.sh` exits 0 and includes `== ARM CPU/FPU target mapping ==`
- [ ] Temp copy with `-mcpu=cortex-m99` fails with clear error mentioning `unsupported ARM target flags` (or `UnsupportedCpu`)
- [ ] Temp copy with `-mfpu=fpv9-xx` fails clearly
- [ ] Temp copy with `cortex-m7` + `fpv5-d16` builds
- [ ] `bash scripts/check-init.sh` exits 0
- [ ] No files outside scope modified
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- The Zig std target CPU/feature names differ from those listed (verify with
  `grep` in Zig's `lib/std/Target/arm.zig` before coding; if absent, STOP and
  report the actual names).
- C compilation of the sample fails under the M7 test flags for reasons
  unrelated to Zig target resolution (report instead of changing HAL flags).
- A verification fails twice after a reasonable fix attempt.

## Maintenance notes

- When supporting a new STM32 core or FPU, add the mapping entry and a temp
  test case; never reintroduce a silent default core.
- The explicit options `-Darm-cpu`, `-Darm-fpu`, `-Darm-float-abi` are the
  escape hatch for projects without CubeMX CMake/Makefile flags.
- Reviewer should check `-mfloat-abi=hard` without FPU fails and that existing
  sample still compiles with `eabihf`.
