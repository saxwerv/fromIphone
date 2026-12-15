# Gallery icons

Source: Phosphor Icons Thin, MIT License.

Files are 256×256 viewBox SVGs with `fill="currentColor"` so ArkUI `Image.fillColor()` can tint them.

Mapping:

| File | Purpose |
| --- | --- |
| search.svg | search |
| more.svg | more |
| scan.svg | QR scan |
| share.svg | share |
| save.svg | save/download |
| info.svg | information |
| back.svg | back |
| chevron.svg | forward |
| tab-photos.svg | photo tab concept |
| tab-albums.svg | album tab concept |
| tab-moments.svg | moments tab concept |
| shield.svg | local-only security |
| link.svg | device link |
| close.svg | close |

The three `tab-*.svg` files are design references; HdsTabs currently keeps system SymbolGlyph icons because rawfile Resources in `BottomTabBarStyle` did not switch tab content correctly on the Pura X View build.
