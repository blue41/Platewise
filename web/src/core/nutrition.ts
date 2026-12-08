/** Energy and nutrients for some amount of food. Mirrors PlateCore's `Nutrients`. */
export interface Nutrients {
  kcal: number;
  proteinG: number;
  carbsG: number;
  fatG: number;
  fiberG: number;
  sugarG: number;
  sodiumMg: number;
  // The finer breakdown: typical food-composition values, rougher than the above.
  saturatedFatG: number;
  monoFatG: number;
  polyFatG: number;
  cholesterolMg: number;
  potassiumMg: number;
  calciumMg: number;
  ironMg: number;
  magnesiumMg: number;
  zincMg: number;
  vitaminAMcg: number;
  vitaminCMg: number;
  vitaminDMcg: number;
  vitaminB12Mcg: number;
  folateMcg: number;
  caffeineMg: number;
  /** Fluid from drinks and soups, not the moisture inside solid food. */
  waterMl: number;
  /** Pure alcohol. */
  alcoholG: number;
  /** What counts toward the daily water goal. */
  hydrationMl: number;
  /** False for entries without the finer breakdown, so missing figures are hidden. */
  hasDetail: boolean;
}

export type AmountKey = Exclude<keyof Nutrients, 'hasDetail'>;

/** Every amount, so scaling and adding can never skip one. */
export const AMOUNTS: AmountKey[] = [
  'kcal', 'proteinG', 'carbsG', 'fatG', 'fiberG', 'sugarG', 'sodiumMg',
  'saturatedFatG', 'monoFatG', 'polyFatG', 'cholesterolMg',
  'potassiumMg', 'calciumMg', 'ironMg', 'magnesiumMg', 'zincMg',
  'vitaminAMcg', 'vitaminCMg', 'vitaminDMcg', 'vitaminB12Mcg', 'folateMcg',
  'caffeineMg', 'waterMl', 'alcoholG', 'hydrationMl',
];

export function nutrients(values: Partial<Nutrients> = {}): Nutrients {
  const n = { hasDetail: false } as Nutrients;
  for (const key of AMOUNTS) n[key] = 0;
  return { ...n, ...values };
}

export const ZERO: Nutrients = Object.freeze(nutrients()) as Nutrients;

export function scaled(n: Nutrients, factor: number): Nutrients {
  const result = { ...n };
  for (const key of AMOUNTS) result[key] = n[key] * factor;
  return result;
}

export function add(a: Nutrients, b: Nutrients): Nutrients {
  const result = { ...a };
  for (const key of AMOUNTS) result[key] = a[key] + b[key];
  result.hasDetail = a.hasDetail || b.hasDetail;
  return result;
}

export function sum(list: Nutrients[]): Nutrients {
  return list.reduce(add, nutrients());
}

export type Confidence = 'low' | 'medium' | 'high';
export type Visibility = 'visible' | 'inferred';

export type DrinkKind =
  | 'water' | 'sparklingWater' | 'tea' | 'coffee' | 'milk' | 'juice' | 'smoothie' | 'soda'
  | 'sportsDrink' | 'energyDrink' | 'beer' | 'wine' | 'cocktail' | 'spirits' | 'other';

/**
 * One ingredient of a meal, or one drink. Nutrition is per 100 g (per 100 mL
 * for a drink) so changing the amount recalculates everything.
 */
export interface Ingredient {
  id: string;
  name: string;
  /** Grams, or millilitres for a drink. */
  grams: number;
  per100g: Nutrients;
  visibility: Visibility;
  confidence: Confidence;
  note: string;
  drink?: DrinkKind;
}

export function newId(): string {
  return globalThis.crypto?.randomUUID?.() ?? Math.random().toString(36).slice(2) + Date.now().toString(36);
}

export function ingredient(values: Partial<Ingredient> & { name: string; grams: number; per100g: Nutrients }): Ingredient {
  return { id: newId(), visibility: 'visible', confidence: 'medium', note: '', ...values };
}

export function itemNutrients(item: Ingredient): Nutrients {
  return scaled(item.per100g, item.grams / 100);
}

export function amountUnit(item: Ingredient): string {
  return item.drink ? 'mL' : 'g';
}

export type HealthRating = 'healthy' | 'moderate' | 'lessHealthy';

export interface HealthAssessment {
  rating: HealthRating;
  headline: string;
  positives: string[];
  concerns: string[];
  suggestions: string[];
}

export interface MealAnalysis {
  isFood: boolean;
  dishName: string;
  summary: string;
  confidence: Confidence;
  portionNotes: string;
  items: Ingredient[];
  /** Only present when the photo was analysed to check a food. */
  assessment?: HealthAssessment;
}

/** Totals are always summed from the ingredients, never taken from the model. */
export function totals(items: Ingredient[]): Nutrients {
  return sum(items.map(itemNutrients));
}

export function totalGrams(items: Ingredient[]): number {
  return items.reduce((s, i) => s + i.grams, 0);
}

/** True when everything is a drink, so it is logged as a drink and not a meal. */
export function isDrinkOnly(items: Ingredient[]): boolean {
  return items.length > 0 && items.every((i) => i.drink !== undefined);
}

/** "1,240" */
export function whole(value: number): string {
  return Math.round(value).toLocaleString(undefined, { maximumFractionDigits: 0 });
}

/** "12.5" or "12" */
export function short(value: number): string {
  return value.toLocaleString(undefined, { maximumFractionDigits: 1 });
}

export const CONFIDENCE_LABEL: Record<Confidence, string> = {
  low: 'Low confidence',
  medium: 'Medium confidence',
  high: 'High confidence',
};
