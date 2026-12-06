import {languageText} from './metadata-text.js';

// Plain text for the on-device chat index. Reads a detached copy of one section;
// the rendered chapter, selection and viewport are untouched. Section text and
// reading boundaries use the same walk, so offsets agree.
const BLOCKS = new Set(['P', 'DIV', 'LI', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'BLOCKQUOTE', 'TR', 'SECTION',
    'ARTICLE', 'PRE', 'DT', 'DD', 'FIGCAPTION', 'TD', 'TH', 'BR', 'HR', 'TABLE', 'UL', 'OL']);
const LIMIT = 400000;

function walk(doc, end, before = null, textNodes = null) {
    const root = doc?.body ?? doc?.documentElement;
    if (!root) return {text: '', offset: 0};
    const walker = doc.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
        acceptNode: node => node.nodeType === 1 && node.matches('script,style,nav,[hidden],[aria-hidden="true"]')
            ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    });
    let text = '', offset = null, node;
    while ((node = walker.nextNode()) && text.length < LIMIT) {
        if (before && before.comparePoint(node, 0) > 0) break;
        if (node.nodeType === 1) {
            if (BLOCKS.has(node.tagName.toUpperCase()) && text && !text.endsWith('\n')) text += '\n';
            continue;
        }
        if (end && offset === null) {
            if (end.comparePoint(node, 0) > 0) offset = text.length;
            else if (end.endContainer === node) offset = text.length + end.endOffset;
        }
        const count = Math.min(LIMIT - text.length, before?.startContainer === node ? before.startOffset : node.length);
        if (count > 0) {
            textNodes?.push({node, start: text.length, count});
            text += node.data.slice(0, count);
        }
        if (before?.startContainer === node) break;
    }
    const truncated = text.length === LIMIT;
    return {text: text.slice(0, LIMIT), offset: Math.min(offset ?? text.length, LIMIT), truncated};
}

async function detached(section, prepare) {
    let doc = null;
    if (section?.createDocument) doc = await section.createDocument();
    else if (section?.load) {
        const url = await section.load();
        doc = new DOMParser().parseFromString(await (await fetch(url)).text(), 'text/html');
    }
    return doc && prepare ? prepare(doc) : doc;
}

export async function sectionText(view, index, prepare) {
    const section = view?.book?.sections?.[index];
    if (!section) throw new Error('No such section');
    const label = languageText(view.getProgressOf?.(index)?.tocItem?.label) || '';
    if (section.linear === 'no') return {label, text: ''};
    return {label, text: walk(await detached(section, prepare)).text};
}

// The reader's position: everything up to the end of the visible page or selection.
// With `start`, everything before the first text of that page instead, and as `end`
// everything before the first text after it; `exact` then says whether the place was
// found in this copy of the book.
export async function textBoundary(view, locator, prepare, start = false) {
    const target = view.resolveCFI(locator);
    const index = target?.index;
    if (!Number.isInteger(index)) return null;
    const doc = await detached(view.book.sections[index], prepare);
    let range = null;
    try { range = target.anchor?.(doc); } catch {}
    // An unresolvable anchor excludes the whole current section, never reveals it.
    if (!range?.endContainer || range.endContainer.ownerDocument !== doc) return {section: index, offset: 0, exact: false};
    if (!start) return {section: index, offset: walk(doc, range).offset, exact: true};
    // The white space between two pages belongs to neither of them.
    const {text, offset} = walk(doc, range);
    let end = offset;
    while (end < text.length && /\s/.test(text[end])) end++;
    const first = range.cloneRange();
    first.collapse(true);
    return {section: index, offset: walk(doc, first).offset, end, exact: true};
}

// Use the same sanitized chapter as the renderer. Only ranges wholly before
// the selected start are searched or used to make excerpts.
export async function earlierMentions(view, {term, locator, hitLimit, sectionLimit, before, after}, prepare, current) {
    const items = [];
    const owner = view?.resolveCFI?.(locator);
    if (!view || !Number.isInteger(owner?.index) || !view.book.sections[owner.index] || !term)
        return {items, incomplete: true};
    const oldest = Math.max(0, owner.index - sectionLimit + 1);
    let incomplete = oldest > 0;
    for (let index = owner.index; index >= oldest && items.length < hitLimit && current(); index--) {
        const section = view.book.sections[index];
        if (section.linear === 'no') continue;
        try {
            const doc = await detached(section, prepare);
            if (!current()) break;
            if (!doc) { incomplete = true; continue; }
            const cutoff = index === owner.index ? owner.anchor?.(doc)?.cloneRange() : null;
            if (index === owner.index && !cutoff) { incomplete = true; continue; }
            cutoff?.collapse(true);
            const nodes = [];
            const {text, truncated} = walk(doc, null, cutoff, nodes);
            incomplete ||= truncated;
            let until = text.length;
            let nodeIndex = nodes.length - 1;
            while (until >= term.length && items.length < hitLimit) {
                const start = text.lastIndexOf(term, until - term.length);
                if (start < 0) break;
                until = start;
                while (nodeIndex >= 0 && nodes[nodeIndex].start > start) nodeIndex--;
                const node = nodes[nodeIndex];
                if (!node || start >= node.start + node.count) continue;
                const range = doc.createRange();
                range.setStart(node.node, start - node.start);
                range.collapse(true);
                const from = Math.max(0, start - before);
                const to = Math.min(text.length, start + term.length + after);
                const snippet = `${from ? '…' : ''}${text.slice(from, to).replace(/\s+/gu, ' ').trim()}${to < text.length ? '…' : ''}`;
                const label = languageText(view.getProgressOf(index, range)?.tocItem?.label) || `Section ${index + 1}`;
                items.push({locator: view.getCFI(index, range), label, snippet});
            }
        } catch { incomplete = true; }
    }
    return {items, incomplete};
}
