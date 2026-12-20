# TCount Version LiDAR

Native iOS headcount app for iPhone Pro (and other LiDAR iPhones). Point the rear camera at a room and read **one integer**: how many people are in view right now.

The previous browser counters are archived under `legacy/web/`.

## What you get

- Swift / SwiftUI app, dark HUD, display name **TCount Version LiDAR**
- ARKit RGB + LiDAR depth fusion (`sceneDepth` / `smoothedSceneDepth` + confidence)
- LiDAR **on automatically** when the device supports it, plus a manual on/off switch (RGB-only fallback)
- Vision person detection, optional Core ML model, `MLComputeUnits.all` (Neural Engine + GPU)
- Metal / MPS adaptive lighting for dark, bright, and mixed frames at once
- ByteTrack-style tracking with 3-of-4-frame confirmation and persistent unique IDs
- HUD shows **total counted** since Reset, plus how many are in view now, with `#ID` boxes on the camera preview
- No saved photos, no gender detection, no facial recognition

## Open and deploy

1. On a Mac, open `TCount.xcodeproj` in Xcode 16 or later.
2. Select the **TCount** target → Signing & Capabilities → your Team.
3. Plug in an iPhone (LiDAR recommended: 12 Pro or later Pro / iPad Pro).
4. Run. Allow camera access.

The Simulator cannot provide a live camera or LiDAR depth.

TestFlight (Mac Archive or GitHub Actions): [`docs/TESTFLIGHT.md`](docs/TESTFLIGHT.md).

Optional: regenerate the Xcode project from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
xcodegen generate
```

If you add Swift files, run `python3 tools/generate_xcodeproj.py` or `xcodegen generate` so the project stays in sync.

## Optional Core ML detector

The app runs with Apple Vision out of the box. To add a converted YOLOX person model, follow **Model integration steps** in [`docs/HOW-IT-WORKS.md`](docs/HOW-IT-WORKS.md) and drop `PersonDetector.mlmodelc` into the TCount target.

## Tests

Core tracking, lighting math, and depth fusion:

```bash
swift test
```

On a Mac you can also run the **TCountTests** scheme in Xcode.

## Docs

- [`docs/HOW-IT-WORKS.md`](docs/HOW-IT-WORKS.md) — full pipeline write-up for TCount Version LiDAR
- [`docs/TESTFLIGHT.md`](docs/TESTFLIGHT.md) — TestFlight upload from Xcode or GitHub Actions
- [`docs/faceid-lidar.md`](docs/faceid-lidar.md) — Face ID vs rear LiDAR background
- [`docs/API-GUIDE.md`](docs/API-GUIDE.md) — archived browser API study guide

## Privacy

Frames stay on the iPhone. Nothing is uploaded. Snapshots of counted people are never stored.

## Legacy

`legacy/web/` holds the old Safari / iSH crowd counter (YOLOX + ByteTrack + OSNet). It is not required to build the iOS app.

Author: Jesus Teran ([@phymn](https://github.com/phymn))
