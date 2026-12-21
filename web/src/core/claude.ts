// The Claude models the app offers, and the limits shared with the Platewise
// server. The browser never talks to Claude: it sends the photo and the text
// of the user turn to the server, which holds the key and owns the request.

export interface ClaudeModel {
  id: string;
  name: string;
  blurb: string;
  /** Whether the API can re-run a declined request on another model. */
  supportsServerFallback: boolean;
}

export const MODELS: ClaudeModel[] = [
  { id: 'claude-opus-5-5', name: 'Claude Opus 5.5', blurb: 'Best balance of accuracy and cost', supportsServerFallback: true },
  { id: 'claude-sonnet-5-5', name: 'Claude Sonnet 5.5', blurb: 'Faster and about half the price', supportsServerFallback: true },
  { id: 'claude-haiku-5-5', name: 'Claude Haiku 5.5', blurb: 'Fastest and cheapest', supportsServerFallback: false },
  { id: 'claude-fable-5-2', name: 'Claude Fable 5.2', blurb: 'Most capable, slowest and priciest', supportsServerFallback: true },
];
export const DEFAULT_MODEL = MODELS[0];
export const modelNamed = (id: string) => MODELS.find((m) => m.id === id) ?? DEFAULT_MODEL;

export const MAX_TOKENS = 16_000;
/** Photos are downscaled to this long edge before upload. */
export const MAX_IMAGE_LONG_EDGE = 1568;
