import { makeBook } from './foliate/view.js';
import { openBookSource } from './book-source.js';
import { createAnnotations } from './annotations.js';
import { readAloudChunk, readAloudMarkContext, readAloudMarkLocation, revealReadAloud, clearReadAloud, setSpokenRange, clearSpokenRange } from './read-aloud.js';
import { languageText, contributor } from './metadata-text.js';
import { nearbyChatText } from './chat-context.js';
import { earlierMentions, sectionText, textBoundary } from './book-text.js';
import { applyChapterContrast } from './reader-colors.js';
import { noteReference, peekNote } from './footnote-peek.js';
import { createPortion } from './portion.js';

const post = (type, detail = {}) => window.webkit?.messageHandlers?.leaf?.postMessage({ type, ...detail });
const preferredColorScheme = value => value.colorScheme ?? (value.background === '#17232E' ? 'dark' : 'light');
const escapeHTML = text => text.replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
let view;
let annotationLayer;
let portion;
let searchGeneration;
let earlierMentionsID;
let earlierMentionsNavigation = Promise.resolve();
let preferences;
const kindleDRMError = 'This Kindle book is DRM-protected. Import a DRM-free copy.';
let fixedIndex = 0;
let lastLinkActivation = 0;
let pageTurns = 0;
const observedDocuments = new WeakSet();
// Remember the current selection owner without retaining an evicted chapter.
// An empty current selection must never resurrect an older iframe range.
let selectedDocument;
let readingClearance = 0;
let spokenClearance = 0;
let readingViewport;
let readingTail;
let liftedPage;
let lastReadingMotion = -Infinity;
let tapBeganAt = -Infinity;
let tapBeganWhileMoving = false;

function noteReadingMotion() { lastReadingMotion = performance.now(); }
function beginReadingTouch(event) {
    tapBeganAt = performance.now();
    // WebKit stops inertia on touch-down, before UIKit delivers its delayed
    // single tap. Keep that touch's intent even after scrolling has stopped.
    tapBeganWhileMoving = event.touches.length === 1 && tapBeganAt - lastReadingMotion < 120;
}
function allowsReaderTap() {
    return !(tapBeganWhileMoving && performance.now() - tapBeganAt < 1000);
}
document.addEventListener('touchstart', beginReadingTouch, { capture:true, passive:true });

// Bound the presentation lift by this page's final painted line. A short final
// page must not disappear above the screen after repeated upward swipes.
function pageLiftLimit(height) {
    const range = view?.lastLocation?.range;
    if (!range || !readingViewport) return height;
    const frame = range.startContainer.ownerDocument?.defaultView?.frameElement?.getBoundingClientRect();
    if (!frame) return height;
    const viewport = readingViewport.getBoundingClientRect();
    const clip = range.startContainer.ownerDocument.defaultView.frameElement.getRootNode().getElementById('container')?.getBoundingClientRect() ?? viewport;
    const offset = frame.top + readingViewport.scrollTop - viewport.top;
    let bottom = 0;
    // Restored endpoints may be unpainted, and element rectangles may span
    // several columns. Only text-node ranges describe the actual painted lines.
    const doc = range.startContainer.ownerDocument;
    const root = range.commonAncestorContainer;
    const nodes = [];
    if (root.nodeType === Node.TEXT_NODE) nodes.push(root);
    else {
        const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        let node;
        while ((node = walker.nextNode())) if (range.intersectsNode(node)) nodes.push(node);
    }
    for (const node of nodes) {
        const start = node === range.startContainer ? range.startOffset : 0;
        const end = node === range.endContainer ? range.endOffset : node.length;
        if (end <= start || !node.textContent.slice(start, end).trim()) continue;
        const text = doc.createRange(); text.setStart(node, start); text.setEnd(node, end);
        for (const rect of text.getClientRects()) {
            if (!rect.width || !rect.height || rect.right + frame.left <= clip.left || rect.left + frame.left >= clip.right) continue;
            if (rect.top + offset >= readingViewport.clientHeight || rect.bottom + offset <= 0) continue;
            bottom = Math.max(bottom, Math.min(readingViewport.clientHeight, rect.bottom + offset));
        }
    }
    return Math.min(height, Math.max(0, bottom - (readingViewport.clientHeight - height)));
}
/// In Scroll, whether the last section is read to its end: its bottom is on screen, or its
/// last line of text is, with only the section's bottom margin still below the screen.
function scrolledToBookEnd(renderer, index) {
    const end = renderer.end;
    if (end >= renderer.viewSize - 2) return true;
    if (end < renderer.viewSize - renderer.size) return false;
    const doc = renderer.getContents().find(item => item.index === index)?.doc;
    if (!doc?.body) return false;
    const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
    let last = null;
    for (let node = walker.nextNode(); node; node = walker.nextNode()) if (node.textContent.trim()) last = node;
    if (!last) return false;
    const range = doc.createRange();
    range.selectNodeContents(last);
    const rects = range.getClientRects();
    return rects.length > 0 && rects[rects.length - 1].bottom <= end + 1;
}
function setReadingClearance({ height }) {
    const next = Math.min(Math.max(0, innerHeight - 44), Math.max(0, Number(height) || 0));
    const oldLimit = parseFloat(readingTail?.style.height) || 0;
    const followEnd = oldLimit > 0 && Math.abs((readingViewport?.scrollTop ?? 0) - oldLimit) < 3;
    readingClearance = next;
    const paged = view && (view.isFixedLayout || !preferences?.scrolling);
    const limit = paged ? pageLiftLimit(next) : 0;
    if (readingTail) readingTail.style.height = `${limit}px`;
    if (readingViewport) {
        // The gesture callback lifts the page without changing its layout box.
        readingViewport.scrollTop = !paged || !next ? 0 : followEnd ? limit : Math.min(readingViewport.scrollTop, limit);
    }
    const effective = view?.renderer?.scrolled ? Math.max(next, spokenClearance) : next;
    view?.renderer?.setReadingClearance?.(effective, delta => {
        const maximum = parseFloat(readingTail?.style.height) || 0;
        if (readingViewport) readingViewport.scrollTop = Math.max(0, Math.min(maximum, readingViewport.scrollTop + delta));
    });
}
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
reducedMotion.addEventListener('change', () => { if (preferences) applyPreferences(preferences); });

function textBoundedSelection(range) {
    if (range.startContainer.nodeType === Node.TEXT_NODE && range.endContainer.nodeType === Node.TEXT_NODE)
        return range;
    // EPUB CFI character offsets belong to text nodes. Whole-element selections
    // need equivalent text endpoints rather than element child offsets.
    const doc = range.startContainer.ownerDocument;
    const walker = doc.createTreeWalker(range.commonAncestorContainer, NodeFilter.SHOW_TEXT);
    let first, last, node;
    while ((node = walker.nextNode())) {
        if (!range.intersectsNode(node)) continue;
        const start = node === range.startContainer ? range.startOffset : 0;
        const end = node === range.endContainer ? range.endOffset : node.length;
        if (end <= start) continue;
        first ??= { node, offset:start };
        last = { node, offset:end };
    }
    if (!first) return range;
    const textRange = doc.createRange();
    textRange.setStart(first.node, first.offset);
    textRange.setEnd(last.node, last.offset);
    return textRange;
}

function observeReadingTouches(doc, index) {
    if (observedDocuments.has(doc)) return;
    observedDocuments.add(doc);
    doc.addEventListener('selectionchange', () => {
        if (!view?.renderer?.getContents?.().some(content => content.doc === doc)) return;
        const selection = doc.getSelection();
        const text = selection && !selection.isCollapsed ? selection.toString().slice(0,24000) : '';
        if (!text && selectedDocument && selectedDocument.deref() !== doc) return;
        const detail = { text, tooLong: (selection?.toString().length ?? 0) > 12000 };
        if (text || selectedDocument?.deref() === doc) selectedDocument = new WeakRef(doc);
        if (text && selection.rangeCount && view) {
            const range = textBoundedSelection(selection.getRangeAt(0));
            // A selected range can belong to a neighboring visible chapter.
            // Snapshot its own CFI/label without navigating the reading viewport.
            detail.locator = view.getCFI(index, range);
            detail.label = languageText(view.getProgressOf(index, range).tocItem?.label);
            Object.assign(detail, nearbyChatText(range, view.lastLocation?.range));
        }
        post('selection', detail);
    });
    let start;
    doc.addEventListener('touchstart', event => {
        beginReadingTouch(event);
        const point = event.touches.length === 1 ? event.touches[0] : null;
        start = point && { x:point.clientX, y:point.clientY };
    }, { passive:true });
    doc.addEventListener('touchmove', event => {
        const point = event.touches[0];
        if (!start || !point || Math.hypot(point.clientX - start.x, point.clientY - start.y) < 12) return;
        start = null;
        post('readingActivity');
    }, { passive:true });
}

function tap({ x, y }) {
    if (!view?.renderer || !allowsReaderTap() || Date.now() - lastLinkActivation < 500) return;
    const point = { x:x * innerWidth, y:y * innerHeight };
    for (const content of view.renderer.getContents?.() ?? []) {
        const { doc } = content;
        if (doc.getSelection()?.isCollapsed === false) return;
        const frame = doc.defaultView.frameElement?.getBoundingClientRect();
        if (!frame?.width || !frame.height) continue;
        const localX = (point.x - frame.left) * doc.defaultView.innerWidth / frame.width;
        const localY = (point.y - frame.top) * doc.defaultView.innerHeight / frame.height;
        if (annotationLayer?.hit(content, { x: localX, y: localY })) return;
        if (doc.elementFromPoint(localX, localY)?.closest('a,button,input,select,textarea,audio,video,[role="button"]')) return;
    }
    if (!view.renderer.scrolled && (x < 0.3 || x > 0.7)) {
        post('readingActivity');
        command({ action:x < 0.3 ? 'previous' : 'next' });
    } else post('toggleControls');
}

function sanitize(doc) {
    doc.querySelectorAll('script,iframe,object,embed,form,base,meta[http-equiv],link[rel="import"]').forEach(el => el.remove());
    for (const el of doc.querySelectorAll('*')) {
        for (const attribute of [...el.attributes]) {
            if (attribute.name === 'data-leaf-reading-exclusion' || /^on/i.test(attribute.name) || /^(?:javascript|vbscript):/i.test(attribute.value.trim())) el.removeAttribute(attribute.name);
        }
    }
    return doc;
}

function markdown(source) {
    // A deliberately small, safe Markdown subset; HTML is always treated as text.
    const lines = source.replace(/\r\n?/g, '\n').split('\n');
    let code = false;
    return lines.map(line => {
        if (/^```/.test(line)) { code = !code; return code ? '<pre><code>' : '</code></pre>'; }
        if (code) return escapeHTML(line) + '\n';
        const safe = escapeHTML(line).replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>').replace(/`([^`]+)`/g, '<code>$1</code>');
        const heading = safe.match(/^(#{1,6})\s+(.+)/);
        if (heading) return `<h${heading[1].length}>${heading[2]}</h${heading[1].length}>`;
        if (/^&gt;\s?/.test(safe)) return `<blockquote>${safe.replace(/^&gt;\s?/, '')}</blockquote>`;
        if (/^[-*]\s/.test(safe)) return `<p>• ${safe.slice(2)}</p>`;
        return safe.trim() ? `<p>${safe}</p>` : '';
    }).join('\n') + (code ? '</code></pre>' : '');
}

async function simpleBook(file, format) {
    const text = await file.text();
    const title = file.name.replace(/\.[^.]+$/, '');
    const content = format === 'html' ? text : format === 'md' ? markdown(text)
        : text.replace(/\r\n?/g, '\n').split(/\n\s*\n/).map(p => `<p>${escapeHTML(p).replace(/\n/g, '<br>')}</p>`).join('\n');
    const doc = sanitize(new DOMParser().parseFromString(content, 'text/html'));
    const toc = [...doc.querySelectorAll('h1,h2,h3')].map((heading, index) => {
        heading.id ||= `heading-${index}`;
        return { label: heading.textContent.trim(), href: `text#${heading.id}` };
    });
    const html = '<!doctype html>' + doc.documentElement.outerHTML;
    let url;
    return {
        metadata: { title, language: 'en' },
        isPlainText: format === 'txt',
        sections: [{ id: 'text', size: html.length, load: () => url ||= URL.createObjectURL(new Blob([html], {type:'text/html'})),
            unload: () => { if(url) URL.revokeObjectURL(url); url = null; },
            createDocument: async () => new DOMParser().parseFromString(html, 'text/html'), resolveHref: href => href }],
        toc: toc.length ? toc : [{ label: title, href: 'text' }],
        resolveHref: href => ({ index:0, anchor: document => document.getElementById(href.split('#')[1]) || document.body }),
        splitTOCHref: href => href.split('#'),
        getTOCFragment: (document, id) => document.getElementById(id) || document.body,
        destroy: () => { if(url) URL.revokeObjectURL(url); }
    };
}

// A layout change (type, margins, flow, rotation) re-anchors the passage. What the renderer
// reports while that settles is neither reading nor a jump.
let layoutSettlesAt = 0;
function applyPreferences(value) {
    preferences = value;
    layoutSettlesAt = performance.now() + 1000;
    document.documentElement.style.background = value.background;
    document.body.style.background = value.background;
    if (!view?.renderer) return;
    // Pin reflow to text rather than a section percentage, which can move to a
    // different passage when font metrics or reading flow change.
    const anchor = view.lastLocation?.range?.cloneRange();
    if (anchor && !view.isFixedLayout) {
        anchor.collapse(true);
        view.renderer.scrollToAnchor(anchor);
    }
    view.renderer.toggleAttribute('animated', !value.scrolling && !reducedMotion.matches);
    if (view.isFixedLayout) { view.renderer.setAttribute('zoom', 'fit-page'); return; }
    const colorScheme = preferredColorScheme(value);
    const generic = value.fontGeneric ?? (value.font === 'System' ? 'sans-serif' : 'serif');
    const font = value.font === 'System' ? `-apple-system, ${generic}` : `"${value.font}", ${generic}`;
    // A bundled face is declared in every chapter document; WebKit decodes the file once.
    const fontFace = value.fontFile ? `@font-face { font-family:"${value.font}"; font-display:block;
            src:url("${new URL(`fonts/${value.fontFile}`, location.href).href}"); }` : '';
    const bounded = (value, fallback, min, max) => Number.isFinite(Number(value))
        ? Math.min(max, Math.max(min, Number(value))) : fallback;
    const size = bounded(value.fontSize, 19, 12, 32);
    const line = bounded(value.lineHeight, 1.65, 1.1, 2.2);
    const horizontal = bounded(value.horizontalMargin ?? 20, 20, 8, 48);
    const vertical = bounded(value.verticalMargin ?? 12, 12, 0, 48);
    view.renderer.style.setProperty('--leaf-chapter-divider-color', value.accent ?? value.foreground);
    view.renderer.style.setProperty('--leaf-chapter-divider-inset', `${horizontal}px`);
    const paragraph = bounded(value.paragraphSpacing ?? 0.65, 0.65, 0, 1.5);
    const doc = view.renderer.getContents?.()[0]?.doc;
    const verticalText = doc && /^(vertical|sideways)/.test(doc.defaultView.getComputedStyle(doc.body).writingMode);
    const inlineSize = (verticalText ? view.clientHeight : view.clientWidth) || 390;
    // Foliate's gap is a percentage of the inline viewport; its margin and size
    // attributes are CSS lengths and must include units.
    const inlineMargin = verticalText ? vertical : horizontal;
    const gap = 100 * inlineMargin / (inlineSize + (value.scrolling ? inlineMargin : 0));
    const attribute = (name, value) => {
        if (view.renderer.getAttribute(name) !== value) view.renderer.setAttribute(name, value);
    };
    attribute('flow', value.scrolling ? 'scrolled' : 'paginated');
    attribute('margin', `${verticalText ? horizontal : vertical}px`);
    attribute('gap', `${gap}%`);
    attribute('max-inline-size', '680px');
    setReadingClearance({ height: readingClearance });
    view.renderer.setStyles?.(`${fontFace}
        html { color-scheme: ${colorScheme}; font-size:${size}px !important;
            -webkit-text-size-adjust:none !important; text-size-adjust:none !important; }
        html, body { background:${value.background} !important; color:${value.foreground} !important; }
        body { font-family:${font} !important; font-size:1rem !important; padding:0 !important; }
        p, li, blockquote, dd { font-family:${font} !important; font-size:1rem !important; line-height:${line} !important;
            color:${value.foreground} !important; text-align:start; hyphens:auto; overflow-wrap:break-word; }
        p { margin-block:0 ${paragraph}em !important; }
        h1,h2,h3 { font-family:${font} !important; line-height:1.2; color:${value.foreground} !important; }
        blockquote, blockquote :is(p,li,dd,h1,h2,h3) { color:${value.quoteForeground ?? value.foreground} !important; }
        ${value.boldText === true ? 'body, body * { font-weight:700 !important; font-synthesis:weight style !important; }' : ''}
        pre { white-space:pre-wrap; font-size:0.85em; }
        a { color:${value.accent ?? (value.background === '#17232E' ? '#93CABB' : '#24776A')} !important; }
        img,svg { max-width:100%; }`);
    for (const { doc } of view.renderer.getContents?.() ?? []) applyChapterContrast(doc, { ...value, colorScheme });
    portion?.refresh();
}

function flattenTOC(items = [], depth = 0) {
    return items.flatMap(item => [
        ...(item.href != null ? [{ label: languageText(item.label) || 'Untitled section', href:String(item.href), depth,
            id:item.id != null ? String(item.id) : null }] : []),
        ...flattenTOC(item.subitems ?? item.children ?? [], depth + 1)
    ]);
}

async function rejectEncryptedMOBI(file) {
    const header = new DataView(await file.slice(0, 90).arrayBuffer());
    if (header.byteLength < 86) return;
    const record = header.getUint32(78);
    const palmdoc = new DataView(await file.slice(record, record + 16).arrayBuffer());
    if (palmdoc.byteLength >= 14 && palmdoc.getUint16(12) !== 0) throw new Error(kindleDRMError);
}

async function open(config) {
    try {
        close();
        const file = await openBookSource(config.name, config.format);
        if (['mobi','azw','azw3','prc'].includes(config.format)) await rejectEncryptedMOBI(file);
        const book = ['txt','md','html','rtf'].includes(config.format) ? await simpleBook(file, config.format) : await makeBook(file);
        if (!book.sections?.length) throw new Error('This book has no readable sections. Try another copy.');
        book.transformTarget?.addEventListener('data', ({ detail }) => {
            if (/html|xml|svg/.test(detail.type || '')) {
                const original = detail.data;
                detail.data = Promise.resolve(original).then(data => {
                    if (typeof data !== 'string') return data;
                    const type = /xhtml/.test(detail.type) ? 'application/xhtml+xml' : /svg/.test(detail.type) ? 'image/svg+xml' : 'text/html';
                    return new XMLSerializer().serializeToString(sanitize(new DOMParser().parseFromString(data, type)));
                });
            }
        });
        view = document.createElement('foliate-view');
        readingViewport = document.createElement('div');
        readingViewport.id = 'reading-viewport';
        readingViewport.addEventListener('scroll', noteReadingMotion, { passive:true });
        readingTail = document.createElement('div');
        readingTail.id = 'reading-tail';
        readingTail.setAttribute('aria-hidden', 'true');
        readingViewport.append(view, readingTail);
        document.body.append(readingViewport);
        annotationLayer = createAnnotations(view, config.annotations, post);
        portion = createPortion(view, { sanitize, preferences: () => preferences });
        view.addEventListener('load', ({ detail }) => {
            if (!detail.preload) post('selection', {text:''});
            observeReadingTouches(detail.doc, detail.index);
            if (preferences && !view.isFixedLayout)
                applyChapterContrast(detail.doc, { ...preferences, colorScheme:preferredColorScheme(preferences) });
            if (!detail.preload) requestAnimationFrame(() => { if (preferences) applyPreferences(preferences); });
        });
        view.addEventListener('link', event => {
            lastLinkActivation = Date.now();
            // A note opens in a sheet over the page; every other link keeps foliate's own jump.
            const { a, href } = event.detail;
            if (!noteReference(a, href)) return;
            event.preventDefault();
            const current = view;
            peekNote(current, a, href, sanitize).catch(() => null).then(note => {
                if (current !== view) return;
                if (note) post('footnote', note);
                else return current.goTo(href);
            }).catch(error => console.error(error));
        });
        view.addEventListener('external-link', event => { lastLinkActivation = Date.now(); event.preventDefault(); });
        view.addEventListener('relocate', ({detail}) => {
            const page = `${detail.index}:${view.renderer?.start}`;
            if (!preferences?.scrolling && page !== liftedPage && readingViewport) readingViewport.scrollTop = 0;
            liftedPage = page;
            setReadingClearance({ height: readingClearance });
            fixedIndex = detail.index ?? fixedIndex;
            const count = view.book.sections.length;
            let fraction = Number.isFinite(detail.fraction) ? detail.fraction : count > 1 ? fixedIndex / (count - 1) : 0;
            // Scroll reports the top of the screen; at the bottom of the last section the book is
            // read to its end, as the last page is in Pages, where the fraction is the page's end.
            // The view's relocate carries the section as section.current/total, not index.
            const renderer = view.renderer, section = detail.section;
            if (renderer?.scrolled && section && section.current === section.total - 1 && scrolledToBookEnd(renderer, section.current)) fraction = 1;
            // Pages reports the page's end; where the page starts, for what is left to read from here.
            let start = fraction;
            if (renderer && !renderer.scrolled && renderer.pages > 2 && Number.isFinite(detail.fraction) && section) {
                const fractions = view.getSectionFractions?.() ?? [];
                const share = (fractions[section.current + 1] ?? 1) - (fractions[section.current] ?? 0);
                if (share > 0) start = Math.max(0, Math.min(fraction, fraction - share / (renderer.pages - 2)));
            }
            post('relocate', { locator:detail.cfi || `section:${fixedIndex}`, fraction, start,
                chapterID:detail.tocItem?.id != null ? String(detail.tocItem.id) : null,
                label:languageText(detail.tocItem?.label) || (view.isFixedLayout ? `Page ${fixedIndex + 1} of ${count}` : ''),
                ...portion?.stopState() });
        });
        await view.open(book);
        view.renderer.addEventListener('scroll', noteReadingMotion);
        view.renderer.setChapterDivider?.(doc => {
            const language = languageText(book.metadata?.language) || doc.documentElement.lang;
            return /^(?:zh|zho|chi|chinese)(?:[-_ ]|$)/i.test(language.trim()) ? '下一章' : 'Next Chapter';
        });
        // A reading stop is where the reader is after turning a page or scrolling, never
        // where opening the book, a reflow or a jump put them.
        let viewportStart, edgeTurn = null;
        view.renderer.addEventListener('relocate', ({ detail }) => {
            // A fixed-layout page turn is reading too (for Continue reading), though Recap ignores it.
            if (view.isFixedLayout) {
                if (pageTurns > 0 || ['snap', 'page'].includes(detail.reason)) post('readingActivity', {locator:view.lastLocation?.cfi ?? '', fixed:true});
                return;
            }
            // In Pages a turn past a chapter's last page lands on the blank page beyond it,
            // and the next chapter then opens as a navigation: that is still the same turn.
            const continued = edgeTurn !== null && detail.reason === 'navigation' && detail.index !== edgeTurn;
            const reading = pageTurns > 0 || continued || ['snap', 'page', 'scroll'].includes(detail.reason);
            edgeTurn = null;
            // Scroll's own page step reports no reason; the scroll that follows it does.
            if (!reading && !['navigation', 'anchor', 'selection'].includes(detail.reason)) return;
            if (reading && !view.renderer.scrolled && (detail.fraction < 0 || detail.fraction >= 1)) { edgeTurn = detail.index; return; }
            const next = { index:detail.index, node:detail.range?.startContainer, offset:detail.range?.startOffset };
            const changed = viewportStart && (next.index !== viewportStart.index || next.node !== viewportStart.node || next.offset !== viewportStart.offset);
            viewportStart = next;
            if (pageTurns === 0 && !continued && performance.now() < layoutSettlesAt) return;
            if (reading && changed) post('readingActivity', {locator:view.lastLocation?.cfi ?? '', stop:portion?.stopState()?.stop});
            // A link, a contents or search jump: what is read next does not follow from what was read before.
            // A reflow (font, margins, rotation) re-anchors the same passage and is not a jump.
            else if (!reading && changed && detail.reason !== 'anchor') post('readingJump');
        });
        applyPreferences(config.preferences);
        post('toc', { items:flattenTOC(book.toc) });
        post('metadata', { title:languageText(book.metadata?.title), author:contributor(book.metadata?.author) });
        const location = config.locator;
        if (location?.startsWith('section:')) await view.goTo(Number(location.slice(8)));
        else await view.init({ lastLocation: location || undefined, showTextStart:true });
        post('ready', { fixedLayout: Boolean(view.isFixedLayout) });
        // Cover extraction can fail independently of the text (for example an SVG cover).
        Promise.resolve(book.getCover?.()).then(blob => {
            if (!blob || blob.size > 8 * 1024 * 1024) return;
            const reader = new FileReader();
            reader.onload = () => post('metadata', { cover:reader.result.split(',')[1] });
            reader.readAsDataURL(blob);
        }).catch(() => {});
    } catch(error) { post('error', { message:readableError(error) }); }
}

function close() {
    spokenClearance = 0;
    lastReadingMotion = tapBeganAt = -Infinity;
    tapBeganWhileMoving = false;
    selectedDocument = undefined;
    if (view) clearReadAloud(view);
    post('selection', {text:''});
    searchGeneration = null;
    annotationLayer = null;
    portion = null;
    const previous = view;
    view = null;
    previous?.close();
    previous?.book?.destroy?.();
    previous?.remove();
    readingViewport?.remove();
    readingViewport = null; readingTail = null; liftedPage = null;
}

function readableError(error) {
    const message = error?.message || String(error);
    if (message === kindleDRMError) return message;
    return /encrypt|drm|password/i.test(message) ? 'This book is protected. Import a DRM-free copy.'
        : `${message} If this file is incomplete or unsupported, download a fresh DRM-free copy and import it again.`;
}

async function command({action, value}) {
    try {
        if (!view) return;
        if (action === 'next' || action === 'previous') {
            // Where a page command ends is a reading stop, whatever the engine calls the move.
            pageTurns++;
            try { await (action === 'next' ? view.goRight() : view.goLeft()); } finally { pageTurns--; }
        }
        if (action === 'navigate') {
            if (value.startsWith('section:')) await view.goTo(Number(value.slice(8)));
            else await view.goTo(value);
        }
        if (action === 'seek') {
            if (view.isFixedLayout) await view.goTo(Math.round(value * (view.book.sections.length - 1)));
            else await view.goToFraction(Math.min(0.99999, Math.max(0, value)));
        }
        if (action === 'clearSearch') { searchGeneration = null; view.clearSearch(); }
    } catch(error) { post('error', {message:readableError(error)}); }
}

async function search({query, generation}) {
    searchGeneration = generation;
    const items = [];
    try {
        if (view.isFixedLayout && !view.book.sections.some(section => section.createDocument)) {
            post('searchResults', {generation, items}); return;
        }
        for await (const result of view.search({query, matchCase:false})) {
            if (generation !== searchGeneration) return;
            for (const item of result.subitems ?? (result.cfi ? [result] : [])) {
                const excerpt = item.excerpt;
                items.push({locator:item.cfi, label:languageText(result.label) || 'Matching passage',
                    excerpt: typeof excerpt === 'string' ? excerpt : `${excerpt?.pre || ''}${excerpt?.match || ''}${excerpt?.post || ''}`});
                if (items.length >= 200) break;
            }
            if (items.length >= 200) break;
        }
        if (generation === searchGeneration) post('searchResults', {generation, items});
    } catch(error) { post('searchResults', {generation, items}); }
}

function navigateEarlierMention({locator}) {
    const source = view;
    const destination = locator.startsWith('section:') ? Number(locator.slice(8)) : locator;
    const index = source?.resolveNavigation(destination)?.index;
    // Return can be tapped before a cold jump has finished preparing its Scroll window.
    earlierMentionsNavigation = earlierMentionsNavigation.catch(() => {}).then(async () => {
        for (let attempt = 0; source && source === view && attempt < 3; attempt++) {
            await source.goTo(destination);
            if (source !== view || !source.renderer?.scrolled || !Number.isInteger(index)) return;
            await new Promise(resolve => setTimeout(resolve, 60));
            if (source !== view) return;
            if (source.lastLocation?.cfi && source.resolveCFI(source.lastLocation.cfi)?.index === index) return;
        }
    });
}

window.Leaf = { open, close, command, applyPreferences, search, tap, allowsReaderTap, setReadingClearance,
    sectionText: ({index}) => sectionText(view, index, sanitize),
    textBoundary: ({locator}) => textBoundary(view, locator, sanitize),
    earlierMentions: config => {
        const source = view;
        earlierMentionsID = config.id;
        return earlierMentions(source, config, sanitize, () => source === view && earlierMentionsID === config.id);
    },
    cancelEarlierMentions: ({id}) => { if (earlierMentionsID === id) earlierMentionsID = null; },
    navigateEarlierMention,
    textStart: ({locator}) => textBoundary(view, locator, sanitize, true),
    setSpokenRange: config => {
        const bottomClearance = Math.max(readingClearance, config.bottomClearance || 0);
        // The final chapter needs enough native scroll range to lift its last
        // spoken line above the listening bar. Keep this allowance through the
        // relocate callback, which also reapplies the chat's own clearance.
        spokenClearance = config.follow ? bottomClearance : 0;
        if (view?.renderer?.scrolled) setReadingClearance({ height:readingClearance });
        return setSpokenRange(view, { ...config, bottomClearance });
    },
    clearSpokenRange: () => {
        spokenClearance = 0;
        if (view) { clearSpokenRange(view); setReadingClearance({ height:readingClearance }); }
    },
    readAloudChunk: ({ locator, stop }) => readAloudChunk(view, locator, stop, sanitize),
    readAloudMarkContext: config => readAloudMarkContext(view, config, sanitize),
    readAloudMarkLocation: config => readAloudMarkLocation(view, config, sanitize),
    revealReadAloud: ({ locator }) => revealReadAloud(view, locator),
    clearReadAloud: () => {
        spokenClearance = 0;
        if (view) { clearReadAloud(view); setReadingClearance({ height:readingClearance }); }
    },
    setAnnotations: ({ items }) => annotationLayer?.set(items),
    // Today's portion: places in flowing text and the stroke at today's stop (portion.js).
    portionStart: () => portion?.portionStart() ?? null,
    portionText: config => portion?.portionText(config) ?? null,
    portionLocate: config => portion?.portionLocate(config) ?? null,
    portionAt: config => portion?.portionAt(config) ?? null,
    portionAtProgress: config => portion?.portionAtProgress(config) ?? null,
    cancelPortion: config => portion?.cancelPortion(config),
    setPortionStop: config => portion?.setPortionStop(config) ?? { matched:false },
    clearSelection: () => {
        for (const {doc} of view?.renderer?.getContents?.() ?? []) doc?.getSelection()?.removeAllRanges();
        post('selection', {text:''});
    },
    chatContext: () => {
        const contents = view?.renderer?.getContents?.() ?? [];
        const owner = selectedDocument?.deref();
        const current = selectedDocument
            ? contents.find(({doc}) => doc === owner)
            : contents.find(({doc}) => doc?.hasFocus() && !doc.getSelection()?.isCollapsed)
                ?? contents.find(({doc}) => doc?.getSelection()?.isCollapsed === false);
        for (const {doc, index} of current ? [current] : []) {
            const selection = doc?.getSelection();
            if (selection && !selection.isCollapsed && selection.toString().trim()) {
                const range = textBoundedSelection(selection.getRangeAt(0));
                return {text: selection.toString().slice(0, 24000), source: 'selection',
                    locator:view.getCFI(index, range), label:languageText(view.getProgressOf(index, range).tocItem?.label),
                    ...nearbyChatText(range, view.lastLocation?.range)};
            }
        }
        // visibleText() below is a diagnostic for the whole loaded document.
        // Chat must use only the visible range, never the entire chapter.
        const range = view?.lastLocation?.range;
        return {text: range?.toString().slice(0, 24000) ?? '', source: 'page', ...nearbyChatText(range)};
    },
    // Useful to test the actual rendered document, rather than only parser metadata.
    visibleText: () => view?.renderer?.getContents?.().map(({doc}) => doc?.body?.innerText || '').join('\n') || '',
    currentLocation: () => view?.lastLocation?.cfi,
    isLocationVisible: locator => {
        try {
            const target = view.resolveCFI(locator);
            const doc = view.renderer.getContents().find(item => item.index === target.index)?.doc;
            const saved = doc && target.anchor(doc);
            const visible = view.lastLocation?.range;
            return Boolean(saved && visible && visible.comparePoint(saved.startContainer, saved.startOffset) === 0);
        } catch { return false; }
    },
    bookSectionCount: () => view?.book?.sections.length || 0,
    // Where I read: where each section starts as a fraction of the book, and the section of each contents entry.
    placeOutline: async () => {
        const items = [];
        for (const item of flattenTOC(view?.book?.toc)) {
            let section = null;
            try { section = (await view.book.resolveHref?.(item.href))?.index ?? null; } catch { section = null; }
            items.push({ id:item.id ?? item.href, section });
        }
        return { fractions:view?.getSectionFractions?.() ?? [], items };
    } };
window.addEventListener('resize', () => { if (preferences) applyPreferences(preferences); });
post('bridgeReady');
