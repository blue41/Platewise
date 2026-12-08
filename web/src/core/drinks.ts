import { type DrinkKind, type Ingredient, type Nutrients, ingredient, nutrients, short } from './nutrition';

export const DRINK_KINDS: DrinkKind[] = [
  'water', 'sparklingWater', 'tea', 'coffee', 'milk', 'juice', 'smoothie', 'soda',
  'sportsDrink', 'energyDrink', 'beer', 'wine', 'cocktail', 'spirits', 'other',
];

/**
 * The share of a drink's volume that counts toward the water goal. The one
 * place these defaults live; rough conventions, not medical figures.
 */
export function hydrationFactor(kind: DrinkKind): number {
  switch (kind) {
    case 'water': case 'sparklingWater': case 'sportsDrink': return 1.0;
    case 'tea': case 'milk': return 0.9;
    case 'juice': case 'soda': return 0.85;
    case 'coffee': case 'smoothie': case 'other': return 0.8;
    case 'energyDrink': return 0.7;
    case 'beer': return 0.5;
    case 'wine': case 'cocktail': return 0.2;
    case 'spirits': return 0;
  }
}

export const DRINK_LABEL: Record<DrinkKind, string> = {
  water: 'Water', sparklingWater: 'Sparkling water', tea: 'Tea', coffee: 'Coffee', milk: 'Milk',
  juice: 'Juice', smoothie: 'Smoothie', soda: 'Soda', sportsDrink: 'Sports drink', energyDrink: 'Energy drink',
  beer: 'Beer', wine: 'Wine', cocktail: 'Cocktail', spirits: 'Spirits', other: 'Other drink',
};

export const DRINK_ICON: Record<DrinkKind, string> = {
  water: '💧', sparklingWater: '💧', tea: '🍵', coffee: '☕', milk: '🥛', juice: '🧃', smoothie: '🥤', soda: '🥤',
  sportsDrink: '🥤', energyDrink: '⚡', beer: '🍺', wine: '🍷', cocktail: '🍸', spirits: '🥃', other: '🥤',
};

/** The value the model uses for a kind in its answer. */
export function payloadName(kind: DrinkKind): string {
  switch (kind) {
    case 'sparklingWater': return 'sparkling_water';
    case 'sportsDrink': return 'sports_drink';
    case 'energyDrink': return 'energy_drink';
    default: return kind;
  }
}

/** "none", or anything unrecognised, is not a drink. */
export function kindFromPayload(name: string | undefined | null): DrinkKind | undefined {
  return DRINK_KINDS.find((k) => payloadName(k) === name);
}

export const Alcohol = {
  gramsPerMl: 0.789,
  gramsPer100Ml(abvPercent: number): number {
    return Math.max(0, Math.min(abvPercent, 100)) * this.gramsPerMl;
  },
  abvPercent(gramsPer100Ml: number): number {
    return Math.max(0, gramsPer100Ml) / this.gramsPerMl;
  },
  /** US 14 g (NIAAA), Canada 13.45 g (Health Canada), UK 8 g per unit (NHS), elsewhere 10 g. */
  gramsPerStandardDrink(region: string | undefined): number {
    switch (region?.toUpperCase()) {
      case 'US': return 14;
      case 'CA': return 13.45;
      case 'GB': return 8;
      default: return 10;
    }
  },
  standardDrinks(grams: number, region: string | undefined): number {
    return Math.max(0, grams) / this.gramsPerStandardDrink(region);
  },
};

/** The browser's region, e.g. "CA" from "en-CA". */
export function browserRegion(): string | undefined {
  const lang = typeof navigator !== 'undefined' ? navigator.language : undefined;
  if (!lang) return undefined;
  try {
    return new Intl.Locale(lang).maximize().region;
  } catch {
    return lang.split('-')[1];
  }
}

/** "1.3 drinks" */
export function standardDrinksText(alcoholG: number, region = browserRegion()): string {
  const drinks = short(Alcohol.standardDrinks(alcoholG, region));
  return `${drinks} ${drinks === '1' ? 'drink' : 'drinks'}`;
}

/** "1.3 drinks · 18 g" */
export function alcoholText(alcoholG: number, region = browserRegion()): string {
  return `${standardDrinksText(alcoholG, region)} · ${short(alcoholG)} g`;
}

export type VolumeUnit = 'ml' | 'floz';
export const ML_PER_FLOZ = 29.5735295625;

/** The unit for a stored setting: "ml", "floz", or anything else to follow the region. */
export function resolveUnit(setting: string, usesUSMeasures = ['US', 'LR', 'MM'].includes(browserRegion() ?? '')): VolumeUnit {
  if (setting === 'ml' || setting === 'floz') return setting;
  return usesUSMeasures ? 'floz' : 'ml';
}

export const Volume = {
  symbol: (u: VolumeUnit) => (u === 'ml' ? 'mL' : 'fl oz'),
  fromMl: (u: VolumeUnit, ml: number) => (u === 'ml' ? ml : ml / ML_PER_FLOZ),
  toMl: (u: VolumeUnit, value: number) => (u === 'ml' ? value : value * ML_PER_FLOZ),
  quickAdds: (u: VolumeUnit) => (u === 'ml' ? [250, 500] : [8, 16]),
  goalStep: (u: VolumeUnit) => (u === 'ml' ? 250 : 8),
  steppedGoal(u: VolumeUnit, ml: number, up: boolean): number {
    const steps = Math.round(this.fromMl(u, ml) / this.goalStep(u)) + (up ? 1 : -1);
    return Math.min(Math.max(this.toMl(u, steps * this.goalStep(u)), WaterGoal.minMl), WaterGoal.maxMl);
  },
  /** "250 mL", "8 fl oz", "8.5 fl oz". */
  text(u: VolumeUnit, ml: number): string {
    const amount = this.fromMl(u, ml);
    const digits = u === 'floz' && Math.abs(amount - Math.round(amount)) >= 0.05 ? 1 : 0;
    return `${amount.toLocaleString(undefined, { minimumFractionDigits: digits, maximumFractionDigits: digits })} ${this.symbol(u)}`;
  },
};

export const WaterGoal = {
  defaultMl: 2000,
  minMl: 500,
  maxMl: 6000,
  progress(hydrationMl: number, goalMl: number): number {
    if (!(goalMl > 0) || !Number.isFinite(hydrationMl) || hydrationMl <= 0) return 0;
    return Math.min(1, hydrationMl / goalMl);
  },
  remainingMl(hydrationMl: number, goalMl: number): number {
    return Math.max(0, goalMl - Math.max(0, hydrationMl));
  },
};

/** A drink item. `factor` defaults to the kind's hydration factor. */
export function drinkItem(name: string, kind: DrinkKind, volumeMl: number, per100Ml: Nutrients, factor?: number): Ingredient {
  const values = { ...per100Ml, hydrationMl: 100 * Math.min(Math.max(factor ?? hydrationFactor(kind), 0), 1) };
  return ingredient({ name, grams: Math.max(0, volumeMl), per100g: values, confidence: 'high', drink: kind });
}

export interface DrinkPreset {
  id: string;
  name: string;
  kind: DrinkKind;
  servingMl: number;
  per100Ml: Nutrients;
}

const preset = (id: string, name: string, kind: DrinkKind, servingMl: number, per100: Partial<Nutrients>): DrinkPreset =>
  ({ id, name, kind, servingMl, per100Ml: nutrients(per100) });

export const WATER = preset('water', 'Water', 'water', 250, { waterMl: 100 });

export const DRINK_PRESETS: DrinkPreset[] = [
  WATER,
  preset('sparkling', 'Sparkling water', 'sparklingWater', 330, { waterMl: 100 }),
  preset('coffee', 'Black coffee', 'coffee', 240, { kcal: 1, caffeineMg: 40, waterMl: 99 }),
  preset('espresso', 'Espresso', 'coffee', 30, { kcal: 9, proteinG: 0.1, carbsG: 1.7, fatG: 0.2, caffeineMg: 212, waterMl: 98 }),
  preset('latte', 'Latte', 'coffee', 350, { kcal: 50, proteinG: 2.7, carbsG: 4.2, fatG: 2.5, sugarG: 4.2, saturatedFatG: 1.5, caffeineMg: 22, waterMl: 90 }),
  preset('blackTea', 'Black tea', 'tea', 240, { kcal: 1, caffeineMg: 20, waterMl: 99 }),
  preset('greenTea', 'Green tea', 'tea', 240, { kcal: 1, caffeineMg: 12, waterMl: 99 }),
  preset('orangeJuice', 'Orange juice', 'juice', 250, { kcal: 45, proteinG: 0.7, carbsG: 10.4, fatG: 0.2, fiberG: 0.2, sugarG: 8.4, waterMl: 88 }),
  preset('milk', 'Whole milk', 'milk', 250, { kcal: 61, proteinG: 3.2, carbsG: 4.8, fatG: 3.3, sugarG: 4.8, sodiumMg: 43, saturatedFatG: 1.9, waterMl: 88 }),
  preset('cola', 'Cola', 'soda', 355, { kcal: 42, carbsG: 10.6, sugarG: 10.6, caffeineMg: 9.6, waterMl: 89 }),
  preset('energy', 'Energy drink', 'energyDrink', 250, { kcal: 45, carbsG: 11, sugarG: 11, sodiumMg: 40, caffeineMg: 32, waterMl: 88 }),
  preset('sports', 'Sports drink', 'sportsDrink', 500, { kcal: 24, carbsG: 6, sugarG: 5.5, sodiumMg: 41, waterMl: 94 }),
  preset('smoothie', 'Fruit smoothie', 'smoothie', 350, { kcal: 55, proteinG: 1, carbsG: 12.5, fatG: 0.3, fiberG: 1, sugarG: 10, waterMl: 85 }),
  preset('beer', 'Beer (5%)', 'beer', 355, { kcal: 43, proteinG: 0.5, carbsG: 3.6, waterMl: 92, alcoholG: Alcohol.gramsPer100Ml(5) }),
  preset('wine', 'Wine (12.5%)', 'wine', 150, { kcal: 85, proteinG: 0.1, carbsG: 2.6, sugarG: 0.6, waterMl: 86, alcoholG: Alcohol.gramsPer100Ml(12.5) }),
  preset('cocktail', 'Cocktail (15%)', 'cocktail', 120, { kcal: 140, carbsG: 9, sugarG: 8, waterMl: 76, alcoholG: Alcohol.gramsPer100Ml(15) }),
  preset('spirits', 'Spirits (40%)', 'spirits', 44, { kcal: 222, waterMl: 60, alcoholG: Alcohol.gramsPer100Ml(40) }),
];

export function presetItem(p: DrinkPreset, volumeMl?: number): Ingredient {
  return drinkItem(p.name, p.kind, volumeMl ?? p.servingMl, p.per100Ml);
}
