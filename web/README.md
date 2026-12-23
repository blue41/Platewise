# Platewise for the web

The Platewise iOS app as a web app, with the same features: log a meal from a
photo, Check Food, water and drinks, Trends, Menu Lens, goals and settings.
It is a React + TypeScript site (Vite) with a small Platewise server
(`../backend`). The log is kept in the browser (IndexedDB). Photos, and Menu
Lens text, go to the Platewise server, which holds the Claude key and asks
Claude. The browser never sees or stores a key.

## Running it

Start the server first (see `../backend/README.md`), then:

```bash
cd web
npm ci
npm run dev        # http://localhost:5173, /api goes to the server on 127.0.0.1:8787
npm test           # tests of the shared logic and the server client
npm run build      # static site in web/dist
npm run build:hosted  # the same, copied to web/built, the committed copy the hosted app serves (commit it; see backend/HOSTING.md)
```

`PLATEWISE_API=http://127.0.0.1:9000 npm run dev` points `/api` somewhere
else. The built site expects the server on the same origin under `/api`.
Never put a key in a `VITE_` variable: those are built into the page.

Open the site over HTTPS (or localhost) on a phone to use the camera. Add
`?demoAnalyzer` to the address to make every analysis use the canned answer,
like the iOS `-demoAnalyzer` flag. In development, *Try a Demo Meal* and
*Try a Demo Drink* use canned answers too, unless the address has `?viaServer`.

The server picks the Claude model; the web app has no Model picker (also a switch in `src/core/features.ts`).

When analysis fails (the server is down, not set up, busy or the photo can't
be read), the app says so in plain words, logs nothing, and offers Try Again
where it can help; Drink by photo also offers one-tap water.

## How each iOS feature works here

| iOS | Web |
| --- | --- |
| Claude requests | Through the Platewise server, which holds the key and the prompts; the browser sends the photo and a short text. |
| Drink by photo | The **Photo** button on the water card: Claude reads the drink, you confirm the size and type, tap **Log**, and Undo is there for a few seconds. Up to five recent drinks show as one-tap chips. |
| Camera capture | The phone's camera through the file picker (`capture`), or a live camera view on a computer. |
| Depth without LiDAR | The Platewise server estimates depth from the photo (and scales it to a marked scale reference), and `src/core/depth.ts` turns it into the same measurements as phone depth. A small badge says where sizes came from: **Depth: Server**, **Depth: LiDAR** or **Visual estimate**. If depth fails or takes more than 5 s, the meal or drink is sized by eye with "Estimated without depth"; logging is never held up. |
| LiDAR portion sizing | **iPhone (hidden until Phase 3, switch in `src/core/features.ts`):** *Take Photo with LiDAR* opens the Platewise iOS app (`platewise://capture`), which takes the photo with LiDAR, measures it with its own code, and opens the page again in Safari with the photo and measurements after `#lidar=`. The analysis then runs in the web app as usual. **Android, Chrome with ARCore depth:** *Take Photo with Depth* uses WebXR depth sensing and raw camera access. The depth map goes through a straight port of `DepthGeometry.swift` (`src/core/depth.ts`), so Claude gets the same measurements and the height map shows on the photo. **Everywhere else:** mark a scale reference (bank card, coin, plate size or any object) and tap it on the photo; Claude sizes portions against it. |
| Apple Health | Two iOS Shortcuts carry data between Safari and Health (setup steps are in Settings). *Platewise Save* writes each entry's 23 nutrients with Log Health Sample; *Platewise Health* reads active and resting energy, steps, workouts, sleep, weight, body fat and glucose and opens the app with them after the `#`, which is never sent to a server. |
| Menu Lens (Vision + ARKit) | Text recognition runs in the browser (Tesseract.js, served from this site), about once a second on the live camera, or once on a photo. Only the text goes to Claude. Dish photos come from Wikipedia as on iOS. |
| SwiftData log | IndexedDB, with Export and Restore Backup in Settings. |
| Home Screen app | Add to Home Screen from Safari's share menu: it opens full screen with its own icon. |
| Keychain | Not needed: the Claude key stays on the server. |

`src/core` is a port of `PlateCore`: the same prompts (word for word), JSON
schema, clamping, retry and fallback rules, drinks maths, food-check verdicts,
menu matching and depth geometry. Its tests are in `src/core/__tests__`.

## Limits worth knowing

- **The LiDAR handoff is not checked on a phone yet.** The web side was tested
  with a made-up handoff; the iOS side (`Platewise/Capture/WebHandoff.swift`
  and the `platewise` URL scheme in `Config/Platewise-Info.plist`) has not been
  built yet. It needs the iOS app installed, and returns to Safari, not to a
  Home Screen copy of the web app, because iPhone gives Home Screen web apps
  their own storage. The photo travels in the address (about 200 KB).
- **Without LiDAR**, your usual plate size is remembered and pre-filled, and
  Claude is told to use any bank card or coin it can see.

- **Depth on the web is not checked on a phone yet.** It follows the WebXR
  Depth Sensing and Raw Camera Access specs and is tested only through the
  shared geometry against synthetic depth maps. ARCore depth is rougher than
  LiDAR, and Claude is told so. iPhone Safari has no WebXR, so on iPhone the
  scale reference is the way to size portions.
- **The Apple Health shortcuts are not checked on a phone yet.** Shortcuts can
  add Health entries but cannot change or delete them, so an entry edited or
  deleted after it was sent is flagged on Today with steps to remove the old
  one in the Health app. Android's Health Connect has no web access.
- **Menu Lens cards follow the text, not the table.** There is no ARKit
  anchoring in a browser, so a dish's card shows while its line can be read.
  Text recognition expects the menu the right way up.
- **The server has no sign-in or rate limit yet.** It only listens on this
  machine (127.0.0.1). Before it is reachable by anyone else it needs both,
  or anyone could spend the Claude key.
- **Drink by photo has no LiDAR or depth sizing on the web.** Sizes come from
  the photo alone.
- Each browser has its own log. Use Export and Restore Backup to move it.
