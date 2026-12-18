import type { DrinkReading } from '../core/drinkPhoto';
import type { PortionGeometry } from '../core/depth';
import { DRINK_PRESETS, drinkItem } from '../core/drinks';
import { assessment } from '../core/foodCheck';
import { type MealAnalysis, ingredient, nutrients } from '../core/nutrition';
import type { MenuDish, MenuLine } from '../core/menu';
import { similarity, SAME_LINE } from '../core/menu';

/** Canned answers so every flow can be tried without a camera, an API key or the network. */

export const DEMO_ASSESSMENT = assessment(
  'healthy',
  'A balanced plate: plenty of protein and healthy fats, with a moderate amount of rice.',
  ['About 38 g of protein, mostly from the salmon', 'Omega-3 fats from the salmon and little saturated fat', 'Broccoli adds fibre, vitamin C and folate'],
  ['White rice is the main source of calories after the salmon and has little fibre'],
  [
    'Swap half the rice for more broccoli to cut about 100 kcal and add fibre',
    'Go easy on any extra sauce: soy sauce would add a lot of sodium',
    'Brown rice instead of white would keep you full for longer',
  ],
);

export function demoMealAnalysis(): MealAnalysis {
  return {
    isFood: true,
    dishName: 'Salmon, rice and broccoli',
    summary: 'Grilled salmon fillet with steamed white rice, broccoli and a lemon wedge.',
    confidence: 'medium',
    portionNotes: 'Sized from the depth span: the plate is about 26 cm across and the rice mound peaks near 4.5 cm. The amount of oil on the salmon is the biggest unknown.',
    items: [
      ingredient({ name: 'Grilled salmon fillet', grams: 140, confidence: 'medium', note: 'About 12 × 6 cm and 2.5 cm thick', per100g: nutrients({ kcal: 206, proteinG: 22, fatG: 13, sodiumMg: 61, saturatedFatG: 2.5, monoFatG: 4.5, polyFatG: 4, cholesterolMg: 63, potassiumMg: 384, calciumMg: 15, ironMg: 0.3, magnesiumMg: 30, zincMg: 0.4, vitaminAMcg: 15, vitaminDMcg: 13, vitaminB12Mcg: 2.8, folateMcg: 34, hasDetail: true }) }),
      ingredient({ name: 'Steamed white rice', grams: 180, confidence: 'high', note: 'Roughly one cup', per100g: nutrients({ kcal: 130, proteinG: 2.7, carbsG: 28, fatG: 0.3, fiberG: 0.4, sugarG: 0.1, sodiumMg: 1, saturatedFatG: 0.1, monoFatG: 0.1, polyFatG: 0.1, potassiumMg: 35, calciumMg: 10, ironMg: 1.2, magnesiumMg: 12, zincMg: 0.5, folateMcg: 58, hasDetail: true }) }),
      ingredient({ name: 'Steamed broccoli', grams: 85, confidence: 'high', per100g: nutrients({ kcal: 35, proteinG: 2.4, carbsG: 7.2, fatG: 0.4, fiberG: 3.3, sugarG: 1.4, sodiumMg: 41, saturatedFatG: 0.1, polyFatG: 0.2, potassiumMg: 293, calciumMg: 40, ironMg: 0.7, magnesiumMg: 21, zincMg: 0.45, vitaminAMcg: 77, vitaminCMg: 65, folateMcg: 108, hasDetail: true }) }),
      ingredient({ name: 'Olive oil (cooking)', grams: 7, visibility: 'inferred', confidence: 'low', note: 'Sheen on the salmon suggests it was oiled', per100g: nutrients({ kcal: 884, fatG: 100, sodiumMg: 2, saturatedFatG: 14, monoFatG: 73, polyFatG: 10.5, potassiumMg: 1, calciumMg: 1, ironMg: 0.6, hasDetail: true }) }),
      ingredient({ name: 'Lemon wedge', grams: 15, confidence: 'high', per100g: nutrients({ kcal: 29, proteinG: 1.1, carbsG: 9.3, fatG: 0.3, fiberG: 2.8, sugarG: 2.5, sodiumMg: 2, potassiumMg: 138, calciumMg: 26, ironMg: 0.6, magnesiumMg: 8, zincMg: 0.1, vitaminAMcg: 1, vitaminCMg: 53, folateMcg: 11, hasDetail: true }) }),
    ],
  };
}

export const DEMO_GEOMETRY: PortionGeometry = {
  cameraDistanceCm: 38.4,
  tiltDegrees: 7.5,
  sceneWidthCm: 34.2,
  sceneHeightCm: 45.6,
  raisedAreaCm2: 548,
  maxHeightCm: 4.6,
  raisedVolumeMl: 720,
  heightGridCm: [
    [0, 0, 0, 0, 0, 0],
    [0, 0.9, 1.4, 1.4, 0.9, 0],
    [0.6, 1.5, 3.2, 2.8, 1.6, 0.5],
    [1.2, 3.1, 4.6, 2.9, 2.4, 1.1],
    [1.2, 3.6, 4.1, 3.4, 3.0, 1.1],
    [0.6, 1.6, 2.6, 3.1, 1.9, 0.5],
    [0, 0.9, 1.4, 1.5, 0.9, 0],
    [0, 0, 0, 0, 0, 0],
  ],
  depthCoverage: 0.98,
  source: 'lidar',
};

export function demoDrinkAnalysis(): MealAnalysis {
  const latte = drinkItem('Iced latte', 'coffee', 350, nutrients({ kcal: 44, proteinG: 2.4, carbsG: 3.7, fatG: 2.2, sugarG: 3.7, sodiumMg: 32, saturatedFatG: 1.4, monoFatG: 0.6, polyFatG: 0.1, cholesterolMg: 8, potassiumMg: 130, calciumMg: 85, magnesiumMg: 9, zincMg: 0.3, vitaminAMcg: 30, vitaminB12Mcg: 0.3, folateMcg: 4, caffeineMg: 22, waterMl: 90, hasDetail: true }));
  latte.confidence = 'medium';
  latte.note = 'Tall glass about three-quarters liquid, the rest ice';
  return {
    isFood: true,
    dishName: 'Iced latte',
    summary: 'A tall glass of iced latte made with whole milk.',
    confidence: 'medium',
    portionNotes: 'Sized from the glass: about 450 mL to the brim, with roughly a quarter of it ice. Whether the milk is whole or skimmed changes the calories most.',
    items: [latte],
  };
}

function canvas(w: number, h: number): [HTMLCanvasElement, CanvasRenderingContext2D] {
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  return [c, c.getContext('2d')!];
}

/** A drawn plate: salmon, rice, broccoli and lemon on a wooden table. */
export function demoMealImage(): string {
  const [c, g] = canvas(1200, 1600);
  g.fillStyle = '#a77b52';
  g.fillRect(0, 0, 1200, 1600);
  g.strokeStyle = 'rgba(80,50,25,0.25)';
  g.lineWidth = 6;
  for (let y = 40; y < 1600; y += 90) { g.beginPath(); g.moveTo(0, y); g.bezierCurveTo(400, y + 30, 800, y - 30, 1200, y + 10); g.stroke(); }
  g.save();
  g.shadowColor = 'rgba(0,0,0,0.35)'; g.shadowBlur = 50; g.shadowOffsetY = 24;
  g.fillStyle = '#f7f6f2';
  g.beginPath(); g.arc(600, 800, 500, 0, Math.PI * 2); g.fill();
  g.restore();
  g.strokeStyle = '#e4e1d8'; g.lineWidth = 8; g.beginPath(); g.arc(600, 800, 400, 0, Math.PI * 2); g.stroke();
  // Rice
  g.fillStyle = '#fbfaf5';
  g.beginPath(); g.ellipse(470, 930, 240, 190, 0.2, 0, Math.PI * 2); g.fill();
  g.fillStyle = '#ecebe3';
  for (let i = 0; i < 260; i++) { const a = Math.random() * Math.PI * 2, r = Math.random(); g.beginPath(); g.ellipse(470 + Math.cos(a) * r * 220, 930 + Math.sin(a) * r * 170, 9, 4, a, 0, Math.PI * 2); g.fill(); }
  // Salmon
  g.save(); g.translate(720, 620); g.rotate(-0.25);
  g.fillStyle = '#ef8a5f'; roundRect(g, -220, -100, 440, 200, 60); g.fill();
  g.strokeStyle = '#f6c3a6'; g.lineWidth = 10;
  for (let x = -160; x <= 160; x += 60) { g.beginPath(); g.moveTo(x, -90); g.quadraticCurveTo(x + 30, 0, x, 90); g.stroke(); }
  g.strokeStyle = '#7b4a2e'; g.lineWidth = 14;
  for (let x = -150; x <= 150; x += 100) { g.beginPath(); g.moveTo(x - 40, -60); g.lineTo(x + 40, 60); g.stroke(); }
  g.restore();
  // Broccoli
  for (const [x, y] of [[790, 950], [880, 1040], [760, 1080], [860, 900]]) {
    g.fillStyle = '#5f8f3a'; g.fillRect(x - 12, y, 24, 70);
    g.fillStyle = '#2f6b2a';
    for (const [dx, dy] of [[-35, -10], [0, -35], [35, -10], [0, 5]]) { g.beginPath(); g.arc(x + dx, y + dy, 42, 0, Math.PI * 2); g.fill(); }
  }
  // Lemon
  g.fillStyle = '#f6d84a'; g.beginPath(); g.moveTo(400, 560); g.arc(400, 560, 90, Math.PI * 0.9, Math.PI * 1.9); g.fill();
  return c.toDataURL('image/jpeg', 0.85);
}

export function demoDrinkImage(): string {
  const [c, g] = canvas(1200, 1600);
  g.fillStyle = '#dbd6cc'; g.fillRect(0, 0, 1200, 1600);
  const glass = new Path2D('M360 300 L840 300 L780 1300 L420 1300 Z');
  g.save(); g.shadowColor = 'rgba(0,0,0,0.35)'; g.shadowBlur = 50; g.shadowOffsetY = 24; g.fillStyle = '#f7f7f7'; g.fill(glass); g.restore();
  g.save(); g.clip(glass);
  g.fillStyle = '#c79e75'; g.fillRect(300, 430, 600, 900);
  g.fillStyle = '#e6cdad'; g.fillRect(300, 900, 600, 430);
  g.fillStyle = 'rgba(255,255,255,0.55)';
  for (const [x, y, a] of [[470, 500, 0.3], [640, 470, -0.2], [560, 640, 0.5], [700, 650, 0.1]]) {
    g.save(); g.translate(x, y); g.rotate(a); roundRect(g, -65, -65, 130, 130, 22); g.fill(); g.restore();
  }
  g.restore();
  g.fillStyle = '#2e9c6a'; g.fillRect(640, 120, 26, 900);
  return c.toDataURL('image/jpeg', 0.85);
}

function roundRect(g: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number) {
  g.beginPath(); g.moveTo(x + r, y); g.arcTo(x + w, y, x + w, y + h, r); g.arcTo(x + w, y + h, x, y + h, r);
  g.arcTo(x, y + h, x, y, r); g.arcTo(x, y, x + w, y, r); g.closePath();
}

const MENU_ENTRIES: { text: string; size: number; bold: boolean; gap: number }[] = [
  { text: 'TRATTORIA DEMO', size: 76, bold: true, gap: 110 },
  { text: 'PIZZA & PASTA', size: 44, bold: true, gap: 90 },
  { text: 'Margherita 14', size: 54, bold: false, gap: 44 },
  { text: 'Tomato, mozzarella and basil', size: 34, bold: false, gap: 8 },
  { text: 'Spaghetti Carbonara 17', size: 54, bold: false, gap: 44 },
  { text: 'Egg, pecorino and guanciale', size: 34, bold: false, gap: 8 },
  { text: 'Lasagne al Forno 18', size: 54, bold: false, gap: 44 },
  { text: "Nonna's Sunday Special 22", size: 54, bold: false, gap: 44 },
  { text: 'Ask your server', size: 34, bold: false, gap: 8 },
  { text: 'SALAD & DESSERT', size: 44, bold: true, gap: 90 },
  { text: 'Caesar Salad 12', size: 54, bold: false, gap: 44 },
  { text: 'Tiramisu 9', size: 54, bold: false, gap: 44 },
  { text: 'Espresso 3', size: 54, bold: false, gap: 44 },
];

const KNOWN: [string, string, string, string][] = [
  ['Margherita 14', 'Margherita', 'A Neapolitan pizza topped with tomato, mozzarella and fresh basil.', 'Pizza Margherita'],
  ['Spaghetti Carbonara 17', 'Spaghetti Carbonara', 'Spaghetti in a sauce of egg, pecorino cheese, cured pork cheek and black pepper.', 'Carbonara'],
  ['Lasagne al Forno 18', 'Lasagne al Forno', 'Baked layers of pasta sheets, meat ragù, béchamel and cheese.', 'Lasagna'],
  ["Nonna's Sunday Special 22", "Nonna's Sunday Special", "The house special; the menu doesn't say what is in it.", ''],
  ['Caesar Salad 12', 'Caesar Salad', 'Romaine lettuce and croutons in a dressing of lemon, egg, anchovy and parmesan.', 'Caesar salad'],
  ['Tiramisu 9', 'Tiramisu', 'A chilled dessert of coffee-soaked sponge fingers layered with mascarpone cream and cocoa.', 'Tiramisu'],
  ['Espresso 3', 'Espresso', 'A small, strong coffee brewed under pressure.', 'Espresso'],
];

/** The canned dishes among recognised lines, matched loosely. */
export function demoMenuDishes(lines: string[]): MenuDish[] {
  return KNOWN.flatMap(([line, name, description, photoSearch]) => {
    let best: string | undefined;
    for (const l of lines) if (!best || similarity(l, line) > similarity(best, line)) best = l;
    return best && similarity(best, line) >= SAME_LINE ? [{ lineText: best, name, description, photoSearch }] : [];
  });
}

/** The demo menu and where each line was drawn, so the demo works without text recognition. */
export function demoMenu(): { image: string; lines: MenuLine[]; width: number; height: number } {
  const W = 1200, H = 1700;
  const [c, g] = canvas(W, H);
  g.fillStyle = '#f7f2e6'; g.fillRect(0, 0, W, H);
  g.strokeStyle = '#9e3329'; g.lineWidth = 6; g.strokeRect(50, 50, W - 100, H - 100);
  let y = 0;
  const lines: MenuLine[] = [];
  MENU_ENTRIES.forEach((e, index) => {
    g.font = `${e.bold ? 'bold ' : ''}${e.size}px Georgia, serif`;
    const width = g.measureText(e.text).width;
    const height = e.size * 1.15;
    y += e.gap;
    const x = e.bold ? (W - width) / 2 : 130;
    g.fillStyle = e.size < 40 ? 'rgba(41,31,26,0.7)' : '#291f1a';
    g.textBaseline = 'top';
    g.fillText(e.text, x, y);
    lines.push({ index, text: e.text, box: { x: x / W, y: y / H, width: width / W, height: height / H } });
    y += height;
  });
  return { image: c.toDataURL('image/jpeg', 0.9), lines, width: W, height: H };
}

/** A canned reading of the drawn iced latte, for the drink photo screen without the server. */
export async function demoDrinkReading(): Promise<DrinkReading> {
  await new Promise((r) => setTimeout(r, 700));
  return {
    isDrink: true,
    name: 'Iced latte',
    preset: DRINK_PRESETS.find((p) => p.id === 'latte')!,
    container: 'glass',
    volumeMl: 350,
    confidence: 'medium',
    note: 'A tall glass, about three-quarters liquid and the rest ice.',
  };
}
