# 300-cover native library benchmark (post-formatter)

Status: fixture generator and protocol only; no native run, no measured GUI improvement.
The earlier ImageIO-only test verifies cache semantics. Existing LibraryCacheRegression also
copies a sample EPUB 30 times, so the catalog can deduplicate identical covers. This protocol
adds a separate realistic *unique-cover* workload; retain existing regressions.

## Isolate the actual delta and data

- After 0.4.12 formatter release, take its exact tested source commit as baseline.
  Cherry-pick only the cover-rendering patch `9f4edbe5114b34351635aaa678504d76ac6849e8` (or rebase with identical
  cover changes), then this fixture/docs commit. Compare both compiled Release binaries against
  the same toolchain and dependencies; record full source hashes, executable SHA-256, OS/build,
  hardware, backing scale, window frame, zoom, and fixture manifest. No formatter or unrelated
  feature changes between A and B. The docs/fixture alone do not change behavior.
- Use the same disposable local macOS test account or unique test bundle IDs and independent
  temporary paths. Follow Scripts/smoke-app.py for copying the bundle, unique CFBundleIdentifier,
  signature verification/re-signing disposable copies, FOLIO_LIBRARY and FOLIO_DATA_DIRECTORY.
  FOLIO_DATA_DIRECTORY alone does NOT isolate standard preferences. Never open, edit or scan
  the real library, use user preferences, or record user files. No OS cache purges or settings changes.
- Generator requires Python 3 and Pillow already present in a controlled disposable environment.
  Run once, not once per sample:
  `python3 Scripts/make-thumbnail-perf-fixtures.py /path/to/disposable-root/fixture-set`
  Parent directory must exist, generated destination must not. It contains library/ with 300
  covers plus changes/ and manifest.json; never open the parent as a library. Verify count,
  unique JPEG hashes, and sizes with manifest. Validate sample EPUBs with project's existing
  validator, verify entire library's catalog count. Keep the exact generated fixture set for A/B
  (paired copies; compression bytes may differ across Pillow versions). No external inputs.
- Clone the generated library twice into disposable A/B paths. Seed each catalog by launching,
  waiting until scan complete and verifying index count (300 distinct local EPUBs), 300 unique
  expected cover images that may be normalized by catalog. Quit ONLY the test processes cleanly.
  To isolate decode/render, each measurement starts from an already-built on-disk catalog and a
  new process; preserve catalog and thumbnails across repeated runs. Warm file-system caches
  by reading each catalog/thumbnail file once outside timed interval for each trial. This is
  *cold decoded cover / warm disk*, not a cold OS-cache claim. Ensure no file changes before trials.

## Paired UI workload (native GUI, 2x Retina)

- Use real A/B application UI on same stable display/window size, same toolbar/inspector and
  zoom controls; keep focus and sorting identical. Confirm actual backing scale (2x on Retina,
  not merely a doubled screenshot). If hosted GUI is 1x, document that limitation; do not label
  it Retina. Verify actual physical bucket target with side 49pt x 2 = 98px ->128 at row size;
  measure zoom just below/above bucket boundaries for the grid. On a second 1x display run only
  if naturally available. Do not change user's system preferences.
- Record 5 paired trials, alternate A/B order to reduce drift; each starts new test process,
  300 cached entries and same window state. Baseline is original cover rendering + same formatter.
  One unmeasured training pass to fix scroll pacing.
- Trial phases with explicit timestamp markers and screen recording (synthetic only):
  1. Start app into all-books list/grid, from fresh process with warmed disk. Record time
     from catalog ready to first visible covers settled (no placeholders/wrong images) and
     stable 15s interval. Separate total launch and scan from visible cover timing.
  2. Grid default zoom, scroll fast top->bottom in a fixed 8 seconds (e.g. constant-rate
     wheel injection, predetermined scroll trace). Reverse same trace 8s; repeat 3 times
     with 2s pause between sweeps. Verify first/middle/last thumbnail markers against
     expected manifest geometry. Record actual scroll distances/duration; reject runs that
     fail to travel the whole list or follow different traces.
  3. Grid maximum available zoom with same sweeps; zoom across 128/256/512/768 bucket
     boundaries in fixed order when applicable. Check no blur attributable to insufficient
     physical pixels or stale size. Test smaller zoom again, scroll back.
  4. List mode same sweep protocol. Select first, middle and last fixture by exact name
     at each direction reversal, toggle inspector and reopen same selection. Cover must
     match in inspector and row; ratio not distorted for landscape/square/portrait.
     Sort title ascending/descending and filter a synthetic series; return to all 300.
  5. Let settle 20s, inspector closed, report memory without artificially clearing caches.
- Track scrolling hitches with Instruments Animation Hitches or a reproducible display/frame-time
  trace if supported by the runner; use same tool/settings for both; report frame interval
  p50/p95/p99 and count/duration above 2× display frame period. If native hitch instrumentation
  unavailable, report this explicitly (screen recording/manual observation qualitative only).
  Report first-cover latency, wall duration, CPU user+system time and CPU time per phase; sample
  physical footprint and RSS separately at 0.5–1s intervals via proc_pid_rusage and record maximum
  sample and settled median, not OS-internal allocation peak. Compare process lifetime peak
  if instrumentation provides it. Distinguish renderer-owned 12 MiB/96 entries from OS/SwiftUI/
  compressed cache retained memory and process RSS. Do not infer actual memory reduction from
  theoretical pixel bytes. Record any profiler overhead; do not compare instrumented A vs
  uninstrumented B. Report medians and range per trial. No user-visible app performance claims
  without paired verified evidence.

## Correctness / invalidation (separate from timings)

- Expect original 300 independent JPEG content hashes; test each generated ZIP CRC/mimetype
  order and sample EPUB compliance before timing. Save hashes of the original synthetic books.
- In fresh disposable copies for correctness only, initially select and display Fixture-151.
  Copy changes/Fixture-151.epub to a temporary sibling and atomically replace the synthetic
  library's original only (same name / same identifier / same metadata / deliberately new
  pixels); use refresh; assert old fingerprint not used and list/grid/inspector show contrasting
  cover. Check cached thumbnail URL new content hash (not old path), both current bucket and
  subsequent zoom. For count below 151 use manifest replacement.index. Do not edit catalog files
  externally. Verify EPUB archive hash matches manifest replacement.
- Delete the disposable fixture indicated by manifest.delete_index (normally Fixture-249);
  refresh; expect 299 books, no ghost image/selection, other 299 entries unaltered. Restore it
  from pristine fixture; refresh and verify 300. Repeat sort and filter and re-open prior row.
  Verify no files beyond intended replacement/deletion changed by comparing manifest SHA-256.
- Run LibraryCacheRegression and existing library/list/reader test suite.
  Confirm generated fixtures are never committed as files, only this generator.
- Guardrails: retain same stable content-addressed URL + physical size bucket keys, privacy,
  bounded main-actor LRU (<=12 MiB/96 entries); any native instrumentation of cache stats should be
  identical when available or recorded separately. If cold misses measurably hitch, profile
  ImageIO decode and SwiftUI body before proposing asynchronous decode/prefetch. Keep cancellation,
  generation-specific keys, placeholder correctness, LRU memory limits, and replacement/deletion
  behavior. No asynchronous change or new background worker in this candidate.
