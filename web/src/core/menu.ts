import { ClaudeError } from './errors';
import { extractJson } from './payload';
import { MAX_DISHES, MENU_SYSTEM } from './promptText';

export { MAX_DISHES, MENU_SYSTEM };

export interface Box { x: number; y: number; width: number; height: number }

/** One line of text recognised on a menu. `box` is in the image, 0 to 1, origin top left. */
export interface MenuLine { index: number; text: string; box: Box }

export interface MenuDish {
  /** The recognised line it was found on, as text. */
  lineText: string;
  name: string;
  /** One sentence on what the dish is. */
  description: string;
  /** What to look up for a photo. Empty when no particular dish could be named. */
  photoSearch: string;
}

export const dishId = (d: MenuDish) => menuKey(d.lineText);

export const MENU_MAX_TOKENS = 8_000;

export function menuUserText(lines: string[]): string {
  return 'Recognised lines:\n' + lines.map((l, i) => `${i}: ${l}`).join('\n');
}

export function menuSchema() {
  return {
    type: 'object',
    properties: {
      dishes: {
        type: 'array',
        items: {
          type: 'object',
          properties: {
            line: { type: 'integer', description: 'The number of the recognised line the dish name is on.' },
            name: { type: 'string', description: 'The dish name, tidied up, without the price.' },
            description: { type: 'string', description: 'One plain sentence saying what the dish is.' },
            photo_search: { type: 'string', description: 'English Wikipedia article title for this kind of dish, or an empty string when unsure.' },
          },
          required: ['line', 'name', 'description', 'photo_search'],
          additionalProperties: false,
        },
      },
    },
    required: ['dishes'],
    additionalProperties: false,
  };
}

export function menuRequestBody(modelId: string, lines: string[]) {
  return {
    model: modelId,
    max_tokens: MENU_MAX_TOKENS,
    system: MENU_SYSTEM,
    output_config: { effort: 'low', format: { type: 'json_schema', schema: menuSchema() } },
    messages: [{ role: 'user', content: menuUserText(lines) }],
  };
}

/** Reads the answer, dropping dishes that point at a missing line, have no name, or repeat a line. */
export function decodeMenu(text: string, lines: string[]): MenuDish[] {
  let json: Record<string, unknown>;
  try {
    json = extractJson(text);
  } catch {
    throw ClaudeError.malformed('The reply did not match the expected format.');
  }
  if (!Array.isArray(json.dishes)) throw ClaudeError.malformed('The reply did not match the expected format.');
  const seen = new Set<number>();
  const dishes: MenuDish[] = [];
  for (const d of json.dishes as Record<string, unknown>[]) {
    const line = d?.line;
    const name = typeof d?.name === 'string' ? d.name.trim() : '';
    if (typeof line !== 'number' || !Number.isInteger(line) || line < 0 || line >= lines.length || !name || seen.has(line)) continue;
    seen.add(line);
    dishes.push({
      lineText: lines[line],
      name,
      description: typeof d.description === 'string' ? d.description.trim() : '',
      photoSearch: typeof d.photo_search === 'string' ? d.photo_search.trim() : '',
    });
    if (dishes.length === MAX_DISHES) break;
  }
  return dishes;
}

/** Letters and digits only, lower case, so spacing and punctuation slips don't matter. */
export function menuKey(text: string): string {
  return Array.from(text.toLowerCase()).filter((c) => /[\p{L}\p{N}]/u.test(c)).join('');
}

/** How alike two lines are, 0 to 1, by the pairs of letters they share. */
export function similarity(a: string, b: string): number {
  const x = Array.from(menuKey(a));
  const y = Array.from(menuKey(b));
  if (x.join('') === y.join('')) return x.length === 0 ? 0 : 1;
  if (x.length < 2 || y.length < 2) return 0;
  const pairs = (s: string[]) => {
    const counts = new Map<string, number>();
    for (let i = 0; i < s.length - 1; i++) {
      const p = s[i] + s[i + 1];
      counts.set(p, (counts.get(p) ?? 0) + 1);
    }
    return counts;
  };
  const px = pairs(x);
  const py = pairs(y);
  let shared = 0;
  for (const [p, c] of px) shared += Math.min(c, py.get(p) ?? 0);
  return (2 * shared) / (x.length - 1 + y.length - 1);
}

/** Lines this alike or more count as the same line seen again. */
export const SAME_LINE = 0.7;

/** Where each dish is in the recognised lines. A dish whose line is not found is left out. */
export function locate(dishes: MenuDish[], lines: MenuLine[]): Map<string, Box> {
  const taken = new Set<number>();
  const boxes = new Map<string, Box>();
  for (const dish of dishes) {
    let best: { index: number; score: number } | undefined;
    lines.forEach((line, index) => {
      if (taken.has(index)) return;
      const score = similarity(dish.lineText, line.text);
      if (score >= SAME_LINE && score > (best?.score ?? 0)) best = { index, score };
    });
    if (best) {
      taken.add(best.index);
      boxes.set(dishId(dish), lines[best.index].box);
    }
  }
  return boxes;
}

/** A photo of a dish and who to credit for it. */
export interface DishPhoto {
  title: string;
  imageUrl: string;
  /** The file's page on Wikimedia Commons. */
  pageUrl: string;
  fileName: string;
  artist: string;
  license: string;
}

/** Looking a dish up on Wikipedia for its lead photo. No key; only the dish name is sent. */
export const DishPhotoSearch = {
  searchUrl(term: string): string {
    const params = new URLSearchParams({
      action: 'query', format: 'json', origin: '*', generator: 'search', gsrsearch: term, gsrlimit: '3',
      prop: 'pageimages|description', piprop: 'thumbnail|name', pithumbsize: '640', pilicense: 'any',
    });
    return `https://en.wikipedia.org/w/api.php?${params}`;
  },

  creditUrl(fileName: string): string {
    const params = new URLSearchParams({
      action: 'query', format: 'json', origin: '*', titles: `File:${fileName}`, prop: 'imageinfo',
      iiprop: 'extmetadata', iiextmetadatafilter: 'Artist|LicenseShortName',
    });
    return `https://commons.wikimedia.org/w/api.php?${params}`;
  },

  foodWords: [
    'dish', 'food', 'dessert', 'soup', 'stew', 'noodle', 'pasta', 'pizza', 'salad', 'sandwich', 'burger',
    'drink', 'beverage', 'cocktail', 'coffee', 'tea', 'wine', 'beer', 'juice', 'cake', 'bread', 'pastry',
    'sauce', 'rice', 'cuisine', 'snack', 'curry', 'dumpling', 'cheese', 'meat', 'fish', 'seafood', 'chicken',
    'beef', 'pork', 'lamb', 'egg', 'potato', 'vegetable', 'fruit', 'sweet', 'confection', 'pie', 'pudding',
    'sausage', 'omelette', 'pancake', 'taco', 'sushi', 'roll', 'fried', 'baked', 'grilled', 'roasted', 'breakfast',
    'appetizer', 'starter', 'condiment', 'ice cream', 'chocolate', 'biscuit', 'cookie', 'porridge', 'kebab', 'wrap',
  ],

  otherWords: [
    'company', 'restaurant', 'chain', 'film', 'series', 'novel', 'album', 'song', 'band', 'writer', 'politician',
    'chef', 'festival', 'name', 'town', 'village', 'city', 'footballer', 'actor', 'actress', 'singer', 'brand',
    'documentary', 'television', 'episode', 'game', 'surname', 'disambiguation', 'technique', 'trend',
  ],

  looksLikeFood(description: string | undefined): boolean {
    const text = (description ?? '').toLowerCase();
    if (!text || this.otherWords.some((w) => text.includes(w))) return false;
    return this.foodWords.some((w) => text.includes(w));
  },

  /** The first hit that is about food and has a photo. Undefined is normal: a wrong photo is worse than none. */
  pick(response: unknown): DishPhoto | undefined {
    const pages = (response as { query?: { pages?: Record<string, Record<string, unknown>> } })?.query?.pages;
    if (!pages) return undefined;
    const sorted = Object.values(pages).sort((a, b) => ((a.index as number) ?? Infinity) - ((b.index as number) ?? Infinity));
    for (const page of sorted) {
      const file = page.pageimage as string | undefined;
      const source = (page.thumbnail as { source?: string } | undefined)?.source;
      if (!this.looksLikeFood(page.description as string | undefined) || !file || !source) continue;
      const ext = file.split('.').pop()?.toLowerCase() ?? '';
      if (!['jpg', 'jpeg', 'webp'].includes(ext)) continue;
      return {
        title: String(page.title ?? ''),
        imageUrl: source,
        pageUrl: `https://commons.wikimedia.org/wiki/File:${encodeURIComponent(file)}`,
        fileName: file,
        artist: '',
        license: '',
      };
    }
    return undefined;
  },

  /** The photographer and licence for a file, as plain text. */
  credit(response: unknown): { artist: string; license: string } | undefined {
    const pages = (response as { query?: { pages?: Record<string, { imageinfo?: { extmetadata?: Record<string, { value: string }> }[] }> } })?.query?.pages;
    const meta = pages ? Object.values(pages)[0]?.imageinfo?.[0]?.extmetadata : undefined;
    if (!meta) return undefined;
    return { artist: this.plainText(meta.Artist?.value ?? ''), license: this.plainText(meta.LicenseShortName?.value ?? '') };
  },

  /** Commons stores the artist as HTML; only the words are wanted. */
  plainText(html: string): string {
    let text = html.replace(/<[^>]+>/g, '');
    const entities: Record<string, string> = { '&amp;': '&', '&quot;': '"', '&#039;': "'", '&lt;': '<', '&gt;': '>', '&nbsp;': ' ' };
    for (const [e, c] of Object.entries(entities)) text = text.split(e).join(c);
    return text.trim().slice(0, 80);
  },
};

/** Looks a dish photo up on Wikipedia, with its credit when available. */
export async function fetchDishPhoto(term: string, fetcher: typeof fetch = fetch): Promise<DishPhoto | undefined> {
  const getJson = async (url: string) => {
    try {
      const r = await fetcher(url);
      return r.ok ? await r.json() : undefined;
    } catch {
      return undefined;
    }
  };
  const photo = DishPhotoSearch.pick(await getJson(DishPhotoSearch.searchUrl(term)));
  if (!photo) return undefined;
  // The credit is best effort; the source link is always shown.
  const credit = DishPhotoSearch.credit(await getJson(DishPhotoSearch.creditUrl(photo.fileName)));
  return credit ? { ...photo, ...credit } : photo;
}

/**
 * The dish under `point`, or the nearest within `reach`. The current one is
 * kept unless another is clearly closer, so the card does not flicker.
 */
export function focusedDish(point: { x: number; y: number }, boxes: Map<string, Box>, current: string | undefined, reach: number, stickiness = 8): string | undefined {
  const distance = (r: Box) => {
    const dx = Math.max(r.x - point.x, 0, point.x - (r.x + r.width));
    const dy = Math.max(r.y - point.y, 0, point.y - (r.y + r.height));
    return Math.hypot(dx, dy);
  };
  const ranked = [...boxes.entries()]
    .map(([id, box]) => ({ id, distance: distance(box) }))
    .filter((r) => r.distance <= reach)
    .sort((a, b) => a.distance - b.distance || a.id.localeCompare(b.id));
  const nearest = ranked[0];
  if (!nearest) return undefined;
  const held = current ? ranked.find((r) => r.id === current) : undefined;
  if (held && held.distance <= nearest.distance + stickiness) return current;
  return nearest.id;
}

/** Maps a box inside an image to where it appears in a view (fill crops, fit letterboxes). */
export function fitRect(box: Box, image: { width: number; height: number }, view: { width: number; height: number }, fill: boolean): Box {
  if (!(image.width > 0 && image.height > 0 && view.width > 0 && view.height > 0)) return { x: 0, y: 0, width: 0, height: 0 };
  const sx = view.width / image.width, sy = view.height / image.height;
  const scale = fill ? Math.max(sx, sy) : Math.min(sx, sy);
  const shown = { width: image.width * scale, height: image.height * scale };
  const origin = { x: (view.width - shown.width) / 2, y: (view.height - shown.height) / 2 };
  return { x: origin.x + box.x * shown.width, y: origin.y + box.y * shown.height, width: box.width * shown.width, height: box.height * shown.height };
}
