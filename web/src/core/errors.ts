export type ClaudeErrorKind = 'missingAPIKey' | 'api' | 'refused' | 'truncated' | 'malformed' | 'network';

/** Every way a Claude request can fail, with the message the app shows. */
export class ClaudeError extends Error {
  constructor(
    readonly kind: ClaudeErrorKind,
    message: string,
    readonly status?: number,
    readonly type?: string,
    readonly requestId?: string,
  ) {
    super(message);
    this.name = 'ClaudeError';
  }

  static missingKey() {
    return new ClaudeError('missingAPIKey', 'Add your Claude API key in Settings to analyse photos.');
  }

  static api(status: number, type: string, message: string, requestId?: string) {
    let text: string;
    if (status === 401) text = 'Claude rejected the API key. Check it in Settings.';
    else if (status === 402) text = 'There is a billing problem on the Claude account for this key.';
    else if (status === 403) text = `This API key is not allowed to do that. ${message}`;
    else if (status === 404) text = 'The selected model is not available to this API key. Pick another one in Settings.';
    else if (status === 413) text = 'The photo was too large to send.';
    else if (status === 429) text = 'Claude is rate limiting this key. Wait a moment and try again.';
    else if (status >= 500) text = `Claude is having trouble right now (${type}). Try again in a moment.`;
    else text = message;
    const e = new ClaudeError('api', text, status, type, requestId);
    e.apiMessage = message;
    return e;
  }

  /** The API's own message, before it was turned into the text shown. */
  apiMessage = '';

  static refused() {
    return new ClaudeError('refused', 'Claude declined to analyse this photo.');
  }

  static truncated() {
    return new ClaudeError('truncated', 'The analysis was cut off before it finished. Try again.');
  }

  static malformed(detail: string) {
    return new ClaudeError('malformed', `Could not read Claude's answer. ${detail}`);
  }

  static network(detail: string) {
    return new ClaudeError('network', `Could not reach Claude. ${detail}`);
  }

  /** Whether fixing the key in Settings is the way forward. */
  get needsKey() {
    return this.kind === 'missingAPIKey' || this.status === 401;
  }
}
