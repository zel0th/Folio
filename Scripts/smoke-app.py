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
import unicodedata
import uuid


PROJECT_ROOT = Path(__file__).resolve().parents[1]


def snapshot(folder):
    """Include every file, so both changed books and new sidecars are detected."""
    return {
        str(path.relative_to(folder)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in sorted(folder.rglob("*"))
        if path.is_file()
    }


def stop_process(process):
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=5)


def launch(stage, command, environment, root, seconds):
    log_path = root / "app.log"
    with log_path.open("wb") as log:
        process = subprocess.Popen(
            command, cwd=root, env=environment, stdout=log,
            stderr=subprocess.STDOUT, start_new_session=True,
        )
        try:
            result = process.wait(timeout=seconds)
        except subprocess.TimeoutExpired:
            return
        finally:
            stop_process(process)
    details = log_path.read_bytes()[-8192:].decode("utf-8", errors="replace")
    raise RuntimeError(f"Folio exited during {stage} (status {result}).\n{details}")


def check_catalog(cache, books, expected_names):
    indexes = list(cache.glob("*.plist"))
    if len(indexes) != 1:
        raise RuntimeError(f"Expected a single catalog index, found {len(indexes)}.")
    with indexes[0].open("rb") as stream:
        catalog = plistlib.load(stream)
    entries = catalog.get("entries")
    def names(values):
        return {unicodedata.normalize("NFC", name) for name in values}

    if (Path(catalog.get("folderPath", "")).resolve() != books.resolve() or not isinstance(entries, dict)
            or names(entries) != names(expected_names)):
        raise RuntimeError(f"Expected the catalog for {books} to contain {len(expected_names)} books.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=PROJECT_ROOT / "build/Folio.app")
    parser.add_argument("--fixtures", type=Path, default=PROJECT_ROOT / "build/Fixtures")
    parser.add_argument("--seconds", type=float, default=5.0, help="Time to observe each launch.")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("The native Folio launch check requires macOS.")
    if not 1 <= args.seconds <= 30:
        parser.error("--seconds must be between 1 and 30.")
    app = args.app.resolve()
    if not (app / "Contents/MacOS/Folio").is_file():
        parser.error(f"Built Folio executable not found in {app}")
    # Measure the release executable before the disposable copy is re-signed.
    executable = app / "Contents/MacOS/Folio"
    print("Folio executable SHA-256", hashlib.sha256(executable.read_bytes()).hexdigest(), flush=True)
    fixtures = sorted(args.fixtures.resolve().glob("*.epub"))
    if not fixtures:
        parser.error("No generated fixtures found; run python3 Scripts/make-fixtures.py first.")

    with tempfile.TemporaryDirectory(prefix="folio-launch-smoke-") as temporary:
        root = Path(temporary).resolve()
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
        original_books = snapshot(books)
        cache = data / "Folio/Cache/LibraryCatalog"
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
        try:
            launch("initial startup", command, environment, root, args.seconds)
            check_catalog(cache, books, original_books)
            if snapshot(books) != original_books:
                raise RuntimeError("Startup modified a fixture EPUB or created a file beside the books.")
            original_cache = snapshot(cache)

            # Simulate the saved path of an unplugged volume in the disposable
            # app's argument domain. Only the copied books ever move.
            del environment["FOLIO_LIBRARY"]
            command.extend(["-libraryFolderPath", str(books), "-libraryBookmark", ""])
            disconnected = root / "Disconnected"
            books.rename(disconnected)
            launch("offline startup", command, environment, root, args.seconds)
            if books.exists() or snapshot(cache) != original_cache:
                raise RuntimeError("Offline startup recreated the folder or altered the catalog or covers.")

            # A successful listing of an empty folder *does* confirm removal.
            books.mkdir()
            launch("empty library startup", command, environment, root, args.seconds)
            check_catalog(cache, books, {})
            books.rmdir()
            disconnected.rename(books)
            launch("reconnected startup", command, environment, root, args.seconds)
            check_catalog(cache, books, original_books)
            if snapshot(books) != original_books:
                raise RuntimeError("A relaunch modified the fixture books or created sidecars.")
            print(
                f"PASS: four native Folio launches ({args.seconds:g}s each), "
                f"{len(fixtures)} fixture EPUBs, offline cache preserved, "
                "empty folder and reconnect indexed, books unchanged, no sidecars."
            )
        finally:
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
    except (OSError, RuntimeError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        sys.exit(1)
