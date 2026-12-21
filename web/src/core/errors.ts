/**
 * Why an analysis didn't come back. The Platewise server sends one of these
 * codes and nothing else about the failure; the words shown come from here,
 * so no raw server or API text ever reaches the screen.
 */
export type AnalysisErrorCode =
  | 'not_configured'
  | 'invalid_request'
  | 'too_large'
  | 'rate_limited'
  | 'busy'
  | 'server_problem'
  | 'refused'
  | 'cut_off'
  | 'unreadable'
  | 'offline'
  | 'timeout';

const MESSAGES: Record<AnalysisErrorCode, string> = {
  not_configured: "Photo analysis isn't set up on this server yet.",
  invalid_request: "That photo couldn't be sent. Try another photo.",
  too_large: 'That photo is too large to send. Try a smaller one.',
  rate_limited: 'Too many photos at once. Wait a moment and try again.',
  busy: 'Claude is busy right now. Try again in a moment.',
  server_problem: "Photo analysis isn't working right now. Try again later.",
  refused: 'Claude declined to analyse this photo.',
  cut_off: 'The analysis was cut off before it finished. Try again.',
  unreadable: "Couldn't read the answer for this photo. Try again.",
  offline: "Couldn't reach the Platewise server. Check your connection and try again.",
  timeout: 'That took too long. Try again.',
};

const NOT_RETRYABLE: AnalysisErrorCode[] = ['not_configured', 'invalid_request', 'too_large', 'refused'];

export const isErrorCode = (v: unknown): v is AnalysisErrorCode => typeof v === 'string' && v in MESSAGES;

/** Every way an analysis can fail, with the plain-language message the app shows. */
export class ClaudeError extends Error {
  constructor(readonly kind: AnalysisErrorCode) {
    super(MESSAGES[kind]);
    this.name = 'ClaudeError';
  }

  /** Whether trying the same thing again might work. */
  get retryable(): boolean {
    return !NOT_RETRYABLE.includes(this.kind);
  }

  static malformed() {
    return new ClaudeError('unreadable');
  }

  /** Anything thrown, as a ClaudeError: unknown failures read as "not working right now". */
  static from(e: unknown): ClaudeError {
    if (e instanceof ClaudeError) return e;
    if (e instanceof TypeError) return new ClaudeError('offline');
    if (e instanceof DOMException && (e.name === 'AbortError' || e.name === 'TimeoutError')) return new ClaudeError('timeout');
    return new ClaudeError('server_problem');
  }
}
