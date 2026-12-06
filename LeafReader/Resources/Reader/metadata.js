import { makeBook } from './foliate/view.js';
import { openBookSource } from './book-source.js';
import { languageText, contributor } from './metadata-text.js';

const post = value => window.webkit.messageHandlers.leafMetadata.postMessage(value);

async function coverPNG(blob) {
    if (!blob || blob.size > 8 * 1024 * 1024) return null;
    const url = URL.createObjectURL(blob);
    try {
        const image = new Image();
        image.src = url;
        await image.decode();
        const scale = Math.min(1, 600 / Math.max(image.naturalWidth, image.naturalHeight));
        const canvas = document.createElement('canvas');
        canvas.width = Math.max(1, Math.round(image.naturalWidth * scale));
        canvas.height = Math.max(1, Math.round(image.naturalHeight * scale));
        canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
        return canvas.toDataURL('image/png').split(',')[1];
    } finally { URL.revokeObjectURL(url); }
}

async function embeddedCover(book) {
    try {
        const cover = await coverPNG(await book.getCover?.());
        if (cover) return cover;
    } catch { }
    // Older EPUBs may identify an XHTML cover page instead of the image itself.
    const resources = book.resources;
    const candidates = [resources?.cover, ...(resources?.manifest ?? [])
        .filter(item => item.mediaType?.startsWith('image/') && /cover/i.test(item.id + item.href))].filter(Boolean);
    for (const item of candidates) {
        try {
            if (item.mediaType?.startsWith('image/')) {
                const cover = await coverPNG(new Blob([await book.loadBlob(item.href)], {type: item.mediaType}));
                if (cover) return cover;
            } else if (/html|xml/.test(item.mediaType)) {
                const doc = await book.loadDocument(item);
                for (const image of doc.querySelectorAll('img[src], image')) {
                    const src = image.getAttribute('src') || image.getAttribute('href')
                        || image.getAttributeNS('http://www.w3.org/1999/xlink', 'href');
                    if (!src) continue;
                    let blob;
                    if (/^(data|blob):/.test(src)) blob = await (await fetch(src)).blob();
                    else {
                        const url = new URL(src, 'https://book.invalid/' + item.href);
                        if (url.origin !== 'https://book.invalid') continue;
                        const path = decodeURI(url.pathname.slice(1));
                        const imageItem = resources.getItemByHref(path);
                        blob = new Blob([await book.loadBlob(path)], {type: imageItem?.mediaType || ''});
                    }
                    const cover = await coverPNG(blob);
                    if (cover) return cover;
                }
            }
        } catch { }
    }
    return null;
}

// Characters of the book's own description kept for About this book.
const DESCRIPTION_LIMIT = 6000;

// The book's description as plain paragraphs. Descriptions are often HTML; parsing it
// as an inert document runs no script and loads nothing.
function plainDescription(value) {
    const html = languageText(value);
    if (!html) return null;
    const doc = new DOMParser().parseFromString(`<body>${html.slice(0, DESCRIPTION_LIMIT * 4)}</body>`, 'text/html');
    for (const el of doc.querySelectorAll('script,style')) el.remove();
    for (const br of doc.querySelectorAll('br')) br.replaceWith('\n');
    for (const el of doc.querySelectorAll('p,div,li,h1,h2,h3,h4,h5,h6,blockquote,section')) el.append('\n\n');
    const text = (doc.body?.textContent || '').replace(/[ \t\r\f\v\u00a0]+/g, ' ').replace(/ *\n */g, '\n')
        .replace(/\n{3,}/g, '\n\n').trim();
    return text ? text.slice(0, DESCRIPTION_LIMIT) : null;
}

// ISBNs the package declares: urn:isbn:…, scheme="ISBN", or a bare ISBN-shaped identifier.
function isbns(metadata) {
    const found = [];
    for (const item of [metadata?.identifier, metadata?.altIdentifier, metadata?.source].flat(2)) {
        let value = null;
        if (item && typeof item === 'object') { if (/isbn/i.test(item.scheme || '')) value = item.value; }
        else if (typeof item === 'string') {
            value = item.match(/^urn:isbn:(.+)$/i)?.[1] ?? item.match(/^(?:isbn[:\s]*)?(\d[\d\s-]{8,16}[\dXx])$/i)?.[1] ?? null;
        }
        if (value && !found.includes(value)) found.push(String(value).slice(0, 24));
    }
    return found.slice(0, 5);
}

let book;
try {
    const config = new URLSearchParams(location.search);
    book = await makeBook(await openBookSource(config.get('name'), config.get('format')));
    // A missing or unsupported cover must not prevent metadata or import.
    let cover = null;
    if (config.get('cover') !== '0') try { cover = await embeddedCover(book); } catch { }
    let description = null;
    try { description = plainDescription(book.metadata?.description); } catch { }
    post({type: 'metadata', title: config.get('format') === 'cbz' ? null : languageText(book.metadata?.title),
        author: contributor(book.metadata?.author), cover, description, isbns: isbns(book.metadata)});
} catch { post({type: 'error'}); }
finally { book?.destroy?.(); }
