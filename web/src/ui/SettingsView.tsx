import { useState } from 'react';
import { MODELS, modelNamed } from '../core/claude';
import { resolveUnit, Volume } from '../core/drinks';
import { whole } from '../core/nutrition';
import { allMeals, type Meal, replaceAll } from '../store/db';
import { clearHealthData, HEALTH_FIELDS, importHealthData, queueAll, READ_SHORTCUT, returnUrl, SAVE_SHORTCUT, useHealth } from '../store/health';
import { updateSettings, useSettings } from '../store/settings';
import { useDepthSupport } from './DepthCapture';
import { isIPhone } from '../lib/lidarHandoff';
import { Row, Section } from './components';

function Stepper({ label, value, onChange }: { label: string; value: string; onChange: (up: boolean) => void }) {
  return (
    <div className="row">
      <span className="row-label">{label}</span>
      <span className="row-value stepper">
        <span>{value}</span>
        <button aria-label={`Decrease ${label}`} onClick={() => onChange(false)}>−</button>
        <button aria-label={`Increase ${label}`} onClick={() => onChange(true)}>+</button>
      </span>
    </div>
  );
}

function Toggle({ label, checked, onChange, testId }: { label: string; checked: boolean; onChange: (v: boolean) => void; testId?: string }) {
  return (
    <label className="toggle-row">
      <span>{label}</span>
      <input type="checkbox" role="switch" checked={checked} onChange={(e) => onChange(e.target.checked)} data-testid={testId} />
    </label>
  );
}

export function SettingsView({ meals }: { meals: Meal[] }) {
  const s = useSettings();
  const health = useHealth();
  const [keyDraft, setKeyDraft] = useState('');
  const [pasted, setPasted] = useState('');
  const [importMessage, setImportMessage] = useState<string>();
  const [backupMessage, setBackupMessage] = useState<string>();
  const unit = resolveUnit(s.volumeUnit);
  const depthSupported = useDepthSupport();
  const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));

  return (
    <div className="screen">
      <h1 className="large-title">Settings</h1>

      <Section
        title="Claude API Key"
        footer="Create a key in the Claude Console at platform.claude.com. It is kept in this browser's storage and sent only to api.anthropic.com. Each photo you analyse is billed to this key. Don't save it on a shared computer."
      >
        {s.apiKey ? (
          <>
            <p className="tint-green">✔ API key saved in this browser</p>
            <button className="link-button destructive" onClick={() => updateSettings({ apiKey: '' })}>Remove Key</button>
          </>
        ) : (
          <form
            onSubmit={(e) => {
              e.preventDefault();
              if (keyDraft.trim()) updateSettings({ apiKey: keyDraft.trim() });
              setKeyDraft('');
            }}
          >
            <input type="password" className="row-input full" autoComplete="off" placeholder="Paste your API key" value={keyDraft}
              onChange={(e) => setKeyDraft(e.target.value)} data-testid="api-key" aria-label="Claude API key" />
            <button className="link-button" type="submit" disabled={!keyDraft.trim()}>Save Key</button>
          </form>
        )}
      </Section>

      <Section title="Analysis" footer={`${modelNamed(s.modelId).blurb}.`}>
        <label className="row">
          <span className="row-label">Model</span>
          <select value={s.modelId} onChange={(e) => updateSettings({ modelId: e.target.value })}>
            {MODELS.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
          </select>
        </label>
        <label className="row number-row">
          <span className="row-label">
            Usual plate size
            <span className="muted small block">Pre-fills the plate scale reference. Measure rim to rim.</span>
          </span>
          <span className="row-value">
            <input
              type="number"
              inputMode="decimal"
              min={5}
              max={60}
              step={0.5}
              aria-label="Usual plate size in centimetres"
              placeholder="27"
              value={s.plateCm || ''}
              onChange={(e) => {
                const v = Number(e.target.value);
                updateSettings({ plateCm: v >= 5 && v <= 60 ? v : 0 });
              }}
            />{' '}
            <span className="muted">cm</span>
          </span>
        </label>
        <Toggle label="Use depth sensing when available" checked={s.useDepth} onChange={(v) => updateSettings({ useDepth: v })} />
        <p className="muted small">
          {isIPhone()
            ? 'On iPhone, Take Photo with LiDAR opens the Platewise app to take the photo with its LiDAR sensor (iPhone 12 Pro or later), then comes back here to Safari with the measurements.'
            : depthSupported
            ? 'This browser offers AR. On phones with ARCore depth, Take Photo with Depth measures the plate the way LiDAR does on iPhone.'
            : "This browser has no AR depth sensing. Portions are sized from the photo, or from a scale reference you add (a bank card, a coin or a plate's size)."}
        </p>
      </Section>

      <Section
        title="Apple Health"
        footer="Websites can't reach Apple Health directly, so two iOS Shortcuts carry the data. Entries go to Health only when you run the save shortcut; what is read from Health stays in this browser. Shortcuts can add entries but can't change or delete them, so an edit or delete after sending has to be fixed in the Health app; Platewise tells you when. Sample entries are never sent."
      >
        <Toggle
          label="Use Apple Health"
          checked={s.healthEnabled}
          testId="health-toggle"
          onChange={(v) => {
            updateSettings({ healthEnabled: v });
            if (v) queueAll(meals);
          }}
        />
        {s.healthEnabled && (
          <>
            <Toggle label="Send each entry as soon as it's saved" checked={s.healthAutoSend} onChange={(v) => updateSettings({ healthAutoSend: v })} />
            <Toggle label="Add Active Calories to Goal" checked={s.addActiveToGoal} onChange={(v) => updateSettings({ addActiveToGoal: v })} />
            {health.lastSent && <p className="muted small">Last sent to Apple Health at {new Date(health.lastSent).toLocaleString(undefined, { dateStyle: 'short', timeStyle: 'short' })}.</p>}
            <HealthSetup />
            <details className="more">
              <summary>Import Health data by hand</summary>
              <p className="muted small">Paste the JSON the read shortcut makes. Useful on a computer, or to check the shortcut's output.</p>
              <textarea className="note" rows={4} value={pasted} onChange={(e) => setPasted(e.target.value)} placeholder='{"date":"2026-12-08","active_kcal":350,"steps":8000}' />
              <button
                className="link-button"
                disabled={!pasted.trim()}
                onClick={() => {
                  try {
                    const r = importHealthData(pasted);
                    setImportMessage(`Imported ${r.days} ${r.days === 1 ? 'day' : 'days'}.`);
                    setPasted('');
                  } catch (e) {
                    setImportMessage(`That isn't valid JSON: ${(e as Error).message}`);
                  }
                }}
              >
                Import
              </button>
              {importMessage && <p className="small">{importMessage}</p>}
              <button className="link-button destructive" onClick={clearHealthData}>Forget Health Data in This Browser</button>
            </details>
          </>
        )}
      </Section>

      <Section title="Daily Goals">
        <Stepper label="Calories" value={`${whole(s.calorieGoal)} kcal`} onChange={(up) => updateSettings({ calorieGoal: clamp(s.calorieGoal + (up ? 50 : -50), 800, 6000) })} />
        <Stepper label="Protein" value={`${whole(s.proteinGoal)} g`} onChange={(up) => updateSettings({ proteinGoal: clamp(s.proteinGoal + (up ? 5 : -5), 20, 400) })} />
        <Stepper label="Water" value={Volume.text(unit, s.waterGoalMl)} onChange={(up) => updateSettings({ waterGoalMl: Volume.steppedGoal(unit, s.waterGoalMl, up) })} />
        <label className="row">
          <span className="row-label">Drink Volumes</span>
          <select value={s.volumeUnit} onChange={(e) => updateSettings({ volumeUnit: e.target.value })}>
            <option value="auto">Automatic</option>
            <option value="ml">Millilitres</option>
            <option value="floz">Fluid ounces</option>
          </select>
        </label>
      </Section>

      <Section title="Your Log" footer="The log lives in this browser only. Export a backup to move it to another browser or keep a copy.">
        <Row label="Entries" value={String(meals.length)} />
        <button
          className="link-button"
          onClick={async () => {
            const blob = new Blob([JSON.stringify({ app: 'platewise', version: 1, meals: await allMeals() })], { type: 'application/json' });
            const a = document.createElement('a');
            a.href = URL.createObjectURL(blob);
            a.download = `platewise-${new Date().toISOString().slice(0, 10)}.json`;
            a.click();
            URL.revokeObjectURL(a.href);
          }}
        >
          Export Backup
        </button>
        <label className="link-button file-label">
          Restore Backup…
          <input
            type="file"
            accept="application/json,.json"
            hidden
            onChange={async (e) => {
              const file = e.target.files?.[0];
              e.target.value = '';
              if (!file) return;
              try {
                const data = JSON.parse(await file.text());
                if (data?.app !== 'platewise' || !Array.isArray(data.meals)) throw new Error('This is not a Platewise backup.');
                if (!confirm(`Replace the ${meals.length} entries here with the ${data.meals.length} in this backup?`)) return;
                await replaceAll(data.meals);
                setBackupMessage(`Restored ${data.meals.length} entries.`);
              } catch (err) {
                setBackupMessage(`Couldn't restore: ${(err as Error).message}`);
              }
            }}
          />
        </label>
        {backupMessage && <p className="small">{backupMessage}</p>}
      </Section>

      <Section title="About">
        <p className="muted small">🔒 Photos you analyse, any depth measurements, any scale reference and any note are sent to Anthropic's API. Your meal log and anything read from Apple Health stay in this browser, apart from the entries you send to Health.</p>
        <p className="muted small">📜 Menu Lens reads a menu's text in this browser and sends that text, not the picture, to Anthropic to find the dishes. Dish names are then looked up on Wikipedia for photos.</p>
        <p className="muted small">ℹ️ Nutrition figures are estimates made from a photo. They are not medical advice.</p>
      </Section>
    </div>
  );
}

/** Step-by-step instructions for the two shortcuts, with this site's own address filled in. */
function HealthSetup() {
  const readUrl = returnUrl('health-data=');
  return (
    <details className="more" open={false}>
      <summary>Set up the shortcuts (once, on iPhone)</summary>
      <div className="guide">
        <h4>1. “{SAVE_SHORTCUT}”: writes entries to Health</h4>
        <ol>
          <li>In the Shortcuts app, tap +, and name the shortcut <b>{SAVE_SHORTCUT}</b> exactly.</li>
          <li>Add <b>Get Dictionary from Input</b> (input: Shortcut Input).</li>
          <li>Add <b>Get Dictionary Value</b> for key <code>entries</code>.</li>
          <li>Add <b>Repeat with Each</b> item in Dictionary Value.</li>
          <li>Inside the repeat, add <b>Get Dictionary Value</b> for key <code>date</code> of Repeat Item, and rename it “Date”.</li>
          <li>
            For each nutrient you want in Health, add <b>Get Dictionary Value</b> for its key from Repeat Item, then <b>Log Health Sample</b> with that
            type, the value, and Date. Start with the first four; add the rest the same way.
            <table className="keys">
              <thead><tr><th>Key</th><th>Health type</th><th>Unit</th></tr></thead>
              <tbody>
                {HEALTH_FIELDS.map((f) => (
                  <tr key={f.key}><td><code>{f.key}</code></td><td>{f.health}</td><td>{f.unit}</td></tr>
                ))}
              </tbody>
            </table>
          </li>
          <li>Run it once from Shortcuts and allow Health access when asked.</li>
        </ol>
        <p className="muted small">Platewise opens this shortcut with the entries waiting, and it comes back here when it has finished.</p>

        <h4>2. “{READ_SHORTCUT}”: reads activity into Platewise</h4>
        <ol>
          <li>Make a new shortcut named <b>{READ_SHORTCUT}</b>.</li>
          <li><b>Find Health Samples</b> where Type is Active Energy and Start Date is today, then <b>Calculate Statistics</b> (Sum). Do the same for Resting Energy and Steps.</li>
          <li><b>Find Health Samples</b> where Type is Weight, sorted by Start Date, latest first, limit 1. Optionally the same for Body Fat Percentage.</li>
          <li>
            Add a <b>Dictionary</b> with these keys (leave out any you skipped): <code>date</code> (Current Date, format <code>yyyy-MM-dd</code>),{' '}
            <code>active_kcal</code>, <code>resting_kcal</code>, <code>steps</code>, <code>weight</code>, <code>body_fat_pct</code>,{' '}
            <code>sleep_hours</code>.
          </li>
          <li><b>URL Encode</b> the Dictionary, then <b>Open URLs</b> with: <code className="wrap">{readUrl}</code> followed by the URL Encoded Text.</li>
        </ol>
        <p className="muted small">
          Optional extras the app understands: <code>workouts</code> (a list of name, start, minutes, kcal), <code>glucose</code> (a list of date, value, unit)
          for the chart on a meal, and <code>weight_history</code> (a list of date, value, unit) for Trends.
        </p>
      </div>
    </details>
  );
}
