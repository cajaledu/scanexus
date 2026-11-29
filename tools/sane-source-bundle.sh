#!/bin/zsh
# Writes dist/sane-corresponding-source-<rev>.tar.gz: the exact SANE source Folio's binaries are built from
# (pinned upstream tree with Folio's patches applied), plus the patches, the build script and BUILD-INFO.txt.
# Attach this archive to every binary release (GPL-2.0-or-later obligation). Run tools/build-sane.sh first.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=$ROOT/vendor/sane-backends
REV=$(sed -n 's/^sane_rev=//p' "$ROOT/sane-local/BUILD-INFO.txt")
[[ -n $REV && $(git -C "$SRC" rev-parse HEAD) == "$REV" ]] || { echo "ERROR: run tools/build-sane.sh first"; exit 1; }
OUT=$ROOT/dist; mkdir -p "$OUT"
STAGE=$(mktemp -d); NAME=sane-corresponding-source-${REV:0:12}
mkdir -p "$STAGE/$NAME"
# Upstream tree at the pinned revision, then the same patches the build applied (no build products).
git -C "$SRC" archive --format=tar --prefix=sane-backends/ "$REV" | tar -x -C "$STAGE/$NAME"
for p in "$ROOT"/third_party/sane-patches/*.patch; do (cd "$STAGE/$NAME/sane-backends" && patch -p1 -s < "$p"); done
mkdir -p "$STAGE/$NAME/folio"
cp "$ROOT"/third_party/sane-patches/*.patch "$ROOT/tools/build-sane.sh" "$ROOT/sane-local/BUILD-INFO.txt" "$STAGE/$NAME/folio/"
cat > "$STAGE/$NAME/README.txt" <<TXT
Corresponding source for the SANE code statically linked into Folio.
sane-backends/  upstream https://gitlab.com/sane-project/backends at $REV, with folio/*.patch applied
folio/          the patches, the build script (configure options) and the build record
Licence: GPL-2.0-or-later with the SANE linking exception (see sane-backends/LICENSE and COPYING).
TXT
COPYFILE_DISABLE=1 tar -czf "$OUT/$NAME.tar.gz" -C "$STAGE" "$NAME"
rm -rf "$STAGE"
echo "wrote $OUT/$NAME.tar.gz ($(shasum -a 256 "$OUT/$NAME.tar.gz" | cut -d' ' -f1))"
