// Outside src/ so it can use Node's file system without Node types in the app's build.
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { claudeContract } from '../src/core/contract';

const contractPath = fileURLToPath(new URL('../../backend/platewise_api/contract.json', import.meta.url));

describe('contract with the server', () => {
  it('is the one the server loads', () => {
    const current = JSON.stringify(claudeContract(), null, 2) + '\n';
    if (process.env.UPDATE_CONTRACT) writeFileSync(contractPath, current);
    expect(readFileSync(contractPath, 'utf8'), 'run `UPDATE_CONTRACT=1 npm test` in web/').toBe(current);
  });

  it('covers every request the browser makes, with closed schemas', () => {
    const c = claudeContract();
    expect(Object.keys(c.requests).sort()).toEqual(['check', 'drink', 'meal', 'menu']);
    expect(c.requests.menu.image).toBe(false);
    expect(c.requests.menu.fallbacks).toBe(false);
    for (const r of Object.values(c.requests)) {
      expect(r.system.length).toBeGreaterThan(200);
      expect((r.schema as { additionalProperties: boolean }).additionalProperties).toBe(false);
    }
    expect(c.requests.check.system).toContain(c.requests.meal.system);
    expect(JSON.stringify(c.requests.check.schema)).toContain('assessment');
    expect(JSON.stringify(c.requests.meal.schema)).not.toContain('assessment');
  });
});

