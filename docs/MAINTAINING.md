# Maintaining Scanexus

Notes for the maintainer (@cajaledu). Contributors don't need this.

## Protect `main`

Settings → Rules → Rulesets → New branch ruleset, target `main`:

- Restrict deletions; block force pushes.
- Require a pull request before merging: 1 approval, **require review from Code Owners**, dismiss stale approvals on new commits, require conversation resolution.
- Require status checks to pass: `Tree, profiles and DCO` and `Build and test (macOS, Apple silicon)`; require branches to be up to date.
- Bypass list: only the maintainer (for emergencies). No one else gets write access; contributors work from forks.

Also: Settings → General → Pull Requests: allow squash merging only; Settings → Code security: enable private vulnerability reporting, Dependabot alerts and secret scanning.

## Releases

Only the maintainer tags and publishes releases. For each binary release:

1. `tools/build-sane.sh`, then `cd app && swift test && ./build-app.sh` (with `FOLIO_DONATION_URL` once the GitHub Sponsors profile exists).
2. Sign with Developer ID and notarize. The build script signs ad hoc (enough to run from source); a download needs `codesign --options runtime` with a Developer ID, signing each dylib and then the app (not `--deep`), and notarization.
3. `tools/sane-source-bundle.sh` and attach the archive next to the app (GPL obligation), plus a link to the exact libusb source.
4. Update `docs/COMPATIBILITY.md` and profiles with what was tested.

## Donations (GitHub Sponsors)

Donations go through GitHub Sponsors. The app accepts only `https://github.com/sponsors/<username>` (`DonationLink` in ScanCore). Every Sponsor control (Help menu, settings, About, one-time notice) stays hidden until that link is set. When the Sponsors profile is approved:

1. Build with `FOLIO_DONATION_URL=https://github.com/sponsors/<username> ./build-app.sh` (or set `Donation.fallbackURL` in `app/Sources/DRScan/Donation.swift`).
2. In `.github/FUNDING.yml`, uncomment the `github:` line with the username.
3. Replace the "Support the project" paragraph in README.md with the link.

## App name

The public name is **Scanexus** (chosen 2026-11-29; the repository is `cajaledu/scanexus`). It lives in one place: `FOLIO_APP_NAME` / the default in `app/build-app.sh`, written to Info.plist (`CFBundleName`, `CFBundleDisplayName`, executable `Scanexus`, command-line tool `scanexus-cli`), plus `Brand.defaultName` in `app/Sources/DRScan/Theme.swift`. All UI strings use `Brand.name`, so no translation changes are needed to rename. Internal identifiers keep the original project name: the bundle ID `io.github.cajaledu.folio`, the `FOLIO_*` environment variables and the Application Support folder `Folio` (so existing presets and calibration are kept).
