// Today's portion: where a portion starts and stops in flowing text, and the stroke
// that marks the stop. A place is a collapsed CFI, never a text offset: the shared
// text walk in book-text.js stops at 400,000 characters, and this one does not.
// Nothing here edits a chapter's DOM or loads a chapter into the renderer.
import { Overlayer } from './foliate/overlayer.js';

const BLOCK = 'p,div,li,h1,h2,h3,h4,h5,h6,blockquote,section,article,header,footer,aside,figure,figcaption,main,'
    + 'pre,dl,dt,dd,table,caption,tr,td,th,ul,ol,address,hgroup,details,summary,body';
const SKIP = 'script,style,nav,rt,rp,noscript,template,[hidden],[aria-hidden="true"]';
const STROKE = 'leaf-portion-stop';
// A foot margin this tall (CSS px) is free for the two words under the page.
const FOOT = 8;
const space = character => /\s/.test(character);

// One reading position per view: the stop, the running progress search, the last detached chapter.
const states = new WeakMap();
function state(view) {
    let value = states.get(view);
    if (!value) {
        value = { stop: null, search: null, detached: null, toc: null, ranges: new WeakMap() };
        states.set(view, value);
    }
    return value;
}

// ── The walk ────────────────────────────────────────────────────────────────
// Readable text in document order: one '\n' per block boundary (a block, <br>, <hr>,
// a contents entry or a section), with every other character one to one with its own
// text node. A block's leading white space is dropped; white space is kept back until
// a later character of the same block follows it, so a walk cut short at any limit is
// a prefix of the longer walk, and a text offset means the same place in both.
class Walk {
    constructor(limit) {
        this.limit = limit;
        this.text = '';
        this.pieces = []; // {at, node, offset, length}: text[at…] is node.data[offset…]
        this.paragraphs = [];
        this.chapters = [];
        this.pending = 0; // 1: a paragraph ends before the next text; 2: a chapter does
        this.block = null;
        this.held = null; // white space waiting for the next character of its block
    }
    get full() { return this.text.length >= this.limit; }
    boundary(chapter) {
        this.held = null;
        const end = this.text.length;
        if (!end || this.text.endsWith('\n')) return;
        this.paragraphs.push(end);
        if (chapter) this.chapters.push(end);
        this.text += '\n';
    }
    element(node, targets) {
        const name = node.localName?.toLowerCase();
        if (name === 'br' || name === 'hr') this.pending = Math.max(this.pending, 1);
        if (targets?.has(node)) this.pending = 2;
    }
    textNode(node, start) {
        const block = node.parentElement?.closest(BLOCK) ?? null;
        if (this.block && block !== this.block) this.pending = Math.max(this.pending, 1);
        this.block = block;
        const data = node.data;
        let from = start;
        while (from < data.length && space(data[from])) from++;
        if (from === data.length) {
            // White space alone: one space between two words of the same block.
            if (!this.pending && !this.held && start < data.length && this.text && !this.text.endsWith('\n'))
                this.held = { node, offset: start, piece: ' ' };
            return;
        }
        if (this.pending) { this.boundary(this.pending === 2); this.pending = 0; }
        else if (this.text && !this.text.endsWith('\n')) from = start;
        let to = data.length;
        while (to > from && space(data[to - 1])) to--;
        if (this.held) { const { node: held, offset, piece } = this.held; this.held = null; this.add(held, offset, piece); }
        this.add(node, from, data.slice(from, to).replace(/[\n\r\t\f\v]/g, ' '));
        if (to < data.length) this.held = { node, offset: to, piece: data.slice(to).replace(/[\n\r\t\f\v]/g, ' ') };
    }
    add(node, offset, piece) {
        const room = this.limit - this.text.length;
        if (room <= 0 || !piece) return;
        if (piece.length > room) piece = piece.slice(0, room);
        this.pieces.push({ at: this.text.length, node, offset, length: piece.length });
        this.text += piece;
    }
    sectionEnd() { this.pending = 2; this.block = null; this.held = null; }
    bookEnd() {
        const end = this.text.length;
        if (end && !this.text.endsWith('\n')) {
            if (this.paragraphs.at(-1) !== end) this.paragraphs.push(end);
            if (this.chapters.at(-1) !== end) this.chapters.push(end);
        }
        this.pending = 0; this.held = null;
    }
    // The DOM point just after text[offset - 1], in that character's own text node.
    // A boundary's '\n' belongs to the character before it.
    pointAfter(offset) {
        for (let index = Math.min(offset, this.text.length) - 1; index >= 0; index--) {
            let low = 0, high = this.pieces.length - 1;
            while (low <= high) {
                const middle = (low + high) >> 1, piece = this.pieces[middle];
                if (index < piece.at) high = middle - 1;
                else if (index >= piece.at + piece.length) low = middle + 1;
                else {
                    let local = piece.offset + index - piece.at + 1;
                    // Never between the two halves of a surrogate pair.
                    if (/[\uD800-\uDBFF]/.test(piece.node.data[local - 1] ?? '') && local < piece.node.length) local++;
                    return { node: piece.node, offset: local };
                }
            }
        }
        return null;
    }
}

const rootOf = doc => doc?.body ?? doc?.documentElement;
function after(node, root) {
    while (node && node !== root && !node.nextSibling) node = node.parentNode;
    return !node || node === root ? null : node.nextSibling;
}
function skippedRoot(node, root) {
    const element = node.nodeType === 1 ? node : node.parentElement;
    const skipped = element?.closest(SKIP);
    return skipped && root.contains(skipped) && skipped !== root ? skipped : null;
}
// Visits the readable nodes of `doc` from a DOM point (or from the start), calling
// `visit(node, start)` for each until it returns true. Yields to the event loop every
// `slice` nodes when given, so a long section can be cancelled.
async function visitFrom(doc, point, visit, slice = 0) {
    const root = rootOf(doc);
    if (!root) return false;
    let current, start = 0;
    if (!point) current = root.firstChild;
    else if (point.node.nodeType === 3) { current = point.node; start = point.offset; }
    else if (point.offset < point.node.childNodes.length) current = point.node.childNodes[point.offset];
    else current = after(point.node, root);
    if (current && !root.contains(current)) return false;
    for (let skipped; current && (skipped = skippedRoot(current, root));) { current = after(skipped, root); start = 0; }
    const walker = doc.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
        acceptNode: node => node.nodeType === 1 && node.matches(SKIP) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    });
    let count = 0;
    while (current) {
        if (visit(current, start)) return true;
        start = 0;
        walker.currentNode = current;
        current = walker.nextNode();
        if (slice && ++count % slice === 0) await new Promise(resolve => setTimeout(resolve, 0));
    }
    return false;
}

// ── Sections and places ─────────────────────────────────────────────────────
function mounted(view, index) {
    return view.renderer?.getContents?.().find(item => item.index === index) ?? null;
}
// The chapter's document: the one on screen when it is mounted, else a sanitised
// detached copy (the last one is kept until another is needed).
async function documentOf(view, index, sanitize) {
    const content = mounted(view, index);
    if (content?.doc) return content.doc;
    const portion = state(view);
    if (portion.detached?.index === index) return portion.detached.doc;
    const section = view.book.sections[index];
    let doc = null;
    if (section?.createDocument) doc = await section.createDocument();
    else if (section?.load) doc = new DOMParser().parseFromString(await (await fetch(await section.load())).text(), 'text/html');
    if (doc) sanitize(doc);
    portion.detached = doc ? { index, doc } : null;
    return doc;
}
function flatten(items = []) {
    return items.flatMap(item => [item, ...flatten(item.subitems ?? item.children ?? [])]);
}
// The elements where a contents entry starts inside section `index`.
async function contentsTargets(view, index, doc) {
    const portion = state(view), book = view.book;
    if (!portion.toc) {
        portion.toc = [];
        for (const item of flatten(book.toc)) {
            if (item.href == null) continue;
            try {
                const [id, fragment] = await book.splitTOCHref?.(item.href) ?? [];
                let section = book.sections.findIndex(candidate => candidate.id === id);
                if (section < 0 && Number.isInteger(id)) section = id;
                if (section >= 0 && fragment != null && fragment !== '') portion.toc.push({ section, fragment });
            } catch { /* An entry that cannot be resolved names no chapter end. */ }
        }
    }
    const targets = new Set();
    for (const { section, fragment } of portion.toc) {
        if (section !== index) continue;
        try { const element = book.getTOCFragment?.(doc, fragment); if (element) targets.add(element); } catch { }
    }
    return targets;
}
// A place's section and DOM point in `doc`, or null when the locator does not match this copy.
function pointIn(view, locator, doc) {
    const target = view.resolveCFI(locator);
    let range = target?.anchor?.(doc);
    if (range && !range.cloneRange && range.nodeType) {
        const element = range;
        range = doc.createRange();
        range.setStart(element, 0);
    }
    if (!range?.startContainer || range.startContainer.ownerDocument !== doc) return null;
    const { startContainer: node, startOffset: offset } = range;
    if (node.nodeType === 3 ? offset > node.length : offset > node.childNodes.length) return null;
    return { node, offset };
}
async function resolve(view, locator, sanitize) {
    if (typeof locator !== 'string' || !locator.startsWith('epubcfi(')) return null;
    let index;
    try { index = view.resolveCFI(locator)?.index; } catch { return null; }
    if (!Number.isInteger(index) || !view.book.sections[index]) return null;
    const doc = await documentOf(view, index, sanitize);
    if (!doc) return null;
    try {
        const point = pointIn(view, locator, doc);
        return point ? { index, doc, point } : null;
    } catch { return null; }
}
function locatorOf(view, index, point) {
    const range = point.node.ownerDocument.createRange();
    range.setStart(point.node, point.offset);
    range.collapse(true);
    return view.getCFI(index, range);
}
// The book fraction at a point: the section's share of the book, as the reader's percent
// uses it, and the text before the point as a share of the section's text.
function progressAt(view, index, doc, point) {
    // getSectionFractions adds Number.EPSILON to each start.
    const fractions = (view.getSectionFractions?.() ?? []).map(value => Math.max(0, value - Number.EPSILON));
    const from = fractions[index] ?? 0, to = fractions[index + 1] ?? from;
    const root = rootOf(doc);
    let before = null, total = 0;
    if (root) {
        const range = doc.createRange();
        range.setStart(point.node, point.offset);
        const walker = doc.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
            acceptNode: node => node.nodeType === 1 ? node.matches(SKIP) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP
                : NodeFilter.FILTER_ACCEPT
        });
        const textPoint = point.node.nodeType === 3;
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
            if (before === null) {
                if (node === point.node) before = total + point.offset;
                else if (!textPoint && range.comparePoint(node, 0) >= 0) before = total;
            }
            total += node.length;
        }
    }
    const within = total ? Math.min(1, (before ?? total) / total) : 0;
    return Math.min(1, Math.max(0, from + (to - from) * within));
}
function place(view, index, doc, point) {
    return { locator: locatorOf(view, index, point), progress: progressAt(view, index, doc, point) };
}
const readable = (view, index) => view.book.sections[index] && view.book.sections[index].linear !== 'no';

// Walks from a place across sections in reading order until `limit` characters.
// `docs` maps each document walked to its section.
async function walkFrom(view, start, limit, sanitize, docs = new Map()) {
    const walk = new Walk(limit);
    let index = start.index, point = start.point, doc = start.doc, ended = false;
    for (;;) {
        if (doc) {
            docs.set(doc, index);
            const targets = await contentsTargets(view, index, doc);
            await visitFrom(doc, point, (node, offset) => {
                if (node.nodeType === 1) walk.element(node, targets);
                else walk.textNode(node, offset);
                return walk.full;
            });
            if (walk.full) break;
            walk.sectionEnd();
        }
        do index++; while (index < view.book.sections.length && !readable(view, index));
        if (index >= view.book.sections.length) { ended = true; break; }
        doc = await documentOf(view, index, sanitize);
        point = null;
    }
    if (ended) walk.bookEnd();
    return { walk, ended };
}
const laterText = (view, index) => view.book.sections.some((section, at) => at > index && readable(view, at) && section.size > 0);

// ── The calls ───────────────────────────────────────────────────────────────
export function createPortion(view, { sanitize, preferences }) {
    const fixed = () => !view?.book || view.isFixedLayout;
    const portion = state(view);

    // The first text on screen: the point before its first character.
    async function portionStart() {
        if (fixed()) return null;
        const range = view.lastLocation?.range;
        const cfi = view.lastLocation?.cfi;
        if (!range || !cfi) return null;
        let index;
        try { index = view.resolveCFI(cfi).index; } catch { return null; }
        let doc = range.startContainer.ownerDocument, point = { node: range.startContainer, offset: range.startOffset };
        // A page without text (a cover, a contents page) starts at the next text in reading order.
        for (;;) {
            let found = null;
            await visitFrom(doc, point, (node, offset) => {
                if (node.nodeType !== 3) return false;
                for (let at = offset; at < node.length; at++) if (!space(node.data[at])) { found = { node, offset: at }; return true; }
                return false;
            });
            if (found) return place(view, index, doc, found);
            do index++; while (index < view.book.sections.length && !readable(view, index));
            if (index >= view.book.sections.length) return null;
            doc = await documentOf(view, index, sanitize);
            point = null;
            if (!doc) return null;
        }
    }

    async function portionText({ start, limit }) {
        if (fixed()) return null;
        const from = await resolve(view, start?.locator ?? start, sanitize);
        if (!from) return null;
        const { walk, ended } = await walkFrom(view, from, Math.max(0, Math.floor(limit) || 0), sanitize);
        return { text: walk.text, paragraphs: walk.paragraphs, chapters: walk.chapters, end: ended };
    }

    // A place given by its locator, with its progress counted as every other place's is.
    async function portionAt({ locator }) {
        if (fixed()) return null;
        const at = await resolve(view, locator, sanitize);
        return at ? place(view, at.index, at.doc, at.point) : null;
    }

    async function portionLocate({ start, offset }) {
        if (fixed() || !(offset > 0)) return null;
        const from = await resolve(view, start?.locator ?? start, sanitize);
        if (!from) return null;
        const docs = new Map();
        const { walk } = await walkFrom(view, from, Math.floor(offset), sanitize, docs);
        if (offset > walk.text.length) return null;
        const found = walk.pointAfter(offset);
        const doc = found?.node.ownerDocument;
        return found && docs.has(doc) ? place(view, docs.get(doc), doc, found) : null;
    }

    async function portionAtProgress({ progress, after: notBefore, id }) {
        if (fixed()) return null;
        portion.search = id ?? Symbol('search');
        const search = portion.search;
        const current = () => portion.search === search && states.get(view) === portion && view.book;
        const sections = view.book.sections;
        const fractions = view.getSectionFractions?.() ?? [];
        const target = Math.min(1, Math.max(0, Number(progress) || 0));
        let index = sections.length - 1;
        for (let i = 0; i < sections.length; i++) {
            if (!readable(view, i)) continue;
            if ((fractions[i + 1] ?? 1) > target) { index = i; break; }
        }
        const from = notBefore ? await resolve(view, notBefore.locator ?? notBefore, sanitize) : null;
        if (!current()) return null;
        if (from && from.index > index) index = from.index;
        // Where the search starts in this section: the text share of `progress`, or `after`.
        let doc = from?.index === index ? from.doc : await documentOf(view, index, sanitize);
        if (!current() || !doc) return null;
        let point = null;
        const share = (fractions[index + 1] ?? 1) - (fractions[index] ?? 0);
        const within = share > 0 ? Math.min(1, Math.max(0, (target - (fractions[index] ?? 0)) / share)) : 0;
        if (within > 0) {
            let total = 0;
            await visitFrom(doc, null, node => { if (node.nodeType === 3) total += node.length; return !current(); }, 4000);
            if (!current()) return null;
            const goal = Math.floor(total * within);
            let seen = 0;
            await visitFrom(doc, null, node => {
                if (!current()) return true;
                if (node.nodeType !== 3) return false;
                if (seen + node.length > goal) { point = { node, offset: goal - seen }; return true; }
                seen += node.length;
                return false;
            }, 4000);
            if (!current()) return null;
        }
        if (from?.index === index) {
            if (!point) point = from.point;
            else {
                const range = doc.createRange();
                range.setStart(from.point.node, from.point.offset);
                if (range.comparePoint(point.node, point.offset) < 0) point = from.point;
            }
        }
        // The first paragraph or chapter end after the start, walked in slices.
        for (;;) {
            if (doc) {
                const targets = await contentsTargets(view, index, doc);
                const walk = new Walk(Infinity);
                await visitFrom(doc, point, (node, at) => {
                    if (!current()) return true;
                    if (node.nodeType === 1) walk.element(node, targets);
                    else walk.textNode(node, at);
                    return walk.paragraphs.length > 0;
                }, 2000);
                if (!current()) return null;
                // No end inside the section: its own end is a chapter end.
                const sectionEnd = !walk.paragraphs.length;
                const end = walk.pointAfter(sectionEnd ? walk.text.length : walk.paragraphs[0]);
                if (end) return { ...place(view, index, doc, end), toEnd: sectionEnd && !laterText(view, index) };
            }
            do index++; while (index < sections.length && !readable(view, index));
            if (index >= sections.length) break;
            doc = await documentOf(view, index, sanitize);
            if (!current()) return null;
            point = null;
        }
        // Nothing readable after the start: the book's last character.
        for (let last = sections.length - 1; last >= 0; last--) {
            if (!readable(view, last)) continue;
            const lastDoc = await documentOf(view, last, sanitize);
            if (!current()) return null;
            if (!lastDoc) continue;
            const walk = new Walk(Infinity);
            await visitFrom(lastDoc, null, (node, at) => { if (node.nodeType === 3) walk.textNode(node, at); return !current(); }, 4000);
            if (!current()) return null;
            const end = walk.pointAfter(walk.text.length);
            if (end) return { ...place(view, last, lastDoc, end), toEnd: true };
        }
        return null;
    }

    function cancelPortion({ id }) {
        if (portion.search === id) portion.search = null;
    }

    // ── The stroke ──────────────────────────────────────────────────────────
    function stopRange(content) {
        if (!portion.stop) return null;
        const cached = portion.ranges.get(content.doc);
        if (cached?.locator === portion.stop.locator) return cached.range;
        let range = null;
        try {
            if (view.resolveCFI(portion.stop.locator)?.index === content.index) {
                const point = pointIn(view, portion.stop.locator, content.doc);
                if (point) { range = content.doc.createRange(); range.setStart(point.node, point.offset); range.collapse(true); }
            }
        } catch { range = null; }
        portion.ranges.set(content.doc, { locator: portion.stop.locator, range });
        return range;
    }
    // The rectangle of the stop's last line: the character just before the stop.
    function lineRect(range) {
        const { startContainer: node, startOffset: offset } = range;
        const doc = node.ownerDocument;
        const character = doc.createRange();
        if (node.nodeType === 3 && offset > 0) {
            character.setStart(node, offset - 1); character.setEnd(node, offset);
        } else {
            // The point sits at a node's start: the last text before it.
            const walker = doc.createTreeWalker(rootOf(doc), NodeFilter.SHOW_TEXT);
            walker.currentNode = node.nodeType === 3 ? node : node.childNodes[offset] ?? node;
            let previous = walker.previousNode();
            while (previous && !previous.data.trim()) previous = walker.previousNode();
            if (!previous) return null;
            let end = previous.length;
            while (end > 0 && space(previous.data[end - 1])) end--;
            character.setStart(previous, Math.max(0, end - 1)); character.setEnd(previous, end);
        }
        const rects = [...character.getClientRects()].filter(rect => rect.width || rect.height);
        return rects.at(-1) ?? null;
    }
    // The text column that holds a line, in the chapter document's coordinates.
    function column(doc, rect) {
        const win = doc.defaultView, html = doc.documentElement;
        const style = win.getComputedStyle(html);
        const rtl = win.getComputedStyle(doc.body ?? html).direction === 'rtl';
        if (view.renderer?.scrolled) {
            const body = (doc.body ?? html).getBoundingClientRect();
            return { left: body.left, right: body.right, outside: rtl ? body.left : html.clientWidth - body.right, rtl };
        }
        const width = parseFloat(style.columnWidth), gap = parseFloat(style.columnGap) || 0;
        const padding = parseFloat(rtl ? style.paddingRight : style.paddingLeft) || 0;
        if (!(width > 0)) {
            const body = (doc.body ?? html).getBoundingClientRect();
            return { left: body.left, right: body.right, outside: gap / 2, rtl };
        }
        const step = width + gap;
        if (rtl) {
            const total = html.scrollWidth || html.getBoundingClientRect().width;
            const k = Math.max(0, Math.floor((total - rect.right - padding + gap / 2) / step));
            const right = total - padding - k * step;
            return { left: right - width, right, outside: Math.max(padding, 0), rtl };
        }
        const k = Math.max(0, Math.floor((rect.left - padding + gap / 2) / step));
        const left = padding + k * step;
        return { left, right: left + width, outside: Math.max(padding, 0), rtl };
    }
    function color() {
        const value = preferences() ?? {};
        return value.accent ?? (value.background === '#17232E' ? '#93CABB' : '#24776A');
    }
    function paint() {
        for (const content of view.renderer?.getContents?.() ?? []) {
            if (!content.overlayer) continue; // Never load a chapter to paint it.
            content.overlayer.remove(STROKE);
            const range = stopRange(content);
            if (!range) continue;
            const doc = content.doc;
            const vertical = /^(vertical|sideways)/.test(doc.defaultView.getComputedStyle(doc.body ?? doc.documentElement).writingMode);
            const target = { getClientRects: () => { const rect = lineRect(range); return rect ? [rect] : []; } };
            content.overlayer.add(STROKE, target, rects => {
                const group = document.createElementNS('http://www.w3.org/2000/svg', 'g');
                group.setAttribute('data-leaf-portion-stop', 'true');
                group.style.pointerEvents = 'none';
                const rect = rects[0];
                if (!rect) return group;
                const mark = document.createElementNS('http://www.w3.org/2000/svg', 'rect');
                const thickness = 3;
                if (vertical) {
                    const length = Math.max(6, rect.width * 0.8);
                    mark.setAttribute('x', rect.left + (rect.width - length) / 2);
                    mark.setAttribute('y', rect.bottom + 4);
                    mark.setAttribute('width', length);
                    mark.setAttribute('height', thickness);
                } else {
                    const box = column(doc, rect);
                    const room = Math.max(thickness + 2, box.outside);
                    const inset = Math.max(1, Math.min(room / 2, 10) - thickness / 2);
                    const length = Math.max(8, rect.height * 0.8);
                    mark.setAttribute('x', box.rtl ? box.left - inset - thickness : box.right + inset);
                    mark.setAttribute('y', rect.top + (rect.height - length) / 2);
                    mark.setAttribute('width', thickness);
                    mark.setAttribute('height', length);
                    group.setAttribute('data-leaf-column-left', box.left);
                    group.setAttribute('data-leaf-column-right', box.right);
                }
                mark.setAttribute('rx', thickness / 2);
                mark.setAttribute('fill', color());
                group.setAttribute('data-leaf-line-top', rect.top);
                group.setAttribute('data-leaf-line-bottom', rect.bottom);
                group.append(mark);
                return group;
            }, { interactive: false });
        }
    }
    const repaint = () => { if (portion.stop) queueMicrotask(paint); };
    view.addEventListener('create-overlay', repaint);
    view.addEventListener('relocate', repaint);

    async function setPortionStop(value) {
        const locator = value?.locator ?? null;
        if (fixed() || !locator) {
            portion.stop = null;
            for (const content of view.renderer?.getContents?.() ?? []) content.overlayer?.remove(STROKE);
            return { matched: false };
        }
        const found = await resolve(view, locator, sanitize);
        if (!found) {
            portion.stop = null;
            for (const content of view.renderer?.getContents?.() ?? []) content.overlayer?.remove(STROKE);
            return { matched: false };
        }
        portion.stop = { locator, index: found.index };
        paint();
        return { matched: true, ...stopState() };
    }

    // ── Before, showing, past ───────────────────────────────────────────────
    // A line rectangle and its viewport, in the top document's coordinates.
    function screenGeometry(content, rect) {
        const frame = content.doc.defaultView?.frameElement;
        if (!frame || !rect) return null;
        const box = frame.getBoundingClientRect();
        const clip = frame.getRootNode().getElementById?.('container')?.getBoundingClientRect();
        const left = rect.left + box.left, right = rect.right + box.left;
        const top = rect.top + box.top, bottom = rect.bottom + box.top;
        const area = { left: Math.max(0, clip?.left ?? 0), right: Math.min(innerWidth, clip?.right ?? innerWidth),
            top: Math.max(0, clip?.top ?? 0), bottom: Math.min(innerHeight, clip?.bottom ?? innerHeight) };
        const intersects = right > area.left + 1 && left < area.right - 1 && bottom > area.top + 1 && top < area.bottom - 1;
        return { left, right, top, bottom, clip, area, intersects };
    }
    function scrollStopState(content, { left, right, top, bottom, area }) {
        // The stroke is centered on this line. A sliver at the leading edge
        // can be visible before the reader has reached the stop.
        const doc = content.doc;
        const writingMode = doc.defaultView.getComputedStyle(doc.body ?? doc.documentElement).writingMode;
        if (writingMode === 'vertical-rl' || writingMode === 'vertical-lr') {
            // The paginator advances vertical Scroll from right to left.
            const middle = (left + right) / 2;
            if (middle > area.right) return 'past';
            if (middle <= area.left) return 'ahead';
        } else {
            const middle = (top + bottom) / 2;
            if (middle < area.top) return 'past';
            if (middle >= area.bottom) return 'ahead';
        }
        return 'showing';
    }
    // An image or blank page has no text range for the Pages comparison.
    function sideOfPage(content, { left, right, clip }) {
        const rtl = content.doc.defaultView.getComputedStyle(content.doc.body ?? content.doc.documentElement).direction === 'rtl';
        const before = right <= (clip?.left ?? 0), after = left >= (clip?.right ?? innerWidth);
        if (before || after) return before !== rtl ? 'past' : 'ahead';
        return 'showing';
    }
    function stopState() {
        if (!portion.stop || fixed()) return null;
        const location = view.lastLocation;
        const range = location?.range;
        if (!range) return null;
        let index;
        try { index = view.resolveCFI(location.cfi).index; } catch { return null; }
        const stopIndex = portion.stop.index;
        const stopContent = mounted(view, stopIndex);
        const stop = stopContent ? stopRange(stopContent) : null;
        const line = stop ? screenGeometry(stopContent, lineRect(stop)) : null;
        // Pages: a turn past a chapter's last page first lands on the blank page beyond it
        // (and back from the first page on the one before it), which shows no text.
        const renderer = view.renderer;
        const edge = !renderer?.scrolled && renderer?.pages > 2
            ? renderer.page >= renderer.pages - 1 ? 'end' : renderer.page < 1 ? 'start' : null : null;
        let value;
        if (stopIndex < index || (stopIndex === index && edge === 'end')) value = 'past';
        else if (stopIndex === index && edge === 'start') value = 'ahead';
        else if (renderer?.scrolled && line) value = scrollStopState(stopContent, line);
        else if (stopIndex > index) value = line?.intersects ? 'showing' : 'ahead';
        else if (!stop) value = 'ahead';
        else if (range.collapsed && !range.toString()) value = line ? sideOfPage(stopContent, line) : 'ahead';
        else {
            const start = range.cloneRange(); start.collapse(true);
            const end = range.cloneRange(); end.collapse(false);
            if (stop.compareBoundaryPoints(Range.START_TO_START, start) <= 0) value = 'past';
            else if (stop.compareBoundaryPoints(Range.START_TO_START, end) <= 0 || line?.intersects) value = 'showing';
            else value = 'ahead';
        }
        return { stop: value, stopFoot: value === 'showing' && Boolean(line?.intersects) && footIsFree(line) };
    }
    // Whether the band under the text, above the reader's bottom edge, is clear of text.
    function footIsFree(line) {
        if (!view.renderer?.scrolled) {
            const bottom = line.clip?.bottom ?? innerHeight;
            return innerHeight - bottom >= FOOT;
        }
        // Scroll: text runs to the bottom edge unless a section ends on screen.
        let lowest = line.bottom;
        for (const content of view.renderer.getContents?.() ?? []) {
            const frame = content.doc.defaultView?.frameElement?.getBoundingClientRect();
            if (!frame || frame.bottom <= 0 || frame.top >= innerHeight) continue;
            // The section's last text, found from its end.
            const root = rootOf(content.doc);
            const walker = content.doc.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            let node = root;
            while (node.lastChild) node = node.lastChild;
            walker.currentNode = node;
            let last = node.nodeType === 3 && node.data.trim() ? node : null;
            while (!last && (node = walker.previousNode())) if (node.data.trim()) last = node;
            if (!last) continue;
            const range = content.doc.createRange();
            range.selectNodeContents(last);
            const rects = range.getClientRects();
            const bottom = rects.length ? rects[rects.length - 1].bottom + frame.top : innerHeight;
            // The section's text continues below the screen.
            lowest = Math.max(lowest, Math.min(innerHeight, bottom));
        }
        return innerHeight - lowest >= FOOT;
    }

    return { portionStart, portionText, portionLocate, portionAt, portionAtProgress, cancelPortion, setPortionStop, stopState,
        refresh: repaint };
}
