# LiDAR-App

Object Scanner: scans small items (and, untested, larger ones such as a bumper) into a 3D model on an iPhone or iPad with LiDAR, iOS 17 or later.

## Get the .ipa
GitHub > Actions > **Build IPA** > latest run > download **ObjectScanner-ipa** and unzip it.

## Install
The .ipa is unsigned. On a jailbroken phone, open it with TrollStore Lite.

To update, install over the top. Deleting the app deletes its scans.

## Scan
New scan > point at the object > Find object > adjust the box > Start capture > circle it, following the text at the top. Then Finish.

- **Object can be laid on its side** on: circle it standing, lying on one side, then lying on its other side. This is what shows the underside.
- Off (a bumper, for example): circle it with the phone held low, then high. The underside stays a guess.
- **Check coverage** shows what was captured so far.
- After the build, **Enough to print** lists what passed and what to scan again. It checks camera angles and holes, not size. Angles are estimated from which way the phone points.

Each scan saves `model-high.usdz` or `model-normal.usdz` (the feature sensitivity used), a matching `.stl` (millimetres; crop and repair before printing) and the photos, in Files > On My iPhone > Object Scanner.

- **Rebuild model from photos** retries or compares settings without rescanning. It is slower than the first build, because the build cache is deleted once a model is finished.
- **Resize the STL:** enter a length measured on the model and the same length on the real object, both in mm.
- **Delete photos** frees space, for this scan or all scans. Finished models stay but cannot be rebuilt; a scan without a model is lost. The app shows how much space is used.
- **Share log** sends the latest scan's `log.txt`: warnings, build progress, heat and errors (times in UTC). If the app is killed, the log stops at the last step.
- **Clean up the STL:** smoothing flattens wavy faces while keeping sharp edges; **Cut off bottom** slices off a rough underside and closes it flat. Saved as `-cleaned.stl`; the original is kept. Smoothing changes appearance, not accuracy.

## Credits
Bottom cut and smoothing are from [scan3d](https://github.com/vanderhaka/scan3d), MIT License; see `Sources/Scan3D/scan3d-LICENSE.txt`.

Circle guidance and the print check are adapted from [lidar-scan-to-print](https://github.com/macrokinetic-ai/lidar-scan-to-print), MIT License; see `Sources/lidar-scan-to-print-LICENSE.txt`.
