import { REFERENCE_LABEL_MAX_CHARS } from '../core/prompts';
import { COINS, type CoinId, type MarkedReference, type ScaleReference } from '../core/prompts';
import { updateSettings, useSettings } from '../store/settings';

type Kind = 'none' | ScaleReference['kind'];

/**
 * Picks an object of known size in the photo, for portion sizing without a
 * depth sensor, and marks where it is with a tap on the photo.
 */
export function ScaleReferencePicker({ value, onChange }: { value?: MarkedReference; onChange: (v?: MarkedReference) => void }) {
  const { plateCm } = useSettings();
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
              else if (k === 'plate') set({ kind: 'plate', diameterCm: plateCm || 27 });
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
            onChange={(e) => {
              const diameterCm = Number(e.target.value) || 0;
              set({ kind: 'plate', diameterCm });
              // Remembered as your usual plate, so it is set once.
              if (diameterCm >= 5 && diameterCm <= 60) updateSettings({ plateCm: diameterCm });
            }} /> cm
        </label>
      )}
      {value?.reference.kind === 'custom' && (
        <div className="inline-fields">
          <input placeholder="What is it? e.g. fork" value={value.reference.label} aria-label="Reference object" maxLength={REFERENCE_LABEL_MAX_CHARS}
            onChange={(e) => value.reference.kind === 'custom' && set({ ...value.reference, label: e.target.value })} />
          <label className="inline-field">
            Length
            <input type="number" min={1} max={100} step={0.5} value={value.reference.sizeCm}
              onChange={(e) => value.reference.kind === 'custom' && set({ ...value.reference, sizeCm: Number(e.target.value) || 0 })} /> cm
          </label>
        </div>
      )}
      {value?.reference.kind === 'plate' && (
        <p className="muted small">Remembered for next time. Measure straight across the plate, rim to rim.</p>
      )}
      <p className="muted small">
        {value
          ? value.at
            ? 'Marked on the photo. Tap the photo again to move the mark.'
            : 'Tap the object on the photo to show Claude where it is (optional).'
          : 'No depth for this photo. For better portions, pick your plate size or put a card or coin in the shot; Claude also uses a card or coin it spots by itself. On iPhone, Take Photo with LiDAR measures it with the Platewise app.'}
      </p>
    </div>
  );
}
