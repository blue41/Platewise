// No model, vendor or internal API names may reach anything a person sees:
// the UI source, the strings in the built site, or the server's error codes.
import { readdirSync, readFileSync, statSync, existsSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

const FORBIDDEN = /\b(da3|depth[ -]?anything|dinov2|metric[ -]large|bytedance|pytorch|torch|hugging ?face|safetensors)\b/i;

function files(dir: string, ext: RegExp): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    return statSync(path).isDirectory() ? files(path, ext) : ext.test(name) ? [path] : [];
  });
}

describe('no model names in the UI', () => {
  it('none in the UI, library or core source', () => {
    const hits = ['src/ui', 'src/lib', 'src/core']
      .flatMap((d) => files(join(__dirname, '..', d), /\.(tsx?|css)$/))
      .filter((f) => !f.includes('__tests__'))
      .filter((f) => FORBIDDEN.test(readFileSync(f, 'utf8')));
    expect(hits).toEqual([]);
  });

  it('none in the built site', () => {
    const dist = join(__dirname, '..', 'dist');
    if (!existsSync(dist)) return; // checked again after `npm run build`
    const hits = files(dist, /\.(js|css|html)$/).filter((f) => FORBIDDEN.test(readFileSync(f, 'utf8')));
    expect(hits).toEqual([]);
  });
});
