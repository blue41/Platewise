/**
 * Portion measurements from a depth map. A straight port of PlateCore's
 * DepthGeometry.swift; on the web the depth map comes from WebXR depth sensing.
 */

/** A depth map with the pinhole intrinsics needed to turn it into 3D points. */
export interface DepthFrame {
  width: number;
  height: number;
  /** Distance along the optical axis in metres, row-major. Non-finite or <= 0 means no reading. */
  depths: ArrayLike<number>;
  fx: number;
  fy: number;
  cx: number;
  cy: number;
}

export type ImageRotation = 'none' | 'cw90' | 'half' | 'ccw90';

/** Real-world measurements of the scene, worked out on the device. */
export interface PortionGeometry {
  cameraDistanceCm: number;
  tiltDegrees: number;
  sceneWidthCm: number;
  sceneHeightCm: number;
  raisedAreaCm2: number;
  maxHeightCm: number;
  raisedVolumeMl: number;
  /** Height above the table in cm on a coarse grid matching the photo; -1 means no reading. */
  heightGridCm: number[][];
  depthCoverage: number;
  /** Where the depth came from, for the label shown with the meal. */
  source?: 'lidar' | 'webxr' | 'server';
  /** Server depth only: scaled to the scale reference the user marked. */
  calibrated?: boolean;
}

export const RAISED_THRESHOLD_CM = 0.6;
const INLIER_TOLERANCE = 0.006;
const RAISED_THRESHOLD = RAISED_THRESHOLD_CM / 100;
const MAX_FOOD_HEIGHT = 0.3;
const BELOW_TABLE_LIMIT = -0.02;

const round1 = (v: number) => Math.round(v * 10) / 10;

/** Small deterministic generator (SplitMix64) so plane fitting gives the same answer every run. */
function splitMix64(seed: bigint) {
  let state = seed;
  const mask = (1n << 64n) - 1n;
  return () => {
    state = (state + 0x9e3779b97f4a7c15n) & mask;
    let z = state;
    z = ((z ^ (z >> 30n)) * 0xbf58476d1ce4e5b9n) & mask;
    z = ((z ^ (z >> 27n)) * 0x94d049bb133111ebn) & mask;
    return z ^ (z >> 31n);
  };
}

function solve3x3(m: number[][], r: number[]): number[] | undefined {
  const det = (a: number[][]) =>
    a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) -
    a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0]) +
    a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]);
  const base = det(m);
  if (Math.abs(base) <= 1e-12) return undefined;
  return [0, 1, 2].map((column) => {
    const replaced = m.map((row, i) => row.map((v, j) => (j === column ? r[i] : v)));
    return det(replaced) / base;
  });
}

/** Rotates a row-major grid the same way the image is rotated to stand upright. */
export function rotateGrid(grid: number[][], rotation: ImageRotation): number[][] {
  const rows = grid.length;
  const cols = grid[0]?.length ?? 0;
  if (!rows || !cols) return grid;
  switch (rotation) {
    case 'none': return grid;
    case 'half': return [...grid].reverse().map((r) => [...r].reverse());
    case 'cw90': return Array.from({ length: cols }, (_, i) => Array.from({ length: rows }, (_, j) => grid[rows - 1 - j][i]));
    case 'ccw90': return Array.from({ length: cols }, (_, i) => Array.from({ length: rows }, (_, j) => grid[j][cols - 1 - i]));
  }
}

/** Fits the table plane and measures what stands on it. Undefined when the depth is too sparse or has no flat surface. */
export function estimatePortion(frame: DepthFrame, rotation: ImageRotation = 'none'): PortionGeometry | undefined {
  if (frame.width <= 8 || frame.height <= 8 || frame.depths.length !== frame.width * frame.height || frame.fx <= 0 || frame.fy <= 0) return undefined;

  // 1. Back-project a subsampled grid of pixels into camera space.
  const step = Math.max(1, Math.floor(Math.max(frame.width, frame.height) / 200));
  const xs: number[] = [], ys: number[] = [], zs: number[] = [], pixelX: number[] = [], pixelY: number[] = [];
  let sampled = 0;
  for (let y = 0; y < frame.height; y += step) {
    for (let x = 0; x < frame.width; x += step) {
      sampled++;
      const z = frame.depths[y * frame.width + x];
      if (!Number.isFinite(z) || z <= 0.08 || z >= 3) continue;
      xs.push(((x - frame.cx) / frame.fx) * z);
      ys.push(((y - frame.cy) / frame.fy) * z);
      zs.push(z);
      pixelX.push(x);
      pixelY.push(y);
    }
  }
  const count = xs.length;
  const coverage = count / Math.max(sampled, 1);
  if (count < 400 || coverage < 0.3) return undefined;

  // 2. RANSAC for the dominant plane, scored on a thinned set of points.
  const next = splitMix64(0x9e3779b97f4a7c15n);
  const big = BigInt(count);
  const scoreStride = Math.max(1, Math.floor(count / 4000));
  let best: [number, number, number, number] | undefined;
  let bestScore = 0;
  for (let n = 0; n < 240; n++) {
    const i = Number(next() % big), j = Number(next() % big), k = Number(next() % big);
    if (i === j || j === k || i === k) continue;
    const ax = xs[j] - xs[i], ay = ys[j] - ys[i], az = zs[j] - zs[i];
    const bx = xs[k] - xs[i], by = ys[k] - ys[i], bz = zs[k] - zs[i];
    let nx = ay * bz - az * by, ny = az * bx - ax * bz, nz = ax * by - ay * bx;
    const length = Math.hypot(nx, ny, nz);
    if (length <= 1e-9) continue;
    nx /= length; ny /= length; nz /= length;
    const d = -(nx * xs[i] + ny * ys[i] + nz * zs[i]);
    let score = 0;
    for (let p = 0; p < count; p += scoreStride) if (Math.abs(nx * xs[p] + ny * ys[p] + nz * zs[p] + d) < INLIER_TOLERANCE) score++;
    if (score > bestScore) { bestScore = score; best = [nx, ny, nz, d]; }
  }
  if (!best) return undefined;

  // 3. Refine with least squares z = a·x + b·y + c over the inliers.
  let sxx = 0, sxy = 0, sx = 0, syy = 0, sy = 0, sxz = 0, syz = 0, sz = 0, inliers = 0;
  for (let p = 0; p < count; p++) {
    if (Math.abs(best[0] * xs[p] + best[1] * ys[p] + best[2] * zs[p] + best[3]) >= INLIER_TOLERANCE) continue;
    const x = xs[p], y = ys[p], z = zs[p];
    sxx += x * x; sxy += x * y; sx += x; syy += y * y; sy += y; sxz += x * z; syz += y * z; sz += z;
    inliers++;
  }
  if (inliers / count < 0.15) return undefined;
  const solution = solve3x3([[sxx, sxy, sx], [sxy, syy, sy], [sx, sy, inliers]], [sxz, syz, sz]);
  if (!solution) return undefined;
  const [a, b, c] = solution;
  const norm = Math.sqrt(a * a + b * b + 1);
  let nx = a / norm, ny = b / norm, nz = -1 / norm, d = c / norm;
  if (d < 0) { nx = -nx; ny = -ny; nz = -nz; d = -d; }
  const tilt = (Math.acos(Math.min(1, Math.abs(nz))) * 180) / Math.PI;
  if (!(d > 0.05) || !(tilt < 75)) return undefined;

  // 4. Top-down height field on the plane.
  let ux = 1 - nx * nx, uy = -nx * ny, uz = -nx * nz;
  const ulen = Math.hypot(ux, uy, uz);
  ux /= ulen; uy /= ulen; uz /= ulen;
  const vx = ny * uz - nz * uy, vy = nz * ux - nx * uz, vz = nx * uy - ny * ux;
  const cell = Math.max(0.004, 2 * (d / frame.fx) * step);
  const cells = new Map<string, { sum: number; n: number }>();
  const wide = frame.width >= frame.height;
  const gridCols = wide ? 8 : 6, gridRows = wide ? 6 : 8;
  const gridSum = new Array(gridCols * gridRows).fill(0);
  const gridCount = new Array(gridCols * gridRows).fill(0);
  for (let p = 0; p < count; p++) {
    const x = xs[p], y = ys[p], z = zs[p];
    const h = nx * x + ny * y + nz * z + d;
    if (!(h > BELOW_TABLE_LIMIT && h < MAX_FOOD_HEIGHT)) continue;
    const qx = x - h * nx, qy = y - h * ny, qz = z - h * nz;
    const key = `${Math.floor((qx * ux + qy * uy + qz * uz) / cell)},${Math.floor((qx * vx + qy * vy + qz * vz) / cell)}`;
    const current = cells.get(key) ?? { sum: 0, n: 0 };
    cells.set(key, { sum: current.sum + h, n: current.n + 1 });
    const gc = Math.min(gridCols - 1, Math.floor((pixelX[p] * gridCols) / frame.width));
    const gr = Math.min(gridRows - 1, Math.floor((pixelY[p] * gridRows) / frame.height));
    gridSum[gr * gridCols + gc] += Math.max(0, h);
    gridCount[gr * gridCols + gc] += 1;
  }
  let raisedCells = 0, volume = 0, maxHeight = 0;
  for (const value of cells.values()) {
    const mean = value.sum / value.n;
    if (mean < RAISED_THRESHOLD) continue;
    raisedCells++;
    volume += mean * cell * cell;
    maxHeight = Math.max(maxHeight, mean);
  }

  // 5. How much table the photo covers.
  const hit = (px: number, py: number): [number, number, number] | undefined => {
    const rx = (px - frame.cx) / frame.fx, ry = (py - frame.cy) / frame.fy;
    const denominator = nx * rx + ny * ry + nz;
    if (!(denominator < -1e-6)) return undefined;
    const t = -d / denominator;
    return [rx * t, ry * t, t];
  };
  const distance = (p?: number[], q?: number[]) => (p && q ? Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]) : 0);
  const w = frame.width - 1, hh = frame.height - 1;
  let sceneWidth = distance(hit(0, hh / 2), hit(w, hh / 2));
  let sceneHeight = distance(hit(w / 2, 0), hit(w / 2, hh));
  if (rotation === 'cw90' || rotation === 'ccw90') [sceneWidth, sceneHeight] = [sceneHeight, sceneWidth];

  // 6. Coarse height grid aligned with the photo.
  const grid: number[][] = [];
  for (let r = 0; r < gridRows; r++) {
    const row: number[] = [];
    for (let col = 0; col < gridCols; col++) {
      const n = gridCount[r * gridCols + col];
      row.push(n === 0 ? -1 : round1((gridSum[r * gridCols + col] / n) * 100));
    }
    grid.push(row);
  }
  return {
    cameraDistanceCm: round1(d * 100),
    tiltDegrees: round1(tilt),
    sceneWidthCm: round1(sceneWidth * 100),
    sceneHeightCm: round1(sceneHeight * 100),
    raisedAreaCm2: Math.round(raisedCells * cell * cell * 10_000),
    maxHeightCm: round1(maxHeight * 100),
    raisedVolumeMl: Math.round(volume * 1_000_000),
    heightGridCm: rotateGrid(grid, rotation),
    depthCoverage: Math.round(coverage * 100) / 100,
  };
}
