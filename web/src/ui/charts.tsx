/** Small SVG charts in place of Swift Charts. */

export interface Bar {
  label: string;
  value: number;
  color: string;
  /** A tick across the bar's column, e.g. calories burned. */
  tick?: number;
}

export function BarChart({ bars, goal, height = 200, ariaLabel }: { bars: Bar[]; goal?: number; height?: number; ariaLabel: string }) {
  const W = 340, H = height, top = 18, bottom = 22, left = 34;
  const max = Math.max(1, goal ?? 0, ...bars.map((b) => Math.max(b.value, b.tick ?? 0))) * 1.1;
  const y = (v: number) => top + (H - top - bottom) * (1 - v / max);
  const slot = (W - left) / Math.max(bars.length, 1);
  const ticks = niceTicks(max);
  return (
    <svg viewBox={`0 0 ${W} ${H}`} className="chart" role="img" aria-label={ariaLabel}>
      {ticks.map((t) => (
        <g key={t}>
          <line x1={left} x2={W} y1={y(t)} y2={y(t)} className="grid" />
          <text x={left - 4} y={y(t) + 3} className="axis" textAnchor="end">{t >= 1000 ? `${t / 1000}k` : t}</text>
        </g>
      ))}
      {bars.map((b, i) => {
        const x = left + i * slot + slot * 0.18;
        const w = slot * 0.64;
        return (
          <g key={i}>
            <rect x={x} y={y(Math.max(0, b.value))} width={w} height={Math.max(0, y(0) - y(Math.max(0, b.value)))} rx={4} fill={b.color}>
              <title>{`${b.label}: ${Math.round(b.value)}`}</title>
            </rect>
            {b.tick !== undefined && <rect x={x - 2} y={y(b.tick) - 1.5} width={w + 4} height={3} className="tick" />}
            <text x={x + w / 2} y={H - 6} className="axis" textAnchor="middle">{b.label}</text>
          </g>
        );
      })}
      {goal !== undefined && (
        <g>
          <line x1={left} x2={W} y1={y(goal)} y2={y(goal)} className="goal" />
          <text x={W - 2} y={y(goal) - 4} className="axis" textAnchor="end">Goal</text>
        </g>
      )}
    </svg>
  );
}

export function LineChart({ points, marker, markerLabel, height = 160 }: { points: { x: number; y: number }[]; marker?: number; markerLabel?: string; height?: number }) {
  if (points.length === 0) return null;
  const W = 340, H = height, pad = 24;
  const xs = points.map((p) => p.x), ys = points.map((p) => p.y);
  const minX = Math.min(...xs, marker ?? Infinity), maxX = Math.max(...xs, marker ?? -Infinity);
  let minY = Math.min(...ys), maxY = Math.max(...ys);
  if (minY === maxY) { minY -= 1; maxY += 1; }
  const span = maxY - minY;
  minY -= span * 0.1; maxY += span * 0.1;
  const x = (v: number) => pad + (W - 2 * pad) * (maxX === minX ? 0.5 : (v - minX) / (maxX - minX));
  const y = (v: number) => pad / 2 + (H - pad * 1.5) * (1 - (v - minY) / (maxY - minY));
  const path = points.map((p, i) => `${i ? 'L' : 'M'}${x(p.x).toFixed(1)},${y(p.y).toFixed(1)}`).join(' ');
  return (
    <svg viewBox={`0 0 ${W} ${H}`} className="chart" role="img" aria-label="Line chart">
      <text x={2} y={y(maxY - span * 0.1) + 3} className="axis">{round(maxY - span * 0.1)}</text>
      <text x={2} y={y(minY + span * 0.1) + 3} className="axis">{round(minY + span * 0.1)}</text>
      {marker !== undefined && (
        <g>
          <line x1={x(marker)} x2={x(marker)} y1={4} y2={H - pad} className="goal" />
          <text x={x(marker) + 3} y={12} className="axis">{markerLabel}</text>
        </g>
      )}
      <path d={path} className="line" />
      {points.map((p, i) => <circle key={i} cx={x(p.x)} cy={y(p.y)} r={3} className="dot" />)}
    </svg>
  );
}

const round = (v: number) => Math.round(v * 10) / 10;

function niceTicks(max: number): number[] {
  const raw = max / 4;
  const mag = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 2.5, 5, 10].map((m) => m * mag).find((s) => s >= raw) ?? raw;
  const out: number[] = [];
  for (let v = step; v < max; v += step) out.push(Math.round(v * 100) / 100);
  return out;
}
