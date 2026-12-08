/**
 * Apple Health from a web page. A browser cannot reach HealthKit, so two iOS
 * Shortcuts the user adds once do the bridging:
 *
 * - "Platewise Save" receives logged entries as JSON text and writes each
 *   nutrient with Log Health Sample, then returns to the web app.
 * - "Platewise Health" reads the day's activity, steps, sleep, weight and
 *   glucose with Find Health Samples and opens the web app with them in the
 *   address (#health-data=...). Nothing is sent to a server: the data is in
 *   the part of the address after #, which browsers never send.
 *
 * Shortcuts can add Health samples but cannot change or delete them, so an
 * edit or delete after sending is flagged for the user to fix in Health.
 */
import { useSyncExternalStore } from 'react';
import type { Nutrients } from '../core/nutrition';
import { type Meal, mealTotals } from './db';

export const SAVE_SHORTCUT = 'Platewise Save';
export const READ_SHORTCUT = 'Platewise Health';

/** The nutrients written, in the order the setup guide lists them, with the Health type name in Shortcuts. */
export const HEALTH_FIELDS: { key: string; value: keyof Nutrients; health: string; unit: string }[] = [
  { key: 'energy_kcal', value: 'kcal', health: 'Dietary Energy', unit: 'kcal' },
  { key: 'protein_g', value: 'proteinG', health: 'Protein', unit: 'g' },
  { key: 'carbs_g', value: 'carbsG', health: 'Carbohydrates', unit: 'g' },
  { key: 'fat_g', value: 'fatG', health: 'Total Fat', unit: 'g' },
  { key: 'fiber_g', value: 'fiberG', health: 'Fiber', unit: 'g' },
  { key: 'sugar_g', value: 'sugarG', health: 'Dietary Sugar', unit: 'g' },
  { key: 'sodium_mg', value: 'sodiumMg', health: 'Sodium', unit: 'mg' },
  { key: 'saturated_fat_g', value: 'saturatedFatG', health: 'Saturated Fat', unit: 'g' },
  { key: 'monounsaturated_fat_g', value: 'monoFatG', health: 'Monounsaturated Fat', unit: 'g' },
  { key: 'polyunsaturated_fat_g', value: 'polyFatG', health: 'Polyunsaturated Fat', unit: 'g' },
  { key: 'cholesterol_mg', value: 'cholesterolMg', health: 'Dietary Cholesterol', unit: 'mg' },
  { key: 'potassium_mg', value: 'potassiumMg', health: 'Potassium', unit: 'mg' },
  { key: 'calcium_mg', value: 'calciumMg', health: 'Calcium', unit: 'mg' },
  { key: 'iron_mg', value: 'ironMg', health: 'Iron', unit: 'mg' },
  { key: 'magnesium_mg', value: 'magnesiumMg', health: 'Magnesium', unit: 'mg' },
  { key: 'zinc_mg', value: 'zincMg', health: 'Zinc', unit: 'mg' },
  { key: 'vitamin_a_mcg', value: 'vitaminAMcg', health: 'Vitamin A', unit: 'mcg' },
  { key: 'vitamin_c_mg', value: 'vitaminCMg', health: 'Vitamin C', unit: 'mg' },
  { key: 'vitamin_d_mcg', value: 'vitaminDMcg', health: 'Vitamin D', unit: 'mcg' },
  { key: 'vitamin_b12_mcg', value: 'vitaminB12Mcg', health: 'Vitamin B12', unit: 'mcg' },
  { key: 'folate_mcg', value: 'folateMcg', health: 'Folate', unit: 'mcg' },
  { key: 'caffeine_mg', value: 'caffeineMg', health: 'Caffeine', unit: 'mg' },
  { key: 'water_ml', value: 'waterMl', health: 'Water', unit: 'mL' },
];

/** What was sent for a meal, to tell when it changed afterwards. */
type Fingerprint = string;

interface HealthState {
  /** Meal id to the fingerprint of what Health holds for it. */
  sent: Record<string, Fingerprint>;
  /** Meals saved since the last send. */
  pending: string[];
  /** Meals sent and then changed or deleted: their old entry needs removing in Health by hand. */
  stale: { id: string; name: string; date: number; deleted: boolean }[];
  /** Ids handed to the shortcut and waiting for it to come back. */
  inFlight: string[];
  lastSent?: number;
  /** Activity read from Health, by local date "YYYY-MM-DD". */
  days: Record<string, DayActivity>;
  weightHistory: { date: number; value: number; unit: string }[];
  glucose: { date: number; value: number; unit: string }[];
  lastImport?: number;
}

export interface DayActivity {
  activeKcal?: number;
  restingKcal?: number;
  steps?: number;
  sleepHours?: number;
  weight?: { value: number; unit: string };
  bodyFatPercent?: number;
  workouts: { name: string; start: number; minutes: number; kcal?: number }[];
}

const KEY = 'platewise.health';
const empty = (): HealthState => ({ sent: {}, pending: [], stale: [], inFlight: [], days: {}, weightHistory: [], glucose: [] });
let state: HealthState = load();
const listeners = new Set<() => void>();

function load(): HealthState {
  try {
    return { ...empty(), ...JSON.parse(localStorage.getItem(KEY) ?? '{}') };
  } catch {
    return empty();
  }
}

function save(next: HealthState) {
  state = next;
  try {
    localStorage.setItem(KEY, JSON.stringify(state));
  } catch {
    // Storage refused: keep it for this visit.
  }
  listeners.forEach((l) => l());
}

export function useHealth(): HealthState {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    () => state,
  );
}

export const healthState = () => state;

const fingerprint = (m: Meal): Fingerprint => {
  const t = mealTotals(m);
  return JSON.stringify([m.date, m.dishName, ...HEALTH_FIELDS.map((f) => Math.round((t[f.value] as number) * 10))]);
};

/** A meal was saved or edited. Sample entries never go to Health. */
export function noteSaved(meal: Meal) {
  if (meal.isSample) return;
  const sent = state.sent[meal.id];
  const fp = fingerprint(meal);
  if (sent === fp) return;
  const stale = sent
    ? [...state.stale.filter((s) => s.id !== meal.id), { id: meal.id, name: meal.dishName, date: meal.date, deleted: false }]
    : state.stale;
  save({ ...state, stale, pending: [...new Set([...state.pending, meal.id])] });
}

export function noteDeleted(meal: Meal) {
  const pending = state.pending.filter((id) => id !== meal.id);
  if (!state.sent[meal.id]) {
    save({ ...state, pending });
    return;
  }
  const sent = { ...state.sent };
  delete sent[meal.id];
  save({
    ...state,
    pending,
    sent,
    stale: [...state.stale.filter((s) => s.id !== meal.id), { id: meal.id, name: meal.dishName, date: meal.date, deleted: true }],
  });
}

export function dismissStale(id: string) {
  save({ ...state, stale: state.stale.filter((s) => s.id !== id) });
}

/** Queues every meal in the log, for the first send after turning Health on. */
export function queueAll(meals: Meal[]) {
  const ids = meals.filter((m) => !m.isSample && state.sent[m.id] !== fingerprint(m)).map((m) => m.id);
  save({ ...state, pending: [...new Set([...state.pending, ...ids])] });
}

/** The JSON the save shortcut reads. Dates are local ISO times without a zone, which Shortcuts reads as local. */
export function writePayload(meals: Meal[]): string {
  const pad = (n: number) => String(n).padStart(2, '0');
  const local = (ms: number) => {
    const d = new Date(ms);
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  };
  return JSON.stringify({
    entries: meals.map((m) => {
      const t = mealTotals(m);
      const entry: Record<string, string | number> = { id: m.id, name: m.dishName, date: local(m.date) };
      for (const f of HEALTH_FIELDS) entry[f.key] = Math.round((t[f.value] as number) * 100) / 100;
      return entry;
    }),
  });
}

/** Where the shortcut sends people back to when it has finished. */
export const returnUrl = (hash: string) => `${location.origin}${location.pathname}#${hash}`;

export function shortcutUrl(name: string, text?: string, successHash = 'health-sent'): string {
  const params = new URLSearchParams({ name });
  if (text !== undefined) {
    params.set('input', 'text');
    params.set('text', text);
  }
  params.set('x-success', returnUrl(successHash));
  params.set('x-cancel', returnUrl('health-cancelled'));
  return `shortcuts://x-callback-url/run-shortcut?${params.toString().replace(/\+/g, '%20')}`;
}

/** Hands the pending meals to the save shortcut. Returns the address to open, or undefined if nothing is waiting. */
export function prepareSend(meals: Meal[]): string | undefined {
  const byId = new Map(meals.map((m) => [m.id, m]));
  const batch = state.pending.map((id) => byId.get(id)).filter((m): m is Meal => !!m && !m.isSample);
  if (!batch.length) {
    save({ ...state, pending: [] });
    return undefined;
  }
  save({ ...state, inFlight: batch.map((m) => m.id) });
  return shortcutUrl(SAVE_SHORTCUT, writePayload(batch));
}

/** The shortcut came back successfully: what was in flight is now in Health. */
export function confirmSent(meals: Meal[]) {
  const byId = new Map(meals.map((m) => [m.id, m]));
  const sent = { ...state.sent };
  for (const id of state.inFlight) {
    const m = byId.get(id);
    if (m) sent[id] = fingerprint(m);
  }
  save({ ...state, sent, pending: state.pending.filter((id) => !state.inFlight.includes(id)), inFlight: [], lastSent: Date.now() });
}

export function cancelSend() {
  save({ ...state, inFlight: [] });
}

const num = (v: unknown): number | undefined => {
  const n = typeof v === 'string' ? Number(v.replace(',', '.')) : v;
  return typeof n === 'number' && Number.isFinite(n) ? n : undefined;
};
const time = (v: unknown): number | undefined => {
  if (typeof v === 'number') return v;
  if (typeof v !== 'string') return undefined;
  const t = Date.parse(v.includes('T') || !v.includes(' ') ? v : v.replace(' ', 'T'));
  return Number.isFinite(t) ? t : undefined;
};
const dayKey = (ms: number) => {
  const d = new Date(ms);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};
export const activityFor = (day: Date): DayActivity | undefined => state.days[dayKey(day.getTime())];

/**
 * Reads what the read shortcut sent. Every field is optional, and a day's
 * fields replace only themselves, so a shortcut that reads less still works.
 */
export function importHealthData(text: string): { days: number } {
  const json = JSON.parse(text) as Record<string, unknown>;
  const days = { ...state.days };
  const list = Array.isArray(json.days) ? (json.days as Record<string, unknown>[]) : [json];
  let count = 0;
  for (const d of list) {
    const date = time(d.date) ?? (d === json ? Date.now() : undefined);
    if (date === undefined) continue;
    const key = typeof d.date === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(d.date) ? d.date : dayKey(date);
    const before = days[key] ?? { workouts: [] };
    const weight = d.weight as Record<string, unknown> | number | undefined;
    const workouts = Array.isArray(d.workouts)
      ? (d.workouts as Record<string, unknown>[]).flatMap((w) => {
          const start = time(w.start);
          const minutes = num(w.minutes);
          return start !== undefined && minutes !== undefined ? [{ name: String(w.name ?? 'Workout'), start, minutes, kcal: num(w.kcal) }] : [];
        })
      : before.workouts;
    const next: DayActivity = {
      activeKcal: num(d.active_kcal) ?? before.activeKcal,
      restingKcal: num(d.resting_kcal) ?? before.restingKcal,
      steps: num(d.steps) ?? before.steps,
      sleepHours: num(d.sleep_hours) ?? before.sleepHours,
      weight: typeof weight === 'number'
        ? { value: weight, unit: 'kg' }
        : weight && num(weight.value) !== undefined ? { value: num(weight.value)!, unit: String(weight.unit ?? 'kg') } : before.weight,
      bodyFatPercent: num(d.body_fat_pct) ?? before.bodyFatPercent,
      workouts,
    };
    days[key] = next;
    count++;
  }
  const series = (v: unknown, fallbackUnit: string) =>
    Array.isArray(v)
      ? (v as Record<string, unknown>[]).flatMap((p) => {
          const date = time(p.date);
          const value = num(p.value);
          return date !== undefined && value !== undefined ? [{ date, value, unit: String(p.unit ?? fallbackUnit) }] : [];
        })
      : undefined;
  const weightHistory = series(json.weight_history, 'kg');
  const glucose = series(json.glucose, 'mmol/L');
  const merge = (old: { date: number; value: number; unit: string }[], fresh?: typeof old) =>
    fresh ? [...new Map([...old, ...fresh].map((p) => [p.date, p])).values()].sort((a, b) => a.date - b.date) : old;
  save({
    ...state,
    days,
    weightHistory: merge(state.weightHistory, weightHistory).filter((p) => p.date > Date.now() - 400 * 86400_000),
    glucose: merge(state.glucose, glucose).filter((p) => p.date > Date.now() - 60 * 86400_000),
    lastImport: Date.now(),
  });
  return { days: count };
}

/** Readings from 30 minutes before to 3 hours after a meal, when there are at least two. */
export function glucoseAround(date: number) {
  const points = state.glucose.filter((p) => p.date >= date - 30 * 60_000 && p.date <= date + 3 * 3600_000);
  return points.length >= 2 ? points : undefined;
}

/** The day's calorie budget: the goal, plus active energy when that is turned on. */
export function budget(goal: number, activeKcal: number | undefined, addActive: boolean): number {
  return goal + (addActive && activeKcal && activeKcal > 0 ? activeKcal : 0);
}

export function clearHealthData() {
  save({ ...state, days: {}, weightHistory: [], glucose: [], lastImport: undefined });
}
