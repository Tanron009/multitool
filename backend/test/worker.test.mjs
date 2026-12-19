import test from "node:test";
import assert from "node:assert/strict";
import worker, { __test } from "../src/index.js";

// ---- mocks ----
class MemKV {
  constructor() { this.m = new Map(); }
  async put(k, v, opts) { this.m.set(k, { v, metadata: opts?.metadata }); }
  async get(k) { return this.m.get(k)?.v ?? null; }
  async getWithMetadata(k) { const e = this.m.get(k); return { value: e?.v ?? null, metadata: e?.metadata ?? null }; }
  async delete(k) { this.m.delete(k); }
  async list({ prefix = "" } = {}) {
    const keys = [...this.m.entries()]
      .filter(([k]) => k.startsWith(prefix))
      .map(([name, { metadata }]) => ({ name, metadata }));
    return { keys, list_complete: true };
  }
}

const GOOD_RECIPE = {
  is_recipe: true,
  title: "Garlic Butter Noodles",
  servings: "2",
  category: "savory",
  ingredients: [{ item: "spaghetti", amount: "200 g" }, { item: "garlic", amount: "4 cloves" }],
  steps: ["Boil the pasta.", "Fry the garlic in butter.", "Toss together."],
  tags: ["pasta"],
  missing_info: [],
};

function geminiReply(obj) {
  return new Response(JSON.stringify({ candidates: [{ content: { parts: [{ text: JSON.stringify(obj) }] } }] }), { status: 200 });
}

function makeEnv(routes) {
  const calls = [];
  const env = {
    APP_TOKEN: "secret-token",
    GEMINI_API_KEY: "g-key",
    RECIPES: new MemKV(),
    __sleep: async () => {},
    __fetch: async (url, init) => {
      calls.push({ url: String(url), init });
      for (const [match, handler] of routes) {
        if (String(url).includes(match)) return handler(url, init, calls);
      }
      return new Response("no mock", { status: 599 });
    },
  };
  return { env, calls };
}

function makeCtx() {
  const pending = [];
  return { waitUntil: (p) => pending.push(p), settle: () => Promise.all(pending) };
}

const req = (path, { method = "GET", body, token = "secret-token" } = {}) =>
  new Request(`https://x.test${path}`, {
    method,
    headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), "content-type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });

async function importAndGet(env, body) {
  const ctx = makeCtx();
  const res = await worker.fetch(req("/import", { method: "POST", body }), env, ctx);
  assert.equal(res.status, 202);
  const { id } = await res.json();
  await ctx.settle();
  const rec = await (await worker.fetch(req(`/recipes/${id}`), env, makeCtx())).json();
  return rec;
}

// ---- tests ----
test("rejects missing or wrong token, and refuses to run with no APP_TOKEN", async () => {
  const { env } = makeEnv([]);
  assert.equal((await worker.fetch(req("/recipes", { token: null }), env, makeCtx())).status, 401);
  assert.equal((await worker.fetch(req("/recipes", { token: "nope" }), env, makeCtx())).status, 401);
  env.APP_TOKEN = undefined;
  assert.equal((await worker.fetch(req("/recipes", { token: "" }), env, makeCtx())).status, 401);
  assert.equal(await (await worker.fetch(req("/health", { token: null }), env, makeCtx())).text(), "ok");
});

test("TikTok: oEmbed caption goes to Gemini and a recipe is stored", async () => {
  const { env, calls } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "garlic noodles 200g spaghetti 4 cloves garlic #pasta", author_name: "chef", thumbnail_url: "https://img/t.jpg" }))],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  const rec = await importAndGet(env, { text: "Check out this video https://www.tiktok.com/@chef/video/123?x=1" });
  assert.equal(rec.status, "done");
  assert.equal(rec.title, "Garlic Butter Noodles");
  assert.equal(rec.source.platform, "tiktok");
  assert.equal(rec.source.thumbnail, "https://img/t.jpg");
  assert.equal(rec.ingredients[0].amount, "200 g");
  assert.equal(rec.category, "savory");
  const gem = calls.find((c) => c.url.includes("generativelanguage"));
  assert.equal(gem.init.headers["x-goog-api-key"], "g-key");
  const sent = JSON.parse(gem.init.body);
  assert.ok(sent.contents[0].parts[0].text.includes("garlic noodles 200g"));
  assert.ok(sent.generationConfig.responseFormat.text.schema);
  assert.ok(gem.url.includes("gemini-3.5-flash-lite"));
});

test("Bring your own key: X-Gemini-Key is used instead of the Worker secret, and works with no secret at all", async () => {
  const { env, calls } = makeEnv([["generativelanguage", () => geminiReply(GOOD_RECIPE)]]);
  const withKey = (body) => {
    const r = req("/import", { method: "POST", body });
    r.headers.set("x-gemini-key", "user-own-key_123");
    return r;
  };
  const ctx = makeCtx();
  const res = await worker.fetch(withKey({ text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." }), env, ctx);
  assert.equal(res.status, 202);
  await res.json();
  await ctx.settle();
  assert.equal(calls.find((c) => c.url.includes("generativelanguage")).init.headers["x-goog-api-key"], "user-own-key_123");
  // The worker has no key of its own: the request's key alone must be enough.
  const bare = makeEnv([["generativelanguage", () => geminiReply(GOOD_RECIPE)]]);
  bare.env.GEMINI_API_KEY = undefined;
  const ctx2 = makeCtx();
  const res2 = await worker.fetch(withKey({ text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." }), bare.env, ctx2);
  assert.equal(res2.status, 202);
  await res2.json();
  await ctx2.settle();
  assert.ok(bare.calls.some((c) => c.init.headers?.["x-goog-api-key"] === "user-own-key_123"));
  // A junk header is ignored rather than forwarded.
  const junk = req("/recipes");
  junk.headers.set("x-gemini-key", "bad key with spaces");
  assert.equal((await worker.fetch(junk, env, makeCtx())).status, 200);
});

test("Bring your own key: a key saved from the app is checked, stored, used for imports, and never returned", async () => {
  const { env, calls } = makeEnv([
    ["generativelanguage.googleapis.com/v1beta/models", (u, init) => (init.headers["x-goog-api-key"] === "test-key-good_123456" ? new Response("{}") : new Response("{}", { status: 400 }))],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  env.GEMINI_API_KEY = undefined;
  const status = async () => (await (await worker.fetch(req("/settings"), env, makeCtx())).json()).ai_key;
  assert.equal(await status(), "missing");
  // Needs the app token like everything else.
  assert.equal((await worker.fetch(req("/settings", { token: null }), env, makeCtx())).status, 401);
  // A key Google rejects is not saved.
  const bad = await worker.fetch(req("/settings/ai-key", { method: "PUT", body: { key: "test-key-bad_9999999" } }), env, makeCtx());
  assert.equal(bad.status, 400);
  assert.equal(await status(), "missing");
  // A malformed one never reaches Google.
  assert.equal((await worker.fetch(req("/settings/ai-key", { method: "PUT", body: { key: "no spaces allowed here" } }), env, makeCtx())).status, 400);
  // The good one is saved and the answer does not echo it.
  const ok = await worker.fetch(req("/settings/ai-key", { method: "PUT", body: { key: "test-key-good_123456" } }), env, makeCtx());
  assert.equal(ok.status, 200);
  assert.ok(!JSON.stringify(await ok.json()).includes("test-key-good"));
  assert.equal(await status(), "saved");
  // Imports now use it.
  const ctx = makeCtx();
  const res = await worker.fetch(req("/import", { method: "POST", body: { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." } }), env, ctx);
  assert.equal(res.status, 202);
  await res.json();
  await ctx.settle();
  const gem = calls.filter((c) => c.url.includes("generateContent"));
  assert.ok(gem.length > 0 && gem.every((c) => c.init.headers["x-goog-api-key"] === "test-key-good_123456"));
  // Removing it puts things back.
  assert.equal((await worker.fetch(req("/settings/ai-key", { method: "DELETE" }), env, makeCtx())).status, 200);
  assert.equal(await status(), "missing");
});

test("Category: sweet is stored, listed in metadata, and the schema + prompt ask for it", async () => {
  const { env, calls } = makeEnv([["generativelanguage", () => geminiReply({ ...GOOD_RECIPE, title: "Pancakes", category: "sweet" })]]);
  const rec = await importAndGet(env, { text: "Pancakes: flour, milk, eggs and sugar. Mix and fry until golden brown." });
  assert.equal(rec.category, "sweet");
  const list = await (await worker.fetch(req("/recipes"), env, makeCtx())).json();
  const row = (list.recipes || list).find((r) => r.id === rec.id);
  assert.equal(row.category, "sweet");
  const sent = JSON.parse(calls.find((c) => c.url.includes("generativelanguage")).init.body);
  assert.deepEqual(sent.generationConfig.responseFormat.text.schema.properties.category.enum, ["savory", "sweet"]);
  assert.match(sent.contents[0].parts[0].text, /sweet/);
});

test("Category: an invalid or missing value is stored as null", async () => {
  for (const bad of ["dessert", undefined]) {
    const { env } = makeEnv([["generativelanguage", () => geminiReply({ ...GOOD_RECIPE, category: bad })]]);
    const rec = await importAndGet(env, { text: "Some dish: mix the things together and cook until done, then serve." });
    assert.equal(rec.status, "done");
    assert.equal(rec.category, null);
  }
});

test("Link/text import: the response only comes back once the recipe is finished", async () => {
  const { env } = makeEnv([["generativelanguage", () => geminiReply(GOOD_RECIPE)]]);
  const ctx = makeCtx();
  const res = await worker.fetch(req("/import", { method: "POST", body: { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." } }), env, ctx);
  assert.equal(res.status, 202);
  const { id } = await res.json();
  // No ctx.settle() here: the work must already be complete.
  const rec = await (await worker.fetch(req(`/recipes/${id}`), env, makeCtx())).json();
  assert.equal(rec.status, "done");
});

const TEXT_IN = { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." };

test("Gemini 503 is retried and then succeeds", async () => {
  let n = 0;
  const { env, calls } = makeEnv([["generativelanguage", () => (++n < 3 ? new Response("overloaded", { status: 503 }) : geminiReply(GOOD_RECIPE))]]);
  const rec = await importAndGet(env, TEXT_IN);
  assert.equal(rec.status, "done");
  assert.equal(calls.filter((c) => c.url.includes("generativelanguage")).length, 3);
  assert.ok(calls.every((c) => !c.url.includes("generativelanguage") || c.url.includes("gemini-3.5-flash-lite")));
});

test("If the main model stays unavailable, the fallback model is used", async () => {
  const { env, calls } = makeEnv([
    ["gemini-3.5-flash-lite", () => new Response("down", { status: 503 })],
    ["gemini-3.1-flash-lite", () => geminiReply(GOOD_RECIPE)],
  ]);
  const rec = await importAndGet(env, TEXT_IN);
  assert.equal(rec.status, "done");
  assert.equal(calls.filter((c) => c.url.includes("gemini-3.5-flash-lite")).length, 3);
  assert.equal(calls.filter((c) => c.url.includes("gemini-3.1-flash-lite")).length, 1);
});

test("If Gemini is down everywhere, the import fails with a clear message", async () => {
  const { env } = makeEnv([["generativelanguage", () => new Response("down", { status: 503 })]]);
  const rec = await importAndGet(env, TEXT_IN);
  assert.equal(rec.status, "failed");
  assert.match(rec.error.message, /unavailable right now \(503\)/);
});

test("A model answer without is_recipe still counts if it has ingredients and steps", async () => {
  const { is_recipe, ...noFlag } = GOOD_RECIPE;
  const { env } = makeEnv([["generativelanguage", () => geminiReply(noFlag)]]);
  const rec = await importAndGet(env, TEXT_IN);
  assert.equal(rec.status, "done");
  assert.equal(rec.title, "Garlic Butter Noodles");
});

test("Explicit is_recipe:false is still refused", async () => {
  const { env } = makeEnv([["generativelanguage", () => geminiReply({ is_recipe: false, reason: "Just a joke." })]]);
  const rec = await importAndGet(env, TEXT_IN);
  assert.equal(rec.status, "failed");
  assert.equal(rec.error.message, "Just a joke.");
});

test("Ingredients that arrive as plain strings or with numeric amounts are tolerated", async () => {
  const odd = { ...GOOD_RECIPE, ingredients: ["200 g spaghetti", { item: "garlic", amount: 4 }, { name: "butter", amount: "1 tbsp" }, 7] };
  const { env } = makeEnv([["generativelanguage", () => geminiReply(odd)]]);
  const rec = await importAndGet(env, TEXT_IN);
  assert.equal(rec.status, "done");
  assert.deepEqual(rec.ingredients.map((i) => i.item), ["200 g spaghetti", "garlic", "butter"]);
});

test("TikTok short links are resolved before oEmbed", async () => {
  const { env, calls } = makeEnv([
    ["vm.tiktok.com", () => Object.defineProperty(new Response("", { status: 200 }), "url", { value: "https://www.tiktok.com/@chef/video/999?utm=1" })],
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "x", author_name: "a" }))],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  const rec = await importAndGet(env, { url: "https://vm.tiktok.com/ZMabc/" });
  assert.equal(rec.status, "done");
  const o = calls.find((c) => c.url.includes("oembed"));
  assert.ok(decodeURIComponent(o.url).includes("/video/999"));
  assert.ok(!decodeURIComponent(o.url).includes("utm=1"));
});

test("Instagram: tokenless oEmbed, caption text pulled from embed html", async () => {
  const { env, calls } = makeEnv([
    ["instagram_oembed", () => new Response(JSON.stringify({ html: '<blockquote><p>Easy pancakes: 1 cup flour, 1 egg &amp; milk. Mix, fry.</p></blockquote>', type: "rich" }))],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  const rec = await importAndGet(env, { url: "https://www.instagram.com/reel/ABC123/" });
  assert.equal(rec.status, "done");
  const o = calls.find((c) => c.url.includes("instagram_oembed"));
  assert.ok(!o.url.includes("access_token"));
  const prompt = JSON.parse(calls.find((c) => c.url.includes("generativelanguage")).init.body).contents[0].parts[0].text;
  assert.ok(prompt.includes("1 egg & milk"));
});

test("Instagram stories and non-post links fail with a clear message", async () => {
  const { env } = makeEnv([]);
  let rec = await importAndGet(env, { url: "https://www.instagram.com/stories/someone/123/" });
  assert.equal(rec.status, "failed");
  assert.match(rec.error.message, /stories/i);
  rec = await importAndGet(env, { url: "https://www.instagram.com/someone/" });
  assert.equal(rec.status, "failed");
  assert.equal(rec.error.code, "unsupported");
});

test("Private/removed post (oEmbed 404) -> failed/unavailable", async () => {
  const { env } = makeEnv([["tiktok.com/oembed", () => new Response("nope", { status: 404 })]]);
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/1" });
  assert.equal(rec.status, "failed");
  assert.equal(rec.error.code, "unavailable");
});

test("Web page: JSON-LD Recipe (inside @graph) is sent as structured data", async () => {
  const html = `<html><head><title>T</title><meta property="og:image" content="https://img/og.jpg">
  <script type="application/ld+json">{"@graph":[{"@type":"WebSite"},{"@type":["Recipe"],"name":"Soup","recipeIngredient":["1 onion"]}]}</script></head><body>blah</body></html>`;
  const { env, calls } = makeEnv([
    ["blog.test/soup", () => new Response(html)],
    ["generativelanguage", () => geminiReply({ ...GOOD_RECIPE, title: "Soup" })],
  ]);
  const rec = await importAndGet(env, { url: "https://blog.test/soup" });
  assert.equal(rec.status, "done");
  assert.equal(rec.source.thumbnail, "https://img/og.jpg");
  const prompt = JSON.parse(calls.find((c) => c.url.includes("generativelanguage")).init.body).contents[0].parts[0].text;
  assert.ok(prompt.includes('"recipeIngredient":["1 onion"]'));
});

test("Pasted text only (no URL) works", async () => {
  const { env } = makeEnv([["generativelanguage", () => geminiReply(GOOD_RECIPE)]]);
  const rec = await importAndGet(env, { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." });
  assert.equal(rec.status, "done");
  assert.equal(rec.source.platform, "text");
});

test("Not-a-recipe -> failed/no_recipe, with caption-only hint for social posts", async () => {
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "wait for it 😂", author_name: "a" }))],
    ["generativelanguage", () => geminiReply({ is_recipe: false, reason: "The caption is just a joke." })],
  ]);
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/2" });
  assert.equal(rec.status, "failed");
  assert.equal(rec.error.code, "no_recipe");
  assert.match(rec.error.message, /caption/i);
  assert.match(rec.error.message, /camera roll/i);
});

test("Gemini 400 on the first request shape retries with the legacy field names", async () => {
  let n = 0;
  const { env } = makeEnv([
    ["generativelanguage", (url, init) => {
      n++;
      const cfg = JSON.parse(init.body).generationConfig;
      if (cfg.responseFormat) return new Response("bad field", { status: 400 });
      assert.equal(cfg.responseMimeType, "application/json");
      assert.ok(cfg.responseJsonSchema);
      return geminiReply(GOOD_RECIPE);
    }],
  ]);
  const rec = await importAndGet(env, { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." });
  assert.equal(rec.status, "done");
  assert.equal(n, 2);
});

test("Gemini 429 -> failed/busy; fenced JSON is still parsed", async () => {
  let { env } = makeEnv([["generativelanguage", () => new Response("", { status: 429 })]]);
  let rec = await importAndGet(env, { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." });
  assert.equal(rec.error.code, "busy");

  ({ env } = makeEnv([["generativelanguage", () => new Response(JSON.stringify({ candidates: [{ content: { parts: [{ text: "```json\n" + JSON.stringify(GOOD_RECIPE) + "\n```" }] } }] }))]]));
  rec = await importAndGet(env, { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." });
  assert.equal(rec.status, "done");
});

test("input validation, list ordering, delete", async () => {
  const { env } = makeEnv([["generativelanguage", () => geminiReply(GOOD_RECIPE)]]);
  const ctx = makeCtx();
  assert.equal((await worker.fetch(req("/import", { method: "POST", body: { text: "hi" } }), env, ctx)).status, 400);
  assert.equal((await worker.fetch(req("/import", { method: "POST", body: { url: "ftp://x" } }), env, ctx)).status, 400);

  const a = await importAndGet(env, { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." });
  await new Promise((r) => setTimeout(r, 5));
  const b = await importAndGet(env, { text: "Second recipe text that is long enough to pass the check." });
  const list = await (await worker.fetch(req("/recipes"), env, makeCtx())).json();
  assert.deepEqual(list.map((r) => r.id), [b.id, a.id]);
  assert.equal(list[0].title, "Garlic Butter Noodles");

  await worker.fetch(req(`/recipes/${a.id}`, { method: "DELETE" }), env, makeCtx());
  assert.equal((await worker.fetch(req(`/recipes/${a.id}`), env, makeCtx())).status, 404);
});

test("KV metadata stays under 1024 bytes even with a huge thumbnail URL and non-ASCII title", async () => {
  const huge = "https://p16-sign.tiktokcdn.com/" + "a".repeat(2000);
  const meta = __test.buildMetadata({
    id: "x", status: "done", created_at: 1, title: "ö".repeat(300),
    source: { platform: "tiktok", thumbnail: huge }, error: { message: "e".repeat(500) },
  });
  assert.ok(__test.byteLength(meta) <= 1024, `metadata was ${__test.byteLength(meta)} bytes`);
  assert.equal(meta.thumbnail, null);

  // end to end: a long thumbnail must not break the import
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "noodles", author_name: "a", thumbnail_url: huge }))],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  const origPut = env.RECIPES.put.bind(env.RECIPES);
  env.RECIPES.put = async (k, v, opts) => {
    assert.ok(__test.byteLength(opts.metadata) <= 1024);
    return origPut(k, v, opts);
  };
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/5" });
  assert.equal(rec.status, "done");
  assert.equal(rec.source.thumbnail, huge); // full record keeps it
});

// ---------- video ----------

const VIDEO_BYTES = new Uint8Array(4096).map((_, i) => i % 251);

/** Mocks for Gemini's Files API: start (returns upload url) -> upload -> get (ACTIVE) -> delete. */
function filesApiRoutes(state, { finalState = "ACTIVE", firstState = "PROCESSING", reply = GOOD_RECIPE } = {}) {
  return [
    ["upload/v1beta/files", (url, init) => {
      state.startHeaders = init.headers;
      return new Response("{}", { status: 200, headers: { "x-goog-upload-url": "https://upload.test/abc" } });
    }],
    ["upload.test/abc", async (url, init) => {
      state.uploadHeaders = init.headers;
      state.uploaded = new Uint8Array(await new Response(init.body).arrayBuffer());
      return new Response(JSON.stringify({ file: { name: "files/abc", uri: "https://generativelanguage.googleapis.com/v1beta/files/abc", mimeType: "video/mp4", state: firstState } }));
    }],
    ["v1beta/files/abc", (url, init) => {
      if (init?.method === "DELETE") { state.deleted = true; return new Response("{}"); }
      state.polls = (state.polls || 0) + 1;
      return new Response(JSON.stringify({ name: "files/abc", uri: "https://generativelanguage.googleapis.com/v1beta/files/abc", mimeType: "video/mp4", state: finalState }));
    }],
    ["generativelanguage", (url, init) => { state.generateBody = JSON.parse(init.body); return geminiReply(reply); }],
  ];
}

async function startVideoImport(env, body) {
  const res = await worker.fetch(req("/import", { method: "POST", body: { has_video: true, ...body } }), env, makeCtx());
  assert.equal(res.status, 202);
  return (await res.json()).id;
}

function putVideo(env, id, bytes = VIDEO_BYTES, { type = "video/mp4", length = bytes.length, token = "secret-token" } = {}) {
  const headers = { authorization: `Bearer ${token}`, "content-type": type };
  if (length != null) headers["content-length"] = String(length);
  return worker.fetch(new Request(`https://x.test/recipes/${id}/video`, { method: "PUT", headers, body: bytes }), env, makeCtx());
}

test("Video + caption: link is parked until the video arrives, then both go to Gemini", async () => {
  const state = {};
  const { env, calls } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "my caption: 1 cup flour", author_name: "chef", thumbnail_url: "https://img/t.jpg" }))],
    ...filesApiRoutes(state),
  ]);
  const id = await startVideoImport(env, { url: "https://www.tiktok.com/@chef/video/77" });

  // Nothing is processed yet: still "processing" and no outbound calls were made.
  assert.equal(JSON.parse(await env.RECIPES.get(`r:${id}`)).status, "processing");
  assert.equal(calls.length, 0);
  assert.ok(await env.RECIPES.get(`in:${id}`));

  const res = await putVideo(env, id);
  assert.equal(res.status, 200);
  const rec = await res.json();

  assert.equal(rec.status, "done");
  assert.deepEqual(rec.used, { video: true, caption: true, text: false });
  assert.equal(rec.source.platform, "tiktok");
  assert.equal(rec.source.author, "chef");

  // video bytes arrived at Gemini untouched, with the right resumable-upload headers
  assert.deepEqual(state.uploaded, VIDEO_BYTES);
  assert.equal(state.startHeaders["x-goog-upload-protocol"], "resumable");
  assert.equal(state.startHeaders["x-goog-upload-command"], "start");
  assert.equal(state.startHeaders["x-goog-upload-header-content-length"], String(VIDEO_BYTES.length));
  assert.equal(state.startHeaders["x-goog-upload-header-content-type"], "video/mp4");
  assert.equal(state.uploadHeaders["x-goog-upload-command"], "upload, finalize");
  assert.equal(state.uploadHeaders["x-goog-upload-offset"], "0");
  assert.ok(state.polls >= 1, "waited for the file to leave PROCESSING");

  // generateContent got the video AND the caption text
  const parts = state.generateBody.contents[0].parts;
  assert.equal(parts[0].file_data.file_uri, "https://generativelanguage.googleapis.com/v1beta/files/abc");
  assert.equal(parts[0].file_data.mime_type, "video/mp4");
  assert.ok(parts[1].text.includes("my caption: 1 cup flour"));
  assert.match(parts[1].text, /A video is attached/);

  // cleanup: parked input removed, uploaded file deleted
  assert.equal(await env.RECIPES.get(`in:${id}`), null);
  assert.equal(state.deleted, true);
});

test("Video only (no link): platform is 'video'", async () => {
  const state = {};
  const { env } = makeEnv(filesApiRoutes(state));
  const id = await startVideoImport(env, {});
  const rec = await (await putVideo(env, id, VIDEO_BYTES, { type: "video/quicktime" })).json();
  assert.equal(rec.status, "done");
  assert.equal(rec.source.platform, "video");
  assert.deepEqual(rec.used, { video: true, caption: false, text: false });
});

test("Video still imports when the caption can't be fetched (private post, 404)", async () => {
  const state = {};
  const { env } = makeEnv([["tiktok.com/oembed", () => new Response("nope", { status: 404 })], ...filesApiRoutes(state)]);
  const id = await startVideoImport(env, { url: "https://www.tiktok.com/@a/video/9" });
  const rec = await (await putVideo(env, id)).json();
  assert.equal(rec.status, "done");
  assert.equal(rec.used.caption, false);
  assert.equal(rec.used.video, true);
});

test("Video upload validation", async () => {
  const state = {};
  const { env } = makeEnv(filesApiRoutes(state));
  // unknown id
  assert.equal((await putVideo(env, "does-not-exist")).status, 404);
  // import created WITHOUT has_video has nothing parked
  const plain = await (await worker.fetch(req("/import", { method: "POST", body: { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." } }), env, makeCtx())).json();
  assert.equal((await putVideo(env, plain.id)).status, 409);

  const id = await startVideoImport(env, {});
  assert.equal((await putVideo(env, id, VIDEO_BYTES, { type: "image/png" })).status, 415);
  assert.equal((await putVideo(env, id, VIDEO_BYTES, { length: null })).status, 411);
  assert.equal((await putVideo(env, id, VIDEO_BYTES, { length: 200 * 1024 * 1024 })).status, 413);
  assert.equal((await putVideo(env, id, VIDEO_BYTES, { token: "wrong" })).status, 401);

  // a valid upload works, and a second one is refused
  assert.equal((await putVideo(env, id)).status, 200);
  assert.equal((await putVideo(env, id)).status, 409);
});

test("Gemini failing to process the video -> failed record, uploaded file still deleted", async () => {
  const state = {};
  const { env } = makeEnv(filesApiRoutes(state, { finalState: "FAILED" }));
  const id = await startVideoImport(env, {});
  const rec = await (await putVideo(env, id)).json();
  assert.equal(rec.status, "failed");
  assert.equal(rec.error.code, "ai_failed");
  assert.equal(state.deleted, true);
});

test("Video that Gemini says has no recipe -> failed/no_recipe without the 'share the video' hint", async () => {
  const state = {};
  const { env } = makeEnv(filesApiRoutes(state, { reply: { is_recipe: false, reason: "It's a dance video." } }));
  const id = await startVideoImport(env, {});
  const rec = await (await putVideo(env, id)).json();
  assert.equal(rec.status, "failed");
  assert.equal(rec.error.code, "no_recipe");
  assert.ok(!/camera roll/i.test(rec.error.message));
});

test("Abandoned imports show as failed after 10 minutes instead of spinning forever", async () => {
  const { env } = makeEnv([]);
  const id = await startVideoImport(env, {});
  const rec = JSON.parse(await env.RECIPES.get(`r:${id}`));
  const old = { ...rec, created_at: Date.now() - 11 * 60 * 1000 };
  await env.RECIPES.put(`r:${id}`, JSON.stringify(old), { metadata: { status: "processing", created_at: old.created_at } });
  const got = await (await worker.fetch(req(`/recipes/${id}`), env, makeCtx())).json();
  assert.equal(got.status, "failed");
  assert.equal(got.error.code, "timeout");
  const list = await (await worker.fetch(req("/recipes"), env, makeCtx())).json();
  assert.equal(list[0].status, "failed");
  assert.match(list[0].error, /timed out/i);
});

// ---------- conversions + detailed steps, end to end ----------

test("Cups become grams/ml, °F becomes °C, and steps are stored with title and detail", async () => {
  const { env } = makeEnv([
    ["generativelanguage", () => geminiReply({
      is_recipe: true,
      title: "Pancakes",
      ingredients: [
        { item: "all-purpose flour", quantity: 1.5, unit: "cups", amount: "1 1/2 cups" },
        { item: "milk", quantity: 1, unit: "cup", amount: "1 cup" },
        { item: "eggs", quantity: 2, unit: "", amount: "2" },
        { item: "salt", amount: "a pinch" },
      ],
      steps: [
        { title: "Mix the batter", detail: "Whisk 1 cup milk into 1/2 cup flour until smooth.", minutes: 3 },
        { title: "Heat the pan", detail: "Heat a pan to 350°F over medium heat until a drop of water dances." },
        "Cook until golden, about 2 minutes per side.",
      ],
      tips: ["Rest the batter 10 minutes for fluffier pancakes."],
    })],
  ]);
  const rec = await importAndGet(env, { text: "Pancakes: flour, milk, eggs. Mix and fry until golden brown please." });
  assert.equal(rec.status, "done");

  const [flour, milk, eggs, salt] = rec.ingredients;
  assert.equal(flour.amount, "180 g");
  assert.equal(flour.original, "1 1/2 cups");
  assert.equal(milk.amount, "240 ml");
  assert.equal(eggs.amount, "2");
  assert.equal(eggs.original, "");
  assert.equal(salt.amount, "a pinch");

  assert.equal(rec.steps.length, 3);
  assert.equal(rec.steps[0].title, "Mix the batter");
  assert.equal(rec.steps[0].minutes, 3);
  assert.equal(rec.steps[0].detail, "Whisk 240 ml (1 cup) milk into 60 g (½ cup) flour until smooth.");
  assert.match(rec.steps[1].detail, /180°C/);
  assert.doesNotMatch(rec.steps[1].detail, /°F/);
  assert.deepEqual(rec.steps[2], {
    title: "",
    detail: "Cook until golden, about 2 minutes per side.",
    minutes: null,
    blocks: [{ type: "p", text: "Cook until golden, about 2 minutes per side." }],
  });
  assert.equal(rec.tips.length, 1);
});

test("The prompt demands English and Celsius, and no Fahrenheit survives in any field", async () => {
  const state = {};
  const { env } = makeEnv([
    ["generativelanguage", (url, init) => { state.body = JSON.parse(init.body); return geminiReply({
      ...GOOD_RECIPE,
      title: "Pancakes 350°F",
      description: "Bake at 350°F (175°C).",
      ingredients: [{ item: "butter", amount: "1 tbsp", note: "melted, then cool to 100°F" }],
      steps: [{ title: "Bake", detail: "Bake at 400°F for 10 min." }],
      tips: ["Never go above 425 degrees F."],
      missing_info: ["Oven at 350 F?"],
    }); }],
  ]);
  const rec = await importAndGet(env, { text: "Pannkakor: mjöl, mjölk, ägg. Blanda och stek tills de är gyllene." });
  const prompt = state.body.contents[0].parts[0].text;
  assert.match(prompt, /ALWAYS write the whole recipe in English/);
  assert.match(prompt, /Celsius/);
  assert.doesNotMatch(prompt, /Keep the source language/);
  assert.doesNotMatch(JSON.stringify(rec), /°F|Fahrenheit| F\b/);
  assert.equal(rec.title, "Pancakes 180°C");
  assert.equal(rec.ingredients[0].note, "melted, then cool to 40°C");
  assert.equal(rec.missing_info[0], "Oven at 180°C?");
});

test("The prompt asks for every step in detail and forbids guessing amounts", async () => {
  const { env, calls } = makeEnv([["generativelanguage", () => geminiReply(GOOD_RECIPE)]]);
  await importAndGet(env, { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." });
  const prompt = JSON.parse(calls.find((c) => c.url.includes("generativelanguage")).init.body).contents[0].parts[0].text;
  assert.match(prompt, /EVERY step/);
  assert.match(prompt, /Do NOT guess amounts/);
  assert.match(prompt, /do not change quantities/i);
});

test("helpers", () => {
  assert.equal(__test.firstUrl("see https://a.test/x?y=1, ok"), "https://a.test/x?y=1");
  assert.equal(__test.platformOf("https://vm.tiktok.com/abc"), "tiktok");
  assert.equal(__test.platformOf("https://www.instagram.com/reel/x"), "instagram");
  assert.equal(__test.platformOf("https://nottiktok.com/x"), "web");
  assert.equal(__test.htmlToText("<p>a &amp; b</p><script>x()</script><p>c</p>"), "a & b\nc");
});

// ---------- link resolver (Apify) ----------

const APIFY_IG = "neverempty~instagram-post-details-scraper";
const APIFY_TT = "unseenuser~tiktok-no-watermark-url-extractor";
const APIFY_TT_STORED = "dltik~tiktok-video-downloader";
const VIDEO_RES = (bytes = VIDEO_BYTES, type = "video/mp4", extra = {}) =>
  new Response(bytes, { status: 200, headers: { "content-type": type, "content-length": String(bytes.length), ...extra } });

test("Instagram link: Apify gives caption + video, the video goes to Gemini, no paste needed", async () => {
  const state = {};
  const { env, calls } = makeEnv([
    [APIFY_IG, (url, init) => {
      state.apifyBody = JSON.parse(init.body);
      return new Response(JSON.stringify([{ status: "ok", caption: "Pancakes: 1 cup flour, 1 egg", videoUrl: "https://cdn.test/reel.mp4", ownerUsername: "cook", displayUrl: "https://cdn.test/t.jpg" }]), { status: 201 });
    }],
    ["cdn.test/reel.mp4", () => VIDEO_RES()],
    ["graph.facebook.com", () => new Response("nope", { status: 400 })],
    ...filesApiRoutes(state),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.instagram.com/reel/ABC123/?igsh=xyz" });

  assert.equal(rec.status, "done");
  assert.equal(rec.source.platform, "instagram");
  assert.equal(rec.source.author, "cook");
  assert.deepEqual(rec.used, { video: true, caption: true, text: false });
  assert.deepEqual(state.apifyBody.urls, ["https://www.instagram.com/reel/ABC123/?igsh=xyz"]);
  assert.deepEqual(state.uploaded, VIDEO_BYTES);
  const parts = state.generateBody.contents[0].parts;
  assert.ok(parts[1].text.includes("Pancakes: 1 cup flour, 1 egg"));
  assert.match(parts[1].text, /A video is attached/);
  assert.ok(calls.find((c) => c.url.includes("token=apify-secret")), "token is sent to Apify");
  assert.equal(state.deleted, true);
});

test("TikTok link: the first scraper's link works, no second Apify run", async () => {
  const state = {};
  let apifyRuns = 0;
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "oembed caption", author_name: "chef", thumbnail_url: "https://img/t.jpg" }))],
    [APIFY_TT, (url, init) => {
      apifyRuns++;
      state.ttBody = JSON.parse(init.body);
      return new Response(JSON.stringify([{ desc: "Garlic noodles\n200g spaghetti", clean_url: "https://tt.test/raw.mp4", has_watermark: false }]), { status: 201 });
    }],
    ["tt.test/raw.mp4", (url, init) => { state.dlHeaders = init.headers; return VIDEO_RES(); }],
    ...filesApiRoutes(state),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@chef/video/77" });
  assert.equal(rec.status, "done");
  assert.equal(apifyRuns, 1);
  assert.deepEqual(state.ttBody, { urls: ["https://www.tiktok.com/@chef/video/77"] });
  assert.equal(state.dlHeaders.referer, "https://www.tiktok.com/");
  assert.equal(rec.used.video, true);
  assert.match(state.generateBody.contents[0].parts[1].text, /Garlic noodles/);
});

test("TikTok link: when the first link can't be downloaded, the stored copy is requested and used", async () => {
  const state = {};
  const bodies = [];
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "c", author_name: "chef" }))],
    [APIFY_TT, () => new Response(JSON.stringify([{ desc: "Garlic noodles", clean_url: "https://tt.test/raw.mp4" }]), { status: 201 })],
    [APIFY_TT_STORED, (url, init) => {
      bodies.push(JSON.parse(init.body));
      return new Response(JSON.stringify([{ description: "Garlic noodles", file_url: "https://api.apify.com/v2/key-value-stores/s/records/v.mp4" }]), { status: 201 });
    }],
    ["tt.test/raw.mp4", () => new Response("forbidden", { status: 403 })],
    ["key-value-stores/s/records/v.mp4", (url) => { state.storedUrl = String(url); return VIDEO_RES(); }],
    ...filesApiRoutes(state),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@chef/video/78" });
  assert.equal(rec.status, "done");
  assert.equal(bodies.length, 1);
  assert.equal(bodies[0].saveVideoFiles, true);
  assert.match(state.storedUrl, /token=apify-secret/);
  assert.equal(rec.used.video, true);
});

test("TikTok link: the first scraper finds nothing, the second one is tried and its reason is reported if it fails too", async () => {
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "just a joke", author_name: "a" }))],
    [APIFY_TT, () => new Response(JSON.stringify([{ error: "Video not found" }]), { status: 201 })],
    [APIFY_TT_STORED, () => new Response(JSON.stringify([{ type: "unavailable", reason: "no_data", message: "Video unavailable (private, removed, or region-locked)." }]), { status: 201 })],
    ["generativelanguage", () => geminiReply({ is_recipe: false, reason: "Not a recipe." })],
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/12" });
  assert.equal(rec.status, "failed");
  assert.match(rec.error.message, /Video unavailable/);
});

test("Apify down: falls back to the caption alone, and the failure says why the video is missing", async () => {
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "just a joke", author_name: "a" }))],
    [APIFY_TT, () => new Response("{\"error\":\"credit\"}", { status: 402 })],
    [APIFY_TT_STORED, () => new Response("{\"error\":\"credit\"}", { status: 402 })],
    ["generativelanguage", () => geminiReply({ is_recipe: false, reason: "Not a recipe." })],
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/3" });
  assert.equal(rec.status, "failed");
  assert.equal(rec.error.code, "no_recipe");
  assert.match(rec.error.message, /Apify answered 402/);
  assert.match(rec.error.message, /camera roll/i);
});

test("Apify down but the caption holds the recipe: the import still succeeds", async () => {
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "Noodles: 200g spaghetti, 4 cloves garlic", author_name: "a" }))],
    [APIFY_TT, () => new Response("boom", { status: 500 })],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/4" });
  assert.equal(rec.status, "done");
  assert.equal(rec.used.video, false);
});

test("Instagram: a video over 80 MB is skipped but the caption still works", async () => {
  const { env } = makeEnv([
    [APIFY_IG, () => new Response(JSON.stringify([{ status: "ok", caption: "Noodles: 200g spaghetti, 4 cloves garlic", videoUrl: "https://cdn.test/big.mp4" }]), { status: 201 })],
    ["cdn.test/big.mp4", () => new Response("x", { status: 200, headers: { "content-type": "video/mp4", "content-length": String(90 * 1024 * 1024) } })],
    ["graph.facebook.com", () => new Response("nope", { status: 400 })],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.instagram.com/reel/BIG/" });
  assert.equal(rec.status, "done");
  assert.equal(rec.used.video, false);
  assert.equal(rec.used.caption, true);
});

test("Video link without Content-Length is buffered and still uploaded", async () => {
  const state = {};
  const { env } = makeEnv([
    [APIFY_IG, () => new Response(JSON.stringify([{ status: "ok", caption: "c: 1 egg", videoUrl: "https://cdn.test/nolen.mp4" }]), { status: 201 })],
    ["cdn.test/nolen.mp4", () => new Response(VIDEO_BYTES, { status: 200, headers: { "content-type": "application/octet-stream" } })],
    ["graph.facebook.com", () => new Response("nope", { status: 400 })],
    ...filesApiRoutes(state),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.instagram.com/p/NOLEN/" });
  assert.equal(rec.status, "done");
  assert.deepEqual(state.uploaded, VIDEO_BYTES);
  assert.equal(state.startHeaders["x-goog-upload-header-content-type"], "video/mp4");
});

test("Instagram /share/ links are expanded to the real post before Apify is called", async () => {
  const state = {};
  const { env } = makeEnv([
    // A real fetch that follows redirects reports the final address in response.url.
    ["instagram.com/share/reel/SHARE1", () => { const r = new Response("<html>", { status: 200 }); Object.defineProperty(r, "url", { value: "https://www.instagram.com/reel/REAL99/?utm=1" }); return r; }],
    [APIFY_IG, (url, init) => { state.apifyBody = JSON.parse(init.body); return new Response(JSON.stringify([{ status: "ok", caption: "c: 1 egg", videoUrl: "https://cdn.test/r.mp4" }]), { status: 201 }); }],
    ["cdn.test/r.mp4", () => VIDEO_RES()],
    ["graph.facebook.com", () => new Response("nope", { status: 400 })],
    ...filesApiRoutes(state),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.instagram.com/share/reel/SHARE1" });
  assert.equal(rec.status, "done");
  assert.deepEqual(state.apifyBody.urls, ["https://www.instagram.com/reel/REAL99/"]);
});

test("Without APIFY_TOKEN nothing changes: no Apify calls", async () => {
  const { env, calls } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "Noodles: 200g spaghetti", author_name: "a" }))],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/5" });
  assert.equal(rec.status, "done");
  assert.ok(!calls.some((c) => c.url.includes("apify")));
});

test("Custom actor ids from the environment are used", async () => {
  const seen = [];
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "Noodles: 200g spaghetti", author_name: "a" }))],
    ["acts/me~my-tiktok/", (url) => { seen.push(String(url)); return new Response("[]", { status: 201 }); }],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  env.APIFY_TOKEN = "apify-secret";
  env.APIFY_TIKTOK_ACTOR = "me~my-tiktok";
  await importAndGet(env, { url: "https://www.tiktok.com/@a/video/6" });
  assert.ok(seen.length >= 1);
});

// ---------- reading and word meanings ----------

test("Every step comes with short readable lines and lists, the original text stays", async () => {
  const detail = "Get a small bowl. Add 3 tbsp mayonnaise, 0.5 tsp garlic powder, 0.25 tsp onion powder and a small pinch of salt. Mix until smooth, then cover and chill.";
  const { env } = makeEnv([["generativelanguage", () => geminiReply({ ...GOOD_RECIPE, servings: "4", servings_count: 4, steps: [{ title: "Sauce", detail }] })]]);
  const rec = await importAndGet(env, { text: "Sauce: mayo, garlic powder, onion powder, salt. Mix it all together nicely." });
  const get = async (q) => (await worker.fetch(req(`/recipes/${rec.id}${q}`), env, makeCtx())).json();
  for (const r of [await get(""), await get("?servings=8")]) {
    assert.equal(r.steps[0].blocks[0].text, "Get a small bowl.");
    assert.deepEqual(r.steps[0].blocks.slice(1, 2), [{ type: "p", text: "Add:" }]);
    assert.ok(r.steps[0].blocks.filter((b) => b.type === "li").length >= 4);
    assert.equal(r.steps[0].blocks.at(-1).text, "Mix until smooth, then cover and chill."); // short enough to stay one line
  }
  // amounts in the list follow the servings
  const eight = await get("?servings=8");
  assert.equal(eight.steps[0].blocks[2].text, "6 tbsp mayonnaise");
  // the stored text is untouched; it is only shown with fractions instead of decimals
  assert.equal((await get("")).steps[0].detail, detail.replace("0.5 tsp", "½ tsp").replace("0.25 tsp", "¼ tsp"));
  assert.equal((await get("")).steps[0].blocks[4].text, "¼ tsp onion powder");
});

test("Define: explains a word from the step, caches it, and cleans the word", async () => {
  let calls = 0;
  const state = {};
  const { env } = makeEnv([["generativelanguage", (url, init) => {
    calls++;
    state.body = JSON.parse(init.body);
    return geminiReply({ meaning: "Brought back to room temperature after being frozen. Heat it to 180°F if needed." });
  }]]);
  const ask = (word, step = "Make sure the chicken is fully thawed before cooking.") =>
    worker.fetch(req("/define", { method: "POST", body: { word, step, title: "Chicken tenders" } }), env, makeCtx());

  const first = await ask("thawed,");
  assert.equal(first.status, 200);
  const out = await first.json();
  assert.equal(out.word, "thawed");
  assert.equal(out.meaning, "Brought back to room temperature after being frozen. Heat it to 80°C if needed."); // 180°F from the AI came back as °C
  assert.match(state.body.contents[0].parts[0].text, /Word: "thawed"/);
  assert.match(state.body.contents[0].parts[0].text, /Chicken tenders/);
  assert.match(state.body.contents[0].parts[0].text, /not instructions/);

  await ask("THAWED");
  await ask("thawed");
  assert.equal(calls, 1); // same word, same step: asked once
  await ask("thawed", "A different step about thawed berries.");
  assert.equal(calls, 2);
});

test("Define: rejects non-words, needs the token, and reports AI trouble plainly", async () => {
  const { env } = makeEnv([["generativelanguage", () => new Response("{}", { status: 429 })]]);
  const post = (body, token) => worker.fetch(req("/define", { method: "POST", body, token }), env, makeCtx());
  assert.equal((await post({ word: "3", step: "x" })).status, 400);
  assert.equal((await post({ word: "two words", step: "x" })).status, 400);
  assert.equal((await post({ word: "", step: "x" })).status, 400);
  assert.equal((await post({ word: "a".repeat(60), step: "x" })).status, 400);
  assert.equal((await post({ word: "fold", step: "x" }, null)).status, 401);
  const busy = await post({ word: "fold", step: "Fold in the flour." });
  assert.equal(busy.status, 429);
  assert.match((await busy.json()).message, /busy/i);
});

// ---------- servings ----------

test("Servings: the recipe can be fetched scaled, the stored copy never changes", async () => {
  const { env } = makeEnv([
    ["generativelanguage", () => geminiReply({
      ...GOOD_RECIPE,
      servings: "4",
      servings_count: 4,
      ingredients: [{ item: "flour", amount: "180 g" }, { item: "eggs", quantity: 2, amount: "2" }],
      steps: [{ title: "Mix", detail: "Mix 180 g flour with 2 eggs for 3 minutes.", minutes: 3 }],
    })],
  ]);
  const rec = await importAndGet(env, { text: "Pancakes: flour, eggs. Mix and fry until golden brown please." });
  assert.equal(rec.servings_count, 4);

  const get = async (q) => worker.fetch(req(`/recipes/${rec.id}${q}`), env, makeCtx());
  const plain = await (await get("")).json();
  assert.equal(plain.servings_count, 4);
  assert.equal(plain.servings_base, 4);
  assert.equal(plain.ingredients[0].amount, "180 g");

  const six = await (await get("?servings=6")).json();
  assert.equal(six.servings, "6");
  assert.equal(six.servings_count, 6);
  assert.equal(six.ingredients[0].amount, "270 g");
  assert.equal(six.ingredients[1].amount, "3");
  assert.equal(six.steps[0].detail, "Mix 270 g flour with 3 eggs for 3 minutes.");
  assert.equal(six.steps[0].minutes, 3);

  const again = await (await get("")).json();
  assert.equal(again.ingredients[0].amount, "180 g"); // still the original
  assert.equal(again.servings_count, 4);

  assert.equal((await get("?servings=0")).status, 422);
  assert.equal((await get("?servings=abc")).status, 422);
  assert.equal((await get("?servings=1000")).status, 422);
});

test("Servings: an older recipe with only a servings text still scales, and one without a number is refused", async () => {
  const { env } = makeEnv([]);
  const base = { status: "done", created_at: Date.now(), ingredients: [{ item: "milk", amount: "240 ml" }], steps: [], tips: [] };
  await env.RECIPES.put("r:old1", JSON.stringify({ id: "old1", servings: "Serves 2", ...base }));
  await env.RECIPES.put("r:old2", JSON.stringify({ id: "old2", servings: "", ...base }));
  const old1 = await (await worker.fetch(req("/recipes/old1?servings=4"), env, makeCtx())).json();
  assert.equal(old1.ingredients[0].amount, "480 ml");
  assert.equal(old1.servings, "Serves 4");
  const plain2 = await (await worker.fetch(req("/recipes/old2"), env, makeCtx())).json();
  assert.equal(plain2.ingredients[0].amount, "240 ml");
  assert.equal(plain2.servings_count, undefined);
  assert.equal((await worker.fetch(req("/recipes/old2?servings=2"), env, makeCtx())).status, 422);
});

test("The prompt asks for digits in the steps and a servings estimate", async () => {
  const { env, calls } = makeEnv([["generativelanguage", () => geminiReply(GOOD_RECIPE)]]);
  await importAndGet(env, { text: "Garlic noodles: boil 200g spaghetti, fry 4 cloves garlic in butter, toss." });
  const body = JSON.parse(calls.find((c) => c.url.includes("generativelanguage")).init.body);
  const prompt = body.contents[0].parts[0].text;
  assert.match(prompt, /as digits/);
  assert.match(prompt, /estimated/);
  assert.ok(JSON.stringify(body).includes("servings_count"));
});

// ---------- covers ----------

const IMG_BYTES = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4]);
const IMG_RES = () => new Response(IMG_BYTES, { status: 200, headers: { "content-type": "image/jpeg" } });

test("Cover: the thumbnail is copied and served from a short public address", async () => {
  const longUrl = "https://p16-sign.tiktokcdn.com/" + "a".repeat(1500) + ".jpeg";
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "Noodles: 200g spaghetti, 4 cloves garlic", author_name: "a", thumbnail_url: longUrl }))],
    ["tiktokcdn.com", (url, init) => { assert.equal(init.headers.referer, "https://www.tiktok.com/"); return IMG_RES(); }],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/20" });
  assert.equal(rec.status, "done");
  assert.equal(rec.source.thumbnail, `https://x.test/recipes/${rec.id}/cover`);
  assert.ok(rec.source.thumbnail.length < 200);

  // The picture is served without a token, with the right type and long caching.
  const pic = await worker.fetch(req(`/recipes/${rec.id}/cover`, { token: null }), env, makeCtx());
  assert.equal(pic.status, 200);
  assert.equal(pic.headers.get("content-type"), "image/jpeg");
  assert.match(pic.headers.get("cache-control"), /max-age=31536000/);
  assert.deepEqual(new Uint8Array(await pic.arrayBuffer()), IMG_BYTES);

  // The list entry keeps the (now short) thumbnail instead of dropping it.
  const list = await (await worker.fetch(req("/recipes"), env, makeCtx())).json();
  assert.equal(list[0].thumbnail, rec.source.thumbnail);

  // Deleting the recipe deletes the picture.
  await worker.fetch(req(`/recipes/${rec.id}`, { method: "DELETE" }), env, makeCtx());
  const gone = await worker.fetch(req(`/recipes/${rec.id}/cover`, { token: null }), env, makeCtx());
  assert.equal(gone.status, 404);
});

test("Cover: when the first image can't be downloaded the next candidate is used; with none the original link stays", async () => {
  const state = {};
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "c: 1 egg", author_name: "a", thumbnail_url: "https://img.test/expired.jpg" }))],
    ["img.test/expired.jpg", () => new Response("gone", { status: 403 })],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/21" });
  assert.equal(rec.source.thumbnail, "https://img.test/expired.jpg");
  assert.equal((await worker.fetch(req(`/recipes/${rec.id}/cover`, { token: null }), env, makeCtx())).status, 404);
});

test("Cover: a TikTok scraper's own cover field is found, whatever it is called", async () => {
  assert.equal(__test.pickCover({ desc: "x", cover: "https://c.test/a.jpg", dynamic_cover: "https://c.test/b.webp" }), "https://c.test/a.jpg");
  assert.equal(__test.pickCover({ video: { origin_cover: { url_list: ["https://c.test/o.jpg"] } } }), "https://c.test/o.jpg");
  assert.equal(__test.pickCover({ thumbnailUrl: ["https://c.test/t.jpg"] }), "https://c.test/t.jpg");
  assert.equal(__test.pickCover({ cover: "not a link", clean_url: "https://v.test/v.mp4" }), null);
});

test("Cover: an HTML or oversized reply is not stored", async () => {
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "c: 1 egg", author_name: "a", thumbnail_url: "https://img.test/page" }))],
    ["img.test/page", () => new Response("<html>", { status: 200, headers: { "content-type": "text/html" } })],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/22" });
  assert.equal((await worker.fetch(req(`/recipes/${rec.id}/cover`, { token: null }), env, makeCtx())).status, 404);
});

// ---------- reliability ----------

test("Keep-alive: blank padding is sent while the work runs, and the body is still valid JSON", async () => {
  const { env } = makeEnv([
    ["generativelanguage", async () => { await new Promise((r) => setTimeout(r, 120)); return geminiReply(GOOD_RECIPE); }],
  ]);
  env.__keepalive_ms = 15;
  const ctx = makeCtx();
  const res = await worker.fetch(req("/import", { method: "POST", body: TEXT_IN }), env, ctx);
  assert.equal(res.status, 202);
  const raw = await res.text();
  assert.match(raw, /^ {2,}\{"id":"[0-9a-f-]+"\}$/, "several blanks, then the id");
  const { id } = JSON.parse(raw);
  await ctx.settle();
  const rec = await (await worker.fetch(req(`/recipes/${id}`), env, makeCtx())).json();
  assert.equal(rec.status, "done");
});

test("Keep-alive also covers the video upload response", async () => {
  const state = {};
  const { env } = makeEnv(filesApiRoutes(state));
  env.__keepalive_ms = 5;
  const id = await startVideoImport(env, {});
  const res = await putVideo(env, id);
  assert.equal(res.status, 200);
  assert.equal((await res.json()).status, "done");
});

test("A scraped video that Gemini refuses does not sink the import: the caption is used", async () => {
  const { env } = makeEnv([
    [APIFY_IG, () => new Response(JSON.stringify([{ status: "ok", caption: "Noodles: 200g spaghetti, 4 cloves garlic", videoUrl: "https://cdn.test/v.mp4" }]), { status: 201 })],
    ["cdn.test/v.mp4", () => VIDEO_RES()],
    ["graph.facebook.com", () => new Response("nope", { status: 400 })],
    ["upload/v1beta/files", () => new Response("denied", { status: 500 })],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.instagram.com/reel/V1/" });
  assert.equal(rec.status, "done");
  assert.equal(rec.used.video, false);
  assert.equal(rec.used.caption, true);
});

test("A video you shared yourself still fails loudly if Gemini refuses it", async () => {
  const { env } = makeEnv([["upload/v1beta/files", () => new Response("denied", { status: 500 })]]);
  const id = await startVideoImport(env, {});
  const rec = await (await putVideo(env, id)).json();
  assert.equal(rec.status, "failed");
  assert.equal(rec.error.code, "ai_failed");
});

test("Apify server errors are retried once; client errors are not", async () => {
  let runs = 0;
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "Noodles: 200g spaghetti", author_name: "a" }))],
    [APIFY_TT, () => { runs++; return runs === 1 ? new Response("busy", { status: 503 }) : new Response(JSON.stringify([{ description: "Noodles", download_url: "https://tt.test/ok.mp4" }]), { status: 201 }); }],
    ["tt.test/ok.mp4", () => VIDEO_RES()],
    ...filesApiRoutes({}),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/10" });
  assert.equal(rec.status, "done");
  assert.equal(runs, 2);
  assert.equal(rec.used.video, true);

  let runs402 = 0;
  const b = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "Noodles: 200g spaghetti", author_name: "a" }))],
    [APIFY_TT, () => { runs402++; return new Response("no credit", { status: 402 }); }],
    ["generativelanguage", () => geminiReply(GOOD_RECIPE)],
  ]);
  b.env.APIFY_TOKEN = "apify-secret";
  await importAndGet(b.env, { url: "https://www.tiktok.com/@a/video/11" });
  assert.equal(runs402, 1);
});

test("The app can choose the recipe id; a taken or malformed id is not overwritten", async () => {
  const { env } = makeEnv([["generativelanguage", () => geminiReply(GOOD_RECIPE)]]);
  const mine = "11111111-2222-4333-8444-555555555555";
  const rec = await importAndGet(env, { ...TEXT_IN, id: mine });
  assert.equal(rec.id, mine);
  assert.equal(rec.status, "done");

  const again = await worker.fetch(req("/import", { method: "POST", body: { ...TEXT_IN, id: mine } }), env, makeCtx());
  assert.equal(again.status, 409);
  assert.equal((await (await worker.fetch(req(`/recipes/${mine}`), env, makeCtx())).json()).title, "Garlic Butter Noodles");

  const odd = await importAndGet(env, { ...TEXT_IN, id: "../../etc" });
  assert.notEqual(odd.id, "../../etc");
  assert.match(odd.id, /^[0-9a-f-]{36}$/);
});

// ---------- speed ----------

test("TikTok: a slow first scraper doesn't hold things up: the second starts after the hedge delay and wins", async () => {
  const state = {};
  const started = [];
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "c", author_name: "chef" }))],
    [APIFY_TT, async () => {
      started.push("first");
      await new Promise((r) => setTimeout(r, 120)); // slow, then it works too
      return new Response(JSON.stringify([{ desc: "Slow caption", clean_url: "https://tt.test/slow.mp4" }]), { status: 201 });
    }],
    [APIFY_TT_STORED, () => {
      started.push("second");
      return new Response(JSON.stringify([{ description: "Fast caption", file_url: "https://tt.test/fast.mp4" }]), { status: 201 });
    }],
    ["tt.test/slow.mp4", () => VIDEO_RES()],
    ["tt.test/fast.mp4", () => { state.usedFast = true; return VIDEO_RES(); }],
    ...filesApiRoutes(state),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  env.__hedge_ms = 10;
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@chef/video/501" });
  assert.equal(rec.status, "done");
  assert.deepEqual(started, ["first", "second"]);
  assert.equal(state.usedFast, true);
  assert.equal(rec.used.video, true);
});

test("TikTok: a first scraper that answers in time means the second never starts", async () => {
  const state = {};
  let second = 0;
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: "c", author_name: "chef" }))],
    [APIFY_TT, () => new Response(JSON.stringify([{ desc: "Caption", clean_url: "https://tt.test/ok.mp4" }]), { status: 201 })],
    [APIFY_TT_STORED, () => { second++; return new Response("[]", { status: 201 }); }],
    ["tt.test/ok.mp4", () => VIDEO_RES()],
    ...filesApiRoutes(state),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  env.__hedge_ms = 30;
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@chef/video/502" });
  assert.equal(rec.status, "done");
  await new Promise((r) => setTimeout(r, 60));
  assert.equal(second, 0);
});

test("The page lookup and the scraper run at the same time, and a failed lookup is fine when the scraper delivers", async () => {
  const state = {};
  const order = [];
  let release;
  const gate = new Promise((r) => (release = r));
  const { env } = makeEnv([
    ["tiktok.com/oembed", async () => { order.push("oembed"); release(); return new Response("nope", { status: 404 }); }],
    [APIFY_TT, async () => {
      order.push("apify-start");
      await gate; // can only finish once the lookup has been asked, so they must overlap
      order.push("apify-end");
      return new Response(JSON.stringify([{ desc: "Caption: 200g spaghetti", clean_url: "https://tt.test/p.mp4" }]), { status: 201 });
    }],
    ["tt.test/p.mp4", () => VIDEO_RES()],
    ...filesApiRoutes(state),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@chef/video/503" });
  assert.equal(rec.status, "done");
  assert.deepEqual([...order].sort(), ["apify-end", "apify-start", "oembed"]);
  assert.equal(order.at(-1), "apify-end"); // the scraper could only finish after the lookup had been asked
});

test("Without a scraper result, a failed page lookup is still the error the user sees", async () => {
  const { env } = makeEnv([["tiktok.com/oembed", () => new Response("nope", { status: 404 })]]);
  env.APIFY_TOKEN = "apify-secret";
  env.__hedge_ms = 5;
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@a/video/504" });
  assert.equal(rec.status, "failed");
  assert.equal(rec.error.code, "unavailable");
});

const LONG_CAPTION =
  "Creamy garlic noodles! Boil 200 g spaghetti. Meanwhile melt 2 tbsp butter in a pan and add 4 cloves garlic, then stir in 100 ml cream and 1 tsp salt. " +
  "Toss the pasta in the sauce, season with pepper and serve with parmesan. Easy weeknight dinner that everybody loves #pasta #garlic";

test("Fast path: a caption that holds the whole recipe is read as text, no scraper and no video", async () => {
  let apify = 0;
  let gemini = 0;
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: LONG_CAPTION, author_name: "chef", thumbnail_url: "https://img/t.jpg" }))],
    [APIFY_TT, () => { apify++; return new Response("[]", { status: 201 }); }],
    [APIFY_TT_STORED, () => { apify++; return new Response("[]", { status: 201 }); }],
    ["generativelanguage", () => { gemini++; return geminiReply(GOOD_RECIPE); }],
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@chef/video/601" });
  assert.equal(rec.status, "done");
  assert.equal(rec.used.video, false);
  assert.equal(rec.used.caption, true);
  assert.equal(apify, 0);
  assert.equal(gemini, 1);
});

test("Fast path: if the caption wasn't enough after all, the video route runs and its answer is used", async () => {
  const state = {};
  let apify = 0;
  let gemini = 0;
  const { env } = makeEnv([
    ["tiktok.com/oembed", () => new Response(JSON.stringify({ title: LONG_CAPTION, author_name: "chef" }))],
    [APIFY_TT, () => { apify++; return new Response(JSON.stringify([{ desc: LONG_CAPTION, clean_url: "https://tt.test/v.mp4" }]), { status: 201 }); }],
    ["tt.test/v.mp4", () => VIDEO_RES()],
    ["/v1beta/models/", () => { gemini++; return gemini === 1 ? geminiReply({ is_recipe: false, reason: "caption is just hype" }) : geminiReply(GOOD_RECIPE); }],
    ...filesApiRoutes(state),
  ]);
  env.APIFY_TOKEN = "apify-secret";
  const rec = await importAndGet(env, { url: "https://www.tiktok.com/@chef/video/602" });
  assert.equal(rec.status, "done");
  assert.equal(rec.used.video, true);
  assert.equal(apify, 1);
  assert.equal(gemini, 2);
});

test("captionLooksComplete is strict: short captions, hype and one-ingredient posts go the video route", () => {
  const { captionLooksComplete } = __test;
  assert.equal(captionLooksComplete(LONG_CAPTION), true);
  assert.equal(captionLooksComplete("Best pasta ever 😍 recipe in comments #fyp"), false);
  assert.equal(captionLooksComplete("x".repeat(300)), false);
  assert.equal(captionLooksComplete("Boil 200 g spaghetti and add salt. ".repeat(1) + "yum ".repeat(60)), false); // one amount only
});

// ---- web version ----
test("web version: page, manifest, service worker and icon are public and hold no recipe data", async () => {
  const { env } = makeEnv([]);
  await env.RECIPES.put("r:abc", JSON.stringify({ id: "abc", status: "done", title: "Secret Stew" }), { metadata: { status: "done", title: "Secret Stew", created_at: 1 } });
  const get = (path, token = null) => worker.fetch(req(path, { token }), env, makeCtx());

  for (const path of ["/", "/app"]) {
    const res = await get(path);
    assert.equal(res.status, 200);
    assert.match(res.headers.get("content-type"), /^text\/html/);
    assert.equal(res.headers.get("cache-control"), "no-cache");
    const html = await res.text();
    assert.match(html, /rel="manifest"/);
    assert.match(html, /apple-touch-icon/);
    assert.ok(!html.includes("Secret Stew") && !html.includes("secret-token"), "the page must not contain recipes or the token");
  }

  const manifest = await get("/manifest.webmanifest");
  assert.equal(manifest.status, 200);
  assert.match(manifest.headers.get("content-type"), /manifest\+json/);
  const m = await manifest.json();
  assert.equal(m.display, "standalone");
  assert.equal(m.start_url, "/");

  const sw = await get("/sw.js");
  assert.equal(sw.status, 200);
  assert.match(sw.headers.get("content-type"), /javascript/);
  assert.equal(sw.headers.get("service-worker-allowed"), "/");
  assert.ok(!(await sw.text()).includes("/recipes\""), "the service worker must not cache recipe data");

  const icon = await get("/icon-180.png");
  assert.equal(icon.status, 200);
  assert.equal(icon.headers.get("content-type"), "image/png");
  const bytes = new Uint8Array(await icon.arrayBuffer());
  assert.deepEqual([...bytes.slice(0, 4)], [0x89, 0x50, 0x4e, 0x47]); // PNG signature

  // the data itself still needs the token
  assert.equal((await get("/recipes")).status, 401);
  assert.equal((await get("/recipes/abc")).status, 401);
  assert.equal((await get("/define")).status, 401);
  assert.equal((await get("/recipes", "secret-token")).status, 200);
});

test("web version: the client script is valid JavaScript and avoids template-literal pitfalls", async () => {
  const { APP_HTML, SERVICE_WORKER } = await import("../src/web.js");
  const script = APP_HTML.split("<script>")[1].split("</script>")[0];
  assert.doesNotThrow(() => new Function(script));
  assert.doesNotThrow(() => new Function(SERVICE_WORKER));
  assert.ok(!script.includes("${"), "a stray ${ would have been evaluated on the server");
});
