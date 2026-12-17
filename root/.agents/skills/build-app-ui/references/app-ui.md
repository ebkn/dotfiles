# App UI/UX criteria

**(rework)** marks something a real app shipped without and had to fix later. **[judgement]** marks a threshold that comes from experience, not from a standard; change it when the app gives a reason.

## Layout and edges

- [ ] **Safe areas are active and used** (rework)
      `verify:` the viewport has `viewport-fit=cover`, and every element touching a screen edge uses `env(safe-area-inset-*)` · `pass:` both. Without `viewport-fit=cover`, do not expect the insets to be anything but 0, so CSS that looks correct does nothing
- [ ] **Bottom controls stay out of the home-indicator area** (rework)
      `verify:` on a notched phone from the home screen, tap the lowest control ten times, then swipe home · `pass:` no tap is lost and the gap does not look like a mistake. The inset is the strip reserved for the system swipe, not the size of the visible bar. Start with the whole inset for floating elements, and `max(own padding, inset)` for a bar whose background runs to the edge. Do not subtract a constant: the inset differs between devices
- [ ] **One viewport unit for full-height layout** (rework)
      `verify:` search for `100vh`, `100%` and `100dvh` on the root, body and shell · `pass:` the shell uses `dvh` consistently. Mixing them left dead space on iOS that vanished after scrolling
- [ ] **Rubber-banding is a decision** (rework)
      `verify:` pull down at the top of a short page and of a long one · `pass:` the header stays put if it is meant to. `overscroll-behavior: none` on `html` does this; inner panes take `contain`. In iOS Safari the property has no effect on a container with nothing to scroll
- [ ] **A removed platform feature has a replacement** (rework)
      `verify:` list what the app disabled (pull-to-refresh, browser reload, text selection, Back) · `pass:` each has a visible equivalent. Both source apps disabled pull-to-refresh, then had to add a Reload button
- [ ] **Floating elements do not cover content or other targets** (rework)
      `verify:` scroll to the end with every floating element showing, and press what is next to each · `pass:` the last row can be scrolled clear and nothing is pressed by accident
- [ ] **The keyboard does not hide the field or its button**
      `verify:` focus the lowest input on iOS and Android · `pass:` the field and its submit button are visible. iOS does not resize the layout for the keyboard, so `position: fixed; bottom: 0` ends up behind it

## Touch

- [ ] **Targets are large enough** (rework)
      `verify:` measure the hit area, not the icon · `pass:` at least 44×44 CSS px for primary and repeated controls (Apple: 44 pt; Material: 48 dp). The floor for anything is 24×24, which is WCAG 2.2 AA. Grow the hit area with padding, not the icon
- [ ] **Every press shows at once** (rework)
      `verify:` press and hold each control, row and card on a touch screen · `pass:` the whole pressed surface changes, not one part of it. `:hover` is not feedback on touch; limit it to `@media (hover: hover)`
- [ ] **A press stays visible until its result arrives** (rework)
      `verify:` slow the network and tap a link and a submit button · `pass:` the control stays in a pending state and a second tap does nothing
- [ ] **An icon without a label is unmistakable, and has a name** (rework)
      `verify:` read each icon-only control out of context; inspect its accessible name · `pass:` both are clear. When an icon replaces words, check what the words also said: a two-step "tap again to confirm" looked dead once its label became an icon
- [ ] **Vibration is an extra, never the only signal**
      `pass:` the app is complete without it. iOS Safari has no Vibration API

## Gestures

A gesture is a shortcut to something a visible control already does. Build that control first.

- [ ] **Every gesture has a tap and a keyboard equivalent**
      `verify:` complete each action without dragging, then using only a keyboard · `pass:` both work, reordering included (move up / move down). WCAG 2.5.7 requires the tap route for dragging
- [ ] **No gesture competes with the system**
      `verify:` start swipes from the left and right screen edges · `pass:` the system Back gesture wins at the edges. Prefer swiping left for row actions
- [ ] **A swipe or drag is complete** (rework: about 20 commits in one app, six in the other). All of these, from the first version:
  - the axis is decided early; a vertical drag remains a scroll (`touch-action: pan-y`)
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

## Navigation

- [ ] **Back goes where the user came from, at the same scroll position**
      `verify:` scroll a list halfway, open an item, go back with the app's control, with the browser's and with the edge swipe · `pass:` same place every time. Then open an item by its URL and press Back: it goes to a sensible parent
- [ ] **Back looks the same and sits in the same place on every screen** (rework)
- [ ] **A revisit is immediate** (rework)
      `verify:` go list → item → list · `pass:` the list shows from cache and refreshes behind, with no loading screen
- [ ] **What must survive navigation does** (rework)
      `verify:` start audio or an upload, then visit every screen and trigger a failing action · `pass:` it continues. It lives above the router, and an action returns its error instead of throwing it into a boundary that unmounts the page
- [ ] **State survives a relaunch where the user expects it** (rework)
      `verify:` close the installed app completely and reopen it · `pass:` position, filters and drafts return. iOS ends background apps freely

## Motion

- [ ] **Motion explains something**
      `verify:` name what each animation tells the user (where this came from, what was removed) · `pass:` an animation with no answer is deleted
- [ ] **It is short and never blocks input**
      `pass:` roughly 100–200 ms for small changes and 250–350 ms for a full-screen push [judgement]. Input works during it; set `pointer-events: none` on `::view-transition`
- [ ] **Forward and back are separate animations** (rework)
      `verify:` watch both at quarter speed · `pass:` each starts fast and settles. Playing the forward keyframes in reverse also reverses the easing, so Back creeps and then snaps
- [ ] **The system's own Back animation is not played twice** (rework)
      `verify:` edge-swipe back on iOS · `pass:` one animation. Skip yours when `popstate` reports `hasUAVisualTransition` (Safari 18+, Chrome 118+)
- [ ] **The outgoing page is captured as the user sees it** (rework)
      `verify:` scroll halfway, then navigate · `pass:` the old page does not jump to its top
- [ ] **Reduced motion is respected everywhere**
      `verify:` turn it on and repeat every transition, swipe, sheet and spinner · `pass:` movement is gone and a fade or an instant change remains. Neither the browser nor React's `<ViewTransition>` does this for you. Keep every rule belonging to an animation inside the same media query (rework)
- [ ] **View transitions are an enhancement**
      `pass:` navigation is complete without them. Same-document: Chrome 111, Safari 18, Firefox 144. Cross-document: Chrome 126, Safari 18.2, Firefox 162

## Waiting, failure and undo

- [ ] **Waiting feedback matches the wait**
      `verify:` load each screen on a fast, a slow and a blocked network · `pass:`

      | Wait | Show |
      | --- | --- |
      | under 0.1 s | nothing; it feels instant |
      | up to about 1 s | the pressed or pending state only. Delay a loader by 300–400 ms so it does not flash [judgement] (rework) |
      | 1–10 s | a skeleton for a full page whose layout is known; a spinner for one part |
      | over 10 s | progress, and a way to cancel or leave |

- [ ] **Interaction to Next Paint is 200 ms or less** at the 75th percentile on phones
      `verify:` field data if it exists; otherwise a performance trace with CPU throttling, reported as indicative
- [ ] **Frequent, reversible actions apply at once** and roll back visibly on failure
      `verify:` make the server reject one · `pass:` the old state returns with a message. Two quick changes do not flash the older one (rework)
- [ ] **Destructive actions are guarded by kind** (rework)
      `pass:` one item: act, then offer Undo for at least 5 s [judgement]. Many items, or no way back: confirm first, with focus on Cancel. Both for everything is noise that people learn to dismiss
- [ ] **Every state of a screen is designed** (rework)
      `verify:` force loading, empty, error, offline, one item, 500 items, and a very long title · `pass:` none is blank, broken or endless, and each error offers a next step
- [ ] **The interface never claims something untrue** (rework)
      `verify:` fail a media load, a save and a poll · `pass:` nothing still says "playing", "saved" or "loading"
- [ ] **Nothing moves after it appears**
      `verify:` load slowly and watch · `pass:` images reserve their ratio, and late text does not push what is being read

## Accessibility and text

- [ ] **Keyboard and focus**
      `verify:` use each screen with a keyboard · `pass:` focus is always visible, a closed sheet or popover returns it to its trigger, and a long list can be skipped (rework). Use native `<dialog>` and `popover` before writing your own
- [ ] **Roles promise only what exists** (rework)
      `pass:` for example, `aria-haspopup="menu"` only on something that opens a real menu. The current item has `aria-current`, and results are announced with `role="status"`
- [ ] **Contrast is AA in each theme** (rework)
      `verify:` compute it, after any opacity is applied · `pass:` 4.5:1 for text, 3:1 for large text and control outlines
- [ ] **Text can grow and inputs do not zoom**
      `pass:` zoom is not disabled, layouts hold at 200% text, and inputs are at least 16px so iOS does not zoom on focus
- [ ] **`lang` matches the content**, so Japanese text gets Japanese glyphs

## Device integration, when the app needs it

- [ ] **Media** (rework): Media Session metadata, playback state and actions are set, and cleared when playback ends. Compare the lock screen's labels with what its buttons do: iOS drew "10" on a button that skipped 15 s
- [ ] **Wake lock** (rework): held only while needed, and requested again on `visibilitychange`
- [ ] **Large files** (rework): streamed or handled as Blobs, never held whole in memory. iOS ends a tab that uses too much

## Real-device pass

Give this list to the user when you have no phone. Install the app, open it from the home screen, and:

1. Look at the top and bottom edges on every screen. Is anything under the clock or the home indicator, or is there an odd gap?
2. Tap the lowest controls with one thumb. Does any tap get lost or trigger the app switcher?
3. Pull down at the top, and push up at the bottom. Does anything detach?
4. Swipe back from the left edge. Is there one animation, and the same scroll position?
5. Swipe rows slowly, quickly, diagonally, and change your mind halfway.
6. Open the keyboard in every form.
7. Turn on airplane mode and reopen the app.
8. Close it completely and reopen it. Is it where you left it?
9. Deploy a visible change. When does the installed app show it?
10. Use it for two days, and write down each time you hesitate.

## Sources

- Response limits — https://www.nngroup.com/articles/response-times-3-important-limits/
- Skeleton, spinner or progress — https://www.nngroup.com/articles/skeleton-screens/
- INP — https://web.dev/articles/inp
- Target size — https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum.html · https://developer.apple.com/design/human-interface-guidelines/accessibility · https://m3.material.io/foundations/designing/structure
- Dragging — https://www.w3.org/WAI/WCAG22/Understanding/dragging-movements.html
- Viewport units — https://web.dev/blog/viewport-units
- Keyboard and viewport — https://developer.chrome.com/blog/viewport-resize-behavior
- View transitions in Next.js — https://nextjs.org/docs/app/guides/view-transitions
- Browser support — https://github.com/mdn/browser-compat-data
