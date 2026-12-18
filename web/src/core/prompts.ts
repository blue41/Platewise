import { RAISED_THRESHOLD_CM, type PortionGeometry } from './depth';
import type { AnalysisPurpose } from './foodCheck';
import { CHECK_ADDITION, SYSTEM } from './promptText';

export { SYSTEM, CHECK_ADDITION };

/** The system prompt for one purpose. Logging uses `SYSTEM` unchanged. */
export function systemPrompt(purpose: AnalysisPurpose): string {
  return purpose === 'check' ? `${SYSTEM}\n\n${CHECK_ADDITION}` : SYSTEM;
}

/** An object of known size in the photo, marked by the user, for scale when there is no depth sensor. */
export type ScaleReference =
  | { kind: 'card' }
  | { kind: 'coin'; coin: CoinId }
  | { kind: 'plate'; diameterCm: number }
  | { kind: 'custom'; label: string; sizeCm: number };

/** Longest note and reference name the sheets accept, so a request always fits the server's text limit. */
export const NOTE_MAX_CHARS = 1000;
export const REFERENCE_LABEL_MAX_CHARS = 60;

export interface MarkedReference {
  reference: ScaleReference;
  /** Where the user tapped it, 0 to 1 from the photo's top left. */
  at?: { x: number; y: number };
}

export const COINS = {
  loonie: { label: 'Canadian $1 coin (loonie)', mm: 26.5 },
  toonie: { label: 'Canadian $2 coin (toonie)', mm: 28 },
  quarter: { label: 'US or Canadian quarter', mm: 23.9 },
  euro1: { label: '1 euro coin', mm: 23.25 },
  pound1: { label: '£1 coin', mm: 23.43 },
} as const;
export type CoinId = keyof typeof COINS;

export function referenceDescription(r: ScaleReference): string {
  switch (r.kind) {
    case 'card': return 'a standard bank or ID card, 85.6 × 54 mm';
    case 'coin': return `a ${COINS[r.coin].label}, ${COINS[r.coin].mm} mm across`;
    case 'plate': return `the plate, which the user says is ${fmt(r.diameterCm)} cm across`;
    case 'custom': return `${r.label.trim() || 'an object'}, which the user says is ${fmt(r.sizeCm)} cm across at its longest`;
  }
}

export function referenceText(m: MarkedReference): string {
  let text = `Scale reference: the photo shows ${referenceDescription(m.reference)}.`;
  if (m.at) {
    text += ` The user marked it at about ${Math.round(m.at.x * 100)}% from the left and ${Math.round(m.at.y * 100)}% from the top of the photo.`;
  }
  return text + ' Measure the plate, bowl or glass and the food against it, and treat it as the main scale cue.';
}

/** The text block that follows the image in the user turn. */
export function userText(
  note: string | undefined,
  purpose: AnalysisPurpose = 'log',
  extras: { geometry?: PortionGeometry; reference?: MarkedReference; lookForReference?: boolean } = {},
): string {
  const parts = [
    purpose === 'check'
      ? "I'm deciding whether to have this. Analyse the photo, return the ingredient breakdown, and assess it."
      : 'Analyse this photo of a meal or a drink and return the ingredient breakdown.',
  ];
  if (extras.geometry) {
    parts.push(depthText(extras.geometry));
  } else if (extras.reference) {
    parts.push('No depth measurements are available for this photo.');
  } else {
    parts.push('No depth measurements are available for this photo, so size portions from visual cues alone.');
    if (extras.lookForReference) {
      parts.push('If a bank card (85.6 × 54 mm) or a coin is in the photo, use its known size as the main scale reference.');
    }
  }
  if (extras.reference) parts.push(referenceText(extras.reference));
  const trimmed = note?.trim() ?? '';
  if (trimmed) parts.push(`Note from the user about this meal or drink:\n${trimmed}`);
  return parts.join('\n\n');
}

export function depthText(g: PortionGeometry): string {
  const lines = [
    g.source === 'webxr'
      ? "Depth measurements for this photo, taken with the phone's AR depth sensing (ARCore). They are rougher than LiDAR, perhaps 20 to 30 percent:"
      : g.source === 'server'
        ? `Depth estimated from this photo alone by a depth model on the server (no depth sensor). Treat it as rough, perhaps 20 to 30 percent off, and weigh it against what you can see; if it clearly contradicts the photo, trust the photo.${g.calibrated ? ' It has already been scaled to the scale reference the user marked, so do not rescale it again.' : ''}`
        : 'LiDAR measurements for this photo, taken on the phone:',
  ];
  lines.push(`- The camera was ${fmt(g.cameraDistanceCm)} cm from the table surface, tilted ${fmt(g.tiltDegrees)} degrees away from looking straight down.`);
  if (g.sceneWidthCm > 0 && g.sceneHeightCm > 0) {
    lines.push(`- At the table surface the photo spans about ${fmt(g.sceneWidthCm)} cm across and ${fmt(g.sceneHeightCm)} cm top to bottom.`);
  }
  if (g.raisedAreaCm2 > 0) {
    lines.push(`- Everything standing more than ${fmt(RAISED_THRESHOLD_CM * 10)} mm above the table (food together with its plate, bowl, cutlery and glasses) covers about ${fmt(g.raisedAreaCm2)} cm², reaches ${fmt(g.maxHeightCm)} cm at its highest, and encloses about ${fmt(g.raisedVolumeMl)} mL between its top surface and the table.`);
  } else {
    lines.push(`- Nothing in view stands more than ${fmt(RAISED_THRESHOLD_CM * 10)} mm above the flat surface the sensor found, so the food is flat or the surface found was the plate itself.`);
  }
  const rows = g.heightGridCm.length;
  const cols = g.heightGridCm[0]?.length ?? 0;
  if (rows > 0 && cols > 0) {
    lines.push(`- Height above the table in cm on a ${rows}-row by ${cols}-column grid laid over the photo (first row is the top of the photo, first value in a row is the left edge, "?" means no reading):`);
    for (const row of g.heightGridCm) lines.push('  ' + row.map((v) => (v < 0 ? '?' : fmt(v))).join(' '));
  }
  return lines.join('\n');
}

function fmt(value: number): string {
  return value === Math.round(value) ? String(Math.round(value)) : value.toFixed(1);
}
