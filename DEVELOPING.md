# Developing Squeeze

Squeeze is a SwiftUI app for iOS 26 and later, built with Xcode 27. Its compression engine is a local Swift package, `Packages/SqueezeKit`.

## Features in detail

- Measures your library and shows where the space is, largest first.
- Walks first-time users through their first squeeze in four steps, inside the real screens: pick, Compress, start, free up (`Squeeze/Views/Guide.swift`). It ends after the first batch that makes a copy, or on Skip; Settings can show it again.
- Compresses photos to HEIC or JPEG, and videos to HEVC or H.264 on the hardware encoder. HDR stays HDR.
- Compresses Live Photos too: the still is re-encoded and the motion is kept exactly as it is.
- Keeps dates, places (unless you turn location off), camera details and favourites.
- Shows a side-by-side preview on a real sample before you commit.
- Swipe across items to select a run of them, like in Photos. A cloud mark shows which items are stored only in iCloud.
- Keeps a copy only when it's at least 10% smaller.
- Keeps working when you lock the phone or switch apps, with progress shown on the Lock Screen and in the Dynamic Island.
- Leaves your originals alone until you choose to remove them. Removed originals go to Recently Deleted, where you can restore them for 30 days.

- **Slo-mo** videos are saved with the slow part built in, at up to 60 fps, so they play the same everywhere.
- **RAW** photos are saved as HEIC (or JPEG); the RAW data stays with the original.
- **Animated** images (GIF, animated PNG, animated HEIC) keep every frame, their timing and the loop count. With HEIC chosen they become animated HEIC; with JPEG chosen they stay GIF.

RAW and slo-mo can be turned off in Settings. Cinematic and spatial videos and Loop or Bounce effects are always skipped, because a plain copy would lose something.

The presets keep each item's resolution and frame rate; only Max Savings scales down.

## Updates

Releases are installed with a sideloading app (SideStore, AltStore or FlareStore), which signs Squeeze with the person's own Apple ID. Each GitHub release carries the unsigned `Squeeze.ipa` and a `source.json` in the AltStore source format:

`https://github.com/dienp/squeeze/releases/latest/download/source.json`

Squeeze checks that source about once a day (Settings › Updates, can be turned off) and shows a dot on the Settings button when a new version is out. Update hands the new version to SideStore or AltStore; for FlareStore and other apps it downloads the app file and opens the share sheet.

The "Add to FlareStore" button in the README opens `docs/flarestore.html` on GitHub Pages, which opens `flarestore://addRepo=<source>` and shows manual steps if that doesn't work. GitHub doesn't allow app links like `flarestore://` in a README, which is why the page is needed.

## Releasing

```bash
scripts/release.sh 1.1.0 --notes "What changed"
```

The script builds an unsigned Release IPA, then creates the `v1.1.0` GitHub release with `Squeeze.ipa` and an updated `source.json`; earlier versions carry over from the previous source. Run it from a clean, pushed `main`. Add `--dry-run` to build both files into `build/release` without publishing. Debug builds can be pointed at a test source with `-SqueezeUpdateSource <url>`.

## Building

Open `Squeeze.xcodeproj`, choose your team under Signing & Capabilities, and run.

The compression engine is a local Swift package, `Packages/SqueezeKit`, with its own tests:

```bash
cd Packages/SqueezeKit && swift test
```

### Build options

- `SQUEEZE_PUBLIC_API_ONLY`: measures file sizes with documented PhotoKit calls only. By default Squeeze reads the sizes Photos already knows, which is instant but goes through a property that isn't in the public SDK. Add the flag to *Active Compilation Conditions* for App Store builds.
- `-SqueezeDocumentedSizes YES` (launch argument): tries the documented path in a normal build.
- `-SqueezeLogSizes YES` (launch argument, debug builds): logs every measured size.

Debug builds can import test Live Photos, since the simulator can't take them: put `<name>.heic` or `<name>.jpg` with a matching `<name>.mov` in the app's `Documents/LiveImport` folder and relaunch. See `Squeeze/Debug/DebugImport.swift`.

## Layout

```
Packages/SqueezeKit/   compression engine (ImageIO, AVFoundation) and its tests
Squeeze/App            app entry and theme
Squeeze/Model          library, selection and batch state
Squeeze/Services       PhotoKit, background work, storage and saved records
Squeeze/Views          SwiftUI screens
scripts/               release script and sideloading source generator
docs/                  GitHub Pages: the Add to FlareStore page, button, icon and README screenshots
```
