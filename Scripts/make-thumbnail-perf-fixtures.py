#!/usr/bin/env python3
"""Generate private, disposable synthetic EPUBs for thumbnail profiling.

Requires Pillow in the benchmark environment (never installs dependencies).
Creates a NEW output directory; never overwrites existing files.
No input library, external images, fonts, network requests or user data.
"""
import argparse
import hashlib
import io
import json
from pathlib import Path
import random
import zipfile

try:
    from PIL import Image, ImageDraw, __version__ as pillow_version
except ImportError:
    raise SystemExit("Pillow is required in the disposable benchmark environment.")


SIZES = [(900, 1350), (1200, 1500), (1200, 800), (1000, 1000), (700, 1400), (1600, 1000)]
STAMP = (2026, 1, 1, 0, 0, 0)
SEED = 0xF0110


def digest(data):
    return hashlib.sha256(data).hexdigest()


def cover(index, revision=0):
    width, height = SIZES[(index - 1) % len(SIZES)]
    rng = random.Random(SEED + index * 31337 + revision * 10000019)
    image = Image.new("RGB", (width, height), tuple(rng.randrange(35, 155) for _ in range(3)))
    draw = ImageDraw.Draw(image)
    # Deterministic geometric illustrations, varied aspect ratios and local detail.
    for _ in range(36):
        x, y = rng.randrange(width), rng.randrange(height)
        x2 = min(width - 1, x + rng.randrange(12, max(13, width // 3)))
        y2 = min(height - 1, y + rng.randrange(12, max(13, height // 3)))
        color = tuple(rng.randrange(20, 235) for _ in range(3))
        draw.ellipse((x, y, x2, y2), fill=color)
    # The different files cannot collapse into a deduplicated identical cover.
    # An easily recognizable 12-cell identifier remains legible in small thumbnails.
    # The replacement uses a contrasting background as well as a changed pattern.
    panel = (245, 230, 190) if revision == 0 else (20, 35, 70)
    bit_on = (15, 35, 60) if revision == 0 else (245, 220, 90)
    bit_off = (160, 145, 120) if revision == 0 else (65, 105, 160)
    cell = width // 8
    left = (width - 4 * cell) // 2
    top = (height - 3 * cell) // 2
    draw.rectangle((left-cell//2, top-cell//2, left+4*cell+cell//2, top+3*cell+cell//2), fill=panel)
    code = index | (revision << 10)
    for bit in range(12):
        x, y = left + bit % 4 * cell, top + bit // 4 * cell
        draw.rectangle((x+cell//8, y+cell//8, x+7*cell//8, y+7*cell//8),
                       fill=bit_on if code & (1 << bit) else bit_off)
    out = io.BytesIO()
    image.save(out, format="JPEG", quality=88, subsampling=0, optimize=False, progressive=False)
    image.close()
    return out.getvalue(), width, height


def put(archive, name, data, compression=zipfile.ZIP_DEFLATED):
    info = zipfile.ZipInfo(name, STAMP)
    info.compress_type = compression
    info.create_system = 3
    info.external_attr = 0o100644 << 16
    archive.writestr(info, data)


def book(path, index, revision=0):
    jpeg, width, height = cover(index, revision)
    title = f"Fixture Book {index:03d}"
    author = f"Fixture Author {(index - 1) // 10 + 1:02d}"
    series = f"Fixture Series {(index - 1) // 5 + 1:02d}"
    opf = f'''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="id">urn:folio:thumbnail-fixture:{index:03d}</dc:identifier>
    <dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>en</dc:language>
    <dc:date>2026-01-01</dc:date>
    <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
    <meta property="belongs-to-collection" id="series">{series}</meta>
    <meta refines="#series" property="collection-type">series</meta>
    <meta refines="#series" property="group-position">{(index - 1) % 5 + 1}</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
    <item id="cover" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/>
  </manifest><spine><itemref idref="chapter"/></spine>
</package>'''
    chapter = f'''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" lang="en" xml:lang="en">
<head><title>{title}</title></head><body><h1>{title}</h1>
<p>Disposable generated fixture. This is not a real book.</p>
<p><img src="cover.jpg" alt="Synthetic geometric cover"/></p></body></html>'''
    nav = f'''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="en" xml:lang="en">
<head><title>Contents</title></head><body><nav epub:type="toc" id="toc"><h1>Contents</h1>
<ol><li><a href="chapter.xhtml">{title}</a></li></ol></nav></body></html>'''
    container = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="EPUB/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>'''
    with zipfile.ZipFile(path, "x") as archive:
        put(archive, "mimetype", b"application/epub+zip", zipfile.ZIP_STORED)
        put(archive, "META-INF/container.xml", container)
        put(archive, "EPUB/book.opf", opf)
        put(archive, "EPUB/nav.xhtml", nav)
        put(archive, "EPUB/chapter.xhtml", chapter)
        put(archive, "EPUB/cover.jpg", jpeg, zipfile.ZIP_STORED)
    return {"name": path.name, "index": index, "revision": revision, "width": width,
            "height": height, "jpeg_sha256": digest(jpeg), "epub_sha256": digest(path.read_bytes())}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="New directory under a disposable benchmark root")
    parser.add_argument("--count", type=int, default=300, help="1–300 synthetic books (default 300)")
    args = parser.parse_args()
    if not 1 <= args.count <= 300:
        parser.error("--count must be 1–300")
    # Fail closed on an existing folder/file/symlink, including an empty folder.
    root = args.destination
    root.mkdir(mode=0o700, parents=False, exist_ok=False)
    library, changes = root / "library", root / "changes"
    library.mkdir()
    changes.mkdir()
    rows = [book(library / f"Fixture-{index:03d}.epub", index) for index in range(1, args.count + 1)]
    replacement_index = min(151, args.count)
    replacement = book(changes / f"Fixture-{replacement_index:03d}.epub", replacement_index, revision=1)
    original_hashes = {row["jpeg_sha256"] for row in rows}
    if len(original_hashes) != args.count or replacement["jpeg_sha256"] in original_hashes:
        raise RuntimeError("Fixture cover hashes unexpectedly collide")
    manifest = {"seed": SEED, "pillow_version": pillow_version, "count": args.count,
                "books": rows, "replacement": replacement,
                "delete_index": min(249, args.count)}
    (root / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"{args.count} distinct synthetic EPUBs; replacement fixture and checksums in {root}")


if __name__ == "__main__":
    main()
