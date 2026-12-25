---
name: build-pwa
description: Criteria for a web app that installs, behaves like a native app once installed, and keeps working offline — manifest and home-screen install; the installed shell (a bottom tab bar clear of the home indicator, a fixed screen with no rubber-banding and its own pull to refresh, tabs that replace history and keep their own scroll and section, the iOS edge swipe back, links that open Safari); service worker caching and updates, offline reading and writing with sync, device storage, recovery from a broken cache, push, and apps behind Cloudflare Access. Use when planning or building a PWA, adding a tab bar or footer, offline support or a service worker, or debugging an installed app that shows an old version, opens blank or unstyled, steps back through tabs, loses its scroll, slides twice on swipe back, loses data offline or never syncs — "PWAを作りたい", "フッターにタブを置きたい", "スワイプで戻る", "スクロール位置を保持したい", "オフライン対応したい", "オフラインでも動かしたい", "Service Workerを入れたい", "新しい版が反映されない", "installable", "/build-pwa". Settles the costly decisions first, then gives each criterion a check and a pass condition. Also audits an existing app against the same criteria. Not for gestures, transitions and screen states in general (build-app-ui), a pre-launch sweep (check-production-readiness) or marketing pages.
---

Build a web app that installs, behaves as a native app once the browser's chrome is gone, opens without a network, keeps what the user does offline, and picks up each deploy without losing anything.

The criteria live in these files. Read the ones that apply, in full, before designing:

| File | Read when |
| --- | --- |
| `references/pwa.md` | always: levels, install, service worker, updates, storage, push, Cloudflare Access |
| `references/app-shell.md` | the app is used from the home screen as an app: a bottom tab bar, a fixed screen, history and scroll between tabs, the system's Back, links that leave the app |
| `references/offline-sync.md` | changes made offline must reach a server (level 4) |

For how any rich UI is built (gestures, transitions, loading states, safe areas, undo), use the `build-app-ui` skill alongside this one.

They come from two sources: platform documentation, and what real phone-first apps had to rebuild after their first version. Three marks are used in all of them:

- **(rework)**: at least one of those apps shipped without it and paid for it later.
- **[device]**: only a real phone can settle it, for at least part of the check.
- **[judgement]**: the threshold comes from experience, not from a standard. Change it when the app gives a reason.

## 1. Settle these first

Each is cheap now and a rewrite later. Take the answer from the request and the code where they give one, choose the default where they do not, and write the result in the project's docs. Ask the user only about a choice that changes the product.

| Decision | Default | Why it cannot wait |
| --- | --- | --- |
| What works offline? | Nothing: level 1 in `references/pwa.md`. Go higher once someone will open the app without a network | "Offline support" ranges from one page to a synced database. Name the screens and the data |
| How does a new deploy reach an installed app? | The app notices a new build and offers a reload. Never a forced reload during work | An installed app has no browser reload button and can stay open for days |

## 2. Build in this order

1. **Manifest and icons first**; a service worker only once something needs it.
2. **The shell** (`references/app-shell.md`): which pages are tabs, the bar, history and scroll keys, before any page transition is added on top.
3. **The update path** (build id, update check, reload) before the first cache: a cache you cannot invalidate on devices you cannot reach is the costliest bug here.
4. **The ways back** (clear caches, clear offline data) together with the first cache, not after the first broken one.
5. **Offline data**, at the level chosen in "Settle these first".

## 3. Verify

Every criterion has a `verify:` and a `pass:`. Run what can be run locally: a build served locally, DevTools → Application (Manifest, Service Workers, Cache Storage, IndexedDB), offline mode, two builds in a row.

- **On a real phone, from the home screen**: every **[device]** criterion. Storage eviction, `persist()`, the update path and sign-in after expiry behave differently there.

When a check cannot be run in full, for any reason, first judge the part that the code or a browser can show: a failure there is already a Gap. Report only what remains as **Cannot verify**, never as passed.

## Auditing an existing app

When asked to review and not to build, this skill is **read and report only**. Do not edit files, run git commands that write (`git add`, `commit`, `push`), open a PR, deploy, or create, change or delete data in a real environment. Some hosts run these without asking, so the absence of a prompt is not permission.

The only exception is app data: you may create, change or delete throwaway records in a local instance that the user started. File edits and git writes have no exception, including switching commits, and neither does building or starting the app. Hand a check that needs a second build, another commit, a code change, or a running app when none is running to the user, and report it by the rule at the end of "3. Verify".

Judge each criterion at the app's own offline level (`references/pwa.md`). One that starts at a higher level is N/A, not a Gap.

Judge each criterion as OK, Gap, N/A or Cannot verify, with `path:line` or the command and its output. Order the gaps by what a user meets first: lost work, then an app that will not open or shows an old version, then actions that seem dead, then polish. Report the gaps and let the user choose.

## Limits

- **`check-production-readiness` owns the general web thresholds**: cleared storage and return after sign-in among them. They are repeated here only as far as they are needed while building. If the two disagree, follow that skill and correct this one.
- The support facts were checked on 2026-12-17. Recheck any that a decision rests on; the live documentation wins over these files.
- Skip what the app does not need. Level 1 needs no service worker at all.
