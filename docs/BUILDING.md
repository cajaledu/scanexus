# Building Scanexus

Requirements: Apple silicon Mac, macOS 27 or later, Xcode 27 command line tools, Homebrew.

```sh
brew install libusb jpeg-turbo autoconf automake libtool gettext autoconf-archive pkgconf
tools/build-sane.sh      # clones SANE at the pinned commit, applies third_party/sane-patches/, builds sane-local/
cd app
swift build -c release && swift test
./build-app.sh           # → app/dist/Scanexus.app (self-contained: bundles libusb and libjpeg, licences and profiles)
```

`tools/build-sane.sh` stops with an error if SANE is not at the pinned commit or if any patch fails to apply. It prints the SHA-256 of the archive it built and writes `sane-local/BUILD-INFO.txt`, so two builds can be compared.

## Running without a scanner

```sh
FOLIO_SIMULATOR=synthetic open app/dist/Scanexus.app          # synthetic pages
FOLIO_SIMULATOR=/path/to/frames open app/dist/Scanexus.app     # replay PNG/JPEG/TIFF frames (front, back, front, ...)
FOLIO_SIMULATOR=synthetic app/.build/release/drscan-cli probe --scan
```

Never commit scans of real documents. Record frames of blank or printed test pages instead.

## Options

- `brew install tesseract` (plus the language data you need) enables the OCR fallback used when Apple Vision is unavailable.
- `FOLIO_DONATION_URL=https://github.com/sponsors/<username> ./build-app.sh` sets the maintainer's GitHub Sponsors page shown by the app's Sponsor controls. Only GitHub Sponsors links are accepted; without one, all Sponsor controls are hidden.

## Releasing binaries

Builds are ad-hoc signed. A public binary release also needs:

1. A Developer ID signature and notarization.
2. The SANE corresponding source: run `tools/sane-source-bundle.sh` and attach `dist/sane-corresponding-source-*.tar.gz` to the release (GPL-2.0-or-later). See THIRD-PARTY-NOTICES.md.
3. A link to the exact libusb source for the bundled version (LGPL-2.1-or-later).
