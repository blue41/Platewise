/**
 * Server-side depth: what the Platewise server sends back for a photo, and the
 * small pieces of logic around it (the badge copy, the reference size, the
 * camera's focal length from EXIF). Only type imports here, so the eval
 * harness can load this file directly in Node.
 */
import type { DepthFrame, PortionGeometry } from './depth';
import type { ScaleReference } from './prompts';

/** The frame as the server sends it: little-endian uint16 millimetres, 0 = no reading. */
export interface ServerDepthFrame {
  width: number;
  height: number;
  fx: number;
  fy: number;
  cx: number;
  cy: number;
  depth_mm: string;
}

function base64Bytes(b64: string): Uint8Array {
  if (typeof atob === 'function') {
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }
  return new Uint8Array((globalThis as unknown as { Buffer: { from(s: string, e: string): Uint8Array } }).Buffer.from(b64, 'base64'));
}

/** Turns the server's frame into the DepthFrame depth.ts works on (metres, NaN = no reading). */
export function decodeDepthFrame(frame: ServerDepthFrame): DepthFrame {
  const bytes = base64Bytes(frame.depth_mm);
  const n = frame.width * frame.height;
  if (bytes.length !== n * 2) throw new Error('Depth frame has the wrong size');
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const depths = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const mm = view.getUint16(i * 2, true);
    depths[i] = mm === 0 ? Number.NaN : mm / 1000;
  }
  return { width: frame.width, height: frame.height, depths, fx: frame.fx, fy: frame.fy, cx: frame.cx, cy: frame.cy };
}

// MARK: Badge

export type DepthBadge = 'Depth: Server' | 'Depth: LiDAR' | 'Depth: Phone' | 'Visual estimate';

/** The small label shown with an estimate. Plain words only: never a model or API name. */
export function depthBadge(geometry?: Pick<PortionGeometry, 'source'>): DepthBadge {
  switch (geometry?.source) {
    case 'server': return 'Depth: Server';
    case 'lidar': return 'Depth: LiDAR';
    case 'webxr': return 'Depth: Phone';
    default: return 'Visual estimate';
  }
}

/** Shown with "Visual estimate" when depth was tried but didn't come through. */
export const WITHOUT_DEPTH_NOTE = 'Estimated without depth';

/**
 * The note for a fresh result: only when depth was expected and didn't come
 * through (a timeout, an error, or no table found). Not when the server's depth
 * is deliberately switched off.
 */
export function depthNote(outcome?: { failed: boolean; off?: boolean }): string | undefined {
  return outcome?.failed && !outcome.off ? WITHOUT_DEPTH_NOTE : undefined;
}

/**
 * The badge on a saved entry: only when it was measured with depth. Older
 * entries, and photos sized by eye, show none: "Visual estimate" is for fresh
 * results only.
 */
export function savedEntryBadge(entry: { geometry?: Pick<PortionGeometry, 'source'> }): DepthBadge | undefined {
  return entry.geometry ? depthBadge(entry.geometry) : undefined;
}

// MARK: Scale reference

export const CARD_LONG_SIDE_CM = 8.56;

/** The real size, in cm, of the longest extent of a scale reference. */
export function referenceSizeCm(r: ScaleReference, coinMm: (id: string) => number): number | undefined {
  switch (r.kind) {
    case 'card': return CARD_LONG_SIDE_CM;
    case 'coin': return coinMm(r.coin) / 10;
    case 'plate': return r.diameterCm > 0 ? r.diameterCm : undefined;
    case 'custom': return r.sizeCm > 0 ? r.sizeCm : undefined;
  }
}

// MARK: Focal length from EXIF

/**
 * The 35 mm equivalent focal length from a JPEG's EXIF (tag 0xA405), or
 * undefined. Read from the original file: the upload copy is redrawn through a
 * canvas, which drops EXIF.
 */
export function focal35FromJpeg(bytes: Uint8Array): number | undefined {
  if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) return undefined;
  let offset = 2;
  while (offset + 4 <= bytes.length) {
    if (bytes[offset] !== 0xff) return undefined;
    const marker = bytes[offset + 1];
    const length = (bytes[offset + 2] << 8) | bytes[offset + 3];
    if (marker === 0xda || marker === 0xd9) return undefined; // image data: no EXIF before it
    if (marker === 0xe1 && length >= 8) {
      const start = offset + 4;
      if (String.fromCharCode(...bytes.subarray(start, start + 4)) === 'Exif') return focalFromTiff(bytes.subarray(start + 6, offset + 2 + length));
    }
    offset += 2 + length;
  }
  return undefined;
}

function focalFromTiff(t: Uint8Array): number | undefined {
  if (t.length < 8) return undefined;
  const little = t[0] === 0x49 && t[1] === 0x49;
  if (!little && !(t[0] === 0x4d && t[1] === 0x4d)) return undefined;
  const view = new DataView(t.buffer, t.byteOffset, t.byteLength);
  const u16 = (o: number) => view.getUint16(o, little);
  const u32 = (o: number) => view.getUint32(o, little);
  const find = (ifd: number, tag: number): number | undefined => {
    if (ifd + 2 > t.length) return undefined;
    const count = u16(ifd);
    for (let i = 0; i < count; i++) {
      const entry = ifd + 2 + i * 12;
      if (entry + 12 > t.length) return undefined;
      if (u16(entry) === tag) return entry;
    }
    return undefined;
  };
  try {
    const exifPointer = find(u32(4), 0x8769);
    if (exifPointer === undefined) return undefined;
    const entry = find(u32(exifPointer + 8), 0xa405);
    if (entry === undefined) return undefined;
    const value = u16(entry + 8); // SHORT, stored inline
    return value >= 8 && value <= 300 ? value : undefined;
  } catch {
    return undefined;
  }
}

/** The bytes at the start of a data URL (enough for the EXIF header). */
export function dataUrlHead(dataUrl: string, maxBytes = 128 * 1024): Uint8Array | undefined {
  const comma = dataUrl.indexOf(',');
  if (comma < 0 || !dataUrl.slice(0, comma).includes('base64')) return undefined;
  const chars = Math.ceil((maxBytes * 4) / 3 / 4) * 4;
  try {
    return base64Bytes(dataUrl.slice(comma + 1, comma + 1 + chars));
  } catch {
    return undefined;
  }
}
