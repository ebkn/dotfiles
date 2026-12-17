# PWA criteria

**(rework)** marks something a real app shipped without and had to fix later.

## Choose a level first

Each level includes the ones before it. Stop at the lowest that meets the need: a service worker is a cache you must be able to invalidate on devices you cannot reach.

| Level | Gives | Needs |
| --- | --- | --- |
| 1. Installable | Icon, own window | Manifest, icons, iOS tags. **No service worker** |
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
- [ ] **`apple-touch-icon` exists**: 180×180 and opaque
- [ ] **Colours agree** (rework)
      `verify:` compare the CSS background, `theme-color` (one per colour scheme), the manifest colours and the icons · `pass:` same source or a comment linking them, and no flash on launch
- [ ] **The app works without browser controls** (rework)
      `verify:` in standalone mode, reach every screen and return, reload, and open an external link · `pass:` all possible from the app's own interface
- [ ] **Signing in works when installed**
      `verify:` let the session expire, then open the installed app; repeat with third-party login · `pass:` the user returns to the app, signed in

## 2. Service worker and updates

The failure to prevent is silent: users keep running an old version, and nobody can tell.

- [ ] **Each deploy changes the worker** (rework)
      `verify:` deploy twice and compare the registered URL or the bytes of `sw.js` · `pass:` they differ. A browser installs a new worker only if something changed. One app had a hand-written cache name `v2` that nobody ever changed, so no deploy reached its users' caches. Put the build id in the URL (`/sw.js?v=<build>`) or in the file
- [ ] **`sw.js` itself is not cached**
      `verify:` `curl -sSI <origin>/sw.js` · `pass:` `Cache-Control: no-cache`, and registration uses `updateViaCache: 'none'`
- [ ] **Old caches are deleted** in `activate`, by name, and only this app's
- [ ] **Each kind of request has a chosen strategy**

      | Request | Strategy |
      | --- | --- |
      | Build files with a hash in the name | Cache first |
      | Fixed-name files (icons, manifest, fonts) | Cache tied to the build id, or stale-while-revalidate. Plain cache-first keeps them forever (rework) |
      | Page navigations | Network first, then the cached page, then the offline page |
      | API reads | Network; cache only what the offline level names |
      | API writes, login, redirects, 401/403, errors | Never cached |
      | Audio and video | Not in the shell cache. Range requests need their own handling |

- [ ] **Private data does not outlive the session**
      `verify:` sign out, go offline, reopen · `pass:` no private content
- [ ] **An open page survives a new worker**
      `verify:` open the app, deploy, then visit a screen that loads its code on demand · `pass:` it works or offers a reload. `skipWaiting()` puts a new worker in charge of pages loaded by the old version, so old pages can request files that no longer exist
- [ ] **A new version can be picked up, and is not forced** (rework)
      `verify:` leave the installed app open, deploy, return to it · `pass:` it learns that the build changed (check on `visibilitychange`), offers a reload, and does not interrupt playback or typing. Refreshing data alone is not an update: it put new data into old code, and new screens never appeared
- [ ] **There is a way out**
      `pass:` you know how to ship a worker that deletes its caches and unregisters itself, and have tried it once

## 3. Offline and storage

- [ ] **Offline is visible and honest** (rework)
      `verify:` go offline and open each kind of screen, deep links included · `pass:` the user learns that they are offline and what is available. Never send them to another page without saying so. `navigator.onLine === true` does not prove there is a connection; treat a failed request as the signal
- [ ] **Persistent storage is requested and the answer is used** (rework)
      `verify:` read `navigator.storage.persisted()` in the installed app · `pass:` a refusal changes what the app promises. WebKit decides partly by whether the app is on the home screen, so ask there, not at the first visit
- [ ] **The app survives losing all its storage**
      `verify:` clear the site data and reopen · `pass:` it recovers and downloads again. In Safari, script-writable storage is deleted after 7 days of browser use without interaction. WebKit does not expect this to affect home-screen apps, but that is not a guarantee. Nothing may exist only on the device without the user knowing
- [ ] **Every storage call can fail** (rework)
      `verify:` test a full quota, a blocked IndexedDB upgrade (an old tab open) and private browsing · `pass:` each ends in a message, not in endless waiting. Close the database on `versionchange`, reject on `blocked`, and do not cache the rejected promise
- [ ] **Saved state is read from the device** (rework)
      `pass:` whether a file is downloaded is asked of the storage, not of a flag written earlier
- [ ] **A partial download is not saved as complete** (rework)
      `verify:` cut the connection halfway · `pass:` it resumes or fails; the size is checked
- [ ] **Downloads are managed by the user**: size shown, deletable, and nothing they saved is removed silently (rework)
- [ ] **Offline writes arrive once** (level 4)
      `verify:` write offline, reconnect, and drop the first response · `pass:` one record. Send on launch, on `online` and on `visibilitychange`: iOS has no Background Sync

## 4. Push and badges, when needed

- [ ] **Permission is asked after a tap that explains it**, never on load. On iOS this works only in a home-screen app (16.4+)
- [ ] **A notification opens the right screen**, and reuses a window that is already open
- [ ] **The app is complete without it**: no permission, no badge support, an expired subscription

## Next.js

- Use `app/manifest.ts` for the manifest, and `export const viewport` for `viewportFit: "cover"` and `themeColor`.
- Next.js has an official PWA guide, but it does not include caching. It names Serwist as one option. A small hand-written worker is reasonable for level 2; from level 3, compare the two.
- Deleting `loading.tsx` to avoid a flash also affects link prefetching for dynamic pages. Delay the indicator instead.

## Sources

- Install criteria — https://developer.mozilla.org/en-US/docs/Web/Progressive_web_apps/Guides/Making_PWAs_installable · https://developer.chrome.com/blog/update-install-criteria
- iOS 26 home screen — https://webkit.org/blog/17333/webkit-features-in-safari-26-0/
- Maskable icons — https://web.dev/articles/maskable-icon
- Worker lifecycle — https://web.dev/articles/service-worker-lifecycle
- WebKit storage and `persist()` — https://webkit.org/blog/14403/updates-to-storage-policy/
- The 7-day rule — https://webkit.org/blog/10218/full-third-party-cookie-blocking-and-more/
- Push on iOS — https://webkit.org/blog/13878/web-push-for-web-apps-on-ios-and-ipados/
- Next.js guide — https://nextjs.org/docs/app/guides/progressive-web-apps
