import { describe, expect, it } from 'vitest';
import { DRINK_KINDS, DRINK_PRESETS, Volume, presetItem } from '../drinks';
import {
  DrinkDraft, DrinkSizes, type DrinkReading, READABLE_PRESETS, again, decodeDrinkReading, drinkPhotoSchema, drinkPhotoUserText,
  loggedText, midSentence, presetNamed, presetPayloadName, recentDrinks, typicalPreset,
} from '../drinkPhoto';
import { ClaudeError } from '../errors';
import { ingredient, nutrients } from '../nutrition';

const preset = (id: string) => DRINK_PRESETS.find((p) => p.id === id)!;
const reading = (id: string, over: Partial<DrinkReading> = {}): DrinkReading => ({
  isDrink: true, name: preset(id).name, preset: preset(id), container: 'glass', volumeMl: 250, confidence: 'medium', note: '', ...over,
});
const answer = (over: Record<string, unknown> = {}) => JSON.stringify({
  is_drink: true, name: 'Water', drink: 'water', sugar_free: false, container: 'glass', volume_ml: 250, confidence: 'medium', note: 'Sized from the glass.', ...over,
});

describe('reading the answer', () => {
  it('reads a glass of water as water with a volume and no caffeine or sugar', () => {
    const read = decodeDrinkReading(answer());
    expect(read.isDrink).toBe(true);
    expect(read.preset.kind).toBe('water');
    expect(read.volumeMl).toBe(250);
    const draft = new DrinkDraft(read);
    expect(draft.item.drink).toBe('water');
    expect(draft.totals.caffeineMg).toBe(0);
    expect(draft.totals.sugarG).toBe(0);
    expect(draft.totals.hydrationMl).toBeCloseTo(250);
    expect(draft.headline).toBe('Looks like water');
  });

  it('takes the figures from the preset, not the model', () => {
    const draft = new DrinkDraft(decodeDrinkReading(answer({ name: 'Iced latte', drink: 'latte', container: 'cup', volume_ml: 350 })));
    expect(draft.preset.id).toBe('latte');
    expect(draft.totals.caffeineMg).toBeCloseTo(77);
    expect(draft.totals.sugarG).toBeCloseTo(14.7);
  });

  it('guesses alcohol strength from the drink type', () => {
    const draft = new DrinkDraft(decodeDrinkReading(answer({ name: 'Lager', drink: 'beer', container: 'bottle', volume_ml: 330 })));
    expect(draft.totals.alcoholG).toBeCloseTo(330 * 0.05 * 0.789);
  });

  it('takes the sugar out of a diet soda but not a latte', () => {
    expect(new DrinkDraft(decodeDrinkReading(answer({ drink: 'cola', sugar_free: true, volume_ml: 355 }))).totals.sugarG).toBe(0);
    expect(new DrinkDraft(decodeDrinkReading(answer({ drink: 'latte', sugar_free: true }))).totals.sugarG).toBeGreaterThan(0);
  });

  it('reports no drink, and makes odd values safe', () => {
    expect(decodeDrinkReading(answer({ is_drink: false, volume_ml: 0 })).isDrink).toBe(false);
    const odd = decodeDrinkReading('Here: ' + answer({ drink: 'espresso', container: 'thimble', volume_ml: 0 }));
    expect(odd.container).toBe('other');
    expect(odd.volumeMl).toBe(30);
    expect(decodeDrinkReading(answer({ volume_ml: 99999 })).volumeMl).toBe(3000);
    expect(decodeDrinkReading(answer({ drink: 'kombucha' })).preset.id).toBe('other');
    expect(() => decodeDrinkReading('nothing')).toThrow(ClaudeError);
    expect(() => decodeDrinkReading('{"is_drink":"yes"}')).toThrow(ClaudeError);
  });

  it('names every preset once and reads each back', () => {
    const names = READABLE_PRESETS.map(presetPayloadName);
    expect(new Set(names).size).toBe(names.length);
    expect(names).toContain('black_tea');
    for (const p of READABLE_PRESETS) expect(presetNamed(presetPayloadName(p))).toBe(p);
    const schema = drinkPhotoSchema() as { properties: { drink: { enum: string[] } }; required: string[]; additionalProperties: boolean };
    expect(schema.properties.drink.enum).toEqual(names);
    expect(schema.additionalProperties).toBe(false);
    expect(schema.required).toHaveLength(8);
    expect(drinkPhotoUserText()).toContain('No depth measurements');
  });
});

describe('sizes', () => {
  it('offers common sizes for the container, in mL or fl oz', () => {
    expect(DrinkSizes.common('glass', 'water', 'ml')).toEqual([200, 250, 350]);
    expect(DrinkSizes.common('bottle', 'water', 'ml')).toEqual([330, 500, 750]);
    expect(DrinkSizes.common('mug', 'coffee', 'ml')).toEqual([250, 350]);
    expect(DrinkSizes.common('glass', 'water', 'floz').map((ml) => Volume.text('floz', ml))).toEqual(['6 fl oz', '8 fl oz', '12 fl oz']);
  });

  it('puts the size in plain words', () => {
    expect(DrinkSizes.text(250, 'glass', 'ml')).toBe('About a glass · 250 mL');
    expect(DrinkSizes.phrase(150, 'glass')).toBe('A small glass');
    expect(DrinkSizes.phrase(350, 'glass')).toBe('A large glass');
    expect(DrinkSizes.phrase(250, 'other')).toBe('About a drink');
  });

  it('steps about a quarter and updates the figures', () => {
    let draft = new DrinkDraft(reading('latte', { container: 'cup', volumeMl: 350 }));
    const before = draft.totals.caffeineMg;
    draft = draft.stepped(true, 'ml');
    expect(draft.volumeMl).toBe(440);
    expect(draft.totals.caffeineMg).toBeCloseTo((before * 440) / 350);
    expect(draft.stepped(false, 'ml').volumeMl).toBe(350);
    expect(DrinkSizes.stepped(3000, true, 'ml')).toBe(3000);
    expect(DrinkSizes.stepped(15, false, 'ml')).toBe(15);
  });
});

describe('changing the type', () => {
  it('refills caffeine, sugar and hydration from the presets', () => {
    let draft = new DrinkDraft(reading('water'));
    draft = draft.withKind('coffee');
    expect(draft.name).toBe('Coffee');
    expect(draft.totals.caffeineMg).toBeCloseTo(100);
    expect(draft.totals.hydrationMl).toBeCloseTo(200);
    expect(draft.volumeMl).toBe(250);
    draft = draft.withKind('soda');
    expect(draft.totals.sugarG).toBeCloseTo(26.5);
    expect(draft.withKind('water').totals.caffeineMg).toBe(0);
  });

  it('goes back to what was read', () => {
    const draft = new DrinkDraft(reading('latte', { name: 'Iced latte' }));
    expect(draft.withKind('tea').withKind('coffee').name).toBe('Iced latte');
  });

  it('has a preset for every kind and shows an unusual one first', () => {
    for (const k of DRINK_KINDS) expect(typicalPreset(k).kind).toBe(k);
    expect(new DrinkDraft(reading('water')).chipKinds).toEqual(['water', 'coffee', 'tea', 'juice', 'soda']);
    const beer = new DrinkDraft(reading('beer'));
    expect(beer.chipKinds[0]).toBe('beer');
    expect(new Set([...beer.chipKinds, ...beer.otherKinds])).toEqual(new Set(DRINK_KINDS));
  });

  it('keeps names with capitals as they are mid-sentence', () => {
    expect(midSentence('Iced latte')).toBe('iced latte');
    expect(midSentence('IPA')).toBe('IPA');
    expect(midSentence('Coca-Cola')).toBe('Coca-Cola');
  });
});

describe('recent drinks', () => {
  const now = 1_800_000_000_000;
  const logged = (id: string, ml: number, daysAgo: number) => ({ item: presetItem(preset(id), ml), date: now - daysAgo * 86_400_000 });

  it('keeps five distinct drinks from the last 14 days, newest first', () => {
    const recent = recentDrinks([
      logged('latte', 350, 3), logged('water', 250, 0.1), logged('latte', 350, 1), logged('cola', 355, 2),
      logged('latte', 240, 4), logged('blackTea', 240, 5), logged('beer', 355, 6), logged('orangeJuice', 250, 7),
      logged('milk', 250, 15),
    ], now);
    expect(recent.map((i) => i.name)).toEqual(['Water', 'Latte', 'Cola', 'Latte', 'Black tea']);
  });

  it('leaves out what it is told to, food, and the future', () => {
    const food = { item: ingredient({ name: 'Rice', grams: 150, per100g: nutrients({ kcal: 130 }) }), date: now };
    expect(recentDrinks([logged('water', 250, 1), logged('cola', 355, -1), food], now, (i) => i.drink === 'water')).toEqual([]);
  });

  it('logs the same drink again as a new entry, and says so', () => {
    const latte = presetItem(preset('latte'), 350);
    const copy = again(latte);
    expect(copy.id).not.toBe(latte.id);
    expect({ ...copy, id: '' }).toEqual({ ...latte, id: '' });
    expect(loggedText(presetItem(preset('water'), 250), 'ml')).toBe('Logged 250 mL of water');
  });
});
