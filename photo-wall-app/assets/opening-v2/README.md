# Opening artwork

Source file: https://www.figma.com/design/J7QDx4EVReW4zfGsPvpoZv?node-id=860-25079

| Asset | Figma node |
| --- | --- |
| play-render.png | 1163:5117 (native Figma 4x export, including shader outline and rotation) |
| flame.png | 1163:5112 |
| star.svg | 1163:5116 |
| ech.svg | 1163:5613 |
| echo.svg | 1163:5593 |
| echo0.svg | 1163:5576 |
| echo0o-black.svg | 1163:5564 |
| echo0o-white.svg | 1163:5541 (explicitly requested outlined wordmark) |

The flame raster export contains an opaque yellow matte. Its alpha channel is
clipped with the exact source `vectorPaths` and `relativeTransform`, preserving
the exported gradient within the original shape. Display all artwork using its
Figma render bounds, rather than treating source pixels as layout points.

`icon-figma-1024.png` is the complete Figma web-editor 8x export of the selected
icon frame 1195:6793 (Plugin icon - 6), including its black background, white
outlined wordmark, original decorative effects and #FF2442 exterior. The iOS
and Expo icons are opaque 1024×1024 PNGs. The favicon is a 64×64 derivative.
The other `icon-*` files are intermediate source layer exports.

Logo SVGs render with react-native-svg rather than an image decoder. Their
mask/path IDs are scoped per mounted instance. The exit transition redraws the
SVG in a screen-sized viewport instead of scaling a cached UIKit layer. The
first O counter's center is (175.375, 60.5) in the full wordmark export; it moves
to the screen center during the first zoom segment and remains centered.

Figma encodes the outside stroke using a double-width stroke and luminance mask.
`resolveOutsideStroke` keeps the original stroke path/width/color, paints it
first, then overlays the original opaque fill path. This avoids native mask
inheritance differences while preserving the intended 3.40998pt outside stroke
on the #F5F5F5 white logo (#505050 outline).
