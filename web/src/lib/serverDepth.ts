/**
 * Asks the Platewise server for depth on a photo that has no LiDAR or AR depth,
 * and turns the answer into portion measurements with the same code the phone
 * depth uses. Never throws and never takes more than DEPTH_TIMEOUT_MS: any
 * problem means "no depth this time", and the photo is sized by eye.
 */
import { estimatePortion, type PortionGeometry } from '../core/depth';
import { COINS, type MarkedReference } from '../core/prompts';
import { dataUrlHead, decodeDepthFrame, focal35FromJpeg, referenceSizeCm, type ServerDepthFrame } from '../core/serverDepth';
import { apiFetch, API_BASE } from './api';
import { downscale } from './image';

/** The whole depth step, upload included, gives up after this (the spec's 5 s budget). */
export const DEPTH_TIMEOUT_MS = 5000;
/** Long edge of the copy sent for depth: the model works at about 500 px. */
const DEPTH_UPLOAD_EDGE = 768;

export interface DepthOutcome {
  /** Measurements, when depth worked. */
  geometry?: PortionGeometry;
  /** Depth was tried and didn't come through: show "Estimated without depth". */
  failed: boolean;
  /** The server's depth is deliberately switched off: no depth, and no note either. */
  off?: boolean;
  ms: number;
}

export async function requestServerDepth(
  image: string,
  options: { reference?: MarkedReference; timeoutMs?: number; prepare?: (image: string) => Promise<string> } = {},
): Promise<DepthOutcome> {
  const started = performance.now();
  const done = (geometry?: PortionGeometry): DepthOutcome => ({ geometry, failed: !geometry, ms: Math.round(performance.now() - started) });
  const signal = AbortSignal.timeout(options.timeoutMs ?? DEPTH_TIMEOUT_MS);
  try {
    const head = dataUrlHead(image);
    const focal35 = head ? focal35FromJpeg(head) : undefined;
    const upload = await (options.prepare ?? ((i: string) => downscale(i, DEPTH_UPLOAD_EDGE, 0.85)))(image);
    const comma = upload.indexOf(',');
    const mediaType = upload.slice(5, upload.indexOf(';'));
    const r = options.reference;
    const size = r?.at ? referenceSizeCm(r.reference, (id) => COINS[id as keyof typeof COINS]?.mm ?? 0) : undefined;
    const body = {
      image: { media_type: mediaType, data: upload.slice(comma + 1) },
      ...(focal35 ? { focal_35mm: focal35 } : {}),
      ...(r?.at && size ? { reference: { size_cm: size, at: r.at } } : {}),
    };
    const response = await apiFetch(`${API_BASE}/depth`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(body),
      signal,
    });
    if (!response.ok) {
      const code = await response.json().then((b: { error?: { code?: string } }) => b?.error?.code, () => undefined);
      if (code === 'depth_off') return { failed: false, off: true, ms: Math.round(performance.now() - started) };
      return done();
    }
    const data = (await response.json()) as { frame?: ServerDepthFrame; calibration?: { applied?: boolean } };
    if (!data.frame || signal.aborted) return done();
    const geometry = estimatePortion(decodeDepthFrame(data.frame));
    return done(geometry && { ...geometry, source: 'server', ...(data.calibration?.applied ? { calibrated: true } : {}) });
  } catch {
    return done();
  }
}
