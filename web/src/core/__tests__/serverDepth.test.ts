import { afterEach, describe, expect, it } from 'vitest';
import { estimatePortion } from '../depth';
import { depthText, userText, NOTE_MAX_CHARS } from '../prompts';
import { decodeDepthFrame, depthBadge, depthNote, savedEntryBadge, focal35FromJpeg, referenceSizeCm, WITHOUT_DEPTH_NOTE, dataUrlHead, type ServerDepthFrame } from '../serverDepth';
import { claudeContract } from '../contract';
import { setFetch } from '../../lib/api';
import { DEPTH_TIMEOUT_MS, requestServerDepth } from '../../lib/serverDepth';

// MARK: Synthetic server frames (what /api/depth sends), built like the backend's stub

const W = 256, H = 192, F = 26 * Math.hypot(W, H) / Math.hypot(36, 24);

/** A table 40 cm away tilted 30 degrees, plus whatever `lift(x, y, z)` raises (metres) towards the camera. */
function scene(lift: (px: number, py: number, pz: number) => number): Float32Array {
  const t = (30 * Math.PI) / 180;
  const n = [0, -Math.sin(t), -Math.cos(t)];
  const d = -(n[2] * 0.4);
  const depths = new Float32Array(W * H);
  for (let y = 0; y < H; y++) {
    for (let x = 0; x < W; x++) {
      const rx = (x - W / 2) / F, ry = (y - H / 2) / F;
      const nr = n[0] * rx + n[1] * ry + n[2];
      const z = -d / nr;
      // Moving dz along the ray changes the height above the table by -nr * dz.
      depths[y * W + x] = z + lift(rx * z, ry * z, z) / nr;
    }
  }
  return depths;
}

function serverFrame(depths: Float32Array): ServerDepthFrame {
  const bytes = new Uint8Array(W * H * 2);
  const view = new DataView(bytes.buffer);
  depths.forEach((m, i) => view.setUint16(i * 2, Math.round(m * 1000), true));
  let bin = '';
  bytes.forEach((b) => (bin += String.fromCharCode(b)));
  return { width: W, height: H, fx: F, fy: F, cx: W / 2, cy: H / 2, depth_mm: btoa(bin) };
}

const mound = (r: number, h: number) => (x: number, y: number, z: number) => h * Math.max(0, 1 - (Math.hypot(x, y, z - 0.4) / r) ** 2);
/** A glass 7 cm across and 12 cm tall standing on the table, ray-cast so its top hides the table behind it. */
function glassScene(radius = 0.035, height = 0.12): Float32Array {
  const t = (30 * Math.PI) / 180;
  const n = [0, -Math.sin(t), -Math.cos(t)];
  const d = -(n[2] * 0.4);
  const depths = scene(() => 0);
  for (let y = 0; y < H; y++) {
    for (let x = 0; x < W; x++) {
      const rx = (x - W / 2) / F, ry = (y - H / 2) / F;
      const nr = n[0] * rx + n[1] * ry + n[2];
      const z = (height - d) / nr; // where the ray meets the plane of the glass's top
      const q = [rx * z - height * n[0], ry * z - height * n[1], z - height * n[2]]; // straight down onto the table
      if (Math.hypot(q[0], q[1], q[2] - 0.4) < radius) depths[y * W + x] = z;
    }
  }
  return depths;
}

describe('server depth frames', () => {
  it('decode to metres, with 0 as no reading', () => {
    const depths = scene(() => 0);
    depths[5] = 0;
    const frame = decodeDepthFrame(serverFrame(depths));
    expect(frame.width).toBe(W);
    expect(frame.depths[W * (H / 2) + W / 2]).toBeCloseTo(0.4, 2);
    expect(Number.isNaN(frame.depths[5])).toBe(true);
    expect(() => decodeDepthFrame({ ...serverFrame(depths), width: W + 1 })).toThrow();
  });

  it('meal depth: a mound of food comes out at its real volume', () => {
    // A paraboloid of radius 8 cm and height 4 cm holds pi r^2 h / 2, about 402 mL.
    const g = estimatePortion(decodeDepthFrame(serverFrame(scene(mound(0.08, 0.04)))))!;
    expect(g).toBeDefined();
    expect(g.cameraDistanceCm).toBeGreaterThan(30);
    expect(g.tiltDegrees).toBeCloseTo(30, 0);
    expect(g.maxHeightCm).toBeCloseTo(4, 0);
    expect(g.raisedVolumeMl).toBeGreaterThan(402 * 0.8);
    expect(g.raisedVolumeMl).toBeLessThan(402 * 1.2);
  });

  it('drink depth: a glass comes out at its real height', () => {
    const g = estimatePortion(decodeDepthFrame(serverFrame(glassScene())))!;
    expect(g).toBeDefined();
    // The synthetic glass has no side walls, so some table points in front of it
    // stay visible and pull the height down a little; a real glass hides them.
    expect(g.maxHeightCm).toBeGreaterThan(8);
    expect(g.maxHeightCm).toBeLessThan(13);
    expect(g.raisedAreaCm2).toBeGreaterThan(Math.PI * 3.5 ** 2 * 0.7);
  });

  it('a photo with no table in it gives no measurements (so the app falls back)', () => {
    const flatWall = new Float32Array(W * H).fill(0);
    expect(estimatePortion(decodeDepthFrame(serverFrame(flatWall)))).toBeUndefined();
  });
});

// MARK: The client: calibration request, timeout fallback, failures

describe('requestServerDepth', () => {
  afterEach(() => setFetch(undefined));
  const prepare = async () => 'data:image/jpeg;base64,AAAA';
  const respond = (body: unknown, status = 200) => async () => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });

  it('gives server measurements, and sends the marked reference for calibration', async () => {
    let sent: { reference?: { size_cm: number; at: { x: number; y: number } } } = {};
    setFetch(async (_url, init) => {
      sent = JSON.parse(String(init?.body));
      return respond({ frame: serverFrame(scene(mound(0.08, 0.04))), calibration: { applied: true, scale: 0.9 }, ms: 120 })();
    });
    const outcome = await requestServerDepth('data:image/jpeg;base64,AAAA', {
      prepare,
      reference: { reference: { kind: 'card' }, at: { x: 0.7, y: 0.6 } },
    });
    expect(sent.reference).toEqual({ size_cm: 8.56, at: { x: 0.7, y: 0.6 } });
    expect(outcome.failed).toBe(false);
    expect(outcome.geometry?.source).toBe('server');
    expect(outcome.geometry?.calibrated).toBe(true);
    expect(depthBadge(outcome.geometry)).toBe('Depth: Server');
  });

  it('sends no reference when it was not marked on the photo', async () => {
    let sent: Record<string, unknown> = {};
    setFetch(async (_url, init) => {
      sent = JSON.parse(String(init?.body));
      return respond({ frame: serverFrame(scene(mound(0.08, 0.04))), calibration: { applied: false } })();
    });
    await requestServerDepth('x', { prepare, reference: { reference: { kind: 'card' } } });
    expect('reference' in sent).toBe(false);
  });

  it('gives up after the timeout and falls back to "Estimated without depth"', async () => {
    setFetch((_url, init) => new Promise((_resolve, reject) => init?.signal?.addEventListener('abort', () => reject(new DOMException('timeout', 'TimeoutError')))));
    const started = Date.now();
    const outcome = await requestServerDepth('x', { prepare, timeoutMs: 60 });
    expect(Date.now() - started).toBeLessThan(1000);
    expect(outcome).toMatchObject({ failed: true, geometry: undefined });
    expect(depthBadge(outcome.geometry)).toBe('Visual estimate');
    expect(WITHOUT_DEPTH_NOTE).toBe('Estimated without depth');
    expect(DEPTH_TIMEOUT_MS).toBe(5000);
  });

  it.each([
    ['a server error', respond({ error: { code: 'depth_timeout' } }, 504)],
    ['depth not installed', respond({ error: { code: 'depth_unavailable' } }, 503)],
    ['no network', async () => { throw new TypeError('Failed to fetch'); }],
    ['a frame with no table', respond({ frame: serverFrame(new Float32Array(W * H)), calibration: { applied: false } })],
  ])('falls back on %s', async (_name, fetcher) => {
    setFetch(fetcher as typeof fetch);
    expect(await requestServerDepth('x', { prepare })).toMatchObject({ failed: true });
  });
});

// MARK: Copy and prompts

describe('depth badge copy', () => {
  it('uses the three plain labels', () => {
    expect(depthBadge({ source: 'server' })).toBe('Depth: Server');
    expect(depthBadge({ source: 'lidar' })).toBe('Depth: LiDAR');
    expect(depthBadge(undefined)).toBe('Visual estimate');
    expect(depthBadge({})).toBe('Visual estimate');
  });
});

describe('the prompt for server depth', () => {
  const g = { ...estimatePortion(decodeDepthFrame(serverFrame(scene(mound(0.08, 0.04)))))!, source: 'server' as const };

  it('says it is a rough estimate from the photo, and when it is already calibrated', () => {
    expect(depthText(g)).toContain('estimated from this photo alone');
    expect(depthText(g)).not.toContain('already been scaled');
    expect(depthText({ ...g, calibrated: true })).toContain('already been scaled to the scale reference');
    expect(depthText({ ...g, source: 'lidar' })).toContain('LiDAR measurements');
  });

  it('still fits the request text limit', () => {
    const text = userText('n'.repeat(NOTE_MAX_CHARS), 'log', { geometry: { ...g, calibrated: true }, reference: { reference: { kind: 'card' }, at: { x: 0.5, y: 0.5 } } });
    expect(text.length).toBeLessThanOrEqual(claudeContract().requests.meal.max_text_chars);
  });
});

// MARK: Reference sizes and focal length

describe('scale reference sizes', () => {
  const coin = (id: string) => ({ loonie: 26.5 } as Record<string, number>)[id] ?? 0;
  it('uses the longest real extent in cm', () => {
    expect(referenceSizeCm({ kind: 'card' }, coin)).toBe(8.56);
    expect(referenceSizeCm({ kind: 'coin', coin: 'loonie' }, coin)).toBeCloseTo(2.65);
    expect(referenceSizeCm({ kind: 'plate', diameterCm: 27 }, coin)).toBe(27);
    expect(referenceSizeCm({ kind: 'plate', diameterCm: 0 }, coin)).toBeUndefined();
    expect(referenceSizeCm({ kind: 'custom', label: 'fork', sizeCm: 19 }, coin)).toBe(19);
  });
});

/** A minimal JPEG with an EXIF block holding FocalLengthIn35mmFilm. */
function jpegWithFocal(focal: number, little = true): Uint8Array {
  const tiff: number[] = [];
  const u16 = (v: number) => (little ? [v & 255, v >> 8] : [v >> 8, v & 255]);
  const u32 = (v: number) => (little ? [v & 255, (v >> 8) & 255, (v >> 16) & 255, v >>> 24] : [v >>> 24, (v >> 16) & 255, (v >> 8) & 255, v & 255]);
  tiff.push(...(little ? [0x49, 0x49] : [0x4d, 0x4d]), ...u16(42), ...u32(8));
  // IFD0 at 8: one entry, the Exif IFD pointer -> 26.
  tiff.push(...u16(1), ...u16(0x8769), ...u16(4), ...u32(1), ...u32(26), ...u32(0));
  // Exif IFD at 26: one entry, FocalLengthIn35mmFilm (SHORT).
  tiff.push(...u16(1), ...u16(0xa405), ...u16(3), ...u32(1), ...u16(focal), 0, 0, ...u32(0));
  const app1 = [0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff];
  const length = app1.length + 2;
  return new Uint8Array([0xff, 0xd8, 0xff, 0xe1, length >> 8, length & 255, ...app1, 0xff, 0xda, 0, 2]);
}

describe('focal length from EXIF', () => {
  it('reads the 35 mm equivalent focal length, either byte order', () => {
    expect(focal35FromJpeg(jpegWithFocal(26))).toBe(26);
    expect(focal35FromJpeg(jpegWithFocal(77, false))).toBe(77);
  });

  it('gives nothing for photos without it (the server then assumes a phone camera)', () => {
    expect(focal35FromJpeg(new Uint8Array([0xff, 0xd8, 0xff, 0xda, 0, 2]))).toBeUndefined();
    expect(focal35FromJpeg(new Uint8Array([0x89, 0x50, 0x4e, 0x47]))).toBeUndefined();
    expect(focal35FromJpeg(jpegWithFocal(2))).toBeUndefined();
  });

  it('reads it from the start of a data URL', () => {
    let bin = '';
    jpegWithFocal(26).forEach((b) => (bin += String.fromCharCode(b)));
    expect(focal35FromJpeg(dataUrlHead(`data:image/jpeg;base64,${btoa(bin)}`)!)).toBe(26);
  });
});

// MARK: Phase 2 polish: when the note and badges show

describe('the "Estimated without depth" note', () => {
  afterEach(() => setFetch(undefined));
  const prepare = async () => 'data:image/jpeg;base64,AAAA';

  it('is hidden when the server has depth switched off, but the fresh result still says "Visual estimate"', async () => {
    setFetch(async () => new Response(JSON.stringify({ error: { code: 'depth_off' } }), { status: 503 }));
    const outcome = await requestServerDepth('x', { prepare });
    expect(outcome).toMatchObject({ failed: false, off: true });
    expect(outcome.geometry).toBeUndefined();
    expect(depthNote(outcome)).toBeUndefined();
    expect(depthBadge(outcome.geometry)).toBe('Visual estimate');
  });

  it.each(['depth_timeout', 'depth_unavailable', 'depth_failed', 'depth_busy'])('still shows when depth was expected (%s)', async (code) => {
    setFetch(async () => new Response(JSON.stringify({ error: { code } }), { status: 503 }));
    const outcome = await requestServerDepth('x', { prepare });
    expect(depthNote(outcome)).toBe('Estimated without depth');
    expect(depthBadge(outcome.geometry)).toBe('Visual estimate');
  });

  it('still shows for a timeout in the browser and for a photo with no table', async () => {
    setFetch((_url, init) => new Promise((_r, reject) => init?.signal?.addEventListener('abort', () => reject(new DOMException('timeout', 'TimeoutError')))));
    expect(depthNote(await requestServerDepth('x', { prepare, timeoutMs: 30 }))).toBe('Estimated without depth');
    setFetch(async () => new Response(JSON.stringify({ frame: serverFrame(new Float32Array(W * H)), calibration: { applied: false } }), { status: 200 }));
    expect(depthNote(await requestServerDepth('x', { prepare }))).toBe('Estimated without depth');
  });

  it('is not shown when depth worked or was never tried', () => {
    expect(depthNote({ failed: false })).toBeUndefined();
    expect(depthNote(undefined)).toBeUndefined();
  });
});

describe('badges on saved entries', () => {
  it('shows none for a saved photo entry without depth (no grey "Visual estimate")', () => {
    expect(savedEntryBadge({})).toBeUndefined();
    expect(savedEntryBadge({ geometry: undefined })).toBeUndefined();
  });

  it('shows where the depth came from when it had some', () => {
    expect(savedEntryBadge({ geometry: { source: 'server' } })).toBe('Depth: Server');
    expect(savedEntryBadge({ geometry: { source: 'lidar' } })).toBe('Depth: LiDAR');
    expect(savedEntryBadge({ geometry: { source: 'webxr' } })).toBe('Depth: Phone');
  });

  it('while a fresh result without depth still says "Visual estimate"', () => {
    expect(depthBadge(undefined)).toBe('Visual estimate');
  });
});
