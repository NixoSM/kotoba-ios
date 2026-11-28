# Bug Prospector Report: "Dal PC" (texthooker) tab

**Date:** 2026-11-28
**Scope:** App/Sources/Texthooker/*.swift (TexthookerView, HookerModel, HookConnection, HookerSetupView), plus what the tab uses: ResultsWebView.swift, ResultsPane.swift, ReadingSupport.swift (WordFinder), KotobaCore HookText/HookBurst
**Lenses Applied:** all 7 (Assumption, State Machine, Boundary, Data Lifecycle, Error Path, Time, Platform)
**Files Analyzed:** 9
**Source glob:** `**/*.swift`
**Accelerators:** full (Swift)
**Platform:** iOS only. Sideloaded, not on the App Store, so there is no 1-Star Risk column (see .claude/skills/README.md).
**Asked by Nicola:** "not very responsive", and "it's hard to bring down the tab that pops up when you look a word up".

## Summary

| Status | Count |
|--------|-------|
| Bugs Found | 6 |
| Fragile Code | 3 |
| OK (Already Guarded) | 6 |
| Needs Review | 2 |

## Issue Rating Table

| # | Finding | Lens | Urgency | Risk: Fix | Risk: No Fix | ROI | Blast Radius | Fix Effort | Confidence |
|---|---------|------|---------|-----------|-------------|-----|-------------|------------|------------|
| 1 | ResultsWebView.swift — the sheet never learns that the web page scrolls, so a drag on the results only scrolls or bounces the page; only the top bar moves the sheet | State | 🟡 High | 🟢 Medium | 🟡 High | 🟠 Excellent | 🟢 3 files | Small | needs-runtime |
| 2 | TexthookerView.swift sheet — every lookup after closing the sheet builds a new web view and loads the two fonts again (7–8 MB each) | Time | 🟡 High | 🟢 Medium | 🟡 High | 🟠 Excellent | 🟢 3 files | Medium | probable |
| 3 | TexthookerView.swift:HookLineRow — rows aren't comparable (they carry a closure), so every tap, new line or sheet change redraws every line on screen, one Text view per character | Boundary | 🟢 Medium | ⚪ Low | 🟢 Medium | 🟢 Good | ⚪ 1 file | Trivial | probable |
| 4 | TexthookerView.swift:CharFlow — measures every character twice per layout pass | Boundary | 🟢 Medium | ⚪ Low | 🟢 Medium | 🟢 Good | ⚪ 1 file | Small | verified |
| 5 | TexthookerView.swift:HookStatusPill — a forever-repeating SwiftUI animation in the toolbar redraws every frame while you're connected | Time | 🟢 Medium | ⚪ Low | 🟢 Medium | 🟢 Good | ⚪ 1 file | Trivial | probable |
| 6 | TexthookerView.swift:HookResultsSheet — with a linked word opened inside the sheet, tapping a new word in the line updates only the page underneath, so the old pushed page stays on screen | State | 🟡 High | ⚪ Low | 🟡 High | 🟠 Excellent | ⚪ 1 file | Trivial | verified |
| 7 | TexthookerView.swift:tap — two quick taps run two detached look-ups; a slower first one can finish last and replace the second | Time | 🟢 Medium | ⚪ Low | 🟢 Medium | 🟢 Good | ⚪ 1 file | Trivial | verified |
| 8 | HookerModel.swift:settings — each keystroke in the PC address field starts a new connection attempt to a half-typed address | Time | ⚪ Low | ⚪ Low | ⚪ Low | 🟢 Good | ⚪ 1 file | Small | verified |
| F1 | TexthookerView.swift — "Clear all lines" left the results sheet open with the cleared line's word | State | ⚪ Low | ⚪ Low | ⚪ Low | 🟢 Good | ⚪ 1 file | Trivial | verified |
| F2 | TexthookerView.swift:HookLineRow.time — "HH:mm" with no fixed locale | Time | ⚪ Low | ⚪ Low | ⚪ Low | 🟢 Good | ⚪ 1 file | Trivial | probable |
| F3 | TexthookerView.swift:CharFlow — one Text view per character; a badly hooked line of thousands of characters makes a very heavy row | Boundary | ⚪ Low | 🟡 High | ⚪ Low | 🟡 Marginal | 🟢 1–2 files | Large | probable |

## Implementation Plan

### Phase 1: The word sheet (findings 1, 2, 6). Done in this branch
**Files:** ResultsWebView.swift, Texthooker/TexthookerView.swift, CameraView.swift (bug-echo sibling)
- `ResultsWebView.PageView` hands its scroll view to the screens that hold it (`setContentScrollView`), when it sits in a sheet (`\.resultsInSheet`).
- `.presentationContentInteraction(.resizes)`: at the small height a drag on the page moves the sheet.
- An ✕ button in the sheet's bar.
- The sheet keeps its web view between showings (`\.resultsReuseKey`). The page's state now lives on the view, not on the coordinator.
- `path = []` when the query changes.

### Phase 2: Redraw cost (3, 4, 5, 7). Done
Rows are `Equatable` and use `.equatable()`. CharFlow and FlowLayout (bug-echo sibling) measure once per change, through a Layout cache. The status dot uses `symbolEffect(.pulse)`. Taps are counted, so a stale answer is dropped.

### Phase 3: Small ones (8, F1, F2). Done
The address waits until 0.7 s after the last keystroke. Clearing all lines also closes the sheet. The time formatter uses en_US_POSIX.

F3 is left as it is: a row drawn as one text with hit-testing by character is a rewrite, worth doing only if lines that long really show up.

## Detailed Findings

### 1. The results sheet only drags from its top bar
**Lens:** State Machine
**Assumption:** the sheet finds the scrollable content by itself. It does for SwiftUI's ScrollView, not for a WKWebView inside a UIViewRepresentable.
**Violation scenario:** tap a word, then swipe down on the definitions to close them.
**Consequence:** the page bounces and the sheet stays. Only the thin bar at the top (the grabber and title) closes it.
**Fix:** `PageView.offerScrollToSheet()` calls `setContentScrollView(scrollView, for: .top)` on every view controller from the page up to the presented one. Together with `.presentationContentInteraction(.resizes)`, a swipe down at the small height closes the sheet and a swipe up opens it full. There's also an ✕ button, a sure way out.
**User experience:**
- **Before:** you aim for the thin top strip, or the swipe just wiggles the definitions.
- **After:** swipe down anywhere on the results to close them, or tap ✕.
Confidence is `needs-runtime`: UIKit's sheet tracking can only be seen on the phone.

### 2. Each lookup rebuilds the results page and its fonts
**Lens:** Time-Dependent
**Assumption:** building a web view is cheap. The sheet's content is destroyed when it closes, and the page's CSS loads two bundled fonts (ShipporiMincho/KleeOne, 6.6–8.3 MB each) through `MediaSchemeHandler`, which WebKit fetches and decodes for every new page. `updateUIView` already avoided this within one page (ResultsWebView.swift: "Reloading the page would make WebKit fetch and decode the fonts").
**Violation scenario:** look up a word, close the sheet, look up the next: the usual loop while reading.
**Fix:** a page kept per sheet (`"hook"`, `"camera"`), reused when it isn't on screen. The page's state (`lastHTML`, `loadedShell`) moved from the coordinator to the view, so the next word is swapped into the page with JavaScript, without a reload.
**User experience:**
- **Before:** every lookup opens a blank or half-styled sheet first, then the definitions.
- **After:** from the second lookup on, the sheet opens with the page already set up, and only the definitions change.

### 3. Every line on screen is redrawn on every tap
**Lens:** Boundary (cost grows with the number of lines and characters)
`HookLineRow` takes an `onTap` closure, so SwiftUI can't tell that a row is unchanged. Picking a word changes `pick`, which re-runs the list's `ForEach`, and every visible row rebuilds its character views. Rows are now `Equatable` on `line`, `isLatest`, `font` and `pick` and use `.equatable()`, so a tap redraws two rows (the old highlight and the new one).
**User experience:** the highlight shows up sooner after a tap, and scrolling while lines arrive is smoother. No visible change otherwise.

### 4. CharFlow measures each character twice
**Lens:** Boundary
`sizeThatFits` and `placeSubviews` each called `arrange`, which measured every subview. The sizes are now cached in the Layout cache, which SwiftUI refreshes when the subviews change.
**User experience:** smoother scrolling through long backlogs. No visible change otherwise.

### 5. The status dot redraws every frame
**Lens:** Time
`withAnimation(.repeatForever) { pulse = true }` most likely kept SwiftUI's animation clock running for as long as the tab was open, even while not connected (the pulse flag stayed on). It's now `Image(systemName: "circle.fill").symbolEffect(.pulse, options: .repeating, isActive: connected)`, which runs in the system's animation layer and stops when you're not connected.
**User experience:** the dot pulses the same way. The phone does less work in the background of every tap.

### 6. A new word under a page opened from the previous one
**Lens:** State Machine
`HookResultsSheet` keeps `@State path` while it is presented. Tap a linked word in the definitions (a page is pushed), then tap another word in the VN line: `outcome` and `query` change, but the pushed page stays on top showing the old word.
**Fix:** `.onChange(of: query) { path = [] }`.
**User experience:**
- **Before:** you tap a new word and the sheet keeps showing the last word's page.
- **After:** the sheet goes back to its first page, on the new word.

### 7. Fast taps can land out of order
**Lens:** Time
`tap()` starts an unstructured Task that waits on a detached look-up. Two taps close together race, and the first can finish last (a cache miss against a cache hit). The fix counts taps (`tapCount`) and drops any answer that isn't for the latest tap.
**User experience:**
- **Before:** once in a while a quick second tap gets overruled by the first word.
- **After:** the word you touched last always wins.

### 8. A connection attempt per keystroke
**Lens:** Time
`settings.didSet` called `applyConnections()` on every change of `address`. Typing "192.168.0.237" made about 13 connections, each starting a retry loop, and the status pill flickered. Now an address change waits 0.7 s. Turning the switches on or off still applies at once.
**User experience:** the status settles once instead of flickering through "Il PC non risponde" while you type.

## Fragile Code

### F1. Clearing all lines left the sheet open
The sheet stayed up with the results of a line that no longer exists. It now closes.
### F2. Time stamp formatter without a fixed locale
`dateFormat = "HH:mm"` takes the user's locale. A fixed format should use `en_US_POSIX` (Apple QA1480), so it's set now. Diagnostics.swift already did this (OK, CANON).
### F3. One view per character
Each row creates one Text view and one tap gesture per character. Fine for VN lines (30–80 characters). A broken hook that sends a few thousand characters makes one very heavy row. Not changed: the fix would be one text with hit-testing by character (TextKit), a rewrite worth doing only if it shows up.

## Already Guarded (Reference)
- HookSocket: callbacks from a replaced connection are dropped by `generation`. Reading runs off the main thread since PR #9.
- HookerModel.receive: a catch-up is capped to the newest 1000 lines before clean-up.
- `.task(id: pick)`: a stale search is dropped with `Task.isCancelled`.
- Deleting the line whose word is open closes the sheet.
- scheduleSave: encodes off the main thread, and writes at once when the app goes to the background.
- HookInbox: one small request per connection, and slow clients are dropped after 10 s.

## Needs Human Review
- Editing a line (long-press › Modifica) while its word is open: the highlight indexes refer to the old text until the next tap. Harmless, and rare.
- Dead tap zones: the 9–14 pt of padding above and below each row isn't tappable, only the characters are. If taps "miss" between lines, the characters' hit area could be made taller.

## After You Fix These Findings
bug-echo ran on today's patterns. See the bug-echo section of the PR.
