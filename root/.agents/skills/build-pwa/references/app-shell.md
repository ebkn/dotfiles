# Installed-app shell

Opened from the home screen, the app has no browser chrome: no Back button, no reload, no tab strip, and on iOS the edge swipe is the only Back besides the app's own. The shell must then behave as a native app's does. These criteria come from one app that rebuilt its tab bar, history, scroll restoration and Back motion over a week of daily use on an iPhone.

The marks **(rework)**, **[device]** and **[judgement]** are defined in `SKILL.md`.

This file holds what the shell does: the bar, the fixed screen, history between tabs, scroll per tab, the system's Back and leaving the app. How any rich UI is built (gestures, transitions, loading, undo) is in the `build-app-ui` skill, which applies alongside it.

## Settle first

| Decision | Default | Why it cannot wait |
| --- | --- | --- |
| Which pages are tabs, and which are pushed over them? | Tabs: the top-level lists and settings. Everything opened from a tab is pushed | It decides which navigations add a history entry, which pages show the tab bar, which transition plays and how scroll positions are keyed |
| Does a tab have sections (segments), and how are they addressed? | Each section is a path of its own | A position to restore, a copy kept offline, a reload and a deep link each need a URL per section. A section held only in component state is lost by all four |

## Bottom tab bar

- [ ] **Tabs sit at the bottom, on the tab pages only** (rework)
      `verify:` open each tab, then a page pushed from each · `pass:` the bar shows on the tabs; a pushed page covers it and slides in without it. Tabs at the top of the screen were out of the thumb's reach and had to move
- [ ] **Bottom controls stay out of the home-indicator area** (rework) [device]
      `verify:` on a notched phone from the home screen, tap the lowest control ten times, then swipe home · `pass:` no tap is lost and the gap does not look like a mistake. The inset is the strip reserved for the system swipe, not the size of the visible bar. A bar whose background runs to the edge pads by `max(own padding, env(safe-area-inset-bottom))` (and left and right) and keeps its tabs at a fixed height inside it; a floating element starts with the whole inset. Do not subtract a constant: the inset differs between devices. Without `viewport-fit=cover` every inset is 0: one tab bar sat on the home indicator although its CSS looked right
- [ ] **`viewport-fit=cover` is followed at the top as well** (rework) [device]
      `verify:` look at the top of every screen once the bottom inset works · `pass:` the sticky header pads by `env(safe-area-inset-top)`, and so does any bar fixed at the top. The same setting that makes the bottom inset real lets the page run under the status bar
- [ ] **The page's end and every floating element clear the bar, by derived sizes** (rework)
      `verify:` scroll to the end of each tab page with a toast showing · `pass:` the last row scrolls clear and the toast sits above the bar. Give the page one room variable (`--chrome-bottom`) set per shell with `:has()`, and compute it from the floating elements' own height, padding, border and gap, set once in `:root`. A hand-written `3rem` was smaller than the pill above the bar, and nothing tied the two

## History

- [ ] **A tab switch replaces the history entry** (rework) [device]
      `verify:` switch tabs three times, then go Back with the edge swipe · `pass:` Back leaves the app's tab set; it never steps from tab to tab. A native app's tabs keep no back stack between them. A switch between a tab's sections replaces too. A pushed page still pushes
- [ ] **The app's Back uses history only when there is an app entry behind it** (rework)
      `verify:` open an item from a list and press the app's Back; then open the item by its URL and press it again · `pass:` the first returns to the list at its position; the second goes to a fixed parent, not out of the app. React Router keeps an index in `history.state.idx` (not a documented API): above 0, `navigate(-1)`; else navigate to the parent. Write this rule once: two copies, with the reason on one only, were found in review
- [ ] **A tab reopens the section last opened in it** (rework)
      `verify:` open the second section of a tab, switch to another tab, come back; then reload · `pass:` both return to that section. Keep it per device (localStorage), like a native app's tab state. While the tab is showing, the URL is the truth and is written to storage; read storage only when away, so a section switch can never leave the tab link one behind. Storage that throws (private mode, full) falls back to the first section

## Scroll position

- [ ] **Each tab and each section keeps its own position across switches** (rework)
      `verify:` scroll a tab halfway, switch to another tab and back; repeat between two sections; then open two different items · `pass:` the tab and the section return where they were, and each item opens at its top. Replacing the entry gives the page a new entry key, so restoration keyed per entry (React Router's default) opens every tab at the top. Key the tab and section paths by pathname (`<ScrollRestoration getKey>`), and every other page by its entry key, so two item pages never share a position
- [ ] **The set of tab paths has one source** (rework)
      `verify:` find every list of tab paths (the bar, the scroll key, anything else) · `pass:` one exported list, or each copy names the other. A tab added to the bar alone silently opens at the top every time

## The system's Back

- [ ] **The system's own Back animation is not played twice, and `hasUAVisualTransition` is not trusted alone** (rework) [device]
      `verify:` on an iPhone, from the home screen, edge-swipe back slowly and quickly; then tap the app's Back control, including where it sits near the left edge · `pass:` one slide after the swipe, and the app's own slide after the tap. Skip the app's animation when `popstate` reports `hasUAVisualTransition` (listed for Safari 18+ and Chrome 118+). Yet WebKit did not set it on the iOS edge swipe in a home-screen app (2026-12), so the app slid the page a second time, which read as a jolt. Watch touches: a touch that starts within 24 px of the left edge and moves at least 32 px right is a swipe, and a `popstate` within 3 s of its last move is the browser's own Back; show that page with no animation. Count a swipe, not a touch at the edge: the Back control lay within 24 px, and its taps lost their slide. 1.5 s was too short, because iOS can stop sending `touchmove` once its gesture takes over. Keep the rule a pure function with tests [judgement: the three numbers]
- [ ] **Floating chrome holds still in a crossfade between tabs and moves with a push**
      `verify:` switch sections with a control floating above the bar, then push an item from that page · `pass:` the control stays put while the list fades under it, and slides away with the page on a push. The technique (a `view-transition-name` under the fade mark only) is in `build-app-ui`'s "Motion"

How a transition is marked and snapshotted, for any app, is in `build-app-ui`'s "Motion".

## A fixed screen

- [ ] **Rubber-banding is a decision** (rework) [device]
      `verify:` pull down at the top of a short page and of a long one, and push up at the end · `pass:` the sticky header and the tab bar stay put if they are meant to. `overscroll-behavior: none` on `html` does this; inner panes take `contain`. In iOS Safari the property has no effect on a container with nothing to scroll
- [ ] **A removed platform feature has a replacement** (rework)
      `verify:` list what the app disabled or what standalone mode removes (pull to refresh, browser reload, text selection, Back) · `pass:` each has a visible equivalent. Two apps disabled pull to refresh, then had to add a reload button; a settings page holds one well
- [ ] **The app's own pull to refresh does not fight the rows' swipe** (rework) [device]
      `verify:` at the top of a list, pull down slowly, quickly and diagonally, and swipe a row · `pass:` a pull reloads and a swipe acts, never both. Start the pull only at the top of the page and when the move is mostly downward, decide it on the same dead zone as the rows' swipe so the two stay exclusive, and revalidate on release past a visible threshold. Keep the lock, resistance and release decisions pure and tested

## Leaving the app

- [ ] **Links to other sites open in the browser itself** (rework) [device]
      `verify:` from the home-screen app on iOS, tap an external link · `pass:` it opens where the user expects. On iOS, `target="_blank"` from a home-screen app opens an in-app browser sheet, not Safari. iOS 17 and later open Safari for an `x-safari-https:` URL (not documented by Apple): rewrite such links with one click listener on the document, so links inside stored HTML are covered too, and only when `navigator.standalone` is true

## Phone pass

Give these with the `build-app-ui` skill's "Real-device pass", from the home screen:

1. Switch tabs three times, then swipe back from the left edge. Does it leave the tabs instead of stepping through them?
2. Scroll each tab and each section, switch away and back. Is each where you left it?
3. Swipe back slowly, then quickly. Is there one slide each time? Tap the app's Back control. Does it slide?
4. Tap a link to another site. Does it open where you expected?

## Sources

- `ScrollRestoration` and `getKey` — https://reactrouter.com/api/components/ScrollRestoration
- View transitions — https://developer.mozilla.org/en-US/docs/Web/API/View_Transition_API
- `overscroll-behavior` — https://developer.mozilla.org/en-US/docs/Web/CSS/overscroll-behavior
