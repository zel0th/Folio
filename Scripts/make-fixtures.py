#!/usr/bin/env python3
"""Generate original, disposable EPUB 3 fixtures for manual Folio checks."""
from pathlib import Path
import html
import struct
import zlib
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / "build" / "Fixtures"
DEST.mkdir(parents=True, exist_ok=True)


def png(width, height, base):
    rows = []
    for y in range(height):
        row = bytearray([0])
        for x in range(width):
            glow = max(0.0, 1 - abs(x / width - 0.7) - abs(y / height - 0.3))
            band = 30 if 0.18 < y / height < 0.21 or 0.74 < y / height < 0.76 else 0
            row.extend(min(255, int(c + 40 * glow + band)) for c in base)
        rows.append(row)

    def chunk(kind, content):
        return struct.pack(">I", len(content)) + kind + content + struct.pack(">I", zlib.crc32(kind + content))

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b""))


BOOKS = [
    ("Атлас дальних берегов", "Михаил Северин", "Дневники пути", "1", "2024", (25, 67, 82)),
    ("Дом у северной воды", "Михаил Северин", "Дневники пути", "2", "2025", (43, 78, 70)),
    ("Тихий свет", "Анна Лесная", "", "", "2023", (103, 67, 46)),
]

for index, (title, author, series, number, year, color) in enumerate(BOOKS, 1):
    esc = html.escape
    series_metadata = (f'<meta property="belongs-to-collection" id="series">{esc(series)}</meta>'
                       f'<meta refines="#series" property="collection-type">series</meta>'
                       f'<meta refines="#series" property="group-position">{number}</meta>') if series else ""
    opf = f'''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id" xml:lang="ru">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="book-id">urn:folio:fixture:{index}</dc:identifier>
    <dc:title>{esc(title)}</dc:title><dc:creator>{esc(author)}</dc:creator>
    <dc:language>ru</dc:language><dc:date>{year}</dc:date>
    <dc:publisher>Folio · демонстрационные материалы</dc:publisher>
    <dc:description>Вымышленная книга с коротким оригинальным текстом для проверки приложения.</dc:description>
    <meta property="dcterms:modified">2026-11-01T00:00:00Z</meta>{series_metadata}
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
    <item id="style" href="style.css" media-type="text/css"/>
    <item id="cover-image" href="cover.png" media-type="image/png" properties="cover-image"/>
  </manifest><spine><itemref idref="chapter"/></spine>
</package>'''
    chapter = f'''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="ru"><head><title>{esc(title)}</title>
<link rel="stylesheet" type="text/css" href="style.css"/></head><body>
<h1>{esc(title)}</h1><p class="byline">{esc(author)}</p>
<p>Утро начиналось с тишины. На столе лежала карта, а за окном медленно светлело море.</p>
<p>Путешествие ещё не началось, но первая строка дневника уже была написана: «Сегодня я учусь замечать».</p>
<p>Это короткий оригинальный демонстрационный текст. Имена авторов и названия вымышлены.</p>
<pre>  Пробелы в этом блоке должны сохраниться.\n  Строка 2.</pre>
</body></html>'''
    nav = f'''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="ru">
<head><title>Оглавление</title></head><body><nav epub:type="toc"><h1>Оглавление</h1>
<ol><li><a href="chapter.xhtml">{esc(title)}</a></li></ol></nav></body></html>'''
    filename = f"{year}_{author}_{series}_{title}.epub" if series else f"{author}_{title}.epub"
    with zipfile.ZipFile(DEST / filename, "w") as archive:
        archive.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        archive.writestr("META-INF/container.xml", '<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="EPUB/package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>', compress_type=zipfile.ZIP_DEFLATED)
        for name, data in {"EPUB/package.opf": opf, "EPUB/chapter.xhtml": chapter, "EPUB/nav.xhtml": nav,
                           "EPUB/style.css": 'body { font-family: Georgia, serif; line-height: 1.65; margin: 3em; }\n/* Ordinary comment */\nh1 { font-size: 2em; }\n.byline { color: #58777a; }\n',
                           "EPUB/cover.png": png(360, 540, color)}.items():
            archive.writestr(name, data, compress_type=zipfile.ZIP_DEFLATED)
    print(DEST / filename)
