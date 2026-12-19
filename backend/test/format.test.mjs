import { test } from "node:test";
import assert from "node:assert/strict";
import { stepBlocks, splitSentences, splitList } from "../src/format.js";

const text = (blocks) => blocks.map((b) => (b.type === "li" ? "• " : "") + b.text);

test("sentences are split, decimals and abbreviations are not", () => {
  assert.deepEqual(splitSentences("Mix well. Add 0.5 tsp salt. Serve e.g. Parmesan on top."), ["Mix well.", "Add 0.5 tsp salt.", "Serve e.g. Parmesan on top."]);
  assert.deepEqual(splitSentences("Use 2 tbsp. sugar and stir."), ["Use 2 tbsp. sugar and stir."]);
});

test("the step from the screenshot becomes short lines and a list", () => {
  const detail =
    "Get a small bowl. Add 3 tbsp mayonnaise, 0.5 tsp garlic powder, 0.25 tsp onion powder, 0.5 tsp fresh lemon juice, a small pinch of salt, and a small pinch of black pepper. Mix everything until completely smooth, taste and adjust the seasoning if needed, then cover and put in the fridge.";
  assert.deepEqual(text(stepBlocks(detail)), [
    "Get a small bowl.",
    "Add:",
    "• 3 tbsp mayonnaise",
    "• 0.5 tsp garlic powder",
    "• 0.25 tsp onion powder",
    "• 0.5 tsp fresh lemon juice",
    "• a small pinch of salt",
    "• a small pinch of black pepper",
    "Mix everything until completely smooth.",
    "Taste and adjust the seasoning if needed.",
    "Cover and put in the fridge.",
  ]);
});

test("a lead-in and a trailing instruction are kept with the list", () => {
  assert.deepEqual(text(stepBlocks("In a large bowl, add 200 g flour, 1 tsp baking powder, 1/2 tsp salt and 2 tbsp sugar. Stir.")), [
    "In a large bowl, add:", "• 200 g flour", "• 1 tsp baking powder", "• 1/2 tsp salt", "• 2 tbsp sugar", "Stir.",
  ]);
  assert.deepEqual(text(stepBlocks("Whisk 2 eggs, 1 cup milk and 200 g flour until smooth.")), [
    "Whisk until smooth:", "• 2 eggs", "• 1 cup milk", "• 200 g flour",
  ]);
});

test("lines that are not ingredient lists stay as sentences", () => {
  for (const s of [
    "Heat oil to 180°C, add 2 chicken breasts, and fry 4 minutes.",
    "Cook for 5 minutes, flip, and cook 3 more minutes.",
    "Mix the salt and pepper, taste, and serve.",
    "Add 2 eggs and 1 cup milk.",
  ]) assert.deepEqual(text(stepBlocks(s)), [s]);
  assert.equal(splitList("Stir, stir, stir."), null);
});

test("bullet lines written by the AI are kept as a list", () => {
  assert.deepEqual(text(stepBlocks("Add to a bowl:\n- 3 tbsp mayo\n- 1 tsp salt.\nMix well.")), ["Add to a bowl:", "• 3 tbsp mayo", "• 1 tsp salt", "Mix well."]);
});

test("empty and odd input is safe", () => {
  assert.deepEqual(stepBlocks(""), []);
  assert.deepEqual(stepBlocks(undefined), []);
  assert.deepEqual(stepBlocks("   \n \n"), []);
  assert.deepEqual(text(stepBlocks("Just one short step")), ["Just one short step"]);
});

test("a short sentence is never cut up", () => {
  assert.deepEqual(text(stepBlocks("Bake, then cool.")), ["Bake, then cool."]);
});

test("one long sentence with several actions becomes one line per action", () => {
  const d = "Place the chicken breast on a cutting board, carefully slice horizontally through the breast to create two thinner cutlets, place each piece between two sheets of baking paper or plastic wrap, and gently flatten with a rolling pin or the flat bottom of a pan until approximately 1 cm to 1.5 cm thick.";
  assert.deepEqual(text(stepBlocks(d)), [
    "Place the chicken breast on a cutting board.",
    "Carefully slice horizontally through the breast to create two thinner cutlets.",
    "Place each piece between two sheets of baking paper or plastic wrap.",
    "Gently flatten with a rolling pin or the flat bottom of a pan until approximately 1 cm to 1.5 cm thick.",
  ]);
});

test("a long sentence with no clear second action is left whole", () => {
  const s = "Simmer the sauce on a low heat for about twenty minutes until it has thickened and coats the back of a spoon nicely.";
  assert.deepEqual(text(stepBlocks(s)), [s]);
});
