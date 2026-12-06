// Footnote peek: decides whether an in-book link points at a note and reads that
// note from a detached copy of its section. The rendered chapter, the selection
// and the reading place are untouched, so closing the note leaves the reader on
// the same line. Anything not recognised as a note keeps the ordinary link path.
//
// Recognised:
//  1. a reference marked as a note: epub:type="noteref" or role="doc-noteref";
//  2. a superscript reference (<sup>, or vertical-align: super) that is not a backlink;
//  3. a plain anchor whose text is a note marker ("4", "[4]", "(iv)", "*", "†");
// and for 2 and 3 the target must itself look like a note: marked footnote/endnote/
// rearnote/note (epub:type or doc- role), an <aside>, an item in a marked
// footnotes/endnotes list, or a short paragraph, list item or block.

const OPS = 'http://www.idpf.org/2007/ops';
// Characters of note text shown in the sheet; longer notes offer the full place in the book.
export const NOTE_TEXT_LIMIT = 4000;
// An unmarked target longer than this is a passage, not a note, so the link is followed.
export const PLAIN_NOTE_LIMIT = 1500;

const MARKER = /^[[(]?\s*(?:\d{1,4}[a-z]?|[a-z]|[ivxlc]{1,7}|[*†‡§¶#]{1,3})\s*[\])]?\.?$/i;
const NOTE_TYPES = ['footnote', 'endnote', 'rearnote', 'note'];
const NOTE_LISTS = ['footnotes', 'endnotes', 'rearnotes'];
const INLINE = 'a, span, sup, sub, em, strong, i, b, small, big, cite, abbr';
const NOTE_BLOCKS = new Set(['P', 'LI', 'DD', 'DT', 'DIV', 'ASIDE', 'BLOCKQUOTE', 'TD', 'SECTION', 'TR']);
const TEXT_BLOCKS = new Set(['P', 'DIV', 'LI', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'BLOCKQUOTE', 'TR', 'SECTION',
    'ARTICLE', 'ASIDE', 'PRE', 'DT', 'DD', 'FIGCAPTION', 'TD', 'TH', 'BR', 'HR', 'TABLE', 'UL', 'OL']);

function types(el) {
    const found = new Set();
    if (el?.nodeType !== 1) return found;
    for (const value of [el.getAttributeNS?.(OPS, 'type'), el.getAttribute('epub:type'), el.getAttribute('role')])
        for (const word of (value || '').split(/\s+/)) if (word) found.add(word.toLowerCase().replace(/^doc-/, ''));
    return found;
}
const has = (el, names) => { const found = types(el); return names.some(name => found.has(name)); };
const markerText = a => (a.textContent || '').replace(/\s+/g, ' ').trim();

function isSuper(el) {
    if (!el || el.nodeType !== 1) return false;
    if (el.closest('sup')) return true;
    const align = el.ownerDocument?.defaultView?.getComputedStyle?.(el)?.verticalAlign;
    return align === 'super' || align === 'top' || align === 'text-top';
}

/// How the reference itself reads as a note, before its target is loaded; null for an ordinary link.
export function noteReference(a, href) {
    if (!a || !href || !String(href).includes('#')) return null;
    if (has(a, ['backlink'])) return null;
    if (has(a, ['noteref'])) return 'marked';
    if (isSuper(a) || (a.children.length === 1 && isSuper(a.children[0]))) return 'superscript';
    return MARKER.test(markerText(a)) ? 'plain' : null;
}

function markedNote(el) {
    for (let node = el; node && node.nodeType === 1 && node.tagName !== 'BODY'; node = node.parentElement) {
        if (has(node, NOTE_TYPES) || node.tagName === 'ASIDE') return node;
        if (has(node, NOTE_LISTS)) return el.closest('li') || null;
    }
    return null;
}

function blockFor(el, doc) {
    let node = el;
    while (node.matches(INLINE) && node.parentElement) node = node.parentElement;
    if (node === doc.body) {
        // <a id="n4"/> directly in the body, followed by the note's paragraph.
        const next = el.nextElementSibling;
        return next && !next.matches(INLINE) ? next : null;
    }
    return node;
}

function paragraphs(root) {
    const doc = root.ownerDocument;
    const walker = doc.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
        acceptNode: node => node.nodeType === 1 && node.matches('script,style,[hidden],[aria-hidden="true"]')
            ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    });
    let text = '', node;
    while ((node = walker.nextNode()) && text.length <= NOTE_TEXT_LIMIT * 2) {
        if (node.nodeType === 1) { if (TEXT_BLOCKS.has(node.tagName.toUpperCase())) text += '\n'; continue; }
        text += node.data.replace(/\s+/g, ' ');
    }
    return text.split('\n').map(line => line.replace(/ +/g, ' ').trim()).filter(Boolean).join('\n\n');
}

/// Reads the note a reference points at, or null when the target is not recognised as a note.
export async function peekNote(view, a, href, prepare) {
    const kind = noteReference(a, href);
    if (!kind) return null;
    const target = await view?.book?.resolveHref?.(href);
    const section = Number.isInteger(target?.index) ? view.book.sections?.[target.index] : null;
    if (!section?.createDocument || typeof target.anchor !== 'function') return null;
    let doc = await section.createDocument();
    if (prepare) doc = prepare(doc);
    let el = null;
    try { el = target.anchor(doc); } catch {}
    if (!el || el.nodeType !== 1 || el === doc.body || el === doc.documentElement) return null;
    let note = markedNote(el);
    if (!note) {
        note = blockFor(el, doc);
        if (!note || !NOTE_BLOCKS.has(note.tagName.toUpperCase()) || note.querySelector('h1,h2,h3,h4,h5,h6')) return null;
        if (kind !== 'marked' && (note.textContent || '').length > PLAIN_NOTE_LIMIT) return null;
    }
    if (/^H[1-6]$/i.test(note.tagName)) return null;
    // Leave out the way back to the reference: it is the place the reader never left.
    const copy = note.cloneNode(true);
    const ids = [a.id, a.parentElement?.id].filter(Boolean);
    for (const link of copy.querySelectorAll('a[href]')) {
        const back = has(link, ['backlink']) || ids.some(id => link.getAttribute('href').endsWith('#' + id));
        if (back && (has(link, ['backlink']) || MARKER.test(markerText(link)) || /^[↩↑^⤴]+$/.test(markerText(link)))) link.remove();
    }
    const text = paragraphs(copy);
    if (!text) return null;
    const label = markerText(a).replace(/^[[(]\s*|\s*[\])]\.?$/g, '').slice(0, 24);
    return { text: text.slice(0, NOTE_TEXT_LIMIT), truncated: text.length > NOTE_TEXT_LIMIT, label: MARKER.test(markerText(a)) ? label : '',
        href: String(href), kind };
}
