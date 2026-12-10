#!/bin/sh
# Repository hygiene, run by CI on every pull request: no binaries, bytecode, documents or local paths,
# every model profile is valid JSON, and the SANE patches carry their base revision and licence.
set -eu
cd "$(dirname "$0")/.."
fail=0
files=$(git ls-files)
bad=$(printf '%s\n' "$files" | grep -Ei '\.(pyc|o|a|dylib|so|pdf|dis|app|zip|dmg|raw|heic|tiff?)$' || true)
[ -z "$bad" ] || { echo "Not allowed in the repository:"; echo "$bad"; fail=1; }
# Images live only where the project keeps its own artwork and screenshots. A scan of a real document must never
# be committed, whatever its format.
imgs=$(printf '%s\n' "$files" | grep -Ei '\.(png|jpe?g|gif|webp|bmp|icns)$' | grep -Ev '^(branding/|docs/images/)' || true)
[ -z "$imgs" ] || { echo "Images outside branding/ and docs/images/:"; echo "$imgs"; fail=1; }
list=$(mktemp); printf '%s\n' "$files" > "$list"
while IFS= read -r f; do          # one name per line, so names with spaces are checked too
  [ -f "$f" ] || continue
  case "$(file -b "$f")" in *Mach-O*|*ELF*) echo "Compiled binary: $f"; fail=1;; esac
  size=$(wc -c < "$f")
  [ "$size" -le 2000000 ] || { echo "File over 2 MB: $f"; fail=1; }
done < "$list"
rm -f "$list"
paths=$(git grep -nIE '/Users/[A-Za-z]|/home/[a-z]+/' -- ':!tools/check-tree.sh' || true)
[ -z "$paths" ] || { echo "Local paths:"; echo "$paths"; fail=1; }
for p in $(git ls-files 'profiles/*.json'); do
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert all(k in d for k in ("id","displayName","kind","connection","adapter","match","status")), "missing keys"' "$p" \
    || { echo "Invalid profile: $p"; fail=1; }
done
for p in $(git ls-files 'third_party/sane-patches/*.patch'); do
  grep -q '^Base: sane-project/backends [0-9a-f]\{40\}' "$p" && grep -q '^License: GPL-2.0-or-later' "$p" \
    || { echo "Patch without Base:/License: header: $p"; fail=1; }
done
# Local-build extension points must stay empty in this repository.
grep -q 'LOCAL-EXTENSIONS-STUB' app/Sources/DRScan/LocalExtensions.swift && grep -q 'static func register(_ model: ScannerModel) {}' app/Sources/DRScan/LocalExtensions.swift \
  || { echo "app/Sources/DRScan/LocalExtensions.swift must stay the empty stub"; fail=1; }
if git grep -nE 'DriverHooks\.(willOpenUSBScanner|feederPageLimitInches) *(\+=|=|\.append)' -- app/Sources | grep -v 'app/Sources/ScanCore/DriverHooks.swift'; then
  echo "DriverHooks must not be registered in this repository"; fail=1
fi
private=$(printf '%s\n' "$files" | grep -E '^(private/|app/Sources/DRScan/Private/)' || true)
[ -z "$private" ] || { echo "Local-only paths must not be committed here:"; echo "$private"; fail=1; }
[ $fail -eq 0 ] && echo "tree OK"
exit $fail
