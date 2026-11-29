# Scanner compatibility

Status comes from model profiles in [`profiles/`](../profiles/) and from scanner reports. Only list what someone tested on their own scanner.

| Scanner | Connection | Status | Notes |
|---|---|---|---|
| Canon imageFORMULA DR-C225 II (USB 1083:1658) | USB (SANE `canon_dr`) | ✅ Tested | Feeder, duplex, colour / grey / black-and-white, 150–600 dpi, Start button, automatic length detection, pages up to about 14 in (356 mm). Colour needs a one-time white-sheet calibration (More → Calibrate…). Grey duplex needs Scanexus's SANE fix (included). |
| Canon imageFORMULA DR-C225 (original) | USB (SANE `canon_dr`) | 🟡 Expected | Same USB id and SANE entry as the II. Not tested. |
| Epson L3250 Series | Network (AirScan via ImageCaptureCore) | 🟡 Partial | Flatbed, 75–1200 dpi colour / grey / black-and-white. Edge detection tested on synthetic scenes; the corner editor covers the rest. Several photos on the glass are split automatically in Photo mode. |
| Other scanners handled by SANE's `canon_dr` backend | USB | ❓ Untested | They may work, because the same backend is built in. Please send a report. |
| Other SANE-supported USB scanners | USB | ❓ Not built yet | Scanexus builds only `canon_dr` today. Adding a backend is a good first code contribution (see CONTRIBUTING.md). |
| Other AirScan/eSCL network scanners | Network | ❓ Untested | Should appear in the scanner picker through ImageCaptureCore. |

**Not in this version:** the DR-C225 II long-document mode (pages longer than about 14 in). Canon documents that mode for its own software; Scanexus may add it later as an optional feature.

To add your scanner, run `scanexus-cli probe -o report.json` and open a scanner report issue.
