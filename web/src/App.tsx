import { useEffect, useState } from 'react';
import { allMeals, type Meal, subscribe } from './store/db';
import { cancelSend, confirmSent, importHealthData } from './store/health';
import { setFailureListener } from './lib/logging';
import { type LidarHandoff, takeHandoff } from './lib/lidarHandoff';
import { MenuLens, type MenuSource } from './ui/MenuLens';
import { SettingsView } from './ui/SettingsView';
import { TodayView } from './ui/TodayView';
import { TrendsView } from './ui/TrendsView';

type Tab = 'today' | 'trends' | 'settings';

function useMeals(): Meal[] {
  const [meals, setMeals] = useState<Meal[]>([]);
  useEffect(() => {
    const load = () => void allMeals().then(setMeals).catch((e) => console.error('[platewise storage] reading the log failed', e));
    load();
    return subscribe(load);
  }, []);
  return meals;
}

export function App() {
  const meals = useMeals();
  const [tab, setTab] = useState<Tab>('today');
  const [menu, setMenu] = useState<MenuSource>();
  const [alert, setAlert] = useState<{ title: string; message: string }>();
  const [toast, setToast] = useState<string>();
  const [handoff, setHandoff] = useState<LidarHandoff>();

  useEffect(() => setFailureListener((message) => setAlert({ title: "Couldn't Save", message })), []);

  // The Apple Health shortcuts come back to the app with a note after the # in the address.
  useEffect(() => {
    const handle = async () => {
      const hash = location.hash.slice(1);
      if (!hash) return;
      if (hash.startsWith('lidar=')) {
        try {
          const h = takeHandoff();
          if (h) {
            setTab('today');
            setHandoff(h);
          }
        } catch (e) {
          setAlert({ title: "Couldn't Open the LiDAR Photo", message: `The Platewise app sent something this page couldn't read: ${(e as Error).message}` });
        }
        return;
      }
      history.replaceState(null, '', location.pathname + location.search);
      if (hash === 'health-sent') {
        confirmSent(await allMeals());
        setToast('Sent to Apple Health');
      } else if (hash === 'health-cancelled') {
        cancelSend();
      } else if (hash.startsWith('health-data=')) {
        try {
          const r = importHealthData(decodeURIComponent(hash.slice('health-data='.length)));
          setToast(`Read ${r.days === 1 ? 'today' : `${r.days} days`} from Apple Health`);
        } catch (e) {
          setAlert({ title: "Couldn't Read Apple Health", message: `The shortcut sent something Platewise couldn't read: ${(e as Error).message}` });
        }
      }
    };
    void handle();
    window.addEventListener('hashchange', handle);
    return () => window.removeEventListener('hashchange', handle);
  }, []);

  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => setToast(undefined), 3000);
    return () => clearTimeout(t);
  }, [toast]);

  return (
    <div className="app">
      <main>
        {tab === 'today' && <TodayView meals={meals} openSettings={() => setTab('settings')} openMenu={setMenu} handoff={handoff} clearHandoff={() => setHandoff(undefined)} />}
        {tab === 'trends' && <TrendsView meals={meals} />}
        {tab === 'settings' && <SettingsView meals={meals} />}
      </main>
      <nav className="tabbar" aria-label="Sections">
        {([
          ['today', '🍴', 'Today'],
          ['trends', '📊', 'Trends'],
          ['settings', '⚙️', 'Settings'],
        ] as [Tab, string, string][]).map(([id, icon, label]) => (
          <button key={id} className={tab === id ? 'on' : ''} aria-current={tab === id ? 'page' : undefined} onClick={() => setTab(id)}>
            <span className="tab-icon" aria-hidden>{icon}</span>
            {label}
          </button>
        ))}
      </nav>
      {menu && <MenuLens source={menu} onClose={() => setMenu(undefined)} />}
      {toast && <div className="toast" role="status">{toast}</div>}
      {alert && (
        <div className="alert" role="alertdialog">
          <div className="alert-box">
            <h3>{alert.title}</h3>
            <p>{alert.message}</p>
            <button className="primary" onClick={() => setAlert(undefined)}>OK</button>
          </div>
        </div>
      )}
    </div>
  );
}
