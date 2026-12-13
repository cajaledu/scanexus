<p align="center"><img src="branding/folio-icon-1024.png" width="128" alt="Scanexus icon"></p>

<h1 align="center">Scanexus</h1>
<p align="center"><b>Native document and photo scanning for Mac.</b><br>Apple silicon · no Rosetta · no vendor apps · MIT</p>

> **Vibe coded.** Scanexus was written with AI (Claude, by Anthropic, in Claude Code). Carlos ([@cajaledu](https://github.com/cajaledu)) designed it, directed the work, and tests every release on real scanners. Review the code like you would any young project, and please report what you find.

---

<p align="center"><img src="docs/images/review-grid.png" width="860" alt="Scanexus main window: a scanned batch in the review grid"></p>
<p align="center"><img src="docs/images/big-view.png" width="860" alt="Scanexus big view with the page inspector, showing a made-up invoice"></p>
<p align="center"><sub>Screenshots use the built-in simulator and an invented invoice. No real documents.</sub></p>

---

## Why Scanexus exists

Apple has announced that Rosetta 2, which lets Apple silicon Macs run Intel apps, stops being generally available after macOS 27. Many document scanners that still work fine only have Intel drivers and apps. On macOS 28 those scanners lose their software.

Scanexus started as a way to keep one such scanner, a Canon imageFORMULA DR-C225 II, working without Rosetta. It is a native SwiftUI app that talks to the scanner through the open-source [SANE](https://gitlab.com/sane-project/backends) driver, built into the app. It doesn't need the manufacturer's software.

The interface isn't tied to old hardware. It also works with network and flatbed scanners that macOS already supports (AirScan/eSCL, through Apple's ImageCaptureCore). The goal is one modern, focused scanning app for many scanners, old and new.

## What it does

- **Presets.** Each preset stores scan settings (sides, colour, resolution, clean-up) and output settings (folder, file name, format, OCR). Double-click a preset, or press the scanner's Start button, to scan.
- **File names that build themselves.** Combine blocks such as the date in any format, a title, a running number, the time, the source or the preset, with any separator. On macOS with Apple Intelligence, Scanexus can also read details from the page (supplier, document date, number, total) on the device.
- **Reads the document.** With Apple Intelligence, "Read from document" fills in the document date and number (and supplier and total) on the device, and shows exactly what it found.
- **Open files from Finder.** Drop or "Open With" PDFs and images from the Dock or Finder to process them like scans.
- **Review before saving.** Pages arrive selected and blank pages arrive unselected. Click to include or exclude, open a big view with Space, drag to reorder.
- **Clean pages.** Crop and straighten (including small receipts fed crooked), turn pages upright, detect blank pages without dropping faint writing, clean the paper to white, recover faded text, and make searchable PDFs with Apple Vision OCR.
- **Photo mode.** Auto-enhance, red-eye and noise reduction. Each photo is saved as its own JPEG or HEIC, with an optional "date taken" written to EXIF.
- **Import.** Drop PDFs and images on the window to process them like scans.
- **Accessible.** The whole interface zooms with ⌘+ / ⌘− / ⌘0, and the page grid, the corner editor and the file-name blocks have VoiceOver names and actions. Not every control has been tried with VoiceOver yet; reports are welcome. English and Spanish.

## Scanners

| Scanner | Connection | Status |
|---|---|---|
| Canon imageFORMULA DR-C225 II | USB | ✅ Tested: feeder, duplex, colour / grey / black-and-white, 150–600 dpi, Start button, pages up to about 14 in (356 mm) |
| Canon imageFORMULA DR-C225 (original) | USB | 🟡 Expected to work (same driver entry), not tested |
| Epson L3250 | Network (AirScan) | 🟡 Flatbed scanning works; automatic edge detection tested on synthetic scenes |
| Other SANE or AirScan scanners | USB / network | ❓ Untested. Scanexus builds only SANE's `canon_dr` backend today; adding backends is the next step |

**Long documents.** The DR-C225 II has a long-document mode (up to 3 m, according to Canon's manual). This version of Scanexus doesn't include it: pages are limited to the scanner's standard length of about 14 in. Support may come later as an optional feature.

Details: [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md).

### Help Scanexus support your scanner

The most useful contribution is a report from your scanner, whether it works or not:

```sh
"/Applications/Scanexus.app/Contents/MacOS/scanexus-cli" probe -o my-scanner.json
```

`probe` is read-only. It records what the scanner says it can do and which driver options it exposes, never images or document text. Attach the file to a [scanner report](../../issues/new?template=scanner_report.yml). If you write code, adding a model profile (a compatibility record only: the app does not read profiles) or an adapter is explained in [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Install and build

Scanexus needs an Apple silicon Mac with macOS 27 or later. There are no signed downloads yet, so build it from source: see [docs/BUILDING.md](docs/BUILDING.md). You can try the whole app without a scanner using the built-in simulator (`FOLIO_SIMULATOR=synthetic`).

## Support the project

Scanexus is free. Once the maintainer's GitHub Sponsors profile is ready, a Sponsor link will appear here and in the app's Help menu. Code, scanner reports and translations help just as much.

## Licence and trademarks

Scanexus's own code is MIT-licensed ([LICENSE](LICENSE)). It includes SANE code under GPL-2.0-or-later with the SANE linking exception, and bundles libusb (LGPL-2.1-or-later) and libjpeg-turbo. See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

Scanexus is an independent project. It is not affiliated with, endorsed by or sponsored by Canon, Epson or any other scanner maker. Canon, imageFORMULA and Epson are trademarks of their respective owners and are used here only to describe compatibility.
