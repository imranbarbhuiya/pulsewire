Generate app icons from the source SVG:

Using ImageMagick:
  magick Design/AppIcon.svg -resize 1024x1024 Pulsewire/Assets.xcassets/AppIcon.appiconset/icon-1024.png

Or using an online tool:
  1. Open Design/AppIcon.svg in a browser or design tool
  2. Export as PNG at 1024x1024 resolution
  3. Save as icon-1024.png in this directory

Xcode will automatically generate all required sizes from the 1024x1024 icon.
