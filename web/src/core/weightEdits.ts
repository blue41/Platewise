import type { Ingredient } from './nutrition';

/** The result of carrying the user's manual weights across a re-analysis. */
export interface WeightCarryOver {
  items: Ingredient[];
  kept: number;
  /** Edited ingredients the new analysis no longer lists, with the weight the user entered. */
  dropped: Ingredient[];
}

const key = (name: string) => name.toLowerCase().split(/\s+/).filter(Boolean).join(' ');

/**
 * An ingredient counts as edited when its weight differs from the original's.
 * A new analysis gives every ingredient a new id, so edits are matched by name.
 */
export function carryOverWeights(fresh: Ingredient[], shown: Ingredient[], original: Ingredient[]): WeightCarryOver {
  const items = fresh.map((i) => ({ ...i }));
  const originalGrams = new Map<string, number>();
  for (const o of original) if (!originalGrams.has(o.id)) originalGrams.set(o.id, o.grams);
  const taken = new Set<number>();
  let kept = 0;
  const dropped: Ingredient[] = [];
  for (const edited of shown) {
    const before = originalGrams.get(edited.id);
    if (before === undefined || before === edited.grams) continue;
    const k = key(edited.name);
    const index = items.findIndex((item, i) => !taken.has(i) && key(item.name) === k);
    if (index >= 0) {
      items[index].grams = edited.grams;
      taken.add(index);
      kept += 1;
    } else {
      dropped.push(edited);
    }
  }
  return { items, kept, dropped };
}
