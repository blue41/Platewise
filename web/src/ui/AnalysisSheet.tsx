import { depthBadge, WITHOUT_DEPTH_NOTE } from '../core/serverDepth';
import { requestServerDepth, type DepthOutcome } from '../lib/serverDepth';
import { NOTE_MAX_CHARS } from '../core/prompts';
import { useCallback, useEffect, useRef, useState } from 'react';
import { ClaudeError } from '../core/errors';
import { dayFit } from '../core/foodCheck';
import { isDrinkOnly, type Ingredient, type MealAnalysis, totalGrams, totals, whole } from '../core/nutrition';
import type { MarkedReference } from '../core/prompts';
import { referenceDescription } from '../core/prompts';
import { carryOverWeights } from '../core/weightEdits';
import { analyze, forceDemo, isDemo, type MealDraft } from '../lib/analyzer';
import { downscale } from '../lib/image';
import { mealFromAnalysis, saveEntry } from '../lib/logging';
import { sameDay } from '../store/db';
import { getSettings, updateSettings } from '../store/settings';
import {
  ConfidenceTag, DayFitRows, DepthSummary, DrinkFacts, HeightMapOverlay, IngredientRow, MoreNutrients, Point,
  Row, Section, Sheet, Tag, TotalsCard, VerdictCard,
} from './components';
import { ScaleReferencePicker } from './ScaleReference';

type Phase =
  | { kind: 'prepare' }
  | { kind: 'analyzing' }
  | { kind: 'ready' }
  | { kind: 'notFood'; summary: string }
  | { kind: 'failed'; message: string; retryable: boolean };

const emptyAnalysis: MealAnalysis = { isFood: true, dishName: '', summary: '', confidence: 'medium', portionNotes: '', items: [] };

/**
 * Shows the photo while Claude analyses it, then lets the user correct the
 * ingredient list before saving. A food check shows a verdict and logs nothing unless asked.
 */
export function AnalysisSheet(props: {
  draft: MealDraft;
  day: Date;
  budgetKcal: number;
  loggedKcal: number;
  onClose: () => void;
  openSettings: () => void;
}) {
  const { draft, day } = props;
  const isCheck = draft.purpose === 'check';
  // Without depth, offer a scale reference before the first analysis.
  const [phase, setPhase] = useState<Phase>(draft.geometry || isDemo(draft) || forceDemo() ? { kind: 'analyzing' } : { kind: 'prepare' });
  const [analysis, setAnalysis] = useState<MealAnalysis>(emptyAnalysis);
  const [note, setNote] = useState('');
  // The last reference is pre-filled: most people photograph the same plates.
  const [reference, setReference] = useState<MarkedReference | undefined>(() => {
    const last = getSettings().lastReference;
    if (!last || draft.geometry || isDemo(draft)) return undefined;
    return { reference: last.kind === 'plate' ? { kind: 'plate', diameterCm: getSettings().plateCm || last.diameterCm } : last };
  });
  const [attempt, setAttempt] = useState(phase.kind === 'analyzing' ? 1 : 0);
  const [showHeightMap, setShowHeightMap] = useState(false);
  const baseline = useRef<Ingredient[]>([]);
  const shown = useRef<Ingredient[]>([]);
  const [keptEdits, setKeptEdits] = useState(0);
  const [lostEdits, setLostEdits] = useState<Ingredient[]>([]);
  const [assessedItems, setAssessedItems] = useState<Ingredient[]>([]);
  const [saveError, setSaveError] = useState<string>();
  const [saving, setSaving] = useState(false);
  const noteRef = useRef(note);
  noteRef.current = note;
  const referenceRef = useRef(reference);
  referenceRef.current = reference;
  shown.current = analysis.items;

  // Server depth for photos without LiDAR or AR depth. Started as soon as the
  // photo opens, so it runs while a scale reference is picked.
  const wantsServerDepth = !draft.geometry && !isDemo(draft) && !forceDemo() && getSettings().useDepth;
  const depthPrefetch = useRef<Promise<DepthOutcome> | undefined>(undefined);
  const depthFor = useRef<{ key: string; outcome: Promise<DepthOutcome> } | undefined>(undefined);
  const [serverDepth, setServerDepth] = useState<DepthOutcome>();
  useEffect(() => {
    if (wantsServerDepth && !depthPrefetch.current) depthPrefetch.current = requestServerDepth(draft.image);
  }, [wantsServerDepth, draft.image]);
  const depthOutcome = (ref?: MarkedReference): Promise<DepthOutcome> => {
    const key = ref?.at ? JSON.stringify(ref) : '';
    if (depthFor.current?.key === key) return depthFor.current.outcome;
    const outcome = key || !depthPrefetch.current ? requestServerDepth(draft.image, { reference: ref }) : depthPrefetch.current;
    depthFor.current = { key, outcome };
    return outcome;
  };
  const geometry = draft.geometry ?? serverDepth?.geometry;

  useEffect(() => {
    if (attempt === 0) return;
    let cancelled = false;
    setPhase({ kind: 'analyzing' });
    (async () => {
      let measured = draft;
      if (wantsServerDepth) {
        // Never blocks for long: the depth step gives up after 5 s and the meal is sized by eye.
        const outcome = await depthOutcome(referenceRef.current);
        if (cancelled) throw new Error('cancelled');
        setServerDepth(outcome);
        if (outcome.geometry) measured = { ...draft, geometry: outcome.geometry };
      }
      return analyze(measured, noteRef.current, referenceRef.current);
    })()
      .then((result) => {
        if (cancelled) return;
        // Weights the user typed survive a re-analysis; the rest is replaced.
        const carried = carryOverWeights(result.items, shown.current, baseline.current);
        baseline.current = result.items;
        setAnalysis({ ...result, items: carried.items });
        setKeptEdits(carried.kept);
        setLostEdits(carried.dropped);
        setAssessedItems(carried.items);
        setPhase(result.isFood ? { kind: 'ready' } : { kind: 'notFood', summary: result.summary });
      })
      .catch((e: unknown) => {
        if (cancelled) return;
        const error = ClaudeError.from(e);
        setPhase({ kind: 'failed', message: error.message, retryable: error.retryable });
      });
    return () => {
      cancelled = true;
    };
  }, [attempt, draft]);

  const rerun = () => setAttempt((a) => a + 1);
  const items = analysis.items;
  const t = totals(items);
  const ready = phase.kind === 'ready';
  const sample = isDemo(draft) || forceDemo();
  const drinkOnly = isDrinkOnly(items);
  const stale = isCheck && JSON.stringify(items.map((i) => [i.id, i.grams])) !== JSON.stringify(assessedItems.map((i) => [i.id, i.grams]));

  const setItem = (index: number, item: Ingredient) => setAnalysis((a) => ({ ...a, items: a.items.map((x, i) => (i === index ? item : x)) }));
  const removeItem = (index: number) => setAnalysis((a) => ({ ...a, items: a.items.filter((_, i) => i !== index) }));

  const save = useCallback(async () => {
    setSaving(true);
    try {
      const photo = await downscale(draft.image, 1280, 0.75);
      const meal = mealFromAnalysis(analysis, day, { photo, geometry, reference, isSample: sample });
      // Stay on this screen if the save fails, so it can be tried again without logging twice.
      await saveEntry(meal, 'Saving this meal', false);
      props.onClose();
    } catch (e) {
      setSaveError(e instanceof Error ? e.message : String(e));
    } finally {
      setSaving(false);
    }
  }, [analysis, day, draft, geometry, reference, sample, props]);

  const title = isCheck ? 'Food Check' : draft.source === 'demoDrink' ? 'Demo Drink' : draft.source === 'demo' ? 'Demo Meal' : drinkOnly ? 'New Drink' : 'New Meal';

  const markOnPhoto = (e: React.MouseEvent<HTMLDivElement>) => {
    if (phase.kind !== 'prepare' || !reference) return;
    const rect = e.currentTarget.getBoundingClientRect();
    setReference({ ...reference, at: { x: (e.clientX - rect.left) / rect.width, y: (e.clientY - rect.top) / rect.height } });
  };

  const refine = (heading: string) => (
    <Section title={heading}>
      <textarea
        className="note"
        rows={2}
        maxLength={NOTE_MAX_CHARS}
        placeholder={'e.g. "it\'s brown rice and I fried it in butter"'}
        value={note}
        onChange={(e) => setNote(e.target.value)}
      />
      <button className="link-button" disabled={!note.trim()} onClick={rerun}>
        Re-analyse with This Note
      </button>
    </Section>
  );

  return (
    <Sheet
      title={title}
      onClose={ready && !isCheck ? undefined : props.onClose}
      left={<button className="bar-button" onClick={props.onClose}>{isCheck ? 'Done' : 'Cancel'}</button>}
      right={
        <button className="bar-button strong" disabled={!ready || items.length === 0 || saving} onClick={save} data-testid="save-meal">
          {isCheck ? 'Log It' : 'Save'}
        </button>
      }
    >
      <div className="photo-frame">
        <div className={`photo-wrap ${phase.kind === 'prepare' && reference ? 'markable' : ''}`} onClick={markOnPhoto}>
          <img src={draft.image} alt="Meal photo" />
          {showHeightMap && geometry && <HeightMapOverlay geometry={geometry} />}
          {reference?.at && (
            <span className="ref-mark" style={{ left: `${reference.at.x * 100}%`, top: `${reference.at.y * 100}%` }} aria-hidden />
          )}
        </div>
      </div>

      {phase.kind === 'prepare' && (
        <>
          <Section title="Scale reference" footer="Optional. It is described to Claude in words; the photo is sent as it is.">
            <ScaleReferencePicker value={reference} onChange={setReference} />
          </Section>
          <div className="pad">
            <button
              className="primary wide"
              data-testid="analyse"
              onClick={() => {
                updateSettings({ lastReference: reference?.reference });
                rerun();
              }}
            >
              {isCheck ? 'Check This Food' : 'Analyse Photo'}
            </button>
          </div>
        </>
      )}

      {phase.kind === 'analyzing' && (
        <Section>
          <div className="analyzing">
            <span className="spinner" aria-hidden />
            <div>
              <div className="strong">{isCheck ? 'Checking this food…' : 'Analysing your meal…'}</div>
              <div className="muted small">
                {draft.geometry
                  ? 'Identifying ingredients and sizing portions with depth measurements.'
                  : wantsServerDepth && !serverDepth
                    ? 'Measuring depth, then identifying ingredients and sizing portions.'
                  : reference
                    ? 'Identifying ingredients and sizing portions against your scale reference.'
                    : 'Identifying ingredients and sizing portions from the photo.'}
              </div>
            </div>
          </div>
        </Section>
      )}

      {phase.kind === 'notFood' && (
        <>
          <Section>
            <div className="strong">That doesn't look like food</div>
            {phase.summary && <p className="muted">{phase.summary}</p>}
          </Section>
          {refine('Tell Claude what it is')}
        </>
      )}

      {phase.kind === 'failed' && (
        <Section>
          <p className="tint-red" role="alert">⚠ {phase.message}</p>
          <p className="muted small">Nothing was logged.</p>
          {phase.retryable && <button className="link-button" onClick={rerun}>Try Again</button>}
          <button className="link-button" onClick={props.onClose}>Close</button>
        </Section>
      )}

      {ready && (
        <>
          <Section>
            <input className="title-input" value={analysis.dishName} aria-label="Meal name" placeholder="Meal name"
              onChange={(e) => setAnalysis({ ...analysis, dishName: e.target.value })} />
            {analysis.summary && <p className="muted">{analysis.summary}</p>}
            <div className="tags">
              <ConfidenceTag value={analysis.confidence} />
              <Tag tint={geometry ? 'green' : 'gray'}>{depthBadge(geometry)}</Tag>
              {reference && <Tag tint="green">Scale reference</Tag>}
              {sample && <Tag tint="purple">Sample data</Tag>}
            </div>
            {!geometry && serverDepth?.failed && <p className="muted small depth-note" data-testid="depth-note">{WITHOUT_DEPTH_NOTE}</p>}
            {!sameDay(day, new Date()) && (
              <Row label="Logging to" value={day.toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long' })} />
            )}
          </Section>

          {isCheck && (analysis.assessment ? (
            <Section footer="A general guide from a photo. It doesn't know your health or goals and is not medical advice.">
              <VerdictCard assessment={analysis.assessment} />
              {stale && (
                <>
                  <p className="tint-orange small">↻ You changed the amounts, so this verdict may no longer fit.</p>
                  <button className="link-button" onClick={rerun}>Check Again</button>
                </>
              )}
            </Section>
          ) : (
            <Section>
              <p className="muted small">No verdict came back for this one. The nutrition facts below still apply.</p>
            </Section>
          ))}

          <Section title={isCheck ? 'Nutrition facts' : undefined}>
            <TotalsCard totals={t} grams={drinkOnly ? undefined : totalGrams(items)} />
          </Section>

          {isCheck && (
            <Section title="Against your day" footer="Worked out in this browser from your goal and today's log. Nothing is logged unless you tap Log It.">
              <DayFitRows fit={dayFit(t.kcal, props.budgetKcal, props.loggedKcal)} />
            </Section>
          )}

          {isCheck && (analysis.assessment?.suggestions.length ?? 0) > 0 && (
            <Section title="Suggestions">
              {analysis.assessment!.suggestions.map((s) => <Point key={s} text={s} symbol="💡" tint="yellow" />)}
            </Section>
          )}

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

          <Section
            title={`Ingredients (${items.length})`}
            footer={keptEdits > 0
              ? `Kept the ${keptEdits === 1 ? 'weight' : `${keptEdits} weights`} you entered before re-analysing. Change a weight to correct a portion; ✕ removes an ingredient.`
              : 'Change a weight to correct a portion; ✕ removes an ingredient. "Assumed" items can\'t be seen in the photo but are likely part of the dish.'}
          >
            {lostEdits.map((lost) => (
              <p key={lost.id} className="tint-orange small">
                ⚠ Your {whole(lost.grams)} g for {lost.name} wasn't kept: the new analysis doesn't list it.
              </p>
            ))}
            {items.map((item, index) => (
              <IngredientRow key={item.id} item={item} onChange={(i) => setItem(index, i)} onRemove={() => removeItem(index)} />
            ))}
          </Section>

          <Section title="How portions were sized">
            {analysis.portionNotes && <p>{analysis.portionNotes}</p>}
            {geometry ? (
              <>
                {geometry.source === 'server' && (
                  <p className="muted small">
                    Depth was estimated from the photo{geometry.calibrated ? ', scaled to your scale reference' : ''}. It's rougher than LiDAR.
                  </p>
                )}
                <DepthSummary geometry={geometry} />
                <label className="toggle-row">
                  <span>Show height map on photo</span>
                  <input type="checkbox" checked={showHeightMap} onChange={(e) => setShowHeightMap(e.target.checked)} />
                </label>
              </>
            ) : reference ? (
              <p className="muted small">Scaled against {referenceDescription(reference.reference)}.</p>
            ) : (
              <p className="muted small">No depth or scale reference for this photo, so sizes come from visual cues only.</p>
            )}
          </Section>

          {refine('Not quite right?')}
          <p className="section-footer pad">Nutrition figures are estimates made from a photo, not measurements.</p>
        </>
      )}

      {saveError && (
        <div className="alert" role="alertdialog">
          <div className="alert-box">
            <h3>Couldn't Save</h3>
            <p>{saveError}</p>
            <button className="primary" onClick={() => setSaveError(undefined)}>OK</button>
          </div>
        </div>
      )}
    </Sheet>
  );
}
