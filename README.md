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

A few behaviours worth knowing:

- A meal is logged to the day shown on the Today screen. Viewing Saturday and
  tapping **Log a Meal** logs to Saturday, at the current time of day.
- Demo meals are tagged **Sample** and left out of the daily totals and Trends.
- **Re-analyse with This Note** keeps the weights you typed, matched to the new
  list by ingredient name. A weight whose ingredient is no longer listed is
  named on screen instead of being dropped silently.
- If the log can't be saved, an alert says so and the failure is logged
  (subsystem `dev.platewise.ios`, category `storage`).

## Status

Checked so far: the core package tests, the app tests, and the full flow in
the simulator with the demo analyzer (analyse, edit weights, re-analyse with a
note, remove an ingredient, save, edit and delete a logged meal, relaunch).
The app also compiles for a real device. Apple Health was checked in the
simulator by reading its Health store after each step: the first sync, a
weight edit, a delete, and a demo meal (which is not written). Reading was
checked there too, against a workout another app had recorded and against
seeded steps, sleep, weight, body fat and glucose. None of it has been checked
on a phone with real Health data yet.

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
   100 g (23 values, from calories to caffeine).
4. **Review** (`Platewise/Analysis`). Totals are always computed in the app
   from grams × per-100 g values, so editing a weight recalculates everything.
   A note such as "it's brown rice, fried in butter" re-runs the analysis with
   that information.
5. **Log** (`Platewise/Log`). Meals are stored on the device with SwiftData,
   with a daily summary against calorie and protein goals and a 7-day chart.
6. **Apple Health** (`Platewise/Health`). Optional, off until you turn it on
   in Settings. See below.

`PlateCore` holds everything that does not need UIKit and is compiled straight
into the app target. It is also a Swift package so its tests run on the Mac.

## Water and drinks

The Today screen has a water card: progress against a daily goal, quick-add
buttons (250 and 500 mL, or 8 and 16 fl oz), a custom amount, and **Drink** for
anything else. It also shows the day's caffeine, sugar and alcohol. Trends
charts water for the last seven days and averages the same four figures.

- **A drink is a log entry like a meal**, marked as a drink, with one item
  whose amount is millilitres. Editing, deleting and Apple Health therefore
  work exactly as they do for meals, and a drink's calories and macros count
  toward the day.
- **Ways to log one:** the quick-add buttons, the Drink sheet (presets such as
  coffee, tea, juice, milk, soda, beer and wine, every figure editable, or
  Custom), or a photo through the normal analysis. The model is asked for each
  item's `drink_kind`, a drink's volume in millilitres and its alcohol.
  **Try a Demo Drink** walks that path offline.
- **Hydration credit.** Only part of some drinks counts toward the water goal.
  The defaults live in one place, `DrinkKind.hydrationFactor` in
  `PlateCore/Sources/PlateCore/Drinks.swift`: water, sparkling water and sports
  drinks 100%, tea and milk 90%, juice and soda 85%, coffee, smoothies and
  other drinks 80%, energy drinks 70%, beer 50%, wine and cocktails 20%,
  spirits 0%. They are rough conventions, not medical figures, and each drink's
  share can be changed when logging it.
- **Alcohol** is stored as grams of pure alcohol (% ABV × 0.789 g per mL) and
  shown as standard drinks for the phone's region: 14 g in the United States,
  13.45 g in Canada, 8 g (one unit) in the United Kingdom, 10 g elsewhere.
- **Units.** Volumes are stored in millilitres. **Settings → Drink Volumes**
  shows them in millilitres or US fluid ounces; Automatic follows the region.
  The amount field on a logged drink's own screen is always millilitres.
- **Apple Health** gets a drink's energy, macros, sugar, caffeine and fluid
  (dietary water). The fluid is what is in the glass, not the hydration credit,
  so Health's water can be higher than the water card. Alcohol is not written.
- **Goal.** 2,000 mL a day by default, changed under Settings → Daily Goals.

## Apple Health

Turn on **Settings → Use Apple Health** and choose what to allow when Health
asks. Writing and reading are separate lists there; either can be left off.

**What is written.** Saving a meal writes one food entry to Health, at the
time the meal was logged, with:

- calories, protein, carbs, fat, fibre, sugar and sodium;
- saturated, monounsaturated and polyunsaturated fat, and cholesterol;
- potassium, calcium, iron, magnesium and zinc;
- vitamins A, C, D and B12, and folate;
- caffeine, and water from drinks and soups.

The second group onwards comes from typical food-composition values for each
ingredient. They are rougher than the calories and macros, the app says so
where it shows them ("More nutrients"), and meals logged before they existed
simply do not have them.

Changing a logged meal's weights or name replaces its entry, and deleting the
meal removes it. Each sample carries the meal's id
(`HKMetadataKeyExternalUUID`), which is how the app finds it again. Turning the
switch on also writes the meals already in the log, and **Sync All Meals Now**
repeats that safely. The demo meal is marked as sample data and never written.
Platewise only ever deletes entries it wrote itself.

**What is read.** Shown in the app and kept on the phone; none of it goes to
Claude or anywhere else.

- **Active and resting energy.** Both appear on the Today screen. Active
  energy is added to the day's calorie budget ("Goal 2,000 + 350 active");
  turn that off with **Add Active Calories to Goal**. Resting energy is not
  added, because a daily goal already covers it. Trends marks each day's total
  burn on the calorie chart.
- **Steps, workouts and last night's sleep** for the day being viewed.
- **Weight and body fat.** The latest values on Today and a 90-day weight
  chart in Trends, in the unit chosen in Health.
- **Blood glucose.** A meal's screen charts the readings from 30 minutes
  before to 3 hours after it, when there are at least two.

Health never tells an app that reading was refused: a refused category just
looks empty, so the app shows nothing for it instead of an error.

While the switch is off the app does not touch Health at all, so a meal edited
or deleted in that time keeps its old entry there. What is already in Health
stays; remove it in the Health app under the Platewise source. A failed write
is shown in Settings under the switch, not on the meal.

Not built: changing the protein goal on workout days, and any analysis linking
sleep to late meals or caffeine.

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

runs 55 tests on the Mac: nutrition maths, keeping manual weights across a re-analysis, drinks (hydration credit, units, alcohol, the water goal, drink answers from the model), decoding and clamping of the model's
answer, request shape and headers, response and error parsing, retry
behaviour, and the depth geometry against synthetic scenes (a box on a table,
tilted camera, sensor noise, missing depth).

```bash
xcodebuild -project Platewise.xcodeproj -scheme Platewise -destination 'platform=iOS Simulator,name=iPhone 16 Pro' test
```

runs the app's own 30 tests on the simulator, including how a meal is turned
into Apple Health samples, how a failed save is reported, which day a meal is
logged to, and logging water and drinks against an in-memory store.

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
- **One photo per meal, portrait only.** There is no barcode scanning or
  manual food search yet.
