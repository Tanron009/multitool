# Multitool

A small iPhone app with a few handy tools, built to be sideloaded with [SideStore](https://sidestore.io). No App Store, no accounts, and it runs on your own free Apple ID.

| Tool | What it does |
|---|---|
| **Recipes** | Share a TikTok, Instagram, web page or video and get a clean recipe: metric amounts, detailed steps, servings stepper, hands-free cook mode. Uses **your own Gemini API key**. |
| **Gallery cleaner** | Swipe through your photos and delete the ones you don't want. |
| **Torrents** | Download `.torrent` files and magnet links to the Files app (libtorrent). |
| **App Importer** | Import `.ipa` files and run them inside Multitool (a port of the idea behind [LiveContainer](https://github.com/LiveContainer/LiveContainer)). |

Everything is built from this repo by GitHub Actions, so you don't need a Mac.

## Get the app

1. **Fork** this repo (or use it as a template) and open the **Actions** tab of your copy. Enable workflows if GitHub asks.
2. Run **Build unsigned IPA**. The first run takes about 15 minutes because it compiles the torrent engine; later runs are much faster.
3. When it's done, open the **Releases** page of your copy, download `RecipeShare.ipa` (the file keeps the app's internal name), and open it with **SideStore** on your iPhone.

With a free Apple ID, SideStore has to refresh the app every 7 days. See SideStore's own docs for that.

## Set up Recipes with your own AI key

Recipes are saved on a small **Cloudflare Worker that you deploy yourself** (free Cloudflare account). The AI that reads the recipes is **your own Gemini API key**. Nothing is shared with anyone else, and the key is never stored in the app or in this repo.

1. **Get a Gemini API key** from [Google AI Studio](https://aistudio.google.com/apikey).
2. **Make a Cloudflare API token.** In the Cloudflare dashboard go to *My Profile → API Tokens → Create Token*, start from the **Edit Cloudflare Workers** template, and make sure it also has **Workers KV Storage: Edit**. Copy the token and also your **Account ID** (shown on the dashboard).
3. **Add three repository secrets** in your fork (*Settings → Secrets and variables → Actions*):
   - `CLOUDFLARE_API_TOKEN`: the token from step 2
   - `CLOUDFLARE_ACCOUNT_ID`: your account ID
   - `APP_TOKEN`: any long random string you make up (letters and digits). It's the password between your phone and your Worker.
4. Run the **Deploy backend** workflow with **first_time** ticked. It runs the tests, creates the storage, deploys the Worker and sets its token. Open the run's *Deploy* step: the log prints your Worker address (`something.workers.dev`). If it complains about a `workers.dev` subdomain, register one in the Cloudflare dashboard under *Workers & Pages* and run it again.
5. In the app open **Recipes → gear icon (Settings)**:
   - **Your Worker:** paste the address and your `APP_TOKEN`, then *Save and check connection*.
   - **AI key:** paste your Gemini key and tap *Save key*. The Worker asks Google whether the key works, then keeps it in your own Cloudflare storage.

To update the backend later, run **Deploy backend** again without `first_time`. Your token and recipes are untouched.

**Costs:** Cloudflare's free plan and Gemini's free tier cover light personal use. Reading a whole video uses more of your Gemini quota than reading a caption. Check Google's and Cloudflare's current limits.

### Optional: share sheet ("Save Recipe")

The share-sheet entry runs as a separate process that can't see the in-app Settings, so it needs your Worker address and token **built into** the app. Add two more secrets (`BACKEND_HOST`: the address without `https://`, and `APP_TOKEN`: the same token) and run **Build unsigned IPA** again. Because that build contains your token, **the workflow will not publish it to a public Releases page**. Download it from the run's *Artifacts* instead, or make your fork private. Your AI key is still added in the app, never built in.

More about what the Recipes tool reads, unit conversion and limits: [docs/recipes.md](docs/recipes.md).

## Build locally (needs a Mac)

```bash
brew install xcodegen cmake       # Xcode must be installed too
cd ios
./build-ipa.sh                    # -> ios/RecipeShare.ipa (unsigned)
```

Optional: copy `Config.local.example.xcconfig` to `Config.local.xcconfig` to bake in your Worker address and token (for the share sheet).

Backend tests: `cd backend && npm install && npm test`.

## Using App Importer

1. Open **App Importer → shield button** and import the signing certificate from SideStore, then run the signing test.
2. Import an `.ipa` and tap it to open. The app you launch replaces Multitool's screen; **close Multitool fully to get back to the menu**.

Known gaps: apps can't use their own keychain groups or app groups, app extensions don't run, and 32-bit or JIT-only apps are out. Only import apps you have the right to use. Encrypted App Store `.ipa` files can't run and are rejected.

## Repository layout

- `ios/` the iPhone app (SwiftUI, XcodeGen project in `project.yml`), `ios/ShareExtension`, `ios/Torrent`, `ios/Launcher`
- `backend/` the Cloudflare Worker (plain JavaScript, tests in `backend/test`)
- `.github/workflows/` builds and deploys
- `docs/` extra notes

## License

[GNU AGPL-3.0](LICENSE). The App Importer includes code derived from [LiveContainer](https://github.com/LiveContainer/LiveContainer) (AGPL-3.0), so the whole app is released under the same license; see `ios/Launcher/NOTICE.md`. libtorrent and OpenSSL are downloaded and built by `ios/scripts/build-torrent-lib.sh` under their own licenses.

You are responsible for what you download and run with the torrent and importer tools.
