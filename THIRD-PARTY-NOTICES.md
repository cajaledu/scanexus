# Third-party software

Folio's own code is MIT-licensed (see LICENSE). It builds on:

| Component | Use | Licence |
|---|---|---|
| [SANE backends](https://gitlab.com/sane-project/backends), `canon_dr` backend and `sanei` helpers | Statically linked scanner driver for Canon DR-series scanners. Folio applies a patch (`patches/`) fixing a heap overflow in duplex grayscale scanning | GPL-2.0-or-later **with the SANE linking exception**. The SANE sources and Folio's patch remain under that licence; the source is fetched by `tools/build-sane.sh` |
| [libusb](https://libusb.info) | USB access (bundled dynamic library) | LGPL-2.1-or-later |
| [libjpeg-turbo](https://libjpeg-turbo.org) | JPEG support in the SANE backend (bundled dynamic library) | IJG / BSD-style |
| [Tesseract](https://github.com/tesseract-ocr/tesseract) (optional, not bundled) | Fallback orientation detection and OCR when Apple Vision is unavailable; used only if installed (e.g. `brew install tesseract`) | Apache-2.0 |
| Naming logic | Ported from ImmiFlow (by Carlos, MIT) | MIT |

Apple frameworks (SwiftUI, Vision, Core Image, PDFKit/Quartz, ImageCaptureCore) are part of macOS.
