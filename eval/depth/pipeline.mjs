// The web app's own steps, for the eval harness. Reads one JSON request per line
// on stdin and answers one JSON line each:
//   {"op": "geometry", "frame": <server frame>}                -> {"geometry": PortionGeometry | null}
//   {"op": "text", "kind": "meal"|"drink", "geometry"?, "reference"?} -> {"text": "<user turn the app would send>"}
//   {"op": "decode", "kind": "meal"|"drink", "answer": "<Claude's JSON>"} -> {"grams"?, "volume_ml"?, "name"}
// Run with: node --experimental-transform-types --no-warnings --import ./eval/depth/register.mjs eval/depth/pipeline.mjs
import { createInterface } from 'node:readline';
import { estimatePortion } from '../../web/src/core/depth.ts';
import { decodeDepthFrame } from '../../web/src/core/serverDepth.ts';
import { userText } from '../../web/src/core/prompts.ts';
import { drinkPhotoUserText, decodeDrinkReading } from '../../web/src/core/drinkPhoto.ts';
import { decodeAnalysis } from '../../web/src/core/payload.ts';

const handle = (req) => {
  switch (req.op) {
    case 'geometry': {
      const g = estimatePortion(decodeDepthFrame(req.frame));
      return { geometry: g ? { ...g, source: 'server', ...(req.calibrated ? { calibrated: true } : {}) } : null };
    }
    case 'text':
      return { text: req.kind === 'drink' ? drinkPhotoUserText(req.geometry ?? undefined) : userText(undefined, 'log', { geometry: req.geometry ?? undefined, reference: req.reference ?? undefined, lookForReference: !req.reference }) };
    case 'decode': {
      if (req.kind === 'drink') {
        const r = decodeDrinkReading(req.answer);
        return { name: r.name, volume_ml: r.isDrink ? r.volumeMl : null };
      }
      const a = decodeAnalysis(req.answer);
      return { name: a.dishName, grams: a.items.reduce((sum, i) => sum + i.grams, 0) };
    }
    default:
      throw new Error(`unknown op ${req.op}`);
  }
};

for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  let out;
  try {
    out = handle(JSON.parse(line));
  } catch (e) {
    out = { error: String(e?.message ?? e) };
  }
  process.stdout.write(JSON.stringify(out) + '\n');
}
