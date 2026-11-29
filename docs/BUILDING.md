# Building Folio

Requirements: Apple silicon Mac, macOS 27 or newer, Xcode 27 command-line tools, Homebrew.

```sh
brew install libusb jpeg-turbo autoconf automake libtool gettext autoconf-archive pkgconf
tools/build-sane.sh      # fetches SANE, applies patches/, builds sane-local/lib/libsane-drscan.a (canon_dr only)
cd app
swift build -c release && swift test
./build-app.sh           # → app/dist/Folio.app (self-contained: bundles libusb and libjpeg)
```

Optional: `brew install tesseract` (and its Spanish data) for the OCR fallback used when Apple Vision is unavailable.

The app is ad-hoc signed. To share builds publicly it should be signed with a Developer ID and notarized; that is not set up yet.
