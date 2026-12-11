#!/usr/bin/env python3
"""Run the real Folio reader in independent processes against one disposable EPUB."""
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid
import zipfile


def make_book(fixture, destination):
    # Every visible phrase has a known ordinal. Both reader layouts must ignore
    # the hidden text and count UTF-16 units across the inline markup.
    paragraphs = "".join(
        f'<p data-line="{i}"><span hidden="hidden">СКРЫТО</span>'
        f'Отрывок {i:03d}. На закате 🌅 <em>летний ветер</em> стихает. '
        f'У берега видны <strong>огни причала № {i:03d}</strong>. '
        f'<span style="display:none">ЛИШНЕЕ</span>Лодка плавно поворачивает '
        f'к острову, а вдали уже слышны голоса. Конец отрывка {i:03d}.</p>'
        for i in range(180)
    )
    chapter = ('<html xmlns="http://www.w3.org/1999/xhtml" lang="ru">'
               '<head><title>Кириллица</title></head><body>'
               + paragraphs + '</body></html>')
    with zipfile.ZipFile(fixture) as source, zipfile.ZipFile(destination, "w") as book:
        for entry in source.infolist():
            content = chapter.encode() if entry.filename == "EPUB/chapter.xhtml" else source.read(entry)
            book.writestr(entry, content)


def run(runner, fixtures, root):
    app = root / "Folio Reader Regression.app"
    executable = app / "Contents/MacOS/reader-resume-tests"
    executable.parent.mkdir(parents=True)
    shutil.copy2(runner, executable)
    identifier = "com.zel0th.Folio.ReaderResumeTests." + uuid.uuid4().hex
    with (app / "Contents/Info.plist").open("wb") as stream:
        plistlib.dump(dict(CFBundleIdentifier=identifier, CFBundleName="Folio Reader Regression",
                           CFBundleExecutable=executable.name, CFBundlePackageType="APPL",
                           CFBundleVersion="1", NSPrincipalClass="NSApplication"), stream)
    subprocess.run(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(app)], check=True, timeout=60)
    books, data, home, tmp = (root / name for name in ("Books", "Data", "Home", "Tmp"))
    for directory in (books, data, home, tmp):
        directory.mkdir()
    book = books / "Дневник чтения.epub"
    make_book(fixtures / "Анна Лесная_Тихий свет.epub", book)
    original = book.read_bytes()
    environment = dict(os.environ, FOLIO_LIBRARY=str(books), FOLIO_DATA_DIRECTORY=str(data),
                       CFFIXED_USER_HOME=str(home), TMPDIR=str(tmp) + os.sep,
                       FOLIO_TEST_BOOK=str(book), FOLIO_TEST_EXPECTED=str(root / "expected.json"))
    try:
        for phase in ("write", "continuous", "paged"):
            print(f"Launching disposable reader for {phase}", flush=True)
            environment["FOLIO_TEST_PHASE"] = phase
            subprocess.run([str(executable), "-ApplePersistenceIgnoreState", "YES",
                            "-NSQuitAlwaysKeepsWindows", "NO", "-NSShouldRestoreWindows", "NO"],
                           cwd=root, env=environment, check=True, timeout=90)
            if list(books.iterdir()) != [book] or book.read_bytes() != original:
                raise RuntimeError("Reader changed the EPUB or created a sidecar")
        print("PASS reader resume across three processes, unchanged EPUB, no sidecars", flush=True)
    finally:
        try:
            subprocess.run(["/usr/bin/defaults", "delete", identifier], env=environment, timeout=5,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        except (OSError, subprocess.TimeoutExpired):
            pass


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="folio-reader-resume-") as directory:
        run(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), Path(directory))
