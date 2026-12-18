import { depthBadge } from '../core/serverDepth';
import { useEffect, useRef, useState } from 'react';
import { type Ingredient, short, totalGrams, totals } from '../core/nutrition';
import { referenceDescription } from '../core/prompts';
import { removeEntry, saveEntry } from '../lib/logging';
import { type Meal } from '../store/db';
import { glucoseAround, useHealth } from '../store/health';
import { useSettings } from '../store/settings';
import { LineChart } from './charts';
import {
  ConfidenceTag, DepthSummary, DrinkFacts, HeightMapOverlay, IngredientRow, MoreNutrients, Row, Section, Sheet, Tag, TotalsCard,
} from './components';

/** A logged meal or drink. Amounts stay editable so a portion can be corrected later. */
export function MealDetail({ meal, onClose }: { meal: Meal; onClose: () => void }) {
  const [draft, setDraft] = useState<Meal>(meal);
  const [showHeightMap, setShowHeightMap] = useState(false);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const health = useHealth();
  const { healthEnabled } = useSettings();
  const savedRef = useRef(JSON.stringify(meal));

  // Each change is saved straight away, so closing the tab can't lose it.
  useEffect(() => {
    const text = JSON.stringify(draft);
    if (text === savedRef.current) return;
    const timer = setTimeout(() => {
      savedRef.current = text;
      void saveEntry(draft, 'Saving your change');
    }, 400);
    return () => clearTimeout(timer);
  }, [draft]);

  const items = draft.items;
  const t = totals(items);
  const noun = draft.kind === 'drink' ? 'Drink' : 'Meal';
  const setItems = (next: Ingredient[]) => setDraft({ ...draft, items: next });
  void health;
  const glucose = healthEnabled ? glucoseAround(draft.date) : undefined;

  return (
    <Sheet title={noun} onClose={onClose} left={<button className="bar-button" onClick={onClose}>‹ Back</button>}>
      {draft.photo && (
        <div className="photo-frame">
          <div className="photo-wrap">
            <img src={draft.photo} alt={`${noun} photo`} />
            {showHeightMap && draft.geometry && <HeightMapOverlay geometry={draft.geometry} />}
          </div>
        </div>
      )}
      <Section>
        <input className="title-input" value={draft.dishName} aria-label={`${noun} name`} onChange={(e) => setDraft({ ...draft, dishName: e.target.value })} />
        {draft.summary && <p className="muted">{draft.summary}</p>}
        <div className="tags">
          <ConfidenceTag value={draft.confidence} />
          {(draft.photo || draft.geometry) && <Tag tint={draft.geometry ? 'green' : 'gray'}>{depthBadge(draft.geometry)}</Tag>}
          {draft.reference && <Tag tint="green">Scale reference</Tag>}
          {draft.isSample && <Tag tint="purple">Sample data</Tag>}
        </div>
        <Row label="Logged" value={new Date(draft.date).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })} />
      </Section>
      <Section>
        <TotalsCard totals={t} grams={draft.kind === 'drink' ? undefined : totalGrams(items)} />
      </Section>
      {items.some((i) => i.drink) && (
        <Section title="Drink">
          <DrinkFacts items={items} />
        </Section>
      )}
      {t.hasDetail && (
        <Section footer="These come from typical values for each ingredient and are rougher than the calories and macros.">
          <MoreNutrients totals={t} />
        </Section>
      )}
      {glucose && (
        <Section title="Blood glucose around this meal" footer="From Apple Health, half an hour before to three hours after. Kept in this browser only.">
          <LineChart points={glucose.map((p) => ({ x: p.date, y: p.value }))} marker={draft.date} markerLabel="Meal" height={160} />
          <p className="muted small">Peak {short(Math.max(...glucose.map((p) => p.value)))} {glucose[0].unit}</p>
        </Section>
      )}
      <Section title={draft.kind === 'drink' ? 'Amount' : `Ingredients (${items.length})`}>
        {items.map((item, index) => (
          <IngredientRow
            key={item.id}
            item={item}
            onChange={(i) => setItems(items.map((x, k) => (k === index ? i : x)))}
            onRemove={items.length > 1 ? () => setItems(items.filter((_, k) => k !== index)) : undefined}
          />
        ))}
      </Section>
      {(draft.portionNotes || draft.geometry || draft.reference) && (
        <Section title="How portions were sized">
          {draft.portionNotes && <p>{draft.portionNotes}</p>}
          {draft.reference && <p className="muted small">Scaled against {referenceDescription(draft.reference.reference)}.</p>}
          {draft.geometry && (
            <>
              <DepthSummary geometry={draft.geometry} />
              <label className="toggle-row">
                <span>Show height map on photo</span>
                <input type="checkbox" checked={showHeightMap} onChange={(e) => setShowHeightMap(e.target.checked)} />
              </label>
            </>
          )}
        </Section>
      )}
      <Section>
        <button className="link-button destructive" onClick={() => setConfirmDelete(true)}>Delete {noun}</button>
      </Section>
      {confirmDelete && (
        <div className="alert" role="alertdialog">
          <div className="alert-box">
            <h3>Delete this {noun.toLowerCase()} from your log?</h3>
            <button
              className="destructive-button"
              onClick={async () => {
                if (await removeEntry(meal, `Deleting this ${noun.toLowerCase()}`)) onClose();
                else setConfirmDelete(false);
              }}
            >
              Delete {noun}
            </button>
            <button className="secondary" onClick={() => setConfirmDelete(false)}>Cancel</button>
          </div>
        </div>
      )}
    </Sheet>
  );
}
