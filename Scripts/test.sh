#!/bin/bash
set -euo pipefail

# Standalone regression runners support Macs with only Command Line Tools,
# whose SDK installation may not provide the XCTest framework.
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT="$PROJECT_ROOT/.build/regression"
export CLANG_MODULE_CACHE_PATH="$PROJECT_ROOT/.build/module-cache"
mkdir -p "$TEST_ROOT" "$CLANG_MODULE_CACHE_PATH"
cd "$PROJECT_ROOT"

swiftc -D FOLIO_STANDALONE_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I Sources/CZlib Sources/FolioCore/*.swift \
    Tests/FolioCoreTests/EPUBRegression.swift \
    Tests/FolioCoreTests/ZIPRegression.swift \
    Tests/FolioCoreTests/EPUBOptimizerRegression.swift \
    -o "$TEST_ROOT/core-tests"
"$TEST_ROOT/core-tests"

swiftc -D FOLIO_RENAME_STANDALONE_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I Sources/CZlib Sources/FolioCore/*.swift Tests/FolioCoreTests/ResourceRenameRegression.swift \
    -o "$TEST_ROOT/rename-tests"
"$TEST_ROOT/rename-tests"

swiftc -D FOLIO_DELETE_STANDALONE_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I Sources/CZlib Sources/FolioCore/*.swift Tests/FolioCoreTests/ResourceDeleteRegression.swift \
    -o "$TEST_ROOT/delete-tests"

swiftc -D FOLIO_REPAIR_STANDALONE_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I Sources/CZlib Sources/FolioCore/ZIPArchive.swift Sources/FolioCore/EPUBRepair.swift Tests/FolioCoreTests/EPUBRepairRegression.swift \
    -o "$TEST_ROOT/repair-core-tests"
"$TEST_ROOT/repair-core-tests" "$TEST_ROOT/repair-fixture.epub"
"$TEST_ROOT/delete-tests"

swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/Folio/WindowLifecycle.swift \
    Tests/Integration/WindowLifecycleRegression.swift -o "$TEST_ROOT/window-tests"
"$TEST_ROOT/window-tests"

swiftc -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/Folio/Views/LibraryBookNavigation.swift Tests/Integration/LibraryBookNavigationRegression.swift \
    -o "$TEST_ROOT/library-navigation-tests"
"$TEST_ROOT/library-navigation-tests"

swiftc -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/Folio/Views/LibrarySplitView.swift Tests/Integration/LibrarySplitRegression.swift \
    -o "$TEST_ROOT/library-split-tests"
FOLIO_SPLIT_DIAGNOSTICS=1 "$TEST_ROOT/library-split-tests"

swiftc -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/Folio/Views/ReaderDocumentBuilder.swift Tests/Integration/ReaderRegression.swift \
    -o "$TEST_ROOT/reader-tests"
"$TEST_ROOT/reader-tests"

swiftc -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/Folio/Views/ReaderDocumentBuilder.swift Sources/Folio/Views/PagedReaderDocumentBuilder.swift Sources/Folio/Views/PagedReaderCurlScript.swift \
    Tests/Integration/PagedReaderRegression.swift -o "$TEST_ROOT/paged-document-tests"
"$TEST_ROOT/paged-document-tests"

swiftc -D FOLIO_READER_WEBKIT_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/Folio/ReaderTextAnchor.swift Sources/Folio/Views/ReaderTextAnchorScript.swift \
    Sources/Folio/Views/ReaderDocumentBuilder.swift Sources/Folio/Views/EPUBContinuousReader.swift \
    Tests/Integration/ReaderWebKitRegression.swift -o "$TEST_ROOT/reader-webkit-tests"
"$TEST_ROOT/reader-webkit-tests"

swiftc -D FOLIO_PAGED_READER_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/Folio/ReaderTextAnchor.swift Sources/Folio/Views/ReaderTextAnchorScript.swift \
    Sources/Folio/Views/ReaderDocumentBuilder.swift Sources/Folio/Views/PagedReaderDocumentBuilder.swift Sources/Folio/Views/PagedReaderCurlScript.swift \
    Sources/Folio/Views/EPUBPagedReader.swift Tests/Integration/PagedReaderWebKitRegression.swift \
    -o "$TEST_ROOT/paged-reader-tests"
"$TEST_ROOT/paged-reader-tests"

swiftc -parse-as-library -D FOLIO_COVER_DOWNLOAD_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/Folio/Views/CoverImageDownload.swift Tests/Integration/CoverDownloadRegression.swift \
    -o "$TEST_ROOT/cover-download-tests"
"$TEST_ROOT/cover-download-tests"

swiftc -parse-as-library -D FOLIO_COVER_BROWSER_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/Folio/Views/CoverImageDownload.swift Sources/Folio/Views/CoverSearchSupport.swift \
    Sources/Folio/Views/CoverSearchBrowser.swift Tests/Integration/CoverBrowserRegression.swift \
    -o "$TEST_ROOT/cover-browser-tests"
"$TEST_ROOT/cover-browser-tests"

swiftc -D FOLIO_SYNTAX_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/Folio/Views/SourceLineIndex.swift Sources/Folio/Views/SyntaxHighlighter.swift Tests/Integration/SyntaxRegression.swift \
    -o "$TEST_ROOT/syntax-tests"
"$TEST_ROOT/syntax-tests"

swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/Folio/Localization.swift \
    Sources/Folio/AppPreferences.swift Tests/Integration/LocalizationRegression.swift \
    -o "$TEST_ROOT/localization-tests"
"$TEST_ROOT/localization-tests"

swiftc -emit-library -emit-module -module-name FolioCore \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" -I Sources/CZlib \
    Sources/FolioCore/*.swift -o "$TEST_ROOT/libFolioCore.dylib" \
    -emit-module-path "$TEST_ROOT/FolioCore.swiftmodule"
swiftc -D FOLIO_METADATA_SMOKE -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" \
    Sources/FolioMetadata/*.swift Tests/FolioMetadataTests/MetadataSmoke.swift \
    -o "$TEST_ROOT/metadata-tests"
"$TEST_ROOT/metadata-tests"

swiftc -emit-library -emit-module -module-name FolioMetadata \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" -I "$TEST_ROOT" -I Sources/CZlib \
    -L "$TEST_ROOT" -lFolioCore -Xlinker -rpath -Xlinker "$TEST_ROOT" \
    Sources/FolioMetadata/*.swift -o "$TEST_ROOT/libFolioMetadata.dylib" \
    -emit-module-path "$TEST_ROOT/FolioMetadata.swiftmodule"
swiftc -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore -lFolioMetadata \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" \
    Sources/Folio/ReaderTextAnchor.swift Sources/Folio/ReadingPositionFile.swift \
    Sources/Folio/Localization.swift Sources/Folio/LibraryCatalogCache.swift Sources/Folio/LibraryStore.swift Sources/Folio/LibraryValidation.swift Sources/Folio/EPUBCheckProcess.swift Sources/Folio/EPUBCheck.swift Sources/Folio/LibraryRepair.swift Sources/Folio/LibraryTextSearch.swift Sources/Folio/AnnotationMarkdownExport.swift Sources/Folio/LibraryMaintenance.swift Sources/Folio/Views/LibraryTree.swift \
    Tests/Integration/LibraryRegression.swift Tests/Integration/ReadingPositionRegression.swift Tests/Integration/LibraryMaintenanceRegression.swift Tests/Integration/TextSearchExportRegression.swift \
    -o "$TEST_ROOT/library-tests"
python3 Scripts/make-fixtures.py
"$TEST_ROOT/library-tests" "$PROJECT_ROOT/build/Fixtures"

swiftc -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" Sources/Folio/LibraryCatalogCache.swift \
    Tests/Integration/LibraryCacheRegression.swift -o "$TEST_ROOT/cache-tests"
"$TEST_ROOT/cache-tests" "$PROJECT_ROOT/build/Fixtures"

swiftc -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" Sources/Folio/LibraryValidation.swift \
    Tests/Integration/LibraryValidationRegression.swift -o "$TEST_ROOT/validation-tests"
"$TEST_ROOT/validation-tests" "$PROJECT_ROOT/build/Fixtures"

# Exercise the actual application views in native SwiftUI windows. The test
# supplies its own @main App, so exclude only the normal application entry point.
LAYOUT_SOURCES=()
for source in Sources/Folio/*.swift Sources/Folio/Views/*.swift; do
    if [[ "$source" != "Sources/Folio/FolioApp.swift" ]]; then
        LAYOUT_SOURCES+=("$source")
    fi
done
swiftc -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore -lFolioMetadata \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" \
    -D FOLIO_NATIVE_DUPLICATE_QA "${LAYOUT_SOURCES[@]}" Tests/Integration/LayoutRegression.swift \
    -o "$TEST_ROOT/layout-tests"

swiftc -parse-as-library -D FOLIO_RESUME_TESTS -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore -lFolioMetadata \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" \
    "${LAYOUT_SOURCES[@]}" Tests/Integration/ReaderResumeRegression.swift \
    -o "$TEST_ROOT/reader-resume-tests"
python3 Scripts/test-reader-resume.py "$TEST_ROOT/reader-resume-tests" "$PROJECT_ROOT/build/Fixtures"

# Set preference and temporary-file roots before SwiftUI or Foundation starts.
# The runner copies fixtures again and checks that its EPUBs remain unchanged.
LAYOUT_TEST_DIRECTORY="$(mktemp -d "${TMPDIR:-/tmp}/folio-layout-run.XXXXXX")"
trap 'rm -rf "$LAYOUT_TEST_DIRECTORY"' EXIT
mkdir -p "$LAYOUT_TEST_DIRECTORY/Home" "$LAYOUT_TEST_DIRECTORY/Tmp"
CFFIXED_USER_HOME="$LAYOUT_TEST_DIRECTORY/Home" \
    TMPDIR="$LAYOUT_TEST_DIRECTORY/Tmp/" \
    python3 - "$TEST_ROOT/layout-tests" "$PROJECT_ROOT/build/Fixtures" "$LAYOUT_TEST_DIRECTORY" <<'PY'
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import threading
import uuid

source, fixtures, root = map(Path, sys.argv[1:])
app = root / "Folio Layout Regression.app"
contents = app / "Contents"
executable = contents / "MacOS" / "layout-tests"
executable.parent.mkdir(parents=True)
shutil.copy2(source, executable)
identifier = "com.zel0th.Folio.LayoutTests." + uuid.uuid4().hex
with (contents / "Info.plist").open("wb") as stream:
    plistlib.dump({
        "CFBundleIdentifier": identifier,
        "CFBundleName": "Folio Layout Regression",
        "CFBundleDisplayName": "Folio Layout Regression",
        "CFBundleExecutable": executable.name,
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": "1",
        "CFBundleShortVersionString": "1.0",
        "LSMinimumSystemVersion": "14.0",
        "NSPrincipalClass": "NSApplication",
        "NSHighResolutionCapable": True,
    }, stream)

# Keep the existing absolute regression-dylib rpath. Packaging supplies the
# normal AppKit/SwiftUI launch context without changing application sources.
subprocess.run(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(app)],
               check=True, timeout=60)
print("START layout regression: launching disposable application bundle", flush=True)
environment = os.environ.copy()
environment["FOLIO_LAYOUT_FIXTURES"] = str(fixtures)
try:
    # Preserve every stdout/stderr line. AppKit 26 previously warned three
    # times when the multi-window layout test entered tree mode, while still
    # exiting zero. Refuse that exact warning (future assert), not unrelated
    # OS diagnostics, and keep streaming output for normal CI observability.
    warning = "Application performed a reentrant operation in its NSTableView delegate."
    warnings = []
    command = [
        str(executable),
        "-ApplePersistenceIgnoreState", "YES",
        "-NSQuitAlwaysKeepsWindows", "NO",
        "-NSShouldRestoreWindows", "NO",
    ]
    with subprocess.Popen(command, env=environment, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, errors="replace", bufsize=1) as process:
        def stream_output():
            for line in process.stdout:
                sys.stdout.write(line)
                sys.stdout.flush()
                if warning in line:
                    warnings.append(line.rstrip())
        reader = threading.Thread(target=stream_output, daemon=True)
        reader.start()
        try:
            status = process.wait(timeout=180)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
            raise
        finally:
            reader.join(timeout=5)
        if reader.is_alive():
            raise RuntimeError("Layout log reader did not finish")
        if status != 0:
            raise subprocess.CalledProcessError(status, command)
    if warnings:
        print(f"FAIL layout regression: {len(warnings)} AppKit NSTableView reentrancy warnings", file=sys.stderr, flush=True)
        sys.exit(1)
    print("PASS layout regression: no AppKit NSTableView reentrancy warning", flush=True)
except subprocess.TimeoutExpired:
    print("FAIL layout regression: external 180-second process timeout", file=sys.stderr, flush=True)
    sys.exit(2)
except subprocess.CalledProcessError as error:
    print(f"FAIL layout regression: process exited with status {error.returncode}", file=sys.stderr, flush=True)
    sys.exit(error.returncode if error.returncode > 0 else 1)
finally:
    # Clean only this run's unique domain if macOS ignored CFFIXED_USER_HOME.
    try:
        subprocess.run(["/usr/bin/defaults", "delete", identifier],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       check=False, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        pass
PY
