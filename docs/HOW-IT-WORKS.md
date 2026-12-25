# TCount Version LiDAR: How it works

**TCount Version LiDAR** is the native iOS rewrite of TCount. It counts every person currently in view, in any room, in real time, and shows **one integer** on a dark camera HUD. The earlier browser apps live under `legacy/web/`. Face ID and iPhone LiDAR background notes remain in [`faceid-lidar.md`](faceid-lidar.md).

This document describes the iOS app: sensor fusion, GPU / Neural Engine acceleration, adaptive lighting, tracking with immediate registration, the bundled Core ML person detector, and privacy.

---

## 1. What the app does

Point an iPhone at a room. The HUD shows a single headcount of people in the current view.

- Works in sparse rooms and dense crowds.
- Adapts inside one frame to dark corners, bright windows, mixed indoor lighting, and LED flicker.
- Turns LiDAR on automatically on iPhone Pro (and other LiDAR devices). A **LiDAR** switch can turn depth off; non-LiDAR phones run RGB-only.
- Registers a newly seen person on the **first** detected frame.
- Never stores photos or snapshots of counted people.
- Does **not** estimate gender and does **not** run facial recognition.

The displayed number is live occupancy (people in view now), not a session-long unique ledger. Smoothing, density estimates, and tracker internals stay behind the integer.

---

## 2. Project layout

| Path | Role |
|---|---|
| `TCount.xcodeproj` | Open in Xcode, sign, deploy to an iPhone |
| `project.yml` | XcodeGen spec for the same project |
| `TCount/App/` | SwiftUI app entry and session model |
| `TCount/UI/` | Dark HUD: title **TCount Version LiDAR**, integer count, LiDAR toggle |
| `TCount/Capture/` | ARKit world tracking + RGB fallback |
| `TCount/Perception/` | Vision / Core ML person detection and the async pipeline |
| `TCount/Processing/` | Metal shaders and MPS preprocessing |
| `TCount/Fusion/` | Depth-map extraction from ARKit |
| `TCount/Core/` | Platform-independent tracker, lighting math, depth fusion, headcount engine |
| `TCountTests/` + `Tests/TCountCoreTests/` | Unit tests for tracking, lighting, depth fusion, counting |
| `Package.swift` | Lets `swift test` run the core library on Linux or Mac |
| `legacy/web/` | Previous browser TCount / TCount Crowd sources |
| `ExportOptions.plist` | App Store Connect / TestFlight export recipe |
| `.github/workflows/testflight.yml` | Manual GitHub Actions archive + TestFlight upload |
| `docs/TESTFLIGHT.md` | Mac Archive route and GitHub Secrets for CI |

Open `TCount.xcodeproj`, choose your team, and run on a physical iPhone. The Simulator has no camera / LiDAR, so counting needs a device.

---

## 3. Per-frame pipeline

```
ARKit / AVFoundation capture queue
        │  copy newest frame only (double buffer; late frames dropped)
        ▼
processing queue  (never blocks capture)
        │
        ├─ luma / color-cast / flicker stats  (stride-24 sample)
        ├─ one Metal pass: YCbCr convert + adaptive tone + 640 px downscale
        ├─ YOLO26s Core ML person detector  (Neural Engine primary, GPU fallback)
        ├─ LiDAR fusion  (if enabled): depth sample, metric scale, poster reject, crowd split
        ├─ ByteTrack-style spatial-depth tracker  (immediate registration)
        └─ density blend when the crowd is tight
                ▼
        HUD integer  (EMA + instant rise when new people appear)
```

Capture callbacks only enqueue the latest `CVPixelBuffer` (and depth, when LiDAR is on). Inference, Metal, and tracking run on a dedicated queue. If the Neural Engine / GPU is still busy, the previous unprocessed frame is discarded so the camera stays live.

Thermal state `.serious` skips every other processed frame; `.critical` processes one in three. That keeps sustained FPS without runaway heat.

---

## 4. LiDAR depth + RGB fusion

On a LiDAR iPhone, `ARWorldTrackingConfiguration` enables `.sceneDepth` and, when supported, `.smoothedSceneDepth`. Each `ARFrame` carries:

- `capturedImage` — RGB / YCbCr camera buffer
- `sceneDepth.depthMap` — meters, typically 256×192
- `sceneDepth.confidenceMap` — low / medium / high

Depth is aligned to RGB with normalized coordinates (and a Metal `alignDepthToRGB` kernel when a GPU texture path is used). For every person box the fusion stage:

1. Samples median depth, depth standard deviation, and confidence inside the box.
2. Converts pixel size to meters with the camera pinhole model  
   `width_m = box_width_px × depth / fx` (same for height).
3. **Keeps** boxes whose metric size matches a person (about 0.55–2.35 m tall, plausible shoulder width) or a head (about 0.10–0.42 m).
4. **Rejects** flat posters, TVs, and wall photos: low depth variance **and** depth flush with the surrounding background.
5. **Splits** a merged crowd box when the depth histogram is bimodal and the two modes sit at different horizontal positions (two people overlapping in RGB, separated in range).
6. Feeds depth into the tracker so two people who cross in image space but stand at different distances do not swap identities.

If the LiDAR switch is off, or the device has no LiDAR, fusion is skipped and counting continues from RGB detections + tracking.

LiDAR on iPhone is a room-scale time-of-flight sensor (useful range roughly 5 m). It is **not** Face ID. Face ID’s TrueDepth camera is a close-range structured-light system used to unlock the phone; TCount Version LiDAR does not use TrueDepth and does not read face geometry. See `docs/faceid-lidar.md`.

---

## 5. Detection: Vision, Core ML, Neural Engine

The primary detector is the bundled `TCount/Resources/PersonDetector.mlpackage`: YOLO26s, FP16, 640 px, NMS included, filtered to the person class. iPhone 18 Pro has enough Neural Engine headroom for the small (`s`) model, which is stronger than nano on distant, occluded, and crowded people and still fits a normal GitHub file (about 20 MB).

`CoreMLRuntime` starts on the Neural Engine:

```swift
config.computeUnits = .cpuAndNeuralEngine
config.allowLowPrecisionAccumulationOnGPU = true
```

`ComputeBackendPolicy` watches a rolling median of valid inference latency. It switches to `.cpuAndGPU` only after that median stays above 28 ms for several consecutive frames. Empty frames, failed frames, and single spikes do not switch the backend, and a confirmed GPU fallback stays on the GPU. The HUD status line shows live FPS, inference milliseconds, and `ANE` or `GPU`.

If the bundled model is missing or both backends fail, detection falls back to Apple Vision (`VNDetectHumanRectanglesRequest` full body and upper body, plus body pose). Vision requests run on the processing queue, not the capture queue.

### Re-exporting the model

```bash
pip install ultralytics coremltools
python3 tools/export/export_yolo_person_coreml.py
python3 tools/generate_xcodeproj.py
```

The export prefers YOLO26s, then YOLO12s, then YOLO11s, and keeps the first FP16 NMS package under 45 MB. Rebuild in Xcode so the `.mlpackage` is compiled into the app.

Do **not** add gender, age, or face-identity models. The original `index.html` gender path is archived and unused.

---

## 6. Metal, MPS, and Accelerate

`TCount/Processing/Shaders.metal` implements:

- **`adaptiveTone`** — per-tile local contrast (CLAHE-like, clip-limited), Retinex-style division by local illumination, global gain, shadow lift, highlight compression, color-cast neutralization, and mild flicker pull. Dark floor and blown window in the **same** frame are corrected together.
- **`extractLuma`** — GPU luma plane.
- **`alignDepthToRGB`** — depth upsample into camera resolution.

`MetalPreprocessor` builds those pipelines on the default `MTLDevice`, wraps camera buffers with `CVMetalTextureCache`, and writes the detection frame into a reused `CVPixelBufferPool`. One compute pass converts YCbCr or BGRA, applies adaptive tone, and downscales to 640 px. CPU lighting analysis samples the camera buffer every 24 px.

If Metal is unavailable, counting still runs on the raw camera buffer; only enhancement is skipped.

CPU reference implementations of CLAHE, Retinex, flicker scoring, and tone parameters live in `TCount/Core/LightingMath.swift` and are unit-tested.

Lighting analysis measures, every processed frame:

- median / p05 / p95 luma and dynamic range
- shadow fraction and highlight fraction
- **mixed lighting** when both shadows and highlights occupy the same frame
- RGB color cast versus gray
- flicker score from oscillating frame means (indoor LED / fluorescent)

Tone parameters (`gain`, `shadowLift`, `highlightCompress`, `localContrast`, `clipLimit`, `denoise`) are derived from those stats and uploaded as Metal uniforms. Thresholds for *accepting a person* are not lowered in the dark; enhancement helps the detector see, it does not invent people.

---

## 7. Tracking and immediate registration

`SpatialDepthTracker` is a ByteTrack-style tracker:

- Kalman filter on `(cx, cy, aspect, height)` with constant velocity.
- Stage 1: high-score detections ↔ tracks, Hungarian assignment, cost `1 − IoU·score`, optional depth gate (~0.85 m).
- Stage 2: leftover tracks ↔ low-score detections (occlusion), IoU cost.
- Unmatched high detections with score ≥ 0.35 become new tracks **on that frame** (`minHits = 1`).
- Lost tracks survive a short miss window so a brief occlusion does not drop the count, then expire.
- A returning detection keeps its `#ID` when the ARKit world point is reachable at walking speed (about 2.2 m/s plus 0.55 m of depth noise) and the clothing histogram still agrees. A fixed 0.45 m gate is not used, because a person who walks for a second has already moved farther than that.
- Two people stay separate when they are both in view, including side by side or crossing. Location alone cannot prove identity after someone has been gone a long time and a similar-looking person appears somewhere else. The appearance gallery covers a pan away and back. Without LiDAR there is no world point, so identity falls back to the shorter 2D gallery.

The previous web crowd app waited two confirmation frames. TCount Version LiDAR registers immediately, as required. A one-frame false box can bump the integer for a moment; depth rejection, NMS, and EMA smoothing keep that rare without delaying real people.

The HUD never shows track IDs, ranges, or “possible duplicate” bands. Those exist only inside the engine.

---

## 8. Crowd density adaptation

`DensityEstimator` treats people as **closer-than-background** peaks on the depth map:

1. For each depth pixel, compare against a local far percentile.
2. Keep peaks that stand at least ~0.16–0.18 m in front of surroundings.
3. Non-maximum suppression using ~0.38 m shoulder spacing at that peak’s depth.

`HeadcountEngine` switches strategy internally:

| Scene | Mode | Integer source |
|---|---|---|
| Separated people | `discrete` | Visible tracker count |
| Overlap / high occupancy + LiDAR | `blended` | Tracker and density, density-weighted |
| Detector silent, depth peaks present | `density` | Peak count |

A short EMA (`α ≈ 0.38`) stabilizes the integer. If the raw count jumps up (new people registered), the displayed integer is allowed to rise on that same frame so registration stays immediate. The HUD still shows only the rounded integer.

---

## 9. Privacy

- Camera frames, depth maps, and enhanced buffers exist only in memory for the current pipeline pass.
- The app never writes photos, crops, or video of counted people to disk, Photos, or the network.
- No gender classifier.
- No face detector, no face embeddings, no Face ID / TrueDepth identity APIs.
- `PrivacyInfo.xcprivacy` declares no tracking and no collected data types.
- Reset clears tracker state in memory.

The archived web apps documented the same “no snapshots” rule. The iOS rewrite keeps it.

---

## 10. HUD

Dark-mode-first SwiftUI:

- Title: **TCount Version LiDAR** (`CFBundleDisplayName` matches).
- One large integer.
- LiDAR toggle (disabled when the hardware cannot provide scene depth).
- Status line: fusion on, RGB-only, or permission needed.
- Reset.

Confirmed people are drawn on the camera preview with `#ID` badges. The hero number stays the unique count since Reset.

**Debug** is off by default. The Debug button sits beside Reset. When it is on, a short terminal above the footer shows timestamped text: model load, camera and ARKit tracking changes, periodic fps, new IDs and why a nearby ID did not match, re-matches, and shadow rejections. **Copy** puts the whole log on the clipboard. **Clear** empties it. **Share** exports a text file. The log stays on the phone unless Copy or Share is used. It stores no images or face data.

---

## 11. Tests

Core logic is platform-independent:

```bash
swift test
```

Covered:

- Immediate registration, ID stability, depth gating, occlusion recovery, Hungarian assignment, Kalman prediction
- Mixed lighting, dark/bright tone curves, CLAHE contrast, Retinex range, flicker, color cast
- Pinhole metric size, human-scale gates, poster rejection, RGB-only passthrough, bimodal crowd split, depth↔RGB projection, density peaks
- Headcount integer, LiDAR toggle, reset
- Neural Engine to GPU fallback policy, YOLO person-class decode and NMS, strided tensor copy

Xcode’s **TCountTests** target compiles the same core tests plus a short bridge suite.

This Linux environment can compile and run `swift test` for `TCountCore`. Full iOS compilation (ARKit, Metal, Vision) requires Xcode on a Mac.

---

## 12. Limits

- Live occupancy is “people in view,” so panning the phone changes the integer.
- LiDAR range and dark clothing / glass / sunlight can thin the depth map; RGB tracking continues.
- The bundled YOLO26s detector is the primary person model. Apple Vision remains the fallback if Core ML cannot load or run.
- Real-device FPS and thermal behavior should be checked on the target iPhone Pro after signing.

---

## 13. Legacy web app

`legacy/web/` still contains TCount Crowd (`crowd/`), the original HTML counters, export tools, and the browser test harness. They are not used by the iOS app. See the archived notes in `legacy/web/crowd/README.txt` and the previous `docs/API-GUIDE.md` (browser APIs).
