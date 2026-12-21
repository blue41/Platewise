import type { Meal } from '../store/db';
import { dismissStale, prepareSend, READ_SHORTCUT, shortcutUrl, useHealth } from '../store/health';
import { Section } from './components';

/** What is waiting for Apple Health, and the buttons that run the shortcuts. */
export function HealthBanner({ meals }: { meals: Meal[] }) {
  const health = useHealth();
  const pending = health.pending.filter((id) => meals.some((m) => m.id === id && !m.isSample));
  return (
    <>
      {(pending.length > 0 || health.stale.length > 0) && (
        <Section title="Apple Health">
          {pending.length > 0 && (
            <div className="health-row">
              <span>{pending.length === 1 ? '1 entry is' : `${pending.length} entries are`} waiting to go to Apple Health.</span>
              <button
                className="primary small-button"
                data-testid="send-health"
                onClick={() => {
                  const url = prepareSend(meals);
                  if (url) location.href = url;
                }}
              >
                Send
              </button>
            </div>
          )}
          {health.stale.map((s) => (
            <div key={s.id} className="health-row stale">
              <span className="small">
                ⚠ “{s.name}” ({new Date(s.date).toLocaleString(undefined, { dateStyle: 'short', timeStyle: 'short' })}) was{' '}
                {s.deleted ? 'deleted' : 'changed'} after it went to Health. Shortcuts can't change or remove Health entries, so delete the old one in the
                Health app (Browse → Nutrition → Dietary Energy → Show All Data, then Edit).
                {!s.deleted && ' The new figures are queued above.'}
              </span>
              <button className="link-button" onClick={() => dismissStale(s.id)}>Done</button>
            </div>
          ))}
        </Section>
      )}
      <div className="health-refresh">
        <a className="link-button" href={shortcutUrl(READ_SHORTCUT, undefined, 'health-read')}>
          ↻ Read Apple Health
        </a>
        {health.lastImport && (
          <span className="muted small">Updated {new Date(health.lastImport).toLocaleTimeString(undefined, { timeStyle: 'short' })}</span>
        )}
      </div>
    </>
  );
}
