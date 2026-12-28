# LiDAR-App

Object Scanner: scans small items (and, untested, larger ones such as a bumper) into a 3D model on an iPhone or iPad with LiDAR, iOS 17 or later.

## Get the .ipa
GitHub > Actions > **Build IPA** > latest run > download **ObjectScanner-ipa** and unzip it.

## Install (jailbroken, iOS 17.3.1, Dopamine)
The .ipa is unsigned. Not yet tested on a phone.
1. In Sileo add the source `https://cydia.akemi.ai/` and install **AppSync Unified**. Use only that source.
2. In Files, unzip the download to get `ObjectScanner.ipa`.
3. Open it in Filza and tap **Install** (or run `appinst ObjectScanner.ipa`, from the same source).

To update, install over the top. Deleting the app deletes its scans.

## Scan
New scan > point at the object > Find object > adjust the box > Start capture > circle it. After a full pass, **Check coverage** shows what was captured. Then Finish.

Each scan saves `model-high.usdz` or `model-normal.usdz` (the feature sensitivity used), a matching `.stl` (millimetres; crop and repair before printing), the photos and a build cache, in Files > On My iPhone > Object Scanner.

- **Rebuild model from photos** retries or compares settings without rescanning. To compare speed, use the first build of each setting; repeats reuse the cache.
- **Resize the STL:** enter a length measured on the model and the same length on the real object, both in mm.
- **Delete photos and build cache** frees space. The scan cannot be rebuilt afterwards. The app shows how much each uses.
- **Share log** sends the latest scan's `log.txt`: warnings, build progress, heat and errors (times in UTC). If the app is killed, the log stops at the last step.
- **Clean up the STL:** smoothing flattens wavy faces while keeping sharp edges; **Cut off bottom** slices off a rough underside and closes it flat. Saved as `-cleaned.stl`; the original is kept. Smoothing changes appearance, not accuracy.

## Credits
Bottom cut and smoothing are from [scan3d](https://github.com/vanderhaka/scan3d), MIT License; see `Sources/Scan3D/scan3d-LICENSE.txt`.
