# Branding

The app icon (the word «scanexus» under a magnifier on a page, with a scan line) is drawn entirely in code by `make-icon.swift` (no third-party images or fonts beyond the macOS system font). It is Scanexus's own work under the same MIT licence.

| File | Use |
|---|---|
| `Folio.icns` | App icon bundled by `app/build-app.sh` |
| `folio-icon-1024.png` | Masked (squircle) 1024 px icon for the README |
| `folio-icon-fullbleed-1024.png` | Opaque full-bleed square, for Icon Composer or the system mask |

Regenerate:

```sh
swift branding/make-icon.swift /tmp/icon-out     # PNGs, scanexus-v6.iconset, dock and size previews
iconutil -c icns /tmp/icon-out/scanexus-v6.iconset -o branding/Folio.icns
cp /tmp/icon-out/scanexus-v6-masked-1024.png branding/folio-icon-1024.png
cp /tmp/icon-out/scanexus-v6-1024.png branding/folio-icon-fullbleed-1024.png
```
