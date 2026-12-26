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
    for name,parent,cwd,locale,tmp,version in cases:
        scratch=parent/name
        scratch.mkdir(mode=0o700)
        env={"PATH":"/usr/bin:/bin","HOME":str(scratch),"LANG":"en_US.UTF-8"}
        if tmp: env["TMPDIR"]=str(scratch)
        report=scratch/"report.json"
        arguments=["--version"] if version else ["-Xmx512m","-Djava.awt.headless=true","-Djava.io.tmpdir="+str(scratch),"-Duser.home="+str(scratch),str(input_file),"--json",str(report),"--locale",locale,"--maxOfEachMessage","25"]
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
    Sources/Folio/LibraryValidation.swift Sources/Folio/EPUBCheck.swift \
    Tests/Integration/EPUBCheckRegression.swift -o "$TEST_ROOT/epubcheck-tests"
JAVA_TOOL_OPTIONS='-THIS_MUST_NOT_REACH_JAVA' CLASSPATH='/nonexistent' \
    "$TEST_ROOT/epubcheck-tests" "$ROOT/build/Folio.app/Contents/Resources" "$ROOT/build/Fixtures"
