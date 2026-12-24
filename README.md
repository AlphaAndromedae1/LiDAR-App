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
New scan > point at the object > Find object > adjust the box > Start capture > circle it > Finish.
Each scan saves `model.usdz`, `model.stl` (millimetres, for 3D printing; not cleaned up, so crop and repair it before printing) and the photos. They are in Files > On My iPhone > Object Scanner. Photos take most of the space; the app can delete them after a model is built.
