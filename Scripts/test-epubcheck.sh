#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TEST_ROOT="$ROOT/.build/regression"
# Run against the actual signed bundle, not a system-installed Java or development JDK.
test -x "$ROOT/build/Folio.app/Contents/Resources/EPUBCheck/bin/epubcheck"
# Diagnose the signed, relocated helper with only disposable synthetic data.
# Every probe uses the same no-network/no-persistent-write sandbox as Folio.
python3 - "$ROOT" <<'PY'
import os, pathlib, shutil, subprocess, sys, tempfile
root = pathlib.Path(sys.argv[1]).resolve()
binary = root/"build/Folio.app/Contents/Resources/EPUBCheck/bin/epubcheck"
source = root/"build/Fixtures/Анна Лесная_Тихий свет.epub"
profile = '(version 1) (allow default) (deny network*) (deny file-write*) (allow file-write* (subpath (param "scratch")))'
with tempfile.TemporaryDirectory(prefix="Folio-EPUBCheck-probe-") as raw, tempfile.TemporaryDirectory(prefix="Folio-EPUBCheck-probe-",dir=root/"build") as build_raw:
    outer = pathlib.Path(raw).resolve()
    build = pathlib.Path(build_raw).resolve()
    input_file = outer/"Годная книга с пробелами.epub"
    shutil.copyfile(source,input_file)
    cases = [
      ("version", outer, outer, "ru", True, True),
      ("runtime-shape-ru",outer,outer,"ru",True,False),
      ("runtime-shape-en",outer,outer,"en",True,False),
      ("without-TMPDIR",outer,outer,"ru",False,False),
      ("build-cwd",outer,root,"ru",True,False),
      ("build-scratch-parity-shape",build,build,"en",False,False),
    ]
    cases.append(("quiet-file-output",outer,outer,"ru",True,False))
    invalid_input = outer/"Повреждённая книга.epub"
    invalid_input.write_bytes(b"not an EPUB")
    cases.append(("corrupt-English",outer,outer,"en",True,False))
    for name,parent,cwd,locale,tmp,version in cases:
        scratch=parent/name
        scratch.mkdir(mode=0o700)
        env={"PATH":"/usr/bin:/bin","HOME":str(scratch),"LANG":"en_US.UTF-8"}
        if tmp: env["TMPDIR"]=str(scratch)
        report=scratch/"report.json"
        arguments=["--version"] if version else ["-Xmx512m","-Djava.awt.headless=true","-Djava.io.tmpdir="+str(scratch),"-Duser.home="+str(scratch),str(invalid_input if name=="corrupt-English" else input_file),"--json",str(report),"--locale",locale,"--maxOfEachMessage","25"]
        if cwd==parent: cwd=scratch
        command=["/usr/bin/sandbox-exec","-D","scratch="+str(scratch),"-p",profile,str(binary)]+arguments
        try:
            if name=="quiet-file-output":
                command.append("--quiet")
                output=scratch/"validator.log"
                with output.open("wb") as stream:
                    result=subprocess.run(command,cwd=cwd,env=env,stdin=subprocess.DEVNULL,stdout=stream,stderr=subprocess.STDOUT,timeout=30)
                with output.open("rb") as stream:
                    captured=stream.read(4096)
            else:
                result=subprocess.run(command,cwd=cwd,env=env,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=30)
                captured=result.stdout[:4096]
            print(f"EPUBCheck standalone synthetic probe {name}: exit={result.returncode} report={report.is_file()} bytes={report.stat().st_size if report.is_file() else -1}; output={captured.decode(errors='replace')}",flush=True)
        except subprocess.TimeoutExpired:
            print(f"EPUBCheck standalone synthetic probe {name}: timeout",flush=True)
PY
swiftc -D FOLIO_EPUBCHECK_TESTS -parse-as-library -module-cache-path "$ROOT/.build/module-cache" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" \
    Sources/Folio/LibraryValidation.swift Sources/Folio/EPUBCheckProcess.swift Sources/Folio/EPUBCheck.swift \
    Tests/Integration/EPUBCheckRegression.swift -o "$TEST_ROOT/epubcheck-tests"
# Bound the synthetic regression executable independently of the overall CI
# job timeout. Inherit stdout/stderr for immediate START/PASS diagnostics; the
# owned process group includes any validator child even if its parent stalls.
JAVA_TOOL_OPTIONS='-THIS_MUST_NOT_REACH_JAVA' CLASSPATH='/nonexistent' \
python3 - "$TEST_ROOT/epubcheck-tests" "$ROOT/build/Folio.app/Contents/Resources" "$ROOT/build/Fixtures" <<'PYRUN'
import os, pathlib, signal, subprocess, sys, tempfile
command = sys.argv[1:]
with tempfile.TemporaryDirectory(prefix="Folio-EPUBCheck-watchdog-") as temp:
    process = subprocess.Popen(command, start_new_session=True)
    try:
        code = process.wait(timeout=210)
    except subprocess.TimeoutExpired:
        print("TIMEOUT synthetic EPUBCheck regression (210s); collecting bounded process sample", flush=True)
        sample = pathlib.Path(temp) / "sample.txt"
        try:
            subprocess.run(["/usr/bin/sample", str(process.pid), "2", "1", "-file", str(sample)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT, timeout=8, check=False)
            if sample.is_file():
                with sample.open("rb") as stream:
                    print(stream.read(65536).decode(errors="replace"), flush=True)
        except (OSError, subprocess.TimeoutExpired) as e:
            print(f"Synthetic regression sample unavailable: {e}", flush=True)
        finally:
            # Do not poll/reap the leader first: it reserves the process-group
            # identity until wait(), even if it exits while sample runs.
            try: os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError: pass
            try: process.wait(timeout=10)
            except subprocess.TimeoutExpired: print("Synthetic process did not reap after SIGKILL", flush=True)
        raise SystemExit(124)
    raise SystemExit(code)
PYRUN

# Native click regression against the full rendered library window and packaged checker.
LAYOUT_SOURCES=()
for source in Sources/Folio/*.swift Sources/Folio/Views/*.swift; do
    if [[ "$source" != "Sources/Folio/FolioApp.swift" ]]; then
        LAYOUT_SOURCES+=("$source")
    fi
done
swiftc -parse-as-library -module-cache-path "$ROOT/.build/module-cache" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore -lFolioMetadata \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" \
    "${LAYOUT_SOURCES[@]}" Tests/Integration/EPUBCheckUIRegression.swift -o "$TEST_ROOT/epubcheck-ui-tests"
UI_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/folio-epubcheck-ui.XXXXXX")
trap 'rm -rf "$UI_ROOT"' EXIT
mkdir -p "$UI_ROOT/Home" "$UI_ROOT/Tmp"
python3 - "$TEST_ROOT/epubcheck-ui-tests" "$ROOT/build/Folio.app/Contents/Resources" "$UI_ROOT" "$ROOT/build/Fixtures" <<'PY'
import os, pathlib, plistlib, shutil, subprocess, sys, uuid
binary, resources, root, source_fixtures = map(pathlib.Path, sys.argv[1:])
app = root / "Folio EPUBCheck UI Regression.app"
contents = app / "Contents"
executable = contents / "MacOS" / binary.name
executable.parent.mkdir(parents=True)
shutil.copy2(binary, executable)
with (contents / "Info.plist").open("wb") as stream:
    plistlib.dump({"CFBundleIdentifier": "com.zel0th.Folio.EPUBCheckUI."+uuid.uuid4().hex,
                   "CFBundleName": "Folio EPUBCheck UI Regression", "CFBundleExecutable": binary.name,
                   "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
                   "LSMinimumSystemVersion": "14.0", "NSPrincipalClass": "NSApplication"}, stream)
subprocess.run(["/usr/bin/codesign","--force","--deep","--sign","-",str(app)],check=True,timeout=60)
import zipfile
fixture = root / "Books"
fixture.mkdir()
for src in sorted(source_fixtures.glob("*.epub")):
    dst = fixture / src.name
    # Keep EPUB metadata readable by actual catalog, but exercise a populated
    # official validation report using missing internal links in the chapter.
    with zipfile.ZipFile(src) as old, zipfile.ZipFile(dst, "w") as new:
        for info in old.infolist():
            data = old.read(info)
            if info.filename == "EPUB/chapter.xhtml":
                links = "".join(f'<p><a href="missing-{i}.xhtml">Synthetic test link {i}</a></p>' for i in range(40))
                data = data.replace(b"</body>", links.encode() + b"</body>")
            new.writestr(info, data)
before = {p.name: p.read_bytes() for p in fixture.glob("*.epub")}
assert len(before) >= 2
env = os.environ.copy()
env.update({"CFFIXED_USER_HOME": str(root/"Home"), "TMPDIR": str(root/"Tmp")+"/"})
for launch in (1, 2):
    print(f"START native UI process launch {launch}/2", flush=True)
    try:
        run = subprocess.run([str(executable), str(resources), str(fixture), "-ApplePersistenceIgnoreState", "YES",
                              "-NSQuitAlwaysKeepsWindows", "NO", "-NSShouldRestoreWindows", "NO"],
                             env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=195)
    except subprocess.TimeoutExpired as e:
        print(f"TIMEOUT native UI launch {launch}: {e.stdout!r}", flush=True)
        raise
    print(run.stdout, flush=True)
    if run.returncode != 0 or run.stdout.count("PASS native validation action ") != 6:
        raise SystemExit("Native repeated-button validation failed or did not run all six actions")
    assert {p.name:p.read_bytes() for p in fixture.glob("*.epub")} == before
print("PASS: 12 native full-library repeated-validation actions across two process launches", flush=True)
# Dedicated disposable EPUB2 fixture containing the two reported repair classes.
# Test actual controls, not just model invocation; no real user books.
repair_dir = root / "RepairBooks"
repair_dir.mkdir()
repair_fixture = pathlib.Path.cwd() / ".build/regression/repair-fixture.epub"
shutil.copy2(repair_fixture, repair_dir / "Repair fixture.epub")
run = subprocess.run([str(executable), str(resources), str(repair_dir), "--repair-actions", "-ApplePersistenceIgnoreState", "YES",
                      "-NSQuitAlwaysKeepsWindows", "NO", "-NSShouldRestoreWindows", "NO"],
                     env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=195)
print(run.stdout, flush=True)
if run.returncode != 0 or "PASS native repair controls: physical source, preview, discard and confirmed apply clicks" not in run.stdout:
    raise SystemExit("Native repair controls regression failed")
PY

# Repair regression uses its own synthetic copy and the same packaged checker.
# Never pass a real library to this executable.
test -f "$TEST_ROOT/repair-fixture.epub"
swiftc -parse-as-library -module-cache-path "$ROOT/.build/module-cache" \
    -I "$TEST_ROOT" -I Sources/CZlib -L "$TEST_ROOT" -lFolioCore -lFolioMetadata \
    -Xlinker -rpath -Xlinker "$TEST_ROOT" \
    "${LAYOUT_SOURCES[@]}" Tests/Integration/EPUBRepairUIModelRegression.swift -o "$TEST_ROOT/epub-repair-tests"
python3 - "$TEST_ROOT/epub-repair-tests" "$ROOT/build/Folio.app/Contents/Resources" "$TEST_ROOT/repair-fixture.epub" <<'PYREPAIR'
import os, pathlib, signal, subprocess, sys, tempfile
with tempfile.TemporaryDirectory(prefix="Folio-Repair-watchdog-") as raw:
    root = pathlib.Path(raw)
    (root/"Home").mkdir()
    (root/"Tmp").mkdir()
    env = os.environ.copy()
    env.update({"CFFIXED_USER_HOME": str(root/"Home"), "TMPDIR": str(root/"Tmp")+"/"})
    p = subprocess.Popen(sys.argv[1:], env=env, start_new_session=True)
    try:
        code = p.wait(timeout=210)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        p.wait(timeout=10)
        raise SystemExit("Native EPUB repair regression timed out")
    raise SystemExit(code)
PYREPAIR
