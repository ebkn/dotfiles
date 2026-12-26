---
name: build-app-ui
description: Criteria for a rich phone-first web UI, installed or not — navigation, gestures, press feedback, loading, empty and error states, safe areas, motion and page transitions, cached revisits, the launch (first frame, a kept first screen as placeholders) and the update prompt, undo. Use when planning or building a phone-first app UI, when adding a swipe, drag, segmented switch, page transition or sheet, or when asked why an app "feels like a web page" — "アプリっぽいUIにしたい", "ネイティブアプリのような操作感", "UI/UXを改善したい", "make it feel native", "/build-app-ui". Settles the costly decisions before the first screen, then gives each criterion a check and a pass condition. Also audits an existing app against the same criteria. Not for install, service workers, offline support or the installed app's shell — bottom tab bar, fixed screen, history and scroll between tabs, the system's swipe back (build-pwa); visual identity (frontend-design), a pre-launch sweep (check-production-readiness) or marketing pages.
---

Build a web app that holds up as an app on a phone: installed, opened from the home screen, used with a thumb, on a bad network, across deploys.

The criteria live in `references/app-ui.md`. Read it in full before designing. When the app should also install, have a native shell (a bottom tab bar, tabs with their own history and scroll, no rubber-banding), work offline or send push, use the `build-pwa` skill alongside this one.

They come from two sources: platform documentation, and what two real phone-first apps had to rebuild after their first version. Three marks are used:

- **(rework)**: at least one of those apps shipped without it and paid for it later.
- **[device]**: only a real phone can settle it, for at least part of the check.
- **[judgement]**: the threshold comes from experience, not from a standard. Change it when the app gives a reason.

## 1. Settle these before the first screen

Each is cheap now and a rewrite later. Take the answer from the request and the code where they give one, choose the default where they do not, and write the result in the project's docs. Ask the user only about a choice that changes the product.

| Decision | Default | Why it cannot wait |
| --- | --- | --- |
| Who scrolls: the window, or a pane inside a fixed shell? | The window if there will be no page transitions. If they are planned, choose together with the transition method: a pane, or a method that captures the whole viewport | Transitions, scroll restoration, sticky bars and overscroll all depend on it. One app replaced its transition approach because a snapshot of a window-scrolled page showed the top of the list, not the part on screen |
| What must keep running across navigation (audio, an upload, a recording)? | Nothing | It has to live above the router. Moving it there later is structural |
| What must survive a full relaunch? | Position, filters and drafts, saved on the device | It decides where state is kept |
| What works offline, and how does a deploy reach an installed app? | Settle both with the `build-pwa` skill | Where state lives and which screens need an offline state follow from them |
| Which destructive actions exist, and is each undoable? | Undo for one item, confirmation for bulk or irreversible ones | Undo needs a delayed or reversible write on the server side |
| Does it make sound, and what happens with the iPhone's silent switch on? | Sound follows the switch; playing through it is a separate start the user picks | The page cannot detect silent mode, so a screen that depends on hearing needs a choice at its start, and the first sound must be unlocked by that tap (`references/app-ui.md`, "Device integration") |
| Light, dark, or both? | Both, from tokens | Colour is also copied into the manifest, `theme-color` and icons |
| Which devices count? | iOS home screen and Android Chrome, one real phone of the user's | The worst bugs do not appear in a desktop browser |

## 2. Build in this order

1. **Shell**: viewport, safe areas, scroll container, colour tokens, focus ring, pressed state, reduced-motion rule.
2. **One complete screen**: including its loading, empty, error, offline and long-text states.
3. **Navigation** between two screens, with Back and scroll position correct, before adding any animation.
4. **PWA layer**, if wanted: by the `build-pwa` skill.
5. **Gestures and transitions last**, each on top of a control that already works by tapping.

Build a shared piece (row, sheet, toast, icon button) once and reuse it. A gesture copied into a second screen will drift.

## 3. Verify

Every criterion has a `verify:` and a `pass:`. Run what can be run locally. Reading CSS shows what was intended, not what a phone does.

- **In a browser**: phone-sized viewport, touch emulation, slow network, offline, reduced motion, keyboard only.
- **On a real phone, from the home screen**: every **[device]** criterion. No emulator shows the home-indicator swipe area, rubber-banding, the edge-swipe Back or the keyboard correctly. If you cannot do this, give the user the list in `references/app-ui.md` ("Real-device pass").

When a check cannot be run in full, for any reason, first judge the part that the code or a browser can show: a failure there is already a Gap. Report only what remains as **Cannot verify**, never as passed.

Safe-area spacing in particular was adjusted six times in one app, and reversed more than once, by reasoning instead of looking. After one change that does not settle it, stop and ask for a screenshot from the phone.

## Auditing an existing app

When asked to review and not to build, this skill is **read and report only**. Do not edit files, run git commands that write (`git add`, `commit`, `push`), open a PR, deploy, or create, change or delete data in a real environment. Some hosts run these without asking, so the absence of a prompt is not permission.

The only exception is app data: you may create, change or delete throwaway records in a local instance that the user started. File edits and git writes have no exception, including switching commits, and neither does building or starting the app. Hand a check that needs a second build, another commit, a code change, or a running app when none is running to the user, and report it by the rule at the end of "3. Verify".

Judge each criterion as OK, Gap, N/A or Cannot verify, with `path:line` or the command and its output. Order the gaps by what a user meets first: lost work, then actions that seem dead, then layout, then polish. Report the gaps and let the user choose.

## Limits

- **`check-production-readiness` owns the general web thresholds**: Core Web Vitals, contrast, focus, accessible names, `lang`, zoom, error states, cleared storage and return after sign-in. They are repeated here only as far as they are needed while building. If the two disagree, follow that skill and correct this one.
- The support facts were checked on 2026-12-17. Recheck any that a decision rests on; the live documentation wins over these files.
- The criteria prevent known failures. They do not make an app pleasant: that still takes someone using it on a phone for a few days and changing what annoys them. Plan for that pass.
- Skip what the app does not need. A two-screen internal tool does not need page transitions.
