# Contributing to Scanexus

Thanks for helping. The most useful contributions, in order:

1. **Scanner reports.** Tell us whether Scanexus works with your scanner.
2. **Model profiles.** A small JSON file for a scanner that already works through SANE or AirScan.
3. **Adapters and SANE backends** for scanners that don't work yet.
4. Bug fixes, translations and documentation.

The product, design and interface are maintained by Carlos (@cajaledu), who reviews and merges pull requests and makes releases. Please open an issue before large UI changes so we can agree on the design first.

## How this project is made

Scanexus is **vibe coded**: most of the code was written with AI (Claude, by Anthropic) and directed, reviewed and tested by a human. AI-assisted contributions are welcome under the same rules as any other: you must understand what you submit, test it, and be able to sign off on it (see DCO below). Say in the pull request if AI wrote a significant part.

## 1. Report a scanner

1. Build or install Scanexus and connect your scanner.
2. Run `scanexus-cli probe -o report.json` (read-only: it records capabilities and driver options, never images or document text). Add `--scan` to also feed one blank sheet and record frame sizes.
3. In the app, try what your scanner supports: colour, grey, black-and-white, double-sided, flatbed.
4. Open a **Scanner report** issue and attach `report.json`. Screenshots are welcome; never include sensitive documents.

## 2. Add a model profile

1. Copy `profiles/_template/vendor-model.json` to `profiles/<vendor>/<model>.json` (lowercase, hyphens).
2. Fill in only what you observed with your own scanner. Today a profile is a compatibility record that `scanexus-cli probe` and the tests read; the app does not yet change its behaviour from it (see docs/ARCHITECTURE.md). Use `"status": "tested"` only for features you actually tried.
3. Run `cd app && swift test` (the tests check every profile).
4. Open a pull request with your probe report attached.

## 3. Code

- Swift 6 toolchain (the package is built in Swift 5 language mode), SwiftPM, macOS 27+ on Apple silicon. See [docs/BUILDING.md](docs/BUILDING.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
- Scanner I/O goes in an adapter that returns `ScanFrame`s; `PageProcessor` does the rest.
- Tests must pass without hardware. Use `SimulatedScanner` for anything that would need a scanner.
- Keep the UI accessible: use `scaledFont(…)` for text so the app zoom keeps working, and keep hit areas at least 28 pt.
- New user-facing strings need Spanish too: edit `app/l10n/es.py` and run `python3 app/l10n/gen.py`.
- Never commit scans of real documents, personal data, local paths, or build products.

## Provenance policy (required)

Scanexus must stay free of code and knowledge that we have no right to use. We **do not accept** contributions that:

- copy, translate or adapt code from proprietary drivers, SDKs or apps;
- are based on **disassembling, decompiling or otherwise reverse engineering** proprietary drivers or firmware, or on information obtained that way;
- include vendor binaries, firmware, icons, logos or screenshots of vendor software;
- break a licence or terms of use you agreed to.

Acceptable sources: public standards (SANE API, eSCL/AirScan, TWAIN specification, USB classes), published vendor documentation and manuals, existing open-source code under a compatible licence (with attribution), and what your own scanner reports through documented interfaces.

When you contribute support for a device, say in the pull request where the information came from. If you are unsure, ask in an issue first.

## Developer Certificate of Origin (DCO)

Every commit must be signed off, which certifies the [Developer Certificate of Origin 1.1](DCO): you wrote the change or have the right to submit it under the project's licence.

```sh
git commit -s -m "Add profile for Vendor Model"
```

This adds `Signed-off-by: Your Name <you@example.com>` to the commit. Pull requests with unsigned commits can't be merged. Licences: your contribution is MIT, except changes to SANE code in `third_party/sane-patches/`, which stay GPL-2.0-or-later with the SANE linking exception.

## Review and merging

- Pull requests need a passing CI run and an approval from a code owner (see `.github/CODEOWNERS`).
- The maintainer may ask for changes to fit the design, or decline features that don't fit the product.
- Releases are made by the maintainer only.

## Conduct

Be kind and specific. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
