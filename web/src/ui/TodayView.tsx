import { useEffect, useMemo, useRef, useState } from 'react';
import { DRINK_ICON, resolveUnit, standardDrinksText, Volume, WaterGoal } from '../core/drinks';
import type { AnalysisPurpose } from '../core/foodCheck';
import { newId, short, sum, totals, whole } from '../core/nutrition';
import { forceDemo, type MealDraft } from '../lib/analyzer';
import { demoDrinkImage, demoMealImage, DEMO_GEOMETRY } from '../lib/demo';
import { fileToDataUrl } from '../lib/image';
import { captureUrl, isIPhone, isStandalone, type LidarHandoff } from '../lib/lidarHandoff';
import { logWater, removeEntry } from '../lib/logging';
import { addDays, counted, type Meal, mealTotals, sameDay, startOfDay } from '../store/db';
import { activityFor, budget, useHealth } from '../store/health';
import { useSettings } from '../store/settings';
import { AnalysisSheet } from './AnalysisSheet';
import { CameraCapture } from './CameraCapture';
import { ActionMenu, COLORS, Macros, MinorStat, Row, Section, Tag } from './components';
import { DepthCapture, useDepthSupport } from './DepthCapture';
import { DrinkSheet } from './DrinkSheet';
import { HealthBanner } from './HealthBanner';
import { MealDetail } from './MealDetail';
import type { MenuSource } from './MenuLens';

const coarsePointer = () => typeof matchMedia !== 'undefined' && matchMedia('(pointer: coarse)').matches;

export function TodayView({ meals, openSettings, openMenu, handoff, clearHandoff }: {
  meals: Meal[];
  openSettings: () => void;
  openMenu: (s: MenuSource) => void;
  handoff?: LidarHandoff;
  clearHandoff: () => void;
}) {
  const settings = useSettings();
  useHealth();
  const [day, setDay] = useState(() => startOfDay(new Date()));
  const [draft, setDraft] = useState<MealDraft>();
  const [detail, setDetail] = useState<Meal>();
  const [drinkSheet, setDrinkSheet] = useState(false);
  const [customWater, setCustomWater] = useState<string>();
  const [camera, setCamera] = useState<AnalysisPurpose>();
  const [depthCapture, setDepthCapture] = useState<AnalysisPurpose>();
  const purpose = useRef<AnalysisPurpose>('log');
  const libraryInput = useRef<HTMLInputElement>(null);
  const cameraInput = useRef<HTMLInputElement>(null);
  const menuInput = useRef<HTMLInputElement>(null);
  const depthSupported = useDepthSupport();
  const [handoffNote, setHandoffNote] = useState<string>();

  // A LiDAR photo coming back from the Platewise iOS app opens like any other photo, on the day it was asked for.
  useEffect(() => {
    if (!handoff) return;
    const target = handoff.day && handoff.day <= new Date() ? startOfDay(handoff.day) : startOfDay(new Date());
    setDay(target);
    setDraft({ id: newId(), image: handoff.image, source: 'depth', purpose: handoff.purpose, geometry: handoff.geometry });
    clearHandoff();
  }, [handoff, clearHandoff]);

  const lidarPhoto = (p: AnalysisPurpose) => {
    if (isStandalone()) {
      setHandoffNote('LiDAR photos come back to Safari, and iPhone keeps Home Screen apps separate from Safari. Open Platewise in Safari to use them.');
      return;
    }
    location.href = captureUrl(p, day);
    // If the app opened, this page is hidden by now.
    setTimeout(() => {
      if (document.visibilityState === 'visible') {
        setHandoffNote("Couldn't open the Platewise app. LiDAR photos need the Platewise iPhone app, on an iPhone 12 Pro or later.");
      }
    }, 1800);
  };

  const isToday = sameDay(day, new Date());
  const dayMeals = useMemo(() => meals.filter((m) => sameDay(m.date, day)), [meals, day]);
  const dayTotals = sum(counted(dayMeals).map(mealTotals));
  const activity = settings.healthEnabled ? activityFor(day) : undefined;
  const dayBudget = budget(settings.calorieGoal, activity?.activeKcal, settings.healthEnabled && settings.addActiveToGoal);
  const unit = resolveUnit(settings.volumeUnit);
  const drinks = dayMeals.filter((m) => m.kind === 'drink');
  const foods = dayMeals.filter((m) => m.kind !== 'drink');

  const startDraft = (image: string, source: MealDraft['source'], p: AnalysisPurpose, geometry?: MealDraft['geometry']) =>
    setDraft({ id: newId(), image, source, purpose: p, geometry });

  const takePhoto = (p: AnalysisPurpose) => {
    purpose.current = p;
    if (coarsePointer()) cameraInput.current?.click();
    else setCamera(p);
  };
  const choosePhoto = (p: AnalysisPurpose) => {
    purpose.current = p;
    libraryInput.current?.click();
  };
  const onFile = (source: MealDraft['source']) => async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    if (file) startDraft(await fileToDataUrl(file), source, purpose.current);
  };
  const shift = (offset: number) => {
    const next = startOfDay(addDays(day, offset));
    setDay(next > new Date() ? startOfDay(new Date()) : next);
  };

  const photoActions = (p: AnalysisPurpose) => [
    { label: 'Take Photo', icon: '📷', onSelect: () => takePhoto(p) },
    ...(isIPhone() && settings.useDepth ? [{ label: 'Take Photo with LiDAR', icon: '📐', onSelect: () => lidarPhoto(p) }] : []),
    ...(!isIPhone() && depthSupported && settings.useDepth ? [{ label: 'Take Photo with Depth', icon: '📐', onSelect: () => setDepthCapture(p) }] : []),
    { label: 'Choose from Library', icon: '🖼️', onSelect: () => choosePhoto(p) },
  ];

  return (
    <div className="screen">
      <header className="nav">
        <ActionMenu
          className="nav-button"
          label={<><span aria-hidden>📜</span> Menu Lens</>}
          items={[
            { label: 'Point at a Menu', icon: '📷', onSelect: () => openMenu({ kind: 'camera' }) },
            { label: 'Choose a Menu Photo', icon: '🖼️', onSelect: () => menuInput.current?.click() },
            { label: 'Try a Demo Menu', icon: '✨', onSelect: () => openMenu({ kind: 'demo' }), testId: 'demo-menu' },
          ]}
        />
        <div className="nav-days">
          <button className="nav-button" aria-label="Previous day" onClick={() => shift(-1)}>‹</button>
          <button className="nav-button" aria-label="Next day" disabled={isToday} onClick={() => shift(1)}>›</button>
        </div>
      </header>
      <h1 className="large-title">{isToday ? 'Today' : day.toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long' })}</h1>

      {!settings.apiKey && !forceDemo() && (
        <Section>
          <button className="banner-button" onClick={openSettings}>
            <span className="banner-icon">🔑</span>
            <span>
              <span className="strong">Add your Claude API key</span>
              <span className="muted small block">Needed to analyse your own photos. You can try the demo meal without one.</span>
            </span>
          </button>
        </Section>
      )}

      {settings.healthEnabled && <HealthBanner meals={meals} />}

      <Section>
        <DaySummary kcal={dayTotals.kcal} proteinG={dayTotals.proteinG} totals={dayTotals} calorieGoal={settings.calorieGoal} budgetKcal={dayBudget} proteinGoal={settings.proteinGoal} />
      </Section>

      <Section>
        <div className="water">
          <div className="spread baseline">
            <span className="strong" style={{ color: COLORS.water }}>💧 Water</span>
            <span className="strong" data-testid="water-progress">
              {Volume.text(unit, dayTotals.hydrationMl)} of {Volume.text(unit, settings.waterGoalMl)}
            </span>
          </div>
          <progress className="water-bar" value={WaterGoal.progress(dayTotals.hydrationMl, settings.waterGoalMl)} max={1} />
          <div className="muted small">
            {WaterGoal.remainingMl(dayTotals.hydrationMl, settings.waterGoalMl) > 0
              ? `${Volume.text(unit, WaterGoal.remainingMl(dayTotals.hydrationMl, settings.waterGoalMl))} to go`
              : 'Goal reached'}
          </div>
          <div className="button-row">
            {Volume.quickAdds(unit).map((a) => (
              <button key={a} className="bordered water-tint" data-testid={`add-water-${a}`} onClick={() => logWater(Volume.toMl(unit, a), day)}>
                +{a} {Volume.symbol(unit)}
              </button>
            ))}
            <button className="bordered water-tint" onClick={() => setCustomWater('')}>Custom</button>
            <button className="bordered water-tint" onClick={() => setDrinkSheet(true)} data-testid="log-drink">Drink</button>
          </div>
          <hr />
          <div className="spread small">
            <MinorStat label="Caffeine" value={`${whole(dayTotals.caffeineMg)} mg`} />
            <MinorStat label="Sugar" value={`${whole(dayTotals.sugarG)} g`} />
            <MinorStat label="Alcohol" value={standardDrinksText(dayTotals.alcoholG)} />
          </div>
        </div>
      </Section>

      {activity && <ActivityRows activity={activity} />}

      {drinks.length > 0 && (
        <Section title="Drinks">
          {drinks.map((d) => {
            const t = mealTotals(d);
            const parts = [new Date(d.date).toLocaleTimeString(undefined, { timeStyle: 'short' })];
            if (t.kcal >= 0.5) parts.push(`${whole(t.kcal)} kcal`);
            if (t.caffeineMg >= 0.5) parts.push(`${whole(t.caffeineMg)} mg caffeine`);
            if (t.alcoholG > 0) parts.push(`${short(t.alcoholG)} g alcohol`);
            return (
              <EntryRow key={d.id} onOpen={() => setDetail(d)} onDelete={() => removeEntry(d)} label={d.dishName}>
                <span className="entry-icon">{DRINK_ICON[d.items[0]?.drink ?? 'other']}</span>
                <span className="entry-main">
                  <span className="strong">{d.dishName}</span> {d.isSample && <Tag tint="purple">Sample</Tag>}
                  <span className="muted small block">{parts.join(' · ')}</span>
                </span>
                <span className="strong">{Volume.text(unit, d.items.reduce((s, i) => s + i.grams, 0))}</span>
              </EntryRow>
            );
          })}
        </Section>
      )}

      <Section title="Meals" footer={dayMeals.some((m) => m.isSample) ? 'Sample meals are not counted in the totals above or in Trends.' : undefined}>
        {foods.length === 0 ? (
          <div className="empty">
            <div className="empty-icon">📸</div>
            <div className="strong">{isToday ? 'No meals logged yet' : 'Nothing logged this day'}</div>
            <p className="muted">Photograph a meal and Claude will list its ingredients and estimate the nutrition.</p>
          </div>
        ) : (
          foods.map((m) => {
            const t = mealTotals(m);
            return (
              <EntryRow key={m.id} onOpen={() => setDetail(m)} onDelete={() => removeEntry(m)} label={m.dishName}>
                {m.photo ? <img className="thumb" src={m.photo} alt="" /> : <span className="thumb placeholder">🍴</span>}
                <span className="entry-main">
                  <span className="strong">{m.dishName}</span> {m.isSample && <Tag tint="purple">Sample</Tag>}
                  <span className="muted small block">
                    {new Date(m.date).toLocaleTimeString(undefined, { timeStyle: 'short' })} · P {whole(t.proteinG)} · C {whole(t.carbsG)} · F {whole(t.fatG)} g
                  </span>
                </span>
                <span className="kcal">
                  <span className="strong">{whole(t.kcal)}</span>
                  <span className="muted small block">kcal</span>
                </span>
              </EntryRow>
            );
          })
        )}
      </Section>

      <div className="bottom-buttons">
        <ActionMenu
          className="check-button"
          label={<>🔍 Check Food</>}
          items={[...photoActions('check'), { label: 'Try a Demo Check', icon: '✨', testId: 'demo-check', onSelect: () => startDraft(demoMealImage(), 'demo', 'check', DEMO_GEOMETRY) }]}
        />
        <ActionMenu
          className="log-button"
          label={<>📷 Log a Meal</>}
          items={[
            ...photoActions('log'),
            { label: 'Try a Demo Meal', icon: '✨', testId: 'demo-meal', onSelect: () => startDraft(demoMealImage(), 'demo', 'log', DEMO_GEOMETRY) },
            { label: 'Try a Demo Drink', icon: '🥤', testId: 'demo-drink', onSelect: () => startDraft(demoDrinkImage(), 'demoDrink', 'log') },
            { label: 'Log a Drink', icon: '💧', onSelect: () => setDrinkSheet(true) },
          ]}
        />
      </div>

      <input ref={libraryInput} type="file" accept="image/*" hidden onChange={onFile('library')} />
      <input ref={cameraInput} type="file" accept="image/*" capture="environment" hidden onChange={onFile('camera')} />
      <input
        ref={menuInput}
        type="file"
        accept="image/*"
        hidden
        onChange={async (e) => {
          const file = e.target.files?.[0];
          e.target.value = '';
          if (file) openMenu({ kind: 'photo', image: await fileToDataUrl(file) });
        }}
      />

      {camera && (
        <CameraCapture
          onCancel={() => setCamera(undefined)}
          onCapture={(image) => {
            const p = camera;
            setCamera(undefined);
            startDraft(image, 'camera', p);
          }}
        />
      )}
      {depthCapture && (
        <DepthCapture
          onCancel={() => setDepthCapture(undefined)}
          onCapture={(image, geometry) => {
            const p = depthCapture;
            setDepthCapture(undefined);
            startDraft(image, 'depth', p, geometry);
          }}
        />
      )}
      {draft && (
        <AnalysisSheet
          draft={draft}
          day={day}
          budgetKcal={dayBudget}
          loggedKcal={dayTotals.kcal}
          onClose={() => setDraft(undefined)}
          openSettings={() => {
            setDraft(undefined);
            openSettings();
          }}
        />
      )}
      {detail && <MealDetail meal={meals.find((m) => m.id === detail.id) ?? detail} onClose={() => setDetail(undefined)} />}
      {drinkSheet && <DrinkSheet day={day} onClose={() => setDrinkSheet(false)} />}
      {handoffNote && (
        <div className="alert" role="alertdialog">
          <div className="alert-box">
            <h3>LiDAR Photo</h3>
            <p>{handoffNote}</p>
            <button className="primary" onClick={() => setHandoffNote(undefined)}>OK</button>
          </div>
        </div>
      )}
      {customWater !== undefined && (
        <div className="alert" role="alertdialog">
          <form
            className="alert-box"
            onSubmit={(e) => {
              e.preventDefault();
              const amount = Number(customWater.replace(',', '.'));
              if (amount > 0) logWater(Math.min(Volume.toMl(unit, amount), 5000), day);
              setCustomWater(undefined);
            }}
          >
            <h3>Add Water</h3>
            <p>How much water, in {Volume.symbol(unit)}?</p>
            <input autoFocus inputMode="decimal" value={customWater} placeholder={Volume.symbol(unit)} onChange={(e) => setCustomWater(e.target.value)} aria-label="Amount of water" />
            <button className="primary" type="submit">Add</button>
            <button className="secondary" type="button" onClick={() => setCustomWater(undefined)}>Cancel</button>
          </form>
        </div>
      )}
    </div>
  );
}

function EntryRow({ children, onOpen, onDelete, label }: { children: React.ReactNode; onOpen: () => void; onDelete: () => void; label: string }) {
  return (
    <div className="entry">
      <button className="entry-open" onClick={onOpen}>{children}</button>
      <button className="icon-button" aria-label={`Delete ${label}`} title="Delete" onClick={onDelete}>🗑</button>
    </div>
  );
}

function DaySummary(p: { kcal: number; proteinG: number; totals: ReturnType<typeof totals>; calorieGoal: number; budgetKcal: number; proteinGoal: number }) {
  const remaining = p.budgetKcal - p.kcal;
  const progress = Math.min(1, p.kcal / Math.max(p.budgetKcal, 1));
  const r = 48, c = 2 * Math.PI * r;
  return (
    <div className="day-summary">
      <div className="spread-start">
        <svg viewBox="0 0 112 112" className="ring" aria-hidden>
          <circle cx="56" cy="56" r={r} className="ring-track" />
          <circle cx="56" cy="56" r={r} className={`ring-fill ${remaining < 0 ? 'over' : ''}`} strokeDasharray={`${c * progress} ${c}`} transform="rotate(-90 56 56)" />
          <text x="56" y="56" textAnchor="middle" className="ring-number">{whole(p.kcal)}</text>
          <text x="56" y="74" textAnchor="middle" className="ring-unit">kcal</text>
        </svg>
        <div className="day-text">
          <div className="strong big">{remaining >= 0 ? `${whole(remaining)} kcal left` : `${whole(-remaining)} kcal over`}</div>
          <div className="muted">
            {p.budgetKcal > p.calorieGoal ? `Goal ${whole(p.calorieGoal)} + ${whole(p.budgetKcal - p.calorieGoal)} active` : `Goal ${whole(p.calorieGoal)} kcal`}
          </div>
          <progress className="protein-bar" value={Math.min(p.proteinG, p.proteinGoal)} max={Math.max(p.proteinGoal, 1)} />
          <div className="muted small">Protein {whole(p.proteinG)} of {whole(p.proteinGoal)} g</div>
        </div>
      </div>
      <Macros totals={p.totals} />
    </div>
  );
}

function ActivityRows({ activity: a }: { activity: NonNullable<ReturnType<typeof activityFor>> }) {
  const hasBurn = a.activeKcal !== undefined || a.restingKcal !== undefined;
  if (!hasBurn && a.steps === undefined && !a.workouts.length && a.sleepHours === undefined && !a.weight) return null;
  const active = a.activeKcal ?? 0, resting = a.restingKcal ?? 0;
  return (
    <Section title="From Apple Health">
      {hasBurn && (
        <Row
          label="🔥 Burned"
          sub={a.activeKcal !== undefined && a.restingKcal !== undefined ? `Active ${whole(active)} · Resting ${whole(resting)}` : a.activeKcal !== undefined ? 'Active only' : 'Resting only'}
          value={`${whole(active + resting)} kcal`}
        />
      )}
      {a.steps !== undefined && <Row label="🚶 Steps" value={whole(a.steps)} />}
      {a.workouts.map((w) => (
        <Row key={w.start} label={`🏃 ${w.name}`} sub={`${new Date(w.start).toLocaleTimeString(undefined, { timeStyle: 'short' })} · ${whole(w.minutes)} min`} value={w.kcal !== undefined ? `${whole(w.kcal)} kcal` : ''} />
      ))}
      {a.sleepHours !== undefined && <Row label="🛏 Sleep last night" value={`${Math.floor(a.sleepHours)} h ${Math.round((a.sleepHours % 1) * 60)} min`} />}
      {a.weight && <Row label="⚖️ Weight" sub={a.bodyFatPercent !== undefined ? `Body fat ${short(a.bodyFatPercent)}%` : undefined} value={`${short(a.weight.value)} ${a.weight.unit}`} />}
    </Section>
  );
}
