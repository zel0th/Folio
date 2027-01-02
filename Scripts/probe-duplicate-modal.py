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
# The 0.4.14 candidate changes only toolbar accessibility labels. Pin the
# exact reviewed library presentation; the duplicate sheet and its hooks must
# remain subject to the same guard as the released 0.4.12 presentation.
REVIEWED_UX = "e96ade7e974c70b0ce9431dda24aaf5bbe744872"
VIEW = "Sources/Folio/Views/LibraryMaintenanceView.swift"
LIBRARY = "Sources/Folio/Views/LibraryView.swift"
APP = "Sources/Folio/FolioApp.swift"


def commit_file(commit, path):
    return subprocess.check_output(["git", "show", f"{commit}:{path}"], cwd=ROOT).decode()


def base_file(path):
    return commit_file(BASE, path)


def replace_once(source, before, after):
    if source.count(before) != 1:
        raise RuntimeError(f"Probe hook drift: {before[:80]!r}")
    return source.replace(before, after)


def reviewed_presentation():
    # Independently reconstruct the four reviewed changes from the historical
    # source. No whitespace normalization, regex exceptions or broad diff
    # filtering: any other byte change, including the duplicate sheet, fails.
    expected = base_file(LIBRARY)
    for symbol, tag, title in (
        ("square.grid.2x2", 0, "Обложки"),
        ("list.bullet.indent", 1, "Дерево книг"),
        ("rectangle.grid.1x2", 2, "Дерево с обложками"),
    ):
        before = f'Image(systemName: "{symbol}").tag({tag}).help(L("{title}"))'
        expected = replace_once(expected, before, before + f'.accessibilityLabel(L("{title}"))')
    expected = replace_once(expected,
        'Button { inspectorVisible.toggle() } label: { Label(L("Сведения о книге"), systemImage: "sidebar.right") }\n'
        '                    .help(L("Показать сведения о книге"))',
        'Button { inspectorVisible.toggle() } label: {\n'
        '                    Label(L(inspectorVisible ? "Скрыть сведения о книге" : "Показать сведения о книге"), systemImage: "sidebar.right")\n'
        '                }\n'
        '                .help(L(inspectorVisible ? "Скрыть сведения о книге" : "Показать сведения о книге"))')
    pinned = commit_file(REVIEWED_UX, LIBRARY)
    if expected != pinned:
        raise RuntimeError("Reviewed toolbar accessibility delta does not match pinned candidate")
    return {LIBRARY: pinned, APP: base_file(APP)}


def require_presentation(name, source, expected):
    if source != expected[name]:
        raise RuntimeError(f"Unrelated presentation delta in {name}")


def check_guard(expected):
    # The same guard used for the real injected sources must reject
    # unrelated changes, duplicate presentation changes, altered toolbar
    # labels and changes to the app entry point. Test only copies in memory.
    library, app = expected[LIBRARY], expected[APP]
    negatives = [
        (LIBRARY, base_file(LIBRARY)),
        (LIBRARY, library + "\n// Unreviewed extra change"),
        (LIBRARY, replace_once(library, ".disabled(store.books.isEmpty)", ".disabled(false)")),
        (LIBRARY, replace_once(library, "onClose: { maintenance = nil },\n                    catalogGeneration:", "onClose: {},\n                    catalogGeneration:")),
        (LIBRARY, replace_once(library, '.accessibilityLabel(L("Обложки"))', '.accessibilityLabel(L("Другой вид"))')),
        (APP, app + "\n// Unreviewed app entry change"),
    ]
    for name, changed in negatives:
        try:
            require_presentation(name, changed, expected)
        except RuntimeError as error:
            if str(error) != f"Unrelated presentation delta in {name}":
                raise
        else:
            raise RuntimeError(f"Presentation guard accepted unexpected change in {name}")
    print(f"PASS pinned presentation guard: {len(negatives)} rejected mutations", flush=True)


def inject_hooks(folder):
    # The normal real Folio scene and normal sheet presentation are used.
    # Both executables receive identical two tiny entry/model hooks in *copies*.
    expected = reviewed_presentation()
    check_guard(expected)
    for name in (LIBRARY, APP):
        source = (ROOT / name).read_bytes().decode("utf-8")
        require_presentation(name, source, expected)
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


def run(work, mode, exe, identifier, library, output, client, width, height, language):
    isolated=work/(mode+"-state"); isolated.mkdir()
    (isolated/"Home").mkdir(); (isolated/"Tmp").mkdir()
    phase=isolated/"phase"
    captures=output/(mode+"-captures"); captures.mkdir()
    external=isolated/"external"; external.mkdir()
    env={**os.environ,"CFFIXED_USER_HOME":str(isolated/"Home"),"TMPDIR":str(isolated/"Tmp")+"/",
         "FOLIO_LIBRARY":str(library),"FOLIO_DATA_DIRECTORY":str(isolated/"Data"),
         "FOLIO_DUPLICATE_PROBE_PHASE":str(phase),"FOLIO_DUPLICATE_PROBE_CAPTURE":str(captures.resolve()),
         "FOLIO_DUPLICATE_EXTERNAL_AX":str(external),"FOLIO_DUPLICATE_WINDOW_WIDTH":str(width),
         "FOLIO_DUPLICATE_WINDOW_HEIGHT":str(height)}
    command=[str(exe),"-ApplePersistenceIgnoreState","YES","-NSQuitAlwaysKeepsWindows","NO",
             "-NSShouldRestoreWindows","NO","-folio.libraryViewStyle","2","-folio.libraryBookScale","1.0",
             "-folio.language",language]
    started=time.monotonic(); changed=started; last="START"; reason=None
    external_results=[]; active=None; active_pass=None; active_since=None
    logfile=output/(mode+".log")
    def end_own(process):
        if process.poll() is None:
            process.terminate()
            try: process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill(); process.wait()
    def complete_client(value, number):
        external_results.append({"pass":number,**value})
        response=external/f"response-{number}.json"
        temp=response.with_suffix(".tmp")
        temp.write_text(json.dumps(value)); temp.replace(response)
    with logfile.open("wb") as log:
        with subprocess.Popen(command,env=env,stdout=log,stderr=subprocess.STDOUT,start_new_session=True) as process:
            while process.poll() is None:
                current=phase.read_text(errors="replace") if phase.exists() else "START"
                if current!=last:
                    last=current; changed=time.monotonic()
                    print(mode,last,flush=True)
                now=time.monotonic()
                if last.startswith("EXTERNAL_WAIT "):
                    number=int(last.split()[1])
                    request=external/f"request-{number}.json"
                    response=external/f"response-{number}.json"
                    if request.exists() and not response.exists() and active is None:
                        value=json.loads(request.read_text())
                        if value.get("pid")!=process.pid or value.get("bundle")!=identifier:
                            raise RuntimeError("Reject external AX request for another process")
                        # External client itself checks AXIsProcessTrusted(); no
                        # permissions are changed or requested.
                        active=subprocess.Popen([str(client),str(request)],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=env)
                        active_pass=number; active_since=now
                    heartbeat=external/"heartbeat"
                    if now-changed>8 and heartbeat.exists() and time.time()-heartbeat.stat().st_mtime>8:
                        reason="external_ax_heartbeat_stalled"; break
                if active is not None:
                    if active.poll() is not None:
                        raw,err=active.communicate()
                        try: value=json.loads(raw)
                        except (json.JSONDecodeError,TypeError): value={"status":"client_error","exit":active.returncode}
                        complete_client(value,active_pass); active=None
                    elif now-active_since>16:
                        end_own(active)
                        complete_client({"status":"client_timeout"},active_pass); active=None
                if last.startswith("AX_BEGIN ") and now-changed>8:
                    reason="in_process_ax_timeout"; break
                if now-started>220:
                    reason="overall_timeout"; break
                if logfile.stat().st_size>8*1024*1024:
                    reason="log_limit_during_ax" if last.startswith(("AX_BEGIN ","EXTERNAL_WAIT ")) else "log_limit"; break
                time.sleep(.1)
            if reason and process.poll() is None:
                # Capture only our synthetic fixture process on hang.
                if reason in ("in_process_ax_timeout","external_ax_heartbeat_stalled","log_limit_during_ax"):
                    try:
                        subprocess.run(["/usr/bin/sample",str(process.pid),"2","10","-file",str(output/(mode+".sample"))],
                            timeout=8,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=False)
                    except (OSError,subprocess.TimeoutExpired): pass
                end_own(process)
            if active is not None: end_own(active)
            status=process.returncode
    if phase.exists(): last=phase.read_text(errors="replace")
    subprocess.run(["defaults","delete",identifier],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=False,timeout=5)
    passed=reason is None and status==0 and last=="PASS"
    captured=sorted(path.name for path in captures.glob("*.png"))
    expected=["grouped-library-with-sheet.png","empty-duplicate-sheet.png"]
    if passed: expected.append("library-after-close.png")
    log_text=logfile.read_text(errors="replace")
    sample_path=output/(mode+".sample")
    sample=sample_path.read_text(errors="replace") if sample_path.exists() else ""
    relevant=[line for line in log_text.splitlines() if line.startswith(("GEOMETRY_REQUEST","SHEET_GEOMETRY","AX_TARGET","EXTERNAL_RESULT"))]
    matching_stack="accessibilityHitTest" in sample and "AttributeGraph" in sample and "print_cycle" in sample
    local_hits=[line for line in log_text.splitlines() if line.startswith("AX_TARGET ")]
    local_semantic_verified=len(local_hits)==12 and all("verified=true" in line for line in local_hits)
    return {"local_passed":passed,"local_semantic_verified":local_semantic_verified,"reason":reason,"status":status,"last_phase":last,"elapsed_s":time.monotonic()-started,
            "external_results":external_results,"external_verified":len(external_results)==4 and all(x.get("status")=="trusted_hits_verified" for x in external_results),
            "requested_geometry":[width,height],"requested_language":language,"geometry_and_verified_targets":relevant,
            "matching_AX_AttributeGraph_sample":matching_stack,
            "captured_screenshots":captured,"missing_expected_screenshots":[name for name in expected if name not in captured]}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output",type=Path)
    parser.add_argument("--check-source-only", action="store_true",
                        help="Verify pinned presentation and hook injection in temporary copies without launching an app")
    args=parser.parse_args()
    if args.check_source_only:
        with tempfile.TemporaryDirectory(prefix="folio-duplicate-source-preflight-") as tmp:
            inject_hooks(Path(tmp))
        print("PASS exact reviewed production source and test-only hook injection", flush=True)
        return
    if args.output is None: parser.error("--output is required for native probe")
    if sys.platform!="darwin": parser.error("Native hosted macOS only")
    if args.output.exists(): parser.error("Output directory must be new")
    args.output.mkdir(parents=True)
    report={"baseline":BASE,"diagnostic_source":subprocess.check_output(["git","rev-parse","HEAD"],cwd=ROOT,text=True).strip(),"runs":[]}
    if (ROOT/VIEW).read_text()==base_file(VIEW):
        raise RuntimeError("Expected the native AppKit duplicate sheet candidate")
    if not (ROOT/"Sources/Folio/Views/DuplicateReviewNativeView.swift").is_file():
        raise RuntimeError("Native controller missing")
    with tempfile.TemporaryDirectory(prefix="folio-duplicate-modal-external-probe-") as tmp:
        work=Path(tmp); source=work/"fixture"
        inject_hooks(work)
        fixtures(source); before_hashes=hashes(source)
        build_modules(work)
        client=work/"external-ax-client"
        subprocess.run(["swiftc","-parse-as-library","-O",str(ROOT/"Tests/Integration/DuplicateModalAXClient.swift"),"-o",str(client)],
                       check=True,timeout=120)
        preflight=subprocess.run([str(client),"--trust-only"],capture_output=True,text=True,check=True,timeout=10)
        report["external_permission_preflight"]=json.loads(preflight.stdout)
        print("EXTERNAL_AX_PREFLIGHT",preflight.stdout.strip(),flush=True)
        # Only the exact pinned production presentation. Fresh separate process and
        # bundle ID for each size/language; no display-resolution changes.
        for mode,width,height,language in [("large-ru",1710,1072,"ru"),("compact-en",1024,712,"en")]:
            target=work/(mode+"-library"); shutil.copytree(source,target)
            exe,identifier=compile_probe(work,mode)
            outcome=run(work,mode,exe,identifier,target,args.output,client,width,height,language)
            if hashes(target)!=before_hashes:
                raise RuntimeError(f"{mode}: disposable EPUB bytes changed")
            report["runs"].append(outcome)
    reproduced=any(x["matching_AX_AttributeGraph_sample"] and x["reason"] in (
        "in_process_ax_timeout","external_ax_heartbeat_stalled","log_limit_during_ax") for x in report["runs"])
    if reproduced: report["result"]="candidate_ax_cycle_reproduced"
    elif not all(x["external_verified"] for x in report["runs"]): report["result"]="external_ax_blocked_or_unverified"
    elif not all(x["local_passed"] and x["local_semantic_verified"] for x in report["runs"]): report["result"]="inconclusive_local_or_target_failed"
    else: report["result"]="candidate_repeat_and_ax_pass"
    (args.output/"comparison.json").write_text(json.dumps(report,indent=2)+"\n")
    print(json.dumps(report,indent=2),flush=True)
    # Diagnostic, not release gate: lack of reproduction, exact role identity
    # failure, or missing external permission must remain explicit.
    if report["result"]!="candidate_repeat_and_ax_pass": sys.exit(2)


if __name__=="__main__":
    main()
