import { useSyncExternalStore } from 'react';
import { DEFAULT_MODEL } from '../core/claude';
import { WaterGoal } from '../core/drinks';
import type { ScaleReference } from '../core/prompts';

export interface Settings {
  apiKey: string;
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
  apiKey: '',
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
let current: Settings = load();
const listeners = new Set<() => void>();

function load(): Settings {
  try {
    return { ...DEFAULTS, ...JSON.parse(localStorage.getItem(KEY) ?? '{}') };
  } catch {
    return { ...DEFAULTS };
  }
}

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
