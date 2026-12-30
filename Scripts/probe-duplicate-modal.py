#!/usr/bin/env python3
"""A/B native Folio duplicate modal probe, on synthetic files only.

Compiles the exact released presentation and the focused candidate with the
same test-only hooks. No actual library, external accessibility permission,
global events, credentials, or network. Run solely on an isolated macOS
hosted runner, never in the owner's active app session.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import uuid
import zipfile
import zlib

ROOT = Path(__file__).resolve().parent.parent
BASE = "c9c71b2206aedfdd07110fa36dea98587dc08bb6"
VIEW = "Sources/Folio/Views/LibraryMaintenanceView.swift"
LIBRARY = "Sources/Folio/Views/LibraryView.swift"
APP = "Sources/Folio/FolioApp.swift"


def base_file(path):
    return subprocess.check_output(["git", "show", f"{BASE}:{path}"], cwd=ROOT).decode()


def replace_once(source, before, after):
    if source.count(before) != 1:
        raise RuntimeError(f"Probe hook drift: {before[:80]!r}")
    return source.replace(before, after)


def inject_hooks(folder):
    # The normal real Folio scene and normal sheet presentation are used.
    # Both executables receive identical two tiny entry/model hooks in *copies*.
    for name in (LIBRARY, APP):
        source = (ROOT / name).read_text()
        if source != base_file(name):
            raise RuntimeError(f"Unrelated presentation delta in {name}")
        if name == LIBRARY:
            source = replace_once(source,
                "DuplicateBooksView(books: store.books, reveal: store.reveal, onClose: { maintenance = nil },",
                "DuplicateBooksView(books: store.books, reveal: store.reveal, onClose: { maintenance = nil }, model: DuplicateModalProbeBridge.model,")
            source = replace_once(source,
                ".onAppear { grouping.observe(store); updateRecent(); validation.select(store.selection) }",
                ".onAppear { grouping.observe(store); updateRecent(); validation.select(store.selection) }\n"
                "        .onReceive(NotificationCenter.default.publisher(for: DuplicateModalProbeBridge.present)) { _ in maintenance = .duplicates }")
        else:
            source = replace_once(source,
                "if let request = initialRequest { store.openDocument(request) }",
                "if let request = initialRequest { store.openDocument(request) }\n"
                "            else { DuplicateModalProbeBridge.start(store: store) }")
        (folder / Path(name).name).write_text(source)


def png(index):
    w, h = (112, 168) if index % 2 else (144, 104)
    color = (30 + index % 170, 75 + (index * 7) % 150, 35 + (index * 13) % 190)
    marker = (235, 211, 120)
    rows = bytearray()
    for y in range(h):
        rows.append(0)
        for x in range(w):
            # Encodes the full independent cover ID even if colors repeat.
            bit = min(8, x * 9 // w)
            rows.extend(marker if h // 3 < y < 2 * h // 3 and (index >> bit) & 1 else color)
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w,h,8,2,0,0,0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def fixtures(folder):
    folder.mkdir()
    covers = set()
    for i in range(1,301):
        data = png(i); covers.add(hashlib.sha256(data).hexdigest())
        title = f"Fixture {i:03d}"
        opf = f'''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">urn:folio:duplicate-modal:{i}</dc:identifier>
<dc:title>{title}</dc:title><dc:creator>Fixture author {(i-1)//10+1:02d}</dc:creator><dc:language>en</dc:language>
<meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
<meta property="belongs-to-collection" id="series">Fixture series {(i-1)//5+1:02d}</meta>
<meta refines="#series" property="collection-type">series</meta><meta refines="#series" property="group-position">{(i-1)%5+1}</meta></metadata>
<manifest><item id="cover" href="cover.png" media-type="image/png" properties="cover-image"/>
<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest>
<spine><itemref idref="chapter"/></spine></package>'''
        nav = f'''<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body><nav epub:type="toc"><ol><li><a href="chapter.xhtml">{title}</a></li></ol></nav></body></html>'''
        chapter = f'''<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head><body><h1>{title}</h1><p>Generated test fixture.</p></body></html>'''
        container = '''<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="EPUB/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>'''
        with zipfile.ZipFile(folder/f"Fixture-{i:03d}.epub", "x") as archive:
            archive.writestr("mimetype",b"application/epub+zip",compress_type=zipfile.ZIP_STORED)
            for path, body in [("META-INF/container.xml",container),("EPUB/book.opf",opf),("EPUB/nav.xhtml",nav),("EPUB/chapter.xhtml",chapter),("EPUB/cover.png",data)]:
                archive.writestr(path, body, compress_type=zipfile.ZIP_DEFLATED)
    if len(covers) != 300:
        raise RuntimeError("Synthetic covers are not distinct")


def hashes(folder):
    return {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(folder.glob("*.epub"))}


def compile_probe(work, mode):
    app = work / (mode + ".app")
    contents = app / "Contents"
    exe = contents / "MacOS" / "FolioProbe"
    exe.parent.mkdir(parents=True)
    identifier = "com.zel0th.Folio.DuplicateModalProbe." + uuid.uuid4().hex
    with (contents / "Info.plist").open("wb") as stream:
        plistlib.dump({"CFBundleIdentifier":identifier,"CFBundleName":"Folio Duplicate Modal Probe",
            "CFBundleExecutable":exe.name,"CFBundlePackageType":"APPL","CFBundleVersion":"1",
            "CFBundleShortVersionString":"1.0","LSMinimumSystemVersion":"27.0",
            "NSPrincipalClass":"NSApplication","NSHighResolutionCapable":True},stream)
    paths = sorted((ROOT/"Sources/Folio").glob("*.swift")) + sorted((ROOT/"Sources/Folio/Views").glob("*.swift"))
    excluded = {ROOT/LIBRARY, ROOT/APP, ROOT/VIEW}
    sources = [str(path) for path in paths if path not in excluded]
    oldview = work / "BeforeLibraryMaintenanceView.swift"
    if mode == "before":
        oldview.write_text(base_file(VIEW))
    selected_view = oldview if mode == "before" else ROOT/VIEW
    modules = work/"modules"
    cache = work/"cache"
    cmd = ["swiftc","-parse-as-library","-module-cache-path",str(cache),
           "-I",str(modules),"-I",str(ROOT/"Sources/CZlib"),"-L",str(modules),"-lFolioCore","-lFolioMetadata",
           "-Xlinker","-rpath","-Xlinker",str(modules),*sources,str(work/"LibraryView.swift"),
           str(work/"FolioApp.swift"),str(selected_view),str(ROOT/"Tests/Integration/DuplicateModalProbe.swift"),"-o",str(exe)]
    subprocess.run(cmd, check=True,timeout=600)
    subprocess.run(["codesign","--force","--deep","--sign","-",str(app)],check=True,timeout=60)
    return exe, identifier


def build_modules(work):
    modules=work/"modules"; modules.mkdir()
    cache=work/"cache"; cache.mkdir()
    common=["swiftc","-emit-library","-emit-module","-module-cache-path",str(cache),"-I",str(ROOT/"Sources/CZlib")]
    subprocess.run(common+["-module-name","FolioCore",*[str(x) for x in sorted((ROOT/"Sources/FolioCore").glob("*.swift"))],
        "-o",str(modules/"libFolioCore.dylib"),"-emit-module-path",str(modules/"FolioCore.swiftmodule")],check=True,timeout=300)
    subprocess.run(common+["-module-name","FolioMetadata","-I",str(modules),"-L",str(modules),"-lFolioCore",
        "-Xlinker","-rpath","-Xlinker",str(modules),*[str(x) for x in sorted((ROOT/"Sources/FolioMetadata").glob("*.swift"))],
        "-o",str(modules/"libFolioMetadata.dylib"),"-emit-module-path",str(modules/"FolioMetadata.swiftmodule")],check=True,timeout=300)


def run(work, mode, exe, identifier, library, output):
    isolated=work/(mode+"-state"); isolated.mkdir()
    (isolated/"Home").mkdir(); (isolated/"Tmp").mkdir()
    phase=isolated/"phase"
    captures=output/(mode+"-captures"); captures.mkdir()
    env={**os.environ,"CFFIXED_USER_HOME":str(isolated/"Home"),"TMPDIR":str(isolated/"Tmp")+"/",
         "FOLIO_LIBRARY":str(library),"FOLIO_DATA_DIRECTORY":str(isolated/"Data"),
         "FOLIO_DUPLICATE_PROBE_PHASE":str(phase),"FOLIO_DUPLICATE_PROBE_CAPTURE":str(captures.resolve())}
    command=[str(exe),"-ApplePersistenceIgnoreState","YES","-NSQuitAlwaysKeepsWindows","NO",
             "-NSShouldRestoreWindows","NO","-folio.libraryViewStyle","2","-folio.libraryBookScale","1.0"]
    started=time.monotonic(); changed=started; last="START"; reason=None
    logfile=output/(mode+".log")
    with logfile.open("wb") as log:
        with subprocess.Popen(command,env=env,stdout=log,stderr=subprocess.STDOUT,start_new_session=True) as process:
            while process.poll() is None:
                current=phase.read_text(errors="replace") if phase.exists() else "START"
                if current!=last:
                    last=current; changed=time.monotonic()
                    print(mode, last, flush=True)
                now=time.monotonic()
                if last.startswith("AX_BEGIN ") and now-changed>8:
                    reason="accessibility_timeout"; break
                if now-started>145:
                    reason="overall_timeout"; break
                if logfile.stat().st_size>8*1024*1024:
                    reason="log_limit_during_ax" if last.startswith("AX_BEGIN ") else "log_limit"; break
                time.sleep(.1)
            if reason and process.poll() is None:
                # Only our own isolated fixture process, never the installed app.
                process.terminate()
                try: process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill(); process.wait()
            status=process.returncode
    if phase.exists(): last=phase.read_text(errors="replace")
    subprocess.run(["defaults","delete",identifier],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=False,timeout=5)
    passed=reason is None and status==0 and last=="PASS"
    captured=sorted(path.name for path in captures.glob("*.png"))
    expected=["grouped-library-with-sheet.png","empty-duplicate-sheet.png"]
    if passed: expected.append("library-after-close.png")
    return {"passed":passed,"reason":reason,"status":status,"last_phase":last,"elapsed_s":time.monotonic()-started,
            "captured_screenshots":captured,"missing_expected_screenshots":[name for name in expected if name not in captured]}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output",type=Path,required=True)
    args=parser.parse_args()
    if sys.platform!="darwin": parser.error("Native hosted macOS only")
    if args.output.exists(): parser.error("Output directory must be new")
    args.output.mkdir(parents=True)
    report={"baseline":BASE,"candidate":subprocess.check_output(["git","rev-parse","HEAD"],cwd=ROOT,text=True).strip()}
    with tempfile.TemporaryDirectory(prefix="folio-duplicate-modal-probe-") as tmp:
        work=Path(tmp); source=work/"fixture"
        fixtures(source); before_hashes=hashes(source)
        inject_hooks(work); build_modules(work)
        for mode in ("before","after"):
            target=work/(mode+"-library"); shutil.copytree(source,target)
            exe, identifier=compile_probe(work,mode)
            report[mode]=run(work,mode,exe,identifier,target,args.output)
            if hashes(target)!=before_hashes:
                raise RuntimeError(f"{mode}: disposable EPUB bytes changed")
    before,after=report["before"],report["after"]
    reproduced=(before["reason"] in ("accessibility_timeout","log_limit_during_ax")
                and before["last_phase"] in ("AX_BEGIN empty-center", "AX_BEGIN repeat-button",
                                             "AX_BEGIN close-button", "AX_BEGIN empty-after-repeat"))
    report["result"]="reproduced_and_candidate_passed" if reproduced and after["passed"] else (
        "baseline_not_reproduced" if before["passed"] and after["passed"] else "inconclusive_or_candidate_failed")
    (args.output/"comparison.json").write_text(json.dumps(report,indent=2)+"\n")
    print(json.dumps(report,indent=2),flush=True)
    # A pass with no baseline reproduction does NOT establish that the change
    # repairs the real hang. Treat every non-confirmed outcome as a blocked gate.
    if report["result"]!="reproduced_and_candidate_passed":
        sys.exit(2)


if __name__=="__main__":
    main()
