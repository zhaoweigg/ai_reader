import { Overlayer } from './foliate/overlayer.js';
import { languageText } from './metadata-text.js';

// Each request returns one bounded passage and a CFI cursor. Detached chapter
// documents are temporary; speech never renders or retains the whole book.
const excluded = 'script,style,noscript,template,rt, [hidden], [aria-hidden="true"]';
const limit = 800;
const sources = new WeakMap();
export function clearReadAloud(view) {
    clearSpokenRange(view);
    const source = sources.get(view);
    if (source) { source.epoch++; source.doc = null; source.index = null; }
}

function readable(node) {
    if (!node.data || node.parentElement?.closest(excluded)) return false;
    const win = node.ownerDocument.defaultView;
    if (win) {
        const style = win.getComputedStyle(node.parentElement);
        if (style.display === 'none' || style.visibility === 'hidden') return false;
    }
    return true;
}

function readingBlock(node) {
    return node.parentElement.closest('p,div,li,h1,h2,h3,h4,h5,h6,blockquote,td,tr,pre,figcaption,dt,dd,section,article') ?? node.ownerDocument.body;
}

function hasBreakBetween(doc, breaks, last, lastEnd, node, start) {
    if (!breaks.length) return false;
    const gap = doc.createRange(); gap.setStart(last, lastEnd); gap.setEnd(node, start);
    return breaks.some(br => gap.intersectsNode(br));
}

function passageEnd(text, start) {
    let end = Math.min(text.length, start + limit);
    if (end < text.length && /[\uD800-\uDBFF]/.test(text[end - 1])) --end;
    const candidate = text.slice(start, end);
    // Prefer complete sentences; otherwise break at a word or at a safe UTF-16
    // boundary for languages that do not use spaces between words.
    const matches = [...candidate.matchAll(/[.!?。！？](?:[”’"']|\s|$)/gu)];
    const sentence = matches.at(-1);
    if (sentence && sentence.index > 80) return start + sentence.index + sentence[0].length;
    if (end < text.length) {
        const space = candidate.lastIndexOf(' ');
        if (space > limit / 2) end = start + space + 1;
    }
    return end;
}

function resolveStop(position, index, doc) {
    if (position?.index !== index) return null;
    // A mark from a different copy can name a node or offset we do not have.
    try { return position.anchor?.(doc); }
    catch { return null; }
}

export async function readAloudChunk(view, locator, stop, sanitize = doc => doc) {
    if (!view?.book) throw new Error('Open a book before listening.');
    let source = sources.get(view);
    if (!source) { source = { epoch: 0 }; sources.set(view, source); }
    const epoch = source.epoch;
    const resolved = locator?.startsWith('section:') ? { index: Number(locator.slice(8)) }
        : locator ? view.resolveNavigation(locator) : view.resolveNavigation(view.lastLocation?.cfi);
    if (!resolved || !Number.isInteger(resolved.index) || resolved.index < 0) throw new Error('This listening position is unavailable. Start again from the page.');
    const stopPosition = stop?.startsWith('epubcfi(') ? view.resolveNavigation(stop) : null;
    const book = view.book;
    for (let index = resolved.index; index < book.sections.length; ++index) {
        if (view.book !== book || source.epoch !== epoch) throw new Error('Listening was stopped.');
        const section = book.sections[index];
        if (index !== resolved.index && section.linear === 'no') continue;
        const mounted = view.renderer.getContents?.().find(item => item.index === index)?.doc;
        const cached = source.index === index ? source.doc : null;
        const doc = mounted ?? cached ?? await section.createDocument?.();
        if (view.book !== book || source.epoch !== epoch) throw new Error('Listening was stopped.');
        if (doc && !mounted && !cached) sanitize(doc);
        // Keep at most one detached text document. Never retain mounted iframe
        // documents: their lifetime belongs to the reader's bounded window.
        source.doc = mounted ? null : doc; source.index = index;
        if (!doc?.body) continue; // Image-only pages have no text to synthesize.
        let anchor = index === resolved.index ? resolved.anchor?.(doc) : null;
        if (anchor && !anchor.cloneRange && anchor.nodeType) {
            const range = doc.createRange(); range.selectNodeContents(anchor); anchor = range;
        }
        const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
        let node, first, last, lastEnd, block, breaks, remaining = limit;
        const parts = [], pieces = [];
        let spokenOffset = 0;
        while ((node = walker.nextNode())) {
            if (!readable(node)) continue;
            let start = 0;
            if (anchor) {
                const point = doc.createRange(); point.setStart(node, node.length); point.collapse(true);
                if (point.compareBoundaryPoints(Range.START_TO_START, anchor) <= 0) continue;
                if (node === anchor.startContainer) start = anchor.startOffset;
                else {
                    point.setStart(node, 0);
                    if (point.compareBoundaryPoints(Range.START_TO_START, anchor) < 0) continue;
                }
            }
            const parent = readingBlock(node);
            if (first && parent !== block) break;
            if (first && hasBreakBetween(doc, breaks, last, lastEnd, node, start)) {
                // The separator only exists in the spoken string, not the DOM.
                parts.push('\n');
                spokenOffset++;
                if (--remaining <= 0) break;
            }
            let end = Math.min(passageEnd(node.data, start), start + remaining);
            if (end < node.length && /[\uD800-\uDBFF]/.test(node.data[end - 1])) --end;
            const text = node.data.slice(start, end);
            if (!text.trim() && !first) continue;
            if (!first) breaks = [...parent.querySelectorAll('br')].filter(br => !br.closest(excluded));
            first ??= { node, start }; block = parent; last = node; lastEnd = end;
            pieces.push({ node, start, end, offset: spokenOffset });
            parts.push(text); remaining -= text.length;
            spokenOffset += text.length;
            if (end < node.length || remaining <= 0) break;
        }
        if (first) {
            const range = doc.createRange(); range.setStart(first.node, first.start); range.setEnd(last, lastEnd);
            const next = range.cloneRange(); next.collapse(false);
            const label = view.getProgressOf(index, range).tocItem?.label;
            // The chapter's readable extent and the passage's place in it feed the
            // Lock Screen's time bar; blank formatting nodes would only inflate it.
            let chapterLength = 0, chapterOffset = 0;
            const counter = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
            for (let text; (text = counter.nextNode());) {
                if (!/\S/.test(text.data) || !readable(text)) continue;
                if (text === first.node) chapterOffset = chapterLength + first.start;
                chapterLength += text.length;
            }
            const raw = parts.join(''), text = raw.trim(), leading = raw.length - raw.trimStart().length;
            const stopPoint = resolveStop(stopPosition, index, doc);
            const stopPiece = stopPoint?.collapsed && pieces.find(piece => piece.node === stopPoint.startContainer
                && piece.start < stopPoint.startOffset && stopPoint.startOffset <= piece.end);
            // Offsets are into the final speech string, including any synthetic
            // line breaks between the first spoken character and the stop.
            const stopOffset = stopPiece ? stopPiece.offset + stopPoint.startOffset - stopPiece.start - leading : null;
            // Spoken offsets include synthetic line breaks and omit trimmed
            // whitespace/rt text. Map bounded text pieces back to original CFIs
            // rather than inserting spans or assuming DOM and speech offsets match.
            const segments = pieces.flatMap(piece => {
                const start = Math.max(leading, piece.offset), end = Math.min(leading + text.length, piece.offset + piece.end - piece.start);
                if (end <= start) return [];
                const anchor = doc.createRange();
                anchor.setStart(piece.node, piece.start + start - piece.offset);
                anchor.setEnd(piece.node, piece.start + end - piece.offset);
                return [{ offset: start - leading, length: end - start, locator: view.getCFI(index, anchor) }];
            });
            return { text, segments, locator: view.getCFI(index, range), nextLocator: view.getCFI(index, next),
                stopOffset: stopOffset > 0 && stopOffset <= text.length ? stopOffset : null,
                language: first.node.parentElement.closest('[lang], [xml\\:lang]')?.getAttribute('lang')
                    || doc.documentElement.lang || (typeof book.metadata?.language === 'string' ? book.metadata.language : ''),
                label: typeof label === 'string' ? label : '', index, chapterOffset, chapterLength };
        }
        // Yield between empty/non-text chapters so closing cancels a long scan.
        await new Promise(resolve => setTimeout(resolve, 0));
    }
    return null;
}

async function markDocument(view, index, sanitize) {
    const mounted = view.renderer.getContents?.().find(item => item.index === index)?.doc;
    if (mounted) return mounted;
    const document = await view.book.sections[index]?.createDocument?.();
    return document ? sanitize(document) : null;
}

export async function readAloudMarkContext(view, {locator, sample, offset, reach}, sanitize) {
    const target = view?.resolveCFI(locator);
    if (!Number.isInteger(target?.index)) return null;
    const doc = await markDocument(view, target.index, sanitize);
    const anchor = doc && target.anchor(doc);
    const spoken = anchor?.startContainer;
    if (spoken?.nodeType !== Node.TEXT_NODE || !readable(spoken)
        || spoken.data.slice(anchor.startOffset, anchor.startOffset + sample.length) !== sample
        || offset < 0 || offset >= sample.length) return null;
    const block = readingBlock(spoken);
    const breaks = [...block.querySelectorAll('br')].filter(br => !br.closest(excluded));
    const walker = doc.createTreeWalker(block, NodeFilter.SHOW_TEXT);
    let length = 0, at = null, last = null, truncated = false, node;
    const pieces = [];
    while ((node = walker.nextNode())) {
        if (!readable(node)) continue;
        if (readingBlock(node) !== block) {
            if (at !== null) break;
            pieces.length = 0; length = 0; last = null;
            continue;
        }
        if (last && hasBreakBetween(doc, breaks, last, last.length, node, 0)) {
            pieces.push({text: '\n', start: length++});
        }
        if (node === spoken) at = length + anchor.startOffset + offset;
        if (at !== null && length >= at + reach) { truncated = true; break; }
        pieces.push({node, text: node.data, start: length});
        length += node.length;
        last = node;
    }
    if (at === null) return null;
    const from = Math.max(0, at - reach), to = Math.min(length, at + reach);
    const text = [], segments = [];
    for (const piece of pieces) {
        const start = Math.max(from, piece.start), end = Math.min(to, piece.start + piece.text.length);
        if (end <= start) continue;
        text.push(piece.text.slice(start - piece.start, end - piece.start));
        if (!piece.node) continue;
        const range = doc.createRange();
        range.setStart(piece.node, start - piece.start); range.setEnd(piece.node, end - piece.start);
        segments.push({locator: view.getCFI(target.index, range), offset: start - from, length: end - start});
    }
    return {text: text.join(''), offset: at - from, segments, clippedStart: from > 0, clippedEnd: truncated || to < length};
}

export async function readAloudMarkLocation(view, {first, last, startOffset, endOffset}, sanitize) {
    const start = view?.resolveCFI(first), end = view?.resolveCFI(last);
    if (!Number.isInteger(start?.index) || start.index !== end?.index) return null;
    const doc = await markDocument(view, start.index, sanitize);
    if (!doc) return null;
    const a = start.anchor(doc), b = end.anchor(doc);
    if (a?.startContainer.nodeType !== Node.TEXT_NODE || b?.startContainer.nodeType !== Node.TEXT_NODE
        || startOffset < 0 || startOffset >= a.endOffset - a.startOffset
        || endOffset <= 0 || endOffset > b.endOffset - b.startOffset) return null;
    const range = doc.createRange();
    range.setStart(a.startContainer, a.startOffset + startOffset);
    range.setEnd(b.startContainer, b.startOffset + endOffset);
    if (range.collapsed) return null;
    const chapter = languageText(view.getProgressOf(start.index, range)?.tocItem?.label) || `Section ${start.index + 1}`;
    const locator = view.getCFI(start.index, range);
    range.collapse(true);
    return {locator, startLocator: view.getCFI(start.index, range), chapter, fraction: Math.min(1, view.getSectionFractions()[start.index] ?? 0)};
}

const spokenViews = new WeakMap();
const spokenKey = 'leaf-spoken-word';

// Work with the laid-out text, not character spans. A DOM text range returns
// one rectangle per wrapped fragment. Merge fragments on the spoken line,
// including inline emphasis/ruby bases, but never the next pagination column.
function spokenLineRects(range) {
    const doc = range.startContainer.ownerDocument;
    const seed = [...range.getClientRects()].find(rect => rect.width > 0 && rect.height > 0);
    if (!seed) return [];
    const parent = range.startContainer.parentElement;
    const block = parent.closest('p,li,h1,h2,h3,h4,h5,h6,blockquote,td,pre,figcaption,dt,dd,div,section,article') ?? parent;
    const style = doc.defaultView.getComputedStyle(doc.documentElement);
    const vertical = /^(vertical|sideways)/.test(doc.defaultView.getComputedStyle(block).writingMode);
    const columnWidth = parseFloat(style.columnWidth), gap = parseFloat(style.columnGap) || 0;
    const padding = parseFloat(vertical ? style.paddingTop : style.paddingLeft) || 0;
    const column = rect => Math.floor(((vertical ? rect.top + rect.height / 2 : rect.left + rect.width / 2) - padding) / (columnWidth + gap));
    const sameLine = rect => {
        if (!(rect.width > 0 && rect.height > 0)) return false;
        if (Number.isFinite(columnWidth) && columnWidth > 0 && column(rect) !== column(seed)) return false;
        const [a, b, size, other] = vertical
            ? [seed.left, rect.left, seed.width, rect.width]
            : [seed.top, rect.top, seed.height, rect.height];
        return Math.min(a + size, b + other) - Math.max(a, b) > Math.min(size, other) / 2;
    };
    const walker = doc.createTreeWalker(block, NodeFilter.SHOW_TEXT);
    const rects = [];
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (!readable(node)) continue;
        const text = doc.createRange(); text.selectNodeContents(node);
        rects.push(...[...text.getClientRects()].filter(sameLine));
    }
    if (!rects.length) return [seed];
    const left = Math.min(...rects.map(r => r.left)), top = Math.min(...rects.map(r => r.top));
    const right = Math.max(...rects.map(r => r.right)), bottom = Math.max(...rects.map(r => r.bottom));
    return [new DOMRect(left, top, right - left, bottom - top)];
}

function isRenderedLineVisible(view, range, bottomClearance = 0) {
    const frame = range.startContainer.ownerDocument.defaultView.frameElement;
    if (!frame) return false;
    const offset = frame.getBoundingClientRect(), viewport = view.getBoundingClientRect();
    const clip = frame.getRootNode().getElementById?.('container')?.getBoundingClientRect() ?? viewport;
    const left = Math.max(0, viewport.left, clip.left), right = Math.min(innerWidth, viewport.right, clip.right);
    const top = Math.max(0, viewport.top, clip.top);
    // Scroll's full book surface continues behind native overlays. Follow the
    // spoken line before it enters the covered part of that surface.
    const clearance = view.renderer.scrolled ? Math.max(0, Math.min(innerHeight - 44, bottomClearance)) : 0;
    const bottom = Math.min(innerHeight, viewport.bottom, clip.bottom) - clearance;
    return spokenLineRects(range).some(rect => rect.left + offset.left >= left - 1
        && rect.right + offset.left <= right + 1
        && rect.top + offset.top >= top - 1
        && rect.bottom + offset.top <= bottom + 1);
}
function clearPaint(view) {
    for (const content of view.renderer?.getContents?.() ?? []) content.overlayer?.remove(spokenKey);
}
function paintSpokenRange(view, state) {
    clearPaint(view);
    const { passage, location, length } = state;
    if (!passage || length <= 0) return;
    const contents = view.renderer?.getContents?.() ?? [];
    const ranges = [];
    for (const segment of passage.segments ?? []) {
        const start = Math.max(location, segment.offset), end = Math.min(location + length, segment.offset + segment.length);
        if (end <= start) continue;
        try {
            const target = view.resolveCFI(segment.locator), content = contents.find(item => item.index === target.index);
            if (!content?.overlayer) continue; // Never load a chapter to paint it.
            const anchor = target.anchor(content.doc), range = anchor.cloneRange();
            if (anchor.startContainer.nodeType !== Node.TEXT_NODE) continue;
            range.setStart(anchor.startContainer, anchor.startOffset + start - segment.offset);
            range.setEnd(anchor.startContainer, anchor.startOffset + end - segment.offset);
            ranges.push({ content, range });
        } catch { /* A stale/reloading document must not interrupt speech. */ }
    }
    // A callback can span inline elements or a line break. Its first rendered
    // line is the current reading line; don't flash each character separately.
    for (const content of new Set(ranges.map(item => item.content))) {
        const matching = ranges.filter(item => item.content === content).map(item => item.range);
        const range = { getClientRects: () => matching.map(spokenLineRects).find(rects => rects.length) ?? [] };
        content.overlayer.add(spokenKey, range, rects => {
            const group = Overlayer.highlight(rects, { color: '#F2B84B' });
            group.setAttribute('data-leaf-spoken-word', 'true');
            group.setAttribute('data-leaf-spoken-line', 'true');
            group.setAttribute('data-leaf-spoken-text', passage.text.slice(location, location + length));
            group.style.opacity = '.42';
            group.style.pointerEvents = 'none';
            return group;
        }, { interactive: false });
    }
}
export function clearSpokenRange(view) {
    const state = spokenViews.get(view);
    if (state) { state.revision++; state.passage = null; }
    clearPaint(view);
}
export async function setSpokenRange(view, { passage, locator, location, length, follow, bottomClearance = 0 }) {
    if (!view?.book) return;
    let state = spokenViews.get(view);
    if (!state) {
        state = { revision: 0 };
        spokenViews.set(view, state);
        const redraw = () => queueMicrotask(() => paintSpokenRange(view, state));
        view.addEventListener('create-overlay', redraw);
        view.addEventListener('relocate', redraw);
    }
    if (passage) state.passage = passage;
    if (state.passage?.locator !== locator) return;
    const revision = ++state.revision;
    state.location = Math.max(0, location); state.length = Math.max(0, length);
    if (follow) {
        const segment = state.passage.segments?.find(item => location >= item.offset && location < item.offset + item.length);
        if (segment) {
            await revealReadAloud(view, segment.locator, Math.max(0, location - segment.offset), bottomClearance);
        }
    }
    if (revision === state.revision) paintSpokenRange(view, state);
}

function afterSpokenLayout() {
    return new Promise(resolve => {
        let frame;
        const finish = () => { clearTimeout(timer); cancelAnimationFrame(frame); resolve(); };
        // Background WebKit may suspend animation frames. Release the queue
        // through a timer as well, and leave no pending frame callback behind.
        const timer = setTimeout(finish, 100);
        frame = requestAnimationFrame(() => { frame = requestAnimationFrame(finish); });
    });
}

export async function revealReadAloud(view, locator, offset = 0, bottomClearance = 0) {
    const source = sources.get(view);
    if (!source) return;
    const epoch = source.epoch;
    const request = `${locator}@${offset}`;
    const revision = spokenViews.get(view)?.revision;
    source.latestReveal = request;
    const current = () => source.epoch === epoch && source.latestReveal === request && view.book
        && (revision == null || spokenViews.get(view)?.revision === revision);
    // Rapid Next/Previous actions must finish at the newest passage, even if an
    // earlier reveal is still waiting for a cold chapter document to load.
    source.navigation = (source.navigation ?? Promise.resolve()).catch(() => {}).then(async () => {
        if (!current()) return;
        const target = view.resolveNavigation(locator);
        if (!target) return;
        const anchor = target.anchor;
        if (typeof anchor === 'function') target.anchor = doc => {
            const range = anchor(doc);
            // Chapter hrefs can resolve to an element or a numeric fraction.
            // Preserve those renderer anchors; speech offset mapping uses CFIs.
            if (!range?.cloneRange) return range;
            range.collapse(true);
            if (range.startContainer.nodeType === Node.TEXT_NODE) {
                const node = range.startContainer;
                let start = Math.min(node.length, range.startOffset + offset);
                if (start > 0 && /[\uDC00-\uDFFF]/.test(node.data[start])) --start;
                range.setStart(node, start);
                const length = /[\uD800-\uDBFF]/.test(node.data[start]) ? 2 : 1;
                range.setEnd(node, Math.min(node.length, start + length));
            }
            return range;
        };
        // Do not add every spoken passage to the reader's navigation history.
        const content = view.renderer.getContents?.().find(item => item.index === target.index);
        const range = content && target.anchor?.(content.doc);
        // Cached visible DOM endpoints can include text that moved off screen
        // after reflow. Measure the actual line in the mounted iframe instead.
        if (range?.startContainer && isRenderedLineVisible(view, range, bottomClearance)) return;
        const followsScroll = view.renderer.scrolled && bottomClearance > 0;
        const speechAnchor = target.anchor;
        if (followsScroll && typeof speechAnchor === 'function') {
            target.anchor = doc => {
                const range = speechAnchor(doc);
                if (!range?.getClientRects) return range;
                // At a wrap boundary WebKit can prepend a zero-width caret
                // from the previous line. Speech follows the painted character;
                // anchoring the caret can leave that character below an overlay.
                // Keep this geometry override local to speech navigation so
                // ordinary CFI line-break anchors retain their normal behavior.
                return { getClientRects: () => {
                    const rects = [...range.getClientRects()];
                    const painted = rects.filter(rect => rect.width > 0 && rect.height > 0);
                    return painted.length ? painted : rects;
                } };
            };
        }
        await view.renderer.goTo(target);
        if (!followsScroll || typeof speechAnchor !== 'function') return;
        // Navigation can finish before WebKit applies its scroll/layout update.
        // Verify the painted result after a frame has rendered. A temporarily
        // busy renderer or late offset restoration must not strand this line
        // under the controls until a later speech callback happens to move it.
        for (let retry = 0; retry < 3; ++retry) {
            await afterSpokenLayout();
            if (!current()) return;
            const content = view.renderer.getContents?.().find(item => item.index === target.index);
            const range = content && speechAnchor(content.doc);
            if (!range?.startContainer || isRenderedLineVisible(view, range, bottomClearance)) return;
            if (retry === 2) return;
            await new Promise(resolve => setTimeout(resolve, 50));
            if (!current()) return;
            await view.renderer.goTo(target);
        }
    });
    await source.navigation;
}
