#!/usr/bin/env python3
"""Builds AboutBook.epub, the About this book test book, for the unit and UI test bundles.

Its package carries what About this book reads from a book's own file:
  - an HTML dc:description of several paragraphs, with entities and a line break,
    long enough that the sheet shows it collapsed behind More;
  - an ISBN as urn:isbn with hyphens, beside a uuid identifier that must not be taken for one.
Three short chapters follow. The output is deterministic, so rebuilding it does not change the files.
"""
import html
import pathlib
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUTPUTS = [ROOT / "LeafReaderTests/Fixtures/AboutBook.epub", ROOT / "LeafReaderUITests/Fixtures/AboutBook.epub"]
STAMP = (2026, 12, 5, 0, 0, 0)

DESCRIPTION = html.escape(
    "<p>A lighthouse keeper&rsquo;s daughter inherits the log her father kept for forty years, "
    "and with it the habit of noticing every ship that passes.</p>"
    "<p>Description second paragraph: over one winter she reads the log from the first entry, "
    "learning the names of the boats, the weather that brought them in, and the people who waited on the quay.<br/>"
    "Each entry is a few lines long.</p>"
    "<p>Description third paragraph: the harbour changes around her as the fishing fleet shrinks "
    "and the ferries grow larger, but the log keeps its own slow time.</p>"
    "<p>Description fourth paragraph: a quiet novel about attention, inheritance and the sea.</p>"
    "<p>Description last line: Leaf fixture text, not a real book.</p>")

FILLER = "The tide went out slowly over the flats, and the gulls followed it, calling to each other across the shining mud."


def page(title, body):
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">
<head><title>{title}</title></head>
<body>
<h1>{title}</h1>
{body}
</body>
</html>
"""


CHAPTERS = [(f"ch{n}.xhtml", f"Chapter {word}", "\n".join(f"<p>{FILLER} {word} paragraph {i}.</p>" for i in range(1, 9)))
            for n, word in [(1, "One"), (2, "Two"), (3, "Three")]]

NAV = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="en">
<head><title>Contents</title></head>
<body><nav epub:type="toc"><ol>
""" + "\n".join(f'<li><a href="{name}">{title}</a></li>' for name, title, _ in CHAPTERS) + """
</ol></nav></body>
</html>
"""

OPF = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:uuid:7e1c2b9a-3f4d-4e21-9c55-0a1b2c3d4e5f</dc:identifier>
<dc:identifier>urn:isbn:978-0-306-40615-7</dc:identifier>
<dc:title>The Keeper's Log</dc:title><dc:creator>Leaf Fixtures</dc:creator><dc:language>en</dc:language>
<dc:description>{DESCRIPTION}</dc:description>
<meta property="dcterms:modified">2026-12-05T00:00:00Z</meta>
</metadata>
<manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
""" + "\n".join(f'<item id="{name[:-6]}" href="{name}" media-type="application/xhtml+xml"/>' for name, _, _ in CHAPTERS) + """
</manifest>
<spine>""" + "".join(f'<itemref idref="{name[:-6]}"/>' for name, _, _ in CHAPTERS) + """</spine>
</package>
"""

CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
"""


def write(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as archive:
        def add(name, data, compress=zipfile.ZIP_DEFLATED):
            info = zipfile.ZipInfo(name, STAMP)
            info.compress_type = compress
            archive.writestr(info, data)
        add("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        add("META-INF/container.xml", CONTAINER)
        add("OEBPS/content.opf", OPF)
        add("OEBPS/nav.xhtml", NAV)
        for name, title, body in CHAPTERS:
            add("OEBPS/" + name, page(title, body))


if __name__ == "__main__":
    for output in OUTPUTS:
        write(output)
        print(output.relative_to(ROOT))
