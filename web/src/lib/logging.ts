import type { PortionGeometry } from '../core/depth';
import { WATER, presetItem } from '../core/drinks';
import type { Ingredient, MealAnalysis } from '../core/nutrition';
import { newId } from '../core/nutrition';
import { allMeals, dateForEntry, deleteMeal, type Meal, putMeal } from '../store/db';
import { noteDeleted, noteSaved, prepareSend } from '../store/health';
import { getSettings } from '../store/settings';

type FailureListener = (message: string) => void;
let onFailure: FailureListener = () => {};
/** The app shows a "Couldn't Save" alert through this. */
export function setFailureListener(l: FailureListener) {
  onFailure = l;
}

function describe(action: string, e: unknown) {
  const reason = e instanceof Error ? e.message : String(e);
  console.error(`[platewise storage] ${action} failed`, e);
  return `${action} failed: ${reason || 'the browser refused to store it'}.`;
}

/** Hands new entries to the Apple Health shortcut when that is set to happen straight away. */
async function syncHealth(meal: Meal) {
  const s = getSettings();
  if (!s.healthEnabled) return;
  noteSaved(meal);
  if (s.healthAutoSend && !meal.isSample) {
    const url = prepareSend(await allMeals());
    if (url) location.href = url;
  }
}

/** Saves an entry. Returns false, after reporting it, when the save fails. */
export async function saveEntry(meal: Meal, action = 'Saving this meal', report = true): Promise<boolean> {
  try {
    await putMeal(meal);
  } catch (e) {
    const message = describe(action, e);
    if (report) onFailure(message);
    else throw new Error(message);
    return false;
  }
  await syncHealth(meal);
  return true;
}

export async function removeEntry(meal: Meal, action = 'Deleting this entry'): Promise<boolean> {
  try {
    await deleteMeal(meal.id);
  } catch (e) {
    onFailure(describe(action, e));
    return false;
  }
  if (getSettings().healthEnabled) noteDeleted(meal);
  return true;
}

export function mealFromAnalysis(a: MealAnalysis, day: Date, extras: Partial<Meal> = {}): Meal {
  const items = a.items.filter((i) => i.grams > 0);
  return {
    id: newId(),
    date: dateForEntry(day),
    dishName: a.dishName.trim() || 'Meal',
    summary: a.summary,
    confidence: a.confidence,
    portionNotes: a.portionNotes,
    items,
    isSample: false,
    kind: items.length > 0 && items.every((i) => i.drink) ? 'drink' : 'meal',
    ...extras,
  };
}

/** Saves one drink to the day on screen. Returns the entry, or undefined (after reporting it) when the save fails. */
export async function logDrink(item: Ingredient, day: Date, options: { isSample?: boolean; photo?: string; geometry?: PortionGeometry } = {}): Promise<Meal | undefined> {
  if (!(item.grams > 0)) return undefined;
  const meal: Meal = {
    id: newId(), date: dateForEntry(day), dishName: item.name, summary: '', confidence: 'high', portionNotes: '',
    items: [item], isSample: options.isSample ?? false, kind: 'drink',
    ...(options.photo ? { photo: options.photo } : {}),
    ...(options.geometry ? { geometry: options.geometry } : {}),
  };
  return (await saveEntry(meal, 'Logging this drink')) ? meal : undefined;
}

/** The quick-add buttons: plain water. */
export const logWater = (ml: number, day: Date) => logDrink(presetItem(WATER, ml), day);
