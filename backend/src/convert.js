// US customary -> metric conversion for ingredient amounts and step text.
//
// Cups depend on WHAT is being measured: a cup of flour is ~120 g, a cup of milk is 240 ml.
// The gram weights below are common baking-reference approximations, so treat results as
// "close enough to cook with", not lab precision.

const FRACTIONS = { "½": 0.5, "¼": 0.25, "¾": 0.75, "⅓": 1 / 3, "⅔": 2 / 3, "⅛": 0.125, "⅜": 0.375, "⅝": 0.625, "⅞": 0.875 };
const FRACTION_CHARS = Object.keys(FRACTIONS).join("");

// [ingredient keyword, grams per US cup]  or  [keyword, "ml"] for liquids
const DENSITY = [
  ["almond flour", 96], ["coconut flour", 112], ["whole wheat flour", 113], ["bread flour", 127],
  ["all-purpose flour", 120], ["all purpose flour", 120], ["plain flour", 120], ["flour", 120],
  ["powdered sugar", 120], ["icing sugar", 120], ["confectioners sugar", 120], ["brown sugar", 213],
  ["caster sugar", 200], ["granulated sugar", 200], ["sugar", 200],
  ["peanut butter", 258], ["butter", 227], ["cocoa", 85], ["cornstarch", 120], ["corn starch", 120],
  ["oats", 90], ["cooked rice", 160], ["rice", 185], ["quinoa", 170], ["lentils", 190],
  ["honey", 340], ["maple syrup", 315], ["syrup", 315], ["molasses", 340],
  ["cream cheese", 227], ["sour cream", 245], ["yogurt", 245], ["yoghurt", 245], ["mayonnaise", 220],
  ["ricotta", 246], ["parmesan", 100], ["cheddar", 113], ["mozzarella", 113], ["cheese", 113],
  ["chocolate chips", 170], ["chocolate", 170], ["walnuts", 120], ["almonds", 140], ["pecans", 110],
  ["peanuts", 146], ["nuts", 140], ["breadcrumbs", 110], ["panko", 60], ["coconut", 85], ["raisins", 150],
  ["onion", 150], ["carrot", 130], ["spinach", 30], ["tomato", 180], ["broccoli", 90], ["mushroom", 70],
  ["potato", 150], ["corn", 165], ["peas", 145], ["blueberries", 150], ["strawberries", 150],
  ["berries", 150], ["banana", 225], ["beans", 180], ["chickpeas", 165], ["pumpkin", 245],
  // liquids stay as volume
  ["coconut milk", "ml"], ["buttermilk", "ml"], ["milk", "ml"], ["water", "ml"], ["heavy cream", "ml"],
  ["whipping cream", "ml"], ["cream", "ml"], ["stock", "ml"], ["broth", "ml"], ["juice", "ml"],
  ["wine", "ml"], ["vinegar", "ml"], ["oil", "ml"], ["beer", "ml"], ["coffee", "ml"], ["tea", "ml"],
  ["soy sauce", "ml"], ["tomato sauce", "ml"], ["tomato puree", "ml"], ["passata", "ml"], ["sauce", "ml"],
].map(([key, v]) => ({
  key,
  v,
  re: new RegExp(`\\b${key.replace(/[-/\\^$*+?.()|[\]{}]/g, "\\$&")}(?:s|es)?\\b`, "i"),
}));

/** Earliest keyword in `words` wins; ties go to the longer keyword ("cream cheese" over "cream"). */
function lookup(words) {
  let best = null;
  for (const d of DENSITY) {
    const m = d.re.exec(words || "");
    if (!m) continue;
    if (!best || m.index < best.index || (m.index === best.index && d.key.length > best.d.key.length)) {
      best = { index: m.index, d };
    }
  }
  return best?.d || null;
}

const UNIT_ALIASES = {
  cup: "cup", cups: "cup", c: "cup",
  stick: "stick", sticks: "stick",
  oz: "oz", ounce: "oz", ounces: "oz",
  "fl oz": "floz", "fl. oz": "floz", "fluid ounce": "floz", "fluid ounces": "floz",
  lb: "lb", lbs: "lb", pound: "lb", pounds: "lb",
  pint: "pint", pints: "pint", pt: "pint",
  quart: "quart", quarts: "quart", qt: "quart",
  gallon: "gallon", gallons: "gallon", gal: "gallon",
};

export function normalizeUnit(u) {
  if (typeof u !== "string") return "";
  const k = u.trim().toLowerCase().replace(/\.$/, "");
  return UNIT_ALIASES[k] || "";
}

export function parseNumber(str) {
  if (typeof str !== "string") return null;
  const s = str.trim().toLowerCase();
  if (!s) return null;
  if (s === "a" || s === "an" || s === "one") return 1;
  let m = s.match(new RegExp(`^(\\d+)?\\s*([${FRACTION_CHARS}])$`));
  if (m) return (m[1] ? Number(m[1]) : 0) + FRACTIONS[m[2]];
  m = s.match(/^(\d+)\s+(\d+)\/(\d+)$/);
  if (m) return Number(m[1]) + Number(m[2]) / Number(m[3]);
  m = s.match(/^(\d+)\/(\d+)$/);
  if (m) return Number(m[1]) / Number(m[2]);
  if (/^\d+(?:[.,]\d+)?$/.test(s)) return Number(s.replace(",", "."));
  return null;
}

/** "1 1/2 cups", "½ cup", "1-2 cups", "2 sticks" -> { qty, qmax, unit } or null. */
export function parseAmountText(text) {
  const t = (text || "").trim().toLowerCase();
  const num = `(?:\\d+\\s+\\d+\\/\\d+|\\d+\\/\\d+|\\d+(?:[.,]\\d+)?\\s?[${FRACTION_CHARS}]?|[${FRACTION_CHARS}]|an?|one)`;
  const m = t.match(new RegExp(`^(${num})(?:\\s*(?:-|–|to)\\s*(${num}))?\\s*(fl\\.? oz|fluid ounces?|[a-z]+)\\b`));
  if (!m) return null;
  const qty = parseNumber(m[1]);
  const unit = normalizeUnit(m[3]);
  if (qty == null || !unit) return null;
  return { qty, qmax: m[2] ? parseNumber(m[2]) : null, unit };
}

/** What a unit becomes in metric. Returns { unit: "g" | "ml", factor } or null if it stays as is. */
function metricFor(unit, item) {
  const hit = lookup(item);
  switch (unit) {
    case "cup":
      return hit && typeof hit.v === "number" ? { unit: "g", factor: hit.v } : { unit: "ml", factor: 240 };
    case "stick":
      return { unit: "g", factor: 113 };
    case "oz":
      return hit && hit.v === "ml" ? { unit: "ml", factor: 29.57 } : { unit: "g", factor: 28.35 };
    case "floz":
      return { unit: "ml", factor: 29.57 };
    case "lb":
      return { unit: "g", factor: 453.6 };
    case "pint":
      return { unit: "ml", factor: 473 };
    case "quart":
      return { unit: "ml", factor: 946 };
    case "gallon":
      return { unit: "ml", factor: 3785 };
    default:
      return null;
  }
}

function roundNice(v) {
  if (v < 20) return Math.max(1, Math.round(v));
  return Math.round(v / 5) * 5;
}

export function fmtMetric(value, unit) {
  const v = roundNice(value);
  if (v >= 1000) {
    const big = Math.round((v / 1000) * 100) / 100;
    return `${big} ${unit === "g" ? "kg" : "l"}`;
  }
  return `${v} ${unit}`;
}

const FRACTION_STEPS = [[0, ""], [1 / 8, "⅛"], [1 / 4, "¼"], [1 / 3, "⅓"], [1 / 2, "½"], [2 / 3, "⅔"], [3 / 4, "¾"], [1, ""]];

export function fmtQty(n) {
  const whole = Math.floor(n);
  const frac = n - whole;
  let best = FRACTION_STEPS[0];
  for (const f of FRACTION_STEPS) if (Math.abs(f[0] - frac) < Math.abs(best[0] - frac)) best = f;
  if (Math.abs(best[0] - frac) > 0.04) return String(Math.round(n * 10) / 10);
  const w = best[0] === 1 ? whole + 1 : whole;
  return `${w > 0 ? w : ""}${best[1]}` || "0";
}

const UNIT_LABEL = { cup: "cup", stick: "stick", oz: "oz", floz: "fl oz", lb: "lb", pint: "pint", quart: "quart", gallon: "gallon" };
function plural(unit, qty) {
  const base = UNIT_LABEL[unit] || unit;
  return qty > 1 && ["cup", "stick", "pint", "quart", "gallon"].includes(unit) ? `${base}s` : base;
}

/**
 * ing: { item, quantity?, quantity_max?, unit?, amount?, note? }
 * returns { item, amount, original, note } where `amount` is what the app shows (metric when
 * a conversion applies) and `original` is the as-stated amount, shown small, only when converted.
 */
export function convertIngredient(ing) {
  const item = ing.item || "";
  const stated = (ing.amount || "").trim();
  const base = { item, note: ing.note || "" };

  // The creator already gave metric in brackets ("1 cup (125 g)"): trust it.
  const metric = stated.match(/(\d+(?:[.,]\d+)?)\s*(g|kg|ml|l|cl|dl)\b/i);
  if (metric && /cup|oz|lb|stick|pint|quart|gallon/i.test(stated)) {
    return { ...base, amount: `${metric[1].replace(",", ".")} ${metric[2].toLowerCase()}`, original: stated };
  }

  let qty = typeof ing.quantity === "number" ? ing.quantity : null;
  let qmax = typeof ing.quantity_max === "number" ? ing.quantity_max : null;
  let unit = normalizeUnit(ing.unit);
  if ((qty == null || !unit) && stated) {
    const p = parseAmountText(stated);
    if (p) ({ qty, qmax, unit } = { qty: p.qty, qmax: p.qmax, unit: p.unit });
  }

  const target = unit && qty != null ? metricFor(unit, item) : null;
  if (!target) {
    const fallback = stated || (qty != null ? `${fmtQty(qty)} ${ing.unit || ""}`.trim() : "");
    return { ...base, amount: fallback, original: "" };
  }

  const lo = fmtMetric(qty * target.factor, target.unit);
  let shown = lo;
  if (qmax != null && qmax > qty) {
    const hi = fmtMetric(qmax * target.factor, target.unit);
    // "240–360 ml": share the unit
    shown = `${lo.split(" ")[0]}–${hi}`;
    if (lo.split(" ")[1] !== hi.split(" ")[1]) shown = `${lo} – ${hi}`;
  }
  const original = stated || `${fmtQty(qty)}${qmax != null && qmax > qty ? `–${fmtQty(qmax)}` : ""} ${plural(unit, qmax ?? qty)}`;
  return { ...base, amount: shown, original };
}

const DEG = "\\s*(?:°|º|˚|degrees?)?\\s*";
const F_UNIT = `${DEG}(?:F|Fahrenheit)\\b`;
const C_UNIT = `${DEG}(?:C|Celsius|centigrade)\\b`;

// Oven temperatures: nearest 10 from 130°C up matches what European recipes use
// (275°F -> 140°C, 350°F -> 180°C, 400°F -> 200°C); nearest 5 below that.
function toCelsius(f) {
  const raw = ((Number(f) - 32) * 5) / 9;
  return raw < 130 ? Math.round(raw / 5) * 5 : Math.round(raw / 10) * 10;
}

/**
 * Fahrenheit never reaches the app. "350°F" -> "180°C", "350-375°F" -> "180–190°C". If the text already gives
 * Celsius next to it ("350°F (175°C)", "175°C / 350°F") that Celsius value is kept and the Fahrenheit dropped.
 */
export function convertTemperaturesInText(text) {
  if (!text) return text;
  return text
    // "350°F (175°C)", "350°F / 175°C", "350 F, 175 C"
    .replace(new RegExp(`\\d{2,3}${F_UNIT}\\s*(?:\\(|/|,|or|=)?\\s*(\\d{2,3})${C_UNIT}(?:\\s*\\))?`, "gi"), (_m, c) => `${c}°C`)
    // "175°C (350°F)", "175°C / 350°F"
    .replace(new RegExp(`(\\d{2,3}${C_UNIT})\\s*(?:\\(|/|,|or|=)\\s*\\d{2,3}${F_UNIT}(?:\\s*\\))?`, "gi"), (_m, c) => c.replace(/\s*(?:°|º|˚|degrees?)?\s*(?:C|Celsius|centigrade)$/i, "°C"))
    // ranges: "350-375°F", "350 to 375 F"
    .replace(new RegExp(`(\\d{2,3})\\s*(?:-|–|—|to)\\s*(\\d{2,3})${F_UNIT}`, "gi"), (_m, lo, hi) => `${toCelsius(lo)}–${toCelsius(hi)}°C`)
    // single values
    .replace(new RegExp(`(\\d{2,3})${F_UNIT}`, "gi"), (_m, f) => `${toCelsius(f)}°C`);
}

/** "add 1/2 cup flour" -> "add 60 g (½ cup) flour". Uses the words right after the cup amount. */
export function convertCupsInText(text) {
  if (!text) return text;
  const num = `(?:\\d+\\s+\\d+\\/\\d+|\\d+\\/\\d+|\\d+(?:[.,]\\d+)?\\s?[${FRACTION_CHARS}]?|[${FRACTION_CHARS}])`;
  const re = new RegExp(`(${num})\\s*(cups?)\\b(?!\\s*\\()`, "gi");
  return text.replace(re, (match, n, _cup, offset, whole) => {
    const qty = parseNumber(n.trim());
    if (qty == null) return match;
    const tail = whole.slice(offset + match.length, offset + match.length + 40);
    const words = (tail.match(/^\s+(?:of\s+)?([A-Za-z-]+(?:\s+[A-Za-z-]+){0,2})/) || [])[1] || "";
    const target = metricFor("cup", words);
    return `${fmtMetric(qty * target.factor, target.unit)} (${fmtQty(qty)} ${plural("cup", qty)})`;
  });
}

export function localizeText(text) {
  return convertCupsInText(convertTemperaturesInText(text));
}
