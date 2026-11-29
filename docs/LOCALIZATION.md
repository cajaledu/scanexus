# Localization

Scanexus ships in **English** (development language) and **Spanish**. The language follows macOS by default.

## How strings are organised

- **Keys are the English source text**, exactly as written in the code. Interpolations become printf placeholders:
  text → `%@`, integers → `%lld`. Example: `Text("Page \(i) of \(n)")` → key `"Page %lld of %lld"`.
- **SwiftUI literals** (`Text("…")`, `Button("…")`, `Toggle`, `Picker`, `Label`, `.help("…")`, `LabeledContent`, …)
  are `LocalizedStringKey`s and are looked up automatically. Helpers that forward a title take `LocalizedStringKey`
  (`SectionHeader(title:)`, `AboutView.credit`, `info(_:_:)`, `photoToggle`).
- **Computed strings** (model `message` / `errorMessage`, enum labels, help texts, window titles) use
  `String(localized: "…")`. A `String` passed to `Text(_:)` is shown verbatim, so it must already be localized.
- **ScanCore** (enum `label`/`help`, `NamingToken.title/help`, `SaneError`, `NetworkScannerError`, default preset
  names, `ScanSettings.summary`) uses `String(localized: "…", bundle: .main)`. At runtime `Bundle.main` is
  `Scanexus.app`, so the core library resolves the same tables as the UI. In `swift test` (no bundle) the English key is
  returned, which is what the tests expect.
- **Plurals** use `Localizable.stringsdict` with one `%lld` per key (e.g. `"%lld pages"`, `"Discarded %lld pages"`).
  Sentences with several values are composed from single-plural pieces (`"Saved %@ (%@)"` + `"%lld pages"`), which keeps
  every stringsdict entry trivial.

Files:

| File | Role |
| --- | --- |
| `app/l10n/es.py` | **Source of truth** for translations: `ES` (plain strings) and `PLURALS` (one/other forms for en and es). |
| `app/l10n/gen.py` | Writes `app/Resources/{en,es}.lproj/Localizable.strings` and `.stringsdict`; `--check` compares with the code. |
| `app/Resources/*.lproj/` | Generated tables. Copied into `Scanexus.app/Contents/Resources/` by `app/build-app.sh`. |

`build-app.sh` also writes `CFBundleDevelopmentRegion = en` and `CFBundleLocalizations = [en, es]` into Info.plist,
which is what makes macOS offer Scanexus in System Settings → General → Language & Region → Applications.

Not translated on purpose: the product name, file-name tokens (`{date}`, `{title}`…) and date patterns, language names
in the OCR menu (shown in their own language), scanner model names, the monospaced per-page diagnostic line in the
inspector (`page.info`, developer output), log lines, CLI output, and fallback file names (`Scan yyyy-MM-dd …`).

## Choosing the language

- Default: macOS order (global list or the per-app setting in Language & Region).
- In-app: **Scanexus → Language** menu or the **Language** control in About Scanexus (System / English / Español). It writes
  `AppleLanguages` into Scanexus's own defaults domain (System removes it) and offers **Relaunch Now**.
- For testing: `open -n app/dist/Scanexus.app --args -AppleLanguages '(es)'`.

## Workflow when you add or change UI text

1. Write the English text in code (SwiftUI literal, or `String(localized:)` / `String(localized:bundle: .main)`).
2. Extract the keys the compiler sees and compare:

   ```sh
   cd app
   swift build -c release -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc /tmp/folio-strings
   python3 l10n/gen.py --check /tmp/folio-strings
   ```

   It lists `MISSING` keys (add them to `es.py`) and `UNUSED` ones (remove them).
3. Add the Spanish to `ES` (or `PLURALS` when the text contains a count), run `python3 l10n/gen.py`, then `./build-app.sh`.

Spanish style: natural, concise Latin American Spanish with *tú*; macOS terms where they exist (Guardar, Descartar,
Deshacer, Vista rápida, Ajustes del Sistema). Glossary: preset → **preajuste**, flatbed → **cama plana**, glass →
**cristal**, feeder → **alimentador**, side → **cara** (front/back → **anverso/reverso**), batch → **lote**,
block (name builder) → **bloque**, outline → **contorno**, dpi → **ppp**, Letter → **Carta**.

## Adding a language

1. In `app/l10n/es.py`, add a dict for the new language (e.g. `FR`) with the same keys as `ES`, and add its one/other
   forms to `PLURALS` (or give the language its own plural table if it needs `few`/`many`, e.g. Polish).
2. In `gen.py`, call `write_strings("fr", FR)` and `write_plurals(...)` for it.
3. In `build-app.sh`, add `<string>fr</string>` to `CFBundleLocalizations` (the `*.lproj` copy is automatic).
4. In `app/Sources/DRScan/Localization.swift`, add a case to `AppLanguage` (title in its own language) so the in-app
   picker offers it.
5. Build, launch with `--args -AppleLanguages '(fr)'`, and check every screen.
