#!/usr/bin/env python3
"""Builds Footnotes.epub, the footnote-peek test book, for the unit and UI test bundles.

One chapter holds a reference for each markup pattern plus two ordinary links:
  1  epub:type="noteref" -> <aside epub:type="footnote"> in the same chapter (two paragraphs)
  2  <sup><a>             -> back-of-book <li epub:type="endnote"> with a backlink
  3  role="doc-noteref"   -> <li role="doc-endnote"> in a role="doc-endnotes" list
  4  plain "[4]" anchor   -> Gutenberg-style <p class="footnote"><a id href=back>[4]</a> text</p>
  *  plain "*" anchor     -> <a id/> directly in the body, followed by the note's paragraph
  ordinary links          -> "Chapter Two" (no fragment) and "the harbour scene" (a heading)
The output is deterministic, so rebuilding it does not change the files.
"""
import pathlib
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUTPUTS = [ROOT / "LeafReaderTests/Fixtures/Footnotes.epub", ROOT / "LeafReaderUITests/Fixtures/Footnotes.epub"]
STAMP = (2026, 12, 5, 0, 0, 0)

FILLER = ("The tide went out slowly over the flats, and the gulls followed it, "
          "calling to each other across the shining mud.")


def page(title, body, lang="en"):
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="{lang}" lang="{lang}">
<head><title>{title}</title><style>aside {{ font-size: 0.85em; }} .footnote {{ font-size: 0.85em; }}</style></head>
<body>
{body}
</body>
</html>
"""


CHAPTER_ONE = page("Chapter One", f"""<h1>Chapter One</h1>
<p>Footnote harbour line one. The pilot boat waited at the mouth of the river<a epub:type="noteref" href="#fn1" id="r1">1</a> while the ferry turned.</p>
<p>Endnote harbour line two. The lighthouse keeper kept a log<sup><a href="notes.xhtml#en2" id="r2">2</a></sup> of every ship.</p>
<p>Role harbour line three. The charts were older than the harbour<a role="doc-noteref" href="notes.xhtml#en3" id="r3">3</a> itself.</p>
<p>Plain harbour line four. Nobody remembered who built the pier <a href="notes.xhtml#n4" id="r4">[4]</a> on the north side.</p>
<p>Star harbour line five. The fog bell rang twice <a href="notes.xhtml#n5" id="r5">*</a> before dawn.</p>
<p>Ordinary links line six. Read on in <a href="ch2.xhtml" id="toChapterTwo">Chapter Two</a> or skip to <a href="ch2.xhtml#scene" id="toScene">the harbour scene</a>.</p>
<aside epub:type="footnote" id="fn1"><p>Aside footnote first paragraph: the river mouth silted up every spring.</p><p>Aside footnote second paragraph: dredgers came in May.</p></aside>
""" + "\n".join(f"<p>{FILLER} Filler paragraph {i}.</p>" for i in range(1, 25)))

CHAPTER_TWO = page("Chapter Two", "<h1>Chapter Two</h1>\n" + "\n".join(f"<p>{FILLER} Second chapter paragraph {i}.</p>" for i in range(1, 6))
                   + '\n<h2 id="scene">The harbour scene</h2>\n<p>The harbour scene opens at night.</p>')

NOTES = page("Notes", """<h1>Notes</h1>
<section epub:type="endnotes">
<ol>
<li id="en2" epub:type="endnote"><p>Endnote list text: the log ran to forty volumes. <a href="ch1.xhtml#r2" epub:type="backlink">↩</a></p></li>
</ol>
</section>
<ol role="doc-endnotes">
<li id="en3" role="doc-endnote"><p>Role endnote text: the oldest chart is dated 1702. <a href="ch1.xhtml#r3" role="doc-backlink">↩</a></p></li>
</ol>
<p class="footnote"><a id="n4" href="ch1.xhtml#r4">[4]</a> Plain anchor note text: the pier was built by the parish.</p>
<a id="n5"></a>
<p>Star note text: the bell was cast in Bristol.</p>
""")

NAV = page("Contents", """<nav epub:type="toc"><ol>
<li><a href="ch1.xhtml">Chapter One</a></li>
<li><a href="ch2.xhtml">Chapter Two</a></li>
<li><a href="notes.xhtml">Notes</a></li>
</ol></nav>""")

OPF = """<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:uuid:5d0c4c8e-5f2b-4c39-9a51-f00710e5ee14</dc:identifier>
<dc:title>Footnotes</dc:title><dc:creator>Leaf Fixtures</dc:creator><dc:language>en</dc:language>
<meta property="dcterms:modified">2026-12-05T00:00:00Z</meta>
</metadata>
<manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
<item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
<item id="notes" href="notes.xhtml" media-type="application/xhtml+xml"/>
</manifest>
<spine><itemref idref="ch1"/><itemref idref="ch2"/><itemref idref="notes"/></spine>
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
        add("OEBPS/ch1.xhtml", CHAPTER_ONE)
        add("OEBPS/ch2.xhtml", CHAPTER_TWO)
        add("OEBPS/notes.xhtml", NOTES)


if __name__ == "__main__":
    for output in OUTPUTS:
        write(output)
        print(output.relative_to(ROOT))
