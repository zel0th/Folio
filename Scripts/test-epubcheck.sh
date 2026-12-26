#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TEST_ROOT="$ROOT/.build/regression"
# Run against the actual signed bundle, not a system-installed Java or development JDK.
test -x "$ROOT/build/Folio.app/Contents/Resources/EPUBCheck/bin/epubcheck"
swiftc -D FOLIO_EPUBCHECK_TESTS -parse-as-library -module-cache-path "$ROOT/.build/module-cache" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" \
    Sources/Folio/LibraryValidation.swift Sources/Folio/EPUBCheck.swift \
    Tests/Integration/EPUBCheckRegression.swift -o "$TEST_ROOT/epubcheck-tests"
JAVA_TOOL_OPTIONS='-THIS_MUST_NOT_REACH_JAVA' CLASSPATH='/nonexistent' \
    "$TEST_ROOT/epubcheck-tests" "$ROOT/build/Folio.app/Contents/Resources" "$ROOT/build/Fixtures"
