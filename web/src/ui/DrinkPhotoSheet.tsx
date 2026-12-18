import type { PortionGeometry } from '../core/depth';
import { depthBadge, depthNote } from '../core/serverDepth';
import type { DepthOutcome } from '../lib/serverDepth';
import { useCallback, useEffect, useRef, useState } from 'react';
import { alcoholText, DRINK_LABEL, resolveUnit, Volume, WATER, presetItem } from '../core/drinks';
import { type DrinkReading, DrinkDraft, containerNoun, midSentence } from '../core/drinkPhoto';
import { ClaudeError } from '../core/errors';
import { short, whole } from '../core/nutrition';
import { readDrinkPhoto } from '../lib/analyzer';
import { downscale } from '../lib/image';
import { logDrink } from '../lib/logging';
import type { Meal } from '../store/db';
import { useSettings } from '../store/settings';
import { ActionMenu, Row, Section, Sheet, Tag } from './components';
import { DrinkSheet } from './DrinkSheet';

type Phase =
  | { kind: 'reading' }
  | { kind: 'ready'; drink: DrinkDraft }
  | { kind: 'noDrink'; seen: string }
  | { kind: 'failed'; message: string; retryable: boolean };

/** Where the reading comes from: the server, or (for samples) a canned answer. */
export type DrinkReader = (image: string, geometry?: PortionGeometry) => Promise<DrinkReading>;
/** Server depth for the photo; left out for samples and when depth is switched off. */
export type DrinkMeasurer = (image: string) => Promise<DepthOutcome>;

/**
 * The confirm screen for a drink logged by photo. Nothing on it is typed: the
 * size and the type are changed by tapping, and Log saves it.
 */
export function DrinkPhotoSheet({ image, day, isSample = false, read = readDrinkPhoto, measure, onLogged, onRetake, onClose }: {
  /** Data URL of the photo. */
  image: string;
  /** The day on screen; the drink is logged to it. */
  day: Date;
  /** Canned answers are saved as sample data. */
  isSample?: boolean;
  read?: DrinkReader;
  measure?: DrinkMeasurer;
  onLogged: (meal: Meal) => void;
  onRetake: () => void;
  onClose: () => void;
}) {
  const unit = resolveUnit(useSettings().volumeUnit);
  const [phase, setPhase] = useState<Phase>({ kind: 'reading' });
  const [attempt, setAttempt] = useState(1);
  const [advanced, setAdvanced] = useState(false);
  const [saving, setSaving] = useState(false);
  const [depth, setDepth] = useState<DepthOutcome>();
  const depthRun = useRef<{ image: string; outcome: Promise<DepthOutcome> } | undefined>(undefined);

  useEffect(() => {
    let cancelled = false;
    setPhase({ kind: 'reading' });
    (async () => {
      let geometry: PortionGeometry | undefined;
      if (measure) {
        // At most 5 s; without depth the drink is still read and can be logged.
        if (depthRun.current?.image !== image) depthRun.current = { image, outcome: measure(image) };
        const outcome = await depthRun.current.outcome;
        if (cancelled) throw new Error('cancelled');
        setDepth(outcome);
        geometry = outcome.geometry;
      }
      return read(image, geometry);
    })()
      .then((reading) => {
        if (cancelled) return;
        setPhase(reading.isDrink ? { kind: 'ready', drink: new DrinkDraft(reading) } : { kind: 'noDrink', seen: reading.note });
      })
      .catch((e: unknown) => {
        if (cancelled) return;
        const error = ClaudeError.from(e);
        setPhase({ kind: 'failed', message: error.message, retryable: error.retryable });
      });
    return () => {
      cancelled = true;
    };
  }, [image, read, measure, attempt]);

  const change = (drink: DrinkDraft) => setPhase({ kind: 'ready', drink });

  const log = useCallback(async () => {
    if (phase.kind !== 'ready') return;
    setSaving(true);
    const photo = await downscale(image, 640, 0.7).catch(() => undefined);
    const meal = await logDrink(phase.drink.item, day, { isSample, photo, geometry: depth?.geometry });
    setSaving(false);
    if (meal) {
      // A light tap where the browser can do it (not iPhone Safari).
      navigator.vibrate?.(10);
      onLogged(meal);
      onClose();
    }
  }, [phase, image, day, isSample, depth, onLogged, onClose]);

  const addWater = async (ml: number) => {
    const meal = await logDrink(presetItem(WATER, ml), day);
    if (meal) {
      onLogged(meal);
      onClose();
    }
  };

  if (advanced) {
    return (
      <DrinkSheet
        day={day}
        starting={phase.kind === 'ready' ? phase.drink.item : undefined}
        isSample={isSample}
        onSaved={(meal) => {
          onLogged(meal);
          onClose();
        }}
        onClose={() => setAdvanced(false)}
      />
    );
  }

  const thumbnail = (size: 'small' | 'large') => <img className={`drink-thumb ${size}`} src={image} alt="Your photo" />;

  return (
    <Sheet
      title="Drink"
      className="drink-sheet"
      onClose={onClose}
      left={<button className="bar-button" onClick={onClose}>Cancel</button>}
      right={<button className="bar-button" onClick={onRetake} disabled={phase.kind === 'reading'} data-testid="drink-retake">Retake</button>}
      footer={phase.kind === 'ready' && (
        <button
          className="primary wide"
          onClick={log}
          disabled={saving}
          aria-label={`Log ${Volume.text(unit, phase.drink.volumeMl)} of ${midSentence(phase.drink.name)}`}
          data-testid="drink-log"
        >
          Log
        </button>
      )}
    >
      {phase.kind === 'reading' && (
        <div className="drink-reading" role="status" aria-live="polite">
          {thumbnail('large')}
          <div className="spinner" aria-hidden />
          <div className="strong big">Reading your drink…</div>
          <p className="muted">Working out what it is and how much there is from the photo.</p>
        </div>
      )}

      {phase.kind === 'noDrink' && (
        <div className="drink-empty" role="alert">
          <div className="empty-icon" aria-hidden>🥤</div>
          <div className="strong big">I couldn't see a drink in this photo.</div>
          {phase.seen && <p className="muted">{phase.seen}</p>}
          <p className="muted">Nothing was logged.</p>
          <button className="primary wide" onClick={onRetake}>Retake</button>
          <button className="link-button centered" onClick={() => setAdvanced(true)}>Log a Drink</button>
        </div>
      )}

      {phase.kind === 'failed' && (
        <div className="drink-empty" role="alert">
          <div className="empty-icon" aria-hidden>⚠️</div>
          <div className="strong big">Couldn't read this photo</div>
          <p className="muted">{phase.message}</p>
          <p className="muted">Nothing was logged. You can still add water without a photo.</p>
          {phase.retryable && <button className="primary wide" onClick={() => setAttempt((a) => a + 1)}>Try Again</button>}
          {Volume.quickAdds(unit).map((a) => (
            <button key={a} className="bordered water-tint big-button" onClick={() => addWater(Volume.toMl(unit, a))}>
              Add {a} {Volume.symbol(unit)} of Water
            </button>
          ))}
        </div>
      )}

      {phase.kind === 'ready' && <Confirm drink={phase.drink} unit={unit} isSample={isSample} depth={measure ? depth : undefined} thumbnail={thumbnail('small')} change={change} advanced={() => setAdvanced(true)} />}
    </Sheet>
  );
}

function Confirm({ drink, unit, isSample, depth, thumbnail, change, advanced }: {
  drink: DrinkDraft;
  unit: ReturnType<typeof resolveUnit>;
  isSample: boolean;
  /** Set when depth was tried for this photo. */
  depth?: DepthOutcome;
  thumbnail: React.ReactNode;
  change: (d: DrinkDraft) => void;
  advanced: () => void;
}) {
  const t = drink.totals;
  const otherPicked = drink.otherKinds.includes(drink.kind);
  return (
    <>
      <Section>
        <div className="drink-head">
          {thumbnail}
          <div>
            <h3 className="drink-headline" data-testid="drink-headline">{drink.headline}</h3>
            <div className="muted">{DRINK_LABEL[drink.kind]} · {containerNoun(drink.reading.container).replace(/^./, (c) => c.toUpperCase())}</div>
            {(isSample || depth) && (
              <div className="tags">
                {depth && <Tag tint={depth.geometry ? 'green' : 'gray'}>{depthBadge(depth.geometry)}</Tag>}
                {isSample && <Tag tint="purple">Sample data</Tag>}
              </div>
            )}
            {depthNote(depth) && <p className="muted small depth-note" data-testid="depth-note">{depthNote(depth)}</p>}
          </div>
        </div>
      </Section>

      <Section title="How much">
        <div className="size-big" aria-live="polite" data-testid="drink-size">{drink.sizeText(unit)}</div>
        <div className="step-buttons">
          <button className="bordered water-tint big-button" disabled={!drink.canGoSmaller} onClick={() => change(drink.stepped(false, unit))} data-testid="drink-smaller">
            <span aria-hidden>−</span> Smaller
          </button>
          <button className="bordered water-tint big-button" disabled={!drink.canGoBigger} onClick={() => change(drink.stepped(true, unit))} data-testid="drink-bigger">
            <span aria-hidden>+</span> Bigger
          </button>
        </div>
        <div className="chip-row" role="group" aria-label="Common sizes">
          {drink.sizes(unit).map((ml) => (
            <button key={ml} className={`chip ${drink.isSelected(ml) ? 'on' : ''}`} aria-pressed={drink.isSelected(ml)} onClick={() => change(drink.withVolume(ml))}>
              {Volume.text(unit, ml)}
            </button>
          ))}
        </div>
      </Section>

      <Section title="Drink type" footer="Changing the type fills in typical figures for that kind of drink.">
        <div className="chip-wrap" role="group" aria-label="Drink type" data-testid="drink-types">
          {drink.chipKinds.map((k) => (
            <button key={k} className={`chip ${drink.kind === k ? 'on' : ''}`} aria-pressed={drink.kind === k} onClick={() => change(drink.withKind(k))}>
              {DRINK_LABEL[k]}
            </button>
          ))}
          <ActionMenu
            className={`chip ${otherPicked ? 'on' : ''}`}
            label={<>{otherPicked ? DRINK_LABEL[drink.kind] : 'Other'} <span aria-hidden>▾</span></>}
            items={drink.otherKinds.map((k) => ({ label: DRINK_LABEL[k], icon: drink.kind === k ? '✓' : '', onSelect: () => change(drink.withKind(k)) }))}
          />
        </div>
      </Section>

      <Section title="In this drink" footer={drink.reading.note || undefined}>
        {t.caffeineMg >= 0.5 && <Row label="Caffeine" value={`${whole(t.caffeineMg)} mg`} />}
        {t.sugarG >= 0.05 && <Row label="Sugar" value={`${short(t.sugarG)} g`} />}
        {t.alcoholG > 0 && <Row label="Alcohol" value={alcoholText(t.alcoholG)} />}
        <Row label="Counts toward water" value={Volume.text(unit, t.hydrationMl)} />
        <button className="link-button" onClick={advanced} data-testid="drink-advanced">Advanced</button>
      </Section>
    </>
  );
}
