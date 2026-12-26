# PWA criteria

The marks **(rework)** and **[device]** are defined in `SKILL.md`. The phone steps are in the `build-app-ui` skill's `references/app-ui.md`, "Real-device pass".

## Choose a level first

Each level includes the ones before it. Stop at the lowest that meets the need: a service worker is a cache you must be able to invalidate on devices you cannot reach.

| Level | Gives | Needs |
| --- | --- | --- |
| 1. Installable | Icon, own window | Manifest, icons, `apple-touch-icon`. **No service worker** |
| 2. Offline page | A readable screen instead of the browser's error | Service worker with one cached page |
| 3. Offline reading | Chosen content without a network | Cached shell, IndexedDB, storage handling |
| 4. Offline writing | Changes made offline arrive later | An outbox, idempotent writes, a conflict rule |

Push notifications are separate: they need a service worker but no offline support.

## Outdated advice to ignore

- "Installing requires a service worker." Chrome's menu install has not since version 108 on Android and 112 on desktop. Whether the automatic prompt still wants one was not confirmed.
- "Aim for the Lighthouse PWA score." Lighthouse 12 removed the category. Use DevTools → Application → Manifest.
- "iOS needs a meta tag to open as an app." Since iOS 26, any site added to the home screen opens as a web app by default. Keep the manifest for older versions and for the name, icons and colours.
- "Ask with `beforeinstallprompt`." Safari and Firefox do not have it. On iOS, show "Share → Add to Home Screen", and hide it when `display-mode: standalone` matches.

## 1. Installable

- [ ] **The manifest is complete**
      `verify:` DevTools → Application → Manifest shows no errors · `pass:` `name`, `short_name`, `id`, `start_url`, `scope`, `display: standalone`, `background_color`, `theme_color`, and 192 and 512 px icons. Set `id` from the start, so `start_url` can change later without creating a second app
- [ ] **The manifest loads behind a login** (rework)
      `verify:` in a signed-in browser, open the Network panel and read the manifest's response · `pass:` 200 and JSON, not a redirect to a login page. Manifests are fetched without cookies unless the link has `crossorigin="use-credentials"`
- [ ] **There is a separate maskable icon**
      `verify:` DevTools → Manifest → "Show only the minimum safe area" · `pass:` the mark sits inside a centred circle whose radius is 40% of the width. Do not reuse one file as `any maskable`: the padding makes the normal icon look small
- [ ] **`apple-touch-icon` exists**
      `verify:` read the rendered `<head>` and open the file · `pass:` it loads, is 180×180 and has no transparency
- [ ] **Colours agree** (rework) [device]
      `verify:` compare the CSS background, `theme-color` (one per colour scheme), the manifest colours and the icons; then launch from the home screen · `pass:` same source or a comment linking them, and no unexpected colour on launch
- [ ] **The app works without browser controls** (rework)
      `verify:` in standalone mode, reach every screen and return, reload, and open an external link · `pass:` all possible from the app's own interface. The shell that replaces the browser's chrome (tab bar, history, scroll, the system's Back, external links) is in `app-shell.md`
- [ ] **Signing in works when installed** [device]
      `verify:` let the session expire, then open the installed app; repeat with third-party login · `pass:` the user returns to the app, signed in

## 2. Service worker and updates

The failure to prevent is silent: users keep running an old version, and nobody can tell. These criteria start at level 2, or at level 1 if the app has a worker for push. Three always apply, with or without a worker: "Private data does not outlive the session", "An open page survives a deploy" and "A new version can be picked up".

Two cache designs pass, and the criteria name both where they differ: one cache per build, or one cache kept to a list the server makes from the build it serves now (pages network first, the worker storing what the list names and dropping what it no longer does). Judge the second by the same intent, not as a Gap for having no build id in `sw.js`.

- [ ] **Each deploy changes the worker** (rework)
      `verify:` build twice from different commits and compare the registered URL or the bytes of `sw.js` · `pass:` they differ. A browser installs a new worker only if something changed. One app had a hand-written cache name `v2` that nobody ever changed, so no deploy reached its users' caches. Put the build id in the file, or in the URL (`/sw.js?v=<build>`). With the URL form, a page that is already open keeps asking for its old URL, so it needs its own version check. A cache kept to the server's list needs no change in the worker: the list changes with each deploy. Then build twice and compare what the list names instead
- [ ] **`sw.js` itself is not cached**
      `verify:` `curl -sSI <origin>/sw.js`, and read the `register()` call · `pass:` the response has `Cache-Control: no-cache`, and the call sets `updateViaCache: 'none'`
- [ ] **Old caches are deleted**
      `verify:` run one build, save some content if the app allows it, run a second build, and list Cache Storage in DevTools · `pass:` of the caches tied to a build, only the second build's remain. Content the user saved is in a cache with a separate name and is still there. `activate` deletes by the build caches' prefix, not everything on the origin. With one cache kept to a list, no file of the first build remains once a refresh against the second has completed
- [ ] **Each kind of request has a chosen strategy**
      `verify:` read the `fetch` handler, then compare Cache Storage with the table after using the app · `pass:` every row from the app's level or below is handled as written, and nothing from the "Never cached" row is stored

      | From level | Request | Strategy |
      | --- | --- | --- |
      | 2 | Page navigations | Network first, then the offline page |
      | 2 | API writes, login, redirects, 401/403, errors | Never cached |
      | 3 | Page navigations to the screens chosen for offline use | Network first, then the cached copy, then the offline page |
      | 3 | Build files with a hash in the name | Cache first |
      | 3 | Fixed-name files (icons, manifest, fonts) | Cache tied to the build id, or stale-while-revalidate. Plain cache-first keeps them forever (rework) |
      | 3 | Another origin's font stylesheet and files | Stylesheet stale-while-revalidate, files cache-first, in a cache no deploy deletes |
      | 3 | API reads | Network; cache only the data chosen for offline use |
      | 3 | Audio and video | Not in the shell cache. Range requests need their own handling |

      At level 2, the offline page carries its own styles, so that it needs no other cached file. An app that caches a row earlier than its level still follows that row

- [ ] **An HTML answer is never kept under an asset's name** (rework)
      `verify:` request `/assets/does-not-exist.js` through the worker, then list Cache Storage · `pass:` nothing is stored under that URL. An SPA fallback answers a missing file with `index.html` and 200; a cache-first handler then keeps the page as the stylesheet or script for good, and the app stays unstyled through every reload with no update offered. Keep an asset only when `res.ok && !res.redirected && res.type === "basic"` and its `content-type` is not `text/html`
- [ ] **A build's cache is complete before its worker takes over** (level 3)
      `verify:` install a new build online, go offline, close and reopen the app · `pass:` it opens with every screen, including chunks loaded on demand. With one cache per build, `activate` deletes the last build's files; `install` must first store the page and every built file (have the build write their list into `sw.js`), and fail if any answer is not kept. With one cache kept to a list, a refresh drops nothing until every listed file is stored, and while the build changes it fetches the kept pages again even when they are fresh: a kept page loads its own build's files, and offline it would open without them
- [ ] **A worker answers from its own build's cache, never from all of them** (rework) (level 3, one cache per build)
      `verify:` search `sw.js` for `caches.match(`; then install a second build and leave its worker waiting, and load a page under the first · `pass:` the page, and any other file whose name stays the same across builds, is looked up in the worker's own cache (`(await caches.open(NAME)).match(req)`); a hashed name may come from any cache, as its bytes cannot differ. `caches.match` searches every cache on the origin: while the next build's worker waits, its cache already holds its own `/`, and the old worker answered from its own only because Cache Storage happened to search older caches first. The other build's page loads files this worker does not hold, and offline it opens without them
- [ ] **Fonts from another origin are kept for launch and offline** (rework) (level 3)
      `verify:` read how `index.html` loads its web fonts and how the `fetch` handler treats their origins; then launch offline · `pass:` the app keeps its look offline, and a launch does not wait on the font host. A stylesheet that blocks the first paint, left to the network, made every launch wait on `fonts.googleapis.com`. Answer the stylesheet from a copy and fetch it again behind it, as its address names no version; keep the font files as they are, as theirs do. Load the stylesheet with `crossorigin`, or its answer is opaque and cannot be checked before it is kept. Keep them in a cache outside the build caches' prefix, so a deploy does not delete them

- [ ] **Private data does not outlive the session** (every level)
      `verify:` sign out, inspect Cache Storage, IndexedDB and localStorage in DevTools, then go offline and reopen · `pass:` no private content is stored or shown
- [ ] **An open page survives a deploy**
      `verify:` open the app, switch the server to a new build, then visit a screen that loads its code on demand · `pass:` it works or offers a reload. `skipWaiting()` puts a new worker in charge of pages loaded by the old version, so old pages can request files that no longer exist. Call it only when the user reloads: post a message to `registration.waiting`, wait for `controllerchange` (with a timeout), then reload. A failed dynamic import (Vite's `vite:preloadError`) should offer the same reload
- [ ] **A new version can be picked up, and is not forced** (rework)
      `verify:` leave the installed app open, switch to a new build, return to it · `pass:` it learns that the build changed (compare its own build id with the server's on `visibilitychange`), offers a reload, and does not interrupt playback or typing. Refreshing data alone is not an update: it put new data into old code, and new screens never appeared. Write the id into `index.html` as a `<meta>` tag and fetch `/` with `cache: "no-store"` and `redirect: "manual"`; treat any failure as "no new build". Do not compare asset names: a CSS-only change can leave the entry script's hash as it was, and Vite adds preload links to the running page. Find the tag first, then read its attributes, and test the parse against the tag exactly as the build writes it: a parse that misses turns the check off without a sign (rework) The bar the user sees, and the one Reload that must reach the new build when the launch page is answered from a copy, are in the `build-app-ui` skill's `references/app-ui.md` § Launch and updates.
- [ ] **The app can clear its caches, and separately its offline data** (rework) (from level 2)
      `verify:` find both actions in the app's own settings; run each online, then try each offline · `pass:` "clear caches" unregisters the worker, deletes every Cache Storage entry and reloads, losing nothing of the user's. "Clear offline data" (level 3+) syncs first, says what has not reached the server (counts, or that it could not count), asks, then deletes IndexedDB and the app's other storage and reloads. Both refuse while the server does not answer: without a cache the app cannot open, and without data it cannot fill itself again. A home-screen app shows no browser site settings, so without these a broken cache can only be fixed by deleting the app. Close the page's own database connection before `deleteDatabase`; when another tab blocks it, say so and keep waiting, since the delete is not withdrawn
- [ ] **There is a way out when the app does not open at all**
      `verify:` serve a worker that deletes its caches and unregisters itself to a browser holding the real one · `pass:` after a reload, no worker and no caches remain, and the steps are written down

## 3. Offline and storage

These criteria start at level 3 unless one says otherwise.

- [ ] **Losing the network while the app is open is visible** (every level)
      `verify:` open the app, go offline, then navigate and save something · `pass:` the app says what failed and offers a retry. `navigator.onLine === true` does not prove there is a connection; treat a failed request as the signal
- [ ] **Opening the app offline is honest** (from level 2) (rework)
      `verify:` go offline, then open the start page and a deep link of each kind · `pass:` the user learns that they are offline and what is available. Never send them to another page without saying so
- [ ] **Persistent storage is requested and the answer is used** (rework) [device]
      `verify:` read `navigator.storage.persisted()` in the installed app; then make `persist()` resolve to `false` and look at the download screen · `pass:` the first returns `true`, or the app says that saved items may be removed; after the forced refusal, it says so. WebKit decides partly by whether the app is on the home screen, so ask there, not at the first visit
- [ ] **The app survives losing all its storage** (every level)
      `verify:` clear the site data and reopen · `pass:` it recovers and downloads again. In Safari, script-writable storage is deleted after 7 days of browser use without interaction. WebKit does not expect this to affect home-screen apps, but that is not a guarantee. Nothing may exist only on the device without the user knowing
- [ ] **Every storage call can fail** (any level that stores something) (rework)
      `verify:` test a full quota, a blocked IndexedDB upgrade (an old tab open) and private browsing · `pass:` each ends in a message, not in endless waiting. Close the database on `versionchange`, reject on `blocked`, and do not cache the rejected promise
- [ ] **Saved state is read from the device** (rework)
      `verify:` delete a saved file in DevTools, then reopen the app · `pass:` it shows as not downloaded. The storage is asked, not a flag written earlier
- [ ] **A partial download is not saved as complete** (rework)
      `verify:` cut the connection halfway · `pass:` it resumes or fails; the size is checked
- [ ] **Downloads are managed by the user** (rework)
      `verify:` save several items, then save one more than any limit in the code · `pass:` sizes are shown, each can be deleted, and nothing the user saved is removed silently
- [ ] **Offline writes arrive once** (level 4)
      `verify:` write offline, reconnect, and drop the first response · `pass:` one record. Send on launch, on `online` and on `visibilitychange`: iOS has no Background Sync. The patterns that get there are in `offline-sync.md`

## Behind Cloudflare Access

When Cloudflare Access (or any SSO proxy) guards the whole origin, these apply on top of the criteria above.

- [ ] **Expiry is told apart from offline** (rework)
      `verify:` let the session expire, then sync · `pass:` the app says to sign in again and keeps working from the device. Fetch the API with `redirect: "manual"`; `type === "opaqueredirect"`, 401 or 403 is "signed out", a thrown fetch is "offline". A followed redirect returns the sign-in page with 200
- [ ] **The worker never stands in for the sign-in**
      `verify:` read the `fetch` handler · `pass:` it never intercepts `/cdn-cgi/*` or the API, and never keeps a redirected, 401/403 or opaque answer. Precaching fetches with `redirect: "manual"`, so a lapsed session fails the install instead of storing the sign-in page as `/`
- [ ] **The Worker checks the Access JWT on every request it receives**
      `verify:` read the Worker's entry and its routes; send a request without `Cf-Access-Jwt-Assertion` to a local build run outside development · `pass:` every path is refused without a valid token (signed RS256 by a key from `https://<team>/cdn-cgi/access/certs`, the team as issuer, the application's AUD, not expired), not only `/api/*`. Access stops strangers, but a new route, a mistaken policy or a preview URL reaches the Worker without it. Keep the keys cached so a stranger cannot make every request fetch them. Turn preview URLs off, as each is another hostname to cover
- [ ] **Calls between your Workers do not go through HTTP**
      `verify:` read `services` in the Wrangler config · `pass:` another Worker is called through a Service Binding RPC entrypoint. A binding call carries no Access JWT, so an HTTP route for it would either be refused or need to skip the check
- [ ] **The manifest loads with credentials**: the "Installable" criterion above, which Access makes certain to fail without `crossorigin="use-credentials"`

## 4. Push and badges, when needed

- [ ] **Permission is asked after a tap that explains it**
      `verify:` open the app with permission not yet decided, and find every `requestPermission` call · `pass:` nothing is asked on load. On iOS this works only in a home-screen app (16.4+)
- [ ] **A notification opens the right screen** [device]
      `verify:` tap one with the app closed, and again with it open · `pass:` both reach the right screen, and the second reuses the open window
- [ ] **The app is complete without it**
      `verify:` deny permission, then separately expire the subscription on the server · `pass:` everything else works, and the app can subscribe again

## Next.js

- Use `app/manifest.ts` for the manifest, and `themeColor` in `export const viewport`.
- Next.js has an official PWA guide, but it does not include caching. It names Serwist as one option. A small hand-written worker is reasonable for level 2; from level 3, compare the two.

## Sources

- Install criteria — https://developer.mozilla.org/en-US/docs/Web/Progressive_web_apps/Guides/Making_PWAs_installable · https://developer.chrome.com/blog/update-install-criteria
- iOS 26 home screen — https://webkit.org/blog/17333/webkit-features-in-safari-26-0/
- Maskable icons — https://web.dev/articles/maskable-icon
- Worker lifecycle — https://web.dev/articles/service-worker-lifecycle
- WebKit storage and `persist()` — https://webkit.org/blog/14403/updates-to-storage-policy/
- The 7-day rule — https://webkit.org/blog/10218/full-third-party-cookie-blocking-and-more/
- Push on iOS — https://webkit.org/blog/13878/web-push-for-web-apps-on-ios-and-ipados/
- Next.js guide — https://nextjs.org/docs/app/guides/progressive-web-apps
- Access JWT validation — https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/authorization-cookie/validating-json/
- Vite `vite:preloadError` — https://vite.dev/guide/build#load-error-handling
