# Architecture

Scanexus is a SwiftUI app for macOS on Apple silicon. Scanner input, image processing and the interface are kept apart so that adding a scanner doesn't touch the rest.

```
app/Sources/
  DRScan/            SwiftUI app: windows, settings sidebar, review grid, page editor, menus
  ScanCore/          everything that is not UI
    Adapters/        ScannerAdapter protocol, capabilities, model profiles, simulator, SANE conformance
    Sane.swift       thin Swift wrapper around the SANE C API (statically linked)
    ScanSession.swift  one open SANE device: settings → frames
    NetworkScanner.swift  ImageCaptureCore (AirScan/eSCL, flatbeds, ICA drivers)
    PageProcessor.swift  crop, straighten, rotate, blank detection, OCR
    Enhance.swift, Calibration.swift, PDFWriter.swift, OutputWriter.swift, Naming.swift, DocDetails.swift
  drscan-cli/        scanexus-cli: list, status, probe, scan, process, flatbed tools, LAN server
  CSane/             module map for the SANE headers
profiles/            one JSON file per scanner model (bundled into the app)
third_party/sane-patches/  patches applied to the pinned SANE revision (GPL-2.0-or-later)
tools/build-sane.sh  builds the static SANE library Scanexus links
```

## Data flow

```
ScannerAdapter ──frames──▶ PageProcessor ──pages──▶ review grid ──▶ OutputWriter (PDF / JPEG / HEIC / PNG)
  (SANE, ImageCaptureCore,      (crop, rotate,          (include, reorder,      (file names, folders,
   simulator)                    blank, OCR)             edit)                   searchable PDF)
```

An adapter only has to produce `ScanFrame`s (an image, which side, the resolution). It never crops, rotates or saves.

## Adapters and capabilities

`ScannerAdapter` (in `ScanCore/Adapters/ScannerAdapter.swift`) is what the app needs from any scanner:

| Member | Purpose |
|---|---|
| `identity` | Vendor, model, address, USB id if known |
| `capabilities()` | Sources (feeder, duplex feeder, flatbed), colour modes, resolutions, maximum width and length, Start button, connection, backend |
| `status()` | Counters and model for the status row |
| `pollStartButton()` | Hardware Start button; throws when the scanner disappears |
| `scanBatch(_:applyCalibration:onFrame:)` | Scans until the feeder is empty (or once on a flatbed) |
| `cancel()`, `close()` | Stop and release the device |

Today:

- **SANE** (`ScanSession`): USB scanners through SANE backends. Scanexus builds only `canon_dr` for now.
- **ImageCaptureCore** (`NetworkScanner`): network and flatbed scanners that macOS supports (AirScan/eSCL, ICA drivers). It is driven by the flatbed path of the app and will move behind `ScannerAdapter` next.
- **Simulator** (`SimulatedScanner`): replays frames from a folder or draws synthetic pages. `FOLIO_SIMULATOR=synthetic` or `FOLIO_SIMULATOR=/path`.

The intended design is that the UI reads capabilities instead of checking model names (for example, show "Sides" only when `hasDuplex` is true). **That is not done yet:** today the app reads no capabilities, so a new adapter or profile does not change what the interface offers; `scanexus-cli probe` is the only reader.

## Model profiles

A profile (`profiles/<vendor>/<model>.json`) holds facts about one model that the driver can't report, or reports wrongly: how pages travel through the feeder, a corrected maximum length or resolution list, what was tested and by whom. The template is in `profiles/_template/`. Matching prefers a USB id, then the longest matching model name.

Today a profile is a compatibility record: it documents what was tested and by whom, and the tests check that it is valid, but the app does not yet change its behaviour from a profile. A scanner that SANE or ImageCaptureCore already drives may work with no code change; the profile and the scanner report tell the next person what to expect.

## Adding a SANE backend

1. Add the backend to `BACKENDS=` and its object files to the `ar` line in `tools/build-sane.sh`, check each source file's licence header for the SANE linking exception, and update THIRD-PARTY-NOTICES.md.
2. Add it to the embedded `dll.conf` (and its `.conf`) in `ScanCore/Sane.swift`, which writes the SANE configuration at run time.
3. Add a model profile and test with `scanexus-cli probe --scan` and the app.
4. If the backend needs a fix, put it in `third_party/sane-patches/` as a separate, explained patch, and offer it upstream to SANE.

## What is deliberately not here

- No vendor code, drivers, firmware or reverse-engineered vendor protocols. See the provenance policy in CONTRIBUTING.md.
- No network services by default. `scanexus-cli serve` is an opt-in LAN tool.

## Extension points for local builds

A few hooks let a maintainer's local build add behaviour without changing shared files: `DriverHooks` (ScanCore: run before a USB scanner is opened, feeder page limit), `AppExtensions` (extra feeder rows in the settings, over-length message) and `LocalExtensions.register` (called once at startup). `tools/build-sane.sh` also applies extra SANE patches from `SANE_EXTRA_PATCHES`, and `app/build-app.sh` takes `FOLIO_DISPLAY_NAME`. In this repository all of them are empty, and `tools/check-tree.sh` fails if anything is registered or local-only paths are committed.

## Review grid: blank-page filter

The grid shows *With content* (default), *All* or *Blank* pages (`BlankFilter` in ScanCore; default in Settings › Scanning, the control above the grid changes only the current session). Hidden pages are blank **and** unselected, so nothing that will be saved is ever out of sight; they stay in the batch and come back with *All* or *Blank*. Numbers on the thumbnails are the original scan positions (1, 3, 5… when the blank backs 2, 4, 6 are hidden). Rows, bands, arrow keys, All/None/Invert and drag-and-drop work on the pages in view; a drop places the page next to the visible target in the full batch order, and hidden pages keep their place relative to the others.
