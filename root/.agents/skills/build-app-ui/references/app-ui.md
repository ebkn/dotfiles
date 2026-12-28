# App UI/UX criteria

The marks **(rework)**, **[device]** and **[judgement]** are defined in `SKILL.md`.

The shell of an installed app (a bottom tab bar and the home indicator, a screen that does not rubber-band, history and scroll between tabs, the system's Back, links that leave the app) is in the `build-pwa` skill's `references/app-shell.md`. This file holds what any rich phone UI needs.

## Layout and edges

- [ ] **Safe areas are active and used** (rework) [device]
      `verify:` the viewport has `viewport-fit=cover`, and every element touching a screen edge uses `env(safe-area-inset-*)`; then look at each edge on a notched phone · `pass:` both are present and nothing sits under the clock or the home indicator. Without `viewport-fit=cover`, do not expect the insets to be anything but 0, so CSS that looks correct does nothing
- [ ] **One viewport unit for full-height layout** (rework) [device]
      `verify:` search for `100vh`, `100%` and `100dvh` on the root, body and shell; scroll on iOS and look for dead space · `pass:` the shell uses `dvh` consistently. Mixing them left dead space on iOS that vanished after scrolling
- [ ] **Floating elements do not cover content or other targets** (rework)
      `verify:` scroll to the end with every floating element showing, and press what is next to each · `pass:` the last row can be scrolled clear and nothing is pressed by accident
- [ ] **The keyboard does not hide the field or its button** [device]
      `verify:` focus the lowest input on iOS and Android · `pass:` the field and its submit button are visible. iOS does not resize the layout for the keyboard, so `position: fixed; bottom: 0` ends up behind it

## Touch

- [ ] **Targets are large enough** (rework)
      `verify:` measure the hit area, not the icon · `pass:` at least 44×44 CSS px for primary and repeated controls (Apple: 44 pt; Material: 48 dp). The floor for anything is 24×24, which is WCAG 2.2 AA. Grow the hit area with padding, not the icon
- [ ] **Every press shows at once** (rework)
      `verify:` press and hold each control, row and card with touch input · `pass:` the whole pressed surface changes, not one part of it. `:hover` is not feedback on touch; limit it to `@media (hover: hover)`
- [ ] **A press stays visible until its result arrives** (rework)
      `verify:` slow the network and tap a link and a submit button · `pass:` the control stays in a pending state and a second tap does nothing
- [ ] **An icon without a label is unmistakable, and has a name** (rework)
      `verify:` read each icon-only control out of context; inspect its accessible name · `pass:` both are clear. When an icon replaces words, check what the words also said: a two-step "tap again to confirm" looked dead once its label became an icon
- [ ] **Vibration is an extra, never the only signal**
      `verify:` search for `vibrate` and read what else happens at that moment · `pass:` something visible says the same. iOS Safari has no Vibration API

## Gestures

A gesture is a shortcut to something a visible control already does. Build that control first.

- [ ] **Every gesture has a tap and a keyboard equivalent**
      `verify:` complete each action without dragging, then using only a keyboard · `pass:` both work, reordering included (move up / move down). WCAG 2.5.7 requires the tap route for dragging
- [ ] **No gesture competes with the system** [device]
      `verify:` start swipes from the left and right screen edges · `pass:` the system Back gesture wins at the edges. Prefer swiping left for row actions
- [ ] **A swipe or drag is complete** (rework: about 20 commits in one app, six in the other) [device]. All of these, from the first version:
  - the axis is decided early; a vertical drag remains a scroll (`touch-action: pan-y`)
  - a pane that scrolls inside the dragged element says `pan-y` itself (rework). `touch-action` is combined only up to the nearest scroll container, so a touch on a card's scrolling text was `auto`: Safari took a drag that drifted vertically as a scroll, cancelled it, and the card stuck part-way
  - pointer capture, so leaving the row does not drop the drag
  - release is decided by distance **or** flick speed, with identical timestamps handled
  - the point where letting go will act is visible
  - moving back, or `pointercancel`, cancels and saves nothing
  - the click that follows a drag is swallowed
  - the row leaves, then the gap closes; a button doing the same action plays the same exit
  - if the save fails, the row returns and says why
  - a list refresh in the middle of a drag does not lose the row or show the old order

  `verify:` try each by hand, and unit-test the release decision as a pure function · `pass:` all hold
- [ ] **Other actions account for the animation** (rework)
      `verify:` swipe a row and immediately press a bulk action · `pass:` neither is lost. If the save waits for the animation, anything that reads the list must wait for the save
- [ ] **A gesture during a settle starts from where the control now points** (rework)
      `verify:` flick a segmented switch or a pager, and flick or tap again before the page changes · `pass:` the second gesture turns from the new choice. While a thumb settles it already shows the new choice and the page still shows the old one; judging from the page turned the wrong way or ignored a tap back
- [ ] **A moving indicator's position and size share one timing** (rework)
      `verify:` drag a segmented switch's thumb to each end · `pass:` it stays inside its track. With the position faster than the width, the thumb reached the clamp still at the last segment's width and overshot it

## Navigation

- [ ] **Back goes where the user came from, at the same scroll position** [device]
      `verify:` scroll a list halfway, open an item, go back with the app's control, with the browser's and with the edge swipe · `pass:` same place every time. Then open an item by its URL and press Back: it goes to a sensible parent
- [ ] **Back is one shared control** (rework)
      `verify:` find every Back control in the code, then compare the screens side by side · `pass:` one component, the same mark in the same place on every screen
- [ ] **A revisit is immediate** (rework)
      `verify:` go list → item → list, and switch to a section or segment seen before, on a slow network · `pass:` it shows from a copy and refreshes behind, with no loading screen
- [ ] **A copy never hides the user's own change** (rework) [judgement]
      `verify:` change something in a list, then switch away and back at once · `pass:` the change stays on screen. Let only a plain revisit (a section switch, Back) ask for the copy; a revalidation after an action, a pull to refresh and a fresh tap go to the server. Keep the copy under the key the loader reads, not the path the page renders: two keys kept in step by a comment drifted. With React Router's `clientLoader.hydrate`, the first page loaded is kept too
- [ ] **What must keep running across navigation does** (rework)
      `verify:` start audio or an upload, then visit every screen and trigger a failing action · `pass:` it continues. It lives above the router, and an action returns its error instead of throwing it into a boundary that unmounts the page
- [ ] **State survives a relaunch where the user expects it** (rework) [device]
      `verify:` close the installed app completely and reopen it · `pass:` position, filters and drafts return. iOS ends background apps freely

## Launch and updates

A launch from the home screen comes after hours away, so it is not a revisit: what the app showed last is likely out of date. How the service worker keeps and answers the launch page, and how the app learns of a new build, is in the `build-pwa` skill's `references/pwa.md`. These are what the user sees.

- [ ] **The launch is the app's colour from the first frame** (rework) [device]
      `verify:` with the phone in dark mode, close the app completely and launch it from the home screen, on a slow network · `pass:` no other colour shows before the first screen. Until the first page paints, iOS shows its own launch screen, blank and black in dark mode, whatever the manifest's `background_color`, `theme-color` and the page's CSS say. Only `<link rel="apple-touch-startup-image">` colours it, one image per screen, each with a media query matching the screen exactly (`device-width`, `device-height`, `-webkit-device-pixel-ratio`, `orientation: portrait`). A plain image in the background colour is enough. List the screens once and render the links and the files from that list. Pin one screen's query and file name as literal text in a test, since a test built from the same list passes even with a misspelt query. Not yet confirmed on a phone: whether the app has to be added to the home screen again before iOS uses new images, and whether `apple-mobile-web-app-capable` is still needed
- [ ] **The first screen does not wait on the network** (rework) [device]
      `verify:` with a copy of the launch page kept, throttle the network and launch from the home screen · `pass:` the screen's layout shows at once and fills in when the data arrives. A launch page served network first showed iOS's blank screen for about 2 s while the request went through Cloudflare Access and the Worker, although the database answered in under 10 ms. Time the server first, so the fix goes where the wait is
- [ ] **A kept launch page shows no old content: keep a shell, not the last list** (rework)
      `verify:` launch with the copy kept, after the list has changed on another device; then again with the session expired · `pass:` no item shows before the current list, nothing on screen is replaced by different content, and an expired session shows only the sign-in prompt. The last launch's list, kept whole, showed old rows that then changed under the user's thumb: a swipe in that moment acts on a row that has already moved, and an expired session showed content before "Signed out". Keep a shell instead: the server renders the page with no data (the loader returns an empty, flagged result for a query parameter, named once in a module both the worker and the loader import), and the page draws placeholder rows. Online, the worker answers the launch page from the shell and fetches the shell again behind it, never the full page. The "A revisit is immediate" criterion above still applies to revisits within a session, which are recent enough for a copy to show
- [ ] **Placeholders hold the real layout and nothing to act on**
      `verify:` hold the page on its shell (block the data request) and look at it, then inspect it · `pass:` the placeholder rows have the size of real rows, so nothing jumps when the real rows replace them. They offer nothing to tap or select, and the bulk actions and notices that depend on the data are hidden. The list is `aria-busy` with a name, the rows are `aria-hidden`, and the screen does not say "empty". Keep the placeholders still: a shimmer animation is not worth adding for a wait of about a second [judgement]
- [ ] **The shell fetches its data once, and can fail** (rework)
      `verify:` render the route in a DOM test (jsdom, React Router's `createRoutesStub` with `hydrationData` set to the shell), so the loader runs only when the page asks for data. Then switch the fetch off in the code and run the test again · `pass:` the loader runs exactly once and the real rows replace the placeholders. Offline, the offline screen shows, and with an expired session the sign-in prompt shows, never placeholders left up for good. With the fetch switched off, the test fails. The worker's half is easy to unit-test; the page's half is not, and if it breaks, every launch stops on placeholders while the tests still pass
- [ ] **A new build is offered, never forced** (rework)
      `verify:` deploy a visible change while the app is open, then bring the app back to the screen; also leave it visible for a while · `pass:` a bar at the top (`role="status"`) says a new version is available, with a Reload button and a Close button. It appears on launch, on `visibilitychange`, on `online` and on a timer (every 10 minutes) [judgement]. Once closed, it stays closed in that page. It never reloads by itself, and it clears the safe area and does not cover what is being read
- [ ] **One Reload reaches the new build** (rework) [device]
      `verify:` deploy while the app is open on its launch page, then tap Reload once · `pass:` the new build runs and the bar is gone. If the launch page is answered from a copy, a plain `location.reload()` brings back the copy, which loads the old build's scripts. The bar then appears again, and the new build arrives only with the second reload, after the worker has stored the new copy behind the first. The "Sign in again" of an expired session is caught the same way, and worse: the copy answers the reload, its data fetch is refused again, and the page never reaches the sign-in. Before either reload, delete the kept launch page from the cache (the page can open the worker's cache itself), so the worker goes to the network; the next refresh keeps the copy again. Render both buttons in a DOM test with the reload stubbed, and check they go through that step

## Motion

- [ ] **Motion explains something**
      `verify:` name what each animation tells the user (where this came from, what was removed) · `pass:` an animation with no answer is deleted
- [ ] **It is short and never blocks input**
      `verify:` read the durations, then tap and scroll while each animation runs · `pass:` input works, and durations are roughly 100–200 ms for small changes and 250–350 ms for a full-screen push [judgement]. Set `pointer-events: none` on `::view-transition`
- [ ] **Forward and back are separate animations** (rework)
      `verify:` watch both at quarter speed · `pass:` each starts fast and settles. Playing the forward keyframes in reverse also reverses the easing, so Back creeps and then snaps
- [ ] **The system's own Back animation is not played twice** (rework) [device]: in the `build-pwa` skill's `references/app-shell.md`. `hasUAVisualTransition` alone is not enough: WebKit did not set it on the iOS edge swipe
- [ ] **Content that changes mid-animation is on screen before the next part plays** (rework)
      `verify:` slow animations down (DevTools → Animations, 10%) and watch a flip, a page turn or any motion that swaps what it shows halfway · `pass:` at the swap the new content is already drawn; no sliver of the old one shows. A card that turned over changed its face when it stood edge-on, but React rendered the answer on its own schedule, a frame or two after the second half began, so the old face came round first and read as an afterimage. Render the change synchronously at that point (`flushSync`, or a direct DOM write), then start the next part
- [ ] **Every transition is marked with its direction just before it** (rework)
      `verify:` push a page, go back, then switch tabs or segments, and watch each · `pass:` a push slides in, Back slides off, a switch crossfades. A router's transition cannot carry a direction, so put it on `<html data-nav>` and select the `::view-transition-*` rules by it. The mark stays until the next one: a navigation that does not set it slides the way the last one went. A "fade" mark exists to overwrite a leftover forward or back
- [ ] **The outgoing page is captured as the user sees it** (rework)
      `verify:` scroll halfway, then navigate · `pass:` the old page does not jump to its top. With a window that scrolls, use a transition of the whole document (`document.startViewTransition`, which React Router's `viewTransition` calls), not one that snapshots an element (React's `<ViewTransition>`), unless the content scrolls inside a pane. A fetcher's submission starts no transition: an action that leaves the page submits as a navigation
- [ ] **A floating control holds still in a crossfade and moves with a slide** (rework)
      `verify:` crossfade between two pages that share a floating control, then push from one of them · `pass:` the control stays put while the content fades under it, and slides away with the page on a push. Give it its own `view-transition-name` only under the fade mark: under a slide, a named element stays behind
- [ ] **A crossfade between sibling pages is quicker than the browser's** [judgement]
      `verify:` switch tabs or segments quickly · `pass:` the fade feels part of the tap. The default 250 ms felt slow after a tab tap; 160 ms was kept
- [ ] **Reduced motion is respected everywhere**
      `verify:` turn it on and repeat every transition, swipe, sheet and spinner · `pass:` movement is gone and a fade or an instant change remains. Neither the browser nor React's `<ViewTransition>` does this for you. Keep every rule belonging to an animation inside the same media query (rework)
- [ ] **View transitions are an enhancement**
      `verify:` remove `document.startViewTransition` in the console and navigate · `pass:` every navigation still completes. Same-document: Chrome 111, Safari 18, Firefox 144. Cross-document: Chrome 126, Safari 18.2, Firefox 162

## Waiting, failure and undo

- [ ] **Waiting feedback matches the wait**
      `verify:` load each screen on a fast, a slow and a blocked network · `pass:` what shows follows this table

      | Wait | Show |
      | --- | --- |
      | under 0.1 s | nothing; it feels instant |
      | up to about 1 s | the pressed or pending state only. Delay a loader by 300–400 ms so it does not flash [judgement] (rework) |
      | 1–10 s | a skeleton for a full page whose layout is known; a spinner for one part |
      | over 10 s | progress, and a way to cancel or leave |

- [ ] **Interactions respond quickly**
      `verify:` field data if it exists; otherwise a performance trace with CPU throttling, reported as indicative · `pass:` INP of 200 ms or less at the 75th percentile on phones
- [ ] **Frequent, reversible actions apply at once** and roll back visibly on failure
      `verify:` make the server reject one · `pass:` the old state returns with a message. Two quick changes do not flash the older one (rework)
- [ ] **Destructive actions are guarded by kind** (rework)
      `verify:` list every destructive action, then trigger each by one stray tap · `pass:` one item: it acts, then offers Undo for at least 5 s [judgement]. Many items, or no way back: it confirms first, with focus on Cancel. Using both for everything is noise that people learn to dismiss
- [ ] **Every state of a screen is designed** (rework)
      `verify:` force loading, empty, error, offline, one item, 500 items, and a very long title · `pass:` none is blank, broken or endless, and each error offers a next step
- [ ] **In an app its maker uses, a missing part says why instead of vanishing** (rework) [judgement]
      `verify:` list every part that can be absent for one item (a generated summary, a table of contents, an image, a count, an action), then force each reason it can be absent: not made yet, failed, nothing to make · `pass:` each reason looks different, and a failure is marked as one. A control stays in its place, disabled with a mark (a clock for on its way, an error mark for failed), rather than appearing on some items and not others. The one user is also the one who can fix it, so a silently hidden part costs them a guess at every item, and hides the failures they would act on. A personal reader app hid its contents button and left a failed summary blank; its owner could not tell a failed generation from an article with nothing to list, and the job had retried the failed ones every minute unseen. It needs the back end to record a failure per item, and to give up after a few tries, rather than only retrying; settle that with the screen. A product for others may hide what an item will never have, but not a failure the user should know about
- [ ] **The interface never claims something untrue** (rework)
      `verify:` fail a media load, a save and a poll · `pass:` nothing still says "playing", "saved" or "loading"
- [ ] **Nothing moves after it appears**
      `verify:` load slowly and watch · `pass:` images reserve their ratio, and late text does not push what is being read

## Accessibility and text

- [ ] **Keyboard and focus**
      `verify:` use each screen with a keyboard · `pass:` focus is always visible, a closed sheet or popover returns it to its trigger, and a long list can be skipped (rework). Use native `<dialog>` and `popover` before writing your own
- [ ] **Roles promise only what exists** (rework)
      `verify:` search for `role=` and `aria-` and compare each with what the element does · `pass:` they agree: `aria-haspopup="menu"` only on something that opens a real menu, `aria-current` on the current item, `role="status"` on announced results
- [ ] **Contrast is AA in each theme** (rework)
      `verify:` compute it, after any opacity is applied · `pass:` 4.5:1 for text, 3:1 for large text and control outlines
- [ ] **Text can grow and inputs do not zoom**
      `verify:` read the viewport tag and the computed input size, then set text to 200% · `pass:` zoom is not disabled, the layout holds, and inputs are at least 16px so iOS does not zoom on focus
- [ ] **`lang` matches the content**
      `verify:` compare `<html lang>` with the text · `pass:` they agree, so Japanese text gets Japanese glyphs

## Device integration, when the app needs it

- [ ] **The lock screen matches the app** (rework) [device]
      `verify:` play, lock the phone, use each lock-screen button, then end playback · `pass:` title, artwork and state are right, each button does what its label says, and everything is cleared at the end. iOS drew "10" on a button that skipped 15 s
- [ ] **Sound follows the silent switch, and loud is a choice the user makes** (rework) [device]
      `verify:` on an iPhone with the silent switch on, start everything that plays sound, through the speaker and then with headphones · `pass:` nothing speaks out loud unless the user chose it on that screen, and the screen says sound may not be heard in silent mode. An `<audio>` element plays as media, through the speaker with the switch on: a study app opened in a quiet room spoke out loud. Setting `navigator.audioSession.type = "ambient"` (Safari 16.4+, a subset of the W3C draft) made its clips obey the switch and mix with other apps' audio. The draft itself says nothing about the switch, so what follows was seen on one iPhone (2026-12), not documented:
  - which type plays through silent mode is not settled. `playback`, the documented choice for media, stayed silent, and the app moved to `auto`, the element's default; but that was seen while the unlock below was broken, so the result may be the unlock's. Set the type before the tap's first play
  - the page cannot tell that silent mode is on. A screen whose content depends on hearing (a listening question) cannot detect that it is not heard; offer a start without sound, and a separate start that plays in silent mode, rather than guessing
  - not confirmed: whether `ambient` plays through headphones in silent mode, and whether the device's speech (`speechSynthesis`) follows the type. The draft applies a change of type at once; that app sets it again before every play in case it does not, also unconfirmed

  When the platform's answer is unclear, do not guess again: build a sound test into settings that plays a short beep with each type and shows whether it played, and read it on the phone, with the switch on and off
- [ ] **The first sound after a tap is unlocked by that tap** (rework) [device]
      `verify:` on an iPhone, start something whose first sound comes seconds after the tap (a countdown, a fetch), then let it play further sounds with no tap · `pass:` every one plays. iOS lets a media element play by itself only once a tap has played it, so use one element for every clip and play something inside the tap. Play real samples of silence (0.2 s of a generated WAV): a WAV with no samples failed to play, the element stayed locked, and every later clip was refused, while a settings sound test, which plays from its own tap, worked. The device's voice follows the same rule: speak an empty utterance inside the tap. Not yet confirmed on a phone that the silent samples unlock it. Safari drops a `speechSynthesis` utterance's events, after a `cancel()` most of all, so anything that waits for one needs a time limit
- [ ] **The wake lock is held only while needed** (rework) [device]
      `verify:` start the activity, switch apps and return, then stop · `pass:` the screen stays on after returning and sleeps after stopping. The lock must be requested again on `visibilitychange`
- [ ] **Large files stay out of memory** (rework) [device]
      `verify:` read how the file is received, then handle the largest realistic one on a phone · `pass:` it is streamed or kept as Blobs, and the app is not reloaded by the system

## Next.js

- Set `viewportFit: "cover"` in `export const viewport`.
- Deleting `loading.tsx` to avoid a flash also affects link prefetching for dynamic pages. Delay the indicator inside it instead.

## Real-device pass

This settles the **[device]** criteria here and in the `build-pwa` skill's `pwa.md`; `app-shell.md` there adds its own steps. Give it to the user when you have no phone. Install the app, open it from the home screen, and:

1. Look at the top and bottom edges on every screen. Is anything under the clock or the home indicator, or is there an odd gap?
2. Tap the lowest controls with one thumb. Does any tap get lost or trigger the app switcher?
3. Pull down at the top, and push up at the bottom. Does anything detach, or leave empty space?
4. Swipe back from the left edge. Is there one animation, and the same scroll position? Swipe in from the right edge too. Does a row action start by mistake?
5. Swipe rows slowly, quickly, diagonally, and change your mind halfway.
6. Open the keyboard in every form.
7. Turn on airplane mode while the app is open, then close and reopen it. At offline level 1 (the `build-pwa` skill's levels), the browser's own error on reopening is expected; above it, the app's own screen should appear.
8. Close it completely and reopen it, once in dark mode. Is it where you left it? Did the launch flash another colour? Did old content show before the current content?
9. Let the session expire, then open the app. Can you sign in and land back inside it?
10. If it plays media: lock the phone, press every lock-screen button, then end playback. Does each do what it says, and does the player disappear? Turn the silent switch on and start each kind of sound, through the speaker and with headphones. Does anything speak out loud that you did not choose, and does the first sound after a countdown play?
11. If it keeps the screen on: switch apps and return, then stop. Does the screen stay on, then sleep?
12. If it saves files: save the largest one. Then connect the phone to a computer, open the web inspector on the installed app, and run `await navigator.storage.persisted()`. What does it return?
13. Deploy a visible change while the app is open. When is it offered, and does one Reload show it?
14. If it sends push: tap a notification with the app closed, and again with it open.
15. Use it for two days, and write down each time you hesitate.

## Sources

- Response limits — https://www.nngroup.com/articles/response-times-3-important-limits/
- Skeleton, spinner or progress — https://www.nngroup.com/articles/skeleton-screens/
- INP — https://web.dev/articles/inp
- Target size — https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum.html · https://developer.apple.com/design/human-interface-guidelines/accessibility · https://m3.material.io/foundations/designing/structure
- Dragging — https://www.w3.org/WAI/WCAG22/Understanding/dragging-movements.html
- Viewport units — https://web.dev/blog/viewport-units
- Audio Session API (W3C draft; Safari 16.4 ships a subset) — https://w3c.github.io/audio-session/ · https://webkit.org/blog/13966/webkit-features-in-safari-16-4/
- Keyboard and viewport — https://developer.chrome.com/blog/viewport-resize-behavior
- View transitions in Next.js — https://nextjs.org/docs/app/guides/view-transitions
- Browser support — https://github.com/mdn/browser-compat-data
