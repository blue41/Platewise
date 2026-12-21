import { useMemo, useState } from 'react';
import { Alcohol, alcoholText, DRINK_KINDS, DRINK_LABEL, DRINK_PRESETS, drinkItem, hydrationFactor, resolveUnit, Volume } from '../core/drinks';
import { type DrinkKind, type Ingredient, itemNutrients, type Nutrients, nutrients, short, whole } from '../core/nutrition';
import type { Meal } from '../store/db';
import { logDrink } from '../lib/logging';
import { useSettings } from '../store/settings';
import { Row, Section, Sheet } from './components';

const CUSTOM = 'custom';

function NumberRow({ label, value, unit, onChange }: { label: string; value: number; unit: string; onChange: (v: number) => void }) {
  const [text, setText] = useState<string>();
  return (
    <label className="row number-row">
      <span className="row-label">{label}</span>
      <span className="row-value">
        <input
          inputMode="decimal"
          aria-label={label}
          value={text ?? String(Math.round(value * 10) / 10)}
          onFocus={(e) => e.target.select()}
          onChange={(e) => {
            setText(e.target.value);
            const v = Number(e.target.value.replace(',', '.'));
            if (Number.isFinite(v)) onChange(Math.max(0, v));
          }}
          onBlur={() => setText(undefined)}
        />{' '}
        <span className="muted">{unit}</span>
      </span>
    </label>
  );
}

/**
 * Logs a drink from a preset or by hand. Every figure can be changed before saving.
 * Reached from Advanced on the drink photo screen, where it opens on the drink just read.
 */
export function DrinkSheet({ day, onClose, starting, isSample = false, onSaved }: {
  day: Date;
  onClose: () => void;
  /** A drink to start from, as when coming from a photo. Starts on Custom with its own figures. */
  starting?: Ingredient;
  isSample?: boolean;
  onSaved?: (meal: Meal) => void;
}) {
  const unit = resolveUnit(useSettings().volumeUnit);
  const start = DRINK_PRESETS[2];
  const [presetId, setPresetId] = useState(starting ? CUSTOM : start.id);
  const [name, setName] = useState(starting?.name ?? start.name);
  const [kind, setKind] = useState<DrinkKind>(starting?.drink ?? start.kind);
  const [amount, setAmount] = useState(() => {
    const ml = starting?.grams ?? start.servingMl;
    return unit === 'ml' ? Math.round(ml) : Math.round(Volume.fromMl(unit, ml) * 10) / 10;
  });
  const [per100, setPer100] = useState<Nutrients>(starting?.per100g ?? start.per100Ml);
  const [abv, setAbv] = useState(Math.round(Alcohol.abvPercent((starting?.per100g ?? start.per100Ml).alcoholG) * 10) / 10);
  // For a drink, the hydration credit per 100 mL is its percentage.
  const [hydration, setHydration] = useState(starting ? starting.per100g.hydrationMl : hydrationFactor(start.kind) * 100);
  const [saving, setSaving] = useState(false);

  const pick = (id: string) => {
    setPresetId(id);
    const p = DRINK_PRESETS.find((x) => x.id === id);
    if (!p) {
      setName('');
      setKind('other');
      setPer100(nutrients());
      setAbv(0);
      setHydration(hydrationFactor('other') * 100);
      return;
    }
    setName(p.name);
    setKind(p.kind);
    setAmount(Math.round(Volume.fromMl(unit, p.servingMl) * 10) / 10);
    setPer100(p.per100Ml);
    setAbv(Math.round(Alcohol.abvPercent(p.per100Ml.alcoholG) * 10) / 10);
    setHydration(hydrationFactor(p.kind) * 100);
  };

  const item = useMemo(
    () => drinkItem(name.trim() || DRINK_LABEL[kind], kind, Volume.toMl(unit, amount), { ...per100, alcoholG: Alcohol.gramsPer100Ml(abv) }, hydration / 100),
    [name, kind, unit, amount, per100, abv, hydration],
  );
  const t = itemNutrients(item);
  const setValue = (key: keyof Nutrients) => (v: number) => setPer100((p) => ({ ...p, [key]: v }));

  return (
    <Sheet
      title="Log a Drink"
      onClose={onClose}
      left={<button className="bar-button" onClick={onClose}>Cancel</button>}
      right={
        <button
          className="bar-button strong"
          disabled={!(item.grams > 0) || saving}
          data-testid="save-drink"
          onClick={async () => {
            setSaving(true);
            const meal = await logDrink(item, day, { isSample });
            if (meal) {
              onSaved?.(meal);
              onClose();
            }
            setSaving(false);
          }}
        >
          Add
        </button>
      }
    >
      <Section footer="Pick a drink to fill in typical figures, then change anything that differs.">
        <label className="row">
          <span className="row-label">Drink</span>
          <select value={presetId} onChange={(e) => pick(e.target.value)} data-testid="drink-preset">
            {DRINK_PRESETS.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            <option value={CUSTOM}>Custom</option>
          </select>
        </label>
        <label className="row">
          <span className="row-label">Name</span>
          <input className="row-input" value={name} placeholder={DRINK_LABEL[kind]} onChange={(e) => setName(e.target.value)} />
        </label>
        <label className="row">
          <span className="row-label">Kind</span>
          <select value={kind} onChange={(e) => setKind(e.target.value as DrinkKind)}>
            {DRINK_KINDS.map((k) => <option key={k} value={k}>{DRINK_LABEL[k]}</option>)}
          </select>
        </label>
        <NumberRow label="Amount" value={amount} unit={Volume.symbol(unit)} onChange={setAmount} />
      </Section>
      <Section title="This drink">
        <Row label="Calories" value={`${whole(t.kcal)} kcal`} />
        <Row label="Sugar" value={`${short(t.sugarG)} g`} />
        <Row label="Caffeine" value={`${whole(t.caffeineMg)} mg`} />
        <Row label="Alcohol" value={t.alcoholG > 0 ? alcoholText(t.alcoholG) : 'None'} />
        <Row label="Counts toward water" value={Volume.text(unit, t.hydrationMl)} />
      </Section>
      <Section title="Per 100 mL">
        <NumberRow label="Calories" value={per100.kcal} unit="kcal" onChange={setValue('kcal')} />
        <NumberRow label="Carbs" value={per100.carbsG} unit="g" onChange={setValue('carbsG')} />
        <NumberRow label="Sugar" value={per100.sugarG} unit="g" onChange={setValue('sugarG')} />
        <NumberRow label="Protein" value={per100.proteinG} unit="g" onChange={setValue('proteinG')} />
        <NumberRow label="Fat" value={per100.fatG} unit="g" onChange={setValue('fatG')} />
        <NumberRow label="Caffeine" value={per100.caffeineMg} unit="mg" onChange={setValue('caffeineMg')} />
      </Section>
      <Section footer="How much of a drink counts toward your water goal is a rough convention: water counts in full, coffee and sugary drinks a little less, alcohol much less.">
        <NumberRow label="Alcohol" value={abv} unit="% ABV" onChange={setAbv} />
        <NumberRow label="Counts toward water" value={hydration} unit="%" onChange={(v) => setHydration(Math.min(100, v))} />
      </Section>
    </Sheet>
  );
}
