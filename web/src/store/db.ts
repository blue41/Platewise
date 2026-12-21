import type { PortionGeometry } from '../core/depth';
import type { Confidence, Ingredient } from '../core/nutrition';
import { isDrinkOnly, totals } from '../core/nutrition';
import type { MarkedReference } from '../core/prompts';

/** A logged meal or drink. Kept in this browser's IndexedDB, as the iOS app keeps its log on the phone. */
export interface Meal {
  id: string;
  /** Milliseconds since the epoch. */
  date: number;
  dishName: string;
  summary: string;
  confidence: Confidence;
  portionNotes: string;
  /** A JPEG data URL, downscaled. */
  photo?: string;
  items: Ingredient[];
  geometry?: PortionGeometry;
  reference?: MarkedReference;
  /** Demo entries: canned numbers, left out of totals and Trends, never sent to Health. */
  isSample: boolean;
  kind: 'meal' | 'drink';
}

export const mealTotals = (m: Meal) => totals(m.items);
export const counted = (meals: Meal[]) => meals.filter((m) => !m.isSample);
export { isDrinkOnly };

const DB_NAME = 'platewise';
const STORE = 'meals';

let dbPromise: Promise<IDBDatabase> | undefined;

function open(): Promise<IDBDatabase> {
  dbPromise ??= new Promise((resolve, reject) => {
    const request = indexedDB.open(DB_NAME, 1);
    request.onupgradeneeded = () => {
      const store = request.result.createObjectStore(STORE, { keyPath: 'id' });
      store.createIndex('date', 'date');
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
  return dbPromise;
}

async function run<T>(mode: IDBTransactionMode, work: (store: IDBObjectStore) => IDBRequest<T>): Promise<T> {
  const db = await open();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(STORE, mode);
    const request = work(tx.objectStore(STORE));
    tx.oncomplete = () => resolve(request.result);
    tx.onerror = () => reject(tx.error ?? request.error);
    tx.onabort = () => reject(tx.error ?? new Error('The save was cancelled.'));
  });
}

type Listener = () => void;
const listeners = new Set<Listener>();
export function subscribe(listener: Listener): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}
const changed = () => listeners.forEach((l) => l());

export async function allMeals(): Promise<Meal[]> {
  const meals = await run<Meal[]>('readonly', (s) => s.getAll());
  return meals.sort((a, b) => b.date - a.date);
}

export async function putMeal(meal: Meal): Promise<void> {
  await run('readwrite', (s) => s.put(meal));
  changed();
}

export async function deleteMeal(id: string): Promise<void> {
  await run('readwrite', (s) => s.delete(id));
  changed();
}

/** Replaces the whole log, for importing a backup. */
export async function replaceAll(meals: Meal[]): Promise<void> {
  const db = await open();
  await new Promise<void>((resolve, reject) => {
    const tx = db.transaction(STORE, 'readwrite');
    const store = tx.objectStore(STORE);
    store.clear();
    for (const m of meals) store.put(m);
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
  });
  changed();
}

/** The date for an entry logged while `day` is on screen: now if that is today, else that day at the current time. */
export function dateForEntry(day: Date, now = new Date()): number {
  if (sameDay(day, now)) return now.getTime();
  const d = new Date(day);
  d.setHours(now.getHours(), now.getMinutes(), now.getSeconds(), 0);
  return sameDay(d, day) ? d.getTime() : startOfDay(day).getTime() + 12 * 3600_000;
}

export function startOfDay(d: Date): Date {
  const s = new Date(d);
  s.setHours(0, 0, 0, 0);
  return s;
}

export function sameDay(a: Date | number, b: Date | number): boolean {
  const x = new Date(a), y = new Date(b);
  return x.getFullYear() === y.getFullYear() && x.getMonth() === y.getMonth() && x.getDate() === y.getDate();
}

export function addDays(d: Date, n: number): Date {
  const r = new Date(d);
  r.setDate(r.getDate() + n);
  return r;
}
