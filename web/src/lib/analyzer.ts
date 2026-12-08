import { ClaudeClient, MAX_IMAGE_LONG_EDGE, modelNamed } from '../core/claude';
import type { PortionGeometry } from '../core/depth';
import { ClaudeError } from '../core/errors';
import type { AnalysisPurpose } from '../core/foodCheck';
import type { MealAnalysis } from '../core/nutrition';
import type { MarkedReference } from '../core/prompts';
import { getSettings } from '../store/settings';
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

export async function analyze(draft: MealDraft, note: string, reference?: MarkedReference): Promise<MealAnalysis> {
  if (isDemo(draft) || forceDemo()) {
    await new Promise((r) => setTimeout(r, 900));
    const result = draft.source === 'demoDrink' ? demoDrinkAnalysis() : demoMealAnalysis();
    // A verdict only comes back when one was asked for, as with the real analysis.
    if (draft.purpose === 'check') result.assessment = DEMO_ASSESSMENT;
    return result;
  }
  const { apiKey, modelId } = getSettings();
  if (!apiKey.trim()) throw ClaudeError.missingKey();
  const { base64, mediaType } = splitDataUrl(await downscale(draft.image, MAX_IMAGE_LONG_EDGE, 0.8));
  return new ClaudeClient(apiKey, modelNamed(modelId)).analyze({
    imageBase64: base64,
    mediaType,
    note,
    purpose: draft.purpose,
    geometry: draft.geometry,
    reference,
    lookForReference: !reference,
  });
}
