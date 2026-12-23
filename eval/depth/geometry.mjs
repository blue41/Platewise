// Turns server depth frames into portion measurements with the web app's own
// code (web/src/core/depth.ts), so the eval measures exactly what the app does.
//
// Input (stdin): one JSON object per line, {"id": ..., "frame": <the /api/depth frame>}
// Output (stdout): one JSON object per line, {"id": ..., "geometry": <PortionGeometry or null>, "ms": ...}
// Needs Node 22.18+ (runs TypeScript files directly).
import { createInterface } from 'node:readline';
import { estimatePortion } from '../../web/src/core/depth.ts';
import { decodeDepthFrame } from '../../web/src/core/serverDepth.ts';

const lines = createInterface({ input: process.stdin });
for await (const line of lines) {
  if (!line.trim()) continue;
  const { id, frame } = JSON.parse(line);
  const started = performance.now();
  const geometry = estimatePortion(decodeDepthFrame(frame)) ?? null;
  process.stdout.write(JSON.stringify({ id, geometry, ms: Math.round((performance.now() - started) * 10) / 10 }) + '\n');
}
