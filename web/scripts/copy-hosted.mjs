// Copies the built web app (dist/) to built/, the copy that is committed to git, because the hosted function serves it
// straight from the repository (as the Sim's function serves its committed pages): see backend/HOSTING.md.
// Run it with `npm run build:hosted`, and commit built/ whenever the web app changes. A backend test checks that built/
// matches a fresh build. Not under any public/ folder: the Python host leaves those out of the function.
import { cpSync, existsSync, rmSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const from = join(root, 'dist'), to = join(root, 'built');
if (!existsSync(join(from, 'index.html'))) throw new Error('No dist/index.html: run npm run build first.');
rmSync(to, { recursive: true, force: true });
cpSync(from, to, { recursive: true });
console.log('Copied dist/ to built/ (commit it)');
