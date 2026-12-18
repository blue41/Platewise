import { requestServerDepth } from '../lib/serverDepth';
import { WEB_FEATURES } from '../core/features';
import { useEffect, useMemo, useRef, useState } from 'react';
import { DRINK_ICON, resolveUnit, standardDrinksText, Volume, WaterGoal } from '../core/drinks';
import type { AnalysisPurpose } from '../core/foodCheck';
import { newId, short, sum, totals, whole } from '../core/nutrition';
import { again, loggedText, recentDrinks } from '../core/drinkPhoto';
import { forceDemo, type MealDraft, readDrinkPhoto, viaServer } from '../lib/analyzer';
import { serverStatus, type ServerStatus } from '../lib/api';
import { demoDrinkImage, demoDrinkReading, demoMealImage, DEMO_GEOMETRY } from '../lib/demo';
import { fileToDataUrl } from '../lib/image';
import { captureUrl, isIPhone, isStandalone, type LidarHandoff } from '../lib/lidarHandoff';
import { logDrink, logWater, removeEntry } from '../lib/logging';
import { addDays, counted, type Meal, mealTotals, sameDay, startOfDay } from '../store/db';
import { activityFor, budget, useHealth } from '../store/health';
import { useSettings } from '../store/settings';
import { AnalysisSheet } from './AnalysisSheet';
import { CameraCapture } from './CameraCapture';
import { ActionMenu, COLORS, Macros, MinorStat, Row, Section, Tag } from './components';
import { DepthCapture, useDepthSupport } from './DepthCapture';
import { DrinkPhotoSheet } from './DrinkPhotoSheet';
import { HealthBanner } from './HealthBanner';
import { MealDetail } from './MealDetail';
import type { MenuSource } from './MenuLens';

const coarsePointer = () => typeof matchMedia !== 'undefined' && matchMedia('(pointer: coarse)').matches;

/** How long "Logged … · Undo" stays up. Development builds take ?undoSeconds=60 for screenshots. */
const undoMs = () => {
  const asked = import.meta.env.DEV ? Number(new URLSearchParams(location.search).get('undoSeconds')) : 0;
  return asked > 0 ? asked * 1000 : 8000;
};

interface DrinkPhoto {
  image: string;
  isSample: boolean;
}

interface LoggedNotice {
  id: number;
  meal: Meal;
  text: string;
}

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
  const [drinkPhoto, setDrinkPhoto] = useState<DrinkPhoto>();
  const [drinkCamera, setDrinkCamera] = useState(false);
  const [notice, setNotice] = useState<LoggedNotice>();
  const [server, setServer] = useState<ServerStatus | 'unreachable'>();
  const [customWater, setCustomWater] = useState<string>();
  const [camera, setCamera] = useState<AnalysisPurpose>();
  const [depthCapture, setDepthCapture] = useState<AnalysisPurpose>();
  const purpose = useRef<AnalysisPurpose>('log');
  const libraryInput = useRef<HTMLInputElement>(null);
  const cameraInput = useRef<HTMLInputElement>(null);
  const menuInput = useRef<HTMLInputElement>(null);
  const drinkInput = useRef<HTMLInputElement>(null);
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

  // Whether the Platewise server is there and has a Claude key, for the banner.
  useEffect(() => {
    if (forceDemo()) return;
    serverStatus().then((s) => setServer(s ?? 'unreachable'));
  }, []);

  // Development builds: ?drinkPhoto=demo opens the drink photo screen on the drawn sample, read by the server.
  useEffect(() => {
    if (import.meta.env.DEV && new URLSearchParams(location.search).get('drinkPhoto') === 'demo') {
      setDrinkPhoto({ image: demoDrinkImage(), isSample: true });
    }
  }, []);

  // "Logged … · Undo" goes away by itself.
  useEffect(() => {
    if (!notice) return;
    const timer = setTimeout(() => setNotice((n) => (n?.id === notice.id ? undefined : n)), undoMs());
    return () => clearTimeout(timer);
  }, [notice]);

  const isToday = sameDay(day, new Date());
  const dayMeals = useMemo(() => meals.filter((m) => sameDay(m.date, day)), [meals, day]);
  const dayTotals = sum(counted(dayMeals).map(mealTotals));
  const activity = settings.healthEnabled ? activityFor(day) : undefined;
  const dayBudget = budget(settings.calorieGoal, activity?.activeKcal, settings.healthEnabled && settings.addActiveToGoal);
  const unit = resolveUnit(settings.volumeUnit);
  const drinks = dayMeals.filter((m) => m.kind === 'drink');
  // Up to five drinks from the last two weeks, for logging again in one tap. Plain water in a
  // quick-add size is left out: the buttons above already do that.
  const recents = useMemo(() => {
    const quickAdds = Volume.quickAdds(unit).map((a) => Volume.toMl(unit, a));
    const logged = meals.filter((m) => m.kind === 'drink' && !m.isSample && m.items[0]).map((m) => ({ item: m.items[0], date: m.date }));
    return recentDrinks(logged, Date.now(), (i) => i.drink === 'water' && i.name === 'Water' && quickAdds.some((q) => Math.abs(q - i.grams) < 0.5));
  }, [meals, unit]);

  const announce = (meal: Meal | undefined) => {
    const item = meal?.items[0];
    if (!meal || !item) return;
    setNotice({ id: Date.now(), meal, text: loggedText(item, unit) });
  };
  const undo = async (n: LoggedNotice) => {
    setNotice(undefined);
    await removeEntry(n.meal, 'Undoing this drink');
  };

  /** The water card's Photo button: the camera, with the library one tap away. */
  const startDrinkPhoto = () => {
    if (coarsePointer()) drinkInput.current?.click();
    else setDrinkCamera(true);
  };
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
    ...(WEB_FEATURES.lidarHandoff && isIPhone() && settings.useDepth ? [{ label: 'Take Photo with LiDAR', icon: '📐', onSelect: () => lidarPhoto(p) }] : []),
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

      {server && server !== 'unreachable' && !server.configured && (
        <Section>
          <div className="banner" role="status">
            <span className="banner-icon" aria-hidden>ℹ️</span>
            <span>
              <span className="strong">Photo analysis isn't set up yet</span>
              <span className="muted small block">The Platewise server has no Claude key. Quick-add water and the demos still work.</span>
            </span>
          </div>
        </Section>
      )}
      {server === 'unreachable' && (
        <Section>
          <div className="banner" role="status">
            <span className="banner-icon" aria-hidden>⚠️</span>
            <span>
              <span className="strong">Can't reach the Platewise server</span>
              <span className="muted small block">Photos can't be analysed right now. Quick-add water and the demos still work.</span>
            </span>
          </div>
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
          {/* Photo first and full width: it is the way to log anything that isn't plain water. */}
          <button className="photo-button" onClick={startDrinkPhoto} aria-label="Log a drink by photo" data-testid="drink-photo">
            <span aria-hidden>📷</span> Photo
          </button>
          <div className="water-buttons">
            {Volume.quickAdds(unit).map((a) => (
              <button key={a} className="bordered water-tint big-button" data-testid={`add-water-${a}`} aria-label={`Add ${a} ${Volume.symbol(unit)} of water`}
                onClick={async () => announce(await logWater(Volume.toMl(unit, a), day))}>
                +{a} {Volume.symbol(unit)}
              </button>
            ))}
            <button className="bordered water-tint big-button" onClick={() => setCustomWater('')} aria-label="Add a custom amount of water">Custom</button>
          </div>
          {recents.length > 0 && (
            <div className="chip-row" role="group" aria-label="Recent drinks" data-testid="recent-drinks">
              {recents.map((item) => (
                <button key={item.id} className="chip" aria-label={`Log ${Volume.text(unit, item.grams)} of ${item.name} again`}
                  onClick={async () => announce(await logDrink(again(item), day))}>
                  <span aria-hidden>{DRINK_ICON[item.drink ?? 'other']}</span> {item.name} · {Volume.text(unit, item.grams)}
                </button>
              ))}
            </div>
          )}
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

      {notice && <div className="dock-spacer" aria-hidden />}
      <div className="bottom-dock" data-testid="bottom-dock">
      {notice && (
        <div className="undo-toast" role="status" data-testid="logged-toast">
          <span><span aria-hidden>✓</span> {notice.text}</span>
          <button className="toast-undo" onClick={() => undo(notice)} data-testid="undo">Undo</button>
        </div>
      )}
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
          ]}
        />
      </div>
      </div>

      <input ref={libraryInput} type="file" accept="image/*" hidden onChange={onFile('library')} />
      {/* No capture attribute: the phone offers its camera and its photo library. */}
      <input
        ref={drinkInput}
        type="file"
        accept="image/*"
        hidden
        data-testid="drink-file"
        onChange={async (e) => {
          const file = e.target.files?.[0];
          e.target.value = '';
          if (file) setDrinkPhoto({ image: await fileToDataUrl(file), isSample: false });
        }}
      />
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
      {drinkCamera && (
        <CameraCapture
          onCancel={() => setDrinkCamera(false)}
          onLibrary={() => {
            setDrinkCamera(false);
            drinkInput.current?.click();
          }}
          onCapture={(image) => {
            setDrinkCamera(false);
            setDrinkPhoto({ image, isSample: false });
          }}
        />
      )}
      {drinkPhoto && (
        <DrinkPhotoSheet
          image={drinkPhoto.image}
          day={day}
          isSample={drinkPhoto.isSample}
          read={drinkPhoto.isSample && !viaServer() ? demoDrinkReading : readDrinkPhoto}
          measure={(drinkPhoto.isSample && !viaServer()) || !settings.useDepth ? undefined : requestServerDepth}
          onLogged={announce}
          onRetake={() => {
            setDrinkPhoto(undefined);
            startDrinkPhoto();
          }}
          onClose={() => setDrinkPhoto(undefined)}
        />
      )}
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
