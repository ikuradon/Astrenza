# 0011: Six icons as Icon Composer documents

Status: accepted (docs/spec.md, "Icon and colour").
Date: 2026-12-25.

## Icons

- **Icon Composer documents.** `Astrenza/AppIcon.icon` is the app's icon, `Astrenza/AlternateIcons/` holds the five
  others. Each is a few SVG layers, from which iOS 26 draws the light, dark, clear and tinted icon itself.
- **The names stand in two places**: in `AppIcon` (`AppIconView.swift`), and for the build in
  `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` (`Config/Signing.xcconfig`), which puts them into the app's
  Info.plist. iOS refuses a name that is not there. `AppIconTests` compares the two.
- **One use of UIKit.** `UIApplication.setAlternateIconName` changes the icon and `alternateIconName` tells it; SwiftUI
  has neither. The app stores nothing of its own, so the page cannot say something else than the home screen. iOS shows
  its own message about the change, and there is no public way without it.
- **The page's pictures are drawn beforehand**, as an app cannot draw an icon document. They lie in
  `Assets.xcassets/AppIcons`, 60 points at three times the pixels, light and dark, and add about 0.1 MB. After a change
  of a document they are drawn anew, with `Default` for `light.png` and `Dark` for `dark.png`, and saved in sRGB:

  ```sh
  "$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool" \
    Astrenza/AlternateIcons/Comet.icon --export-image --output-file light.png \
    --platform iOS --rendition Default --width 60 --height 60 --scale 3
  sips --matchTo '/System/Library/ColorSync/Profiles/sRGB Profile.icc' light.png --out light.png
  ```

- **What it costs.** The documents are small, but Xcode adds three finished pictures of 1,024 pixels for each icon, once
  for iPhone and once for iPad, and no option of its compiler leaves them out. On an iPhone that is about 2.8 MB for
  each icon, 14 MB for the five to choose from.
