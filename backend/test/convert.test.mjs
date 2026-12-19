import test from "node:test";
import assert from "node:assert/strict";
import { convertIngredient as ci, convertTemperaturesInText as temps, convertCupsInText as cups, parseAmountText, parseNumber, fmtQty } from "../src/convert.js";

test("parseNumber handles fractions, mixed numbers and unicode", () => {
  assert.equal(parseNumber("1 1/2"), 1.5);
  assert.equal(parseNumber("½"), 0.5);
  assert.equal(parseNumber("1½"), 1.5);
  assert.equal(parseNumber("1,5"), 1.5);
  assert.equal(parseNumber("a"), 1);
  assert.equal(parseNumber("lots"), null);
});

test("parseAmountText reads stated amounts, including ranges", () => {
  assert.deepEqual(parseAmountText("1 1/2 cups"), { qty: 1.5, qmax: null, unit: "cup" });
  assert.deepEqual(parseAmountText("½ cup"), { qty: 0.5, qmax: null, unit: "cup" });
  assert.deepEqual(parseAmountText("1-2 cups"), { qty: 1, qmax: 2, unit: "cup" });
  assert.deepEqual(parseAmountText("2 sticks"), { qty: 2, qmax: null, unit: "stick" });
  assert.equal(parseAmountText("a handful"), null);
});

test("cups: dry ingredients become grams by ingredient, liquids become ml", () => {
  assert.equal(ci({ item: "all-purpose flour", quantity: 1, unit: "cup" }).amount, "120 g");
  assert.equal(ci({ item: "granulated sugar", quantity: 0.5, unit: "cup" }).amount, "100 g");
  assert.equal(ci({ item: "brown sugar, packed", quantity: 1, unit: "cup" }).amount, "215 g");
  assert.equal(ci({ item: "butter", quantity: 1, unit: "cup" }).amount, "225 g");
  assert.equal(ci({ item: "milk", quantity: 1, unit: "cup" }).amount, "240 ml");
  assert.equal(ci({ item: "olive oil", quantity: 0.25, unit: "cup" }).amount, "60 ml");
  assert.equal(ci({ item: "heavy cream", quantity: 1.5, unit: "cups" }).amount, "360 ml");
});

test("specific keywords beat generic ones", () => {
  assert.equal(ci({ item: "cream cheese", quantity: 1, unit: "cup" }).amount, "225 g"); // not cream -> ml
  assert.equal(ci({ item: "peanut butter", quantity: 1, unit: "cup" }).amount, "260 g"); // not butter 227
  assert.equal(ci({ item: "sour cream", quantity: 1, unit: "cup" }).amount, "245 g");
  assert.equal(ci({ item: "boiled eggs", quantity: 1, unit: "cup" }).amount, "240 ml"); // "oil" inside "boiled" must not match
});

test("unknown ingredient falls back to ml; original is kept for display", () => {
  const r = ci({ item: "mystery stuff", quantity: 1, unit: "cup", amount: "1 cup" });
  assert.equal(r.amount, "240 ml");
  assert.equal(r.original, "1 cup");
});

test("falls back to parsing the stated text when quantity/unit are missing", () => {
  const r = ci({ item: "flour", amount: "1 1/2 cups" });
  assert.equal(r.amount, "180 g");
  assert.equal(r.original, "1 1/2 cups");
  assert.equal(ci({ item: "flour", amount: "½ cup" }).amount, "60 g");
});

test("ranges convert both ends", () => {
  assert.equal(ci({ item: "milk", quantity: 1, quantity_max: 1.5, unit: "cup" }).amount, "240–360 ml");
});

test("sticks, ounces, pounds, fluid ounces, pints", () => {
  assert.equal(ci({ item: "butter", quantity: 2, unit: "sticks" }).amount, "225 g");
  assert.equal(ci({ item: "cheddar", quantity: 8, unit: "oz" }).amount, "225 g");
  assert.equal(ci({ item: "chicken breast", quantity: 1, unit: "lb" }).amount, "455 g");
  assert.equal(ci({ item: "ground beef", quantity: 3, unit: "lbs" }).amount, "1.36 kg");
  assert.equal(ci({ item: "milk", quantity: 8, unit: "fl oz" }).amount, "235 ml");
  assert.equal(ci({ item: "milk", quantity: 4, unit: "oz" }).amount, "120 ml"); // oz of a liquid -> ml
  assert.equal(ci({ item: "stock", quantity: 1, unit: "quart" }).amount, "945 ml");
});

test("things that are already metric or not convertible are left alone", () => {
  assert.equal(ci({ item: "garlic", quantity: 4, unit: "cloves", amount: "4 cloves" }).amount, "4 cloves");
  assert.equal(ci({ item: "spaghetti", quantity: 200, unit: "g", amount: "200 g" }).amount, "200 g");
  assert.equal(ci({ item: "salt", quantity: 1, unit: "tsp", amount: "1 tsp" }).amount, "1 tsp");
  assert.equal(ci({ item: "pepper", amount: "to taste" }).amount, "to taste");
  assert.equal(ci({ item: "pepper" }).amount, "");
});

test("trusts metric the creator already gave in brackets", () => {
  const r = ci({ item: "flour", quantity: 1, unit: "cup", amount: "1 cup (125 g)" });
  assert.equal(r.amount, "125 g");
  assert.equal(r.original, "1 cup (125 g)");
});

test("original is composed when the amount text is empty", () => {
  assert.equal(ci({ item: "milk", quantity: 1.5, unit: "cup" }).original, "1½ cups");
  assert.equal(ci({ item: "milk", quantity: 1, unit: "cup" }).original, "1 cup");
});

test("temperatures in step text: always Celsius, never Fahrenheit", () => {
  assert.equal(temps("Bake at 350°F for 20 min"), "Bake at 180°C for 20 min");
  assert.equal(temps("Roast at 375°F"), "Roast at 190°C");
  assert.equal(temps("Low and slow, 275°F"), "Low and slow, 140°C");
  assert.equal(temps("Warm at 200°F"), "Warm at 95°C");
  assert.equal(temps("Preheat to 425 degrees F."), "Preheat to 220°C.");
  assert.equal(temps("Oven 400 F"), "Oven 200°C");
  assert.equal(temps("Fry at 180°C"), "Fry at 180°C"); // untouched
  assert.equal(temps("Bake at 350 degrees Fahrenheit"), "Bake at 180°C");
  assert.equal(temps("Bake at 350-375°F"), "Bake at 180–190°C");
  assert.equal(temps("Oven (350 F) hot"), "Oven (180°C) hot");
  assert.equal(temps("add 200 flour and 2 f"), "add 200 flour and 2 f"); // not a temperature
});

test("when Celsius is already given next to Fahrenheit, only the Celsius stays", () => {
  assert.equal(temps("Bake at 350°F (175°C) until golden"), "Bake at 175°C until golden");
  assert.equal(temps("Bake at 175°C (350°F) now"), "Bake at 175°C now");
  assert.equal(temps("Bake at 350°F/175°C till done"), "Bake at 175°C till done");
  assert.equal(temps("Bake 175 °C / 350 °F, then rest"), "Bake 175°C, then rest");
});


test("cups in step text use the ingredient that follows", () => {
  assert.equal(cups("Add 1/2 cup flour and stir."), "Add 60 g (½ cup) flour and stir.");
  assert.equal(cups("Pour in 1 cup of milk."), "Pour in 240 ml (1 cup) milk.".replace("(1 cup) milk", "(1 cup) of milk"));
  assert.equal(cups("Whisk 2 cups sugar"), "Whisk 400 g (2 cups) sugar");
  assert.equal(cups("Nothing to convert here"), "Nothing to convert here");
});

test("fmtQty", () => {
  assert.equal(fmtQty(0.5), "½");
  assert.equal(fmtQty(1.5), "1½");
  assert.equal(fmtQty(2), "2");
  assert.equal(fmtQty(0.33), "⅓");
  assert.equal(fmtQty(1.75), "1¾");
});
