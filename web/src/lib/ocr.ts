import type { MenuLine } from '../core/menu';

/**
 * Text recognition in the browser with Tesseract.js, standing in for Apple's
 * Vision framework. The engine and English model (about 7 MB) are served
 * from this site (copied into public/tesseract at build time), loaded the
 * first time Menu Lens reads text, then cached. The picture never leaves the device.
 */

type Worker = Awaited<ReturnType<typeof import('tesseract.js')['createWorker']>>;
let worker: Promise<Worker> | undefined;

function getWorker(): Promise<Worker> {
  const at = (path: string) => new URL(`tesseract/${path}`, document.baseURI).href;
  worker ??= import('tesseract.js').then(({ createWorker }) =>
    createWorker('eng', 1, { workerPath: at('worker.min.js'), corePath: at('core'), langPath: at('lang'), gzip: true }),
  );
  return worker;
}

/** Starts the download early so the first reading is quicker. */
export function warmUpOcr() {
  void getWorker().catch(() => {
    worker = undefined;
  });
}

/** The lines of text in a picture, with boxes from 0 to 1. */
export async function recognizeLines(source: HTMLCanvasElement): Promise<MenuLine[]> {
  const w = await getWorker();
  const { data } = await w.recognize(source, {}, { blocks: true, text: false });
  const lines: MenuLine[] = [];
  for (const block of data.blocks ?? []) {
    for (const paragraph of block.paragraphs) {
      for (const line of paragraph.lines) {
        const text = line.text.replace(/\s+/g, ' ').trim();
        // Short or low-confidence scraps are mostly noise from the background.
        if (text.length < 3 || line.confidence < 45 || !/[a-zA-ZÀ-ɏ]{2}/.test(text)) continue;
        const { x0, y0, x1, y1 } = line.bbox;
        lines.push({
          index: lines.length,
          text,
          box: { x: x0 / source.width, y: y0 / source.height, width: (x1 - x0) / source.width, height: (y1 - y0) / source.height },
        });
      }
    }
  }
  return lines;
}

/** A canvas no larger than `maxEdge` on its long side, which keeps recognition quick. */
export function scaledCanvas(image: CanvasImageSource, width: number, height: number, maxEdge = 1600): HTMLCanvasElement {
  const ratio = Math.min(1, maxEdge / Math.max(width, height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.round(width * ratio);
  canvas.height = Math.round(height * ratio);
  canvas.getContext('2d')!.drawImage(image, 0, 0, canvas.width, canvas.height);
  return canvas;
}
