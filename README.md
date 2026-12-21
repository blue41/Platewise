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

## Web app

There is also a web version with the same features in [`web/`](web/README.md): React and TypeScript, no server, the log kept in the browser. See its README for how LiDAR, Apple Health and Menu Lens work in a browser.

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

## Menu Lens

**Menu Lens** (the menu-card button at the top left of Today) shows what the
dishes on a menu look like. Point the camera at a menu, tap **Read Menu**, then
hover the viewfinder over a dish: a card appears over that line with a photo,
the dish name and one sentence on what it is. Tap the card for a larger photo
and its credit. **Choose a Menu Photo** does the same on a picture of a menu
(touch a dish instead of hovering), and **Try a Demo Menu** uses a drawn sample.

How it works:

1. **Text recognition on the phone** (Apple's Vision framework) finds the lines
   of text and where they are. The camera reads the text about twice a second.
2. **One Claude request per menu**, on **Read Menu**: the recognised lines are
   sent as text (the picture is not sent) and Claude returns which lines are
   dishes, a one-sentence description of each, and a Wikipedia title to look
   up. Nothing is sent while you are only pointing.
3. **Photos from Wikipedia.** The dish's article photo is fetched from
   Wikipedia / Wikimedia Commons. No key is needed; the dish name is what is
   sent. A hit is only used when Wikipedia describes it as food and it has a
   photo, so some dishes (house specials especially) show "No photo". The
   photo is a typical one for that kind of dish, not the restaurant's own, and
   the larger view shows the photographer, licence and a link to the source.
4. **Dishes are anchored with ARKit.** With the live camera, ARKit world
   tracking follows the phone's position in the room. When a dish's text is
   found, a ray is cast from it onto the real surface (the menu on the table
   or wall) and an ARKit anchor is placed there, so its highlight and card
   stay on that spot as the phone moves, even when the text is too blurred or
   too far away to read. The status line says how many dishes are pinned.
   - Until a surface is found under a line, its highlight follows the text.
   - The text is still read about once a second after pinning. If a dish's
     text turns up more than 3 cm from its pin (the menu was picked up or
     slid along), the pin is moved.
   - Menu photos, the demo, and devices without ARKit world tracking follow
     the text only; there is nothing to anchor to in a still picture.

Photos are kept in memory only while Menu Lens is open. Nothing is logged.

## Holding the phone sideways

Every camera in the app works with the phone held upright or on either side.
The screen itself stays in portrait, as the built-in Camera app does; what
changes is how the picture is read.

- **Meal and Check Food photos** are tagged level with how the phone is held
  when the shutter is pressed, so a sideways shot comes out as a landscape
  photo. The LiDAR height grid is turned to match the photo, so the height map
  and the measurements sent with it still line up. A "Landscape photo" label
  shows while the phone is on its side.
- **Menu Lens** reads text the right way up for the way the phone is held, and
  turns the dish card to face you. A phone lying flat over a menu on a table
  cannot tell which way it is turned, so when a direction finds no text for two
  readings in a row the next direction is tried.
- Photos chosen from the library keep whatever orientation they were taken in.

## Check Food (photo check mode)

**Check Food** on the Today screen is for deciding, not logging. Photograph a
food (or pick a photo) and the result opens as a Food Check:

- **A verdict:** Healthy choice, Fine in moderation, or Best kept occasional,
  with one sentence of reasoning, what is good about it and what to watch.
- **Nutrition facts:** the same breakdown as a logged meal, with every amount
  still editable. Change an amount and the verdict is marked as possibly out
  of date, with **Check Again** to redo it.
- **Against your day:** the food's calories as a share of your day, what you
  have left now, and what you would have left after it. This is worked out on
  the phone from your goal and today's log; none of it is sent with the photo.
- **Suggestions:** two or three practical options, such as a smaller portion,
  a swap or something to add.

Nothing is logged by checking. **Done** closes it; **Log It** saves it to the
day on screen like any other meal (the verdict itself is not stored).

The check uses the same Claude request as logging, plus one paragraph of
instructions and an `assessment` object in the answer schema. The logging
request is unchanged. The verdict is a general guide from a photo: it does not
know your health or goals and is not medical advice. **Try a Demo Check** shows
the flow offline with a canned verdict.

## Water and drinks

The Today screen has a water card: progress against a daily goal, quick-add
buttons (250 and 500 mL, or 8 and 16 fl oz), a custom amount, and **Photo** for
anything else (see Drink by photo below). It also shows the day's caffeine,
sugar and alcohol. Trends
charts water for the last seven days and averages the same four figures.

- **A drink is a log entry like a meal**, marked as a drink, with one item
  whose amount is millilitres. Editing, deleting and Apple Health therefore
  work exactly as they do for meals, and a drink's calories and macros count
  toward the day.
- **Ways to log one:** the quick-add buttons, **Photo**, a recent-drink chip,
  or a drink that turns up in a meal photo (the meal analysis is asked for
  each item's `drink_kind`, a drink's volume in millilitres and its alcohol;
  **Try a Demo Drink** walks that path offline). The Log a Drink sheet, with
  presets and every figure editable, is behind **Advanced** on the drink
  confirm screen.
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

## Drink by photo

**Photo** on the water card opens the camera for a drink (the camera also
offers the photo library). The photo is read as one drink and opens a confirm
screen with nothing to type:

- **What it shows:** "Looks like water", a plain size such as "About a glass ·
  250 mL", and caffeine, sugar and alcohol only when there is some.
- **Adjusting by tap:** **Smaller** and **Bigger** move the size by about a
  quarter, landing on round numbers. Size chips offer common sizes for the
  container (glass 200/250/350 mL, bottle 330/500/750 mL, mug 250/350 mL; wine,
  beer, cocktails and spirits get their own), in mL or fl oz as set in
  Settings. Type chips (Water, Coffee, Tea, Juice, Soda, and the rest under
  Other) change what it is.
- **Where the figures come from:** the model picks the closest preset in
  `PlateCore/Sources/PlateCore/Drinks.swift` and estimates the volume; caffeine,
  sugar, alcohol strength and the hydration credit come from the preset, not
  from the model. Changing the type fills them in again from that type's preset.
  With LiDAR the container's measured height and width go along as the size
  reference; without it the estimate comes from visual cues.
- **Log** saves it to the day on screen and Today shows "Logged 250 mL of
  water" with **Undo**. Storage and Apple Health are the same as for any other
  drink, and the photo is kept with the entry.
- **No drink in the photo:** the screen says so and offers Retake or Log a
  Drink; nothing is saved. **Analysis failed or no API key:** the error is
  shown with Try Again and quick-add water buttons.
- **Recent drinks:** up to five distinct drinks from the last 14 days appear as
  chips under the water buttons; one tap logs that drink again at the same
  size, with Undo. Plain water in a quick-add size is left out, since the
  buttons above already do that.

It is one Claude request per photo, separate from the meal analysis, which is
unchanged. `-sampleDrinkConfirm` on the command line opens the confirm screen
on a drawn sample without a camera or a key (add `latte`, `beer`, `none` or
`error` after it for the other cases); what is saved from a sample is marked
Sample and not counted. `-undoSeconds 60` keeps the Undo bar up longer when
driving the simulator by script.

Not yet checked against real photos: how often the drink kind is right and how
close the volume is.

## On-device analysis (optional)

Claude is the default engine. On iOS 27 and later, **Settings → Photo analysis →
Use on-device analysis** ("Private, free, works offline") analyses photos with
Apple's on-device model instead: no key, no cost, nothing leaves the phone.

- **Off by default**, and the choice is kept across relaunches and updates.
- **Below iOS 27** the option is not shown and nothing changes: image input for
  the system model starts with iOS 27. The app still builds for and runs on
  iOS 17; everything that touches FoundationModels is in
  `PlateCore/Sources/PlateCore/OnDeviceEngine.swift`, behind a compile gate and
  an availability check.
- **When this iPhone can't run it** the toggle is shown switched off with the
  reason: "This iPhone doesn't support Apple Intelligence.", "Turn on Apple
  Intelligence in Settings to use on-device analysis." or "The on-device model
  is still downloading." A reason added by a later iOS reads "On-device
  analysis isn't available on this iPhone right now."
- **What it covers:** meal logging, Check Food and drink by photo. It returns
  the same `MealAnalysis` as Claude, with less in it: calories, macros, fibre,
  sugar, sodium and caffeine per ingredient, without the vitamin and mineral
  breakdown. A drink keeps its kind and volume; its caffeine, sugar, alcohol
  strength and hydration credit on the confirm screen come from that kind's
  preset, as with Claude.
- **Engine badge:** every result shows "On-device" or "Claude" next to the
  confidence tag. It is saved with the entry and shown on its detail screen.
  Entries saved before this have no badge.
- **Try with Claude:** when the on-device result failed, found no food or drink,
  or came back with low confidence ("Not sure about this one."), a bordered
  **Try with Claude** button appears under it. Tapping it is the only thing that
  sends that photo to Claude; it is never done automatically. If Claude fails
  too, the on-device result stays on screen. With no key saved the button reads
  "Add a Claude key to try Claude" and opens Settings over the result, so the
  photo is not lost.
- **Turned on but not usable right now** (model still downloading, Apple
  Intelligence switched off): the analysis fails with that reason and offers
  Try with Claude. It does not quietly go to Claude.

To see it in the simulator without a camera, a key or the model (these flags
work in Debug builds only; a Release build ignores them, and reads the toggle
only from what it saved):

```bash
xcrun simctl launch booted dev.platewise.ios -startTab settings -onDeviceAvailability available -useOnDeviceAnalysis YES
```

- `-onDeviceAvailability` takes `available`, `deviceNotEligible`,
  `appleIntelligenceNotEnabled`, `modelNotReady`, `otherReason` or `unsupportedOS`.
- `-startTab settings` opens on Settings.
- `-realOnDevicePhoto meal` (or `check`, `drink`) runs a drawn photo through
  the engine chosen in Settings, with no camera; with `-useOnDeviceAnalysis YES`
  on an iOS 27 simulator that is the real on-device model. Saved as Sample.
- `-sampleOnDeviceResult ok` opens a canned on-device result with its badge;
  `low`, `none` and `error` show each case that offers Try with Claude. Add
  `-sampleHasClaudeKey YES` to see the button as it reads with a key saved.
  A sample never reaches the network, and what it saves is marked Sample.

### Comparing on-device with Claude

`plate-compare` runs both engines over the same photos and writes the quality
table the spec asks for. It is a Mac command (the on-device model also runs on
a Mac with Apple Intelligence on macOS 27):

```bash
cd PlateCore && swift run plate-compare
```

- **Photos** go in `TestPhotos/` at the top of the repo (ignored by git, so they
  are never committed): 20 photos, at least 8 of them drinks. `--photos DIR`
  points somewhere else.
- **Manifest** (optional, beside the photos): `manifest.json` or `manifest.csv`
  with `file`, `type` (`meal` or `drink`), `drink_kind`, `calories`,
  `volume_ml`. Without references nothing can be judged.
- **Claude is not called unless asked.** Add `--claude` and set
  `ANTHROPIC_API_KEY` in the environment; each photo is then billed to that
  key. With the flag but no key it stops without sending anything.
  `--no-on-device` skips the on-device engine; `--model ID` picks the Claude model.
- **Output:** `comparison.md` and `comparison.csv` in `TestPhotos/results/` (or
  `--out DIR`), with each check marked PASS, FAIL or NOT EVALUABLE: on-device
  matches Claude's drink type on at least 85% of drink photos; calories within
  20% of the reference on at least 70% of all photos and no more than 10 points
  below Claude's rate; drink volume within ±25% on at least as many photos as
  Claude minus 1. A set that is too small, a missing reference, or a run
  without Claude is NOT EVALUABLE, never a pass.

Not yet done: the comparison itself. It needs real photos with weighed or
labelled references.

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

runs 143 tests on the Mac: the on-device option (availability and its messages, when Try with Claude is offered, the on-device answer, the comparison table maths), Menu Lens (reading a menu's lines, finding dishes again, photo picking, anchoring geometry, reading sideways), food-check verdicts and the check request, nutrition maths, keeping manual weights across a re-analysis, drinks (hydration credit, units, alcohol, the water goal, drink answers from the model), drink by photo (reading the answer, sizes and steps, changing the type, recent drinks, the request with and without depth), decoding and clamping of the model's
answer, request shape and headers, response and error parsing, retry
behaviour, and the depth geometry against synthetic scenes (a box on a table,
tilted camera, sensor noise, missing depth).

```bash
xcodebuild -project Platewise.xcodeproj -scheme Platewise -destination 'platform=iOS Simulator,name=iPhone 16 Pro' test
```

runs the app's own 78 tests on the simulator, including how a meal is turned
into Apple Health samples, how a failed save is reported, which day a meal is
logged to, logging water and drinks against an in-memory store, drink by photo
with the analysis stubbed (logging, no drink, failure, Undo, recent drinks), and
the on-device option with the model and Claude stubbed (toggle, engine choice,
badge saved with the entry, no request to Claude unless asked), and Menu Lens
reading the sample menu with on-device text recognition.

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
