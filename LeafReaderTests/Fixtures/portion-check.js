// Test helper for PortionEngineTests: reads a place back from the book's own DOM,
// independently of portion.js's walk, and measures the stroke at today's stop.
window.PortionCheck = (() => {
    const view = () => document.querySelector('foliate-view');
    const squeeze = text => text.replace(/\s+/gu, '');
    async function docFor(index) {
        const mounted = view().renderer.getContents().find(item => item.index === index)?.doc;
        if (mounted) return { doc: mounted, mounted: true };
        const section = view().book.sections[index];
        const doc = section.createDocument ? await section.createDocument()
            : new DOMParser().parseFromString(await (await fetch(await section.load())).text(), 'text/html');
        return { doc, mounted: false };
    }
    // The text of the section on either side of a place, read with DOM ranges.
    async function around(locator, count = 40) {
        const target = view().resolveCFI(locator);
        const { doc, mounted } = await docFor(target.index);
        const range = target.anchor(doc);
        const node = range.startContainer, offset = range.startOffset;
        const before = doc.createRange(); before.setStart(doc.body, 0); before.setEnd(node, offset);
        const after = doc.createRange(); after.setStart(node, offset); after.setEnd(doc.body, doc.body.childNodes.length);
        const own = node.nodeType === 3 && offset > 0 ? node.data[offset - 1] : null;
        const beforeText = squeeze(before.toString()), afterText = squeeze(after.toString());
        return { index: target.index, mounted, collapsed: range.collapsed, textNode: node.nodeType === 3, own,
            before: beforeText.slice(-count), after: afterText.slice(0, count), afterLength: afterText.length };
    }
    // Offsets of three kinds in a portion's text: a paragraph end, a sentence end, mid-word.
    function picks(text, paragraphs, from = 0) {
        const result = [];
        const paragraph = paragraphs.find(value => value > from + 20 && value < text.length - 20) ?? paragraphs.find(value => value > from);
        if (paragraph) result.push({ kind: 'paragraph', offset: paragraph });
        const sentence = /[.!?。！？]["”’]?(?=\s|$)/gu;
        sentence.lastIndex = Math.max(from, Math.floor(text.length / 3));
        const end = sentence.exec(text);
        if (end && !paragraphs.includes(end.index + end[0].length)) result.push({ kind: 'sentence', offset: end.index + end[0].length });
        for (let at = Math.max(from + 1, Math.floor(text.length / 2)); at < text.length - 1; at++) {
            if (/[\p{L}\p{N}]/u.test(text[at - 1]) && /[\p{L}\p{N}]/u.test(text[at]) && !/[㐀-鿿]/u.test(text[at])) { result.push({ kind: 'word', offset: at }); break; }
            if (/[㐀-鿿]/u.test(text[at - 1]) && /[㐀-鿿]/u.test(text[at])) { result.push({ kind: 'word', offset: at }); break; }
        }
        return result;
    }
    // Locates each offset and reads the 40 characters on each side back from the DOM.
    async function roundTrip(start, limit, kinds) {
        const portion = await window.Leaf.portionText({ start, limit });
        if (!portion) return { error: 'no text' };
        const list = kinds ?? picks(portion.text, portion.paragraphs);
        const results = [];
        for (const { kind, offset } of list) {
            const place = await window.Leaf.portionLocate({ start, offset });
            if (!place) { results.push({ kind, offset, matched: false }); continue; }
            const read = await around(place.locator);
            const expectedBefore = squeeze(portion.text.slice(Math.max(0, offset - 80), offset)).slice(-40);
            const expectedAfter = squeeze(portion.text.slice(offset, offset + 80)).slice(0, 40);
            const afterOK = read.afterLength === 0 || expectedAfter.startsWith(read.after.slice(0, Math.min(read.after.length, expectedAfter.length)))
                || read.after.startsWith(expectedAfter);
            results.push({ kind, offset, matched: true, locator: place.locator, progress: place.progress,
                beforeOK: read.before === expectedBefore || (expectedBefore.length < 40 && read.before.endsWith(expectedBefore)),
                afterOK, ownOK: read.textNode && read.collapsed && read.own === portion.text[offset - 1],
                expectedBefore, before: read.before, expectedAfter, after: read.after, own: read.own, char: portion.text[offset - 1] });
        }
        return { length: portion.text.length, end: portion.end, paragraphs: portion.paragraphs.length, chapters: portion.chapters, results };
    }
    // The stroke at today's stop on loaded chapters: its rectangle, colour, the line it marks and
    // whether any text of that chapter lies under it.
    function stroke() {
        const marks = [];
        for (const { doc, overlayer, index } of view().renderer.getContents()) {
            const group = overlayer?.element.querySelector('[data-leaf-portion-stop]');
            const rect = group?.querySelector('rect');
            if (!rect) continue;
            const x = +rect.getAttribute('x'), y = +rect.getAttribute('y'), width = +rect.getAttribute('width'), height = +rect.getAttribute('height');
            // Text under the stroke: any character box that intersects it.
            let covers = 0;
            const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
            const range = doc.createRange();
            for (let node = walker.nextNode(); node; node = walker.nextNode()) {
                if (!node.data.trim()) continue;
                range.selectNodeContents(node);
                for (const box of range.getClientRects()) {
                    if (box.right <= x || box.left >= x + width || box.bottom <= y || box.top >= y + height) continue;
                    // A line box can be wider than its glyphs; check characters.
                    for (let at = 0; at < node.length; at++) {
                        const character = doc.createRange(); character.setStart(node, at); character.setEnd(node, at + 1);
                        for (const glyph of character.getClientRects())
                            if (glyph.width && !(glyph.right <= x || glyph.left >= x + width || glyph.bottom <= y || glyph.top >= y + height) && node.data[at].trim()) covers++;
                    }
                    break;
                }
            }
            marks.push({ index, x, y, width, height, fill: rect.getAttribute('fill'), interactive: group.style.pointerEvents,
                lineTop: +group.getAttribute('data-leaf-line-top'), lineBottom: +group.getAttribute('data-leaf-line-bottom'),
                columnLeft: +group.getAttribute('data-leaf-column-left'), columnRight: +group.getAttribute('data-leaf-column-right'), covers });
        }
        return marks;
    }
    // The text of the line the stroke stands beside: characters whose boxes share its vertical middle
    // in the same column.
    function strokeLine() {
        const mark = stroke()[0];
        if (!mark) return null;
        const { doc } = view().renderer.getContents().find(item => item.index === mark.index);
        const middle = mark.y + mark.height / 2;
        let text = '';
        const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
        const range = doc.createRange();
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
            range.selectNodeContents(node);
            if (![...range.getClientRects()].some(box => box.top <= middle && box.bottom >= middle
                && box.right >= mark.columnLeft - 1 && box.left <= mark.columnRight + 1)) continue;
            for (let at = 0; at < node.length; at++) {
                const character = doc.createRange(); character.setStart(node, at); character.setEnd(node, at + 1);
                const glyph = character.getClientRects()[0];
                if (glyph && glyph.top <= middle && glyph.bottom >= middle && glyph.left >= mark.columnLeft - 1 && glyph.right <= mark.columnRight + 1) text += node.data[at];
            }
        }
        return { ...mark, line: text };
    }
    // Whether the stroke stands beside the line of the stop's last character, in its column,
    // over no text, in the given colour.
    function beside(locator) {
        const mark = stroke()[0];
        if (!mark) return { painted: false };
        const target = view().resolveCFI(locator);
        const content = view().renderer.getContents().find(item => item.index === target.index);
        const range = target.anchor(content.doc);
        const character = content.doc.createRange();
        character.setStart(range.startContainer, range.startOffset - 1); character.setEnd(range.startContainer, range.startOffset);
        const glyph = [...character.getClientRects()].at(-1);
        const middle = mark.y + mark.height / 2;
        return { painted: true, index: mark.index, sameLine: Boolean(glyph) && glyph.top <= middle && glyph.bottom >= middle,
            sameColumn: Boolean(glyph) && glyph.left >= mark.columnLeft - 1 && glyph.right <= mark.columnRight + 1,
            inMargin: mark.x >= mark.columnRight, covers: mark.covers, fill: mark.fill, x: mark.x, columnRight: mark.columnRight,
            glyph: glyph ? { top: glyph.top, bottom: glyph.bottom, left: glyph.left, right: glyph.right } : null,
            mark: { y: mark.y, height: mark.height } };
    }
    // The current page's text, start and end, as the engine reports it.
    function page() {
        const range = view().lastLocation?.range;
        return { text: range?.toString() ?? '', cfi: view().lastLocation?.cfi };
    }
    return { around, picks, roundTrip, stroke, strokeLine, beside, page, squeeze };
})();
true;
