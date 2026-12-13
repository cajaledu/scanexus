# Third-party notices

Scanexus's own code is released under the MIT License (see [LICENSE](LICENSE)). Scanexus builds on the components below. Each one keeps its own licence. The full licence texts are in [`licenses/`](licenses/) and are copied into `Scanexus.app/Contents/Resources/Licenses/` by `app/build-app.sh`.

| Component | Version | How Scanexus uses it | Licence |
|---|---|---|---|
| [SANE backends](https://gitlab.com/sane-project/backends): `canon_dr` backend, `sane_strstatus`, and the `sanei` helpers `init_debug`, `constrain_value`, `config`, `config2`, `usb`, `scsi`, `magic` | Upstream commit `7bf6abe2bd1b1cb916aa87b6a377a7ee70313eb3` plus the patches in [`third_party/sane-patches/`](third_party/sane-patches/) | Built from source by `tools/build-sane.sh` and **statically linked** into `Scanexus` and `scanexus-cli` | GPL-2.0-or-later **with the SANE linking exception** (stated at the top of each of those source files; see `licenses/SANE-LICENSE.txt` and `licenses/SANE-COPYING-GPL-2.0.txt`). Scanexus's patches are offered under the same terms, exception included. |
| [libusb](https://libusb.info) | as built (recorded in `SANE-BUILD-INFO.txt` inside the app) | USB access. **Dynamically linked**; `build-app.sh` copies `libusb-1.0.0.dylib` into the app bundle | LGPL-2.1-or-later (`licenses/libusb-COPYING-LGPL-2.1.txt`) |
| [libjpeg-turbo](https://libjpeg-turbo.org) | as built (recorded in `SANE-BUILD-INFO.txt` inside the app) | JPEG support used by the SANE backend. **Dynamically linked**; copied into the app bundle | IJG License, Modified (3-clause) BSD License and zlib License (`licenses/libjpeg-turbo-LICENSE.md`) |
| [Tesseract OCR](https://github.com/tesseract-ocr/tesseract) | Not bundled | Optional fallback for orientation and text recognition when Apple Vision is unavailable. Used only if the user installed it (for example `brew install tesseract`); Scanexus runs it as a separate program | Apache-2.0 |
| Apple frameworks (SwiftUI, AppKit, Vision, Core Image, PDFKit, ImageCaptureCore, FoundationModels) | Part of macOS | System frameworks | Apple's macOS licence. They are not redistributed by Scanexus. |

## What is *not* included

- **No LGPL code from SANE's `lib/`.** SANE's `lib/md5.c` (LGPL-2.1-or-later) is not built into Scanexus's archive. A linker map of both executables confirmed it was never pulled in.
- **No vendor software.** Scanexus contains no code, firmware, drivers, binaries, images or logos from any scanner manufacturer, and it does not need any manufacturer software installed.

## Source for binary releases (SANE)

The modified SANE backend is GPL-2.0-or-later. Anyone who distributes a Scanexus binary must also offer the **complete corresponding source** of the SANE code inside it. For Scanexus that means:

1. The pinned upstream revision (above) and the patches in `third_party/sane-patches/`.
2. The build script `tools/build-sane.sh` with its configure options.
3. A source archive created by `tools/sane-source-bundle.sh` (the patched SANE tree, the patches, the build script and `BUILD-INFO.txt`). It must be attached to every binary release, next to the app.

libusb is LGPL-2.1: it is shipped as a separate, replaceable dynamic library, unmodified, and its source is available from the libusb project at the version listed. Releases should link to that exact source archive.

## Trademarks

"Canon" and "imageFORMULA" are trademarks of Canon Inc. Other product names are trademarks of their respective owners. Scanexus is an independent project. It is not affiliated with, endorsed by or sponsored by Canon or any other scanner manufacturer. Product names are used only to describe compatibility.

## Naming logic

The file-name builder is adapted from an earlier MIT-licensed project by the same author.
