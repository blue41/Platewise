import type { PortionGeometry } from '../core/depth';
import type { AnalysisPurpose } from '../core/foodCheck';

/**
 * LiDAR photos on iPhone. Safari can't reach the LiDAR sensor, so the web app
 * opens the Platewise iOS app (platewise://capture), which takes the photo
 * with LiDAR, measures it with the same code as always, and opens this page
 * again with the photo and measurements after `#lidar=`. What follows `#` is
 * never sent to a server.
 */

export const isIPhone = () =>
  /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);

/** Running from the Home Screen. iOS opens links in Safari, which has its own storage, so the handoff can't come back here. */
export const isStandalone = () =>
  (navigator as Navigator & { standalone?: boolean }).standalone === true || matchMedia('(display-mode: standalone)').matches;

const dayText = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

export function captureUrl(purpose: AnalysisPurpose, day: Date): string {
  const back = new URL(location.pathname, location.origin);
  back.searchParams.set('handoff', purpose);
  back.searchParams.set('day', dayText(day));
  return `platewise://capture?return=${encodeURIComponent(back.href)}`;
}

export interface LidarHandoff {
  image: string;
  geometry?: PortionGeometry;
  purpose: AnalysisPurpose;
  day?: Date;
}

/** Reads a handoff from the address, if there is one, and tidies the address. */
export function takeHandoff(): LidarHandoff | undefined {
  if (!location.hash.startsWith('#lidar=')) return undefined;
  const params = new URLSearchParams(location.search);
  const encoded = location.hash.slice('#lidar='.length);
  const purpose = params.get('handoff');
  const dayParam = params.get('day');
  params.delete('handoff');
  params.delete('day');
  history.replaceState(null, '', location.pathname + (params.size ? `?${params}` : ''));
  const base64 = encoded.replace(/-/g, '+').replace(/_/g, '/');
  const json = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(base64 + '='.repeat((4 - (base64.length % 4)) % 4)), (c) => c.charCodeAt(0))));
  if (typeof json.photo !== 'string') throw new Error('The photo was missing.');
  const [y, m, d] = (dayParam ?? '').split('-').map(Number);
  return {
    image: `data:image/jpeg;base64,${json.photo}`,
    geometry: json.geometry ? { ...json.geometry, source: 'lidar' } : undefined,
    purpose: purpose === 'check' ? 'check' : 'log',
    day: y && m && d ? new Date(y, m - 1, d) : undefined,
  };
}
