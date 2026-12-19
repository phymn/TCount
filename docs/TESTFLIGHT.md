# TCount Version LiDAR on TestFlight

Two ways to get **TCount Version LiDAR** onto an iPhone 18 Pro through TestFlight.

Bundle ID: `com.phymn.TCountLiDAR`  
Display name: `TCount Version LiDAR`  
Marketing version: `1.0.0`  
Build number: `CURRENT_PROJECT_VERSION` (starts at `1`; CI can replace it with the GitHub run number)

`ITSAppUsesNonExemptEncryption` is `false`, so App Store Connect should not stop the build for a manual export-compliance questionnaire. The app uses only standard HTTPS-free on-device processing and Apple frameworks.

LiDAR is **not** a required device capability. `UIRequiredDeviceCapabilities` lists `arm64` and `arkit`. On a LiDAR iPhone the depth scanner turns on automatically; the in-app LiDAR switch can turn it off and fall back to RGB.

---

## Fastest 2-minute route on a Mac

1. Open `TCount.xcodeproj` in Xcode.
2. Select the **TCount** target → **Signing & Capabilities** → choose your Apple Team. Leave signing on Automatic.
3. In App Store Connect, create an iOS app with bundle ID `com.phymn.TCountLiDAR` if it does not already exist.
4. Select **Any iOS Device (arm64)** as the run destination.
5. **Product → Archive**.
6. In the Organizer, select the archive → **Distribute App** → **TestFlight & App Store** → upload.
7. In App Store Connect → TestFlight, wait for processing, add the iPhone 18 Pro tester, and install from the TestFlight app.

Xcode uses the same `Info.plist` values as CI: display name, camera usage text, encryption flag, version `1.0.0`, and the current build number. Bump **Build** (`CURRENT_PROJECT_VERSION`) before each new upload if you stay on the Mac route.

---

## Automated GitHub Actions route

Workflow: [`.github/workflows/testflight.yml`](../.github/workflows/testflight.yml)  
Export recipe: [`ExportOptions.plist`](../ExportOptions.plist) (`method` = `app-store-connect`)

Add these repository secrets once (**Settings → Secrets and variables → Actions**):

| Secret | What to put in it |
|---|---|
| `APPLE_TEAM_ID` | 10-character Apple Developer Team ID |
| `ASC_KEY_ID` | App Store Connect API Key ID |
| `ASC_ISSUER_ID` | App Store Connect issuer ID |
| `ASC_PRIVATE_KEY_P8` | Full contents of the `.p8` API key file, including the BEGIN/END lines |
| `DIST_CERT_P12_BASE64` | Base64 of the Apple Distribution `.p12` (`base64 -i dist.p12 \| tr -d '\n'`) |
| `DIST_CERT_PASSWORD` | Password for that `.p12` |
| `PROVISIONING_PROFILE_BASE64` | Base64 of the **App Store** provisioning profile for `com.phymn.TCountLiDAR` |

Then:

1. Open the repo on GitHub → **Actions** → **TestFlight** → **Run workflow**.
2. Optionally set marketing version (default `1.0.0`) and build number (default: GitHub run number).
3. The `macos-latest` job imports the certificate and profile, archives, exports an `.ipa` with `ExportOptions.plist`, and uploads with `xcrun altool --upload-app` using the App Store Connect API key.

The App Store Connect app, distribution certificate, and App Store profile must already exist. The workflow does not create them.

---

## After upload

Processing in App Store Connect usually takes several minutes. If the build is missing, check that the bundle ID, version, and build number are unique, and that the API key has App Manager or Admin access.
