# Server depth: latency benchmark and paired-photo eval

Two tools for Phase 2 (server-side metric depth):

- `bench.py` measures how long the web app's depth step takes, end to end.
- `run_eval.py` compares server depth with native iPhone LiDAR on paired photos,
  against the spec's bar.

Both run the web app's own code for the browser-side steps: `geometry.mjs` and
`pipeline.mjs` load `web/src/core/*.ts` directly. Both need the Platewise server
running with depth on (`backend/README.md`, "Server-side depth").

## Latency benchmark

```bash
backend/.venv/bin/python eval/depth/bench.py --runs 20 --out /tmp/bench.json path/to/photos/*.jpg
```

Each run does what the browser does:

1. Shrinks the photo to 768 px and encodes a JPEG.
2. POSTs it to `/api/depth`.
3. Turns the answer into measurements with `depth.ts`.

Every run changes a 16×16 corner patch, so the server's cache never answers. The
report gives p50/p95 for the whole step and for each part, the first run per
photo, how many runs went over 5 s, and how many cache hits it saw (expected 0).

## Paired-photo accuracy eval

**The pass bar** (spec, Phase 2): median error within ±20% of native Pro iPhone
LiDAR, and at least 75% of items within ±25%, on at least 15 real plates, bowls
and drinks.

### Once the photos arrive

There are no paired photos yet. `eval/depth/pairs/` doesn't exist until you
create it; git ignores it, so photos never get committed.

1. Put the photos and LiDAR files in `eval/depth/pairs/`, and copy the example manifest there:

   ```bash
   mkdir -p eval/depth/pairs && cp eval/depth/manifest.example.json eval/depth/pairs/manifest.json
   ```

2. Fill in `eval/depth/pairs/manifest.json` (fields below), then check it. This
   needs no server and no Claude. It lists every missing file or wrong field at
   once, and warns about items that will be left out of a comparison.

   ```bash
   backend/.venv/bin/python eval/depth/run_eval.py --check
   ```

3. Start the Platewise server with depth on (`backend/README.md`, "Server-side
   depth"), then run the eval:

   ```bash
   # Geometry only. No Claude, no key needed.
   backend/.venv/bin/python eval/depth/run_eval.py

   # End to end, through Claude. The server needs its key. This is the primary comparison.
   backend/.venv/bin/python eval/depth/run_eval.py --with-claude --out /tmp/eval.json
   ```

The manifest path defaults to `eval/depth/pairs/manifest.json`; pass another
path as the first argument to use a different one. Without a `pairs/` folder,
a manifest, or a reachable server, the harness stops with a message that says
what to do instead of a traceback.

What it reports:

| Comparison | Meaning |
| --- | --- |
| `estimate_vs_lidar (primary)` | Grams (meals) or mL (drinks) from the server-depth path, vs the iOS app's LiDAR-path estimate for the same item. Also split into meals and drinks. |
| `visual_only_vs_lidar (baseline)` | The same photo with no depth: what server depth adds. |
| `geometry_volume_vs_lidar` | "Volume above table" from server depth vs from LiDAR. No Claude involved. |
| `estimate_vs_kitchen_scale`, `lidar_vs_kitchen_scale` | Both paths against a real weight or volume, when one was recorded. |

`meets_bar` is true only with at least 15 items, a median error of 20% or less,
and at least 75% of items within 25%.

## Capture checklist (for Ian)

Aim for at least 15 items: about 6 plates, 4 bowls and 5 drinks (a glass, a
mug, a cup with a lid, a bottle). Vary the food, the lighting and the table.
For each item:

1. **LiDAR capture (iPhone app).**
   - In the Platewise iOS app on the Pro iPhone, log the item with the camera as usual, so it's sized with LiDAR.
   - Before saving, write down the analysis screen's **Volume above table** (mL) and **Tallest point** (cm), under "How portions were sized".
   - Also write down the **total grams** for a meal, or the **mL** for a drink.
2. **Standard photo (same spot).** Without moving, take a normal photo with the iPhone **Camera** app at **1×**, with about the same framing: roughly 30–50 cm away, looking down at 30–60°.
3. **Copy the photo to the Mac with its metadata** (AirDrop, "All Photos Data" on). Save as JPEG: Settings → Camera → Formats → Most Compatible, or export as JPEG. The harness reads the focal length from EXIF.
4. **Optional, and very useful:** the real amount.
   - Food: weigh it on a kitchen scale, without the plate.
   - Drink: pour it into a measuring jug.
5. **Optional:** a scale reference. For some items, put a bank card or coin flat on the table in the shot. Note where it is as fractions of the photo, `x` from the left and `y` from the top. This tests calibration.

Then put the files in `eval/depth/pairs/` (git ignores it) and fill in
`pairs/manifest.json` from `manifest.example.json`:

| Field | What to put |
| --- | --- |
| `id` | A unique name, e.g. `01-pasta-plate` |
| `kind` | `plate`, `bowl` or `drink` |
| `photo` | The standard photo, JPEG or PNG (not HEIC) |
| `lidar_geometry` | A small JSON file, `{"raisedVolumeMl": 450, "maxHeightCm": 4.5}`, from step 1 |
| `lidar_estimate` | `{"grams": …}` for meals, `{"volume_ml": …}` for drinks, from step 1 |
| `truth` | `{"weight_g": …}` or `{"volume_ml": …}`, from step 4 |
| `reference` | From step 5: `{"kind": "card" \| "coin" \| "plate" \| "custom", "at": {"x": …, "y": …}}`; plus `coin` (`loonie`, `toonie`, `quarter`, `euro1` or `pound1`), `diameter_cm` or `size_cm` where they apply |
| `focal_35mm` | Optional. Only if the photo lost its EXIF: the 35 mm-equivalent focal length (iPhone 1× main camera: 24 or 26) |

`id`, `kind` and `photo` are required. Items without `lidar_estimate` are left
out of the primary comparison, items without `lidar_geometry` out of the
geometry one, and kitchen-scale comparisons only use items with `truth`.

Once Phase 3's LiDAR handoff is on, steps 1–3 can become a single capture: the
handoff returns the LiDAR photo and its measurements to the web app together.
