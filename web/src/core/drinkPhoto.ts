// A port of PlateCore/Sources/PlateCore/DrinkPhoto.swift: drink by photo.
import type { PortionGeometry } from './depth';
import {
  DRINK_KINDS, DRINK_LABEL, DRINK_PRESETS, type DrinkPreset, drinkItem, kindFromPayload, payloadName as kindPayloadName,
  Volume, type VolumeUnit,
} from './drinks';
import { ClaudeError } from './errors';
import { type Confidence, type DrinkKind, type Ingredient, itemNutrients, type Nutrients, newId, nutrients } from './nutrition';
import { depthText } from './prompts';

// MARK: Containers and sizes

export type DrinkContainer = 'glass' | 'bottle' | 'cup' | 'mug' | 'can' | 'other';
export const CONTAINERS: DrinkContainer[] = ['glass', 'bottle', 'cup', 'mug', 'can', 'other'];

export function containerFromPayload(name: unknown): DrinkContainer {
  return CONTAINERS.includes(name as DrinkContainer) ? (name as DrinkContainer) : 'other';
}

/** The word used in "About a glass". */
export const containerNoun = (c: DrinkContainer) => (c === 'other' ? 'drink' : c);

/** A usual full serving, used to call a volume small, about one, or large. */
export function typicalMl(c: DrinkContainer): number {
  switch (c) {
    case 'glass': case 'other': return 250;
    case 'bottle': return 500;
    case 'cup': return 350;
    case 'mug': return 300;
    case 'can': return 330;
  }
}

export const DrinkSizes = {
  minMl: 15,
  maxMl: 3000,

  clamped(volumeMl: number): number {
    if (!Number.isFinite(volumeMl)) return this.minMl;
    return Math.min(Math.max(volumeMl, this.minMl), this.maxMl);
  },

  /**
   * Common sizes for a container, in millilitres, picked to be round numbers in
   * the unit on screen. Beer, wine, cocktails and spirits come in their own sizes.
   */
  common(container: DrinkContainer, kind: DrinkKind, unit: VolumeUnit): number[] {
    const metric = unit === 'ml';
    let sizes: number[];
    switch (kind) {
      case 'beer': sizes = metric ? [330, 440, 500] : [12, 16, 20]; break;
      case 'wine': sizes = metric ? [125, 150, 250] : [4, 5, 8]; break;
      case 'cocktail': sizes = metric ? [90, 120, 180] : [3, 4, 6]; break;
      case 'spirits': sizes = metric ? [30, 45, 60] : [1, 1.5, 2]; break;
      default:
        switch (container) {
          case 'glass': sizes = metric ? [200, 250, 350] : [6, 8, 12]; break;
          case 'bottle': sizes = metric ? [330, 500, 750] : [12, 16.9, 25.4]; break;
          case 'cup': sizes = metric ? [250, 350, 500] : [8, 12, 16]; break;
          case 'mug': sizes = metric ? [250, 350] : [8, 12]; break;
          case 'can': sizes = metric ? [250, 330, 500] : [8.4, 12, 16]; break;
          case 'other': sizes = metric ? [150, 250, 350, 500] : [5, 8, 12, 16]; break;
        }
    }
    return sizes.map((s) => Volume.toMl(unit, s));
  },

  /** One step bigger or smaller: about 25%, landing on a round number in the unit on screen. */
  stepped(volumeMl: number, up: boolean, unit: VolumeUnit): number {
    const current = Volume.fromMl(unit, this.clamped(volumeMl));
    const target = up ? current * 1.25 : current / 1.25;
    const grain = unit === 'ml' ? (target >= 200 ? 10 : 5) : target >= 4 ? 0.5 : 0.25;
    let stepped = Math.round(target / grain) * grain;
    // Rounding must never swallow the step.
    if (up && stepped <= current) stepped = current + grain;
    if (!up && stepped >= current) stepped = current - grain;
    return this.clamped(Volume.toMl(unit, stepped));
  },

  /** "About a glass", "A small bottle", "A large mug". */
  phrase(volumeMl: number, container: DrinkContainer): string {
    const share = volumeMl / typicalMl(container);
    if (share < 0.7) return `A small ${containerNoun(container)}`;
    if (share <= 1.3) return `About a ${containerNoun(container)}`;
    return `A large ${containerNoun(container)}`;
  },

  /** "About a glass · 250 mL". */
  text(volumeMl: number, container: DrinkContainer, unit: VolumeUnit): string {
    return `${this.phrase(volumeMl, container)} · ${Volume.text(unit, volumeMl)}`;
  },
};

// MARK: Presets for a drink known only by kind

/** Typical figures for a drink that fits no preset: fluid and nothing else. */
export const OTHER_PRESET: DrinkPreset = { id: 'other', name: 'Other drink', kind: 'other', servingMl: 250, per100Ml: nutrients({ waterMl: 95 }) };

const TYPICAL_ID: Record<DrinkKind, string> = {
  water: 'water', sparklingWater: 'sparkling', tea: 'blackTea', coffee: 'coffee', milk: 'milk', juice: 'orangeJuice',
  smoothie: 'smoothie', soda: 'cola', sportsDrink: 'sports', energyDrink: 'energy', beer: 'beer', wine: 'wine',
  cocktail: 'cocktail', spirits: 'spirits', other: 'other',
};

/** The preset that stands for a kind of drink when only the kind is known. Covers every kind. */
export function typicalPreset(kind: DrinkKind): DrinkPreset {
  return DRINK_PRESETS.find((p) => p.id === TYPICAL_ID[kind]) ?? OTHER_PRESET;
}

/** The value the model uses for a preset: its id in snake case. */
export const presetPayloadName = (p: DrinkPreset) => p.id.replace(/[A-Z]/g, (c) => '_' + c.toLowerCase());

/** The presets a drink photo can be read as, "other" included. */
export const READABLE_PRESETS: DrinkPreset[] = [...DRINK_PRESETS, OTHER_PRESET];

export function presetNamed(payloadName: string): DrinkPreset {
  return READABLE_PRESETS.find((p) => presetPayloadName(p) === payloadName) ?? OTHER_PRESET;
}

/** The same drink without its sugar, for a diet or zero version. Milk in a latte stays. */
export function sugarFree(p: DrinkPreset): DrinkPreset {
  if (!['soda', 'energyDrink', 'sportsDrink'].includes(p.kind)) return p;
  return { ...p, per100Ml: { ...p.per100Ml, kcal: 0, carbsG: 0, sugarG: 0 } };
}

// MARK: What the photo was read as

export interface DrinkReading {
  /** False when the photo shows no drink. Nothing is logged from it then. */
  isDrink: boolean;
  /** The drink in the person's words: "Water", "Iced latte". */
  name: string;
  /** Where the nutrition, caffeine and alcohol strength come from. */
  preset: DrinkPreset;
  container: DrinkContainer;
  volumeMl: number;
  confidence: Confidence;
  /** One sentence on how it was sized, or what the photo shows instead of a drink. */
  note: string;
}

export const DRINK_PHOTO_SYSTEM: string = "You read drink photos for a food and drink tracking app. The person photographed what they are about to drink so it can be logged without typing anything. Your answer is all the app has to go on: it shows your estimate on a confirm screen, where the person can nudge the size or change the type with a tap.\n\nFind the one drink the photo is about: the container nearest the centre, or the one in the person's hand. Say what the drink is, what it is served in, and how much liquid there is.\n\n- drink: the listed drink it is closest to. The app takes typical nutrition, caffeine and alcohol strength from this choice, so choose by what is in the container, not by the container. Plain still water in any container is \"water\". Coffee with a lot of milk is \"latte\"; black or nearly black coffee is \"coffee\". Use \"other\" only when nothing listed is close.\n- name: two or three plain words for the drink as the person would say it, such as \"Water\", \"Iced latte\", \"Orange juice\" or \"Red wine\".\n- sugar_free: true only when a label or the look of the drink shows a diet, zero or unsweetened version of a drink that normally has sugar.\n- container: glass, bottle, cup (a paper or takeaway cup), mug, can, or other.\n- volume_ml: the liquid in it now, in millilitres. Start from the container's real size: a volume printed on a bottle or can when it is readable, otherwise the usual capacity of that kind of container, judged against whatever gives scale in the photo (a hand, a place setting, a keyboard). Then allow for how full it is, and leave out ice and foam. For reference, a full ordinary tumbler holds about 250 mL, a mug 250 to 350 mL, a can 330 or 355 mL, and a small water bottle 500 mL.\n\nWhen LiDAR measurements are supplied they come from the phone's depth sensor and are real distances. Treat the container's measured height and width as the main size reference, accurate to roughly 10 to 20 percent.\n\nIn note, say in one sentence how you sized it. Give calibrated confidence: \"high\" only when both what the drink is and how much there is are clear.\n\nIf the photo shows no drink, or a container with no liquid you can make out, set is_drink to false and say in note what you see instead. The other fields are ignored then: use \"other\" for drink and container, an empty name, 0 for volume_ml and false for sugar_free.";

export const DRINK_PHOTO_MAX_TOKENS = 8_000;

/** The text that follows the image in the user turn. */
export function drinkPhotoUserText(geometry?: PortionGeometry): string {
  return [
    'Read this photo of a drink.',
    geometry ? depthText(geometry) : 'No depth measurements are available for this photo, so size the container from visual cues alone.',
  ].join('\n\n');
}

export function drinkPhotoSchema(): Record<string, unknown> {
  return {
    type: 'object',
    properties: {
      is_drink: { type: 'boolean', description: 'False when the photo shows no drink.' },
      name: { type: 'string', description: 'Two or three plain words for the drink, e.g. "Water" or "Iced latte".' },
      drink: {
        type: 'string',
        enum: READABLE_PRESETS.map(presetPayloadName),
        description: 'The listed drink it is closest to; "other" when none is close.',
      },
      sugar_free: { type: 'boolean', description: 'True for a diet, zero or unsweetened version of a drink that normally has sugar.' },
      container: {
        type: 'string',
        enum: CONTAINERS,
        description: 'What the drink is served in. "cup" is a paper or takeaway cup.',
      },
      volume_ml: { type: 'number', description: 'The liquid in the container now, in millilitres, without ice or foam.' },
      confidence: { type: 'string', enum: ['low', 'medium', 'high'] },
      note: { type: 'string', description: 'One sentence on how the volume was sized, or what the photo shows instead of a drink.' },
    },
    required: ['is_drink', 'name', 'drink', 'sugar_free', 'container', 'volume_ml', 'confidence', 'note'],
    additionalProperties: false,
  };
}

/** Reads the model's answer. A drink with no usable volume gets the preset's usual serving. */
export function decodeDrinkReading(text: string): DrinkReading {
  const start = text.indexOf('{');
  const end = text.lastIndexOf('}');
  let json: Record<string, unknown> | undefined;
  if (start >= 0 && end > start) {
    try {
      json = JSON.parse(text.slice(start, end + 1));
    } catch {
      json = undefined;
    }
  }
  if (!json || typeof json.is_drink !== 'boolean' || typeof json.drink !== 'string' || typeof json.volume_ml !== 'number') {
    throw ClaudeError.malformed();
  }
  let preset = presetNamed(json.drink);
  if (json.sugar_free === true) preset = sugarFree(preset);
  const volume = Number.isFinite(json.volume_ml) && json.volume_ml > 0 ? json.volume_ml : preset.servingMl;
  const confidence = json.confidence === 'low' || json.confidence === 'high' ? json.confidence : 'medium';
  return {
    isDrink: json.is_drink,
    name: typeof json.name === 'string' ? json.name.trim() : '',
    preset,
    container: containerFromPayload(json.container),
    volumeMl: DrinkSizes.clamped(volume),
    confidence,
    note: typeof json.note === 'string' ? json.note.trim() : '',
  };
}

// MARK: The confirm screen

/** The types offered as chips. A drink read as something else (milk, beer) is offered first. */
export const MAIN_KINDS: DrinkKind[] = ['water', 'coffee', 'tea', 'juice', 'soda'];

/** A drink name as it reads mid-sentence: "Water" becomes "water"; "IPA" and "Coca-Cola" stay. */
export function midSentence(name: string): string {
  if (!name || /[A-Z]/.test(name.slice(1))) return name;
  return name[0].toLowerCase() + name.slice(1);
}

/** The drink on the confirm screen: what the photo was read as, plus changes made by tapping. */
export class DrinkDraft {
  constructor(
    readonly reading: DrinkReading,
    readonly kind: DrinkKind = reading.preset.kind,
    readonly volumeMl: number = DrinkSizes.clamped(reading.volumeMl),
  ) {}

  get chipKinds(): DrinkKind[] {
    return MAIN_KINDS.includes(this.reading.preset.kind) ? MAIN_KINDS : [this.reading.preset.kind, ...MAIN_KINDS];
  }

  /** Everything else, offered under "Other". */
  get otherKinds(): DrinkKind[] {
    return DRINK_KINDS.filter((k) => !this.chipKinds.includes(k));
  }

  /** The preset the photo was read as, or the typical preset of a type picked by hand. */
  get preset(): DrinkPreset {
    return this.kind === this.reading.preset.kind ? this.reading.preset : typicalPreset(this.kind);
  }

  get name(): string {
    const read = this.reading.name.trim();
    return this.kind === this.reading.preset.kind && read ? read : DRINK_LABEL[this.kind];
  }

  /** "Looks like water". */
  get headline(): string {
    return `Looks like ${midSentence(this.name)}`;
  }

  /** The drink as it will be logged. Hydration comes from the kind. */
  get item(): Ingredient {
    return drinkItem(this.name, this.kind, this.volumeMl, this.preset.per100Ml);
  }

  get totals(): Nutrients {
    return itemNutrients(this.item);
  }

  withKind(kind: DrinkKind): DrinkDraft {
    return new DrinkDraft(this.reading, kind, this.volumeMl);
  }

  withVolume(ml: number): DrinkDraft {
    return new DrinkDraft(this.reading, this.kind, DrinkSizes.clamped(ml));
  }

  stepped(up: boolean, unit: VolumeUnit): DrinkDraft {
    return this.withVolume(DrinkSizes.stepped(this.volumeMl, up, unit));
  }

  get canGoSmaller() { return this.volumeMl > DrinkSizes.minMl; }
  get canGoBigger() { return this.volumeMl < DrinkSizes.maxMl; }

  sizeText(unit: VolumeUnit) { return DrinkSizes.text(this.volumeMl, this.reading.container, unit); }
  sizes(unit: VolumeUnit) { return DrinkSizes.common(this.reading.container, this.kind, unit); }
  isSelected(sizeMl: number) { return Math.abs(sizeMl - this.volumeMl) < 0.5; }
}

// MARK: Recent drinks

export const RECENT_DAYS = 14;
export const RECENT_LIMIT = 5;

/** The most recent distinct drinks, newest first. Same name, kind and volume is the same drink. */
export function recentDrinks(
  drinks: { item: Ingredient; date: number }[],
  now = Date.now(),
  leaveOut: (item: Ingredient) => boolean = () => false,
): Ingredient[] {
  const cutoff = now - RECENT_DAYS * 86_400_000;
  const seen = new Set<string>();
  const result: Ingredient[] = [];
  for (const d of [...drinks].sort((a, b) => b.date - a.date)) {
    if (d.date <= cutoff || d.date > now) continue;
    const item = d.item;
    if (!item.drink || !(item.grams > 0) || leaveOut(item)) continue;
    const key = `${item.name.trim().toLowerCase()}|${item.drink}|${Math.round(item.grams)}`;
    if (seen.has(key)) continue;
    seen.add(key);
    result.push(item);
    if (result.length === RECENT_LIMIT) break;
  }
  return result;
}

/** The same drink as a new entry. */
export const again = (item: Ingredient): Ingredient => ({ ...item, id: newId() });

/** "Logged 250 mL of water". */
export function loggedText(item: Ingredient, unit: VolumeUnit): string {
  return `Logged ${Volume.text(unit, item.grams)} of ${midSentence(item.name)}`;
}

export { kindFromPayload, kindPayloadName };
