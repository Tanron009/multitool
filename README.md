# Multitool

A small iPhone app with a few handy tools, built to be sideloaded with [SideStore](https://sidestore.io). No App Store, no accounts, and it runs on your own free Apple ID.

| Tool | What it does |
|---|---|
| **Recipes** | Share a TikTok, Instagram, web page or video and get a clean recipe: metric amounts, detailed steps, servings stepper, hands-free cook mode. Uses **your own Gemini API key**. |
| **Gallery cleaner** | Swipe through your photos and delete the ones you don't want. |
| **Torrents** | Download `.torrent` files and magnet links to the Files app (libtorrent). |
| **App Importer** | Import `.ipa` files and run them inside Multitool (a port of the idea behind [LiveContainer](https://github.com/LiveContainer/LiveContainer)). |
| **Videos** | A video player with a streaming-service look. Plays MP4, MOV, MKV and WebM (H.264, H.265, VP9, AV1 and MPEG-4 video) with subtitles, remembers where you stopped, and groups your files into categories and series. |
| **Browser** | A browser with its own interface, tabs and starred sites, and a built-in blocker for ad popups and redirects. Made for downloading torrents: it asks before it adds a torrent and shows its progress at the top. |

Everything is built from this repo by GitHub Actions, so you don't need a Mac.

## Get the app

You don't need to fork anything or have a Mac.

1. On this repo's **Releases** page, open the **latest-ipa** release and download `RecipeShare.ipa` (the file keeps the app's internal name).
2. Open it with **SideStore** on your iPhone.
3. Tools that need your own accounts (Recipes) ask for them inside the app. Tap the **gear icon at the top right of the Multitool page** and enter your values there (see the next section). Videos, Browser, Torrents and Gallery cleaner need no setup, and App Importer has its own (see below).

With a free Apple ID, SideStore has to refresh the app every 7 days. See SideStore's own docs for that.

**The published IPA is always blank.** It contains no Worker address, no token and no personal app ID, so nobody's private values are in it.

**Updating the app:** install the new IPA over the old one in SideStore. Don't delete the app first, because that removes your videos, watch progress and settings. Only the app's bundle ID decides whether it's "the same app", so keep it unchanged.

### Build it yourself (optional)

Only needed if you want to change the code or have your own copy of the build:

1. **Fork** this repo and open the **Actions** tab of your copy. Enable workflows if GitHub asks.
2. Run **Build blank unsigned IPA**. The first run takes the longest because it compiles the torrent engine and the video decoders; later runs reuse them from the cache. On a public repo, GitHub's standard Mac runners are free.
3. Download `RecipeShare.ipa` from your copy's **Releases** page.

Don't add secrets for the app to this workflow in a public repo: files from a public build can be downloaded by other people.

## Set up Recipes with your own AI key

Recipes are saved on a small **Cloudflare Worker that you deploy yourself** (free Cloudflare account). The AI that reads the recipes is **your own Gemini API key**. Nothing is shared with anyone else, and the key is never stored in the app or in this repo.

1. **Get a Gemini API key** from [Google AI Studio](https://aistudio.google.com/apikey).
2. **Make a Cloudflare API token.** In the Cloudflare dashboard go to *My Profile → API Tokens → Create Token* and give it **Workers Scripts: Edit**, **Workers KV Storage: Edit** and **Account Settings: Read** (the *Edit Cloudflare Workers* template already has all three). The app's setup screen has a link that opens this page with them filled in. You don't need your Account ID; the app looks it up.
3. In the app tap the **gear icon at the top right of the Multitool page** (where you pick a tool), then **Set up my Worker for me**. Paste the token and tap **Set up or update my Worker**. The app creates the Worker and its storage on your Cloudflare account, makes the access token itself and connects to it. No fork, no GitHub secrets and no computer needed.
4. Back in Settings, **AI key:** paste your Gemini key and tap *Save key*. The Worker asks Google whether the key works, then keeps it in your own Cloudflare storage.

To update the backend later (after you install a newer version of the app), open **Set up my Worker for me** again and tap the same button. It keeps your recipes, your access token and your saved key. *Make a new access token* is only for when you lost the old one.

If your Cloudflare account has never used Workers, open *Workers & Pages* in the Cloudflare dashboard once first so it has a `workers.dev` name.

<details>
<summary>Prefer GitHub Actions? Deploy from your own fork instead</summary>

1. Make the Cloudflare token as above and note your **Account ID** (shown on the dashboard).
2. In your own fork add three repository secrets (*Settings → Secrets and variables → Actions*): `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` and `APP_TOKEN` (any long random string; it's the password between your phone and your Worker).
3. Run the **Deploy backend** workflow with **first_time** ticked. It runs the tests, creates the storage, deploys the Worker and sets its token. The *Deploy* step's log prints your Worker address.
4. In the app's Settings, under **Your Worker**, paste the address and your `APP_TOKEN`, then *Save and check connection*.

Run **Deploy backend** again without `first_time` to update later.
</details>

**Costs:** Cloudflare's free plan and Gemini's free tier cover light personal use. Reading a whole video uses more of your Gemini quota than reading a caption. Check Google's and Cloudflare's current limits.

### Optional: share sheet ("Save Recipe")

The share-sheet entry runs as a separate process that can't see the in-app Settings, so it needs your Worker address and token **built into** the app (in the `Info.plist` of the app and of its share extension). The public build can't contain them, so for the share sheet use the local build below with `Config.local.xcconfig`. Your AI key is still added in the app, never built in.

More about what the Recipes tool reads, unit conversion and limits: [docs/recipes.md](docs/recipes.md).

## Build locally (needs a Mac)

```bash
brew install xcodegen cmake       # Xcode must be installed too
cd ios
./build-ipa.sh                    # -> ios/RecipeShare.ipa (unsigned)
```

The script also builds the video decoders (`scripts/build-ffmpeg.sh`: FFmpeg and dav1d). That step needs Meson, Ninja and pkg-config and installs them if they're missing.

Optional: copy `Config.local.example.xcconfig` to `Config.local.xcconfig` to bake in your Worker address and token (for the share sheet).

Backend tests: `cd backend && npm install && npm test`.

## Using Videos

Open **Videos** and add files from the Files app, or send them from **Torrents** (below). Everything is stored in the app's own Videos folder.

- **Library:** a category is a folder, and a series is a folder inside it. Long-press a series or an episode for its menu, which includes the cover options.
- **Playing:** the iPhone's own decoders are used where they can, and the app's built-in software decoders cover the rest (10-bit H.264, VP9, AV1, MPEG-4, and FLAC, Opus, Vorbis and DTS audio). Subtitles are supported.
- **Where you stopped:** the app saves your position per episode, and the banner on the first screen offers "Continue" for the one you were watching.
- **Covers:** the app uses a cover image from the file if there is one, otherwise it tries to find one online by title (AniList, TVMaze, iTunes), and you can set your own.
- **From Torrents:** a finished torrent has an **Add to Videos** button. Pick a category (or type a new one) for each folder with videos in it, then press **Move**. The files are moved, not copied, and the torrent is removed from the list.

## Using Browser

- **Tabs and address bar:** type a website or a search (DuckDuckGo or Google, your choice in the shield sheet). Web pages are drawn by Apple's WebKit; the interface around them is the app's own.
- **Blocker:** requests to known ad servers are blocked before they load, popups only open right after you tap a real link or button, and a redirect to another website only goes through right after you asked for something (a tap, or a page you opened yourself). Every block shows a message with an **Allow** button, and the shield button turns the blocker off for one site. If a page breaks, switch it off there.
- **Torrents:** a `.torrent` link or a `magnet:` link is never blocked. The app asks "Download this torrent?", and on yes a progress banner slides in from the top. Swipe it up to hide it; the torrent keeps downloading in **Torrents**. Other file downloads aren't supported in the browser.
- **Starred sites:** the star at the bottom saves the page. Starred sites show on the start page and in the grid button, and are kept across updates.

The blocker is a best effort, not a guarantee. It can miss ads from servers that aren't on the list, and the rules about popups and redirects are heuristics that can be wrong on some sites.

## Using App Importer

1. Open **App Importer → shield button** and import the signing certificate from SideStore, then run the signing test.
2. Import an `.ipa` and tap it to open. The app you launch replaces Multitool's screen; **close Multitool fully to get back to the menu**.

Known gaps: apps can't use their own keychain groups or app groups, app extensions don't run, and 32-bit or JIT-only apps are out. Only import apps you have the right to use. Encrypted App Store `.ipa` files can't run and are rejected.

## Repository layout

- `ios/` the iPhone app (SwiftUI, XcodeGen project in `project.yml`), `ios/ShareExtension`, `ios/Torrent`, `ios/Launcher`
- `ios/App/Videos/` the video player, `ios/Decoder/` the FFmpeg decoder wrapper, `ios/App/Browser/` the browser and its ad-server lists, `ios/App/BackendSetup/` the in-app Cloudflare Worker setup (build-ipa.sh copies `backend/src` into the app for it)
- `backend/` the Cloudflare Worker (plain JavaScript, tests in `backend/test`)
- `tools/` helper scripts (`build_blocklists.py` rebuilds the browser's ad-server lists, `personalize_ipa.py` adds private values to a blank IPA)
- `.github/workflows/` builds and deploys
- `docs/` extra notes

## License

[GNU AGPL-3.0](LICENSE). The App Importer includes code derived from [LiveContainer](https://github.com/LiveContainer/LiveContainer) (AGPL-3.0), so the whole app is released under the same license; see `ios/Launcher/NOTICE.md`. libtorrent and OpenSSL are downloaded and built by `ios/scripts/build-torrent-lib.sh` under their own licenses. FFmpeg (decoders only, LGPL) and dav1d (BSD 2-Clause) are downloaded and built by `ios/scripts/build-ffmpeg.sh` under their own licenses.

The Browser's ad-server lists in `ios/App/Browser/Blocklists` are the domain names from [EasyList](https://easylist.to) (ad-server lists, including the adult ones), which is dual licensed under the GPL v3 or later and Creative Commons Attribution-ShareAlike 3.0 or later. Credit: The EasyList authors (https://easylist.to/). `tools/build_blocklists.py` rebuilds them.

You are responsible for what you download and run with the torrent and importer tools.
