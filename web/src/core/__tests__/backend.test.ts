import { afterEach, describe, expect, it, vi } from 'vitest';
import { ClaudeError, isErrorCode } from '../errors';
import { ask, errorFromResponse, serverStatus, setFetch } from '../../lib/api';
import { parseSettings } from '../../store/settings';

describe('talking to the server', () => {
  afterEach(() => setFetch(undefined));

  const respond = (status: number, body: unknown, raw = false) =>
    vi.fn(async () => new Response(raw ? String(body) : JSON.stringify(body), { status }));

  it('sends the photo and the user-turn text, never a key, and returns the answer', async () => {
    const f = respond(200, { answer: '{"x":1}' });
    setFetch(f as unknown as typeof fetch);
    await expect(ask('meal', { text: 'Analyse this.', image: { mediaType: 'image/jpeg', data: 'AAA' } })).resolves.toBe('{"x":1}');
    const [url, init] = f.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe('/api/analyze/meal');
    const body = JSON.parse(String(init.body));
    expect(Object.keys(body).sort()).toEqual(['image', 'model', 'text']);
    expect(body.image).toEqual({ media_type: 'image/jpeg', data: 'AAA' });
    const sent = JSON.stringify(init);
    for (const word of ['x-api-key', 'anthropic', 'apiKey', 'sk-ant']) expect(sent).not.toContain(word);
  });

  it('shows the server code in plain words, never the raw reply', async () => {
    setFetch(respond(429, { error: { code: 'rate_limited' } }) as unknown as typeof fetch);
    await expect(ask('drink', { text: 't' })).rejects.toMatchObject({ kind: 'rate_limited', message: 'Too many photos at once. Wait a moment and try again.' });

    setFetch(respond(400, { error: { code: 'something_new', detail: 'Traceback (most recent call last)' } }) as unknown as typeof fetch);
    const e = (await ask('menu', { text: 't' }).catch((x: unknown) => x)) as ClaudeError;
    expect(e.kind).toBe('server_problem');
    expect(e.message).not.toContain('Traceback');
  });

  it('reads an HTML error page from a proxy as the server being unreachable', async () => {
    setFetch(respond(502, '<html><body>Bad Gateway</body></html>', true) as unknown as typeof fetch);
    await expect(ask('meal', { text: 't' })).rejects.toMatchObject({ kind: 'offline' });
    expect(errorFromResponse(413, '').kind).toBe('too_large');
    expect(errorFromResponse(504, 'x').kind).toBe('timeout');
  });

  it('reads a failed fetch as offline and a bad 200 as unreadable', async () => {
    setFetch(vi.fn(async () => { throw new TypeError('Failed to fetch'); }) as unknown as typeof fetch);
    await expect(ask('meal', { text: 't' })).rejects.toMatchObject({ kind: 'offline' });
    setFetch(respond(200, { nope: true }) as unknown as typeof fetch);
    await expect(ask('meal', { text: 't' })).rejects.toMatchObject({ kind: 'unreadable' });
  });

  it('reports whether the server is set up', async () => {
    setFetch(respond(200, { ok: true, configured: false }) as unknown as typeof fetch);
    await expect(serverStatus()).resolves.toEqual({ configured: false });
    setFetch(vi.fn(async () => { throw new TypeError('down'); }) as unknown as typeof fetch);
    await expect(serverStatus()).resolves.toBeUndefined();
  });

  it('only retries what might work, and every code has words', () => {
    expect(new ClaudeError('not_configured').retryable).toBe(false);
    expect(new ClaudeError('refused').retryable).toBe(false);
    expect(new ClaudeError('busy').retryable).toBe(true);
    for (const code of ['not_configured', 'invalid_request', 'too_large', 'rate_limited', 'busy', 'server_problem', 'refused', 'cut_off', 'unreadable', 'offline', 'timeout']) {
      expect(isErrorCode(code)).toBe(true);
      expect(new ClaudeError(code as never).message).toMatch(/^[A-Z].*\.$/);
    }
    expect(ClaudeError.from(new Error('boom')).message).not.toContain('boom');
  });
});

describe('settings', () => {
  it('drops a Claude key stored by an earlier version', () => {
    const { settings, hadRetired } = parseSettings(JSON.stringify({ apiKey: 'placeholder-old-key', calorieGoal: 1800 }));
    expect(hadRetired).toBe(true);
    expect('apiKey' in settings).toBe(false);
    expect(JSON.stringify(settings)).not.toContain('placeholder-old-key');
    expect(settings.calorieGoal).toBe(1800);
  });

  it('copes with nothing or junk stored', () => {
    expect(parseSettings(null).hadRetired).toBe(false);
    expect(parseSettings('not json').settings.calorieGoal).toBe(2000);
    expect(parseSettings('[1,2]').settings.waterGoalMl).toBe(2000);
  });
});
