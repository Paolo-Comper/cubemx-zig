# Plan 001: Add init.sh sync and drift check scripts

> **Executor instructions**: Follow this plan step by step. Run every
> verification command and confirm the expected result before moving to the
> next step. If anything in the "STOP conditions" section occurs, stop and
> report — do not improvise. When done, update the status row for this plan
> in `plans/README.md` — unless a reviewer dispatched you and told you they
> maintain the index.
>
> **Drift check (run first)**: `git diff --stat 228b78a..HEAD -- init.sh scripts/`
> The repo is currently uncommitted, so also inspect `init.sh` and
> `scripts/` directly. If the excerpts below do not match, treat it as a STOP
> condition.

## Status

- **Priority**: P1
- **Effort**: S
- **Risk**: LOW
- **Depends on**: none
- **Category**: dx
- **Planned at**: commit `228b78a`, 2026-12-31

## Why this matters

`init.sh` embeds full copies of every project file inside heredocs. Nothing in
the repo regenerates those copies, and no test compares them with the real
files. After any later plan edits `build.zig`, `src/`, or `scripts/`, a user
running `./init.sh` would get stale code, and tests would still pass. Adding a
sync script and a check script makes `init.sh` maintainable and lets later
plans (and CI) catch drift automatically.

## Current state

- `init.sh` — self-contained Bash initializer. It has a static header/helper
  region (lines 1–60) and then blocks like:

```bash
ensure_file .gitignore <<'__CUBEMX_ZIG_EOF__'
# CubeMX-generated project: regenerate locally with STM32CubeMX
...
__CUBEMX_ZIG_EOF__

ensure_file scripts/verify.sh exec <<'__CUBEMX_ZIG_EOF__'
#!/usr/bin/env bash
...
__CUBEMX_ZIG_EOF__
```

The embedded files, in order, are:
`.gitignore`, `build.zig`, `build.zig.zon`, `src/main.zig`, `src/logic.zig`,
`src/hal.zig`, `include/cubemx_zig.h`, `scripts/flash.sh` (mode `exec`),
`scripts/verify.sh` (`exec`), `scripts/test-regen.sh` (`exec`), `README.md`.
The suffix `exec` on an `ensure_file` line means the generated file gets
`chmod +x`; files without it are plain.

- `scripts/test-regen.sh` — current test script; plan 002 will make it call
  the new check script.
- Repo conventions: all scripts start with `#!/usr/bin/env bash` and
  `set -euo pipefail`, use only Bash plus standard coreutils, and are
  executable (`chmod +x`). No Python. Match that style.

## Commands you will need

| Purpose | Command | Expected on success |
|---------|---------|---------------------|
| Syntax check | `bash -n init.sh scripts/sync-init.sh scripts/check-init.sh` | exit 0 |
| Sync templates | `bash scripts/sync-init.sh` | exit 0, `init.sh` updated |
| Check templates | `bash scripts/check-init.sh` | exit 0, `ok: init.sh templates match repository files` |
| Baseline build | `zig build` | exit 0 |
| Baseline tests | `bash scripts/test-regen.sh` | exit 0, ends with `ok: build succeeds after simulated regeneration` |

## Scope

**In scope** (the only files you should modify):
- `scripts/sync-init.sh` (create, chmod +x)
- `scripts/check-init.sh` (create, chmod +x)
- `init.sh` (only if regenerated content changes; do not hand-edit its
  embedded bodies)

**Out of scope** (do NOT touch):
- `build.zig`, `src/**`, `include/**`, `scripts/test-regen.sh`,
  `scripts/flash.sh`, `scripts/verify.sh`, `README.md` — plan 002 and later
  plans change these and will run sync themselves.
- `cubemx/**` — pristine CubeMX sample, read-only.
- Any change to the format of the `ensure_file ... <<'__CUBEMX_ZIG_EOF__'`
  markers; `init.sh` must keep working as before.

## Git workflow

- Work on a branch if the operator uses branches; otherwise leave changes
  uncommitted. Do NOT push or open a PR unless instructed.
- Commit message style: short imperative sentence, e.g.
  `Add init.sh template sync and drift checks`.

## Steps

### Step 1: Create `scripts/sync-init.sh`

Create an executable Bash script that rewrites only the heredoc bodies in
`init.sh` from the current repository files, preserving the static header,
the `ensure_dir` lines, the `ensure_file <path> [exec]` lines, and the footer
after the last heredoc.

Behavior:

- `ROOT="$(cd "$(dirname "$0")/.." && pwd)"`, work on `$ROOT/init.sh`.
- Read `init.sh` line by line, preserving lines. When a line matches
  `^ensure_file `, extract its second field as `path`. Print the line, then
  consume and discard old lines up to and including the matching
  `__CUBEMX_ZIG_EOF__` line. Verify `$ROOT/$path` exists; print its exact
  contents with `cat "$ROOT/$path"`, then print `__CUBEMX_ZIG_EOF__`.
- Write to a temporary file in `$ROOT` (or `mktemp`) and `mv` it over
  `init.sh` only after success; keep `init.sh` executable (`chmod +x`).
- Fail with a clear error if an `ensure_file` block has no terminating
  `__CUBEMX_ZIG_EOF__` or if a listed file is missing.
- Do not use Python.

**Verify**: `bash -n scripts/sync-init.sh && bash scripts/sync-init.sh && git diff --exit-code -- init.sh` → exit 0 (sync is a no-op when `init.sh` is already in sync, including final newline).

If `git diff` is non-empty because the file lacked a trailing newline,
normalize `init.sh` once with `bash scripts/sync-init.sh` and accept that diff
only if it is a whitespace-only/no-op consistency fix; otherwise STOP.

### Step 2: Create `scripts/check-init.sh`

Create an executable Bash script that verifies `init.sh` matches repository
files:

- Resolve `ROOT` from the script location.
- Run `bash -n "$ROOT/init.sh"`.
- Create a temporary directory with `mktemp -d`, trap cleanup.
- Copy `$ROOT/init.sh` into the temp dir and run `(cd "$TMP" && ./init.sh)`
  with stdin `/dev/null` (fresh directory, so it must not prompt). Capture
  output only for error reporting.
- Extract all `ensure_file <path> [exec]` paths from `init.sh` (same regex as
  sync). For each path:
  - Verify `cmp -s "$ROOT/$path" "$TMP/$path"`; on mismatch print the path and
    diff (`diff -u | head -40`) and fail.
  - If the marker had `exec`, verify `[[ -x "$TMP/$path" ]]`; fail otherwise.
- On success print exactly: `ok: init.sh templates match repository files`.

**Verify**: `bash -n scripts/check-init.sh && bash scripts/check-init.sh` → exits 0 and prints `ok: init.sh templates match repository files`.

### Step 3: Prove drift detection and sync in a temp copy

In a temporary copy of the repo (copy `init.sh`, `scripts/`, and all files
listed by `ensure_file`; or copy the whole repo excluding `.zig-cache` and
`zig-out`), test both directions:

1. Append a line to `README.md` in the copy. Run `bash scripts/check-init.sh`
   → exits non-zero and reports `README.md`.
2. Run `bash scripts/sync-init.sh` in the copy, then `bash scripts/check-init.sh`
   → exits 0.
3. Do not leave the temp copy inside the repo.

**Verify**: the three commands above behave as stated; then `git status --short` in the real repo shows only plan 001 files.

## Test plan

- No Zig unit tests are needed; the check script is the regression test.
- `scripts/test-regen.sh` will call `bash scripts/check-init.sh` after plan
  002. For this plan, the temp-copy drift test in Step 3 is the self-check for
  the scripts themselves.

## Done criteria

- [ ] `scripts/sync-init.sh` and `scripts/check-init.sh` exist and are executable
- [ ] `bash -n init.sh scripts/sync-init.sh scripts/check-init.sh` exits 0
- [ ] `bash scripts/check-init.sh` exits 0 and prints `ok: init.sh templates match repository files`
- [ ] Running `sync-init.sh` twice leaves `init.sh` byte-identical after the first run
- [ ] Temp-copy drift test: check fails after editing a source file, passes after sync
- [ ] `zig build` and `bash scripts/test-regen.sh` still exit 0
- [ ] No files outside the in-scope list are modified (`git status`)
- [ ] `plans/README.md` status row updated

## STOP conditions

Stop and report back (do not improvise) if:

- The `ensure_file` heredoc markers in `init.sh` differ from the excerpt or
  there is an embedded file not listed above.
- The temp-init run prompts for input or creates files outside the temp dir.
- A sync operation would drop the `exec` mode or alter the static wrapper.
- A verification fails twice after a reasonable fix attempt.

## Maintenance notes

- After editing any embedded file (`build.zig`, `build.zig.zon`, `src/*`,
  `include/*`, `scripts/*`, `README.md`, `.gitignore`), run
  `bash scripts/sync-init.sh` and `bash scripts/check-init.sh`.
- If a new embedded file is added, add an `ensure_file` block to `init.sh`
  first (with placeholder body and correct `exec` marker), then run sync.
- Reviewer should confirm `init.sh` diff contains only embedded bodies matching
  the repo files and that the check script fails on a deliberately stale copy.
