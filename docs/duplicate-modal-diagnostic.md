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
