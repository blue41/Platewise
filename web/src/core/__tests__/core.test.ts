import { describe, expect, it } from 'vitest';
import { estimatePortion, rotateGrid, type DepthFrame } from '../depth';
import { Alcohol, DRINK_PRESETS, Volume, WaterGoal, drinkItem, hydrationFactor, presetItem, resolveUnit } from '../drinks';
import { ClaudeError } from '../errors';
import { dayFit, ratingFromPayload } from '../foodCheck';
import { DishPhotoSearch, decodeMenu, locate, menuKey, menuUserText, similarity } from '../menu';
import { ingredient, isDrinkOnly, nutrients, totals } from '../nutrition';
import { analysisSchema, decodeAnalysis } from '../payload';
import { userText } from '../prompts';
import { carryOverWeights } from '../weightEdits';

const per100 = (over: Record<string, number> = {}) => ({
  kcal: 100, protein_g: 10, carbs_g: 10, fat_g: 1, fiber_g: 1, sugar_g: 1, sodium_mg: 10,
  saturated_fat_g: 0.2, monounsaturated_fat_g: 0.3, polyunsaturated_fat_g: 0.1, cholesterol_mg: 0,
  potassium_mg: 0, calcium_mg: 0, iron_mg: 0, magnesium_mg: 0, zinc_mg: 0, vitamin_a_mcg: 0, vitamin_c_mg: 0,
  vitamin_d_mcg: 0, vitamin_b12_mcg: 0, folate_mcg: 0, caffeine_mg: 0, water_ml: 0, alcohol_g: 0, ...over,
});
const answer = (items: unknown[], extra: Record<string, unknown> = {}) => JSON.stringify({
  is_food: true, dish_name: ' Bowl ', summary: 'A bowl.', confidence: 'high', portion_notes: 'From the bowl.', items, ...extra,
});
const item = (over: Record<string, unknown> = {}) => ({
  name: 'Rice', grams: 200, drink_kind: 'none', visibility: 'visible', confidence: 'high', note: '', per_100g: per100(), ...over,
});

describe('nutrition', () => {
  it('sums totals from grams times per-100 g values', () => {
    const t = totals([
      ingredient({ name: 'a', grams: 150, per100g: nutrients({ kcal: 200, proteinG: 10 }) }),
      ingredient({ name: 'b', grams: 50, per100g: nutrients({ kcal: 100 }) }),
    ]);
    expect(t.kcal).toBe(350);
    expect(t.proteinG).toBe(15);
  });

  it('knows an all-drink entry', () => {
    expect(isDrinkOnly([presetItem(DRINK_PRESETS[0])])).toBe(true);
    expect(isDrinkOnly([])).toBe(false);
  });
});

describe('model answer', () => {
  it('decodes, trims and clamps', () => {
    const a = decodeAnalysis('Sure!\n```json\n' + answer([item({ grams: 99999, per_100g: per100({ kcal: 5000, protein_g: -3 }) })]) + '\n```');
    expect(a.dishName).toBe('Bowl');
    expect(a.items[0].grams).toBe(5000);
    expect(a.items[0].per100g.kcal).toBe(900);
    expect(a.items[0].per100g.proteinG).toBe(0);
    expect(a.items[0].per100g.hasDetail).toBe(true);
  });

  it('drops rows with no name or no weight', () => {
    const a = decodeAnalysis(answer([item({ name: ' ' }), item({ grams: 0 }), item()]));
    expect(a.items).toHaveLength(1);
  });

  it('gives drinks a hydration credit by kind, and soups their fluid', () => {
    const a = decodeAnalysis(answer([
      item({ name: 'Beer', drink_kind: 'beer', per_100g: per100({ water_ml: 92 }) }),
      item({ name: 'Soup', per_100g: per100({ water_ml: 90 }) }),
    ]));
    expect(a.items[0].drink).toBe('beer');
    expect(a.items[0].per100g.hydrationMl).toBe(50);
    expect(a.items[1].drink).toBeUndefined();
    expect(a.items[1].per100g.hydrationMl).toBe(90);
  });

  it('reads a verdict and empties a non-food answer', () => {
    const check = decodeAnalysis(answer([item()], {
      assessment: { rating: 'less_healthy', headline: ' x ', positives: ['', 'a'], concerns: [], suggestions: ['1', '2', '3', '4', '5'] },
    }));
    expect(check.assessment?.rating).toBe('lessHealthy');
    expect(check.assessment?.positives).toEqual(['a']);
    expect(check.assessment?.suggestions).toHaveLength(4);
    expect(decodeAnalysis(answer([item()], { is_food: false })).items).toEqual([]);
    expect(ratingFromPayload('weird')).toBe('moderate');
  });

  it('rejects text with no JSON', () => {
    expect(() => decodeAnalysis('no')).toThrow(ClaudeError);
  });

  it('only asks for a verdict when checking', () => {
    expect((analysisSchema('log') as { required: string[] }).required).not.toContain('assessment');
    expect((analysisSchema('check') as { required: string[] }).required).toContain('assessment');
  });
});

describe('request', () => {
  it('describes the scale reference and the note', () => {
    const text = userText('fried in butter', 'log', { reference: { reference: { kind: 'card' }, at: { x: 0.25, y: 0.8 } } });
    expect(text).toContain('85.6 × 54 mm');
    expect(text).toContain('25% from the left');
    expect(text).toContain('fried in butter');
  });
});

describe('weights across a re-analysis', () => {
  it('keeps edited weights by name and reports dropped ones', () => {
    const original = [
      ingredient({ name: 'Rice', grams: 100, per100g: nutrients() }),
      ingredient({ name: 'Oil', grams: 5, per100g: nutrients() }),
      ingredient({ name: 'Egg', grams: 50, per100g: nutrients() }),
    ];
    const shown = [{ ...original[0], grams: 250 }, { ...original[1], grams: 10 }, original[2]];
    const fresh = [ingredient({ name: '  rice ', grams: 120, per100g: nutrients() }), ingredient({ name: 'Egg', grams: 60, per100g: nutrients() })];
    const r = carryOverWeights(fresh, shown, original);
    expect(r.items[0].grams).toBe(250);
    expect(r.items[1].grams).toBe(60);
    expect(r.kept).toBe(1);
    expect(r.dropped.map((d) => d.name)).toEqual(['Oil']);
  });
});

describe('drinks', () => {
  it('uses the hydration conventions', () => {
    expect(hydrationFactor('water')).toBe(1);
    expect(hydrationFactor('spirits')).toBe(0);
    expect(drinkItem('Wine', 'wine', 150, nutrients()).per100g.hydrationMl).toBe(20);
  });

  it('counts standard drinks by region', () => {
    expect(Alcohol.standardDrinks(14, 'US')).toBe(1);
    expect(Alcohol.standardDrinks(13.45, 'CA')).toBe(1);
    expect(Alcohol.standardDrinks(8, 'GB')).toBe(1);
    expect(Alcohol.gramsPer100Ml(5)).toBeCloseTo(3.945);
  });

  it('converts units and steps the goal', () => {
    expect(resolveUnit('auto', true)).toBe('floz');
    expect(resolveUnit('auto', false)).toBe('ml');
    expect(Volume.text('ml', 250)).toBe('250 mL');
    expect(Volume.steppedGoal('ml', 2000, true)).toBe(2250);
    expect(Volume.steppedGoal('ml', 500, false)).toBe(500);
    expect(WaterGoal.progress(3000, 2000)).toBe(1);
    expect(WaterGoal.remainingMl(500, 2000)).toBe(1500);
  });
});

describe('food check', () => {
  it('works out the day fit', () => {
    const fit = dayFit(600, 2000, 1600);
    expect(fit.leftBeforeKcal).toBe(400);
    expect(fit.fits).toBe(false);
    expect(fit.shareOfBudget).toBeCloseTo(0.3);
  });
});

describe('menu', () => {
  it('decodes dishes and drops bad lines', () => {
    const lines = ['Margherita 14', 'Tomato, basil', 'Tiramisu 9'];
    const dishes = decodeMenu(JSON.stringify({ dishes: [
      { line: 0, name: 'Margherita', description: 'Pizza.', photo_search: 'Pizza Margherita' },
      { line: 0, name: 'Again', description: '', photo_search: '' },
      { line: 9, name: 'Ghost', description: '', photo_search: '' },
      { line: 2, name: ' ', description: '', photo_search: '' },
    ] }), lines);
    expect(dishes.map((d) => d.name)).toEqual(['Margherita']);
    expect(menuUserText(lines)).toContain('2: Tiramisu 9');
  });

  it('matches lines despite recognition slips', () => {
    expect(menuKey('Café, 3!')).toBe('café3');
    expect(similarity('Spaghetti Carbonara 17', 'Spaghetti Carb0nara 17')).toBeGreaterThan(0.7);
    const box = { x: 0, y: 0, width: 1, height: 0.1 };
    const found = locate([{ lineText: 'Tiramisu 9', name: 'T', description: '', photoSearch: '' }], [
      { index: 0, text: 'Espresso 3', box }, { index: 1, text: 'Tiramisu  9', box },
    ]);
    expect(found.size).toBe(1);
  });

  it('only takes food photos from Wikipedia', () => {
    expect(DishPhotoSearch.looksLikeFood('Italian pasta dish')).toBe(true);
    expect(DishPhotoSearch.looksLikeFood('American restaurant chain')).toBe(false);
    const photo = DishPhotoSearch.pick({ query: { pages: {
      '1': { title: 'Carbonara (film)', index: 1, description: '2019 film', pageimage: 'a.jpg', thumbnail: { source: 'x' } },
      '2': { title: 'Carbonara', index: 2, description: 'Italian pasta dish', pageimage: 'b.jpg', thumbnail: { source: 'https://img/b.jpg' } },
    } } });
    expect(photo?.title).toBe('Carbonara');
    expect(DishPhotoSearch.plainText('<a href="x">Jane &amp; Co</a>')).toBe('Jane & Co');
    expect(DishPhotoSearch.searchUrl('Pad thai')).toContain('origin=*');
  });
});

describe('depth geometry', () => {
  const width = 256, height = 192, focal = 200;
  function scene(distance = 0.4, tiltDegrees = 0, box = [0.1, 0.1, 0.04]): DepthFrame {
    const tilt = (tiltDegrees * Math.PI) / 180;
    const n = [0, Math.sin(tilt), -Math.cos(tilt)];
    const v = [0, Math.cos(tilt), Math.sin(tilt)];
    const axisHit = [0, 0, distance / Math.cos(tilt)];
    const depths = new Float32Array(width * height);
    for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
      const r = [(x - width / 2) / focal, (y - height / 2) / focal, 1];
      const nr = n[0] * r[0] + n[1] * r[1] + n[2] * r[2];
      let t = -distance / nr;
      const tTop = -(distance - box[2]) / nr;
      const p = [r[0] * tTop - axisHit[0], r[1] * tTop - axisHit[1], r[2] * tTop - axisHit[2]];
      const s = p[0];
      const w = p[0] * v[0] + p[1] * v[1] + p[2] * v[2];
      if (Math.abs(s) <= box[0] / 2 && Math.abs(w) <= box[1] / 2) t = tTop;
      depths[y * width + x] = t;
    }
    return { width, height, depths, fx: focal, fy: focal, cx: width / 2, cy: height / 2 };
  }

  it('measures a box on a table from above', () => {
    const g = estimatePortion(scene())!;
    expect(g.cameraDistanceCm).toBeCloseTo(40, 0);
    expect(g.maxHeightCm).toBeCloseTo(4, 0);
    expect(Math.abs(g.raisedAreaCm2 - 100)).toBeLessThan(15);
    expect(Math.abs(g.raisedVolumeMl - 400)).toBeLessThan(60);
    expect(Math.abs(g.sceneWidthCm - 51)).toBeLessThan(1);
    expect(g.heightGridCm).toHaveLength(6);
  });

  it('handles a tilted camera', () => {
    const g = estimatePortion(scene(0.45, 25, [0.12, 0.08, 0.05]))!;
    expect(Math.abs(g.tiltDegrees - 25)).toBeLessThan(1.5);
    expect(Math.abs(g.maxHeightCm - 5)).toBeLessThan(0.4);
  });

  it('gives up on missing depth and rotates grids', () => {
    const frame = scene();
    expect(estimatePortion({ ...frame, depths: new Float32Array(width * height) })).toBeUndefined();
    expect(rotateGrid([[1, 2], [3, 4]], 'cw90')).toEqual([[3, 1], [4, 2]]);
  });
});
