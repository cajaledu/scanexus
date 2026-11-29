#!/bin/zsh
# Builds the static SANE library Folio links (canon_dr backend only) into ../sane-local.
#
# - SANE is pinned to one upstream commit (SANE_REV). The build stops if the checkout is not at that commit.
# - Every patch in third_party/sane-patches/ must apply cleanly, in order. Any failure stops the build.
# - The archive is written with deterministic member headers (ZERO_AR_DATE) and its SHA-256 is printed,
#   so two builds on the same toolchain can be compared.
#
# The patched SANE source used for a build is kept in vendor/sane-backends (git-ignored). To produce the
# "corresponding source" for a binary release, run tools/sane-source-bundle.sh after this script.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SANE_URL=https://gitlab.com/sane-project/backends.git
SANE_REV=7bf6abe2bd1b1cb916aa87b6a377a7ee70313eb3
SRC=$ROOT/vendor/sane-backends
OUT=$ROOT/sane-local
PATCHES=("$ROOT"/third_party/sane-patches/*.patch)
# Local builds may add their own patches after the shipped ones (applied in name order, same failure rules).
if [[ -n ${SANE_EXTRA_PATCHES:-} ]]; then PATCHES+=("$SANE_EXTRA_PATCHES"/*.patch(N)); fi
BREW=${HOMEBREW_PREFIX:-/opt/homebrew}
export PATH="$BREW/opt/gettext/bin:$BREW/opt/libtool/libexec/gnubin:$PATH"
export ZERO_AR_DATE=1 LC_ALL=C
# Build SANE for the same minimum macOS as the app (Package.swift), so the linker doesn't warn and the
# objects run on every macOS the app supports.
export MACOSX_DEPLOYMENT_TARGET=$(sed -nE 's/.*\.macOS\("([0-9.]+)"\).*/\1/p' "$ROOT/app/Package.swift" | head -1)
[[ -n $MACOSX_DEPLOYMENT_TARGET ]] || { echo "ERROR: could not read the minimum macOS from app/Package.swift" >&2; exit 1; }

if [[ ! -d $SRC/.git ]]; then
  git clone --quiet "$SANE_URL" "$SRC"
fi
cd "$SRC"
# Always start from a clean tree at the pinned commit, so patches are applied exactly once.
git fetch --quiet origin "$SANE_REV" 2>/dev/null || true
git checkout --quiet --force "$SANE_REV"
git clean --quiet -fdx
git reset --quiet --hard "$SANE_REV"
[[ $(git rev-parse HEAD) == "$SANE_REV" ]] || { echo "ERROR: SANE is not at $SANE_REV" >&2; exit 1; }

for p in "${PATCHES[@]}"; do
  if ! git apply --check "$p"; then
    echo "ERROR: patch does not apply to SANE $SANE_REV: $(basename "$p")" >&2
    exit 1
  fi
  git apply "$p"
  echo "applied $(basename "$p")"
done

./autogen.sh >/dev/null 2>&1
./configure --prefix="$OUT" BACKENDS="canon_dr" --disable-locking --without-snmp --without-avahi --without-libcurl \
  --without-poppler-glib --without-usb-record-replay --disable-nls CFLAGS="-O2" \
  CPPFLAGS="-I$BREW/include" LDFLAGS="-L$BREW/lib" >/dev/null
for d in lib sanei backend; do make -j8 -C $d >/dev/null; done

# Only the objects Folio needs: the canon_dr backend, sane_strstatus and seven sanei helpers.
# lib/ (only md5.c, LGPL-2.1+, used by SANE's network authentication) is not needed and is deliberately left out.
mkdir -p "$OUT/lib" "$OUT/include/sane"
rm -f "$OUT/lib/libsane-drscan.a"
ar rcs "$OUT/lib/libsane-drscan.a" backend/.libs/libcanon_dr_la-canon_dr.o backend/.libs/libsane_canon_dr_la-canon_dr-s.o \
  backend/.libs/sane_strstatus.o sanei/.libs/sanei_{init_debug,constrain_value,config,config2,usb,scsi,magic}.o
cp include/sane/sane.h include/sane/saneopts.h "$OUT/include/sane/"
{
  echo "sane_url=$SANE_URL"
  echo "sane_rev=$SANE_REV"
  for p in "${PATCHES[@]}"; do echo "patch=$(basename "$p") sha256=$(shasum -a 256 "$p" | cut -d' ' -f1)"; done
  echo "archive_sha256=$(shasum -a 256 "$OUT/lib/libsane-drscan.a" | cut -d' ' -f1)"
  echo "members=$(ar t "$OUT/lib/libsane-drscan.a" | tr '\n' ' ')"
} > "$OUT/BUILD-INFO.txt"
cat "$OUT/BUILD-INFO.txt"
echo "built $OUT/lib/libsane-drscan.a"
