import { DRINK_KINDS, kindFromPayload, payloadName, Alcohol, hydrationFactor } from './drinks';
import { assessment, ratingFromPayload, RATINGS, ratingPayloadName, type AnalysisPurpose } from './foodCheck';
import { type Confidence, type Ingredient, type MealAnalysis, ingredient, nutrients } from './nutrition';
import { ClaudeError } from './errors';

type Json = Record<string, unknown>;

/** Each per-100 g key, as the model writes it, and the app's name for it. */
export const PER_100G_KEYS: [string, keyof ReturnType<typeof nutrients>, string][] = [
  ['kcal', 'kcal', 'Energy in kilocalories per 100 g.'],
  ['protein_g', 'proteinG', 'Protein in grams per 100 g.'],
  ['carbs_g', 'carbsG', 'Total carbohydrate in grams per 100 g.'],
  ['fat_g', 'fatG', 'Total fat in grams per 100 g.'],
  ['fiber_g', 'fiberG', 'Dietary fibre in grams per 100 g.'],
  ['sugar_g', 'sugarG', 'Total sugars in grams per 100 g.'],
  ['sodium_mg', 'sodiumMg', 'Sodium in milligrams per 100 g.'],
  ['saturated_fat_g', 'saturatedFatG', 'Saturated fat in grams per 100 g.'],
  ['monounsaturated_fat_g', 'monoFatG', 'Monounsaturated fat in grams per 100 g.'],
  ['polyunsaturated_fat_g', 'polyFatG', 'Polyunsaturated fat in grams per 100 g.'],
  ['cholesterol_mg', 'cholesterolMg', 'Cholesterol in milligrams per 100 g.'],
  ['potassium_mg', 'potassiumMg', 'Potassium in milligrams per 100 g.'],
  ['calcium_mg', 'calciumMg', 'Calcium in milligrams per 100 g.'],
  ['iron_mg', 'ironMg', 'Iron in milligrams per 100 g.'],
  ['magnesium_mg', 'magnesiumMg', 'Magnesium in milligrams per 100 g.'],
  ['zinc_mg', 'zincMg', 'Zinc in milligrams per 100 g.'],
  ['vitamin_a_mcg', 'vitaminAMcg', 'Vitamin A in micrograms RAE per 100 g.'],
  ['vitamin_c_mg', 'vitaminCMg', 'Vitamin C in milligrams per 100 g.'],
  ['vitamin_d_mcg', 'vitaminDMcg', 'Vitamin D in micrograms per 100 g.'],
  ['vitamin_b12_mcg', 'vitaminB12Mcg', 'Vitamin B12 in micrograms per 100 g.'],
  ['folate_mcg', 'folateMcg', 'Folate in micrograms DFE per 100 g.'],
  ['caffeine_mg', 'caffeineMg', 'Caffeine in milligrams per 100 g.'],
  ['water_ml', 'waterMl', 'Fluid in millilitres per 100 g, for drinks and for soups or broths only (most drinks are 85 to 100). Use 0 for solid food, whatever its moisture.'],
  ['alcohol_g', 'alcoholG', 'Pure alcohol in grams per 100 mL of a drink: percent ABV times 0.789. Use 0 when there is none.'],
];

/** Upper bound for each value, so a wild answer can't produce impossible totals. */
const LIMITS: Record<string, number> = {
  kcal: 900, protein_g: 100, carbs_g: 100, fat_g: 100, fiber_g: 100, sugar_g: 100, sodium_mg: 40000,
  saturated_fat_g: 100, monounsaturated_fat_g: 100, polyunsaturated_fat_g: 100, cholesterol_mg: 5000,
  potassium_mg: 50000, calcium_mg: 50000, iron_mg: 1000, magnesium_mg: 10000, zinc_mg: 1000,
  vitamin_a_mcg: 100000, vitamin_c_mg: 100000, vitamin_d_mcg: 10000, vitamin_b12_mcg: 10000, folate_mcg: 100000,
  caffeine_mg: 20000, water_ml: 100, alcohol_g: 100 * Alcohol.gramsPerMl,
};

/**
 * JSON Schema sent as `output_config.format.schema`. Structured outputs need
 * every object closed with all keys required and no numeric ranges, so ranges
 * are enforced in `toAnalysis` instead. Checking a food adds `assessment`.
 */
export function analysisSchema(purpose: AnalysisPurpose = 'log'): Json {
  const level = { type: 'string', enum: ['low', 'medium', 'high'] };
  const number = (description: string) => ({ type: 'number', description });
  const per100g = {
    type: 'object',
    description: 'Nutrition per 100 g of this ingredient in its as-served state. For a drink (drink_kind other than "none") every value is per 100 mL instead.',
    properties: Object.fromEntries(PER_100G_KEYS.map(([k, , d]) => [k, number(d)])),
    required: PER_100G_KEYS.map(([k]) => k),
    additionalProperties: false,
  };
  const item = {
    type: 'object',
    properties: {
      name: { type: 'string', description: 'Ingredient name with preparation, e.g. "grilled salmon fillet" or "olive oil (cooking)".' },
      grams: number('Estimated weight in grams as served. For a drink (drink_kind other than "none"), its volume in millilitres instead.'),
      drink_kind: {
        type: 'string',
        enum: ['none', ...DRINK_KINDS.map(payloadName)],
        description: '"none" for food, including soups. Otherwise the kind of drink; "other" for a drink that fits no listed kind.',
      },
      visibility: {
        type: 'string',
        enum: ['visible', 'inferred'],
        description: '"visible" if it can be seen in the photo, "inferred" if it is assumed from the dish.',
      },
      confidence: level,
      note: { type: 'string', description: 'Short reason for the amount or the inference. Empty string if there is nothing to add.' },
      per_100g: per100g,
    },
    required: ['name', 'grams', 'drink_kind', 'visibility', 'confidence', 'note', 'per_100g'],
    additionalProperties: false,
  };
  const points = (description: string) => ({ type: 'array', items: { type: 'string' }, description });
  const assessmentSchema = {
    type: 'object',
    description: 'A verdict on this food as an everyday choice, to help the person decide whether to eat it.',
    properties: {
      rating: {
        type: 'string',
        enum: RATINGS.map(ratingPayloadName),
        description: '"healthy": a good everyday choice. "moderate": fine in a sensible portion or now and then. "less_healthy": best kept occasional.',
      },
      headline: { type: 'string', description: 'One plain sentence giving the verdict and its main reason.' },
      positives: points('Up to three short points on what is good about it nutritionally. Empty if nothing stands out.'),
      concerns: points('Up to three short points on what to watch, each naming the nutrient or ingredient and roughly how much. Empty if nothing stands out.'),
      suggestions: points('Two or three practical suggestions for this situation: a smaller portion, something to leave or swap, something to add, or a better choice of the same kind.'),
    },
    required: ['rating', 'headline', 'positives', 'concerns', 'suggestions'],
    additionalProperties: false,
  };
  const properties: Json = {
    is_food: { type: 'boolean', description: 'False when the photo does not show food or drink.' },
    dish_name: { type: 'string', description: 'Short name for the meal or drink, e.g. "Salmon rice bowl" or "Iced latte".' },
    summary: { type: 'string', description: 'One sentence describing what is on the plate or in the glass.' },
    confidence: level,
    portion_notes: { type: 'string', description: 'How the portions were sized and what would most change the estimate.' },
    items: { type: 'array', items: item },
  };
  const required = ['is_food', 'dish_name', 'summary', 'confidence', 'portion_notes', 'items'];
  if (purpose === 'check') {
    properties.assessment = assessmentSchema;
    required.push('assessment');
  }
  return { type: 'object', properties, required, additionalProperties: false };
}

const str = (v: unknown) => (typeof v === 'string' ? v.trim() : '');
const num = (v: unknown) => (typeof v === 'number' ? v : Number.NaN);
const clamp = (v: number, upper: number) => (Number.isFinite(v) ? Math.min(Math.max(v, 0), upper) : 0);
const confidenceOf = (v: unknown): Confidence => (v === 'low' || v === 'high' ? v : 'medium');
const lines = (v: unknown) => (Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string') : []);

/** Converts the model's JSON to the app model, dropping unusable rows and clamping values. */
export function toAnalysis(payload: Json): MealAnalysis {
  const isFood = payload.is_food !== false;
  const rawItems = Array.isArray(payload.items) ? (payload.items as Json[]) : [];
  const items: Ingredient[] = [];
  for (const raw of rawItems) {
    if (!raw || typeof raw !== 'object') continue;
    const name = str(raw.name);
    const grams = clamp(num(raw.grams), 5000);
    if (!name || grams <= 0) continue;
    const per = (raw.per_100g ?? {}) as Json;
    if (typeof per.kcal !== 'number') continue;
    const drink = kindFromPayload(raw.drink_kind as string);
    const values = nutrients({ hasDetail: typeof per.saturated_fat_g === 'number' });
    for (const [k, appKey] of PER_100G_KEYS) {
      (values[appKey] as number) = clamp(typeof per[k] === 'number' ? (per[k] as number) : 0, LIMITS[k]);
    }
    // A drink counts by its kind; a soup's fluid counts in full.
    values.hydrationMl = drink ? 100 * hydrationFactor(drink) : values.waterMl;
    items.push(ingredient({
      name,
      grams,
      per100g: values,
      visibility: raw.visibility === 'inferred' ? 'inferred' : 'visible',
      confidence: confidenceOf(raw.confidence),
      note: str(raw.note),
      drink,
    }));
  }
  const a = payload.assessment as Json | undefined;
  return {
    isFood,
    dishName: str(payload.dish_name),
    summary: str(payload.summary),
    confidence: confidenceOf(payload.confidence),
    portionNotes: str(payload.portion_notes),
    items: isFood ? items : [],
    assessment: isFood && a && typeof a === 'object'
      ? assessment(ratingFromPayload(String(a.rating)), String(a.headline ?? ''), lines(a.positives), lines(a.concerns), lines(a.suggestions))
      : undefined,
  };
}

/** The outermost JSON object in a reply; tolerates surrounding prose or code fences. */
export function extractJson(text: string): Json {
  const start = text.indexOf('{');
  const end = text.lastIndexOf('}');
  if (start < 0 || end <= start) throw ClaudeError.malformed('The reply did not contain a JSON object.');
  try {
    return JSON.parse(text.slice(start, end + 1));
  } catch {
    throw ClaudeError.malformed('The reply did not match the expected format.');
  }
}

export function decodeAnalysis(text: string): MealAnalysis {
  const json = extractJson(text);
  if (typeof json.is_food !== 'boolean' || !Array.isArray(json.items)) {
    throw ClaudeError.malformed('The reply did not match the expected format.');
  }
  return toAnalysis(json);
}
