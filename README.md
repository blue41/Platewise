# Platewise

An iOS food tracker that works from a photo. You photograph a meal, Claude lists
every ingredient with an estimated weight and nutrition, you correct anything
that looks off, and it goes into a daily log. On iPhones with LiDAR the app
measures the plate in 3D first, so portion sizes are scaled from real
distances and heights instead of guessed from the picture.

| Today | Ingredients | LiDAR height map |
| --- | --- | --- |
| ![Today](Screenshots/today.png) | ![Ingredients](Screenshots/ingredients.png) | ![Height map](Screenshots/height-map.png) |

The screenshots use the built-in demo meal (a drawn plate with canned numbers),
not a real photo or a real Claude answer.

## Running it

Open `Platewise.xcodeproj` in Xcode 16 and run the `Platewise` scheme. iOS 17 or later.

- **Simulator:** there is no camera, so use **Log a Meal → Try a Demo Meal** to
  walk the whole flow offline, or **Choose from Library** with an API key set.
- **iPhone:** camera capture is written for any iPhone; LiDAR sizing needs a
  Pro model (12 Pro or later).

Then add a Claude API key in the app's **Settings** tab. Create one in the
Claude Console (platform.claude.com). Each analysed photo is billed to that key.

Launching with the `-demoAnalyzer` argument makes every analysis use the canned
answer, which is handy for UI work.

## Status

Checked so far: the core package tests, the app tests, and the full flow in
the simulator with the demo analyzer (analyse, edit weights, re-analyse with a
note, remove an ingredient, save, edit and delete a logged meal, relaunch).
The app also compiles for a real device.

Built and unit-tested, but **not yet run for real**:

- **Camera capture.** The simulator has no camera, so `CameraController` has
  never taken a photo.
- **LiDAR depth.** The geometry is tested against synthetic depth maps only.
  Depth delivery from the LiDAR camera, the intrinsics scaling, and whether the
  height grid lines up with the upright photo all need a check on a Pro iPhone.
  "Show height map on photo" on the result screen is the quick way to see it.
- **The live Claude request.** No request has been sent to the API yet. The
  body, headers and response parsing are tested against the documented shapes.
  If the API rejects something, the app shows its message as is.

## How it works

1. **Capture** (`Platewise/Capture`). `CameraController` runs the back camera.
   When the device has a LiDAR depth camera it asks for a depth map with the
   photo.
2. **Measure** (`PlateCore/Sources/PlateCore/DepthGeometry.swift`). Claude
   cannot read a raw depth map, so the app turns it into numbers on the phone:
   it back-projects the depth pixels into 3D, finds the table with RANSAC,
   builds a top-down height field, and reports the camera distance, how many
   centimetres the photo spans, the tallest point, the volume standing above
   the table, and a coarse grid of heights laid over the photo.
3. **Analyse** (`ClaudeAPI.swift`, `Prompts.swift`). The photo (downscaled to
   1568 px) and those measurements go to the Messages API. The reply is
   constrained to a JSON schema with structured outputs: one row per
   ingredient with grams, visible or assumed, confidence, and nutrition per
   100 g.
4. **Review** (`Platewise/Analysis`). Totals are always computed in the app
   from grams × per-100 g values, so editing a weight recalculates everything.
   A note such as "it's brown rice, fried in butter" re-runs the analysis with
   that information.
5. **Log** (`Platewise/Log`). Meals are stored on the device with SwiftData,
   with a daily summary against calorie and protein goals and a 7-day chart.

`PlateCore` holds everything that does not need UIKit and is compiled straight
into the app target. It is also a Swift package so its tests run on the Mac.

## Claude API details

- Endpoint `POST https://api.anthropic.com/v1/messages`, `anthropic-version: 2026-10-21`.
- Default model `claude-opus-5-5`; Sonnet 5.5, Haiku 5.5 and Fable 5.2 can be
  picked in Settings.
- `output_config.format` carries the JSON schema and `output_config.effort` is
  `medium`. No sampling parameters, no forced tool choice: current models
  reject both.
- `fallbacks: "default"` (beta `server-side-fallback-2026-07-01`) is sent on
  models that support it, so a request a safety classifier declines is retried
  on another model inside the same call. If the organisation does not have
  that beta, the client drops it and sends the request again.
- 429, 5xx and 529 are retried twice with backoff. A refusal or a truncated
  answer is reported instead of being parsed.

## Tests

```bash
cd PlateCore && swift test
```

runs 27 tests on the Mac: nutrition maths, decoding and clamping of the model's
answer, request shape and headers, response and error parsing, retry
behaviour, and the depth geometry against synthetic scenes (a box on a table,
tilted camera, sensor noise, missing depth).

```bash
xcodebuild -project Platewise.xcodeproj -scheme Platewise -destination 'platform=iOS Simulator,name=iPhone 16 Pro' test
```

runs the app's own tests on the simulator.

## Limits worth knowing

- **Accuracy.** These are estimates from a photo. Depth helps with portion
  size, but hidden ingredients (oil, butter, sugar) still have to be inferred,
  and the volume the LiDAR sees includes the plate or bowl. Nothing here is
  medical advice.
- **The API key lives in the app.** It is kept in the Keychain and sent only
  to `api.anthropic.com`, which is fine for a personal build. An app shipped to
  other people must not hold a key at all: put a small server in between that
  holds the key and forwards the request.
- **Privacy.** The photo, the depth measurements and any note are sent to
  Anthropic's API. The meal log never leaves the phone.
- **One photo per meal, portrait only.** There is no barcode scanning, manual
  food search or HealthKit export yet.
