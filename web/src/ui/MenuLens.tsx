import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { ClaudeClient, modelNamed } from '../core/claude';
import { ClaudeError } from '../core/errors';
import { type Box, type DishPhoto, dishId, fetchDishPhoto, fitRect, focusedDish, locate, type MenuDish, type MenuLine } from '../core/menu';
import { demoMenu, demoMenuDishes } from '../lib/demo';
import { loadImage } from '../lib/image';
import { recognizeLines, scaledCanvas, warmUpOcr } from '../lib/ocr';
import { getSettings } from '../store/settings';
import { useCameraStream } from './CameraCapture';

export type MenuSource = { kind: 'camera' } | { kind: 'photo'; image: string } | { kind: 'demo' };

type PhotoState = { status: 'loading' } | { status: 'found'; photo: DishPhoto } | { status: 'none' };

/** Looks dish photos up on Wikipedia and keeps them in memory while Menu Lens is open. */
function useDishPhotos() {
  const [states, setStates] = useState<Record<string, PhotoState>>({});
  const started = useRef(new Set<string>());
  const load = useCallback((dish: MenuDish) => {
    const key = dish.photoSearch.toLowerCase();
    if (!key || started.current.has(key)) return;
    started.current.add(key);
    setStates((s) => ({ ...s, [key]: { status: 'loading' } }));
    void fetchDishPhoto(dish.photoSearch).then((photo) =>
      setStates((s) => ({ ...s, [key]: photo ? { status: 'found', photo } : { status: 'none' } })),
    );
  }, []);
  const state = (dish: MenuDish): PhotoState => (dish.photoSearch ? states[dish.photoSearch.toLowerCase()] ?? { status: 'loading' } : { status: 'none' });
  return { load, state };
}

/**
 * Shows what the dishes on a menu look like. Text is recognised in the
 * browser; on Read Menu the lines (not the picture) go to Claude, which says
 * which are dishes. Point at a dish (live camera) or tap it (photo) for its card.
 */
export function MenuLens({ source, onClose }: { source: MenuSource; onClose: () => void }) {
  const live = source.kind === 'camera';
  const video = useRef<HTMLVideoElement>(null);
  const stage = useRef<HTMLDivElement>(null);
  const camera = useCameraStream(video, live);
  const [still, setStill] = useState<{ image: string; width: number; height: number }>();
  const [lines, setLines] = useState<MenuLine[]>([]);
  const [frameSize, setFrameSize] = useState({ width: 0, height: 0 });
  const [viewSize, setViewSize] = useState({ width: 0, height: 0 });
  const [dishes, setDishes] = useState<MenuDish[]>([]);
  const [status, setStatus] = useState('');
  const [reading, setReading] = useState(false);
  const [error, setError] = useState<string>();
  const [focused, setFocused] = useState<string>();
  const [enlarged, setEnlarged] = useState<MenuDish>();
  const photos = useDishPhotos();

  // Keep the stage's size for mapping boxes onto it.
  useEffect(() => {
    const el = stage.current;
    if (!el) return;
    const observer = new ResizeObserver(() => setViewSize({ width: el.clientWidth, height: el.clientHeight }));
    observer.observe(el);
    return () => observer.disconnect();
  }, []);

  // A still picture: the demo uses its drawn lines; a photo is read once.
  useEffect(() => {
    if (source.kind === 'demo') {
      const demo = demoMenu();
      setStill({ image: demo.image, width: demo.width, height: demo.height });
      setFrameSize({ width: demo.width, height: demo.height });
      setLines(demo.lines);
      setStatus('Tap Read Menu to find the dishes.');
      return;
    }
    if (source.kind === 'photo') {
      let cancelled = false;
      setStatus('Reading the text on this photo…');
      void (async () => {
        try {
          const img = await loadImage(source.image);
          if (cancelled) return;
          setStill({ image: source.image, width: img.naturalWidth, height: img.naturalHeight });
          setFrameSize({ width: img.naturalWidth, height: img.naturalHeight });
          const found = await recognizeLines(scaledCanvas(img, img.naturalWidth, img.naturalHeight));
          if (cancelled) return;
          setLines(found);
          setStatus(found.length ? `Found ${found.length} lines of text. Tap Read Menu.` : 'No text found on this photo. Try a sharper, closer one.');
        } catch (e) {
          if (!cancelled) setError(`Text recognition failed: ${(e as Error).message}`);
        }
      })();
      return () => {
        cancelled = true;
      };
    }
    warmUpOcr();
  }, [source]);

  // The live camera: read the text about once a second.
  useEffect(() => {
    if (!live || !camera.ready) return;
    let stopped = false;
    setStatus('Point at a menu. Reading text…');
    void (async () => {
      while (!stopped) {
        const v = video.current;
        if (v && v.videoWidth) {
          const frame = scaledCanvas(v, v.videoWidth, v.videoHeight, 1280);
          try {
            const found = await recognizeLines(frame);
            if (stopped) return;
            setFrameSize({ width: v.videoWidth, height: v.videoHeight });
            setLines(found);
          } catch (e) {
            setError(`Text recognition failed: ${(e as Error).message}`);
            return;
          }
        }
        await new Promise((r) => setTimeout(r, 400));
      }
    })();
    return () => {
      stopped = true;
    };
  }, [live, camera.ready]);

  const boxes = useMemo(() => {
    const found = locate(dishes, lines);
    const view = new Map<string, Box>();
    for (const [id, box] of found) view.set(id, fitRect(box, frameSize, viewSize, live));
    return view;
  }, [dishes, lines, frameSize, viewSize, live]);

  // Live: the dish nearest the centre of the viewfinder is the one shown.
  useEffect(() => {
    if (!live) return;
    setFocused((current) => focusedDish({ x: viewSize.width / 2, y: viewSize.height / 2 }, boxes, current, 70));
  }, [live, boxes, viewSize]);

  useEffect(() => {
    if (live && dishes.length) setStatus(`${boxes.size} of ${dishes.length} dishes in view. Hover the centre over one.`);
  }, [live, dishes.length, boxes.size]);

  const focusedDishObj = dishes.find((d) => dishId(d) === focused);
  useEffect(() => {
    if (focusedDishObj) photos.load(focusedDishObj);
  }, [focusedDishObj, photos]);

  const readMenu = async () => {
    const texts = lines.map((l) => l.text);
    if (!texts.length) {
      setStatus('No text in view yet. Hold the menu steady and closer.');
      return;
    }
    setReading(true);
    setError(undefined);
    try {
      const found =
        source.kind === 'demo'
          ? (await new Promise((r) => setTimeout(r, 600)), demoMenuDishes(texts))
          : await new ClaudeClient(getSettings().apiKey, modelNamed(getSettings().modelId)).readMenu(texts);
      setDishes(found);
      found.forEach((d) => photos.load(d));
      setStatus(found.length ? (live ? `Found ${found.length} dishes. Hover the centre over one.` : `Found ${found.length} dishes. Tap one.`) : "Claude didn't find any dishes in this text.");
    } catch (e) {
      setError(e instanceof ClaudeError ? e.message : String(e));
    } finally {
      setReading(false);
    }
  };

  const tap = (e: React.MouseEvent<HTMLDivElement>) => {
    if (live) return;
    const rect = e.currentTarget.getBoundingClientRect();
    setFocused((current) => focusedDish({ x: e.clientX - rect.left, y: e.clientY - rect.top }, boxes, current, 30, 0));
  };

  const focusBox = focused ? boxes.get(focused) : undefined;

  return (
    <div className="lens" role="dialog" aria-label="Menu Lens">
      <div className="lens-stage" ref={stage} onClick={tap}>
        {live ? <video ref={video} playsInline muted className="lens-video" /> : still && <img src={still.image} alt="Menu" className="lens-still" />}
        {[...boxes.entries()].map(([id, b]) => (
          <div key={id} className={`lens-box ${id === focused ? 'on' : ''}`} style={{ left: b.x - 4, top: b.y - 3, width: b.width + 8, height: b.height + 6 }} />
        ))}
        {live && <div className="lens-crosshair" aria-hidden />}
        {focusedDishObj && focusBox && (
          <DishCard
            dish={focusedDishObj}
            photo={photos.state(focusedDishObj)}
            anchor={focusBox}
            viewHeight={viewSize.height}
            onOpen={() => setEnlarged(focusedDishObj)}
          />
        )}
      </div>
      <div className="lens-top">
        <button className="bar-button light" onClick={onClose}>Done</button>
        <span className="lens-title">Menu Lens</span>
        <span className="bar-button" />
      </div>
      <div className="lens-bottom">
        <p className="lens-status" role="status">{error ?? camera.error ?? status}</p>
        <button className="primary" onClick={readMenu} disabled={reading || (!lines.length && source.kind !== 'camera')} data-testid="read-menu">
          {reading ? 'Reading…' : dishes.length ? 'Read Again' : 'Read Menu'}
        </button>
        <p className="muted small light">
          Text is read in this browser; only the text goes to Claude. Photos come from Wikipedia and show a typical dish, not this restaurant's.
        </p>
      </div>
      {enlarged && <DishDetail dish={enlarged} photo={photos.state(enlarged)} onClose={() => setEnlarged(undefined)} />}
    </div>
  );
}

function DishCard({ dish, photo, anchor, viewHeight, onOpen }: { dish: MenuDish; photo: PhotoState; anchor: Box; viewHeight: number; onOpen: () => void }) {
  // Above the line when there is room, otherwise below it.
  const above = anchor.y > 190;
  const style = above ? { bottom: viewHeight - anchor.y + 8 } : { top: anchor.y + anchor.height + 8 };
  return (
    <button className="dish-card" style={style} onClick={(e) => { e.stopPropagation(); onOpen(); }} data-testid="dish-card">
      <span className="dish-photo">
        {photo.status === 'found' ? <img src={photo.photo.imageUrl} alt={dish.name} /> : <span className="muted small">{photo.status === 'loading' ? '…' : 'No photo'}</span>}
      </span>
      <span className="dish-text">
        <span className="strong">{dish.name}</span>
        <span className="small block">{dish.description}</span>
      </span>
    </button>
  );
}

function DishDetail({ dish, photo, onClose }: { dish: MenuDish; photo: PhotoState; onClose: () => void }) {
  return (
    <div className="alert" role="dialog" aria-label={dish.name} onClick={onClose}>
      <div className="dish-detail" onClick={(e) => e.stopPropagation()}>
        {photo.status === 'found' ? <img src={photo.photo.imageUrl} alt={dish.name} /> : <div className="dish-none">{photo.status === 'loading' ? 'Loading photo…' : 'No photo for this dish'}</div>}
        <h3>{dish.name}</h3>
        <p>{dish.description}</p>
        {photo.status === 'found' && (
          <p className="muted small">
            A typical {photo.photo.title} from Wikipedia, not this restaurant's.{' '}
            {photo.photo.artist && <>Photo: {photo.photo.artist}. </>}
            {photo.photo.license && <>{photo.photo.license}. </>}
            <a href={photo.photo.pageUrl} target="_blank" rel="noreferrer">Source</a>
          </p>
        )}
        <button className="primary" onClick={onClose}>Close</button>
      </div>
    </div>
  );
}
