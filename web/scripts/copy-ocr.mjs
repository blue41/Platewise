// Copies the text-recognition engine and its English model into public/, so
// Menu Lens works without fetching them from a CDN at run time.
import { cpSync, mkdirSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const modules = join(root, 'node_modules');
const out = join(root, 'public', 'tesseract');
mkdirSync(join(out, 'core'), { recursive: true });
mkdirSync(join(out, 'lang'), { recursive: true });
cpSync(join(modules, 'tesseract.js/dist/worker.min.js'), join(out, 'worker.min.js'));
for (const file of readdirSync(join(modules, 'tesseract.js-core'))) {
  if (/^tesseract-core.*\.(js|wasm)$/.test(file) && file.includes('lstm')) cpSync(join(modules, 'tesseract.js-core', file), join(out, 'core', file));
}
cpSync(join(modules, '@tesseract.js-data/eng/4.0.0_best_int/eng.traineddata.gz'), join(out, 'lang', 'eng.traineddata.gz'));
console.log('Copied the OCR engine to public/tesseract');
