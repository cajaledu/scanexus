# Maintaining Folio

Notes for the maintainer (@cajaledu). Contributors don't need this.

## Protect `main` (do this before making the repository public)

Settings → Rules → Rulesets → New branch ruleset, target `main`:

- Restrict deletions; block force pushes.
- Require a pull request before merging: 1 approval, **require review from Code Owners**, dismiss stale approvals on new commits, require conversation resolution.
- Require status checks to pass: `Tree, profiles and DCO` and `Build and test (macOS, Apple silicon)`; require branches to be up to date.
- Bypass list: only the maintainer (for emergencies). No one else gets write access; contributors work from forks.

Also: Settings → General → Pull Requests: allow squash merging only; Settings → Code security: enable private vulnerability reporting, Dependabot alerts and secret scanning.

## Releases

Only the maintainer tags and publishes releases. For each binary release:

1. `tools/build-sane.sh`, then `cd app && swift test && ./build-app.sh` (with `FOLIO_DONATION_URL` if the link exists).
2. Sign with Developer ID and notarize.
3. `tools/sane-source-bundle.sh` and attach the archive next to the app (GPL obligation), plus a link to the exact libusb source.
4. Update `docs/COMPATIBILITY.md` and profiles with what was tested.

## Donations

The link lives in one place: `FOLIO_DONATION_URL` at build time (or `Donation.fallbackURL` in `app/Sources/DRScan/Donation.swift`). When it exists, also add `.github/FUNDING.yml`:

```yaml
custom: ["https://the-donation-link"]
```

and replace the "Support the project" paragraph in README.md with the link.

## App name (placeholder)

The public name is not final. It lives in one place: `FOLIO_APP_NAME` when running `app/build-app.sh` (default `Folio`), written to Info.plist as `CFBundleName`/`CFBundleDisplayName`. All UI strings use `Brand.name`, so no translation changes are needed. When the name is final, also update the default in `app/Sources/DRScan/Theme.swift` (`Brand.defaultName`) and `build-app.sh`, the README title and the repository description. The Application Support folder stays `Folio` so existing presets and calibration are kept.
