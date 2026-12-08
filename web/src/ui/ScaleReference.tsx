import { COINS, type CoinId, type MarkedReference, type ScaleReference } from '../core/prompts';

type Kind = 'none' | ScaleReference['kind'];

/**
 * Picks an object of known size in the photo, for portion sizing without a
 * depth sensor, and marks where it is with a tap on the photo.
 */
export function ScaleReferencePicker({ value, onChange }: { value?: MarkedReference; onChange: (v?: MarkedReference) => void }) {
  const kind: Kind = value?.reference.kind ?? 'none';
  const set = (reference?: ScaleReference) => onChange(reference ? { reference, at: value?.at } : undefined);
  return (
    <div className="scale-ref">
      <div className="chips" role="radiogroup" aria-label="Scale reference">
        {([
          ['none', 'None'],
          ['card', 'Bank card'],
          ['coin', 'Coin'],
          ['plate', 'Plate size'],
          ['custom', 'Other'],
        ] as [Kind, string][]).map(([k, label]) => (
          <button
            key={k}
            role="radio"
            aria-checked={kind === k}
            className={`chip ${kind === k ? 'on' : ''}`}
            onClick={() => {
              if (k === 'none') set(undefined);
              else if (k === 'card') set({ kind: 'card' });
              else if (k === 'coin') set({ kind: 'coin', coin: 'loonie' });
              else if (k === 'plate') set({ kind: 'plate', diameterCm: 27 });
              else set({ kind: 'custom', label: '', sizeCm: 10 });
            }}
          >
            {label}
          </button>
        ))}
      </div>
      {value?.reference.kind === 'coin' && (
        <select value={value.reference.coin} onChange={(e) => set({ kind: 'coin', coin: e.target.value as CoinId })} aria-label="Which coin">
          {Object.entries(COINS).map(([id, c]) => (
            <option key={id} value={id}>
              {c.label} ({c.mm} mm)
            </option>
          ))}
        </select>
      )}
      {value?.reference.kind === 'plate' && (
        <label className="inline-field">
          Plate diameter
          <input type="number" min={5} max={60} step={0.5} value={value.reference.diameterCm}
            onChange={(e) => set({ kind: 'plate', diameterCm: Number(e.target.value) || 0 })} /> cm
        </label>
      )}
      {value?.reference.kind === 'custom' && (
        <div className="inline-fields">
          <input placeholder="What is it? e.g. fork" value={value.reference.label} aria-label="Reference object"
            onChange={(e) => value.reference.kind === 'custom' && set({ ...value.reference, label: e.target.value })} />
          <label className="inline-field">
            Length
            <input type="number" min={1} max={100} step={0.5} value={value.reference.sizeCm}
              onChange={(e) => value.reference.kind === 'custom' && set({ ...value.reference, sizeCm: Number(e.target.value) || 0 })} /> cm
          </label>
        </div>
      )}
      <p className="muted small">
        {value
          ? value.at
            ? 'Marked on the photo. Tap the photo again to move the mark.'
            : 'Tap the object on the photo to show Claude where it is (optional).'
          : 'No depth sensor here, so put a card, a coin or a plate of known size in the shot for better portion sizes.'}
      </p>
    </div>
  );
}
