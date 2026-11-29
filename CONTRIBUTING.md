# Contributing to Folio

Folio was built for one scanner, the **Canon imageFORMULA DR-C225 II**, and is being extended to network flatbeds (eSCL/AirScan, starting with an Epson L3250). Many other scanners may already work, because Folio's USB path uses SANE and its network path uses Apple's ImageCaptureCore. **The most valuable contribution is a compatibility report for your scanner.**

## Report a scanner (works or doesn't)

1. Install Folio, plug in or connect your scanner, and open the app.
2. In Terminal, run `"/Applications/Folio.app/Contents/MacOS/folio-cli" list` and `… status`.
3. Try one scan per mode (Color, Grayscale, Black & White) and one double-sided scan if your scanner has duplex.
4. Open an issue with the **Scanner report** template, including the output from step 2, what worked, what failed, and screenshots with nothing sensitive in them.

## Code contributions

- Swift 6, SwiftPM. `cd app && swift build -c release && swift test`. See `docs/BUILDING.md`.
- Keep the UI accessible: use `scaledFont(…)` for every text style, so the app zoom (⌘+/⌘−) keeps working, and keep hit areas at least 28 pt.
- New scanner backends: keep scanner I/O in `ScanCore`, return `ScanFrame`s, and let `PageProcessor` do the rest.
- Never commit scans of real documents to the repository.

## How this project is made

Folio is **vibe-coded**: the code was written with Claude Opus 5.5 (Anthropic) in Claude Code, directed, tested on real hardware and designed by Carlos, who is responsible for the product, design and layout. Human review of contributions is welcome and encouraged.
