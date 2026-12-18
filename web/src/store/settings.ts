import { useSyncExternalStore } from 'react';
import { DEFAULT_MODEL } from '../core/claude';
import { WaterGoal } from '../core/drinks';
import type { ScaleReference } from '../core/prompts';

export interface Settings {
  modelId: string;
  calorieGoal: number;
  proteinGoal: number;
  waterGoalMl: number;
  /** "auto", "ml" or "floz". */
  volumeUnit: string;
  healthEnabled: boolean;
  /** Run the Apple Health shortcut straight after each save, instead of batching. */
  healthAutoSend: boolean;
  addActiveToGoal: boolean;
  /** Use this browser's depth sensing (WebXR) for portion sizing when it is offered. */
  useDepth: boolean;
  /** Your usual dinner plate, in cm across. 0 when not set. Pre-fills the Plate size reference. */
  plateCm: number;
  /** The scale reference used last, pre-filled on the next photo so it is set once. */
  lastReference?: ScaleReference;
}

const DEFAULTS: Settings = {
  modelId: DEFAULT_MODEL.id,
  calorieGoal: 2000,
  proteinGoal: 110,
  waterGoalMl: WaterGoal.defaultMl,
  volumeUnit: 'auto',
  healthEnabled: false,
  healthAutoSend: false,
  addActiveToGoal: true,
  useDepth: true,
  plateCm: 0,
};

const KEY = 'platewise.settings';

/**
 * Earlier versions of the web app kept a Claude API key here. The key now lives
 * only on the Platewise server, so any stored one is removed on load and never
 * read again.
 */
export const RETIRED_KEYS = ['apiKey'];

export function parseSettings(stored: string | null): { settings: Settings; hadRetired: boolean } {
  let saved: Record<string, unknown> = {};
  try {
    const parsed = JSON.parse(stored ?? '{}');
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) saved = parsed;
  } catch {
    saved = {};
  }
  const hadRetired = RETIRED_KEYS.some((k) => k in saved);
  for (const k of RETIRED_KEYS) delete saved[k];
  return { settings: { ...DEFAULTS, ...(saved as Partial<Settings>) }, hadRetired };
}

function load(): Settings {
  try {
    const { settings, hadRetired } = parseSettings(localStorage.getItem(KEY));
    // Write back at once, so the old key is gone from storage, not just ignored.
    if (hadRetired) localStorage.setItem(KEY, JSON.stringify(settings));
    return settings;
  } catch {
    return { ...DEFAULTS };
  }
}

let current: Settings = load();
const listeners = new Set<() => void>();

export function getSettings(): Settings {
  return current;
}

export function updateSettings(patch: Partial<Settings>): void {
  current = { ...current, ...patch };
  try {
    localStorage.setItem(KEY, JSON.stringify(current));
  } catch {
    // Private browsing can refuse storage; the setting still applies for this visit.
  }
  listeners.forEach((l) => l());
}

export function useSettings(): Settings {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    () => current,
  );
}
