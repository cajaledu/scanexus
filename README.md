<p align="center"><img src="branding/folio-icon-1024.png" width="128" alt="Folio icon"></p>

<h1 align="center">Folio</h1>
<p align="center"><b>Native document and photo scanning for Mac.</b><br>Apple silicon · no Rosetta · no vendor apps · open source (MIT)</p>

---

Folio started as a way to keep a **Canon imageFORMULA DR-C225 II** working after macOS drops Rosetta. Canon's software for it is Intel-only, so it stops working once Rosetta is gone. Folio replaces it with a native SwiftUI app built on a patched, statically linked SANE driver, and it is growing to support network flatbed scanners through Apple's ImageCaptureCore.

## What it does

- **Presets in one click.** Each preset stores the scan settings (sides, colour, resolution, clean-up) and the output settings (folder, file name, format, OCR). Double-click a preset, or press the scanner's Start button, to scan.
- **File names that build themselves.** Combine blocks (date in any format, title, running number, time, location, source, preset) with any separator. Tomorrow's scan gets tomorrow's date automatically.
- **Review before saving.** Every page arrives selected. Blank pages arrive unselected. Click a page to include or exclude it, use the big view (Space or the magnifier, arrow keys to move), and drag to reorder.
- **Clean results.**
  - Pages are cropped and straightened, even small receipts fed crooked.
  - Pages are turned upright.
  - Blank pages are detected conservatively: bleed-through is ignored, but writing and stamps are never dropped.
  - Paper is cleaned to white, faded text can be recovered, and black-and-white output is adaptive.
  - PDFs are searchable (Apple Vision OCR, with a Tesseract fallback).
- **Photo mode.** Rotation by faces, auto-enhance, red-eye, noise reduction and colour restoration. Each photo is saved as its own JPEG/HEIC with sequential names, and an optional "photo taken" date is written to EXIF (photo libraries such as Immich place it on the right day).
- **Accessible.** The whole interface zooms with ⌘+ / ⌘− / ⌘0, like a web page, and fits a 13" MacBook Air at its largest text setting.
- **Honest about hardware.** A one-time white-sheet calibration fixes the dim, tinted, striped colour that the open-source driver produces on the DR-C225.

## Scanners

Tested daily with the Canon DR-C225 II. Other scanners may work; see [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md). **If you try Folio with another scanner, please send a [scanner report](CONTRIBUTING.md), whether it works or not.** That is how Folio will learn to support more devices.

## Install / build

See [docs/BUILDING.md](docs/BUILDING.md). Signed and notarized builds are not available yet.

## Credits

- **Product, design and layout:** Carlos ([@cajaledu](https://github.com/cajaledu)).
- **Code:** vibe-coded with **Claude Opus 5.5** (Anthropic) in Claude Code, directed and tested on real hardware by Carlos.
- **Scanner driver:** the [SANE project](https://gitlab.com/sane-project/backends) `canon_dr` backend, with Folio's duplex-grayscale fix (to be offered upstream).

Licence: MIT ([LICENSE](LICENSE)). Third-party components: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
