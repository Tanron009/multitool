// Changing the number of servings: every amount in the recipe is multiplied and re-written so it still reads
// naturally ("1½ cups", "2 eggs", "450 g", "1.2 kg"). Always works from the stored base text, never from an
// already-scaled copy, so going 4 -> 8 -> 4 gives back the exact original.
//
// Only AMOUNTS scale. Times, temperatures, sizes and step numbers never do.

import { fmtMetric, parseNumber } from "./convert.js";

const FR = "½¼¾⅓⅔⅛⅜⅝⅞";
const NUM = `(?:\\d+\\s+\\d+\\/\\d+|\\d+\\/\\d+|\\d+(?:[.,]\\d+)?(?:\\s?[${FR}])?|[${FR}])`;
const SEP = "(?:\\s*(?:-|–|—|to)\\s*)";
const BEFORE = "(?<![\\d.,/\\w])";

// unit word -> [base unit, multiplier to that base]
const METRIC = {
  g: ["g", 1], gram: ["g", 1], grams: ["g", 1], kg: ["g", 1000], kilo: ["g", 1000], kilos: ["g", 1000], kilogram: ["g", 1000], kilograms: ["g", 1000],
  ml: ["ml", 1], millilitre: ["ml", 1], millilitres: ["ml", 1], milliliter: ["ml", 1], milliliters: ["ml", 1],
  cl: ["ml", 10], dl: ["ml", 100], l: ["ml", 1000], litre: ["ml", 1000], litres: ["ml", 1000], liter: ["ml", 1000], liters: ["ml", 1000],
};
// units that keep their spelling at any quantity
const FIXED = new Set(["tbsp", "tsp", "oz", "lb", "lbs", "g", "kg", "ml", "cl", "dl", "l"]);
const MEASURES = new Set(["tbsp", "tablespoon", "tablespoons", "tsp", "teaspoon", "teaspoons", "cup", "cups", "oz", "ounce", "ounces", "lb", "lbs", "pound", "pounds", "pint", "pints", "quart", "quarts", "stick", "sticks"]);
// counting words that can follow an amount ("2 cloves garlic", "1 can tomatoes")
const CONTAINERS = new Set(["clove", "can", "tin", "slice", "piece", "sprig", "bunch", "head", "handful", "fillet", "rasher", "strip", "sheet", "packet", "pack", "bag", "jar", "bottle", "knob", "bulb", "stalk", "leaf", "ear", "link", "cube", "scoop", "glass", "stick", "pinch", "dash", "drop", "sachet", "block", "bar", "wedge", "rib", "floret"]);
const TIMEISH = new Set(["min", "mins", "minute", "minutes", "hour", "hours", "hr", "hrs", "sec", "secs", "second", "seconds", "day", "days", "week", "weeks", "cm", "mm", "inch", "inches", "times", "degrees", "degree", "percent", "x"]);
const NOT_NOUNS = new Set(["large", "small", "medium", "big", "fresh", "ripe", "whole", "boneless", "skinless", "ground", "dried", "chopped", "sliced", "diced", "minced", "fine", "finely", "thick", "thin", "hot", "cold", "warm", "sweet", "extra", "virgin", "light", "dark", "plain", "purpose", "unsalted", "salted", "optional", "more", "about", "such", "with", "and", "the", "for", "into", "cut", "raw", "cooked", "frozen", "canned", "organic", "free", "range", "red", "green", "yellow", "white", "black", "brown", "golden", "your", "some", "any", "each", "all", "this", "that", "then", "until", "over", "from", "per", "or", "of", "to", "a", "an", "in", "on", "at", "mix", "pinch", "salt", "pepper", "oil", "water", "sugar", "flour"]);
const UNCOUNTABLE = new Set(["garlic", "salt", "pepper", "oil", "butter", "flour", "sugar", "water", "milk", "rice", "honey", "cheese", "cream", "ginger", "parsley", "cilantro", "basil", "mint", "dill", "thyme", "rosemary", "oregano", "cinnamon", "vanilla", "yeast", "baking", "chocolate", "bread", "pasta", "meat", "chicken", "beef", "pork", "fish", "salmon", "tuna", "spinach", "lettuce", "broccoli", "cabbage", "celery", "corn", "wheat", "oats", "juice", "wine", "vinegar", "stock", "broth", "sauce", "mayo", "mayonnaise", "ketchup", "mustard", "paste", "powder", "zest", "cocoa", "coffee", "tea", "yogurt", "yoghurt", "bacon", "ham", "tofu", "mince", "syrup", "jam", "ice", "soda", "cornstarch", "cornflour", "starch", "seasoning", "spice", "herbs", "greens", "rum", "vodka", "whisky", "brandy"]);

const IRREGULAR_SINGULAR = { leaves: "leaf", loaves: "loaf", knives: "knife", halves: "half", shelves: "shelf" };
const IRREGULAR_PLURAL = Object.fromEntries(Object.entries(IRREGULAR_SINGULAR).map(([p, s]) => [s, p]));

export function singular(word) {
  const w = word.toLowerCase();
  if (IRREGULAR_SINGULAR[w]) return IRREGULAR_SINGULAR[w];
  if (/(ss|us|is)$/.test(w) || !w.endsWith("s")) return w;
  if (/[^aeiou]ies$/.test(w)) return w.slice(0, -3) + "y";
  if (/(ch|sh|x|z|ss)es$/.test(w) || /[^aeiou]oes$/.test(w)) return w.slice(0, -2);
  return w.slice(0, -1);
}

export function pluralOf(word) {
  const w = word.toLowerCase();
  if (IRREGULAR_PLURAL[w]) return IRREGULAR_PLURAL[w];
  if (w.endsWith("s") && !/(ss|us|is)$/.test(w)) return w; // already plural
  if (/[^aeiou]y$/.test(w)) return w.slice(0, -1) + "ies";
  if (/(ch|sh|x|z|s)$/.test(w) || w === "tomato" || w === "potato") return w + "es";
  return w + "s";
}

const keepCase = (from, to) => (from[0] && from[0] === from[0].toUpperCase() && from[0] !== from[0].toLowerCase() ? to[0].toUpperCase() + to.slice(1) : to);

/** Spelling of a unit or counted noun for a quantity: 1 and below is singular, anything above is plural. */
function inflect(word, qty) {
  if (FIXED.has(word.toLowerCase())) return word;
  return keepCase(word, qty > 1 ? pluralOf(word) : singular(word));
}

// ---------- servings ----------

/** "4", "4-6", "Serves 4 people", "12 cookies" -> 4, 4, 4, 12 (the low end of a range). null if there is no number. */
export function parseServings(text) {
  const m = String(text ?? "").match(/\d+/);
  const n = m ? Number(m[0]) : null;
  return n && n >= 1 && n <= 999 ? n : null;
}

/** Puts a new number into the servings text, keeping any words around it ("12 cookies" -> "24 cookies"). */
function servingsText(text, n) {
  const t = String(text ?? "");
  const out = t.replace(/\d+(?:\s*(?:-|–|—|to)\s*\d+)?/, String(n));
  return /\d/.test(out) ? out : String(n);
}

// ---------- numbers ----------


function value(str) {
  const v = parseNumber(str.trim().replace(/(\d)\s?([½¼¾⅓⅔⅛⅜⅝⅞])/, "$1 $2"));
  return v;
}

function metricString(lo, hi, base, factor) {
  const [unit, mult] = base;
  const a = fmtMetric(lo * mult * factor, unit);
  if (hi == null) return a;
  const b = fmtMetric(hi * mult * factor, unit);
  const [aNum, aUnit] = a.split(" ");
  const [, bUnit] = b.split(" ");
  return aUnit === bUnit ? `${aNum}–${b}` : `${a} – ${b}`;
}

/**
 * 1.5 -> "1½", 0.375 -> "⅜", 0.33 -> "⅓", 7.07 -> "7". Never a long decimal.
 * `coarse` is for things you count (eggs, cloves): halves at most, since "⅞ of an egg" helps nobody.
 */
function niceQty(v, coarse = false) {
  if (v >= 10) {
    const r = Math.round(coarse ? v : v * 2) / (coarse ? 1 : 2);
    return Number.isInteger(r) ? String(r) : `${Math.floor(r)}½`;
  }
  const whole = Math.floor(v);
  const frac = v - whole;
  const halves = [[0, ""], [0.5, "½"], [1, ""]];
  const quarters = [...halves, [0.25, "¼"], [0.75, "¾"]];
  const fine = [...quarters, [1 / 3, "⅓"], [2 / 3, "⅔"], [1 / 8, "⅛"], [3 / 8, "⅜"], [5 / 8, "⅝"], [7 / 8, "⅞"]];
  const options = coarse ? halves : v >= 4 ? quarters : fine;
  let best = options[0];
  for (const o of options) if (Math.abs(o[0] - frac) < Math.abs(best[0] - frac)) best = o;
  const w = best[0] === 1 ? whole + 1 : whole;
  return `${w > 0 ? w : ""}${best[1]}` || (coarse ? "½" : "¼"); // never show "0": the smallest amount shown is ½ or ¼
}

/** A tablespoon scaled below ¼ reads better as teaspoons. */
function spoon(word, lo, hi, factor) {
  if (/^(tbsp|tablespoons?)$/i.test(word || "") && (hi ?? lo) * factor < 0.25) {
    return { word: /^tbsp$/i.test(word) ? "tsp" : "teaspoon", factor: factor * 3 };
  }
  return { word, factor };
}

/** Quantity (or range) as text. Returns null when a teaspoon scales down to less than ⅛ (the caller says "a pinch"). */
function qtyString(lo, hi, factor, unitWord) {
  const a = lo * factor;
  const b = hi == null ? null : hi * factor;
  const coarse = !MEASURES.has((unitWord || "").toLowerCase());
  if (b == null && a < 0.125 && /^(tsp|teaspoons?)$/i.test(unitWord || "")) return null;
  return b == null ? niceQty(a, coarse) : `${niceQty(a, coarse)}–${niceQty(b, coarse)}`;
}

// ---------- text ----------

/**
 * Scales amounts inside free text (steps, tips). A number is only scaled when it is followed by a measure
 * (g, ml, tbsp, cup ...) or by the name of one of the recipe's ingredients ("2 eggs"), and never when a time
 * or size word comes first ("2 minutes", "3 cm").
 */
export function scaleText(text, factor, nouns = new Set()) {
  if (!text || factor === 1) return text;
  const re = new RegExp(`${BEFORE}(${NUM})(?:(${SEP})(${NUM}))?(\\s*)([A-Za-z][A-Za-z-]*(?:\\s+[A-Za-z][A-Za-z-]*){0,2})`, "g");
  return text.replace(re, (match, loS, sep, hiS, gap, words, offset, whole) => {
    const tokens = words.split(/(\s+)/);
    let hit = -1;
    let kind = "";
    for (let i = 0; i < tokens.length; i += 2) {
      const w = tokens[i].toLowerCase();
      if (TIMEISH.has(w)) return match;
      if (METRIC[w]) { hit = i; kind = "metric"; break; }
      if (MEASURES.has(w)) { hit = i; kind = "measure"; break; }
      if (nouns.has(singular(w))) { hit = i; kind = "noun"; break; }
    }
    if (hit < 0) return match;
    // "cut into 8 pieces", "divide into 12 balls": how it is shaped, not how much goes in
    if (kind === "noun" && /\binto\s+$/i.test(whole.slice(Math.max(0, offset - 12), offset))) return match;
    const lo = value(loS);
    const hi = hiS ? value(hiS) : null;
    if (lo == null || lo <= 0 || (hiS && (hi == null || hi < lo))) return match;

    if (kind === "metric") {
      if (hit !== 0) return match;
      return `${metricString(lo, hi, METRIC[tokens[0].toLowerCase()], factor)}${tokens.slice(1).join("")}`;
    }
    const sp = spoon(tokens[hit], lo, hi, factor);
    tokens[hit] = sp.word;
    const num = qtyString(lo, hi, sp.factor, tokens[hit]);
    if (num === null) return `a pinch of${tokens.slice(hit + 1).join("")}`; // a quarter teaspoon scaled right down
    tokens[hit] = inflect(tokens[hit], (hi ?? lo) * sp.factor);
    return `${num}${gap || " "}${tokens.join("")}`;
  });
}

/** Scales every amount in an ingredient's amount text: "1 can (400 g)" -> "2 cans (800 g)". */
export function scaleAmount(text, factor) {
  if (!text || factor === 1) return text;
  const re = new RegExp(`${BEFORE}(${NUM})(?:(${SEP})(${NUM}))?(?![\\d°º˚%])(\\s*)([A-Za-z]+)?`, "g");
  return text.replace(re, (match, loS, sep, hiS, gap, word) => {
    const lo = value(loS);
    const hi = hiS ? value(hiS) : null;
    if (lo == null || lo <= 0 || (hiS && (hi == null || hi < lo))) return match;
    const w = (word || "").toLowerCase();
    if (word && METRIC[w]) return metricString(lo, hi, METRIC[w], factor);
    const sp = spoon(word, lo, hi, factor);
    const num = qtyString(lo, hi, sp.factor, sp.word);
    if (num === null) return "a pinch";
    const known = word && (MEASURES.has(w) || CONTAINERS.has(singular(w)));
    return `${num}${gap}${word ? (known ? inflect(sp.word, (hi ?? lo) * sp.factor) : word) : ""}`;
  });
}

// ---------- recipe ----------

function countNouns(ingredients) {
  const set = new Set();
  const add = (w) => {
    const s = singular(w);
    if (s.length >= 3 && !NOT_NOUNS.has(s) && !TIMEISH.has(s) && !METRIC[s] && !MEASURES.has(s)) set.add(s);
  };
  for (const ing of ingredients) {
    for (const w of String(ing.item || "").toLowerCase().match(/[a-z]+/g) || []) add(w);
    const unit = (String(ing.amount || "").match(/^[^a-zA-Z]*([a-zA-Z]+)/) || [])[1];
    if (unit) add(unit);
  }
  return set;
}

/** For "2 eggs" scaled to 1 the item must become "egg", and "1 onion" scaled to 3 becomes "onions". */
function scaleItem(item, baseAmount, newAmountText, factor) {
  if (!item) return item;
  if (!new RegExp(`^\\s*${NUM}(?:${SEP}${NUM})?\\s*$`).test(String(baseAmount || ""))) return item; // not a bare count: leave the item alone
  const top = Math.max(...(String(newAmountText).match(new RegExp(NUM, "g")) || ["1"]).map((n) => value(n) ?? 1));
  const m = item.match(/^(.*?)([A-Za-z]+)(\s*)$/);
  if (!m) return item;
  const [, head, last, tail] = m;
  const low = last.toLowerCase();
  if (UNCOUNTABLE.has(singular(low))) return item;
  if (top > 1) return /s$/i.test(low) ? item : head + keepCase(last, pluralOf(low)) + tail;
  return head + keepCase(last, singular(low)) + tail;
}

/**
 * The same record with every amount multiplied for `servings`. Returns null if the recipe has no usable
 * base serving count to scale from.
 */
export function scaleRecipe(rec, servings) {
  const base = Number.isInteger(rec.servings_count) && rec.servings_count >= 1 ? rec.servings_count : parseServings(rec.servings);
  if (!base || !Number.isInteger(servings) || servings < 1 || servings > 99) return null;
  const factor = servings / base;
  const withBase = { ...rec, servings_base: base };
  if (factor === 1) return { ...withBase, servings_count: base };

  const nouns = countNouns(rec.ingredients || []);
  const t = (x) => scaleText(x, factor, nouns);
  return {
    ...withBase,
    servings: servingsText(rec.servings, servings),
    servings_count: servings,
    description: t(rec.description),
    ingredients: (rec.ingredients || []).map((ing) => {
      const amount = scaleAmount(ing.amount, factor);
      return {
        ...ing,
        amount,
        original: ing.original ? scaleAmount(ing.original, factor) : ing.original,
        item: scaleItem(ing.item, ing.amount, amount, factor),
      };
    }),
    steps: (rec.steps || []).map((s) => ({ ...s, title: t(s.title), detail: t(s.detail) })),
    tips: (rec.tips || []).map(t),
  };
}

// ---------- fractions instead of decimals ----------

const FRACTION_GLYPHS = [[0.125, "⅛"], [0.25, "¼"], [1 / 3, "⅓"], [0.375, "⅜"], [0.5, "½"], [0.625, "⅝"], [2 / 3, "⅔"], [0.75, "¾"], [0.875, "⅞"]];
const SPOON_OR_CUP = "(?:tsp|tbsp|teaspoons?|tablespoons?|cups?)";
const DECIMAL_BEFORE_SPOON = new RegExp(`(?<![\\d.])(\\d+)\\.(\\d{1,3})(?=(?:\\s*[-–]\\s*[\\d.]+|\\s+to\\s+[\\d.]+)?\\s*${SPOON_OR_CUP}\\b)`, "gi");

function decimalToFraction(whole, digits) {
  const frac = Number(`0.${digits}`);
  const hit = FRACTION_GLYPHS.find(([v]) => Math.abs(v - frac) < 0.02);
  if (!hit) return null;
  const w = Number(whole);
  return `${w > 0 ? w : ""}${hit[1]}`;
}

/** "0.5 tsp" -> "½ tsp", "1.25 cups" -> "1¼ cups". Only spoons and cups: "1.5 kg" and "1.5 cm" stay as they are. */
export function fractionizeText(text) {
  if (typeof text !== "string" || !text.includes(".")) return text;
  return text.replace(DECIMAL_BEFORE_SPOON, (m, whole, digits) => decimalToFraction(whole, digits) ?? m);
}

/** An ingredient amount that is only a number ("0.5" onion, "1.5" lemons) reads better as a fraction too. */
function fractionizeAmount(amount) {
  if (typeof amount !== "string") return amount;
  const bare = amount.trim().match(/^(\d+)\.(\d{1,3})$/);
  if (bare) return decimalToFraction(bare[1], bare[2]) ?? amount;
  return fractionizeText(amount);
}

/** The recipe with spoon and cup decimals written as fractions, everywhere text is shown. Stored data is not changed. */
export function fractionizeRecipe(rec) {
  if (!rec || rec.status !== "done") return rec;
  const t = fractionizeText;
  return {
    ...rec,
    description: t(rec.description),
    ingredients: Array.isArray(rec.ingredients)
      ? rec.ingredients.map((i) => ({ ...i, amount: fractionizeAmount(i.amount), original: t(i.original), item: t(i.item), note: t(i.note) }))
      : rec.ingredients,
    steps: Array.isArray(rec.steps) ? rec.steps.map((s) => ({ ...s, title: t(s.title), detail: t(s.detail) })) : rec.steps,
    tips: Array.isArray(rec.tips) ? rec.tips.map(t) : rec.tips,
  };
}
