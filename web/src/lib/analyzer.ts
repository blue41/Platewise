import { MAX_IMAGE_LONG_EDGE } from '../core/claude';
import type { PortionGeometry } from '../core/depth';
import { decodeDrinkReading, drinkPhotoUserText, type DrinkReading } from '../core/drinkPhoto';
import { ClaudeError } from '../core/errors';
import type { AnalysisPurpose } from '../core/foodCheck';
import { decodeMenu, menuUserText, type MenuDish } from '../core/menu';
import type { MealAnalysis } from '../core/nutrition';
import { decodeAnalysis } from '../core/payload';
import { type MarkedReference, userText } from '../core/prompts';
import { ask } from './api';
import { DEMO_ASSESSMENT, demoDrinkAnalysis, demoMealAnalysis } from './demo';
import { downscale, splitDataUrl } from './image';

/** A photo waiting to be analysed. */
export interface MealDraft {
  id: string;
  /** Data URL of the photo. */
  image: string;
  geometry?: PortionGeometry;
  source: 'camera' | 'library' | 'depth' | 'demo' | 'demoDrink';
  purpose: AnalysisPurpose;
}

export const isDemo = (d: MealDraft) => d.source === 'demo' || d.source === 'demoDrink';

/** Launch with ?demoAnalyzer to run every analysis on the canned answer, as the iOS -demoAnalyzer flag does. */
export const forceDemo = () => new URLSearchParams(location.search).has('demoAnalyzer');

/**
 * Development builds only: with ?viaServer the demo photos and the demo menu go
 * through the Platewise server like real ones, instead of using canned answers.
 * Used to check and screenshot the whole path without a camera.
 */
export const viaServer = () => import.meta.env.DEV && new URLSearchParams(location.search).has('viaServer');

async function photoForUpload(image: string) {
  try {
    const { base64, mediaType } = splitDataUrl(await downscale(image, MAX_IMAGE_LONG_EDGE, 0.8));
    return { data: base64, mediaType };
  } catch {
    // The browser couldn't open or re-encode the photo.
    throw new ClaudeError('invalid_request');
  }
}

/** A meal photo, for logging or for Check Food, through the Platewise server. */
export async function analyze(draft: MealDraft, note: string, reference?: MarkedReference): Promise<MealAnalysis> {
  if ((isDemo(draft) && !viaServer()) || forceDemo()) {
    await new Promise((r) => setTimeout(r, 900));
    const result = draft.source === 'demoDrink' ? demoDrinkAnalysis() : demoMealAnalysis();
    // A verdict only comes back when one was asked for, as with the real analysis.
    if (draft.purpose === 'check') result.assessment = DEMO_ASSESSMENT;
    return result;
  }
  const text = userText(note, draft.purpose, { geometry: draft.geometry, reference, lookForReference: !reference });
  const answer = await ask(draft.purpose === 'check' ? 'check' : 'meal', { text, image: await photoForUpload(draft.image) });
  return decodeAnalysis(answer);
}

/** One drink from a photo, through the Platewise server. */
export async function readDrinkPhoto(image: string, geometry?: PortionGeometry): Promise<DrinkReading> {
  const answer = await ask('drink', { text: drinkPhotoUserText(geometry), image: await photoForUpload(image) });
  return decodeDrinkReading(answer);
}

/** Which recognised menu lines are dishes. Only the text is sent. */
export async function readMenu(lines: string[]): Promise<MenuDish[]> {
  return decodeMenu(await ask('menu', { text: menuUserText(lines) }), lines);
}
