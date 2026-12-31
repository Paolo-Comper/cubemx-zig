# Plan 003: Fix MCU define detection with startup and Makefile fallbacks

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
- **Effort**: S
- **Risk**: LOW
- **Depends on**: 001, 002 (recommended order)
- **Category**: bug
- **Planned at**: commit `228b78a`, 2026-12-31

## Why this matters

`detectDefines` correctly reads `MX_Defines_Syms` from CubeMX's CMake file,
but its fallback uses `Mcu.UserName` from `project.ioc` as the C define.
For the sample that is `STM32F411CEUx`, while the compiler requires
`STM32F411xE`. Any CubeMX project generated without the CMake metadata (for
example Makefile-only, or CMake folder removed/older generator) is built with
the wrong `-DSTM32...` define, which makes the CMSIS device header reject or
misconfigure the chip. This plan makes detection reliable and fails loudly
when no define can be determined, instead of passing a wrong one.

## Current state

`build.zig` lines 24–58 (options and detect call):

```zig
pub fn build(b: *std.Build) void {
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSmall });
    const gcc = b.option([]const u8, "arm-gcc", "arm-none-eabi-gcc executable") orelse "arm-none-eabi-gcc";
    const openocd = b.option([]const u8, "openocd", "openocd executable") orelse "openocd";
    const target_cfg = b.option([]const u8, "openocd-target", "OpenOCD target config") orelse "target/stm32f4x.cfg";
    ...
    const family = detectFamily(io, alloc, cubemx_root);
    const mcu_defines = detectDefines(io, alloc, cubemx_root);
    const cpu_flags = detectCpuFlags(io, alloc, cubemx_root);
```

`build.zig` lines 284–315:

```zig
fn detectDefines(io: std.Io, alloc: std.mem.Allocator, root: []const u8) [][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const cmake_rel = std.fmt.allocPrint(alloc, "{s}/cmake/stm32cubemx/CMakeLists.txt", .{root}) catch @panic("OOM");
    if (std.Io.Dir.cwd().readFileAlloc(io, cmake_rel, alloc, .limited(max_file_size))) |cmake| {
        // Extract tokens in set(MX_Defines_Syms ... ) that start with STM32.
        if (std.mem.indexOf(u8, cmake, "MX_Defines_Syms")) |idx| {
            const end = std.mem.indexOfPos(u8, cmake, idx, ")") orelse cmake.len;
            var it = std.mem.tokenizeAny(u8, cmake[idx..end], " \t\r\n;$<>:");
            while (it.next()) |tok| {
                if (std.mem.startsWith(u8, tok, "STM32")) {
                    out.append(alloc, alloc.dupe(u8, tok) catch @panic("OOM")) catch @panic("OOM");
                }
            }
        }
    } else |_| {}
    // Fallback from .ioc Mcu.UserName.
    if (out.items.len == 0) {
        const ioc_rel = std.fmt.allocPrint(alloc, "{s}/project.ioc", .{root}) catch @panic("OOM");
        if (std.Io.Dir.cwd().readFileAlloc(io, ioc_rel, alloc, .limited(max_file_size))) |ioc| {
            if (std.mem.indexOf(u8, ioc, "Mcu.UserName=")) |idx| {
                const start = idx + "Mcu.UserName=".len;
                const end = std.mem.indexOfScalarPos(u8, ioc, start, '\n') orelse ioc.len;
                const line = std.mem.trim(u8, ioc[start..end], " \r\t");
                // ioc uses e.g. STM32F411xE in CMake; keep as-is if it looks like a define.
                if (line.len > 0) {
                    out.append(alloc, alloc.dupe(u8, line) catch @panic("OOM")) catch @panic("OOM");
                }
            }
        } else |_| {}
    }
    return out.toOwnedSlice(alloc) catch @panic("OOM");
}
```

Facts for the sample project:
- `cubemx/project/cmake/stm32cubemx/CMakeLists.txt` line 15:
  `set(MX_Defines_Syms ` / `USE_HAL_DRIVER` / `STM32F411xE` / ...
- `cubemx/project/project.ioc` line 46: `Mcu.UserName=STM32F411CEUx`
  (wrong as a define), line 14: `Mcu.CPN=STM32F411CEU6`.
- `cubemx/project/startup_stm32f411xe.s` exists. The startup basename encodes
  the exact define: `startup_<lowercased define>.s` where lowercase `x` marks
  wildcard positions, e.g. `startup_stm32f411xe.s` → `STM32F411xE`,
  `startup_stm32f407xx.s` → `STM32F407xx`, `startup_stm32f103xb.s` →
  `STM32F103xB`.
- `util` helpers already in `build.zig`: `walkCollect` (lines 407–430) walks a
  directory and collects files, `isIdent` (539–546), `containsStr` (491–494).
- Conventions: Zig 0.17 `std.Io` APIs as used in `build.zig`; errors from
  configure phase are surfaced with `b.addFail(...)` and
  `b.getInstallStep().dependOn(&fail.step)` then `return` (see lines 38–44).

## Commands you will need

| Purpose | Command | Expected on success |
|---------|---------|---------------------|
| Build sample | `zig build` | exit 0 |
| Full regression script | `bash scripts/test-regen.sh` | exit 0 |
| Sync templates | `bash scripts/sync-init.sh && bash scripts/check-init.sh` | exit 0 |

## Scope

**In scope** (modify only):
- `build.zig`
- `scripts/test-regen.sh` (append regression cases)
- `init.sh` (regenerated via `bash scripts/sync-init.sh`)

**Out of scope**:
- `src/**`, `include/**` — not needed for MCU define detection.
- `cubemx/**` — never edit the real sample; tests use temp copies.
- CPU/FPU flag detection (`detectCpuFlags` / `resolveArmTarget`) — plan 005.

## Git workflow

- Do not commit/push unless instructed.

## Steps

### Step 1: Add explicit `-Dmcu-define` override and make detection fallible

In `build.zig`:

- Add near the other `b.option` calls:
  `const mcu_define_opt = b.option([]const u8, "mcu-define", "Override STM32 device define (e.g. STM32F411xE)");`
- Change `detectDefines` signature to return an error union or optional, e.g.
  `fn detectDefines(io: std.Io, alloc: std.mem.Allocator, root: []const u8, override: ?[]const u8) ![][]const u8`.
- If `override` is non-null and non-empty: validate `isIdent(override)` (and
  it starts with `STM32`), return a single-element slice containing a duped
  copy. If invalid, return an error (`error.InvalidMcuDefine`).
- At the call site (around line 57), replace the direct call with:

```zig
const mcu_defines = detectDefines(io, alloc, cubemx_root, mcu_define_opt) catch |err| {
    const fail = b.addFail(b.fmt(
        "cannot determine STM32 device define for {s} ({t}); pass -Dmcu-define=STM32F411xE",
        .{ cubemx_root, err },
    ));
    b.getInstallStep().dependOn(&fail.step);
    return;
};
```

### Step 2: Fix fallback order: CMake, Makefile, startup filename, error

Inside `detectDefines`:

1. Keep the existing CMake `MX_Defines_Syms` parsing first. Return early if it
   found at least one `STM32...` token.
2. Add Makefile fallback: read `b.fmt("{s}/Makefile", .{root})`. Tokenize lines
   containing `C_DEFS` (skip `#` comments) and collect tokens that match
   `-DSTM32...` (strip `-D`) or `STM32...` directly. Trim quotes/backslashes.
   Return if non-empty. (CubeMX Makefile typically has
   `C_DEFS = -DUSE_HAL_DRIVER -DSTM32F411xE`.)
3. Add startup-filename fallback: recursively walk `root` (reuse a small walk
   with `dir.walk(alloc)` like `walkCollect`, or factor a helper) for regular
   files whose basename (after last `/`) starts with `startup_stm32` and ends
   with `.s` or `.S`. Collect candidate defines; sort candidates; take the
   first. Convert basename:
   - strip `startup_` prefix and `.s`/`.S` suffix → lowercased define e.g.
     `stm32f411xe` or `stm32f411xx`;
   - build output by uppercasing every ASCII lowercase letter except `x`,
     which stays lowercase; enforce prefix `STM32`.
   Validate the result with `isIdent` and startsWith `STM32`. If found, return
   one-element slice.
4. Remove the old `Mcu.UserName` `.ioc` fallback entirely.
5. If nothing found, return `error.McuDefineNotFound` (do not return an empty
   slice; empty defines would compile without `STM32...` and hit CMSIS
   errors).

Keep `detectDefines` allocation style (`alloc.dupe` / `toOwnedSlice`) and
`@panic("OOM")` on allocation failure matching surrounding code.

**Verify**:
- `zig build` → exit 0; generated firmware still builds.
- `grep -n 'Mcu.UserName' build.zig` → no matches.
- Failure message check (temp copy): copy repo files and `cubemx/project` to a
  temp dir, remove `cubemx/project/cmake/stm32cubemx/CMakeLists.txt` and
  rename `cubemx/project/startup_stm32f411xe.s` to `not_startup.s`, run
  `zig build` there → exits non-zero and stderr contains `cannot determine
  STM32 device define` and `-Dmcu-define=`.
- Override check: in the same temp dir (with startup renamed back or not),
  run `zig build -Dmcu-define=STM32F411xE` → exit 0.

### Step 3: Add regression cases to `scripts/test-regen.sh`

Read the script as rewritten by plan 002 first. Before the final init-sync
section (or after the regeneration simulation), add a section:

```bash
echo "== mcu define detection fallbacks =="
```

Create a second temp dir under `$TMP` (or reuse `$TMP` by resetting a
subdirectory; do not disturb the prior temp build assertions):

1. Copy `build.zig`, `build.zig.zon`, `src`, `include`, `scripts`,
   `cubemx/project` into `$TMP/mcu`.
2. Remove `$TMP/mcu/cubemx/project/cmake/stm32cubemx/CMakeLists.txt`.
3. Run `(cd "$TMP/mcu" && "$ZIG" build)` → expect success via startup file
   fallback. Assert the cached `cubemx_bridge.c` / build output exists (for
   example `find "$TMP/mcu/.zig-cache" -name firmware.elf` or check
   `zig-out/bin/firmware.elf` exists).
4. In a second copy `$TMP/mcu-override`, remove `CMakeLists.txt` and rename
   `startup_stm32f411xe.s` to `startup_unused.s`; assert plain build fails
   with stderr containing `cannot determine STM32 device define`; then verify
   `"$ZIG" build -Dmcu-define=STM32F411xE` would still need a startup file for
   link, so instead only assert the failure message (do not require building
   without startup). Optionally verify override on the working `$TMP/mcu`
   copy: `(cd "$TMP/mcu" && "$ZIG" build -Dmcu-define=STM32F411xE)` → exit 0.
5. Keep the original `cubemx/` untouched; all edits in `$TMP`.

Use `grep -q 'cannot determine STM32 device define'` on captured stderr/output
and fail with a clear error message if missing. The failing build command must
be run in an `if ! ...` block or with `set +e`/capture status, because the
script has `set -e`; ensure expected failure does not abort the script.

**Verify**: `bash scripts/test-regen.sh` → exit 0 and output includes the new
`== mcu define detection fallbacks ==` section.

### Step 4: Regenerate embedded `init.sh`

Run `bash scripts/sync-init.sh && bash scripts/check-init.sh`.

**Verify**: `bash scripts/check-init.sh` exits 0 and prints the ok line;
`git diff --stat -- init.sh` shows updated embedded `build.zig` and
`scripts/test-regen.sh`.

## Test plan

- Add the temp-copy cases in `scripts/test-regen.sh` described in Step 3:
  CMake missing → startup fallback works; CMake and startup missing → clear
  failure containing `-Dmcu-define=`; explicit override works.
- Pattern: follow existing temp-copy setup in `scripts/test-regen.sh`.
- Existing `zig build`, `zig build test`, and regeneration simulation must
  remain green.

## Done criteria

- [ ] `grep -n 'Mcu.UserName' build.zig` returns no matches
- [ ] `zig build` exits 0
- [ ] `bash scripts/test-regen.sh` exits 0, includes `== mcu define detection fallbacks ==`, and fails if detection falls back to `Mcu.UserName`
- [ ] Without CMake metadata but with `startup_stm32*.s`, build succeeds
- [ ] With neither CMake nor startup metadata, build fails with message mentioning `-Dmcu-define=`
- [ ] `bash scripts/check-init.sh` exits 0
- [ ] No files outside scope modified
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- Live `detectDefines` differs from the excerpt or the build option block has
  moved.
- A test project in `$TMP` modifies the real `cubemx/` sample.
- The startup-filename conversion produces a define that GCC/CMSIS rejects on
  the sample (verify it equals `STM32F411xE`).
- A verification fails twice after a reasonable fix attempt.

## Maintenance notes

- New CubeMX toolchains may need another metadata parser; add it to the
  ordered list (CMake, Makefile, startup) in `detectDefines`, keeping the
  final clear error rather than guessing from `.ioc`.
- Plan 005 changes CPU/FPU flag detection; keep MCU define detection separate.
- Reviewer should scrutinize the startup filename conversion for `x`
  wildcard handling and the Makefile token extraction.
