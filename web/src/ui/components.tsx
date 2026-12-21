import { useEffect, useState, type ReactNode } from 'react';
import { RAISED_THRESHOLD_CM, type PortionGeometry } from '../core/depth';
import { alcoholText, Volume, resolveUnit } from '../core/drinks';
import { RATING_LABEL, type DayFit } from '../core/foodCheck';
import { amountUnit, CONFIDENCE_LABEL, type Confidence, type HealthAssessment, type Ingredient, itemNutrients, type Nutrients, short, totals, whole } from '../core/nutrition';
import { useSettings } from '../store/settings';

export const COLORS = { protein: '#e84d5c', carbs: '#f29429', fat: '#5973e6', water: '#2999eb' };

export function Tag({ children, tint = 'gray' }: { children: ReactNode; tint?: string }) {
  return <span className={`tag tag-${tint}`}>{children}</span>;
}

export function ConfidenceTag({ value }: { value: Confidence }) {
  return <Tag tint={value === 'low' ? 'red' : value === 'medium' ? 'amber' : 'green'}>{CONFIDENCE_LABEL[value]}</Tag>;
}

export function Section({ title, footer, children, className }: { title?: ReactNode; footer?: ReactNode; children: ReactNode; className?: string }) {
  return (
    <section className={`section ${className ?? ''}`}>
      {title && <h3 className="section-title">{title}</h3>}
      <div className="card">{children}</div>
      {footer && <p className="section-footer">{footer}</p>}
    </section>
  );
}

export function Row({ label, value, sub, className }: { label: ReactNode; value?: ReactNode; sub?: ReactNode; className?: string }) {
  return (
    <div className={`row ${className ?? ''}`}>
      <div className="row-label">
        <div>{label}</div>
        {sub && <div className="muted small">{sub}</div>}
      </div>
      {value !== undefined && <div className="row-value">{value}</div>}
    </div>
  );
}

export function MacroBar({ totals: t }: { totals: Nutrients }) {
  const protein = t.proteinG * 4, carbs = t.carbsG * 4, fat = t.fatG * 9;
  const sum = Math.max(protein + carbs + fat, 0.001);
  return (
    <div className="macro-bar" aria-hidden>
      <span style={{ flex: protein / sum, background: COLORS.protein }} />
      <span style={{ flex: carbs / sum, background: COLORS.carbs }} />
      <span style={{ flex: fat / sum, background: COLORS.fat }} />
    </div>
  );
}

export function MacroStat({ label, grams, color }: { label: string; grams: number; color: string }) {
  return (
    <div className="macro-stat">
      <span className="macro-swatch" style={{ background: color }} />
      <div>
        <div className="strong">{whole(grams)} g</div>
        <div className="muted small">{label}</div>
      </div>
    </div>
  );
}

export function MinorStat({ label, value }: { label: string; value: string }) {
  return (
    <span className="minor-stat">
      <span className="muted">{label}</span> {value}
    </span>
  );
}

export function Macros({ totals: t }: { totals: Nutrients }) {
  return (
    <div className="spread">
      <MacroStat label="Protein" grams={t.proteinG} color={COLORS.protein} />
      <MacroStat label="Carbs" grams={t.carbsG} color={COLORS.carbs} />
      <MacroStat label="Fat" grams={t.fatG} color={COLORS.fat} />
    </div>
  );
}

/** Calories, the three macros and the smaller figures. */
export function TotalsCard({ totals: t, grams }: { totals: Nutrients; grams?: number }) {
  return (
    <div className="totals">
      <div className="totals-head">
        <span className="big-number">{whole(t.kcal)}</span>
        <span className="muted">kcal</span>
        <span className="spacer" />
        {grams !== undefined && <span className="muted small">{whole(grams)} g total</span>}
      </div>
      <MacroBar totals={t} />
      <Macros totals={t} />
      <hr />
      <div className="spread small">
        <MinorStat label="Fibre" value={`${short(t.fiberG)} g`} />
        <MinorStat label="Sugar" value={`${short(t.sugarG)} g`} />
        <MinorStat label="Sodium" value={`${whole(t.sodiumMg)} mg`} />
      </div>
    </div>
  );
}

/** The finer breakdown, folded away by default. */
export function MoreNutrients({ totals: t }: { totals: Nutrients }) {
  const rows: [string, number, string][] = [
    ['Saturated fat', t.saturatedFatG, 'g'], ['Monounsaturated fat', t.monoFatG, 'g'], ['Polyunsaturated fat', t.polyFatG, 'g'],
    ['Cholesterol', t.cholesterolMg, 'mg'], ['Potassium', t.potassiumMg, 'mg'], ['Calcium', t.calciumMg, 'mg'], ['Iron', t.ironMg, 'mg'],
    ['Magnesium', t.magnesiumMg, 'mg'], ['Zinc', t.zincMg, 'mg'], ['Vitamin A', t.vitaminAMcg, 'µg'], ['Vitamin C', t.vitaminCMg, 'mg'],
    ['Vitamin D', t.vitaminDMcg, 'µg'], ['Vitamin B12', t.vitaminB12Mcg, 'µg'], ['Folate', t.folateMcg, 'µg'], ['Caffeine', t.caffeineMg, 'mg'],
    ['Alcohol', t.alcoholG, 'g'], ['Water', t.waterMl, 'mL'],
  ];
  return (
    <details className="more">
      <summary>More nutrients</summary>
      {rows.map(([label, value, unit]) => (
        <Row key={label} label={label} value={`${value >= 10 ? whole(value) : short(value)} ${unit}`} />
      ))}
    </details>
  );
}

/** What a drink adds up to. Shown for anything that contains a drink. */
export function DrinkFacts({ items }: { items: Ingredient[] }) {
  const unit = resolveUnit(useSettings().volumeUnit);
  const drinks = items.filter((i) => i.drink);
  const t = totals(drinks);
  return (
    <>
      <Row label="Volume" value={Volume.text(unit, drinks.reduce((s, i) => s + i.grams, 0))} />
      <Row label="Counts toward water" value={Volume.text(unit, t.hydrationMl)} />
      <Row label="Caffeine" value={`${whole(t.caffeineMg)} mg`} />
      <Row label="Sugar" value={`${short(t.sugarG)} g`} />
      {t.alcoholG > 0 && <Row label="Alcohol" value={alcoholText(t.alcoholG)} />}
    </>
  );
}

/**
 * Whole-number entry. Focusing clears the field and shows the old value as a
 * placeholder, so typing replaces it; leaving it empty keeps the old one.
 */
export function GramsField({ value, onChange, label }: { value: number; onChange: (v: number) => void; label: string }) {
  const [text, setText] = useState(String(Math.round(value)));
  const [focused, setFocused] = useState(false);
  useEffect(() => {
    if (!focused) setText(String(Math.round(Math.max(0, Math.min(value, 9999)))));
  }, [value, focused]);
  return (
    <input
      className="grams"
      inputMode="numeric"
      aria-label={label}
      value={text}
      placeholder={String(Math.round(value))}
      onFocus={() => {
        setFocused(true);
        setText('');
      }}
      onBlur={() => setFocused(false)}
      onKeyDown={(e) => e.key === 'Enter' && (e.target as HTMLInputElement).blur()}
      onChange={(e) => {
        const digits = e.target.value.replace(/\D/g, '').slice(0, 4);
        setText(digits);
        if (digits !== '' && Number(digits) !== value) onChange(Number(digits));
      }}
    />
  );
}

/** One ingredient with an editable amount. Calories follow the amount. */
export function IngredientRow({ item, onChange, onRemove }: { item: Ingredient; onChange: (i: Ingredient) => void; onRemove?: () => void }) {
  const n = itemNutrients(item);
  return (
    <div className="row ingredient">
      <div className="row-label">
        <div className="strong">
          {item.name} {item.visibility === 'inferred' && <Tag tint="orange">assumed</Tag>}
        </div>
        <div className="muted small">P {whole(n.proteinG)} · C {whole(n.carbsG)} · F {whole(n.fatG)} g</div>
        {item.note && <div className="faint small">{item.note}</div>}
      </div>
      <div className="ingredient-amount">
        <div>
          <GramsField
            value={item.grams}
            label={item.drink ? `${item.name} volume in millilitres` : `${item.name} weight in grams`}
            onChange={(grams) => onChange({ ...item, grams })}
          />{' '}
          <span className="muted">{amountUnit(item)}</span>
        </div>
        <div className="muted small strong">{whole(n.kcal)} kcal</div>
      </div>
      {onRemove && (
        <button className="icon-button remove" aria-label={`Remove ${item.name}`} onClick={onRemove}>
          ✕
        </button>
      )}
    </div>
  );
}

const RATING_ICON = { healthy: '✔', moderate: '=', lessHealthy: '!' };

export function VerdictCard({ assessment }: { assessment: HealthAssessment }) {
  return (
    <div className="verdict">
      <div className={`verdict-rating rating-${assessment.rating}`} data-testid="verdict-rating">
        <span className="verdict-icon">{RATING_ICON[assessment.rating]}</span> {RATING_LABEL[assessment.rating]}
      </div>
      {assessment.headline && <p>{assessment.headline}</p>}
      {(assessment.positives.length > 0 || assessment.concerns.length > 0) && <hr />}
      {assessment.positives.map((p) => <Point key={p} text={p} symbol="+" tint="green" />)}
      {assessment.concerns.map((p) => <Point key={p} text={p} symbol="!" tint="orange" />)}
    </div>
  );
}

export function Point({ text, symbol, tint }: { text: string; symbol: string; tint: string }) {
  return (
    <div className="point">
      <span className={`point-symbol tint-${tint}`}>{symbol}</span>
      <span>{text}</span>
    </div>
  );
}

export function DayFitRows({ fit }: { fit: DayFit }) {
  return (
    <>
      <Row label="This food" value={`${whole(fit.kcal)} kcal · ${whole(fit.shareOfBudget * 100)}% of your day`} />
      <Row label="Left today before it" value={`${whole(Math.max(0, fit.leftBeforeKcal))} kcal`} />
      {fit.fits ? (
        <Row label="Left if you have it" value={`${whole(fit.leftAfterKcal)} kcal`} />
      ) : (
        <Row className="tint-orange" label="Over your goal by" value={`${whole(-fit.leftAfterKcal)} kcal`} />
      )}
    </>
  );
}

/** The depth measurements behind a portion estimate. */
export function DepthSummary({ geometry: g }: { geometry: PortionGeometry }) {
  return (
    <>
      <Row label="Camera to table" value={`${short(g.cameraDistanceCm)} cm`} />
      {g.sceneWidthCm > 0 && <Row label="Photo covers" value={`${whole(g.sceneWidthCm)} × ${whole(g.sceneHeightCm)} cm`} />}
      <Row label="Tallest point" value={`${short(g.maxHeightCm)} cm`} />
      <Row label={`Volume above table (over ${RAISED_THRESHOLD_CM * 10} mm)`} value={`${whole(g.raisedVolumeMl)} mL`} />
    </>
  );
}

export const depthLabel = (g: PortionGeometry) => (g.source === 'webxr' ? 'Depth sized' : 'LiDAR sized');

/** Draws the height grid over the photo: warmer and more opaque means taller. */
export function HeightMapOverlay({ geometry }: { geometry: PortionGeometry }) {
  const grid = geometry.heightGridCm;
  const peak = Math.max(geometry.maxHeightCm, 1);
  const cols = grid[0]?.length ?? 0;
  return (
    <div className="heightmap" style={{ gridTemplateColumns: `repeat(${cols}, 1fr)` }} aria-hidden>
      {grid.flatMap((row, r) =>
        row.map((value, c) => {
          const level = Math.min(1, Math.max(0, value) / peak);
          const hue = 216 - 216 * level;
          return (
            <div key={`${r}-${c}`} style={{ background: `hsla(${hue}, 90%, 50%, ${value <= 0.2 ? 0.08 : 0.25 + 0.4 * level})` }}>
              {value >= 0.5 ? short(value) : ''}
            </div>
          );
        }),
      )}
    </div>
  );
}

/** A full-screen sheet with a title bar, like the iOS modal sheets. */
/** A modal sheet: fixed header, a body that scrolls on its own, and an optional footer (such as a Log button) kept outside the scroll so it never covers content. */
export function Sheet({ title, left, right, children, footer, onClose }: { title: string; left?: ReactNode; right?: ReactNode; children: ReactNode; footer?: ReactNode; onClose?: () => void }) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && onClose?.();
    window.addEventListener('keydown', onKey);
    document.body.classList.add('sheet-open');
    return () => {
      window.removeEventListener('keydown', onKey);
      document.body.classList.remove('sheet-open');
    };
  }, [onClose]);
  return (
    <div className="sheet-backdrop" role="dialog" aria-modal aria-label={title}>
      <div className="sheet">
        <header className="sheet-bar">
          <div className="sheet-side">{left}</div>
          <h2>{title}</h2>
          <div className="sheet-side right">{right}</div>
        </header>
        <div className={`sheet-body ${footer ? 'has-footer' : ''}`}>{children}</div>
        {footer && <footer className="sheet-footer">{footer}</footer>}
      </div>
    </div>
  );
}

/** A dropdown of actions, like the iOS menus behind the Log a Meal and Check Food buttons. */
export function ActionMenu({ label, className, items }: { label: ReactNode; className?: string; items: { label: string; icon?: string; onSelect: () => void; testId?: string }[] }) {
  const [open, setOpen] = useState(false);
  return (
    <div className="action-menu">
      <button className={className} onClick={() => setOpen((o) => !o)} aria-expanded={open}>
        {label}
      </button>
      {open && (
        <>
          <div className="menu-scrim" onClick={() => setOpen(false)} />
          <div className="menu-pop" role="menu">
            {items.map((i) => (
              <button
                key={i.label}
                role="menuitem"
                data-testid={i.testId}
                onClick={() => {
                  setOpen(false);
                  i.onSelect();
                }}
              >
                <span className="menu-icon">{i.icon}</span> {i.label}
              </button>
            ))}
          </div>
        </>
      )}
    </div>
  );
}
