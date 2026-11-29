# Scanner compatibility

| Scanner | Connection | Status | Notes |
|---|---|---|---|
| Canon imageFORMULA DR-C225 II (0x1083:0x1658) | USB | ✅ Tested daily | ADF, duplex, colour/grey/B&W, 150–600 dpi, start button. Needs Folio's SANE patch for duplex grayscale (included). Colour needs a one-time white-sheet calibration (More → Calibrate…) |
| Canon imageFORMULA DR-C225 (original) | USB | 🟡 Expected to work | Same USB ID and SANE entry as the II |
| Epson L3250 Series | Network (AirScan via ImageCaptureCore) | 🟡 Scanning works; edge detection tested on synthetic scenes only | Flatbed, 75–1200 dpi colour/grey/B&W, ~25 s at 300 dpi colour. Corner editor with snapping (hold ⌘ to place freely); several photos are split automatically in Photo mode |
| Other SANE-supported USB scanners | USB | ❓ Untested | Folio currently links only the `canon_dr` backend; adding more backends is a good first contribution |
| Other AirScan/eSCL network scanners | Network | ❓ Untested | Should work through ImageCaptureCore once the flatbed path ships |

Please add your scanner with a [scanner report](../.github/ISSUE_TEMPLATE/scanner_report.yml).
