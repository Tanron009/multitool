# Recipes tool: how it works

Share a recipe video from TikTok or Instagram (or a recipe web page) and get a clean recipe: ingredients in metric, and every step in detail. Cook it hands-free in a step-by-step cook mode.

```
 Photos / TikTok / Instagram / Safari
        │  Share → "Save Recipe"
        ▼
 Share extension (Swift)                       Cloudflare Worker                     Gemini
   link/text ───── POST /import ─────────────►  reads caption / page  ───────────►  writes the recipe
   video ── shrink ─ PUT /recipes/:id/video ──►  streams the video through ───────►  watches + listens
        ▲                                          │  converts cups → g/ml, °F → °C
        │ result                                   ▼
        └────────────────────────────────────  stored in KV  ◄──── Main app (SwiftUI) lists and cooks them
```

The extension talks to the backend itself. It does **not** open the main app and does **not** use an App Group. That is deliberate: Apple says extensions aren't supposed to open URLs, and SideStore re-signing with a free Apple ID renames app groups, which breaks the usual extension-to-app hand-off.

## What it reads

| You give it | What gets read |
|---|---|
| A **video** (+ optional caption or link) | The whole video: what is said, text on screen, what is shown, together with the caption |
| A TikTok link | The post caption (public oEmbed) |
| An Instagram link | Meta's tokenless oEmbed. Meta documents the embed `html`; whether the caption is inside it varies, so this may often find nothing |
| A web page | schema.org `Recipe` JSON-LD if present, otherwise the page text |
| Pasted text | The text itself |

**Instagram and TikTok only hand over the link when you share a post, never the video, and the caption often can't be read from the link either.** If a shared link gives no recipe, the share sheet asks you to paste the caption (copy it from the post) and reads that. **To read what's said in a video, give the app the video itself**: save it from TikTok/Instagram to your camera roll, then either share it from Photos to "Save Recipe", or tap **+** in the app and choose the video. You can add the caption or link next to it, and both are read together.

The app never invents amounts. If the creator doesn't say how much of something, the amount stays blank and the recipe lists it under "Not stated in the source".

## Sweet / savory filter

The top of the recipe list has an **All / Savory / Sweet** switch with a count on each. It opens on **All**, and tapping Savory or Sweet filters the list. The choice isn't remembered between launches.

Gemini labels each recipe when it is imported: desserts, sweet baking, sweet breakfasts like pancakes and sweet drinks count as **sweet**, everything else as **savory**. For a mix it picks the dominant side. The label shows as a badge on the card and a chip on the recipe. The model can get borderline dishes wrong, and there is no way to change the label in the app yet.

Recipes saved before this feature have no label, so they only appear under **All**. Recipes still importing appear under every filter; failed imports only under All.

## Metric conversion

Amounts are converted automatically, and the original is shown small underneath ("was 1½ cups"):

- **Cups** become **grams** for dry ingredients (flour 120 g/cup, sugar 200 g, butter 225 g, and so on) and **ml** for liquids (240 ml/cup). Unknown ingredients fall back to ml.
- **Sticks of butter, oz, lb, fl oz, pints, quarts, gallons** become g, kg, ml or l.
- **Cook mode is easy to read.** The server splits each step into short lines and turns "Add 3 tbsp mayo, 1 tsp salt, ..." into a real list (`blocks` on every step; the original `detail` text is kept). Amounts stand out in colour. **Press and hold any word** to see what it means in that step: the app calls `POST /define` and Gemini answers in a sentence or two (cached per word and step).
- **Servings** can be changed in the app with − / +. The server rescales every amount (ingredient list, amounts written inside the steps, tips) from the saved text, so `GET /recipes/:id?servings=6` returns the recipe for 6 and the saved copy never changes. Times, temperatures and sizes never scale, counted things round to halves, and "1 egg" stays singular. If the post doesn't say how many it serves, Gemini estimates and the app says so.
- **Everything is written in English**, whatever language the video, caption or page uses, and **°F never reaches the app**: temperatures in steps, tips and notes are written in °C only (350°F → 180°C; if the post gives both, just the °C). Cups mentioned inside step text are converted too.
- If the creator already gave metric ("1 cup (125 g)"), that is used as stated.
- Tablespoons and teaspoons are left alone, as they are common in Europe too.

The gram weights per cup are standard baking-reference approximations, so treat them as "close enough to cook with".

## Using it

> The share-sheet entry (**Save Recipe**) is a separate piece of the app that cannot read the in-app Settings, so it needs your Worker address and token built into the app (see "Optional: share sheet" in the main README). Without that, add recipes from the **+** button inside the Recipes tool.

1. **With a video:** save it to Photos, open it, tap Share, pick **Save Recipe**, add the caption or link if you have it, and tap **Read the video**. **Keep the sheet open until the checkmark** (up to about a minute for a long video).
2. **With a link only:** in TikTok or Instagram tap Share → **Save Recipe**. **Keep the sheet open until the checkmark** (usually under a minute), same as with a video.
3. Open the Recipes app. Tap a recipe, tick off ingredients as you go, or tap **Start cooking** for the full-screen step-by-step mode (the screen stays awake).

If "Save Recipe" isn't in the share sheet, scroll the app row, tap **More**, and enable it.

## Reading Instagram and TikTok links with no pasting (Apify)

A shared link carries no caption and no video, and a plain server can't read either from it. So the backend can ask an Apify scraper: you send the link, it returns the caption and a video URL. The backend downloads that video right away (Instagram's video links expire), sends it to Gemini the same way as a video shared from Photos, and the recipe comes from the caption and what is said in the video.

Set it up once (free Apify account; the Free plan lists $5 of credit a month with no card, check Apify's pricing page for the current terms):

```bash
cd backend
npx wrangler secret put APIFY_TOKEN      # Apify console > Settings > Integrations > API token
npx wrangler deploy
```

- **Instagram** uses `neverempty~instagram-post-details-scraper` (listed at $1.65 per 1,000 posts on the Free plan). **TikTok** uses `unseenuser~tiktok-no-watermark-url-extractor` (listed at $0.004 per result), with `dltik~tiktok-video-downloader` ($0.005 per video, $0.025 when it stores the MP4) as the backup if the first link can't be downloaded or finds nothing. Prices are from the actors' pages and can change.
- To use a different scraper, set `APIFY_INSTAGRAM_ACTOR` / `APIFY_TIKTOK_ACTOR` under `[vars]` in `wrangler.toml` (use the `owner~name` form). A replacement must accept `urls` and return `caption` + `videoUrl` (Instagram) or `description` + `download_url` / `file_url` (TikTok).
- TikTok first asks for the cheap raw link; if that can't be downloaded it asks again for the stored copy.
- Without `APIFY_TOKEN` nothing changes: only the caption is read, and the app asks you to paste the caption if no recipe is found.
- If the scraper fails, the import falls back to the caption, and a "no recipe" error says why the video was missing.
- The scraper step has a time budget (about 110 s in total) and server errors are retried once. If Gemini refuses a video the scraper found, the caption is used instead.
- While the import runs, the backend writes a blank space every 15 s on the open connection, so the phone's "no data for N seconds" timeout can't fire on a slow scraper.
- **Not verified:** none of this has run against the real Apify actors. They are small community projects, so one can break or disappear. Instagram's terms don't allow automated scraping; this is for your own use, one link at a time.

## Limits and costs

- **Videos:** up to 6 minutes. The app shrinks them to 540p first (Gemini samples about one frame per second anyway). The backend refuses anything over 80 MB.
- **Gemini usage costs money or free-tier quota.** Reading a video uses far more of it than reading a caption.
- **Why the sheet must stay open:** the Worker keeps the request open while Gemini works, because background work on Workers is cancelled about 30 seconds after the client disconnects (seen for real in the logs). If you close it early, the import can stay stuck on "processing" until it is shown as timed out after 10 minutes.
- **Free Workers plan:** only 10 ms of CPU per request. That's why the video is streamed straight through to Gemini instead of being re-encoded in the Worker.
- Silent videos with no spoken or written amounts give a recipe with blank amounts. That's by design.
- TikTok thumbnails are signed URLs and expire, so old list rows fall back to a colored gradient.
- The app token is a bearer token for your own Worker, so keep it private. Recipes live in your own KV store behind that one token. There are no accounts.
- Using TikTok's and Instagram's embed endpoints, and videos you saved yourself, is subject to their terms. This is for your own use, one post at a time.

## Web version

The backend also serves the app as a website at its own address (`https://<your worker host>/`). It looks and works like the iPhone app: list with search and All / Savory / Sweet, recipe page with the servings stepper and tick-off ingredients, cook mode with timers and press-and-hold word meanings.

- The page holds no recipes. You type the app token once; the browser keeps it and loads recipes live from the same backend.
- On iPhone: open the address in Safari, Share -> Add to Home Screen. It then opens full screen like an app.
- To keep everything: the download button at the top right has **Keep a copy on this device** (recipes and covers open without internet) and **Download backup file (.json)** (every recipe as text).
- Read only: importing and deleting stay in the app.
- Offline, the servings stepper and word meanings need internet; everything else works from the saved copy.


Setup (deploying the Worker, adding your AI key) is in the [main README](../README.md).
