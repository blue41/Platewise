// Copies the text-recognition engine and its English model into public/, so
// Menu Lens works without fetching them from a CDN at run time.
import { cpSync, mkdirSync, readdirSync, rmSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const modules = join(root, 'node_modules');
const out = join(root, 'public', 'tesseract');
rmSync(out, { recursive: true, force: true }); // (nothing stale left behind)
mkdirSync(join(out, 'core'), { recursive: true });
mkdirSync(join(out, 'lang'), { recursive: true });
cpSync(join(modules, 'tesseract.js/dist/worker.min.js'), join(out, 'worker.min.js'));
// Only the files tesseract.js loads: given a folder as corePath, it picks one of these by the browser's features
// (relaxed SIMD, SIMD, or neither) and imports it. Each carries its WebAssembly inline, so the separate .wasm files and
// their small .js loaders are never fetched, and are left out (about 8.8 MB).
for (const file of readdirSync(join(modules, 'tesseract.js-core'))) {
  if (/^tesseract-core(-simd|-relaxedsimd)?-lstm\.wasm\.js$/.test(file)) cpSync(join(modules, 'tesseract.js-core', file), join(out, 'core', file));
}
cpSync(join(modules, '@tesseract.js-data/eng/4.0.0_best_int/eng.traineddata.gz'), join(out, 'lang', 'eng.traineddata.gz'));
console.log('Copied the OCR engine to public/tesseract');
