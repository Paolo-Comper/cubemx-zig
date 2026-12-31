#!/usr/bin/env bash
# Verify the archive embedded in init.sh matches repository files, then test
# fresh installation and no-overwrite repair behavior.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INIT="$ROOT/init.sh"
MANIFEST="$ROOT/scripts/init-files.txt"

bash -n "$INIT"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cubemx-zig-init.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

BUNDLE="$TMP/bundle"
mkdir -p "$BUNDLE"
sed -n '/^# __CUBEMX_ZIG_PAYLOAD_BEGIN__$/,/^# __CUBEMX_ZIG_PAYLOAD_END__$/p' "$INIT" \
    | sed '1d;$d' | tr -d '\n' | base64 -d | tar -xzf - -C "$BUNDLE"

mapfile -t files < "$MANIFEST"
for rel in "${files[@]}"; do
    [[ -n "$rel" ]] || continue
    if [[ ! -f "$BUNDLE/$rel" ]]; then
        echo "error: init.sh payload is missing $rel" >&2
        exit 1
    fi
    if ! cmp -s "$ROOT/$rel" "$BUNDLE/$rel"; then
        echo "error: init.sh embedded $rel differs from repository copy" >&2
        diff -u "$ROOT/$rel" "$BUNDLE/$rel" | head -40 >&2 || true
        exit 1
    fi
    if [[ -x "$ROOT/$rel" && ! -x "$BUNDLE/$rel" ]]; then
        echo "error: init.sh payload lost executable mode on $rel" >&2
        exit 1
    fi
done

BUNDLE_FILES="$(cd "$BUNDLE" && find . -type f -printf '%P\n' | sort)"
EXPECTED_FILES="$(printf '%s\n' "${files[@]}" | sort)"
if [[ "$BUNDLE_FILES" != "$EXPECTED_FILES" ]]; then
    echo "error: init.sh payload file list differs from scripts/init-files.txt" >&2
    diff -u <(printf '%s\n' "$EXPECTED_FILES") <(printf '%s\n' "$BUNDLE_FILES") >&2 || true
    exit 1
fi

FRESH="$TMP/fresh"
mkdir -p "$FRESH"
cp "$INIT" "$FRESH/init.sh"
(cd "$FRESH" && bash ./init.sh < /dev/null > /dev/null)

for rel in "${files[@]}"; do
    [[ -n "$rel" ]] || continue
    if ! cmp -s "$ROOT/$rel" "$FRESH/$rel"; then
        echo "error: fresh init.sh produced wrong $rel" >&2
        exit 1
    fi
    if [[ -x "$ROOT/$rel" && ! -x "$FRESH/$rel" ]]; then
        echo "error: fresh init.sh did not make $rel executable" >&2
        exit 1
    fi
done

SENTINEL="keep-me-$RANDOM"
printf '%s\n' "$SENTINEL" > "$FRESH/README.md"
rm "$FRESH/build.zig"
printf 'y\n' | (cd "$FRESH" && bash ./init.sh > /dev/null)
if [[ "$(cat "$FRESH/README.md")" != "$SENTINEL" ]]; then
    echo "error: init.sh overwrote an existing file during repair" >&2
    exit 1
fi
if ! cmp -s "$ROOT/build.zig" "$FRESH/build.zig"; then
    echo "error: init.sh repair did not recreate missing build.zig" >&2
    exit 1
fi

echo "ok: init.sh payload matches repository files and repair preserves existing files"
