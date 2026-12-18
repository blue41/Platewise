import { WEB_FEATURES } from '../core/features';
import type { RequestKind } from '../core/contract';
import { ClaudeError, isErrorCode } from '../core/errors';
import { getSettings } from '../store/settings';

/**
 * Talks to the Platewise server, which holds the Claude key and makes the
 * request. The browser sends only the photo and the text of the user turn,
 * and gets back the answer text or an error code. No key is ever here.
 */
export const API_BASE = '/api';

/** Longest wait for one analysis; the server gives up on Claude before this. */
const TIMEOUT_MS = 150_000;

export interface AnalysisRequest {
  /** The text of the user turn. */
  text: string;
  image?: { mediaType: string; data: string };
}

type Fetch = typeof fetch;
let fetchImpl: Fetch = (...args) => fetch(...args);
/** Tests swap in their own fetch. */
/** The fetch the server calls go through (swapped out in tests). */
export const apiFetch: Fetch = (...args) => fetchImpl(...args);

export function setFetch(f: Fetch | undefined) {
  fetchImpl = f ?? ((...args) => fetch(...args));
}

/** The error a response stands for: the server's code when it sent one, else a guess from the status. */
export function errorFromResponse(status: number, body: string): ClaudeError {
  try {
    const code = (JSON.parse(body) as { error?: { code?: unknown } })?.error?.code;
    if (isErrorCode(code)) return new ClaudeError(code);
  } catch {
    // Not JSON: an HTML error page from a proxy, or nothing at all.
  }
  if (status === 413) return new ClaudeError('too_large');
  if (status === 429) return new ClaudeError('rate_limited');
  if (status === 504) return new ClaudeError('timeout');
  // The server itself is down or unreachable behind a proxy.
  if (status === 502 || status === 503 || status === 500) return new ClaudeError('offline');
  return new ClaudeError('server_problem');
}

/** Sends one analysis to the server and returns Claude's answer text. */
export async function ask(kind: RequestKind, request: AnalysisRequest): Promise<string> {
  const body = {
    // The server picks the model unless the web Model picker is switched on.
    ...(WEB_FEATURES.modelPicker ? { model: getSettings().modelId } : {}),
    text: request.text,
    ...(request.image ? { image: { media_type: request.image.mediaType, data: request.image.data } } : {}),
  };
  let response: Response;
  try {
    response = await fetchImpl(`${API_BASE}/analyze/${kind}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch (e) {
    throw ClaudeError.from(e);
  }
  const text = await response.text().catch(() => '');
  if (!response.ok) throw errorFromResponse(response.status, text);
  try {
    const answer = (JSON.parse(text) as { answer?: unknown }).answer;
    if (typeof answer === 'string') return answer;
  } catch {
    // Falls through.
  }
  throw new ClaudeError('unreadable');
}

export interface ServerStatus {
  /** False when the server is up but has no Claude key. */
  configured: boolean;
}

/** Whether the server is there and set up. Undefined when it can't be reached. */
export async function serverStatus(): Promise<ServerStatus | undefined> {
  try {
    const response = await fetchImpl(`${API_BASE}/health`, { signal: AbortSignal.timeout(5000) });
    if (!response.ok) return undefined;
    const json = (await response.json()) as { configured?: unknown };
    return { configured: json.configured === true };
  } catch {
    return undefined;
  }
}
