# Plan 002: Make regeneration tests verify changed generated input

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. When done, update the status row for this plan
> in `plans/README.md` — unless a reviewer dispatched you and told you they
> maintain the index.
>
> **Drift check (run first)**: `git diff --stat 228b78a..HEAD -- scripts/test-regen.sh`
> Repo is uncommitted; compare the live file against the excerpt below. On a
> mismatch, treat it as a STOP condition.

## Status

- **Priority**: P1
- **Effort**: S
- **Risk**: LOW
- **Depends on**: 001
- **Category**: tests
- **Planned at**: commit `228b78a`, 2026-12-31

## Why this matters

The current regeneration simulation deletes and restores an identical copy of
`cubemx/project`, then only checks that some `cubemx_bridge.c` exists in the
cache. It cannot fail if `zig build` ignores changed generated content, and
`find ... | head -1` picks an arbitrary cache entry. This plan makes the test
prove that a changed generated source is picked up on the next build, makes
the idempotence snapshot deterministic, and wires in the `init.sh` drift check
from plan 001.

## Current state

`scripts/test-regen.sh` (lines 1–43):

```bash
#!/usr/bin/env bash
# Build, check idempotence, then simulate a fresh CubeMX regeneration in a
# temporary copy. The pristine sample under cubemx/ is never modified.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ZIG="${ZIG:-zig}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/cubemx-zig-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

echo "== host tests =="
(cd "$ROOT" && "$ZIG" build test)

echo "== build from current generated project =="
(cd "$ROOT" && "$ZIG" build)

find_bridge() {
    find "$ROOT/.zig-cache" -name cubemx_bridge.c -type f | head -1
}
BRIDGE="$(find_bridge)"
[[ -n "$BRIDGE" ]] || { echo "error: generated bridge not found" >&2; exit 1; }
BRIDGE_HASH_BEFORE="$(sha256sum "$BRIDGE" | awk '{print $1}')"
CUBEMX_HASH_BEFORE="$(find "$ROOT/cubemx" -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | awk '{print $1}')"

echo "== rebuild: idempotence check =="
(cd "$ROOT" && "$ZIG" build)
BRIDGE_HASH_AFTER="$(sha256sum "$BRIDGE" | awk '{print $1}')"
CUBEMX_HASH_AFTER="$(find "$ROOT/cubemx" -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | awk '{print $1}')"
[[ "$BRIDGE_HASH_BEFORE" == "$BRIDGE_HASH_AFTER" ]] || { echo "error: bridge changed on second build" >&2; exit 1; }
[[ "$CUBEMX_HASH_BEFORE" == "$CUBEMX_HASH_AFTER" ]] || { echo "error: cubemx folder was modified" >&2; exit 1; }
echo "ok: second build changed nothing, cubemx untouched"

echo "== regeneration simulation in temp copy =="
cp -a "$ROOT/build.zig" "$ROOT/build.zig.zon" "$ROOT/src" "$ROOT/include" "$ROOT/scripts" "$TMP/"
mkdir -p "$TMP/cubemx"
cp -a "$ROOT/cubemx/project" "$TMP/cubemx/project"

# Simulate CubeMX overwriting/regenerating the project with a pristine copy.
rm -rf "$TMP/cubemx/project"
cp -a "$ROOT/cubemx/project" "$TMP/cubemx/project"
(cd "$TMP" && "$ZIG" build)
find "$TMP/.zig-cache" -name cubemx_bridge.c -type f | head -1 >/dev/null
echo "ok: build succeeds after simulated regeneration"
```

Relevant generated files in `cubemx/project/`:
- `Core/Src/main.c` — CubeMX `main()`. `build.zig` extracts calls between
  `int main(` and `while (1)` and emits a cached `cubemx_bridge.c`.
- `Core/Inc/main.h`, `cmake/stm32cubemx/CMakeLists.txt`, `startup_*.s`,
  `STM32F411xx_FLASH.ld` — sample project metadata.
- The pristine sample must never be modified; all changes happen in `$TMP`.

`scripts/check-init.sh` (created by plan 001) prints
`ok: init.sh templates match repository files` and exits 0 when `init.sh`
matches repo files.

## Commands you will need

| Purpose | Command | Expected on success |
|---------|---------|---------------------|
| Baseline tests | `bash scripts/test-regen.sh` | exit 0 |
| Init sync check | `bash scripts/check-init.sh` | exit 0, `ok: init.sh templates match repository files` |
| Syntax | `bash -n scripts/test-regen.sh` | exit 0 |

## Scope

**In scope** (modify only):
- `scripts/test-regen.sh`
- `init.sh` (regenerated via `bash scripts/sync-init.sh` after the edit)

**Out of scope**:
- `build.zig`, `src/**`, `include/**` — behavior not changed in this plan.
- `cubemx/**` — pristine sample; do not edit in the real repo.
- Other scripts except calling `scripts/check-init.sh`.

## Git workflow

- Do not commit/push unless instructed. Keep the diff to the files above.

## Steps

### Step 1: Replace the bridge existence/hash check with a deterministic snapshot

In `scripts/test-regen.sh`:

- Remove `find_bridge` and the single `BRIDGE_HASH_BEFORE/AFTER` logic.
- Add a function `bridge_snapshot()`:

```bash
bridge_snapshot() {
    find "$ROOT/.zig-cache" -name cubemx_bridge.c -type f -print0 \
        | sort -z | xargs -0 -r sha256sum
}
```

It prints one line per generated bridge candidate with path and hash, sorted.
In the idempotence section, take `SNAP_BEFORE="$(bridge_snapshot)"` after the
first build and `SNAP_AFTER="$(bridge_snapshot)"` after the second build,
require both non-empty, and compare them equal. Keep the existing
`CUBEMX_HASH_BEFORE/AFTER` check on `cubemx/` unchanged and keep printing
`ok: second build changed nothing, cubemx untouched`.

**Verify**: `bash -n scripts/test-regen.sh && bash scripts/test-regen.sh` → exit 0, ends with the existing `ok:` lines.

### Step 2: Make the regeneration simulation actually change generated input

In the temp copy section:

- Keep copying `build.zig`, `build.zig.zon`, `src`, `include`, `scripts`, and
  `cubemx/project` into `$TMP`.
- Change `$TMP/cubemx/project/Core/Src/main.c` so a rebuild must pick up the
  change:
  1. Insert before the line starting with `int main(`:

```c
static volatile unsigned test_marker;
static void TestMarker(void)
{
    test_marker = 1;
}
```

  2. Insert `TestMarker();` inside `main` before `while (1)` so the current
     extractor (which accepts simple single-line calls) copies it into the
     bridge. Use `awk` or `sed` in Bash; do not use Python. Example approach:
     use `awk` to print the definition when seeing `int main(` (before that
     line), and print `TestMarker();` when seeing a line that starts with
     `while (1)`.
- Run `(cd "$TMP" && "$ZIG" build)` → exit 0.
- Assert the bridge was regenerated with the changed content:

```bash
grep -R -q --include='cubemx_bridge.c' 'TestMarker();' "$TMP/.zig-cache"
```

- Require that at least one generated bridge under `$TMP/.zig-cache` exists
  (the grep covers it; give a clear error if missing).
- Also verify the real sample was not modified: the existing `CUBEMX_HASH`
  check already does this for `cubemx/`.
- Keep the final message
  `ok: build succeeds after simulated regeneration` and add a line:
  `ok: regenerated bridge contains changed generated source`.

**Verify**: `bash scripts/test-regen.sh` → exit 0 and output contains both new `ok:` lines.

### Step 3: Call the init drift check

At the end of `scripts/test-regen.sh` add:

```bash
echo "== init.sh template sync =="
bash "$ROOT/scripts/check-init.sh"
```

It must print `ok: init.sh templates match repository files`. Do not duplicate
check-init logic inside test-regen.

**Verify**: `bash scripts/test-regen.sh` → exit 0 and output ends with the
check-init `ok:` line.

### Step 4: Sync `init.sh`

Run `bash scripts/sync-init.sh && bash scripts/check-init.sh`.

**Verify**: `git diff --stat -- init.sh` shows the updated embedded
`scripts/test-regen.sh`; `check-init.sh` exits 0.

## Test plan

- New regression coverage is in `scripts/test-regen.sh` itself:
  - idempotence across all cached bridges;
  - changed generated `main.c` content (`TestMarker();`) appears in rebuilt bridge;
  - `init.sh` stays in sync with repo files.
- Existing host tests (`zig build test`) remain invoked by the script.

## Done criteria

- [ ] `bash -n scripts/test-regen.sh` exits 0
- [ ] `bash scripts/test-regen.sh` exits 0; output includes `ok: second build changed nothing, cubemx untouched`, `ok: regenerated bridge contains changed generated source`, and `ok: init.sh templates match repository files`
- [ ] `grep -n 'head -1' scripts/test-regen.sh` returns no matches
- [ ] `cubemx/` hash unchanged after test run (`git status --short cubemx` empty; sample is ignored but no files modified)
- [ ] `bash scripts/check-init.sh` exits 0
- [ ] No files outside the in-scope list are modified
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- `scripts/check-init.sh` does not exist (plan 001 has not landed).
- Inserting `TestMarker();` causes C compilation errors unrelated to bridge
  generation (for example if `main.c` structure differs from the excerpt).
- `bridge_snapshot` changes on the second build because Zig genuinely creates
  new cache entries for identical input — report the differing lines instead
  of normalizing them away.
- A verification fails twice after a reasonable fix attempt.

## Maintenance notes

- Later plans 003–006 will add more cases to `scripts/test-regen.sh`; keep
  sections labeled with `echo "== ... =="` so they remain easy to extend.
- If `.zig-cache` location changes, update `bridge_snapshot` and the temp grep.
- Reviewer should confirm the test fails if generation is disabled (e.g.
  temporarily make bridge constant) and passes normally.
