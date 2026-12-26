#!/bin/bash
set -euo pipefail
# Build the official EPUBCheck CLI ahead of time. GraalVM/JDK/JARs remain
# build-time dependencies outside the application bundle.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$1"
SOURCES="$2"
CACHE="$ROOT/.build/epubcheck-deps"
mkdir -p "$CACHE" "$DEST/bin" "$SOURCES"
fetch() {
    local url="$1" sha="$2" file="$3"
    if [[ ! -f "$file" ]] || ! printf '%s  %s\n' "$sha" "$file" | shasum -a 256 -c - >/dev/null 2>&1; then
        rm -f "$file.part"
        curl --fail --location --retry 2 --connect-timeout 20 --max-time 300 --proto '=https' --proto-redir '=https' "$url" -o "$file.part"
        printf '%s  %s\n' "$sha" "$file.part" | shasum -a 256 -c -
        mv "$file.part" "$file"
    fi
    printf '%s  %s\n' "$sha" "$file" | shasum -a 256 -c -
}
fetch 'https://github.com/w3c/epubcheck/releases/download/v5.4.0/epubcheck-5.4.0.zip' '33350c61038e71dfb3d45a76aed04bf5481e6d5500cb780f6e98db8bbd15a28c' "$CACHE/epubcheck-5.4.0.zip"
fetch 'https://github.com/graalvm/graalvm-ce-builds/releases/download/graal-25.6.5.1/graalvm-community-jdk-25i6-25.0.5.1_macos-aarch64_bin.tar.gz' '19ef5175f18fe2a957a5ec4cc3dd263a164e88ae621cf80ee1c715ede72469f0' "$CACHE/graalvm-macos-arm64.tar.gz"
fetch 'https://codeload.github.com/oracle/graal/tar.gz/db58d6521e3030e12eb3a26bfb1a92f0123c6de9' 'c524f484ac5e12780a372278130537f23653fdeb541005f6dc5244c452fc2e41' "$CACHE/graal-source.tar.gz"
fetch 'https://codeload.github.com/graalvm/labs-openjdk/tar.gz/216bad020e32650a21eca0965cd2625608d124bb' 'be5d58a518ada069b04fb925a082f2723dee4deb68c32548f6722cbab2e240cd' "$CACHE/labs-openjdk-source.tar.gz"
fetch 'https://codeload.github.com/w3c/epubcheck/tar.gz/a51f751b986ac424488586aae75c43d047bbdc53' '4cc85076e981ac80d4904873107723ac968c000d892f91c7bbcced0b10bda374' "$CACHE/epubcheck-source.tar.gz"
fetch 'https://repo.maven.apache.org/maven2/net/sf/saxon/Saxon-HE/11.4/Saxon-HE-11.4-sources.jar' '3855cb7c56c64c22a194f1abbf590693b3db7fa76da7a9ffff148420043c96c4' "$CACHE/Saxon-HE-11.4-sources.jar"
STAGE="$(mktemp -d "$ROOT/.build/epubcheck-native.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
STAGE="$(cd "$STAGE" && pwd -P)"
mkdir -p "$STAGE/upstream-epubcheck" "$STAGE/jvm-reports" "$STAGE/trace" "$STAGE/tmp" "$STAGE/home"
unzip -q "$CACHE/epubcheck-5.4.0.zip" -d "$STAGE"
tar -xzf "$CACHE/graalvm-macos-arm64.tar.gz" -C "$STAGE"
tar -xzf "$CACHE/epubcheck-source.tar.gz" -C "$STAGE/upstream-epubcheck" --strip-components=1
NATIVE_IMAGE="$(find "$STAGE" -path '*/Contents/Home/bin/native-image' -print -quit)"
test -n "$NATIVE_IMAGE"; test -x "$NATIVE_IMAGE"
GRAAL="$(cd "$(dirname "$NATIVE_IMAGE")/.." && pwd)"
EP="$STAGE/epubcheck-5.4.0"
test -f "$EP/epubcheck.jar"
test -f "$GRAAL/LICENSE_NATIVEIMAGE.txt"
lipo "$GRAAL/bin/java" -verify_arch arm64
"$NATIVE_IMAGE" --version | grep -F 'GraalVM CE 25.6.5.1'
"$GRAAL/bin/java" -jar "$EP/epubcheck.jar" --version | grep -F 'EPUBCheck v5.4.0'
# Fresh synthetic fixtures and exact upstream tests; the user's books are never read.
python3 "$ROOT/Scripts/make-fixtures.py"
cd "$STAGE"
python3 "$ROOT/Scripts/epubcheck-native/prepare-fixtures.py" "$ROOT/build/Fixtures"
python3 - <<'PY'
import json
from pathlib import Path
data=json.loads(Path('cases.json').read_text())
Path('holdout.tsv').write_text('\n'.join(str(Path(c['file']).resolve()) for c in data['holdout'])+'\n')
PY
"$GRAAL/bin/javac" -cp "$EP/epubcheck.jar:$EP/lib/*" -d "$STAGE" "$ROOT/Scripts/epubcheck-native/TraceBatch.java"
PROFILE='(version 1) (allow default) (deny network*) (deny file-write*) (allow file-write* (subpath (param "scratch")))'
# Capture platform-specific reflection/JNI configuration as well as a baseline
# report for every fixture; the JVM is never copied into the product.
SANDBOX=(/usr/bin/sandbox-exec -D "scratch=$STAGE" -p "$PROFILE")
JAVA_OPTS=(-Xmx1300m -XX:ActiveProcessorCount=2 -XX:-UsePerfData -Djava.awt.headless=true "-Djava.io.tmpdir=$STAGE/tmp" "-Duser.home=$STAGE/home")
CLASSPATH="$STAGE:$EP/epubcheck.jar:$EP/lib/*"
env -i PATH=/usr/bin:/bin HOME="$STAGE/home" TMPDIR="$STAGE/tmp" LANG=en_US.UTF-8 \
  "${SANDBOX[@]}" "$GRAAL/bin/java" "${JAVA_OPTS[@]}" "-agentlib:native-image-agent=config-output-dir=$STAGE/trace" -cp "$CLASSPATH" TraceBatch training.tsv jvm-reports > trace-run.log 2>&1 || { tail -100 trace-run.log; exit 1; }
env -i PATH=/usr/bin:/bin HOME="$STAGE/home" TMPDIR="$STAGE/tmp" LANG=en_US.UTF-8 \
  "${SANDBOX[@]}" "$GRAAL/bin/java" "${JAVA_OPTS[@]}" -cp "$CLASSPATH" TraceBatch holdout.tsv jvm-reports > reference-run.log 2>&1 || { tail -100 reference-run.log; exit 1; }
tail -3 trace-run.log; tail -3 reference-run.log
python3 "$ROOT/Scripts/epubcheck-native/merge-metadata.py" "$EP" "$ROOT/Scripts/epubcheck-native/trace-metadata.json" "$STAGE/trace/reachability-metadata.json" "$STAGE/config/reachability-metadata.json"
mkdir -p "$STAGE/native"
# Native Image may spawn clang without inheriting the shell's deployment target.
# Pass the real target to both the compiler query and final link invocation.
export MACOSX_DEPLOYMENT_TARGET=14.0
"$NATIVE_IMAGE" -EMACOSX_DEPLOYMENT_TARGET=14.0 -H:NativeLinkerOption=-mmacosx-version-min=14.0 -H:CCompilerOption=-mmacosx-version-min=14.0 --parallelism=2 -J-Xmx4g -J-XX:ActiveProcessorCount=2 -Ob -march=compatibility -Djava.awt.headless=true \
    -H:+UnlockExperimentalVMOptions -H:ConfigurationFileDirectories="$STAGE/config" -H:+AddAllCharsets '-H:IncludeLocales=en,ru,de,fr,es' \
    -R:MaxHeapSize=512m -cp "$EP/epubcheck.jar:$EP/lib/*" com.adobe.epubcheck.tool.Checker "$STAGE/native/epubcheck"
# Copy only generated Mach-O executable and required AOT helper dylibs (including
# JNI compatibility shims when emitted), not the JDK, JARs or VM.
cp "$STAGE/native/epubcheck" "$DEST/bin/"
shopt -s nullglob
for lib in "$STAGE/native/"*.dylib; do cp "$lib" "$DEST/bin/"; done
for binary in "$DEST/bin/"*; do
    lipo "$binary" -verify_arch arm64
    otool -L "$binary"
    python3 - "$binary" <<'PYTHON'
import pathlib,re,subprocess,sys
p=pathlib.Path(sys.argv[1]); load=subprocess.check_output(["otool","-l",str(p)],text=True)
for chunk in load.split("Load command "):
    if "cmd LC_BUILD_VERSION" in chunk:
        match=re.search(r"\bminos (\d+(?:\.\d+)*)",chunk)
    elif "cmd LC_VERSION_MIN_MACOSX" in chunk:
        match=re.search(r"\bversion (\d+(?:\.\d+)*)",chunk)
    else:
        continue
    if match and int(match.group(1).split(".")[0])>14:
        raise SystemExit(f"Native dependency requires newer macOS: {p.name}, {match.group(1)}")
if p.name=="libjvm.dylib" and p.stat().st_size>2*1024*1024:
    raise SystemExit("Full JVM rather than native-image shim detected")
PYTHON
    if otool -L "$binary" | tail -n +2 | grep -E '/JavaVirtualMachines/|/Contents/Home/|/epubcheck-native\.'; then
        echo "External JDK/build path in native checker"; exit 1
    fi
    codesign --force --sign - "$binary"
    codesign --verify --strict "$binary"
done
"$DEST/bin/epubcheck" --version | grep -F 'EPUBCheck v5.4.0'
# Compare the exact packaged native image against the JVM reference on all 471
# fixtures. Only the generated internal EPUB root UUID may differ.
python3 "$ROOT/Scripts/epubcheck-native/compare.py" "$DEST/bin/epubcheck" "$STAGE/parity" > parity.log 2>&1 || { tail -80 parity.log; exit 1; }
tail -6 parity.log
mkdir -p "$ROOT/build/EPUBCheckVerification"
cp "$STAGE/parity/comparison.jsonl" "$STAGE/cases.json" "$STAGE/config/reachability-metadata.json" "$ROOT/build/EPUBCheckVerification/"
# Keep all upstream notices, including embedded component notices that would
# otherwise disappear when transforming the original JARs into a native image.
mkdir -p "$DEST/licenses/EPUBCheck" "$DEST/licenses/GraalVM"
cp "$EP/LICENSE.txt" "$EP/THIRD-PARTY.txt" "$EP/README.txt" "$DEST/licenses/EPUBCheck/"
cp -R "$EP/licenses" "$DEST/licenses/EPUBCheck/"
cp "$GRAAL/LICENSE.txt" "$GRAAL/LICENSE_NATIVEIMAGE.txt" "$GRAAL/THIRD_PARTY_LICENSE.txt" "$GRAAL/release" "$DEST/licenses/GraalVM/"
cp -R "$GRAAL/legal" "$DEST/licenses/GraalVM/"
python3 - "$EP" "$DEST/licenses/EPUBCheck/jar-notices" <<'PY'
import pathlib, re, sys, zipfile
source,dest=map(pathlib.Path,sys.argv[1:])
for jar in [source/'epubcheck.jar',*sorted((source/'lib').glob('*.jar'))]:
    with zipfile.ZipFile(jar) as z:
        for info in z.infolist():
            p=pathlib.PurePosixPath(info.filename)
            if info.is_dir() or p.is_absolute() or '..' in p.parts: continue
            if not re.search(r'license|notice|copyright|copying|third.party',p.name,re.I): continue
            if info.file_size>2*1024*1024: continue
            target=dest/jar.name/pathlib.Path(*p.parts)
            target.parent.mkdir(parents=True,exist_ok=True)
            target.write_bytes(z.read(info))
PY
cp "$ROOT/Resources/EPUBCheck-NOTICES.md" "$DEST/NOTICES.md"
cp "$CACHE/graal-source.tar.gz" "$CACHE/labs-openjdk-source.tar.gz" "$CACHE/epubcheck-source.tar.gz" "$CACHE/Saxon-HE-11.4-sources.jar" "$SOURCES/"
# The exact distribution also ships its source ZIPs (including vendor changes).
cp "$GRAAL/lib/src.zip" "$SOURCES/graalvm-jdk-src.zip"
cp "$GRAAL/lib/svm/builder/svm.src.zip" "$SOURCES/graalvm-svm-src.zip"
cp "$GRAAL/release" "$SOURCES/graalvm-release.txt"
cp "$STAGE/config/reachability-metadata.json" "$SOURCES/native-reachability-metadata.json"
cp "$ROOT/Resources/EPUBCheck-NOTICES.md" "$SOURCES/README.md"
(cd "$SOURCES" && shasum -a 256 *.tar.gz *.jar *.zip *.json > SHA256SUMS.txt)
