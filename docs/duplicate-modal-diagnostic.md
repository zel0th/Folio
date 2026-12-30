# Duplicate modal hang diagnostic (not a release)

User-observed Folio 0.4.12 (build 19) hung with completed empty duplicate search
over grouped cover library (300 books, selected inspector). The targeted 2s
sample showed all 156 main-thread samples in NSApplication accessibilityHitTest →
NSHostingView → SwiftUI AccessibilityCore → ViewGraph.accessibilityNodes →
PairPreferenceCombiner / DynamicPreferenceCombiner → AttributeGraph
UpdateStack/print_cycle. The process used ~100% one core for minutes;
no formatting/hash scan frames. Do not infer the specific view from system frames.

The existing native regression presented DuplicateBooksView in a detached NSWindow
and the paginated results in another detached test window; neither tests the
actual LibraryView .sheet(item:) over a grouped library. The empty result is only
a ContentUnavailableView with flexible frame. The first focused diagnostic
candidate simplifies ONLY that empty result to static accessible image+text;
pagination, hash scanning, cancellation, stale-catalog rules and presentation
remain unchanged. It is a hypothesis, not a proven fix.

Scripts/probe-duplicate-modal.py builds exact 0.4.12 (c9c71b2206aedfdd07110fa36dea98587dc08bb6) and this
candidate separately, swapping only LibraryMaintenanceView. Common production
Folio sources/entry point are identical; two test-only hooks are injected into
temporary copies to present the actual .sheet and expose its actual model
without global UI input. On hosted macOS 27 it creates 300 synthetic EPUB
files with unique covers, checks normal catalog and grouped cover selection,
opens actual attached duplicate sheet, waits for successful empty result, invokes
NSApplication AX hit-test at center and controls, uses local mouse events for
Repeat and Close, and checks main runloop, library selection and fixture bytes.
The probe captures its own synthetic grouped library and empty sheet before AX,
and the library after successful Close, using WindowServer capture of specific
fixture window IDs. Screenshots are supplementary: a hosted capture failure is
reported separately (including missing expected filenames), never used to skip
or pass the actual AX/Repeat/Close gate. External watchdog recognizes a timeout only after explicit AX_BEGIN phase;
does not access any real library or installed app.

Gate: only a reproduced baseline empty AX timeout and successful after on same
fixture/host provides focused evidence. If both pass, baseline did not reproduce:
do not claim repair. If candidate fails, keep full diagnostic output and isolate
real native-sheet vs shared SwiftUI presentation graph as next hypothesis. 
No release or substantive changes to 0.4.12/thumbnail branch. Native run not yet
performed. If confirmed, run existing full native regression and package separately.


## Second diagnostic: exact baseline, real external hits

The first A/B artifact verified completion of both variants; baseline not reproduced.
Observed synthetic screenshot was 1024×712, English and the code discarded every
in-process AX result. The user incident had logical WindowServer 1710×1072,
790×580 attached modal, Russian, backing scale 2x (3420×2144 parent screenshot).
This is a concrete test fidelity gap, not proof that size/language or DPI caused
the cycle. Production view is reverted to exact 0.4.12. No speculative fix.
Two fresh isolated synthetic runs request large-RU and compact-EN window sizes,
bounded by the naturally available hosted screen; record actual size, backing
scale and effective locale, do not change display settings. 
The test validates AXStaticText and AXButton role, label/identifier of actual
empty status and Repeat/Close, checks only hit and up to three parents, and
performs spaced passes before/after a real local repeat click. External
A separately recorded AX trust preflight runs before launching any fixture.
AXUIElement client verifies synthetic bundle/PID, AX trust without prompt,
and returned element PID/role/identity. Permission unavailable or unverified
targets remain explicit blockers; no TCC modification, no user app access.
Fixture main-actor heartbeat must stall for external AX hangs; only fixture
process sampled, require matching accessibilityHitTest/AttributeGraph/print_cycle
stack to call baseline reproduced. Screenshots optional supplemental evidence.
Even a reproduced baseline is a diagnostic finding, not a release candidate.
