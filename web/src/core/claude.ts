import { ClaudeError } from './errors';
import type { AnalysisPurpose } from './foodCheck';
import { decodeMenu, menuRequestBody, type MenuDish } from './menu';
import type { PortionGeometry } from './depth';
import type { MealAnalysis } from './nutrition';
import { analysisSchema, decodeAnalysis } from './payload';
import { systemPrompt, userText, type MarkedReference } from './prompts';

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

export const ENDPOINT = 'https://api.anthropic.com/v1/messages';
export const API_VERSION = '2026-10-21';
export const FALLBACK_BETA = 'server-side-fallback-2026-07-01';
export const MAX_TOKENS = 16_000;
/** Photos are downscaled to this long edge before upload. */
export const MAX_IMAGE_LONG_EDGE = 1568;

type Json = Record<string, unknown>;

export function analysisRequestBody(opts: {
  model: ClaudeModel;
  imageBase64: string;
  mediaType?: string;
  note?: string;
  useFallbacks: boolean;
  purpose?: AnalysisPurpose;
  geometry?: PortionGeometry;
  reference?: MarkedReference;
  /** Ask Claude to use a card or coin it can see, when none was marked. */
  lookForReference?: boolean;
}): Json {
  const purpose = opts.purpose ?? 'log';
  const body: Json = {
    model: opts.model.id,
    max_tokens: MAX_TOKENS,
    system: systemPrompt(purpose),
    output_config: {
      // Effort is the only depth control on current models; set it explicitly.
      effort: 'medium',
      format: { type: 'json_schema', schema: analysisSchema(purpose) },
    },
    messages: [
      {
        role: 'user',
        content: [
          { type: 'image', source: { type: 'base64', media_type: opts.mediaType ?? 'image/jpeg', data: opts.imageBase64 } },
          { type: 'text', text: userText(opts.note, purpose, { geometry: opts.geometry, reference: opts.reference, lookForReference: opts.lookForReference }) },
        ],
      },
    ],
  };
  if (opts.useFallbacks && opts.model.supportsServerFallback) body.fallbacks = 'default';
  return body;
}

export function requestHeaders(apiKey: string, body: Json): Record<string, string> {
  const headers: Record<string, string> = {
    'content-type': 'application/json',
    'x-api-key': apiKey,
    'anthropic-version': API_VERSION,
    // The key is the user's own and is entered in this browser, as in the iOS app.
    'anthropic-dangerous-direct-browser-access': 'true',
  };
  if (body.fallbacks !== undefined) headers['anthropic-beta'] = FALLBACK_BETA;
  return headers;
}

/** The answer text of a response, after checking for an error, a refusal or a cut-off answer. */
export function responseText(status: number, body: string, requestId?: string): string {
  let json: Json | undefined;
  try {
    json = JSON.parse(body);
  } catch {
    json = undefined;
  }
  if (status !== 200) {
    const error = json?.error as Json | undefined;
    if (error && typeof error.type === 'string' && typeof error.message === 'string') {
      throw ClaudeError.api(status, error.type, error.message, (json?.request_id as string) ?? requestId);
    }
    throw ClaudeError.api(status, 'http_error', `HTTP ${status}`, requestId);
  }
  if (!json || !Array.isArray(json.content)) throw ClaudeError.malformed('The response was not a message.');
  // A refusal or cut-off answer does not follow the schema, so check first.
  if (json.stop_reason === 'refusal') throw ClaudeError.refused();
  if (json.stop_reason === 'max_tokens') throw ClaudeError.truncated();
  // Thinking and fallback blocks can come first; the answer is the last text block.
  const blocks = json.content as Json[];
  const text = [...blocks].reverse().find((b) => b.type === 'text' && typeof b.text === 'string')?.text as string | undefined;
  if (text === undefined) throw ClaudeError.malformed('The response had no text.');
  return text;
}

export interface Transport {
  (url: string, init: { method: string; headers: Record<string, string>; body: string }): Promise<{
    status: number;
    text: string;
    header: (name: string) => string | null;
  }>;
}

export const fetchTransport: Transport = async (url, init) => {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 180_000);
  try {
    const response = await fetch(url, { ...init, signal: controller.signal });
    return { status: response.status, text: await response.text(), header: (n) => response.headers.get(n) };
  } finally {
    clearTimeout(timer);
  }
};

const isAboutFallbacks = (message: string) => /anthropic-beta|fallback/i.test(message);

export class ClaudeClient {
  constructor(
    readonly apiKey: string,
    readonly model: ClaudeModel,
    readonly transport: Transport = fetchTransport,
    readonly sleep: (seconds: number) => Promise<void> = (s) => new Promise((r) => setTimeout(r, s * 1000)),
  ) {}

  async analyze(request: {
    imageBase64: string;
    note?: string;
    purpose?: AnalysisPurpose;
    geometry?: PortionGeometry;
    reference?: MarkedReference;
    lookForReference?: boolean;
    mediaType?: string;
  }): Promise<MealAnalysis> {
    const text = await this.send(true, (useFallbacks) => analysisRequestBody({ model: this.model, useFallbacks, ...request }));
    return decodeAnalysis(text);
  }

  /** Works out which recognised menu lines are dishes. Sends the text only. */
  async readMenu(lines: string[]): Promise<MenuDish[]> {
    const text = await this.send(false, () => menuRequestBody(this.model.id, lines));
    return decodeMenu(text, lines);
  }

  /** Sends a request with the shared retry rules and returns the answer text. */
  private async send(allowFallbacks: boolean, makeBody: (useFallbacks: boolean) => Json): Promise<string> {
    const key = this.apiKey.trim();
    if (!key) throw ClaudeError.missingKey();
    let useFallbacks = allowFallbacks && this.model.supportsServerFallback;
    let retriesLeft = 2;
    for (;;) {
      const body = makeBody(useFallbacks);
      let response: Awaited<ReturnType<Transport>>;
      try {
        response = await this.transport(ENDPOINT, { method: 'POST', headers: requestHeaders(key, body), body: JSON.stringify(body) });
      } catch (e) {
        throw ClaudeError.network(e instanceof Error && e.name === 'AbortError' ? 'The request timed out.' : (e as Error)?.message ?? 'Network error.');
      }
      try {
        return responseText(response.status, response.text, response.header('request-id') ?? undefined);
      } catch (e) {
        if (!(e instanceof ClaudeError)) throw e;
        // The fallback beta is not enabled for every organisation; drop it and send again.
        if (e.kind === 'api' && e.status === 400 && useFallbacks && isAboutFallbacks(e.apiMessage)) {
          useFallbacks = false;
          continue;
        }
        const retryable = e.kind === 'api' && (e.status === 429 || (e.status ?? 0) >= 500);
        if (!retryable || response.header('x-should-retry') === 'false' || retriesLeft <= 0) throw e;
        retriesLeft -= 1;
        const retryAfter = Number(response.header('retry-after'));
        await this.sleep(Math.min(Number.isFinite(retryAfter) && retryAfter > 0 ? retryAfter : retriesLeft === 1 ? 1.5 : 4, 10));
      }
    }
  }
}
