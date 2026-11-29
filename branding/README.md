# Branding

The app icon is drawn entirely in code by `make-icon.swift` (no third-party images or fonts beyond the macOS system font). It is Scanexus's own work under the same MIT licence.

| File | Use |
|---|---|
| `Folio.icns` | App icon bundled by `app/build-app.sh` |
| `folio-icon-1024.png` | Masked (squircle) 1024 px icon for the README |
| `folio-icon-fullbleed-1024.png` | Opaque full-bleed square, for Icon Composer or the system mask |

Regenerate:

```sh
swift branding/make-icon.swift /tmp/icon-out
mkdir -p /tmp/Scanexus.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s /tmp/icon-out/Scanexus-v3-masked-1024.png --out /tmp/Scanexus.iconset/icon_${s}x${s}.png
  sips -z $((s*2)) $((s*2)) /tmp/icon-out/Scanexus-v3-masked-1024.png --out /tmp/Scanexus.iconset/icon_${s}x${s}@2x.png
done
iconutil -c icns /tmp/Scanexus.iconset -o branding/Folio.icns
```
