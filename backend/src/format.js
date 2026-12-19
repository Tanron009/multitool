// Makes a step easy to read while cooking: short lines instead of one block of text, and a real list when a step
// adds three or more ingredients. Works on the stored text at read time, so it also fixes recipes saved earlier.
//
// stepBlocks("Add 3 tbsp mayo, 0.5 tsp garlic powder and 1 tsp salt. Mix until smooth.")
//   -> [{type:"p", text:"Add:"}, {type:"li", text:"3 tbsp mayo"}, {type:"li", text:"0.5 tsp garlic powder"},
//       {type:"li", text:"1 tsp salt"}, {type:"p", text:"Mix until smooth."}]

const FR = "½¼¾⅓⅔⅛⅜⅝⅞";
const HAS_NUMBER = new RegExp(`[\\d${FR}]`);
const PINCHY = new Set(["pinch", "pinches", "dash", "dashes", "splash", "handful", "drizzle", "squeeze", "knob", "glug", "sprinkle"]);
const NOT_AMOUNT = /\d\s*(?:°|º|˚|%|min\b|mins\b|minutes?\b|hours?\b|hrs?\b|sec\b|secs\b|seconds?\b|cm\b|mm\b|inch)/i;
const ABBREVIATIONS = new Set(["e.g", "i.e", "approx", "vs", "etc", "oz", "lb", "tbsp", "tsp", "no", "min", "sec", "ca"]);
const LONG_SENTENCE = 70;

const cap = (s) => (s ? s[0].toUpperCase() + s.slice(1) : s);
const clean = (s) => s.trim().replace(/^(?:and|then)\s+/i, "").replace(/[.!?;,]+$/, "").trim();

/** "Mix. Then stir." -> ["Mix.", "Then stir."]. Does not split after "e.g." or between "0.5" digits. */
export function splitSentences(text) {
  const out = [];
  let start = 0;
  const re = /([.!?])\s+(?=[A-Z])/g;
  let m;
  while ((m = re.exec(text))) {
    const before = text.slice(start, m.index).split(/\s+/).pop().toLowerCase();
    if (m[1] === "." && ABBREVIATIONS.has(before)) continue;
    out.push(text.slice(start, m.index + 1).trim());
    start = m.index + m[0].length;
  }
  const rest = text.slice(start).trim();
  if (rest) out.push(rest);
  return out;
}

const VERBS = [
  "place","put","add","mix","stir","whisk","slice","cut","chop","dice","mince","flatten","pound","press","roll","fold","pour",
  "heat","cook","fry","bake","roast","grill","boil","simmer","season","sprinkle","coat","dip","dredge","flip","turn","remove",
  "transfer","cover","chill","refrigerate","rest","let","serve","garnish","drain","rinse","peel","blend","mash","knead","brush",
  "drizzle","spread","top","layer","combine","toss","shake","squeeze","cool","leave","wrap","bring","reduce","taste","adjust",
  "repeat","continue","keep","reserve","strain","sift","beat","cream","melt","preheat","lay","arrange","spoon","scoop","shape",
  "form","divide","take","make","use","wipe","pat","dry","soak","marinate","steam","saute","sauté","toast","crack","separate",
  "whip","stuff","fill","insert","skewer","thread","finish","check","return","lower","raise","increase","decrease","set","dust",
  "massage","rub","score","trim","pierce","poke","prick","grease","line","grate","zest","juice","scrape","stack","tuck","tie",
];
// ", carefully slice", ", and gently flatten", ", then cover": a comma followed by the next action
const NEXT_ACTION = new RegExp(`,\\s+(?:and then\\s+|and\\s+|then\\s+)?(?=(?:[a-z]+ly\\s+)?(?:${VERBS.join("|")})\\b)`, "i");

/** A long sentence is cut where one action ends and the next begins ("..., then cover and chill"). */
function splitLong(sentence) {
  if (sentence.length <= LONG_SENTENCE) return [sentence];
  const body = sentence.replace(/[.!?]+$/, "");
  const parts = body.split(/(?:;\s+)|(?:\s+and then\s+)/i).flatMap((p) => p.split(NEXT_ACTION)).map((p) => p.trim()).filter(Boolean);
  if (parts.length < 2 || parts.some((p) => p.length < 10)) return [sentence];
  return parts.map((p) => `${cap(p.replace(/^(?:and|then)\s+/i, ""))}.`);
}

function isQuantified(seg) {
  const s = clean(seg);
  if (!s || NOT_AMOUNT.test(s)) return false;
  return s.split(/\s+/).slice(0, 4).some((w) => HAS_NUMBER.test(w) || PINCHY.has(w.toLowerCase().replace(/[^a-z]/g, "")));
}

/** Index of the word where the amount starts: the first number, or the "a" in "a small pinch of". */
function amountStart(tokens) {
  for (let i = 0; i < tokens.length; i++) {
    if (HAS_NUMBER.test(tokens[i])) return i;
    if (/^(?:a|an|some)$/i.test(tokens[i]) && tokens.slice(i + 1, i + 4).some((w) => PINCHY.has(w.toLowerCase().replace(/[^a-z]/g, "")))) return i;
  }
  return -1;
}

/** "Add 3 tbsp mayo, 1 tsp salt and a pinch of pepper." -> { lead: "Add:", items: [...] }, or null if it isn't a list. */
export function splitList(sentence) {
  const body = sentence.trim().replace(/[.!?]+$/, "");
  let segs = body.split(/,\s*(?:and\s+)?/).map((s) => s.trim()).filter(Boolean);
  // "..., 1 tsp salt and a pinch of pepper": the last "and" also separates two amounts
  const last = segs[segs.length - 1] || "";
  const am = last.match(/^(.*?)\s+and\s+(.+)$/i);
  if (am && isQuantified(am[1]) && isQuantified(am[2])) segs = [...segs.slice(0, -1), am[1], am[2]];
  if (segs.length < 3) return null;
  const k = segs.findIndex(isQuantified);
  if (k < 0 || segs.length - k < 3 || !segs.slice(k).every(isQuantified)) return null;

  const tokens = segs[k].split(/\s+/);
  const at = amountStart(tokens);
  if (at < 0) return null;
  let lead = [...segs.slice(0, k), tokens.slice(0, at).join(" ")].filter(Boolean).join(", ");
  const items = [tokens.slice(at).join(" "), ...segs.slice(k + 1)].map(clean).filter(Boolean);
  // "..., 200 g flour until smooth": what comes after the last ingredient belongs to the instruction, not the item
  const tail = items[items.length - 1].match(/^(.+?)\s+((?:until|so that|before|while|then|and then|for)\s.*)$/i);
  if (tail && isQuantified(tail[1])) {
    items[items.length - 1] = tail[1];
    lead = lead ? `${lead} ${tail[2]}` : cap(tail[2]);
  }
  return { lead: lead ? `${lead}:` : "", items };
}

export function stepBlocks(detail) {
  const blocks = [];
  for (const raw of String(detail ?? "").split(/\n+/)) {
    const line = raw.trim();
    if (!line) continue;
    const bullet = line.match(/^[-•*]\s+(.*)$/);
    if (bullet) {
      if (bullet[1].trim()) blocks.push({ type: "li", text: bullet[1].trim().replace(/[.;,]+$/, "") });
      continue;
    }
    for (const sentence of splitSentences(line)) {
      const list = splitList(sentence);
      if (list) {
        if (list.lead) blocks.push({ type: "p", text: list.lead });
        for (const text of list.items) blocks.push({ type: "li", text });
      } else {
        for (const part of splitLong(sentence)) blocks.push({ type: "p", text: part });
      }
    }
  }
  return blocks;
}

/** The recipe with `blocks` added to every step. `detail` stays as it was. */
export function withBlocks(rec) {
  if (!rec || !Array.isArray(rec.steps)) return rec;
  return { ...rec, steps: rec.steps.map((s) => ({ ...s, blocks: stepBlocks(s.detail) })) };
}
