import { DEFAULT_MODEL, MAX_IMAGE_LONG_EDGE, MAX_TOKENS, MODELS } from './claude';
import { DRINK_PHOTO_MAX_TOKENS, DRINK_PHOTO_SYSTEM, drinkPhotoSchema } from './drinkPhoto';
import { MENU_MAX_TOKENS, MENU_SYSTEM, menuSchema } from './menu';
import { analysisSchema } from './payload';
import { systemPrompt } from './prompts';

/**
 * Everything the Platewise server needs to make each Claude request: system
 * prompt, answer schema, limits. It is written to backend/platewise_api/contract.json
 * (see the "contract" test), so the prompts have one source, here, and the
 * server only accepts the image and the user-turn text from a browser.
 */
export function claudeContract() {
  const request = (r: { system: string; schema: object; maxTokens: number; effort: string; image: boolean; fallbacks: boolean; maxTextChars: number }) => ({
    system: r.system,
    schema: r.schema,
    max_tokens: r.maxTokens,
    effort: r.effort,
    image: r.image,
    fallbacks: r.fallbacks,
    max_text_chars: r.maxTextChars,
  });
  return {
    note: 'Generated from web/src/core/contract.ts by `UPDATE_CONTRACT=1 npm test`. Do not edit by hand.',
    version: 1,
    default_model: DEFAULT_MODEL.id,
    models: MODELS.map((m) => ({ id: m.id, supports_server_fallback: m.supportsServerFallback })),
    max_image_long_edge: MAX_IMAGE_LONG_EDGE,
    requests: {
      meal: request({ system: systemPrompt('log'), schema: analysisSchema('log'), maxTokens: MAX_TOKENS, effort: 'medium', image: true, fallbacks: true, maxTextChars: 8000 }),
      check: request({ system: systemPrompt('check'), schema: analysisSchema('check'), maxTokens: MAX_TOKENS, effort: 'medium', image: true, fallbacks: true, maxTextChars: 8000 }),
      drink: request({ system: DRINK_PHOTO_SYSTEM, schema: drinkPhotoSchema(), maxTokens: DRINK_PHOTO_MAX_TOKENS, effort: 'medium', image: true, fallbacks: true, maxTextChars: 8000 }),
      menu: request({ system: MENU_SYSTEM, schema: menuSchema(), maxTokens: MENU_MAX_TOKENS, effort: 'low', image: false, fallbacks: false, maxTextChars: 30000 }),
    },
  };
}

export type RequestKind = keyof ReturnType<typeof claudeContract>['requests'];
