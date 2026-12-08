# Platewise for the web

The Platewise iOS app as a web app, with the same features: log a meal from a
photo, Check Food, water and drinks, Trends, Menu Lens, goals and settings.
It is a static React + TypeScript site (Vite). There is no server: the log is
kept in the browser (IndexedDB), and photos go straight from the browser to
the Claude API with the key entered in Settings, as on iPhone.

## Running it

```bash
cd web
npm install
npm run dev        # http://localhost:5173
npm test           # 25 tests of the shared logic
npm run build      # static site in web/dist
```

Open the site over HTTPS (or localhost) on a phone to use the camera. Any
static host works, such as GitHub Pages, Netlify or Cloudflare Pages: publish
`web/dist`. Add `?demoAnalyzer` to the address to make every analysis use the
canned answer, like the iOS `-demoAnalyzer` flag.

## How each iOS feature works here

| iOS | Web |
| --- | --- |
| Camera capture | The phone's camera through the file picker (`capture`), or a live camera view on a computer. |
| LiDAR portion sizing | **Android, Chrome with ARCore depth:** *Take Photo with Depth* uses WebXR depth sensing and raw camera access. The depth map goes through a straight port of `DepthGeometry.swift` (`src/core/depth.ts`), so Claude gets the same measurements and the height map shows on the photo. **Everywhere else:** mark a scale reference (bank card, coin, plate size or any object) and tap it on the photo; Claude sizes portions against it. |
| Apple Health | Two iOS Shortcuts carry data between Safari and Health (setup steps are in Settings). *Platewise Save* writes each entry's 23 nutrients with Log Health Sample; *Platewise Health* reads active and resting energy, steps, workouts, sleep, weight, body fat and glucose and opens the app with them after the `#`, which is never sent to a server. |
| Menu Lens (Vision + ARKit) | Text recognition runs in the browser (Tesseract.js, served from this site), about once a second on the live camera, or once on a photo. Only the text goes to Claude. Dish photos come from Wikipedia as on iOS. |
| SwiftData log | IndexedDB, with Export and Restore Backup in Settings. |
| Keychain | Browser storage (localStorage). |

`src/core` is a port of `PlateCore`: the same prompts (word for word), JSON
schema, clamping, retry and fallback rules, drinks maths, food-check verdicts,
menu matching and depth geometry. Its tests are in `src/core/__tests__`.

## Limits worth knowing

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
- **The API key lives in the browser.** Fine for a personal site. A site used
  by other people must not hold a key: put a small server in between.
- Each browser has its own log. Use Export and Restore Backup to move it.
