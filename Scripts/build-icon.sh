#!/bin/bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICONSET="$PROJECT_ROOT/build/AppIcon.iconset"
mkdir -p "$ICONSET" "$PROJECT_ROOT/.build/module-cache"
xcrun swift -module-cache-path "$PROJECT_ROOT/.build/module-cache" "$PROJECT_ROOT/Scripts/draw-icon.swift" "$ICONSET"
if ! iconutil -c icns "$ICONSET" -o "$PROJECT_ROOT/Resources/AppIcon.icns"; then
    # Some Command Line Tools installations reject valid iconsets. ICNS supports
    # the same PNG representations directly; retain a deterministic fallback.
    python3 "$PROJECT_ROOT/Scripts/pack-icns.py" "$ICONSET" "$PROJECT_ROOT/Resources/AppIcon.icns"
fi
