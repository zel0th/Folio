#!/usr/bin/env python3
"""Smoke-test the built macOS app against disposable books and preferences.

Runs the real executable without UI automation. A temporary bundle identifier
keeps AppKit/SwiftUI preferences separate from an installed Folio application;
FOLIO_DATA_DIRECTORY alone isolates only Folio's cache and backups.
"""

import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid


PROJECT_ROOT = Path(__file__).resolve().parents[1]


def book_snapshot(folder):
    """Include every file, so both changed books and new sidecars are detected."""
    return {
        str(path.relative_to(folder)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in sorted(folder.rglob("*"))
        if path.is_file()
    }


def stop_process(process):
    if process is None or process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=5)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=PROJECT_ROOT / "build/Folio.app")
    parser.add_argument("--fixtures", type=Path, default=PROJECT_ROOT / "build/Fixtures")
    parser.add_argument("--seconds", type=float, default=5.0)
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("The native Folio launch check requires macOS.")
    if not 1 <= args.seconds <= 30:
        parser.error("--seconds must be between 1 and 30.")
    app = args.app.resolve()
    if not (app / "Contents/MacOS/Folio").is_file():
        parser.error(f"Built Folio executable not found in {app}")
    fixtures = sorted(args.fixtures.resolve().glob("*.epub"))
    if not fixtures:
        parser.error("No generated fixtures found; run python3 Scripts/make-fixtures.py first.")

    with tempfile.TemporaryDirectory(prefix="folio-launch-smoke-") as temporary:
        root = Path(temporary)
        smoke_app = root / "Folio Smoke.app"
        shutil.copytree(app, smoke_app, symlinks=True)
        identifier = "com.zel0th.Folio.Smoke." + uuid.uuid4().hex
        info_path = smoke_app / "Contents/Info.plist"
        with info_path.open("rb") as stream:
            info = plistlib.load(stream)
        info["CFBundleIdentifier"] = identifier
        info["CFBundleDisplayName"] = "Folio Smoke"
        # The disposable app must not advertise itself as an EPUB handler.
        info.pop("CFBundleDocumentTypes", None)
        with info_path.open("wb") as stream:
            plistlib.dump(info, stream)
        subprocess.run(
            ["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(smoke_app)],
            check=True, timeout=60, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
        )

        books, data, home, temporary_files = (root / name for name in ("Books", "Data", "Home", "Tmp"))
        for folder in (books, data, home, temporary_files):
            folder.mkdir()
        for fixture in fixtures:
            shutil.copyfile(fixture, books / fixture.name)
        original_books = book_snapshot(books)
        environment = os.environ.copy()
        environment.update({
            "FOLIO_LIBRARY": str(books),
            "FOLIO_DATA_DIRECTORY": str(data),
            "CFFIXED_USER_HOME": str(home),
            "TMPDIR": str(temporary_files) + os.sep,
        })
        command = [
            str(smoke_app / "Contents/MacOS/Folio"),
            "-ApplePersistenceIgnoreState", "YES",
            "-NSQuitAlwaysKeepsWindows", "NO",
            "-NSShouldRestoreWindows", "NO",
            "-folio.language", "en",
            "-folio.appearance", "light",
        ]
        process = None
        try:
            log_path = root / "app.log"
            with log_path.open("wb") as log:
                process = subprocess.Popen(
                    command, cwd=root, env=environment, stdout=log,
                    stderr=subprocess.STDOUT, start_new_session=True,
                )
                try:
                    result = process.wait(timeout=args.seconds)
                except subprocess.TimeoutExpired:
                    result = None
                if result is not None:
                    details = log_path.read_bytes()[-8192:].decode("utf-8", errors="replace")
                    raise RuntimeError(f"Folio exited during startup (status {result}).\n{details}")
                stop_process(process)
            if book_snapshot(books) != original_books:
                raise RuntimeError("Startup modified a fixture EPUB or created a file beside the books.")
            cache_count = len(list((data / "Folio/Cache/LibraryCatalog").glob("*.plist")))
            if cache_count != 1:
                raise RuntimeError("The application did not finish indexing the isolated fixture library.")
            print(
                f"PASS: native Folio stayed alive for {args.seconds:g}s with {len(fixtures)} "
                f"fixture EPUBs; {cache_count} isolated catalog cache(s); "
                "books unchanged, no sidecars, process terminated and reaped."
            )
        finally:
            stop_process(process)
            # Some macOS releases may ignore CFFIXED_USER_HOME for preferences.
            # Delete only this run's unique, disposable domain, never Folio's.
            try:
                subprocess.run(
                    ["/usr/bin/defaults", "delete", identifier], env=environment,
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5,
                    check=False,
                )
            except (OSError, subprocess.TimeoutExpired):
                pass


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        sys.exit(1)
