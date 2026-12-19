import { test } from "node:test";
import assert from "node:assert/strict";
import { scaleText, scaleAmount, scaleRecipe, parseServings, singular, pluralOf } from "../src/scale.js";

const nouns = new Set(["egg", "onion", "clove", "garlic", "chicken", "breast"]);
const T = (text, f) => scaleText(text, f, nouns);

test("servings are read from the stated text", () => {
  assert.equal(parseServings("4"), 4);
  assert.equal(parseServings("Serves 4-6 people"), 4);
  assert.equal(parseServings("12 cookies"), 12);
  assert.equal(parseServings("4 (estimated)"), 4);
  assert.equal(parseServings("a crowd"), null);
  assert.equal(parseServings(""), null);
  assert.equal(parseServings(undefined), null);
});

test("metric amounts scale and re-round sensibly", () => {
  assert.equal(scaleAmount("180 g", 2), "360 g");
  assert.equal(scaleAmount("180 g", 2.5), "450 g");
  assert.equal(scaleAmount("500 g", 3), "1.5 kg");
  assert.equal(scaleAmount("1 kg", 0.5), "500 g");
  assert.equal(scaleAmount("250 ml", 4), "1 l");
  assert.equal(scaleAmount("12 g", 0.3), "4 g");
  assert.equal(scaleAmount("100-150 g", 2), "200–300 g");
  assert.equal(scaleAmount("2 dl", 2), "400 ml");
});

test("spoons and cups use fractions and the right plural", () => {
  assert.equal(scaleAmount("1 1/2 cups", 2), "3 cups");
  assert.equal(scaleAmount("1 cup", 4), "4 cups");
  assert.equal(scaleAmount("2 cups", 0.5), "1 cup");
  assert.equal(scaleAmount("3 tbsp", 0.5), "1½ tbsp");
  assert.equal(scaleAmount("1/4 tsp", 1.5), "⅜ tsp");
  assert.equal(scaleAmount("1-2 tbsp", 2), "2–4 tbsp");
  assert.equal(scaleAmount("1 tbsp", 0.1), "⅓ tsp"); // tiny tablespoons become teaspoons
  assert.equal(scaleAmount("1/4 tsp", 0.25), "a pinch");
  assert.equal(scaleAmount("2 tablespoons", 0.5), "1 tablespoon");
});

test("counted things round to halves, never to odd fractions", () => {
  assert.equal(scaleAmount("3", 0.3), "1");
  assert.equal(scaleAmount("2", 2.5), "5");
  assert.equal(scaleAmount("3", 0.5), "1½");
  assert.equal(scaleAmount("4 cloves", 0.25), "1 clove");
  assert.equal(scaleAmount("4 cloves", 0.4), "1½ cloves");
  assert.equal(scaleAmount("1 can", 3), "3 cans");
});

test("numbers inside brackets scale too", () => {
  assert.equal(scaleAmount("1 can (400 g)", 2), "2 cans (800 g)");
  assert.equal(scaleAmount("1 cup (240 ml)", 2), "2 cups (480 ml)");
});

test("amounts without a number are left alone", () => {
  for (const a of ["a pinch", "to taste", "a splash", "", "some"]) assert.equal(scaleAmount(a, 3), a);
});

test("scaling by 1 changes nothing at all", () => {
  assert.equal(scaleAmount("1 1/2 cups", 1), "1 1/2 cups");
  assert.equal(T("Add 0.5 kg beef", 1), "Add 0.5 kg beef");
});

test("step text: amounts scale, times / temperatures / sizes never do", () => {
  assert.equal(
    T("Whisk 240 ml (1 cup) milk into 60 g (½ cup) flour until smooth.", 2),
    "Whisk 480 ml (2 cups) milk into 120 g (1 cup) flour until smooth.",
  );
  assert.equal(
    T("Bake 20 minutes at 180°C, then rest 10 min and cut into 2 cm cubes.", 3),
    "Bake 20 minutes at 180°C, then rest 10 min and cut into 2 cm cubes.",
  );
  assert.equal(T("Fry for 2-3 minutes, 1 hour later add 500 g beef.", 2), "Fry for 2-3 minutes, 1 hour later add 1 kg beef.");
  assert.equal(T("Preheat the oven to 200°C. Step 2: whisk.", 4), "Preheat the oven to 200°C. Step 2: whisk.");
});

test("step text: ingredient counts scale and agree in number", () => {
  assert.equal(T("Crack 2 large eggs into the bowl.", 1.5), "Crack 3 large eggs into the bowl.");
  assert.equal(T("Crack 2 large eggs into the bowl.", 0.5), "Crack 1 large egg into the bowl.");
  assert.equal(T("Use 1 onion.", 2), "Use 2 onions.");
  assert.equal(T("Add 3 cloves garlic and 1-2 tbsp oil.", 2), "Add 6 cloves garlic and 2–4 tbsp oil.");
  assert.equal(T("Mix 2 tbsp sugar, 1 cup flour and 2 eggs.", 2), "Mix 4 tbsp sugar, 2 cups flour and 4 eggs.");
});

test("step text: a quarter teaspoon scaled right down is a pinch", () => {
  assert.equal(T("Add 1/4 tsp salt.", 0.25), "Add a pinch of salt.");
});

test("words that are not recipe amounts are not touched", () => {
  assert.equal(T("Cook for 2 hours.", 2), "Cook for 2 hours.");
  assert.equal(T("Serves 4 people.", 2), "Serves 4 people.");
  assert.equal(T("Divide into 8 portions of dough.", 2), "Divide into 8 portions of dough.");
  assert.equal(T("Cut each potato into 8 wedges, then slice into 12 pieces.", 2), "Cut each potato into 8 wedges, then slice into 12 pieces.");
  assert.equal(T("Cut into 8 pieces and add 2 eggs.", 2), "Cut into 8 pieces and add 4 eggs.");
  assert.equal(T("Stir in 2 eggs.", 2), "Stir in 4 eggs.");
});

test("singular and plural", () => {
  assert.equal(singular("eggs"), "egg");
  assert.equal(singular("tomatoes"), "tomato");
  assert.equal(singular("berries"), "berry");
  assert.equal(singular("cloves"), "clove");
  assert.equal(singular("leaves"), "leaf");
  assert.equal(singular("hummus"), "hummus");
  assert.equal(pluralOf("egg"), "eggs");
  assert.equal(pluralOf("tomato"), "tomatoes");
  assert.equal(pluralOf("berry"), "berries");
  assert.equal(pluralOf("sandwich"), "sandwiches");
  assert.equal(pluralOf("eggs"), "eggs");
});

const REC = {
  id: "r1",
  status: "done",
  servings: "4",
  servings_count: 4,
  description: "Makes 4 portions.",
  ingredients: [
    { item: "all-purpose flour", amount: "180 g", original: "1 1/2 cups", note: "sifted" },
    { item: "milk", amount: "240 ml", original: "1 cup", note: "" },
    { item: "eggs", amount: "2", original: "", note: "" },
    { item: "garlic", amount: "4 cloves", original: "", note: "" },
    { item: "salt", amount: "a pinch", original: "", note: "" },
    { item: "butter", amount: "1 tbsp", original: "", note: "" },
  ],
  steps: [
    { title: "Mix", detail: "Whisk 240 ml (1 cup) milk, 2 eggs and 180 g flour for 3 minutes.", minutes: 3 },
    { title: "Bake", detail: "Bake at 180°C for 20 minutes.", minutes: 20 },
  ],
  tips: ["Use 1 tbsp butter for extra flavour."],
};

test("scaleRecipe: every amount follows the servings, times and temperatures stay", () => {
  const six = scaleRecipe(REC, 6); // x1.5
  assert.equal(six.servings, "6");
  assert.equal(six.servings_count, 6);
  assert.equal(six.servings_base, 4);
  assert.deepEqual(six.ingredients.map((i) => i.amount), ["270 g", "360 ml", "3", "6 cloves", "a pinch", "1½ tbsp"]);
  assert.equal(six.ingredients[0].original, "2¼ cups");
  assert.equal(six.ingredients[0].note, "sifted");
  assert.equal(six.steps[0].detail, "Whisk 360 ml (1½ cups) milk, 3 eggs and 270 g flour for 3 minutes.");
  assert.equal(six.steps[0].minutes, 3);
  assert.equal(six.steps[1].detail, "Bake at 180°C for 20 minutes.");
  assert.equal(six.tips[0], "Use 1½ tbsp butter for extra flavour.");
});

test("scaleRecipe: the ingredient list and the steps always agree", () => {
  for (const n of [1, 2, 3, 5, 7, 8, 12, 24]) {
    const r = scaleRecipe(REC, n);
    const flour = r.ingredients[0].amount; // "x g"
    assert.ok(r.steps[0].detail.includes(flour), `${n}: step says ${r.steps[0].detail} but list says ${flour}`);
    assert.ok(r.steps[0].detail.includes(r.ingredients[1].amount), `${n}: milk`);
    const eggs = r.ingredients[2].amount;
    assert.match(r.steps[0].detail, new RegExp(`${eggs} eggs?\\b`), `${n}: eggs`);
  }
});

test("scaleRecipe: one egg is singular, and 4 -> 8 -> 4 gives back the original", () => {
  const one = scaleRecipe(REC, 2); // x0.5
  assert.equal(one.ingredients[2].amount, "1");
  assert.equal(one.ingredients[2].item, "egg");
  assert.match(one.steps[0].detail, /1 egg and/);
  const eight = scaleRecipe(REC, 8);
  assert.equal(eight.ingredients[2].item, "eggs");
  const back = scaleRecipe(REC, 4);
  assert.deepEqual(back.ingredients, REC.ingredients);
  assert.deepEqual(back.steps, REC.steps);
});

test("scaleRecipe: the stored recipe is never modified", () => {
  const before = JSON.stringify(REC);
  scaleRecipe(REC, 10);
  assert.equal(JSON.stringify(REC), before);
});

test("scaleRecipe: keeps words around the servings number, refuses what it can't scale", () => {
  assert.equal(scaleRecipe({ ...REC, servings: "12 cookies", servings_count: undefined }, 24).servings, "24 cookies");
  assert.equal(scaleRecipe({ ...REC, servings: "4-6", servings_count: undefined }, 8).servings, "8");
  assert.equal(scaleRecipe({ ...REC, servings: "4 (estimated)" }, 2).servings, "2 (estimated)");
  assert.equal(scaleRecipe({ ...REC, servings: "", servings_count: undefined }, 2), null);
  assert.equal(scaleRecipe(REC, 0), null);
  assert.equal(scaleRecipe(REC, 100), null);
  assert.equal(scaleRecipe(REC, 2.5), null);
});

import { fractionizeText, fractionizeRecipe } from "../src/scale.js";

test("spoon and cup decimals are shown as fractions", () => {
  assert.equal(fractionizeText("Add 0.5 tsp garlic powder and 0.25 tsp onion powder."), "Add ½ tsp garlic powder and ¼ tsp onion powder.");
  assert.equal(fractionizeText("1.5 tbsp oil, 2.75 cups milk, 0.33 cup sugar, 0.125 tsp salt"), "1½ tbsp oil, 2¾ cups milk, ⅓ cup sugar, ⅛ tsp salt");
  assert.equal(fractionizeText("0.5-1 tsp chili, 1 to 1.5 tbsp honey"), "½-1 tsp chili, 1 to 1½ tbsp honey");
});

test("decimals that are not spoons or cups are left alone", () => {
  for (const s of ["1.5 kg chicken", "1 cm to 1.5 cm thick", "0.5 l water", "Cook 2.5 minutes", "0.7 tsp", "170°C"]) {
    assert.equal(fractionizeText(s), s);
  }
});

test("a whole recipe is converted, stored fields outside the text are untouched", () => {
  const rec = {
    status: "done", servings: "4", description: "Uses 0.5 tsp salt.",
    ingredients: [{ item: "onion", amount: "0.5" }, { item: "garlic powder", amount: "0.5 tsp", original: "1/2 tsp" }, { item: "chicken", amount: "1.5 kg" }],
    steps: [{ title: "Season", detail: "Add 0.25 tsp pepper.", minutes: 2 }],
    tips: ["Use 0.75 cup water."],
  };
  const out = fractionizeRecipe(rec);
  assert.deepEqual(out.ingredients.map((i) => i.amount), ["½", "½ tsp", "1.5 kg"]);
  assert.equal(out.steps[0].detail, "Add ¼ tsp pepper.");
  assert.equal(out.steps[0].minutes, 2);
  assert.equal(out.tips[0], "Use ¾ cup water.");
  assert.equal(out.description, "Uses ½ tsp salt.");
  assert.equal(rec.ingredients[0].amount, "0.5"); // input not mutated
  assert.equal(fractionizeRecipe({ status: "processing" }).status, "processing");
});
