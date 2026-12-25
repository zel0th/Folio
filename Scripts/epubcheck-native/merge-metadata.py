"""Keep all upstream non-class resource paths and traced reflective/JDK resources.

All classpath JARs are the hash-verified original EPUBCheck distribution.
This does not infer or omit new schema assets based on an example EPUB.
"""
import json, pathlib, sys, zipfile
source, original, additional, destination = map(pathlib.Path, sys.argv[1:])
data = json.loads(original.read_text())
# Collect union of both platforms' traces when supplied. For reflection with
# same type but differing methods the Native Image format accepts duplicates
# and unions registration. Exact duplicate objects are removed.
if additional.is_file():
    for key, values in json.loads(additional.read_text()).items():
        if not isinstance(values, list): continue
        data.setdefault(key, []).extend(values)
resources = data.setdefault('resources', [])
files = set()
for jar in [source/'epubcheck.jar', *sorted((source/'lib').glob('*.jar'))]:
    with zipfile.ZipFile(jar) as archive:
        for filename in archive.namelist():
            if filename.endswith(('.class','/')):
                continue
            if any(x in filename for x in ('*','?','[',']','\\')):
                raise ValueError(f'Unexpected resource glob metacharacter: {filename}')
            files.add(filename)
resources.extend({'glob': f} for f in sorted(files))
for key, values in list(data.items()):
    if isinstance(values, list):
        unique={json.dumps(x,sort_keys=True):x for x in values}
        data[key]=[unique[k] for k in sorted(unique)]
destination.parent.mkdir(parents=True,exist_ok=True)
destination.write_text(json.dumps(data,indent=2)+'\n')
print(f'EPUBCheck runtime assets: {len(files)} upstream paths, {len(data["resources"])} metadata entries')
