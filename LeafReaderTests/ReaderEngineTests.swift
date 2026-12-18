import XCTest
import SwiftUI
import WebKit
import PDFKit
@testable import LeafReader

@MainActor
final class ReaderEngineTests: XCTestCase {
    private var window: UIWindow?
    private var model: ReaderModel?
    private var store: LibraryStore?
    private var root: URL?
    private let preferences = ReaderPreferences(fontSize: 19, lineHeight: 1.65, font: "Georgia", theme: .day, scrolling: false)

    private func prepare(_ name: String, format: BookFormat, fixtures: Bool = false) throws -> (Book, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = directory
        let disk = try LibraryDisk(root: directory)
        let source = fixtures
            ? Bundle(for: type(of: self)).url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
            : Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Samples")
        return try prepare(file: try XCTUnwrap(source, "Missing test book: \(name)"), directory: directory, disk: disk)
    }
    private func prepare(file url: URL, directory: URL, disk: LibraryDisk) throws -> (Book, URL) {
        let book = try disk.prepareImport(url, existing: [])
        try adopt([book], directory: directory, disk: disk)
        return (book, disk.fileURL(book))
    }
    /// A library of `books` whose files are already in `disk`.
    private func adopt(_ books: [Book], directory: URL, disk: LibraryDisk) throws {
        try disk.save(books)
        store = LibraryStore(root: directory, seedSamples: false)
        addTeardownBlock { @MainActor [weak self] in
            self?.model?.webView?.stopLoading(); self?.window?.isHidden = true; self?.window = nil; self?.model = nil; self?.store = nil
            try? FileManager.default.removeItem(at: directory)
        }
    }
    private func show(_ book: Book, url: URL, locator: String? = nil, readerPreferences: ReaderPreferences? = nil,
                      isPreview: Bool = false) throws -> ReaderModel {
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: locator, isPreview: isPreview)
        self.model = model
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        let host = UIHostingController(rootView: WebBookSurface(model: model, url: url, preferences: readerPreferences ?? preferences))
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        return model
    }
    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 20) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "Timed out waiting for reader. Error: \(model?.error ?? "none")")
    }
    private func assertOpened(_ model: ReaderModel, contains text: String, timeout: TimeInterval = 20) async throws {
        try await waitUntil({ model.isReady || model.error != nil }, timeout: timeout)
        XCTAssertNil(model.error)
        XCTAssertTrue(model.isReady)
        let rendered = try await model.webView?.evaluateJavaScript("window.Leaf.visibleText()") as? String
        XCTAssertTrue(rendered?.localizedCaseInsensitiveContains(text) == true, "Missing '\(text)' in rendered content: \(rendered?.prefix(500) ?? "nil")")
    }
    func testChatClearanceUsesMeasuredPanelIncludingKeyboard() {
        let book = CGRect(x: 0, y: 0, width: 390, height: 844)
        XCTAssertEqual(ReaderClearance.height(book: book, chat: nil), 0)
        XCTAssertEqual(ReaderClearance.height(book: book, chat: CGRect(x: 8, y: 540, width: 374, height: 296)), 316)
        XCTAssertEqual(ReaderClearance.height(book: book, chat: CGRect(x: 8, y: 270, width: 374, height: 240)), 586)
        XCTAssertEqual(ReaderClearance.height(book: book, chat: CGRect(x: 8, y: 900, width: 374, height: 240)), 0)
    }
    func testContentsTracksExactTOCIdentityAcrossBothFlowsAndReopen() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let chapters = model.chapters
            for index in [0, 1, 2, 1, 3, 0, 2] {
                model.send("navigate", value: chapters[index].href)
                try await waitUntil { model.currentChapterID == chapters[index].id }
                XCTAssertEqual(model.chapterTitle, chapters[index].label)
            }
            let locator = model.locator
            model.webView?.stopLoading(); window?.isHidden = true; window = nil
            let reopened = try show(book, url: url, locator: locator, readerPreferences: prefs)
            try await waitUntil { reopened.isReady && reopened.currentChapterID == chapters[2].id }
            XCTAssertNil(reopened.error)
            reopened.webView?.stopLoading(); window?.isHidden = true; window = nil
        }
    }

    func testContentsDistinguishesDuplicateTitlesAndSharedTargetsAndClearsUnknownLocation() throws {
        let (book, _) = try prepare("The Art of Noticing.epub", format: .epub)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
        model.receive(["type": "toc", "items": [
            ["id": "0", "label": "Volume", "href": "chapter.xhtml"],
            ["id": "1", "label": "Return", "href": "chapter.xhtml", "depth": 1],
            ["id": "2", "label": "Return", "href": "chapter.xhtml#later", "depth": 1]
        ]])
        XCTAssertEqual(Set(model.chapters.map(\.id)).count, 3)
        for id in ["1", "2", "0"] {
            model.receive(["type": "relocate", "chapterID": id, "label": "Return", "locator": "epubcfi(/6/2!/4/2:0)"])
            XCTAssertEqual(model.chapters.filter { $0.id == model.currentChapterID }.count, 1)
            XCTAssertEqual(model.currentChapterID, id)
        }
        model.receive(["type": "relocate", "locator": "epubcfi(/6/4!/4/2:0)"])
        XCTAssertNil(model.currentChapterID, "An unmapped passage must not retain the previous chapter marker")
    }
    func testFinalEPUBLineStaysReachableWithChatWithoutRepaginationInBothFlows() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "attention")
        let web = try XCTUnwrap(model.webView)
        for size in [CGSize(width: 390, height: 720), CGSize(width: 720, height: 390)] {
            window?.frame.size = size
            try await Task.sleep(for: .milliseconds(250))
            let value = try await web.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'), sleep=ms=>new Promise(r=>setTimeout(r,ms));
                const viewport=document.querySelector('#reading-viewport'), rows=[];
                for(const scrolling of [false,true]) for(let fontSize=12;fontSize<=32;fontSize++) {
                    const i=fontSize%3, settings={...base,scrolling,fontSize,font:['Georgia','System','Palatino'][i],horizontalMargin:[12,20,36][i],background:['#FFFFFF','#F4EDDD','#17232E'][i],foreground:['#263440','#493F30','#D7DEE4'][i]};
                    window.Leaf.setReadingClearance({height:0});window.Leaf.applyPreferences(settings);await sleep(140);
                    await view.goTo(3);await sleep(80);
                    let content=view.renderer.getContents().find(c=>c.index===3),doc=content.doc;
                    const walker=doc.createTreeWalker(doc.body,NodeFilter.SHOW_TEXT);let node,last;
                    while(node=walker.nextNode())if(node.textContent.trim())last=node;
                    const end=last.textContent.trimEnd().length,range=doc.createRange();range.setStart(last,end-1);range.setEnd(last,end);
                    const cfi=view.getCFI(3,range);await view.goTo(cfi);await sleep(100);
                    const before={width:view.clientWidth,height:view.clientHeight,pages:view.renderer.pages,text:doc.body.textContent,cfi:view.lastLocation.cfi,bottom:range.getBoundingClientRect().bottom+doc.defaultView.frameElement.getBoundingClientRect().top};
                    if(!scrolling){const restored=view.lastLocation.range.cloneRange();restored.setEnd(doc.body,doc.body.childNodes.length);view.lastLocation.range=restored;}
                    const clearance=Math.round(view.clientHeight*.6);
                    window.Leaf.setReadingClearance({height:clearance});await sleep(80);
                    if(scrolling){const container=doc.defaultView.frameElement.getRootNode().getElementById('container');container.scrollTop=container.scrollHeight;}
                    else viewport.scrollTop=clearance;
                    await sleep(120);
                    const maximumLift=viewport.scrollTop, available=view.clientHeight-clearance;
                    const maximumFinalTop=range.getBoundingClientRect().top+doc.defaultView.frameElement.getBoundingClientRect().top;
                    const frameAtMaximum=doc.defaultView.frameElement.getBoundingClientRect();
                    const clip=doc.defaultView.frameElement.getRootNode().getElementById('container').getBoundingClientRect();
                    const painted=[];const glyphs=doc.createTreeWalker(doc.body,NodeFilter.SHOW_TEXT);let textNode;
                    while(textNode=glyphs.nextNode()) {
                        if(!textNode.textContent.trim())continue;
                        const textRange=doc.createRange();textRange.selectNodeContents(textNode);
                        for(const r of textRange.getClientRects()) {
                            const top=r.top+frameAtMaximum.top,bottom=r.bottom+frameAtMaximum.top;
                            if(r.width&&r.height&&r.right+frameAtMaximum.left>clip.left&&r.left+frameAtMaximum.left<clip.right&&bottom>Math.max(0,clip.top)&&top<Math.min(available,clip.bottom))painted.push({top,bottom,left:r.left+frameAtMaximum.left});
                        }
                    }
                    const neededLift=Math.max(0,before.bottom-available);
                    // A landscape spread can have a tall left column and a short
                    // final right column. Check reachability, not that the last
                    // glyph stays visible while lifting the other column to max.
                    if(!scrolling)viewport.scrollTop=neededLift;
                    await sleep(40);
                    const rect=range.getBoundingClientRect(),frame=doc.defaultView.frameElement.getBoundingClientRect();
                    rows.push({scrolling,fontSize,font:settings.font,width:view.clientWidth,height:view.clientHeight,pages:view.renderer.pages,beforeWidth:before.width,beforeHeight:before.height,beforePages:before.pages,sameText:doc.body.textContent===before.text,bottom:rect.bottom+frame.top,available,top:rect.top+frame.top,loaded:view.renderer.getContents().length,cfiValid:view.resolveCFI(cfi).anchor(doc).toString()===range.toString(),keptPage:scrolling||view.lastLocation.cfi===before.cfi,maximumLift,neededLift,actualLift:viewport.scrollTop,maximumFinalTop,paintedLinesAtMaximum:painted.length,paintedAtMaximum:painted.slice(-6)});
                    window.Leaf.setReadingClearance({height:0});await sleep(40);
                    if(viewport.scrollTop!==0)throw new Error('Closing chat left the page lifted');
                }
                return rows;
                """, arguments: ["base": preferences.payload], in: nil, contentWorld: .page)
            let rows = try XCTUnwrap(value as? [[String: Any]])
            XCTAssertEqual(rows.count, 42)
            let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: rows, options: .prettyPrinted), uniformTypeIdentifier: "public.json")
            attachment.name = "End clearance 12–32 pt both flows \(size)"; attachment.lifetime = .keepAlways; add(attachment)
            for row in rows {
                let label = "\(size) \(row)"
                XCTAssertEqual(row["width"] as? Double, row["beforeWidth"] as? Double, label)
                XCTAssertEqual(row["height"] as? Double, row["beforeHeight"] as? Double, label)
                if row["scrolling"] as? Bool == false { XCTAssertEqual(row["pages"] as? Double, row["beforePages"] as? Double, label) }
                XCTAssertEqual(row["sameText"] as? Bool, true, label)
                XCTAssertEqual(row["cfiValid"] as? Bool, true, label)
                XCTAssertEqual(row["keptPage"] as? Bool, true, label)
                XCTAssertLessThanOrEqual(try XCTUnwrap(row["bottom"] as? Double), try XCTUnwrap(row["available"] as? Double) + 2, label)
                XCTAssertGreaterThan(try XCTUnwrap(row["top"] as? Double), -1, label)
                XCTAssertGreaterThan(row["paintedLinesAtMaximum"] as? Int ?? 0, 0, "Maximum lift must never blank the entire page: \(label)")
                XCTAssertLessThanOrEqual(row["loaded"] as? Int ?? 99, 3, label)
            }
        }
    }
    func testPDFClearancePreservesZoomAndPageGeometryAndRestoresInset() async throws {
        let (book,url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil); self.model = model
        let pdf = ReaderPDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 720))
        pdf.autoScales = true; pdf.displayMode = .singlePageContinuous; pdf.displayDirection = .vertical
        model.configurePDF(pdf, url: url)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene); let controller = UIViewController(); window.rootViewController = controller
        controller.view.addSubview(pdf); window.makeKeyAndVisible(); self.window = window
        pdf.frame = controller.view.bounds; pdf.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        func scrollView(_ view: UIView) -> UIScrollView? {
            for child in view.subviews { if let scroll = child as? UIScrollView { return scroll }; if let scroll = scrollView(child) { return scroll } }; return nil
        }
        let scroll = try XCTUnwrap(scrollView(pdf)), page = try XCTUnwrap(pdf.document?.page(at: 3))
        pdf.go(to: page); try await Task.sleep(for: .milliseconds(150))
        let bounds=page.bounds(for: .cropBox), scale=pdf.scaleFactor, original=scroll.contentInset.bottom
        let ink=try XCTUnwrap(page.selection(for: NSRange(location: 0,length: (page.string ?? "").utf16.count))).bounds(for: page)
        let blank=max(0,pdf.convert(bounds,from:page).maxY-pdf.convert(ink,from:page).maxY)
        for height: CGFloat in [240,480,320,0,240,0] {
            model.setReadingClearance(height); pdf.layoutIfNeeded()
            XCTAssertEqual(scroll.contentInset.bottom, original+max(0,height-blank), accuracy: 1)
            XCTAssertEqual(pdf.scaleFactor, scale, accuracy: 0.001); XCTAssertEqual(page.bounds(for: .cropBox), bounds)
            if height>0 {
                scroll.contentOffset.y = scroll.contentSize.height+scroll.adjustedContentInset.bottom-scroll.bounds.height
                let final=pdf.convert(ink,from:page)
                XCTAssertLessThanOrEqual(final.maxY,pdf.bounds.height-height+2)
                XCTAssertGreaterThan(final.maxY,0)
            }
        }
    }
    /// A PDF's last page keeps its own blank paper. When that is taller than the screen (the
    /// reading area of a large iPhone in landscape), the very end of the document shows only
    /// paper, with or without chat. Leaf adds no scroll range there, and the last line can
    /// still be put in view above chat.
    func testPDFEndingCanBePutAboveChatWhenItsBlankPaperIsTallerThanTheScreen() async throws {
        let (book,url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil); self.model = model
        let area = CGRect(x: 0, y: 0, width: 832, height: 420)
        let pdf = ReaderPDFView(frame: area)
        pdf.autoScales = true; pdf.displayMode = .singlePageContinuous; pdf.displayDirection = .vertical
        model.configurePDF(pdf, url: url)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene); let controller = UIViewController(); window.rootViewController = controller
        controller.view.addSubview(pdf); window.makeKeyAndVisible(); self.window = window
        pdf.frame = area; pdf.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        func scrollView(_ view: UIView) -> UIScrollView? {
            for child in view.subviews { if let scroll = child as? UIScrollView { return scroll }; if let scroll = scrollView(child) { return scroll } }; return nil
        }
        let scroll = try XCTUnwrap(scrollView(pdf)), page = try XCTUnwrap(pdf.document?.page(at: 3))
        pdf.go(to: page); try await Task.sleep(for: .milliseconds(150))
        let original = scroll.contentInset.bottom
        let ink = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: (page.string ?? "").utf16.count))).bounds(for: page)
        func lastLine() -> CGFloat { pdf.convert(ink, from: page).maxY }
        let blank = pdf.convert(page.bounds(for: pdf.displayBox), from: page).maxY - lastLine()
        XCTAssertGreaterThan(blank, area.height, "The last page should end in more blank paper than this screen shows (scale \(pdf.scaleFactor))")
        // The reading chat, an enlarged one, and the most room chat may take from this screen.
        for height: CGFloat in [176, 300, 376] {
            model.setReadingClearance(height); pdf.layoutIfNeeded()
            XCTAssertEqual(scroll.contentInset.bottom, original, accuracy: 1, "The paper already clears chat: no scroll range is added")
            let maximum = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            scroll.contentOffset.y = maximum
            XCTAssertLessThan(lastLine(), 0, "At the very end only the page's own paper is in view")
            let wanted = area.height - height - 8
            scroll.contentOffset.y -= wanted - lastLine()
            XCTAssertGreaterThan(scroll.contentOffset.y, -scroll.adjustedContentInset.top)
            XCTAssertLessThan(scroll.contentOffset.y, maximum)
            XCTAssertEqual(lastLine(), wanted, accuracy: 1, "The last line sits just above chat \(height)")
        }
    }
    func testSelectionRefreshSnapshotsTheCurrentRangeAndIgnoresCancellationInBothFlows() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let selectWord = """
            const view=document.querySelector('foliate-view'),content=view.renderer.getContents()[0],doc=content.doc,node=doc.querySelector('p').firstChild;
            const start=node.data.indexOf(word);if(start<0)throw new Error('Missing fixture word');
            const range=doc.createRange();range.setStart(node,start);range.setEnd(node,start+word.length);
            const selection=doc.getSelection();selection.removeAllRanges();selection.addRange(range);
            return {text:selection.toString(),locator:view.getCFI(content.index,range),place:view.lastLocation.cfi};
            """
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let web = try XCTUnwrap(model.webView)
            if !model.isBookmarked { model.toggleBookmark() }
            let bookmarks = model.book?.bookmarks
            _ = try await web.callAsyncJavaScript(selectWord, arguments: ["word": "Attention"], in: nil, contentWorld: .page)
            try await waitUntil { model.selectedReadingContext()?.text == "Attention" }
            // An IPC selection message may still be pending when the menu is requested.
            // Disconnecting that bridge leaves the cache stale while the real DOM changes.
            web.configuration.userContentController.removeScriptMessageHandler(forName: "leaf")
            let expected = try await web.callAsyncJavaScript(selectWord, arguments: ["word": "way"], in: nil, contentWorld: .page) as? [String: String]
            XCTAssertEqual(model.selectedReadingContext()?.text, "Attention")
            _ = try await web.evaluateJavaScript("window.savedContextForTest=window.Leaf.chatContext;window.Leaf.chatContext=()=>{const value=window.savedContextForTest();const end=performance.now()+180;while(performance.now()<end){};return value;};void 0;")
            let cancelled = Task { await model.refreshSelectedWebContext() }
            try await Task.sleep(for: .milliseconds(25)); cancelled.cancel(); await cancelled.value
            XCTAssertEqual(model.selectedReadingContext()?.text, "Attention", "A cancelled request cannot attach a late selection")
            _ = try await web.evaluateJavaScript("window.Leaf.chatContext=window.savedContextForTest;delete window.savedContextForTest;")
            await model.refreshSelectedWebContext()
            XCTAssertEqual(model.selectedReadingContext()?.text, expected?["text"])
            XCTAssertEqual(model.selectedReadingContext()?.locator, expected?["locator"])
            XCTAssertTrue(model.selectedReadingContext()?.precedingText?.contains("Attention is a") == true)
            XCTAssertNotNil(model.selectedReadingContext()?.progress)
            let requestContext = try await model.readingChatContext()
            XCTAssertEqual(requestContext?.text, expected?["text"])
            XCTAssertTrue(requestContext?.precedingText?.contains("Attention is a") == true)
            let currentPlace = try await web.evaluateJavaScript("window.Leaf.currentLocation()") as? String
            XCTAssertEqual(currentPlace, expected?["place"])
            XCTAssertEqual(model.book?.bookmarks, bookmarks)
            model.clearNativeSelection(); await model.refreshSelectedWebContext()
            XCTAssertNil(model.selectedReadingContext(), "Clearing selection must not substitute page text for a selected quote")
        }
    }
    func testNearbyChatTextIsBoundedExcludesHiddenContentAndStopsAtVisibleBoundary() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "attention")
        let result = try await model.webView?.callAsyncJavaScript("""
            const {nearbyChatText}=await import('./chat-context.js');
            const doc=document.implementation.createHTMLDocument('context');
            doc.body.innerHTML='<p>'+('old '.repeat(2000))+'<span hidden>HIDDEN SECRET</span>Lin arrived. </p><p>He hid the key. VISIBLE END FUTURE SECRET</p><p>UNLOADED FUTURE</p>';
            const node=doc.querySelectorAll('p')[1].firstChild,focus=doc.createRange(),visible=doc.createRange();
            focus.setStart(node,3);focus.setEnd(node,15);visible.setStart(node,0);visible.setEnd(node,26);
            const context=nearbyChatText(focus,visible),page=nearbyChatText(visible);
            return {before:context.precedingText,after:context.followingText,pageAfter:page.followingText,unchanged:focus.toString()==='hid the key.',loaded:document.querySelector('foliate-view').renderer.getContents().length};
            """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
        let value = try XCTUnwrap(result)
        XCTAssertLessThanOrEqual((value["before"] as? String ?? "").count, ReadingContextLimits.capture.before)
        XCTAssertTrue((value["before"] as? String ?? "").contains("Lin arrived."))
        XCTAssertFalse((value["before"] as? String ?? "").contains("HIDDEN SECRET"))
        XCTAssertFalse((value["after"] as? String ?? "").contains("FUTURE"))
        XCTAssertEqual(value["pageAfter"] as? String, ""); XCTAssertEqual(value["unchanged"] as? Bool, true)
        XCTAssertLessThanOrEqual(value["loaded"] as? Int ?? 100, 3)
    }
    /// Each footnote markup pattern opens its note without moving the page; ordinary
    /// links still go to their target. Clicks the rendered references in both flows.
    func testFootnoteReferencesPeekWithoutMovingAndOrdinaryLinksStillJumpInBothFlows() async throws {
        let (book, url) = try prepare("Footnotes.epub", format: .epub, fixtures: true)
        let notes: [(ref: String, label: String, contains: [String], excludes: [String])] = [
            ("r1", "1", ["Aside footnote first paragraph", "Aside footnote second paragraph"], []),
            ("r2", "2", ["Endnote list text: the log ran to forty volumes."], ["↩"]),
            ("r3", "3", ["Role endnote text: the oldest chart is dated 1702."], ["↩"]),
            ("r4", "4", ["Plain anchor note text: the pier was built by the parish."], ["[4]"]),
            ("r5", "*", ["Star note text: the bell was cast in Bristol."], []),
        ]
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            // Each flow starts at the opening: without a locator the second flow would open where
            // the first one left the book (Chapter Two), and the way back would rightly return there.
            let model = try show(book, url: url, locator: "section:0", readerPreferences: prefs)
            try await assertOpened(model, contains: "Footnote harbour line one")
            let web = try XCTUnwrap(model.webView)
            /// Waits with a description, so a failure names the step, flow and reader state.
            func wait(_ step: String, _ condition: () -> Bool) async throws {
                let deadline = Date().addingTimeInterval(8)
                while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertTrue(condition(), "\(step) (scrolling=\(scrolling)): chapter '\(model.chapterTitle)' at \(model.locator), note \(model.footnote?.text.prefix(40) ?? "none")")
            }
            func click(_ id: String) async throws {
                _ = try await web.callAsyncJavaScript("""
                    const view=document.querySelector('foliate-view');
                    view.renderer.getContents().find(c=>c.index===0).doc.getElementById(id).click();
                    """, arguments: ["id": id], in: nil, contentWorld: .page)
            }
            let start = try await web.evaluateJavaScript("window.Leaf.currentLocation()") as? String
            XCTAssertTrue(start?.hasPrefix("epubcfi(/6/2!") == true, "Starts in Chapter One: \(start ?? "nil")")
            for note in notes {
                model.footnote = nil
                try await click(note.ref)
                try await wait("model.footnote != nil", { model.footnote != nil })
                let peek = try XCTUnwrap(model.footnote, "\(note.ref) scrolling=\(scrolling)")
                XCTAssertEqual(peek.label, note.label, note.ref)
                for text in note.contains { XCTAssertTrue(peek.text.contains(text), "\(note.ref): \(peek.text)") }
                for text in note.excludes { XCTAssertFalse(peek.text.contains(text), "\(note.ref): \(peek.text)") }
                XCTAssertFalse(peek.truncated)
                try await Task.sleep(for: .milliseconds(300))
                let now = try await web.evaluateJavaScript("window.Leaf.currentLocation()") as? String
                XCTAssertEqual(now, start, "Peeking at \(note.ref) must not move the page (scrolling=\(scrolling))")
            }
            // Leaving for the note's own place is a jump that offers the way back.
            model.footnote = nil
            try await click("r2")
            try await wait("model.footnote != nil", { model.footnote != nil })
            model.showFootnoteInBook()
            XCTAssertNil(model.footnote)
            try await wait("show in book", { model.chapterTitle == "Notes" })
            XCTAssertEqual(model.returnPoint?.locator, start)
            model.returnToReadingPoint()
            try await wait("back from the note", { model.chapterTitle == "Chapter One" })
            try await Task.sleep(for: .milliseconds(300))
            let back = try await web.evaluateJavaScript("window.Leaf.currentLocation()") as? String
            XCTAssertEqual(back, start, "The way back returns to the same line (scrolling=\(scrolling))")
            // Ordinary links: a whole chapter, and a fragment that is a heading.
            for (link, chapter) in [("toChapterTwo", "Chapter Two"), ("toScene", "Chapter Two")] {
                model.send("navigate", value: try XCTUnwrap(start)); model.dismissReturnPoint()
                try await wait("back to the start before \(link)", { model.chapterTitle == "Chapter One" })
                try await Task.sleep(for: .milliseconds(300))
                try await click(link)
                try await wait("followed \(link)", { model.chapterTitle == chapter })
                XCTAssertNil(model.footnote, "\(link) is an ordinary link")
            }
            window?.isHidden = true; window = nil; self.model = nil
        }
    }
    func testAgentBookSearchStopsAtTheSelectionInBothFlowsWithoutMovingReader() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let web = try XCTUnwrap(model.webView)
            let value = try await web.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view');await view.goTo(1);
                const content=view.renderer.getContents().find(c=>c.index===1),doc=content.doc,node=doc.querySelector('p').firstChild;
                const at=node.data.indexOf('Attention'),range=doc.createRange();range.setStart(node,at);range.setEnd(node,at+9);
                return {locator:view.getCFI(1,range),place:view.lastLocation.cfi,loaded:view.renderer.getContents().length};
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            let locator = try XCTUnwrap(value?["locator"] as? String)
            let context = ReadingChatContext(title: book.title, author: book.author, chapter: "The ordinary world", text: "Attention", source: "selection", locator: locator, progress: model.fraction)
            let agentBook = try await model.readingAgentBook(for: context)
            let agent = try XCTUnwrap(agentBook)
            XCTAssertEqual(agent.boundary.section, 1)
            let coverage = try await agent.index.prepare(through: agent.boundary, deadline: .distantFuture)
            XCTAssertEqual(coverage, BookTextIndex.Coverage(indexed: 2, eligible: 2))
            let hits = agent.index.search(["attention", "Choose one thing", "You cannot hold"], within: agent.boundary, limit: 10).hits
            XCTAssertFalse(hits.isEmpty)
            XCTAssertTrue(hits.allSatisfy { !$0.text.contains("Choose one thing") && !$0.text.contains("You cannot hold") })
            let after = try await web.evaluateJavaScript("window.Leaf.currentLocation()") as? String
            XCTAssertEqual(after, value?["place"] as? String)
            let loaded = try await web.evaluateJavaScript("document.querySelector('foliate-view').renderer.getContents().length") as? Int
            XCTAssertEqual(loaded, value?["loaded"] as? Int)
            // Opening Ask Leaf records the reading position, so other chats can search
            // this book later without reading past it.
            await model.warmBookText()
            let directory = try XCTUnwrap(store?.disk?.root).appendingPathComponent("ChatIndex/\(book.fingerprint)/v1", isDirectory: true)
            let saved = try XCTUnwrap(BookTextIndex.savedPosition(in: directory))
            XCTAssertEqual(saved.locator, model.locator); XCTAssertEqual(saved.progress, model.fraction, accuracy: 0.0001)
        }
    }
    func testEarlierMentionsFindExactPastPlacesAndReportUnavailableSections() async throws {
        let (book, url) = try prepare("EarlierMentions.epub", format: .epub, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, locator: "section:2", readerPreferences: prefs)
            try await assertOpened(model, contains: "signed the guest book")
            let web = try XCTUnwrap(model.webView)
            let selected = try await web.callAsyncJavaScript("""
                const view = document.querySelector('foliate-view');
                const doc = view.renderer.getContents().find(c => c.index === 2).doc;
                const range = doc.createRange();
                range.selectNodeContents(doc.querySelector('#selected').firstChild);
                return view.getCFI(2, range);
                """, arguments: [:], in: nil, contentWorld: .page) as? String
            func selectedLineTop() async throws -> Double? {
                try await web.callAsyncJavaScript("""
                    const view = document.querySelector('foliate-view');
                    const doc = view.renderer.getContents().find(c => c.index === 2)?.doc;
                    const line = doc?.querySelector('#selected')?.getBoundingClientRect();
                    if (!line || !line.width || !line.height) return null;
                    const frame = doc.defaultView.frameElement.getBoundingClientRect();
                    const screen = view.getBoundingClientRect();
                    const top = frame.top + line.top, left = frame.left + line.left;
                    if (left < screen.left || left + line.width > screen.right || top < screen.top || top + line.height > screen.bottom) return null;
                    return top;
                    """, arguments: [:], in: nil, contentWorld: .page) as? Double
            }
            let initialTop = try await selectedLineTop()
            let expectedTop = try XCTUnwrap(initialTop, "Start with the selected line on screen (scrolling=\(scrolling))")
            let origin = model.locator
            model.openEarlierMentions(term: "林舟", location: try XCTUnwrap(selected))
            let request = try XCTUnwrap(model.earlierMentionsRequest)
            let results = try await model.loadEarlierMentions(request)
            XCTAssertEqual(results.items.map(\.label), ["Arrival", "Crossing", "Lantern"])
            XCTAssertFalse(results.incomplete)
            XCTAssertEqual(model.locator, origin)
            XCTAssertEqual(Set(results.items.map(\.locator)).count, 3)
            XCTAssertTrue(results.items.allSatisfy { !$0.snippet.contains("PLANTED") && !$0.snippet.contains("FUTURE") })

            for (item, expected) in zip(results.items, ["local", "second", "first"]) {
                model.visitEarlierMention(item, from: request)
                let deadline = Date.now.addingTimeInterval(5)
                var id: String?
                repeat {
                    id = try await web.callAsyncJavaScript("""
                        const view = document.querySelector('foliate-view');
                        if (!window.Leaf.isLocationVisible(locator)) return null;
                        const target = view.resolveCFI(locator);
                        const doc = view.renderer.getContents().find(c => c.index === target.index)?.doc;
                        return doc && target.anchor(doc).startContainer.parentElement.closest('p')?.id;
                        """, arguments: ["locator": item.locator], in: nil, contentWorld: .page) as? String
                    if id == nil { try await Task.sleep(for: .milliseconds(50)) }
                } while id == nil && Date.now < deadline
                XCTAssertEqual(id, expected, "Each result opens its exact occurrence (scrolling=\(scrolling))")
                XCTAssertTrue(model.returnPoint?.isEarlierMentions == true)
                model.returnToReadingPoint()
                let restoreDeadline = Date.now.addingTimeInterval(6)
                var restoredTop: Double?
                repeat {
                    restoredTop = try await selectedLineTop()
                    if let restoredTop, abs(restoredTop - expectedTop) <= 4 { break }
                    try await Task.sleep(for: .milliseconds(50))
                } while Date.now < restoreDeadline
                XCTAssertEqual(restoredTop ?? -1, expectedTop, accuracy: 4,
                               "Return from \(expected) to \(origin); now at \(model.locator) (scrolling=\(scrolling))")
            }

            _ = try await web.callAsyncJavaScript("""
                document.querySelector('foliate-view').book.sections[1].createDocument = async () => { throw Error('unavailable'); };
                """, arguments: [:], in: nil, contentWorld: .page)
            let partial = try await model.loadEarlierMentions(request)
            XCTAssertTrue(partial.incomplete)
            XCTAssertNotNil(partial.coverageNotice)
            XCTAssertEqual(partial.items.map(\.label), ["Arrival", "Lantern"])
            model.dismissEarlierMentions()
        }
    }
    func testEarlierPDFMentionsUseUTF16OffsetsAndClipAtSelection() {
        let text = "😀 林舟 at dawn. 林舟 at noon. 林舟 PLANTED FUTURE 林舟" as NSString
        let selected = text.range(of: "林舟 PLANTED").location
        let results = ReaderEarlierMentions.matches(onPage: 3, text: text, term: "林舟", before: selected, limit: 6)
        let positions = [text.range(of: "林舟 at noon").location, text.range(of: "林舟 at dawn").location]
        XCTAssertEqual(results.map(\.locator), positions.map { PDFLocator.position(page: 3, offset: $0) })
        XCTAssertEqual(results.map(\.label), ["Page 4", "Page 4"])
        XCTAssertTrue(results.allSatisfy { !$0.snippet.contains("PLANTED") && $0.snippet.hasSuffix("noon.") })
        XCTAssertTrue(ReaderEarlierMentions.matches(onPage: 3, text: text, term: "林舟", before: 0, limit: 6).isEmpty)
    }
    func testSelectionRefreshKeepsTheLatestNeighborCFIWhenAnotherChapterRetainsASelection() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, readerPreferences: prefs)
        try await assertOpened(model, contains: "attention")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
            await view.goTo(1);
            const end=performance.now()+8000;
            while(!r.getContents().some(c=>c.index===2&&c.doc?.body)){if(performance.now()>end)throw new Error('Neighbor not ready');await sleep(10);}
            const frame=r.getContents().find(c=>c.index===2).doc.defaultView.frameElement,container=frame.parentElement.parentElement;
            container.scrollTop=frame.parentElement.getBoundingClientRect().top-container.getBoundingClientRect().top+container.scrollTop-container.clientHeight*.45;
            await sleep(300);
            """, arguments: [:], in: nil, contentWorld: .page)
        web.configuration.userContentController.removeScriptMessageHandler(forName: "leaf")
        let state = try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),contents=view.renderer.getContents();
            const earlier=contents.find(c=>c.index===1),latest=contents.find(c=>c.index===2);
            function select(content){const doc=content.doc,node=doc.querySelector('p').firstChild,range=doc.createRange();range.setStart(node,2);range.setEnd(node,12);doc.body.tabIndex=-1;doc.body.focus({preventScroll:true});const selected=doc.getSelection();selected.removeAllRanges();selected.addRange(range);return {range,selected};}
            const old=select(earlier);
            await new Promise(resolve=>setTimeout(resolve,80));
            const current=select(latest);
            latest.doc.body.focus({preventScroll:true});
            await new Promise(resolve=>setTimeout(resolve,80));
            return {text:current.selected.toString(),expected:view.getCFI(2,current.range),oldRetained:!old.selected.isCollapsed,place:view.lastLocation.cfi};
            """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
        let expected = try XCTUnwrap(state)
        XCTAssertEqual(expected["oldRetained"] as? Bool, true, "Keep the older chapter range to reproduce the stale lookup")
        XCTAssertFalse((expected["text"] as? String ?? "").isEmpty)
        await model.refreshSelectedWebContext()
        XCTAssertEqual(model.selectedReadingContext()?.text, expected["text"] as? String)
        XCTAssertEqual(model.selectedReadingContext()?.locator, expected["expected"] as? String, "The latest selection owns the CFI")
        let currentPlace = try await web.evaluateJavaScript("window.Leaf.currentLocation()") as? String
        XCTAssertEqual(currentPlace, expected["place"] as? String)
        _ = try await web.callAsyncJavaScript("""
            const contents=document.querySelector('foliate-view').renderer.getContents();
            contents.find(c=>c.index===2).doc.getSelection().removeAllRanges();
            await new Promise(resolve=>setTimeout(resolve,80));
            return contents.find(c=>c.index===1).doc.getSelection().toString();
            """, arguments: [:], in: nil, contentWorld: .page)
        await model.refreshSelectedWebContext()
        XCTAssertNil(model.selectedReadingContext(), "Clearing the current range must not resurrect the retained older chapter selection")
        let mountedAfterNavigation = try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),doc=view.renderer.getContents().find(c=>c.index===2).doc;
            const range=doc.createRange(),node=doc.querySelector('p').firstChild;
            range.setStart(node,2);range.setEnd(node,12);doc.getSelection().addRange(range);
            await new Promise(resolve=>setTimeout(resolve,80));
            await window.Leaf.command({action:'navigate',value:'section:0'});
            await new Promise(resolve=>setTimeout(resolve,100));
            return view.renderer.getContents().map(c=>c.index);
            """, arguments: [:], in: nil, contentWorld: .page) as? [Int]
        XCTAssertFalse(try XCTUnwrap(mountedAfterNavigation).contains(2), "Navigation must evict the distant selection owner")
        await model.refreshSelectedWebContext()
        XCTAssertNil(model.selectedReadingContext(), "An evicted owner cannot fall back to an older mounted selection")
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: expected), uniformTypeIdentifier: "public.json")
        attachment.name = "Latest neighboring selection and retained prior range"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testSpeechRevealPreservesChapterHrefAndElementAnchorsInBothFlows() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let result = try await model.webView?.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view');
                await window.Leaf.readAloudChunk({locator:'section:0'});
                const href=view.book.sections[2].id;
                await window.Leaf.revealReadAloud({locator:href});
                const chapter=view.renderer.getContents()[0],heading=chapter.doc.querySelector('h1');
                heading.id='speech-reveal-heading';
                const numeric=view.renderer.getContents()[0].index;
                await window.Leaf.revealReadAloud({locator:href+'#speech-reveal-heading'});
                return {numeric,element:view.renderer.getContents()[0].index,heading:heading.textContent,source:await window.Leaf.readAloudChunk({locator:'section:2'})};
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            XCTAssertEqual(result?["numeric"] as? Int, 2); XCTAssertEqual(result?["element"] as? Int, 2)
            XCTAssertFalse((result?["heading"] as? String ?? "").isEmpty)
            XCTAssertNotNil(result?["source"]); XCTAssertNil(model.error)
        }
    }
    func testScrollSpeechStaysAboveListeningAndChatOverlaysThroughReflowAndBookEnd() async throws {
        let (book, url) = try prepare("SpokenLines.html", format: .html, fixtures: true)
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, readerPreferences: prefs)
        try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
        XCTAssertNil(model.error)
        let web = try XCTUnwrap(model.isReady ? model.webView : nil)
        let loaded = try await model.readAloudPassage(at: "section:0")
        let packet = try XCTUnwrap(loaded)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(packet))
        var rows: [[String: Any]] = []
        for viewport in [CGSize(width: 390, height: 720), CGSize(width: 720, height: 390)] {
            window?.frame.size = viewport
            try await Task.sleep(for: .milliseconds(200))
            for size in 12...32 {
                prefs.fontSize = Double(size); prefs.font = ["Georgia", "Palatino", "System"][size % 3]
                prefs.theme = [.day, .paper, .night][size % 3]; prefs.horizontalMargin = [12, 20, 36][size % 3]
                let result = try await web.callAsyncJavaScript("""
                    const view=document.querySelector('foliate-view'),sleep=ms=>new Promise(r=>setTimeout(r,ms)),rows=[];
                    window.Leaf.applyPreferences(settings);await sleep(100);
                    for(const requestedClearance of [110,280])for(const location of [3,300,650,12]) {
                        // UIWindow's safe area makes its actual WebView shorter
                        // than the outer frame. Keep a real readable band in
                        // this synthetic overlay instead of covering all but14px.
                        const bottomClearance=Math.min(requestedClearance,Math.max(0,innerHeight-100));
                        await window.Leaf.setSpokenRange({passage:packet,locator:packet.locator,location,length:1,follow:true,bottomClearance});await sleep(20);
                        const segment=packet.segments.find(s=>location>=s.offset&&location<s.offset+s.length),target=view.resolveCFI(segment.locator),content=view.renderer.getContents().find(c=>c.index===target.index);
                        const range=target.anchor(content.doc),node=range.startContainer,offset=range.startOffset+location-segment.offset;
                        range.setStart(node,offset);range.setEnd(node,offset+1);
                        const glyphRects=[...range.getClientRects()],word=glyphRects.find(r=>r.width>0&&r.height>0),frame=content.doc.defaultView.frameElement.getBoundingClientRect(),bottom=innerHeight-bottomClearance;
                        rows.push({size:settings.fontSize,font:settings.font,requestedClearance,bottomClearance,location,viewport:[innerWidth,innerHeight],top:word.top+frame.top,bottom:word.bottom+frame.top,
                            glyphRects:glyphRects.map(r=>[r.left,r.top,r.width,r.height]),
                            visible:word.top+frame.top>=-1&&word.bottom+frame.top<=bottom+1,
                            sameCFI:view.resolveCFI(packet.locator).anchor(content.doc).toString()===packet.text,
                            painted:content.overlayer.element.querySelectorAll('[data-leaf-spoken-line] rect').length===1});
                    }
                    return rows;
                    """, arguments: ["settings": prefs.payload, "packet": encoded], in: nil, contentWorld: .page)
                rows += try XCTUnwrap(result as? [[String: Any]])
            }
        }
        let tail = try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
            let last=packet;for(let i=0;i<20;i++){const next=await window.Leaf.readAloudChunk({locator:last.nextLocator});if(!next)break;last=next;}
            const location=last.text.length-1,bottomClearance=Math.min(220,Math.max(0,innerHeight-100));
            await window.Leaf.setSpokenRange({passage:last,locator:last.locator,location,length:1,follow:true,bottomClearance});await sleep(60);
            const segment=last.segments.find(s=>location>=s.offset&&location<s.offset+s.length),target=view.resolveCFI(segment.locator),content=r.getContents().find(c=>c.index===target.index),range=target.anchor(content.doc),node=range.startContainer,offset=range.startOffset+location-segment.offset;
            range.setStart(node,offset);range.setEnd(node,offset+1);
            const word=[...range.getClientRects()].find(rect=>rect.width>0&&rect.height>0),frame=content.doc.defaultView.frameElement.getBoundingClientRect();
            const lastVisible=word.top+frame.top>=-1&&word.bottom+frame.top<=innerHeight-bottomClearance+1;
            const lastPosition={top:word.top+frame.top,bottom:word.bottom+frame.top,availableBottom:innerHeight-bottomClearance};
            await view.goTo(0);await r.scrollToAnchor(0);await sleep(80);const before=r.start,locator=view.lastLocation.cfi;
            await window.Leaf.setSpokenRange({passage:packet,locator:packet.locator,location:650,length:1,follow:false,bottomClearance});await sleep(80);
            const offPreservesPosition=Math.abs(r.start-before)<1&&view.lastLocation.cfi===locator;
            window.Leaf.clearSpokenRange();await sleep(40);
            const container=r.getContents()[0].doc.defaultView.frameElement.parentElement.parentElement;
            return {lastVisible,lastPosition,offPreservesPosition,cleared:!content.overlayer.element.querySelector('[data-leaf-spoken-line]'),endSpaceAfterClear:parseFloat(container.style.getPropertyValue('--leaf-book-end-space'))||0};
            """, arguments: ["packet": encoded], in: nil, contentWorld: .page)
        let final = try XCTUnwrap(tail as? [String: Any])
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: ["rows": rows, "final": final]), uniformTypeIdentifier: "public.json")
        attachment.name = "Scroll spoken line above overlays 12-32pt portrait landscape"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertEqual(rows.count, 336)
        for row in rows { for key in ["visible", "sameCFI", "painted"] { XCTAssertEqual(row[key] as? Bool, true, "\(key): \(row)") } }
        for key in ["lastVisible", "offPreservesPosition", "cleared"] { XCTAssertEqual(final[key] as? Bool, true, "\(key): \(final)") }
        XCTAssertEqual(final["endSpaceAfterClear"] as? Double ?? -1, 0, accuracy: 1)
        XCTAssertNil(model.error)
    }

    func testScrollSpeechRevealVerifiesLayoutAndCancelsStaleRecovery() async throws {
        let (book, url) = try prepare("SpokenLines.html", format: .html, fixtures: true)
        var prefs = preferences; prefs.scrolling = true; prefs.fontSize = 13; prefs.font = "Palatino"
        let model = try show(book, url: url, readerPreferences: prefs)
        try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
        XCTAssertNil(model.error)
        let web = try XCTUnwrap(model.webView)
        window?.frame.size = CGSize(width: 720, height: 390)
        try await Task.sleep(for: .milliseconds(200))
        var rows: [[String: Any]] = []
        for mode in ["ignored", "reverted", "superseded", "stopped", "followOff", "unframed", "blocked"] {
            let result = try await web.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
                window.Leaf.clearSpokenRange();await view.goTo(0);await r.scrollToAnchor(0);await sleep(80);
                const packet=await window.Leaf.readAloudChunk({locator:'section:0'}),c=r.getContents()[0],frame=c.doc.defaultView.frameElement,container=frame.getRootNode().getElementById('container');
                const bottomClearance=Math.min(194,Math.max(0,innerHeight-100)),before=container.scrollTop,calls=[];
                const requestFrame=window.requestAnimationFrame,cancelFrame=window.cancelAnimationFrame;
                let framesRequested=0,framesCancelled=0;const suspendedFrames=new Map();
                if(mode==='unframed') {
                    window.requestAnimationFrame=callback=>{
                        framesRequested++;const id=requestFrame.call(window,()=>{});suspendedFrames.set(id,callback);return id;
                    };
                    window.cancelAnimationFrame=id=>{framesCancelled++;suspendedFrames.delete(id);cancelFrame.call(window,id);};
                }
                const original=r.goTo.bind(r);
                r.goTo=async target=>{
                    const bounds=[...target.anchor(c.doc).getClientRects()].find(rect=>rect.width>0&&rect.height>0);
                    calls.push(bounds.top);
                    if(mode==='blocked'||(!['reverted','unframed'].includes(mode)&&calls.length===1))return;
                    await original(target);
                    if(mode==='reverted'&&calls.length===1)requestAnimationFrame(()=>{container.scrollTop=before;});
                };
                const config={passage:packet,locator:packet.locator,location:650,length:1,follow:true,bottomClearance};
                try {
                    const pending=window.Leaf.setSpokenRange(config);
                    for(let i=0;!calls.length&&i<100;i++)await sleep(1);
                    if(mode==='superseded')await Promise.all([pending,window.Leaf.setSpokenRange({...config,location:300})]);
                    else {
                        if(mode==='stopped')window.Leaf.clearSpokenRange();
                        if(mode==='followOff')await window.Leaf.setSpokenRange({...config,location:12,follow:false});
                        await pending;
                    }
                    await sleep(20);
                    const location=mode==='superseded'?300:650,segment=packet.segments.find(s=>location>=s.offset&&location<s.offset+s.length),target=view.resolveCFI(segment.locator),range=target.anchor(c.doc),node=range.startContainer,offset=range.startOffset+location-segment.offset;
                    range.setStart(node,offset);range.setEnd(node,offset+1);
                    const rect=[...range.getClientRects()].find(rect=>rect.width>0&&rect.height>0),top=rect.top+frame.getBoundingClientRect().top,bottom=rect.bottom+frame.getBoundingClientRect().top;
                    return {mode,calls,top,bottom,framesRequested,framesCancelled,visible:top>=-1&&bottom<=innerHeight-bottomClearance+1,stayed:Math.abs(container.scrollTop-before)<1,
                        staleRetried:calls.slice(1).includes(calls[0]),painted:!!c.overlayer.element.querySelector('[data-leaf-spoken-line]')};
                } finally {
                    r.goTo=original;window.requestAnimationFrame=requestFrame;window.cancelAnimationFrame=cancelFrame;
                    for(const callback of suspendedFrames.values())requestFrame.call(window,callback);
                }
                """, arguments: ["mode": mode], in: nil, contentWorld: .page)
            let row = try XCTUnwrap(result as? [String: Any]); rows.append(row)
            let calls = try XCTUnwrap(row["calls"] as? [Double])
            if mode == "blocked" { XCTAssertEqual(calls.count, 3); XCTAssertEqual(row["visible"] as? Bool, false) }
            else if mode == "unframed" {
                XCTAssertEqual(calls.count, 1); XCTAssertEqual(row["visible"] as? Bool, true)
                XCTAssertGreaterThanOrEqual(row["framesRequested"] as? Int ?? 0, 1)
                XCTAssertGreaterThanOrEqual(row["framesCancelled"] as? Int ?? 0, 1)
            } else if mode == "stopped" || mode == "followOff" {
                XCTAssertEqual(calls.count, 1); XCTAssertEqual(row["stayed"] as? Bool, true)
                if mode == "stopped" { XCTAssertEqual(row["painted"] as? Bool, false) }
            } else {
                XCTAssertEqual(row["visible"] as? Bool, true, "\(row)")
                XCTAssertEqual(row["painted"] as? Bool, true)
                XCTAssertGreaterThanOrEqual(calls.count, 2); XCTAssertLessThanOrEqual(calls.count, 3)
                if mode == "superseded" { XCTAssertEqual(row["staleRetried"] as? Bool, false) }
                let image: UIImage? = await withCheckedContinuation { continuation in web.takeSnapshot(with: nil) { image, error in XCTAssertNil(error); continuation.resume(returning: image) } }
                let shot = XCTAttachment(image: try XCTUnwrap(image)); shot.name = "Scroll speech recovery \(mode)"; shot.lifetime = .keepAlways; add(shot)
            }
        }
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: rows), uniformTypeIdentifier: "public.json")
        attachment.name = "Bounded Scroll speech recovery and cancellation"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertNil(model.error)
    }

    func testScrollSpeechFollowRepeatedMovesKeepTheRequestedLineVisible() async throws {
        let (book, url) = try prepare("SpokenLines.html", format: .html, fixtures: true)
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, readerPreferences: prefs)
        try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
        XCTAssertNil(model.error)
        let web = try XCTUnwrap(model.webView)
        window?.frame.size = CGSize(width: 720, height: 390)
        try await Task.sleep(for: .milliseconds(200))
        let result = try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
            const packet=await window.Leaf.readAloudChunk({locator:'section:0'}),rows=[],events=[];
            let step;
            const snapshot=()=>{
                const c=r.getContents()[0],frame=c.doc.defaultView.frameElement,container=frame.getRootNode().getElementById('container');
                return {step,start:r.start,top:container.scrollTop,max:container.scrollHeight-container.clientHeight,frame:frame.getBoundingClientRect().top,endSpace:container.style.getPropertyValue('--leaf-book-end-space')};
            };
            const original=r.goTo.bind(r);
            r.goTo=async target=>{events.push({event:'navigation-start',...snapshot()});await original(target);events.push({event:'navigation-end',...snapshot()});};
            const relocated=()=>events.push({event:'relocate',...snapshot()});r.addEventListener('relocate',relocated);
            try {
                for(let round=0;round<24;round++) {
                    const size=[12,13,14,13][round%4];
                    window.Leaf.applyPreferences({...settings,fontSize:size,font:'Palatino'});await sleep(100);
                    for(const requestedClearance of [110,280])for(const location of [3,300,650,12]) {
                        step=`${round}:${requestedClearance}:${location}`;
                        const bottomClearance=Math.min(requestedClearance,Math.max(0,innerHeight-100));
                        const start=events.length;
                        await window.Leaf.setSpokenRange({passage:packet,locator:packet.locator,location,length:1,follow:true,bottomClearance});
                        const immediate=snapshot();await sleep(20);
                        const segment=packet.segments.find(s=>location>=s.offset&&location<s.offset+s.length),target=view.resolveCFI(segment.locator),c=r.getContents().find(c=>c.index===target.index),range=target.anchor(c.doc),node=range.startContainer,offset=range.startOffset+location-segment.offset;
                        range.setStart(node,offset);range.setEnd(node,offset+1);
                        const rect=[...range.getClientRects()].find(rect=>rect.width>0&&rect.height>0),frame=c.doc.defaultView.frameElement.getBoundingClientRect();
                        const top=rect.top+frame.top,bottom=rect.bottom+frame.top,visible=top>=-1&&bottom<=innerHeight-bottomClearance+1;
                        rows.push({step,size,location,bottomClearance,viewport:[innerWidth,innerHeight],top,bottom,visible,immediate,after:snapshot(),events:events.slice(start)});
                    }
                }
                return {rows,events};
            } finally {r.goTo=original;r.removeEventListener('relocate',relocated);}
            """, arguments: ["settings": prefs.payload], in: nil, contentWorld: .page)
        let data = try XCTUnwrap(result as? [String: Any])
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: data), uniformTypeIdentifier: "public.json")
        attachment.name = "Repeated Scroll speech navigation and geometry"; attachment.lifetime = .keepAlways; add(attachment)
        let rows = try XCTUnwrap(data["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 192)
        for row in rows { XCTAssertEqual(row["visible"] as? Bool, true, "\(row)") }
        XCTAssertNil(model.error)
    }

    func testSpokenPositionFollowsInsideLongChineseParagraphInBothFlows() async throws {
        let (book, url) = try prepare("SpokenLines.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "窗外")
            let rows = try await model.webView?.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'),content=view.renderer.getContents()[0],doc=content.doc,p=doc.querySelector('p');
                const whole=doc.createRange();whole.selectNodeContents(p);
                const packet=await window.Leaf.readAloudChunk({locator:view.getCFI(0,whole)}),rows=[];
                for(const [location,length] of [[3,1],[300,180],[650,60],[12,1]]){
                    // Simulate a cached semantic snapshot spanning the paragraph.
                    // Navigation must use physical line visibility, even if layout
                    // has changed since this snapshot was recorded.
                    view.lastLocation.range=whole.cloneRange();
                    await window.Leaf.setSpokenRange({passage:packet,locator:packet.locator,location,length,follow:true});
                    await new Promise(r=>setTimeout(r,80));
                    const segment=packet.segments.find(s=>location>=s.offset&&location<s.offset+s.length),word=view.resolveCFI(segment.locator).anchor(doc);
                    word.setStart(word.startContainer,word.startOffset+location-segment.offset);word.setEnd(word.startContainer,word.startOffset+1);
                    const rect=[...word.getClientRects()].find(r=>r.width>0&&r.height>0),frame=doc.defaultView.frameElement.getBoundingClientRect();
                    const x=frame.left+rect.left,y=frame.top+rect.top;
                    rows.push({location,x,y,width:rect.width,height:rect.height,viewport:[innerWidth,innerHeight],
                        visible:x>=-1&&y>=-1&&x+rect.width<=innerWidth+1&&y+rect.height<=innerHeight+1,
                        locator:view.lastLocation.cfi,paint:[...content.overlayer.element.querySelectorAll('[data-leaf-spoken-word] rect')].map(r=>['x','y','width','height'].map(k=>Number(r.getAttribute(k))))});
                }
                return rows;
                """, arguments: [:], in: nil, contentWorld: .page) as? [[String: Any]]
            let value = try XCTUnwrap(rows)
            let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: value), uniformTypeIdentifier: "public.json")
            attachment.name = "Long Chinese speech follow scrolling=\(scrolling)"; attachment.lifetime = .keepAlways; add(attachment)
            for row in value {
                XCTAssertEqual(row["visible"] as? Bool, true, "scrolling=\(scrolling) \(row)")
                let paint = row["paint"] as? [[Double]] ?? []
                XCTAssertEqual(paint.count, 1)
                XCTAssertGreaterThan(paint.first?[2] ?? 0, (row["width"] as? Double ?? 0) * 3, "Highlight the rendered line, not a character")
            }
            XCTAssertNil(model.error)
        }
    }
    func testSpokenRangeMapsTrimmedInlineRubyBreaksAndLeavesSavedHighlightsInteractiveInBothFlows() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "窗外")
            let result = try await model.webView?.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'),content=view.renderer.getContents()[0],doc=content.doc,p=doc.querySelector('p');
                p.innerHTML='  Before <em>in</em>line<br><ruby>中<rt>zhong</rt></ruby>文 😀 after.  ';
                const whole=doc.createRange();whole.selectNodeContents(p);
                const packet=await window.Leaf.readAloudChunk({locator:view.getCFI(0,whole)});
                const html=doc.body.innerHTML, before=view.lastLocation.cfi;
                await window.Leaf.setAnnotations({items:[{id:'saved',value:packet.locator,color:'#FFD85C'}]});
                const selected=doc.getSelection();selected.removeAllRanges();selected.addRange(whole);
                const originalSelection=selected.toString();
                const mapped=packet.segments.every(s=>view.resolveCFI(s.locator).anchor(doc).toString()===packet.text.slice(s.offset,s.offset+s.length));
                await window.Leaf.setSpokenRange({passage:packet,locator:packet.locator,location:7,length:6,follow:false});
                const group=content.overlayer.element.querySelector('[data-leaf-spoken-word]');
                const rectangles=[...group.querySelectorAll('rect')],r=rectangles[0];
                const hit=content.overlayer.hitTest({x:Number(r.getAttribute('x'))+1,y:Number(r.getAttribute('y'))+1})[0];
                const spoken=group.getAttribute('data-leaf-spoken-text');
                await window.Leaf.setSpokenRange({locator:packet.locator,location:packet.text.indexOf('😀'),length:2,follow:false});
                const emoji=content.overlayer.element.querySelector('[data-leaf-spoken-word]').getAttribute('data-leaf-spoken-text');
                window.Leaf.clearSpokenRange();
                return {text:packet.text,mapped,spoken,emoji,rectangles:rectangles.length,hit,
                    saved:packet.locator,html:html===doc.body.innerHTML,selection:originalSelection===selected.toString(),
                    samePlace:before===view.lastLocation.cfi,cleared:!content.overlayer.element.querySelector('[data-leaf-spoken-word]'),
                    savedStillPresent:!!content.overlayer.element.querySelector('[data-leaf-highlight="saved"]')};
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            let value = try XCTUnwrap(result)
            XCTAssertEqual(value["text"] as? String, "Before inline\n中文 😀 after.")
            XCTAssertEqual(value["spoken"] as? String, "inline"); XCTAssertEqual(value["emoji"] as? String, "😀")
            XCTAssertEqual(value["hit"] as? String, value["saved"] as? String)
            for key in ["mapped", "html", "selection", "samePlace", "cleared", "savedStillPresent"] { XCTAssertEqual(value[key] as? Bool, true, "\(key): \(value)") }
            XCTAssertGreaterThan(value["rectangles"] as? Int ?? 0, 0)
        }
    }
    func testActualChineseSpeechRestoresAnOffscreenOffsetAndKeepsItsWholeLineVisible() async throws {
        let (book, url) = try prepare("SpokenLines.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "窗外")
            let web = try XCTUnwrap(model.webView)
            let loaded = try await model.readAloudPassage(at: "section:0")
            let passage = try XCTUnwrap(loaded)
            let name = "RealChineseLine.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: name)!
            // Exercise real system callbacks independently of production's
            // installed Enhanced/Premium policy (covered by quality tests).
            let session = ReadAloudSession(defaults: defaults, speaker: SystemReadAloudSpeaker())
            defer { session.stop(); defaults.removePersistentDomain(forName: name) }
            session.followsText = true; session.speed = 4
            session.source = { [weak model] locator, stop in try await model?.readAloudPassage(at: locator, stop: stop) }
            session.highlight = { [weak model] passage, range, follow in model?.highlightReadAloud(passage, range: range, follow: follow) }
            session.start(at: passage.locator, offset: 650)
            try await waitUntil({ !session.spokenText.isEmpty || session.error != nil }, timeout: 20)
            XCTAssertNil(session.error); XCTAssertFalse(session.spokenText.isEmpty)
            session.pause()
            let offset = try XCTUnwrap(session.bookmark?.offset)
            XCTAssertGreaterThanOrEqual(offset, 650)
            try await Task.sleep(for: .milliseconds(150))
            let value = try await web.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'),content=view.renderer.getContents()[0],doc=content.doc;
                const segment=packet.segments.find(s=>offset>=s.offset&&offset<s.offset+s.length),word=view.resolveCFI(segment.locator).anchor(doc);
                word.setStart(word.startContainer,word.startOffset+offset-segment.offset);word.setEnd(word.startContainer,word.startOffset+1);
                const seed=word.getBoundingClientRect(),frame=doc.defaultView.frameElement.getBoundingClientRect();
                const rect=content.overlayer.element.querySelector('[data-leaf-spoken-line] rect');
                return {x:seed.left+frame.left,y:seed.top+frame.top,visible:seed.left+frame.left>=-1&&seed.right+frame.left<=innerWidth+1&&seed.top+frame.top>=-1&&seed.bottom+frame.top<=innerHeight+1,
                    width:Number(rect?.getAttribute('width')),wordWidth:seed.width,spoken:content.overlayer.element.querySelector('[data-leaf-spoken-line]')?.getAttribute('data-leaf-spoken-text')};
                """, arguments: ["packet": try JSONSerialization.jsonObject(with: JSONEncoder().encode(passage)), "offset": offset], in: nil, contentWorld: .page) as? [String: Any]
            XCTAssertEqual(value?["visible"] as? Bool, true, "\(value ?? [:])")
            XCTAssertGreaterThan(value?["width"] as? Double ?? 0, (value?["wordWidth"] as? Double ?? 0) * 3)
            let image: UIImage? = await withCheckedContinuation { continuation in web.takeSnapshot(with: nil) { image, error in XCTAssertNil(error); continuation.resume(returning: image) } }
            let screenshot = XCTAttachment(image: try XCTUnwrap(image)); screenshot.name = "Actual Chinese speech full line scrolling=\(scrolling) offset=\(offset)"; screenshot.lifetime = .keepAlways; add(screenshot)
        }
    }
    /// Regression for the installed-build symptom (highlight stuck on a paragraph's
    /// first line until the next paragraph): with a voice that reports no word
    /// ranges, real speech must still paint several different lines inside one
    /// paragraph, through the session, the bridge and the painter, in both flows.
    func testSpeechWithoutWordRangesPaintsSeveralLinesWithinOneParagraphInBothFlows() async throws {
        let (book, url) = try prepare("SpokenLines.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "窗外")
            let web = try XCTUnwrap(model.webView)
            let loaded = try await model.readAloudPassage(at: "section:0")
            let passage = try XCTUnwrap(loaded)
            let starts = ReadAloudSentenceSplitter.split(passage.text).map(\.range.location)
            XCTAssertGreaterThan(starts.count, 5, "The fixture paragraph has several sentences")
            _ = try await web.evaluateJavaScript("""
                window.__paints=[];const original=window.Leaf.setSpokenRange;
                window.Leaf.setSpokenRange=async args=>{
                    try{await original(args);
                        const rect=document.querySelector('foliate-view').renderer.getContents()[0].overlayer.element.querySelector('[data-leaf-spoken-line] rect');
                        window.__paints.push({location:args.location,length:args.length,y:rect?Number(rect.getAttribute('y')):null});
                    }catch(e){window.__paints.push({location:args.location,error:String(e)});throw e;}
                };
                typeof window.Leaf.setSpokenRange;
                """)
            let speaker = SystemReadAloudSpeaker(); speaker.reportsWordRanges = false
            let name = "LinesWithoutWords.\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
            let session = ReadAloudSession(defaults: defaults, speaker: speaker)
            defer { session.stop(); defaults.removePersistentDomain(forName: name) }
            session.followsText = true; session.speed = 4
            session.source = { [weak model] locator, stop in try await model?.readAloudPassage(at: locator, stop: stop) }
            session.highlight = { [weak model] value, range, follow in model?.highlightReadAloud(value, range: range, follow: follow) }
            session.start(at: passage.locator)
            let deadline = Date().addingTimeInterval(60)
            var painted = 0
            while Date() < deadline, painted < 7, session.state != .failed, session.passage == nil || session.passage?.locator == passage.locator {
                try await Task.sleep(for: .milliseconds(200))
                painted = try await web.evaluateJavaScript("window.__paints.length") as? Int ?? 0
            }
            session.pause()
            XCTAssertNil(session.error); XCTAssertEqual(session.passage?.locator, passage.locator)
            try await Task.sleep(for: .milliseconds(300))
            let paints = try await web.evaluateJavaScript("window.__paints") as? [[String: Any]] ?? []
            let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: paints, options: .prettyPrinted), uniformTypeIdentifier: "public.json")
            attachment.name = "Spoken-line paints without word ranges scrolling=\(scrolling)"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertTrue(paints.allSatisfy { $0["error"] == nil }, "Bridge failures: \(paints.filter { $0["error"] != nil })")
            let locations = paints.compactMap { $0["location"] as? Int }
            XCTAssertTrue(Set(locations).isSubset(of: Set(starts)), "Every paint sits on a sentence start: \(locations) vs \(starts)")
            XCTAssertGreaterThanOrEqual(Set(locations).count, 6, "Speech advanced through the paragraph's sentences: \(locations)")
            let lines = Set(paints.compactMap { $0["y"] as? Double })
            XCTAssertGreaterThanOrEqual(lines.count, 3, "Several different lines were painted inside the paragraph: \(paints)")
            let image: UIImage? = await withCheckedContinuation { continuation in web.takeSnapshot(with: nil) { image, _ in continuation.resume(returning: image) } }
            if let image { let shot = XCTAttachment(image: image); shot.name = "Mid-paragraph highlight without word ranges scrolling=\(scrolling)"; shot.lifetime = .keepAlways; add(shot) }
        }
    }
    func testSpokenLinesReflowAtEverySizeInBothViewportOrientationsAndFlows() async throws {
        let (book, url) = try prepare("SpokenLines.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        let web = try XCTUnwrap(model.webView)
        let loaded = try await model.readAloudPassage(at: "section:0")
        let packet = try JSONSerialization.jsonObject(with: JSONEncoder().encode(try XCTUnwrap(loaded)))
        var rows: [[String: Any]] = []
        for viewport in [CGSize(width: 390, height: 720), CGSize(width: 720, height: 390)] {
            window?.frame.size = viewport
            try await Task.sleep(for: .milliseconds(250))
            for scrolling in [false, true] {
                for (variant, font) in ["Georgia", "Palatino", "System"].enumerated() {
                    for size in 12...32 {
                        var prefs = preferences
                        prefs.scrolling = scrolling; prefs.font = font; prefs.fontSize = Double(size)
                        prefs.horizontalMargin = [12, 20, 36][variant]; prefs.verticalMargin = [4, 12, 24][variant]
                        prefs.lineHeight = [1.2, 1.65, 2.1][variant]; prefs.theme = [.day, .paper, .night][variant]
                        let result = try await web.callAsyncJavaScript("""
                            const sleep=ms=>new Promise(r=>setTimeout(r,ms)),view=document.querySelector('foliate-view');
                            window.Leaf.applyPreferences(settings);await sleep(100);
                            await window.Leaf.setSpokenRange({passage:packet,locator:packet.locator,location:650,length:1,follow:true});await sleep(50);
                            const content=view.renderer.getContents()[0],doc=content.doc,segment=packet.segments.find(s=>650>=s.offset&&650<s.offset+s.length);
                            const range=view.resolveCFI(segment.locator).anchor(doc),node=range.startContainer;
                            range.setStart(node,range.startOffset+650-segment.offset);range.setEnd(node,range.startOffset+1);
                            // WebKit can include a zero-width caret on the previous
                            // line/column. Its bounding union is not the glyph box.
                            const glyphRects=[...range.getClientRects()],word=glyphRects.find(r=>r.width>0&&r.height>0),frame=doc.defaultView.frameElement.getBoundingClientRect(),whole=doc.createRange();whole.selectNodeContents(node);
                            const expected=[...whole.getClientRects()].find(r=>Math.abs(r.top-word.top)<1&&r.left<=word.left&&r.right>=word.right);
                            const actual=[...content.overlayer.element.querySelectorAll('[data-leaf-spoken-line] rect')];
                            return {font:settings.font,size:settings.fontSize,scrolling:settings.scrolling,theme:settings.background,viewport:[innerWidth,innerHeight],
                                visible:word.left+frame.left>=-1&&word.right+frame.left<=innerWidth+1&&word.top+frame.top>=-1&&word.bottom+frame.top<=innerHeight+1,
                                exactLine:!!expected&&actual.length===1&&['x','y','width','height'].every((key,i)=>Math.abs(Number(actual[0].getAttribute(key))-expected[['left','top','width','height'][i]])<.8),
                                unchanged:view.resolveCFI(packet.locator).anchor(doc).toString()===packet.text,
                                caret:glyphRects.some(r=>!r.width||!r.height),glyphRects:glyphRects.map(r=>[r.left,r.top,r.width,r.height]),
                                expectedLine:expected&&[expected.left,expected.top,expected.width,expected.height],
                                word:[word.left,word.top,word.width,word.height],paint:actual.map(r=>['x','y','width','height'].map(k=>Number(r.getAttribute(k))))};
                            """, arguments: ["settings": prefs.payload, "packet": packet], in: nil, contentWorld: .page) as? [String: Any]
                        let row = try XCTUnwrap(result); rows.append(row)
                        for key in ["visible", "exactLine", "unchanged"] { XCTAssertEqual(row[key] as? Bool, true, "\(key): \(row)") }
                        let dimensions = row["viewport"] as? [Double] ?? []
                        XCTAssertEqual((dimensions.first ?? 0) > (dimensions.last ?? 0), viewport.width > viewport.height)
                        if [12, 22, 32].contains(size) || (size == 23 && viewport.width > viewport.height && !scrolling && variant == 2) {
                            let image: UIImage? = await withCheckedContinuation { continuation in web.takeSnapshot(with: nil) { image, error in XCTAssertNil(error); continuation.resume(returning: image) } }
                            let screenshot = XCTAttachment(image: try XCTUnwrap(image)); screenshot.name = "Spoken line \(Int(viewport.width))x\(Int(viewport.height)) scroll=\(scrolling) \(font) \(size)pt \(prefs.theme)"; screenshot.lifetime = .keepAlways; add(screenshot)
                        }
                    }
                }
            }
        }
        XCTAssertEqual(rows.count, 252); XCTAssertNil(model.error)
        let carets = rows.filter { $0["caret"] as? Bool == true }.count
        let coverage = XCTAttachment(string: "rows with a zero-width WebKit caret rectangle: \(carets) of \(rows.count)")
        coverage.name = "Spoken line caret coverage"; coverage.lifetime = .keepAlways; add(coverage)
        // iOS 26.5 WebKit added a zero-width caret rectangle at some wraps; 27.2 does not,
        // so this coverage check is a known gap there. Each row above still requires
        // the exact painted line, visibility and unchanged book text.
        XCTExpectFailure("WebKit on this runtime may not produce caret rectangles at wraps", options: .nonStrict()) {
            XCTAssertTrue(carets > 0, "Exercise actual WebKit caret rectangles at wrapping boundaries")
        }
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: rows), uniformTypeIdentifier: "public.json")
        attachment.name = "Spoken line 252 viewport-flow-font-size-theme measurements"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testSpokenRangeOnlyLoadsColdChaptersWhenFollowingAndLatestRangeWins() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let value = try await model.webView?.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'),first=await window.Leaf.readAloudChunk({locator:'section:2'}),last=await window.Leaf.readAloudChunk({locator:'section:3'});
                const before=view.lastLocation.cfi,loaded=view.renderer.getContents().map(x=>x.index).join(',');
                await window.Leaf.setSpokenRange({passage:last,locator:last.locator,location:3,length:4,follow:false});
                const unchanged=before===view.lastLocation.cfi&&loaded===view.renderer.getContents().map(x=>x.index).join(',');
                const older=window.Leaf.setSpokenRange({passage:first,locator:first.locator,location:3,length:4,follow:true});
                const latest=window.Leaf.setSpokenRange({passage:last,locator:last.locator,location:3,length:4,follow:true});
                await Promise.all([older,latest]);
                const active=view.renderer.getContents().find(x=>x.index===3),group=active?.overlayer.element.querySelector('[data-leaf-spoken-word]');
                const packetText=group?.getAttribute('data-leaf-spoken-text');
                window.Leaf.clearReadAloud();
                return {unchanged,active:!!active,text:packetText,expected:last.text.slice(3,7),
                    cleared:view.renderer.getContents().every(x=>!x.overlayer?.element.querySelector('[data-leaf-spoken-word]'))};
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            XCTAssertEqual(value?["unchanged"] as? Bool, true)
            XCTAssertEqual(value?["active"] as? Bool, true)
            XCTAssertEqual(value?["text"] as? String, value?["expected"] as? String)
            XCTAssertEqual(value?["cleared"] as? Bool, true)
        }
    }
    func testPDFSpeechHighlightDoesNotReplaceUserSelectionOrSavedAnnotations() async throws {
        let (book, url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
        self.model = model
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        model.configurePDF(view, url: url)
        let page = try XCTUnwrap(view.document?.page(at: 1)), text = try XCTUnwrap(page.string) as NSString
        let town = text.range(of: "town"), before = text.range(of: "Before")
        view.currentSelection = page.selection(for: before)
        let selected = view.currentSelection?.string, annotations = page.annotations.count
        let original = try Data(contentsOf: url)
        let passage = ReadAloudPassage(text: text as String, locator: "pdf:1:0", nextLocator: "pdf:2:0", language: "en", label: "Page 2")
        model.highlightReadAloud(passage, range: town, follow: false)
        let line = try XCTUnwrap(view.highlightedSelections?.first?.string)
        XCTAssertTrue(line.contains("town")); XCTAssertGreaterThan(line.count, 4)
        model.highlightReadAloud(passage, range: NSRange(location: town.location, length: min(200, text.length - town.location)), follow: false)
        XCTAssertEqual(view.highlightedSelections?.first?.string, line, "A sentence callback spanning lines must still highlight only its leading line")
        XCTAssertEqual(view.currentSelection?.string, selected)
        XCTAssertEqual(page.annotations.count, annotations)
        model.highlightReadAloud(nil, range: NSRange(location: 0, length: 0), follow: false)
        XCTAssertNil(view.highlightedSelections); XCTAssertEqual(view.currentSelection?.string, selected)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
    func testReadAloudStartsAtExactSelectionInBothFlowsAndKeepsChatAndBookmarks() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let web = try XCTUnwrap(model.webView)
            model.toggleBookmark(); let bookmarks = model.book?.bookmarks
            let value = try await web.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'), doc=view.renderer.getContents()[0].doc;
                const p=[...doc.querySelectorAll('p')].find(p=>p.textContent.includes('Attention'));
                const node=p.firstChild, start=node.data.indexOf('way');
                const range=doc.createRange(); range.setStart(node,start);range.setEnd(node,start+3);
                const selection=doc.getSelection(); selection.removeAllRanges();selection.addRange(range);
                const snapshot=window.Leaf.chatContext(), before=view.lastLocation.cfi;
                const chunk=await window.Leaf.readAloudChunk({locator:snapshot.locator});
                const target=view.resolveCFI(chunk.locator), text=target.anchor(doc).toString();
                return {chunk,rangeText:text,before,after:view.lastLocation.cfi,selection:window.Leaf.chatContext().text};
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            let result = try XCTUnwrap(value), chunk = try XCTUnwrap(result["chunk"] as? [String: Any])
            XCTAssertTrue((chunk["text"] as? String)?.hasPrefix("way of arriving") == true, "\(result)")
            XCTAssertEqual((result["rangeText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), chunk["text"] as? String)
            XCTAssertEqual(result["before"] as? String, result["after"] as? String)
            XCTAssertEqual(result["selection"] as? String, "way")
            XCTAssertEqual(model.book?.bookmarks, bookmarks)
            let parsed = try await model.readAloudPassage(at: chunk["locator"] as? String)
            XCTAssertEqual(parsed?.text, chunk["text"] as? String)
            _ = try await model.webView?.evaluateJavaScript("window.Leaf.close()")
        }
    }
    func testReadAloudTraversesEveryChapterLazilyWithoutMovingReadingViewport() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let result = try await model.webView?.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view');
                const before=view.lastLocation.cfi, visited=new Set(), cursors=new Set(), parsed=[];
                for(const [index,section] of view.book.sections.entries()) {
                    const create=section.createDocument;
                    if(create)section.createDocument=()=>{parsed[index]=(parsed[index]??0)+1;return create();};
                }
                let locator='section:0', count=0, longest=0, maxDocuments=0, ended=false, lastIndex=-1, lastOffset=-1;
                for (;count<1000;++count) {
                    const chunk=await window.Leaf.readAloudChunk({locator});
                    if (!chunk) {ended=true;break;}
                    if(cursors.has(chunk.locator)) throw new Error('Repeated listening cursor');
                    // Each passage places itself in its chapter's readable text for the Lock Screen's time bar.
                    if(!(chunk.chapterLength>0)||!(chunk.chapterOffset>=0)||chunk.chapterOffset+chunk.text.length>chunk.chapterLength+40)
                        throw new Error('Chapter extent off: '+JSON.stringify([chunk.index,chunk.chapterOffset,chunk.text.length,chunk.chapterLength]));
                    if(chunk.index===lastIndex){ if(chunk.chapterOffset<=lastOffset) throw new Error('Chapter offset did not advance in section '+chunk.index); }
                    else if(chunk.chapterOffset!==0) throw new Error('Section '+chunk.index+' starts at offset '+chunk.chapterOffset);
                    lastIndex=chunk.index; lastOffset=chunk.chapterOffset;
                    cursors.add(chunk.locator);visited.add(chunk.index);longest=Math.max(longest,chunk.text.length);
                    maxDocuments=Math.max(maxDocuments,view.renderer.getContents().length);
                    locator=chunk.nextLocator;
                }
                return {ended,count,longest,maxDocuments,parsed:Array.from({length:view.book.sections.length},(_,i)=>parsed[i]??0),visited:[...visited],sections:view.book.sections.length,
                    before,after:view.lastLocation.cfi};
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            let value = try XCTUnwrap(result)
            XCTAssertEqual(value["ended"] as? Bool, true); XCTAssertGreaterThan(value["count"] as? Int ?? 0, 4)
            XCTAssertEqual(value["visited"] as? [Int], [0, 1, 2, 3], "\(value)")
            XCTAssertLessThanOrEqual(value["longest"] as? Int ?? 9999, 800)
            XCTAssertLessThanOrEqual(value["maxDocuments"] as? Int ?? 99, scrolling ? 3 : 1)
            XCTAssertEqual(value["before"] as? String, value["after"] as? String)
            XCTAssertTrue((value["parsed"] as? [Int] ?? []).allSatisfy { $0 <= 1 }, "A chapter must not be reparsed for each spoken paragraph: \(value)")
            let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: value), uniformTypeIdentifier: "public.json")
            attachment.name = "Read aloud lazy traversal scrolling=\(scrolling)"; attachment.lifetime = .keepAlways; add(attachment)
        }
    }
    func testListeningMarksKeepExactSentencesAcrossUtterancesAndChapters() async throws {
        let (book, url) = try prepare("ListeningMarks.epub", format: .epub, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, locator: "section:0", readerPreferences: prefs)
            try await assertOpened(model, contains: "The lantern stayed lit")
            let web = try XCTUnwrap(model.webView)
            let original = model.locator
            let expected = try await web.callAsyncJavaScript("""
                const view = document.querySelector('foliate-view');
                const harbor = view.renderer.getContents().find(c => c.index === 0).doc;
                const station = await view.book.sections[1].createDocument();
                return [harbor.querySelector('#first').textContent, harbor.querySelector('#long').textContent,
                        station.querySelector('#station').textContent];
                """, arguments: [:], in: nil, contentWorld: .page) as? [String]
            let quotes = try XCTUnwrap(expected)
            let speaker = RecordingSpeaker()
            let name = "ListeningMarkTests.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let session = ReadAloudSession(defaults: defaults, speaker: speaker, nowPlaying: RecordingNowPlaying())
            session.source = { try await model.readAloudPassage(at: $0, stop: $1) }
            session.highlight = { model.highlightReadAloud($0, range: $1, follow: $2) }
            session.followsText = false
            session.start(at: "section:0")
            try await waitUntil { session.state == .playing }
            let parts = ReadAloudSentenceSplitter.split(try XCTUnwrap(speaker.spoken.last))
            XCTAssertGreaterThan(parts.count, 1)
            for part in parts {
                speaker.progressed?(NSRange(location: part.range.location, length: 1))
                let position = try XCTUnwrap(session.markPosition)
                let before = model.book?.annotations
                let start = try await model.spokenSentenceStart(position)
                let restarted = try await model.readAloudPassage(at: start)
                XCTAssertTrue(restarted?.text.hasPrefix(String(quotes[0].prefix(30))) == true)
                XCTAssertEqual(model.book?.annotations, before, "A portion preview would only resolve the sentence start")
                try await model.markSpokenSentence(try XCTUnwrap(session.markPosition))
            }
            XCTAssertFalse(speaker.paused)
            XCTAssertEqual(speaker.spoken.count, 1, "Marking does not start another utterance")
            session.pause()
            try await model.markSpokenSentence(try XCTUnwrap(session.markPosition))
            XCTAssertTrue(speaker.paused)
            session.resume()

            for _ in 0..<4 where session.passage?.label != "Station" {
                let previous = session.passage?.locator
                speaker.finished?()
                try await waitUntil { session.state == .playing && session.passage?.locator != previous }
                speaker.progressed?(NSRange(location: 0, length: 1))
                let here = try XCTUnwrap(session.markPosition)
                let start = try await model.spokenSentenceStart(here)
                let restarted = try await model.readAloudPassage(at: start)
                let prefix = here.passage.label == "Station" ? String(quotes[2].prefix(30)) : String(quotes[1].prefix(30))
                XCTAssertTrue(restarted?.text.hasPrefix(prefix) == true, "A later utterance still resolves the whole sentence's start")
                try await model.markSpokenSentence(try XCTUnwrap(session.markPosition))
            }
            XCTAssertEqual(session.passage?.label, "Station")
            XCTAssertGreaterThan(speaker.spoken.count, 3, "The long sentence crosses the bounded audio passage limit")
            let words: (String) -> [Substring] = { $0.split(whereSeparator: \.isWhitespace) }
            XCTAssertEqual(words(speaker.spoken.joined(separator: " ")), words(quotes.joined(separator: " ")))
            let savedBook = try XCTUnwrap(model.book)
            XCTAssertEqual(Set(savedBook.annotations.map(\.text)), Set(quotes))
            XCTAssertEqual(savedBook.annotations.count, 3, "Repeated marks keep one highlight per sentence")
            for mark in savedBook.annotations {
                let mapped = try await web.callAsyncJavaScript("""
                    const view = document.querySelector('foliate-view');
                    const target = view.resolveCFI(locator);
                    return target.anchor(await view.book.sections[target.index].createDocument()).toString();
                    """, arguments: ["locator": mark.locator], in: nil, contentWorld: .page) as? String
                XCTAssertEqual(mapped, mark.text, "The stored CFI spans the spoken sentence")
            }
            XCTAssertEqual(savedBook.annotations.first(where: { $0.text == quotes.last })?.chapter, "Station")
            let found = SavedPassageSearch("missing parcel")?.groups(in: [savedBook]).first?.hits
            XCTAssertEqual(found?.count, 1)
            XCTAssertEqual(Set(AnnotationExportReview(book: savedBook).passages.map(\.text)), Set(quotes))
            XCTAssertEqual(model.locator, original, "Marking with text following off leaves the viewport alone")
            session.stop()
        }
    }

    func testPDFListeningMarkUsesTheSpokenPageRange() async throws {
        let (book, url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: "pdf:0")
        let view = PDFView()
        model.configurePDF(view, url: url)
        let source = try await model.readAloudPassage(at: "pdf:1:0")
        let passage = try XCTUnwrap(source)
        let text = passage.text as NSString
        let punctuation = text.range(of: ".")
        XCTAssertNotEqual(punctuation.location, NSNotFound)
        let offset = max(0, punctuation.location - 2)
        let spoken = ReadAloudSpokenPosition(passage: passage, offset: offset)
        try await model.markSpokenSentence(spoken)
        try await model.markSpokenSentence(spoken)
        let saved = try XCTUnwrap(model.book?.annotations)
        XCTAssertEqual(saved.count, 1)
        let item = try XCTUnwrap(saved.first)
        let range = try XCTUnwrap(item.pdfRanges.first)
        XCTAssertEqual(range.page, 1)
        XCTAssertEqual(item.locator, "pdf:1")
        let page = try XCTUnwrap(view.document?.page(at: range.page)?.string) as NSString
        XCTAssertEqual(item.text, page.substring(with: NSRange(location: range.location, length: range.length)))
        XCTAssertTrue(NSLocationInRange(offset, NSRange(location: range.location, length: range.length)))
        XCTAssertEqual(model.locator, "pdf:0")
    }

    func testPDFPassagesCarryTheirPageExtentForTheLockScreenTimeBar() async throws {
        let (_, url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let document = try XCTUnwrap(PDFDocument(url: url))
        let page = try XCTUnwrap(document.page(at: 1)?.string) as NSString
        let opening = try await PDFReadAloudSource.passage(in: document, at: PDFLocator.position(page: 1, offset: 0))
        let first = try XCTUnwrap(opening)
        XCTAssertEqual(first.label, "Page 2"); XCTAssertEqual(first.chapterOffset, 0); XCTAssertEqual(first.chapterLength, page.length)
        let following = try await PDFReadAloudSource.passage(in: document, at: first.nextLocator)
        let second = try XCTUnwrap(following)
        if second.label == "Page 2" {
            XCTAssertEqual(second.chapterOffset, (first.text as NSString).length, "A later passage of the page continues where the first ended")
            XCTAssertEqual(second.chapterLength, page.length)
        } else {
            XCTAssertEqual(second.chapterOffset, 0, "The next page starts its own extent")
            XCTAssertEqual(second.chapterLength, (document.page(at: 2)?.string as NSString?)?.length)
        }
    }
    func testReadAloudSessionFollowsAcrossRealChapterBoundariesAndRestoresSavedCursor() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let speaker = RecordingSpeaker()
            let bookmarkURL = try XCTUnwrap(root).appendingPathComponent("speech-\(scrolling).json")
            let name = "SpeechEngine.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: name)!
            addTeardownBlock { defaults.removePersistentDomain(forName: name) }
            let session = ReadAloudSession(bookmarkURL: bookmarkURL, defaults: defaults, speaker: speaker)
            session.followsText = true
            session.source = { [weak model] locator, stop in try await model?.readAloudPassage(at: locator, stop: stop) }
            session.reveal = { [weak model] locator in await model?.revealReadAloud(at: locator) }
            let oldChapter = model.chapterTitle
            session.start(at: model.locator)
            try await waitUntil { session.state == .playing }
            var reached = false
            for _ in 0..<80 {
                let prior = session.passage?.locator
                speaker.finished?()
                try await waitUntil { session.passage?.locator != prior || session.state == .finished || session.state == .failed }
                if model.chapterTitle != oldChapter { reached = true; break }
            }
            XCTAssertTrue(reached, "Spoken passages must cross an actual chapter boundary in scrolling=\(scrolling)")
            XCTAssertNil(session.error)
            session.pause()
            let saved = try XCTUnwrap(session.bookmark)
            session.stop()
            let reopened = ReadAloudSession(bookmarkURL: bookmarkURL, defaults: defaults, speaker: RecordingSpeaker())
            reopened.source = session.source; reopened.reveal = session.reveal
            reopened.resumeSaved(); try await waitUntil { reopened.state == .playing }
            XCTAssertEqual(reopened.passage?.locator, saved.locator)
            let encoded = String(decoding: try JSONEncoder().encode(saved.locator), as: UTF8.self)
            // Source restoration is exact even while native reveal finishes asynchronously.
            let restored = try await model.readAloudPassage(at: saved.locator)
            XCTAssertEqual(restored?.text, reopened.passage?.text)
            await model.revealReadAloud(at: saved.locator)
            let visible = try await model.webView?.evaluateJavaScript("window.Leaf.isLocationVisible(\(encoded))") as? Bool
            XCTAssertEqual(visible, true)
            reopened.stop()
        }
    }
    func testReadAloudPreservesInlineWordsChineseAndEmojiAcrossChunkBoundariesAndReflow() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "窗外")
            let web = try XCTUnwrap(model.webView)
            let result = try await web.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'),doc=view.renderer.getContents()[0].doc;
                const p=doc.querySelector('p');p.innerHTML='First <em>inline</em> words. <span hidden>NEVER SPEAK</span>'+ '中😀'.repeat(600);
                let locator=view.getCFI(0,(()=>{const r=doc.createRange();r.selectNodeContents(p);return r;})());
                let combined='',chunks=0,splitSurrogate=false;
                for(;chunks<20;++chunks){const c=await window.Leaf.readAloudChunk({locator});
                    if(!c||c.label==='stop')break;
                    combined+=c.text;locator=c.nextLocator;
                    splitSurrogate ||= /[\\uD800-\\uDBFF]$/.test(c.text)||/^[\\uDC00-\\uDFFF]/.test(c.text);
                    if(combined.endsWith('中😀'.repeat(3))&&combined.length>=1820)break;
                }
                return {combined,chunks,splitSurrogate};
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            let value = try XCTUnwrap(result), text = try XCTUnwrap(value["combined"] as? String)
            XCTAssertTrue(text.hasPrefix("First inline words. "), "\(text.prefix(60))")
            XCTAssertFalse(text.contains("NEVER SPEAK")); XCTAssertEqual(value["splitSurrogate"] as? Bool, false)
            XCTAssertTrue(text.contains(String(repeating: "中😀", count: 600)), "No characters may disappear between chunks")
        }
    }
    func testDetachedSpeechDocumentUsesTheSameSanitizedCFIPositionsAsRenderedText() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "attention")
        let result = try await model.webView?.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'); await view.goTo(2);
            const content=view.renderer.getContents()[0],doc=content.doc,p=doc.querySelector('p');
            const walker=doc.createTreeWalker(p,NodeFilter.SHOW_TEXT);const node=walker.nextNode();
            const range=doc.createRange();range.setStart(node,5);range.setEnd(node,10);
            const locator=view.getCFI(content.index,range),expected=node.data.slice(5);
            await view.goTo(0);window.Leaf.clearReadAloud();
            const section=view.book.sections[content.index],create=section.createDocument;
            section.createDocument=async()=>{const raw=await create();const script=raw.createElement('script');
                script.textContent='DO NOT READ';raw.body.prepend(script);return raw;};
            const chunk=await window.Leaf.readAloudChunk({locator});
            return {expected,text:chunk.text,index:chunk.index,active:view.renderer.getContents()[0].index};
            """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
        let value = try XCTUnwrap(result)
        XCTAssertEqual(value["text"] as? String, (value["expected"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(value["index"] as? Int, 2); XCTAssertEqual(value["active"] as? Int, 0)
    }
    func testRapidSpokenPassageFollowingFinishesAtLatestColdChapter() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "attention")
        let result = try await model.webView?.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view');
            const earlier=await window.Leaf.readAloudChunk({locator:'section:2'});
            const latest=await window.Leaf.readAloudChunk({locator:'section:3'});
            const section=view.book.sections[2],load=section.load;
            section.load=async()=>{await new Promise(r=>setTimeout(r,100));return load();};
            const first=window.Leaf.revealReadAloud({locator:earlier.locator});
            await new Promise(r=>setTimeout(r,10));
            await Promise.all([first,window.Leaf.revealReadAloud({locator:latest.locator})]);
            return {active:view.renderer.getContents()[0].index,visible:window.Leaf.isLocationVisible(latest.locator)};
            """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
        XCTAssertEqual(result?["active"] as? Int, 3); XCTAssertEqual(result?["visible"] as? Bool, true)
    }
    func testReadAloudKeepsHardLineBreaksWithoutChangingInlineWordsOrCFIsInBothFlows() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "窗外")
            let result = try await model.webView?.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'),doc=view.renderer.getContents()[0].doc,p=doc.querySelector('p');
                p.innerHTML='Before<br>after <em>inline</em> text.';
                const range=doc.createRange();range.selectNodeContents(p);
                const locator=view.getCFI(0,range),chunk=await window.Leaf.readAloudChunk({locator});
                const repeated=await window.Leaf.readAloudChunk({locator:chunk.locator});
                return {spoken:chunk.text,repeated:repeated.text,original:p.textContent,
                    rangeText:view.resolveCFI(chunk.locator).anchor(doc).toString()};
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: String]
            XCTAssertEqual(result?["spoken"], "Before\nafter inline text.", "Hard line breaks must not glue neighboring words")
            XCTAssertEqual(result?["repeated"], result?["spoken"])
            XCTAssertEqual(result?["original"], "Beforeafter inline text.")
            XCTAssertEqual(result?["rangeText"], result?["original"], "The original DOM and CFI character offsets must stay intact")
        }
    }

    func testPortionStopExactlyMatchesInlineRubyBreakAndTrimmedTextInBothFlows() async throws {
        let (book, url) = try prepare("SpokenLines.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await waitUntil { model.isReady }
            let web = try XCTUnwrap(model.webView)
            let outcomes = try await web.callAsyncJavaScript("""
                const view = document.querySelector('foliate-view');
                const {doc, index} = view.renderer.getContents()[0];
                const p = doc.querySelector('p');
                p.innerHTML = '   Quiet <em>marked</em><ruby>漢<rt>kan</rt></ruby><br>   二句。再来。';
                const point = (node, offset) => {
                    const range = doc.createRange();
                    range.setStart(node, offset);
                    range.collapse(true);
                    return view.getCFI(index, range);
                };
                const locator = point(p.firstChild, 0);
                const stops = [point(p.querySelector('em').firstChild, 6),
                    point(p.querySelector('ruby').firstChild, 1), point(p.lastChild, 6),
                    point(p.querySelector('rt').firstChild, 3), locator, 'epubcfi(/6/2!/4/999:900)'];
                const rows = [];
                for (const stop of stops) {
                    const packet = await window.Leaf.readAloudChunk({locator, stop});
                    rows.push(packet.stopOffset === null ? 'unmatched' : packet.text.slice(0, packet.stopOffset));
                }
                return { rows, locator };
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            XCTAssertEqual(outcomes?["rows"] as? [String], ["Quiet marked", "Quiet marked漢",
                "Quiet marked漢\n   二句。", "unmatched", "unmatched", "unmatched"])
            let locator = try XCTUnwrap(outcomes?["locator"] as? String)
            let loaded = try await model.readAloudPassage(at: locator)
            let passage = try XCTUnwrap(loaded)
            let at = (passage.text as NSString).range(of: "再来。").location
            let sentence = try await model.spokenSentenceStart(ReadAloudSpokenPosition(passage: passage, offset: at))
            let started = try await model.readAloudPassage(at: sentence)
            XCTAssertEqual(started?.text, "再来。")
        }
    }

    func testPortionStopInSecondPassageOfOneLongSentence() async throws {
        let (book, url) = try prepare("ListeningMarks.epub", format: .epub, fixtures: true)
        let model = try show(book, url: url, locator: "section:0")
        try await assertOpened(model, contains: "The lantern stayed lit")
        let web = try XCTUnwrap(model.webView)
        let result = try await web.callAsyncJavaScript("""
            const view = document.querySelector('foliate-view');
            const doc = view.renderer.getContents().find(c => c.index === 0).doc;
            const p = doc.querySelector('#long');
            const last = p.lastChild;
            const to = doc.createRange();
            to.setStart(last, last.length);
            to.collapse(true);
            const stop = view.getCFI(0, to);
            const start = doc.createRange();
            start.setStart(p.firstChild, 0);
            start.collapse(true);
            const first = await window.Leaf.readAloudChunk({locator: view.getCFI(0, start), stop});
            const second = await window.Leaf.readAloudChunk({locator: first.nextLocator, stop});
            return {first: first.stopOffset, second: second.stopOffset, length: second.text.length,
                lastWords: second.text.slice(0, second.stopOffset).endsWith('and ended when the rain stopped.')};
            """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
        XCTAssertTrue(result?["first"] is NSNull)
        XCTAssertGreaterThan(result?["second"] as? Int ?? 0, 0)
        XCTAssertEqual(result?["second"] as? Int, result?["length"] as? Int)
        XCTAssertEqual(result?["lastWords"] as? Bool, true)
    }

    func testPortionPassagePreparationBeyondTextIndexLimit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: directory)
        let input = directory.appendingPathComponent("Long Chinese TXT.txt")
        let line = "风吹过稻田。" + String(repeating: "山", count: 113) + "\n"
        let text = String(repeating: line, count: 10_000)
        XCTAssertEqual(text.utf16.count, 1_200_000)
        try text.write(to: input, atomically: true, encoding: .utf8)
        let (book, url) = try prepare(file: input, directory: directory, disk: disk)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "风吹过稻田。", timeout: 60)
            let web = try XCTUnwrap(model.webView)
            let locations = try await web.evaluateJavaScript("""
                (() => {
                    const view = document.querySelector('foliate-view');
                    const doc = view.renderer.getContents()[0].doc;
                    const nodes = [...doc.querySelector('p').childNodes].filter(node => node.nodeType === Node.TEXT_NODE);
                    return [450000, 900000].map(offset => {
                        const node = nodes[offset / 120];
                        const range = doc.createRange();
                        range.setStart(node, 0); range.collapse(true);
                        const start = view.getCFI(0, range);
                        range.setStart(node, 6); range.collapse(true);
                        return [start, view.getCFI(0, range)];
                    });
                })()
                """) as? [[String]]
            var durations = [Double]()
            for location in try XCTUnwrap(locations) {
                // Each seek includes the cost of preparing the section from scratch.
                _ = try await web.evaluateJavaScript("window.Leaf.clearReadAloud()")
                let start = ProcessInfo.processInfo.systemUptime
                let passage = try await model.readAloudPassage(at: location[0], stop: location[1])
                durations.append(ProcessInfo.processInfo.systemUptime - start)
                let offset = try XCTUnwrap(passage?.stopOffset)
                XCTAssertEqual(offset, 6)
                XCTAssertEqual((try XCTUnwrap(passage?.text) as NSString).substring(to: offset), "风吹过稻田。")
                XCTAssertGreaterThan(passage?.chapterOffset ?? 0, 400_000)
                let following = try await model.readAloudPassage(at: passage?.nextLocator, stop: location[1])
                XCTAssertGreaterThan(following?.chapterOffset ?? 0, passage?.chapterOffset ?? 0)
                XCTAssertNil(following?.stopOffset)
            }
            let evidence = "flow=\(scrolling ? "Scroll" : "Pages") offsets=450000,900000 seconds=\(durations)"
            let attachment = XCTAttachment(string: evidence)
            attachment.name = "Listen 1.2 million UTF-16 units passage preparation"; attachment.lifetime = .keepAlways; add(attachment)
            print(evidence)
            XCTAssertTrue(durations.allSatisfy { $0 <= 1 }, evidence)
        }
    }
    func testChapterDividerUsesBookLanguageOutsideSelectableAndSpokenTextInBothFlows() async throws {
        for (name, fixture, expected, opening) in [("The Art of Noticing.epub", false, "Next Chapter", "attention"), ("ChapterDividerChinese.epub", true, "下一章", "窗外")] {
            let (book, url) = try prepare(name, format: .epub, fixtures: fixture)
            for scrolling in [false, true] {
                var prefs = preferences; prefs.scrolling = scrolling
                let model = try show(book, url: url, readerPreferences: prefs)
                try await assertOpened(model, contains: opening)
                let web = try XCTUnwrap(model.webView)
                let result = try await web.callAsyncJavaScript("""
                    const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
                    await view.goTo(1);
                    const until=performance.now()+8000;
                    while(scrolling&&r.getContents().length<3){if(performance.now()>until)throw new Error('Neighbors not ready');await sleep(20);}
                    await sleep(100);
                    const current=r.getContents()[0],doc=current.doc,frame=doc.defaultView.frameElement,container=frame.parentElement.parentElement;
                    const dividers=[...container.querySelectorAll('.chapter-divider')];
                    const range=doc.createRange(),node=doc.querySelector('p').firstChild;
                    range.setStart(node,2);range.setEnd(node,12);
                    const cfi=view.getCFI(1,range),selection=doc.getSelection();selection.removeAllRanges();selection.addRange(range);
                    const text=range.toString();
                    const rows=dividers.map(el=>({text:el.textContent,height:el.getBoundingClientRect().height,
                        oneLabel:el.children.length===1,beforeFrame:el.nextElementSibling?.querySelector('iframe')!=null,
                        clear:el.getBoundingClientRect().bottom<=el.nextElementSibling.getBoundingClientRect().top+1}));
                    const first=r.getContents().find(c=>c.index===0)?.doc.defaultView.frameElement.parentElement;
                    const noFirstDivider=!first||!first.previousElementSibling?.matches('.chapter-divider');
                    selection.removeAllRanges();
                    if(scrolling&&dividers[0]){container.scrollTop+=dividers[0].getBoundingClientRect().top-container.getBoundingClientRect().top-container.clientHeight*.45;await sleep(80);}
                    return {rows,noFirstDivider,text,sameCFI:view.resolveCFI(cfi).anchor(doc).toString()===text,
                        untouched:!doc.body.textContent.includes('Next Chapter')&&!doc.body.textContent.includes('下一章'),documents:r.getContents().length};
                    """, arguments: ["scrolling": scrolling], in: nil, contentWorld: .page) as? [String: Any]
                let metrics = try XCTUnwrap(result), rows = try XCTUnwrap(metrics["rows"] as? [[String: Any]])
                XCTAssertEqual(rows.count, scrolling ? 2 : 0)
                for row in rows {
                    XCTAssertEqual(row["text"] as? String, expected)
                    XCTAssertEqual(row["height"] as? Double ?? 0, 52, accuracy: 1)
                    for key in ["oneLabel", "beforeFrame", "clear"] { XCTAssertEqual(row[key] as? Bool, true, "\(row)") }
                }
                for key in ["noFirstDivider", "sameCFI", "untouched"] { XCTAssertEqual(metrics[key] as? Bool, true, "\(metrics)") }
                XCTAssertLessThanOrEqual(metrics["documents"] as? Int ?? 99, scrolling ? 3 : 1)
                let spoken = try await model.readAloudPassage(at: "section:1")
                XCTAssertFalse(try XCTUnwrap(spoken).text.contains(expected))
                let image: UIImage? = await withCheckedContinuation { continuation in web.takeSnapshot(with: nil) { image, error in XCTAssertNil(error); continuation.resume(returning: image) } }
                let shot = XCTAttachment(image: try XCTUnwrap(image)); shot.name = "Book-language divider \(expected) scroll=\(scrolling)"; shot.lifetime = .keepAlways; add(shot)
                model.webView?.stopLoading(); window?.isHidden = true; window = nil
            }
        }
    }

    func testChapterDividerKeepsFullWidthAndCFIsAtEveryFontSizeFlowAndOrientation() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        var base = preferences; base.scrolling = true
        let model = try show(book, url: url, readerPreferences: base)
        try await assertOpened(model, contains: "attention")
        let web = try XCTUnwrap(model.webView)
        _ = try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view');await view.goTo(1);
            const doc=view.renderer.getContents()[0].doc,range=doc.createRange(),node=doc.querySelector('p').firstChild;
            range.setStart(node,2);range.setEnd(node,12);
            window.dividerCFI=view.getCFI(1,range);window.dividerText=range.toString();await view.goTo(window.dividerCFI);
            """, arguments: [:], in: nil, contentWorld: .page)
        var count = 0
        for viewport in [CGSize(width: 390, height: 720), CGSize(width: 720, height: 390)] {
            window?.frame.size = viewport; try await Task.sleep(for: .milliseconds(250))
            for scrolling in [true, false] {
                for (variant, font) in ["Georgia", "Palatino", "System"].enumerated() {
                    for size in 12...32 {
                        var prefs = base; prefs.scrolling = scrolling; prefs.font = font; prefs.fontSize = Double(size)
                        prefs.horizontalMargin = [8, 20, 48][variant]; prefs.theme = [.day, .paper, .night][variant]
                        let metrics = try await web.callAsyncJavaScript("""
                            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
                            window.Leaf.applyPreferences(settings);await Promise.all(r.getContents().map(c=>c.doc.fonts.ready));await sleep(100);
                            const current=r.getContents()[0],doc=current.doc,frame=doc.defaultView.frameElement,container=frame.parentElement.parentElement;
                            const divider=frame.parentElement.previousElementSibling;
                            const present=divider?.matches('.chapter-divider')===true;
                            const widths=[...doc.querySelector('p').getClientRects()].map(rect=>rect.width),width=doc.defaultView.innerWidth;
                            const css=doc.defaultView.getComputedStyle(doc.body),target=r.getContents().find(c=>c.index===1)?.doc;
                            return {present,labels:[...container.querySelectorAll('.chapter-divider')].map(el=>el.textContent),
                                clear:!present||divider.getBoundingClientRect().bottom<=frame.parentElement.getBoundingClientRect().top+1,
                                height:present?divider.getBoundingClientRect().height:0,widths,viewportWidth:width,currentIndex:current.index,
                                expectedWidth:parseFloat(css.width)-parseFloat(css.paddingLeft)-parseFloat(css.paddingRight),
                                visible:window.Leaf.isLocationVisible(window.dividerCFI),sameText:!!target&&view.resolveCFI(window.dividerCFI).anchor(target).toString()===window.dividerText,
                                documents:r.getContents().length,landscape:innerWidth>innerHeight};
                            """, arguments: ["settings": prefs.payload], in: nil, contentWorld: .page) as? [String: Any]
                        let row = try XCTUnwrap(metrics)
                        XCTAssertEqual(row["present"] as? Bool, scrolling, "\(font) \(size): \(row)")
                        for key in ["clear", "visible", "sameText"] { XCTAssertEqual(row[key] as? Bool, true, "\(key) \(font) \(size): \(row)") }
                        XCTAssertEqual(row["landscape"] as? Bool, viewport.width > viewport.height)
                        XCTAssertLessThanOrEqual(row["documents"] as? Int ?? 99, scrolling ? 3 : 1)
                        let expectedWidth = try XCTUnwrap(row["expectedWidth"] as? Double)
                        for width in try XCTUnwrap(row["widths"] as? [Double]) { XCTAssertEqual(width, expectedWidth, accuracy: 2, "Each text column must keep its normal width: \(row)") }
                        if scrolling { XCTAssertEqual(row["height"] as? Double ?? 0, 52, accuracy: 1) }
                        else { XCTAssertEqual((row["labels"] as? [String])?.count, 0) }
                        count += 1
                    }
                }
            }
        }
        XCTAssertEqual(count, 252)
        // Screenshot framing intentionally moves away from the saved passage.
        // Do it after the uninterrupted reflow checks, never between font changes.
        for viewport in [CGSize(width: 390, height: 720), CGSize(width: 720, height: 390)] {
            window?.frame.size = viewport; try await Task.sleep(for: .milliseconds(250))
            for scrolling in [true, false] {
                for (variant, font) in ["Georgia", "Palatino", "System"].enumerated() {
                    for size in [12, 22, 32] {
                        var prefs = base; prefs.scrolling = scrolling; prefs.font = font; prefs.fontSize = Double(size)
                        prefs.horizontalMargin = [8, 20, 48][variant]; prefs.theme = [.day, .paper, .night][variant]
                        _ = try await web.callAsyncJavaScript("""
                            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
                            window.Leaf.applyPreferences(settings);await view.goTo(window.dividerCFI);
                            await Promise.all(r.getContents().map(c=>c.doc.fonts.ready));await sleep(300);
                            const doc=r.getContents().find(c=>c.index===1).doc,frame=doc.defaultView.frameElement,container=frame.parentElement.parentElement,divider=frame.parentElement.previousElementSibling;
                            if(divider?.matches('.chapter-divider')){container.scrollTop+=divider.getBoundingClientRect().top-container.getBoundingClientRect().top-container.clientHeight*.4;await sleep(100);}
                            """, arguments: ["settings": prefs.payload], in: nil, contentWorld: .page)
                        let image: UIImage? = await withCheckedContinuation { continuation in web.takeSnapshot(with: nil) { image, error in XCTAssertNil(error); continuation.resume(returning: image) } }
                        let shot = XCTAttachment(image: try XCTUnwrap(image)); shot.name = "Divider \(Int(viewport.width))x\(Int(viewport.height)) scroll=\(scrolling) \(font) \(size)pt \(prefs.theme)"; shot.lifetime = .keepAlways; add(shot)
                    }
                }
            }
        }
        XCTAssertNil(model.error)
    }

    /// Where I read: the fixture's EPUB is made in the app, so prove the reader opens it,
    /// numbers its contents as the journal's outline does, and finds its recorded places.
    func testPlacesFixtureBookOpensAtItsRecordedPlaces() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = directory
        let disk = try LibraryDisk(root: directory)
        let books = try UITestPlacesFixture.books([], disk: disk)
        try adopt(books, directory: directory, disk: disk)
        let ferry = try XCTUnwrap(books.first { $0.title == UITestPlacesFixture.nightFerry })
        let highlight = try XCTUnwrap(ferry.annotations.first)
        // The Kyoto café highlight, 32 % into the book, in chapter 4.
        let model = try show(ferry, url: disk.fileURL(ferry), locator: highlight.locator)
        try await assertOpened(model, contains: highlight.text)
        XCTAssertEqual(model.chapters.map(\.id), UITestPlacesFixture.outline.map(\.id))
        XCTAssertEqual(model.chapters.map(\.label), UITestPlacesFixture.outline.map(\.label))
        try await waitUntil { model.currentChapterID == "3" }
        XCTAssertEqual(model.chapterTitle, "Chapter 4")
        XCTAssertEqual(model.fraction, 0.32, accuracy: 0.02)
        let encoded = String(decoding: try JSONEncoder().encode(highlight.locator), as: UTF8.self)
        let visible = try await model.webView?.evaluateJavaScript("window.Leaf.isLocationVisible(\(encoded))") as? Bool
        XCTAssertEqual(visible, true)
        // Chapter 9 starts at 60 %, as the outline says. In Pages the reader reports the end
        // of the page shown, and a page of this chapter is about 1 % of the book.
        model.send("seek", value: 0.6001)
        try await waitUntil { model.currentChapterID == "8" }
        XCTAssertGreaterThan(model.fraction, 0.60)
        XCTAssertLessThan(model.fraction, 0.63)
        // Where the book was left: 64 %, in chapter 9.
        model.webView?.stopLoading(); window?.isHidden = true; window = nil
        let reopened = try show(ferry, url: disk.fileURL(ferry), locator: ferry.locator)
        try await waitUntil { reopened.isReady && reopened.currentChapterID == "8" }
        XCTAssertEqual(reopened.chapterTitle, "Chapter 9")
        XCTAssertEqual(reopened.fraction, 0.64, accuracy: 0.02)
    }
    /// Where I read, recording into a journal in memory from a scripted location. Every page
    /// reached asks for a fix, so each stretch read is one visit with a place.
    private func recordPlaces() throws -> (journal: ReadingPlaceJournal, locator: ScriptedPlaceLocator) {
        let name = "LeafPlaces-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: ReadingPlaceCapture.Keys.enabled)
        let journal = ReadingPlaceJournal(), locator = ScriptedPlaceLocator()
        locator.answer = { PlaceFix(latitude: 35.0052, longitude: 135.7716, accuracy: 20, timestamp: Date()) }
        var schedule = ReadingPlaceCapture.Schedule()
        schedule.second = 0; schedule.spacing = 0; schedule.ceiling = 100_000; schedule.saveInterval = 0
        try XCTUnwrap(store).places = ReadingPlaceCapture(journal: journal, locator: locator, defaults: defaults, schedule: schedule, observesApp: false)
        return (journal, locator)
    }
    /// What the open book tells Where I read: a page that settles is reading; opening the
    /// book, a reflow and jumps are not; the last page reached by reading finishes it there.
    func testPlaceCaptureFollowsPageTurnsNotOpeningReflowOrJumpsInBothFlows() async throws {
        for scrolling in [false, true] {
            let label = scrolling ? "Scroll" : "Pages"
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            root = directory
            let disk = try LibraryDisk(root: directory)
            let books = try UITestPlacesFixture.books([], disk: disk)
            try adopt(books, directory: directory, disk: disk)
            let library = try XCTUnwrap(store)
            let ferry = try XCTUnwrap(books.first { $0.title == UITestPlacesFixture.nightFerry })
            let (journal, locator) = try recordPlaces()
            var prefs = preferences; prefs.scrolling = scrolling
            // Chapter 4 runs from 30 % to 45 % of the book.
            let model = try show(ferry, url: disk.fileURL(ferry), locator: UITestPlacesFixture.locator(at: 0.31), readerPreferences: prefs)
            try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
            XCTAssertNil(model.error, label)
            var visits: [PlaceVisit] { journal.contents.visits }
            func expect(_ what: String, timeout: TimeInterval = 20, _ condition: () -> Bool) async throws {
                let deadline = Date().addingTimeInterval(timeout)
                while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertTrue(condition(), "\(label): \(what) — fraction=\(model.fraction) chapter=\(model.currentChapterID ?? "nil") visits=\(visits.map { "\($0.range.display) \($0.areaID ?? "no place")" })")
            }
            /// One ordinary page turn, and the pause Scroll needs to finish loading around it.
            func turn(_ what: String) async throws {
                let before = model.fraction
                model.send("next"); try await expect(what) { model.fraction > before }
                try await Task.sleep(for: .milliseconds(800))
            }
            try await expect("the book reports its first location") { !model.locator.isEmpty && model.currentChapterID == "3" }
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertTrue(locator.requests.isEmpty, "\(label): opening a book asks for no location")
            XCTAssertTrue(visits.isEmpty, "\(label): opening a book is not reading")

            // Two page turns: one visit with a place, from the first page reached to the second.
            try await turn("the first turn moves forward")
            try await expect("the first page reached is a visit") { visits.count == 1 }
            try await turn("the second turn moves forward")
            try await expect("the visit grows with the second page") { visits.first.map { $0.range.endFraction > $0.range.startFraction } == true }
            var first = try XCTUnwrap(visits.first)
            XCTAssertEqual(visits.count, 1, label)
            XCTAssertEqual(first.mode, .read, label)
            XCTAssertNotNil(first.areaID, label)
            XCTAssertEqual(first.edition, ferry.fingerprint, label)
            XCTAssertEqual(first.range.chapterID, "3", label)
            XCTAssertEqual(first.range.chapter, "Chapter 4", label)
            XCTAssertEqual(first.range.endFraction, model.fraction, accuracy: 0.01, label)
            XCTAssertTrue(first.range.start.hasPrefix("epubcfi(/6/8!") && first.range.end.hasPrefix("epubcfi(/6/8!"), "\(label): \(first.range)")
            XCTAssertFalse(first.range.isApproximate, label)
            XCTAssertGreaterThan(first.range.startFraction, 0.30, label)

            // A reflow is not a jump: the same visit goes on after the type size changes.
            var larger = prefs; larger.fontSize = 24
            model.applyPreferences(larger)
            try await Task.sleep(for: .milliseconds(1_500))
            XCTAssertEqual(visits.map(\.id), [first.id], "\(label): a reflow records nothing")
            XCTAssertEqual(try XCTUnwrap(visits.first).range.endFraction, first.range.endFraction, accuracy: 0.005, label)
            try await turn("a turn after the reflow"); try await turn("another turn after the reflow")
            try await expect("the same visit goes on after the reflow") { visits.count == 1 && visits[0].range.endFraction > first.range.endFraction }
            XCTAssertEqual(visits[0].id, first.id, label)
            XCTAssertEqual(visits[0].range.startFraction, first.range.startFraction, label)
            first = visits[0]
            XCTAssertLessThan(first.range.endFraction, 0.45, label)

            // The book's title and contents are kept with its visits, so a timeline needs no file.
            try await turn("a turn that writes the outline")
            try await expect("the outline is kept") { journal.edition(ferry.fingerprint)?.chapters.count == UITestPlacesFixture.outline.count }
            let edition = try XCTUnwrap(journal.edition(ferry.fingerprint))
            XCTAssertEqual(edition.title, UITestPlacesFixture.nightFerry, label)
            XCTAssertEqual(edition.chapters.map(\.id), UITestPlacesFixture.outline.map(\.id), label)
            XCTAssertEqual(edition.chapters.map(\.label), UITestPlacesFixture.outline.map(\.label), label)
            for (kept, expected) in zip(edition.chapters, UITestPlacesFixture.outline) {
                XCTAssertEqual(kept.start, expected.start, accuracy: 0.01, "\(label): \(expected.label)")
            }
            first = visits[0]

            // The progress slider is a jump: nothing is recorded where it lands until the
            // reader turns a page there, and nothing joins the two stretches. Chapter 9 is 60–70 %.
            model.send("seek", value: 0.62); try await expect("the seek lands") { model.currentChapterID == "8" }
            try await Task.sleep(for: .milliseconds(1_000))
            XCTAssertEqual(visits, [first], "\(label): a jump records nothing")
            try await turn("a turn after the seek")
            try await expect("reading on after the seek is a second visit") { visits.count == 2 }
            XCTAssertEqual(visits[0], first, label)
            XCTAssertEqual(visits[1].range.chapterID, "8", label)
            XCTAssertGreaterThan(visits[1].range.startFraction, 0.60, label)
            XCTAssertNotNil(visits[1].areaID, label)

            // A highlight made now, on the page being read, joins this visit; removing it removes the link.
            let mark = BookAnnotation(text: "Night", locator: "epubcfi(/6/18!/4/6,/1:0,/1:5)", chapter: "Chapter 9", fraction: visits[1].range.endFraction)
            try library.saveAnnotation(mark, bookID: ferry.id)
            XCTAssertEqual(visits.map(\.highlightIDs), [[], [mark.id]], label)
            // Editing it later adds nothing; the fixture's older highlights never joined.
            var edited = mark; edited.note = "Later"
            try library.saveAnnotation(edited, bookID: ferry.id)
            XCTAssertEqual(visits.map(\.highlightIDs), [[], [mark.id]], label)
            try library.removeAnnotation(mark.id, bookID: ferry.id)
            XCTAssertEqual(visits.map(\.highlightIDs), [[], []], label)

            // A link the book follows by itself is a jump as well. Chapter 1 is 0–9 %.
            _ = try await model.webView?.evaluateJavaScript("void document.querySelector('foliate-view').goToFraction(0.02)")
            try await expect("the link lands") { model.currentChapterID == "0" }
            try await Task.sleep(for: .milliseconds(1_000))
            XCTAssertEqual(visits.count, 2, "\(label): a link records nothing")
            try await turn("a turn after the link")
            try await expect("reading on after the link is a third visit") { visits.count == 3 }
            XCTAssertEqual(visits[2].range.chapterID, "0", label)
            XCTAssertLessThan(visits[2].range.endFraction, 0.09, label)

            // Reading to the last page finishes the book here. Chapter 12 is 90–100 %.
            model.send("seek", value: 0.95); try await expect("the last chapter opens") { model.currentChapterID == "11" }
            try await Task.sleep(for: .milliseconds(1_000))
            XCTAssertEqual(library.book(ferry.id)?.isFinished, false, "\(label): a jump finishes nothing")
            for _ in 0..<60 where library.book(ferry.id)?.isFinished != true {
                let before = model.fraction
                model.send("next")
                let deadline = Date().addingTimeInterval(3)
                while model.fraction <= before, library.book(ferry.id)?.isFinished != true, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
                try await Task.sleep(for: .milliseconds(400))
            }
            XCTAssertEqual(library.book(ferry.id)?.isFinished, true, "\(label): fraction=\(model.fraction)")
            try await expect("the visit that reached the end says so") { visits.last?.finishedHere == true }
            XCTAssertEqual(visits.count, 4, label)
            XCTAssertEqual(visits.map(\.finishedHere), [false, false, false, true], label)
            XCTAssertNotNil(visits[3].areaID, label)
            XCTAssertEqual(visits[3].range.endChapterID, "11", label)
            XCTAssertGreaterThanOrEqual(visits[3].range.endFraction, ContinueReadingRules.end, label)
            XCTAssertTrue(visits.allSatisfy { $0.mode == .read }, label)
            XCTAssertEqual(journal.areas().count, 1, label)
            XCTAssertEqual(journal.areas().first?.bookCount, 1, label)
            // What the timeline will show: the four chapters read, and nothing between them.
            let read: Set<Int> = [0, 3, 8, 11]
            XCTAssertEqual(journal.timeline(for: ferry.fingerprint).map(\.state), (0..<12).map { read.contains($0) ? .mapped : .noRecord }, label)
            // Closing the reader ends the sitting.
            model.reload()
            model.webView?.stopLoading(); window?.isHidden = true; window = nil; self.model = nil
        }
    }
    /// A preview from Where I read records nothing: its page turns, jumps, narration and
    /// reload neither add a visit nor end the one the open book is in.
    func testAPreviewRecordsNoPlaceAndLeavesTheVisitInProgress() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = directory
        let disk = try LibraryDisk(root: directory)
        let books = try UITestPlacesFixture.books([], disk: disk)
        try adopt(books, directory: directory, disk: disk)
        let (journal, _) = try recordPlaces()
        var shown: [String] { journal.contents.visits.map { "\($0.mode.rawValue) \($0.range.display)" } }
        let garden = try XCTUnwrap(books.first { $0.title == UITestPlacesFixture.gardenNotes })
        let reader = ReaderModel(bookID: garden.id, library: try XCTUnwrap(store), initialLocator: nil)
        model = reader
        reader.configurePDF(PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700)), url: disk.fileURL(garden))
        reader.send("navigate", value: "pdf:10"); reader.pdfPageChanged()
        reader.send("next"); reader.pdfPageChanged()
        reader.send("next"); reader.pdfPageChanged()
        XCTAssertEqual(shown, ["read pp. 12–13"])

        let preview = ReaderModel(bookID: garden.id, library: try XCTUnwrap(store), initialLocator: "pdf:47", isPreview: true)
        preview.configurePDF(PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700)), url: disk.fileURL(garden))
        preview.pdfPageChanged()
        for _ in 0..<3 { preview.send("next"); preview.pdfPageChanged() }
        preview.send("seek", value: 1.0); preview.pdfPageChanged()
        preview.send("previous"); preview.pdfPageChanged(); preview.send("next"); preview.pdfPageChanged()
        let page = try await preview.readAloudPassage(at: "pdf:20:0")
        preview.isListening = true
        preview.notePlaceListening(ReadAloudSpokenPosition(passage: try XCTUnwrap(page), offset: 0))
        preview.isListening = false
        preview.reload()
        XCTAssertEqual(shown, ["read pp. 12–13"], "A preview adds no visit")
        XCTAssertEqual(store?.book(garden.id)?.isFinished, false, "Paging a preview to the end finishes nothing")

        // The open book's visit was not ended: reading on extends it.
        reader.send("next"); reader.pdfPageChanged()
        XCTAssertEqual(shown, ["read pp. 12–14"])
    }
    func testRenderedPassagePreviewsAllowSelectionAndLeaveLibraryGoalsAndStatisticsUntouched() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try LibraryDisk(root: directory)
        let books = try UITestPlacesFixture.books([], disk: disk)
        try adopt(books, directory: directory, disk: disk)
        let library = try XCTUnwrap(store)
        let history = RecordingHistory()
        library.clock = ReadingClock(store: history)
        let goals = ReadingGoalStore(directory: ReadingGoalStore.directory(in: directory))
        library.goals = goals
        let year = Calendar.current.component(.year, from: Date())
        try goals.setGoal(year: year, target: 12, count: [], leaveOut: [])
        let goalBefore = try XCTUnwrap(goals.summary(year: year, library: books))

        for book in books {
            let url = disk.fileURL(book)
            let preview: ReaderModel
            let pdf = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
            if book.format == .pdf {
                preview = ReaderModel(bookID: book.id, library: library, initialLocator: "pdf:48", isPreview: true)
                preview.configurePDF(pdf, url: url)
                preview.pdfPageChanged()
                let page = try XCTUnwrap(pdf.document?.page(at: 48))
                pdf.setCurrentSelection(try XCTUnwrap(page.selection(for: NSRange(location: 0, length: 8))), animate: false)
            } else {
                preview = try show(book, url: url, locator: UITestPlacesFixture.locator(at: 0.32), isPreview: true)
                try await waitUntil { preview.isReady }
                let web = try XCTUnwrap(preview.webView)
                _ = try await web.callAsyncJavaScript("""
                    const doc = document.querySelector('foliate-view').renderer.getContents()[0].doc;
                    const node = doc.querySelector('p').firstChild;
                    const range = doc.createRange();
                    range.setStart(node, 0); range.setEnd(node, 8);
                    doc.getSelection().removeAllRanges(); doc.getSelection().addRange(range);
                    """, arguments: [:], in: nil, contentWorld: .page)
                await preview.refreshSelectedWebContext()
            }
            let hooks = preview.selectionHooks
            let selected = try XCTUnwrap(hooks.context())
            XCTAssertFalse(selected.text.isEmpty)
            XCTAssertNil(hooks.action); XCTAssertNil(hooks.annotate); XCTAssertNil(hooks.listen); XCTAssertNil(hooks.earlierMentions)
            let selection = try XCTUnwrap(preview.selectedAnnotationSelection())
            let saved = try XCTUnwrap(book.annotations.first)
            preview.annotateSelection(.highlight, selection: selection)
            preview.annotateSelection(.note, selection: selection)
            preview.annotateSelection(.voiceNote, selection: selection)
            preview.editAnnotation(saved.id)
            XCTAssertNil(preview.annotationDraft)
            XCTAssertThrowsError(try preview.saveAnnotation(selection.annotation()))
            do {
                try await preview.saveAnnotation(selection.annotation(), voiceDraft: nil)
                XCTFail("The preview saved an annotation through the async path")
            } catch BookAnnotationError.unavailable {}
            XCTAssertThrowsError(try preview.removeAnnotation(saved.id))
            preview.askAboutSelection(.ask, context: selected)
            XCTAssertNil(preview.selectionRequest)
            preview.toggleBookmark()
            preview.send("seek", value: 1.0)
            preview.receive(["type": "readingActivity", "locator": preview.locator])
            if book.format == .pdf { preview.pdfPageChanged() }
            preview.webView?.stopLoading(); window?.isHidden = true; window = nil
        }
        library.flush()
        let reopened = LibraryStore(root: directory, seedSamples: false)
        XCTAssertEqual(reopened.books, books)
        XCTAssertEqual(goals.summary(year: year, library: reopened.books), goalBefore)
        XCTAssertTrue(history.cards.isEmpty && history.spans.isEmpty && history.checkpoints.isEmpty && history.finishes.isEmpty)
    }
    /// The same for a PDF's pages, and for narration: the place is the sentence spoken,
    /// wherever the page is, and a page turned by hand meanwhile is not a second reading.
    func testPlaceCaptureFollowsPDFPagesAndSpokenSentences() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = directory
        let disk = try LibraryDisk(root: directory)
        let books = try UITestPlacesFixture.books([], disk: disk)
        try adopt(books, directory: directory, disk: disk)
        let library = try XCTUnwrap(store)
        let (journal, locator) = try recordPlaces()
        var visits: [PlaceVisit] { journal.contents.visits }
        var shown: [String] { visits.map { "\($0.mode.rawValue) \($0.range.display) \($0.areaID == nil ? "no place" : "place")\($0.finishedHere ? " finished" : "")" } }

        // Garden Notes: a PDF of eighty pages.
        let garden = try XCTUnwrap(books.first { $0.title == UITestPlacesFixture.gardenNotes })
        let pdf = ReaderModel(bookID: garden.id, library: library, initialLocator: nil)
        model = pdf
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        pdf.configurePDF(view, url: disk.fileURL(garden))
        pdf.send("navigate", value: "pdf:10"); pdf.pdfPageChanged()
        XCTAssertEqual(pdf.locator, "pdf:10")
        XCTAssertTrue(visits.isEmpty, "Opening a PDF and going to a page is not reading")
        XCTAssertTrue(locator.requests.isEmpty)
        pdf.send("next"); pdf.pdfPageChanged()
        pdf.send("next"); pdf.pdfPageChanged()
        XCTAssertEqual(shown, ["read pp. 12–13 place"])
        XCTAssertEqual(visits.first?.range.start, "pdf:11")
        XCTAssertEqual(visits.first?.range.chapterID, "pdf:11")
        XCTAssertEqual(visits.first?.range.pages, 12...13)
        let kept = try XCTUnwrap(journal.edition(garden.fingerprint))
        XCTAssertEqual(kept.title, UITestPlacesFixture.gardenNotes)
        XCTAssertEqual(kept.format, .pdf)
        XCTAssertEqual(kept.pageCount, UITestPlacesFixture.gardenPages)
        // The slider is a jump; reading on from there is another visit.
        pdf.send("seek", value: 0.5); pdf.pdfPageChanged()
        XCTAssertEqual(pdf.locator, "pdf:40")
        XCTAssertEqual(shown, ["read pp. 12–13 place"])
        pdf.send("next"); pdf.pdfPageChanged()
        XCTAssertEqual(shown, ["read pp. 12–13 place", "read p. 42 place"])
        let visitAtPage42 = try XCTUnwrap(visits.last)
        // Paging back is not reading until the reader turns forward again.
        pdf.send("previous"); pdf.pdfPageChanged(); pdf.send("previous"); pdf.pdfPageChanged()
        XCTAssertEqual(pdf.locator, "pdf:39")
        XCTAssertEqual(shown, ["read pp. 12–13 place", "read p. 42 place"])
        pdf.send("next"); pdf.pdfPageChanged()
        // Nearby pages read at the same place on the same day stay in one visit.
        XCTAssertEqual(shown, ["read pp. 12–13 place", "read pp. 41–42 place"])
        XCTAssertEqual(visits.last?.id, visitAtPage42.id)
        // Narration of a page is "Listened", on the page spoken.
        let page = try await pdf.readAloudPassage(at: "pdf:20:0")
        pdf.isListening = true
        pdf.notePlaceListening(ReadAloudSpokenPosition(passage: try XCTUnwrap(page), offset: 0))
        XCTAssertEqual(shown.last, "listened p. 21 place")
        pdf.isListening = false; library.places?.stop()
        // Reading to the last page finishes the book there; jumping to it does not.
        pdf.send("seek", value: 1.0); pdf.pdfPageChanged()
        XCTAssertEqual(pdf.locator, "pdf:79")
        XCTAssertEqual(library.book(garden.id)?.isFinished, false)
        pdf.send("previous"); pdf.pdfPageChanged()
        pdf.send("next"); pdf.pdfPageChanged()
        XCTAssertEqual(library.book(garden.id)?.isFinished, true)
        XCTAssertEqual(shown.last, "read pp. 79–80 place finished")
        XCTAssertEqual(visits.count, 4)
        library.places?.stop()

        // Night Ferry, narrated from chapter 4 (30–45 % of the book).
        let ferry = try XCTUnwrap(books.first { $0.title == UITestPlacesFixture.nightFerry })
        let model = try show(ferry, url: disk.fileURL(ferry), locator: UITestPlacesFixture.locator(at: 0.31))
        try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
        try await waitUntil { model.currentChapterID == "3" }
        let source = try await model.readAloudPassage(at: model.locator)
        let passage = try XCTUnwrap(source)
        XCTAssertEqual(ReaderModel.placeSection(of: passage.locator), 3)
        model.isListening = true
        // Until the book says where its sections are there is no honest place to record.
        model.notePlaceListening(ReadAloudSpokenPosition(passage: passage, offset: 0))
        try await waitUntil { !model.placeSections.isEmpty }
        XCTAssertGreaterThanOrEqual(model.placeSections.count, 13)
        model.notePlaceListening(ReadAloudSpokenPosition(passage: passage, offset: 0))
        XCTAssertEqual(visits.count, 5)
        var spoken = try XCTUnwrap(visits.last)
        XCTAssertEqual(spoken.mode, .listened)
        XCTAssertEqual(spoken.edition, ferry.fingerprint)
        XCTAssertNotNil(spoken.areaID)
        XCTAssertEqual(spoken.range.chapterID, "3")
        XCTAssertEqual(spoken.range.chapter, "Chapter 4")
        XCTAssertEqual(spoken.range.startFraction, 0.31, accuracy: 0.015)
        XCTAssertTrue(spoken.range.start.hasPrefix("epubcfi(/6/8!"), spoken.range.start)
        XCTAssertFalse(spoken.range.isApproximate)
        // A page turned by hand while the narration plays is part of listening.
        let before = model.fraction
        model.send("next"); try await waitUntil { model.fraction > before }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(visits.count, 5)
        XCTAssertEqual(visits.last, spoken)
        // The narration goes on: the visit follows the sentence spoken, not the page shown.
        let next = try await model.readAloudPassage(at: passage.nextLocator)
        let following = try XCTUnwrap(next)
        model.notePlaceListening(ReadAloudSpokenPosition(passage: following, offset: (following.text as NSString).length / 2))
        XCTAssertEqual(visits.count, 5)
        XCTAssertEqual(visits.last?.id, spoken.id)
        XCTAssertGreaterThan(try XCTUnwrap(visits.last).range.endFraction, spoken.range.endFraction)
        XCTAssertLessThan(try XCTUnwrap(visits.last).range.endFraction, 0.36)
        spoken = try XCTUnwrap(visits.last)
        // Starting the narration somewhere else is a jump. Chapter 9 is 60–70 %.
        library.places?.jump()
        let elsewhere = try await model.readAloudPassage(at: UITestPlacesFixture.locator(at: 0.62))
        model.notePlaceListening(ReadAloudSpokenPosition(passage: try XCTUnwrap(elsewhere), offset: 0))
        XCTAssertEqual(visits.count, 6)
        XCTAssertEqual(visits.dropLast().last, spoken)
        let latest = try XCTUnwrap(visits.last)
        XCTAssertEqual(latest.mode, .listened)
        XCTAssertEqual(latest.range.chapterID, "8")
        XCTAssertEqual(latest.range.startFraction, 0.62, accuracy: 0.015)
        // Listening to the end finishes nothing here.
        XCTAssertFalse(visits.suffix(2).contains(where: \.finishedHere))
    }
    func testEPUBRendersSearchesAndRestoresPosition() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "attention")
        XCTAssertEqual(model.chapters.count, 4)
        model.search("attention")
        try await waitUntil { !model.isSearching }
        XCTAssertFalse(model.searchResults.isEmpty)
        model.send("seek", value: 0.55)
        try await waitUntil { model.fraction > 0.4 }
        let locator = model.locator
        model.toggleBookmark()
        XCTAssertEqual(store?.book(book.id)?.bookmarks.count, 1)
        store?.flush()
        model.webView?.stopLoading()
        window?.isHidden = true
        window = nil
        let reopened = try show(book, url: url, locator: locator)
        try await waitUntil { reopened.isReady || reopened.error != nil }
        XCTAssertNil(reopened.error)
        let encodedLocator = String(decoding: try JSONEncoder().encode(locator), as: UTF8.self)
        let passageVisible = try await reopened.webView?.evaluateJavaScript("window.Leaf.isLocationVisible(\(encodedLocator))") as? Bool
        // Progress estimates depend on pagination; verify the saved text itself.
        XCTAssertEqual(passageVisible, true, "Reopening must show the start of the saved passage.")
        XCTAssertGreaterThan(reopened.fraction, 0.4)
    }
    func testBothFlowsPreserveChapterBoundariesBookEndsAndReopenedPassage() async throws {
        try await verifyChapterBoundariesAndRestoration(bold: false)
    }
    func testBoldTextPreservesChapterBoundariesBookEndsAndReopenedPassageInBothFlows() async throws {
        try await verifyChapterBoundariesAndRestoration(bold: true)
    }
    func testBookmarkToggleAfterMidChapterFontChangeAndRotationInBothFlows() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let library = try XCTUnwrap(store)
        for scrolling in [false, true] {
            var prefs = preferences
            prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let web = try XCTUnwrap(model.webView)
            for bookmark in library.book(book.id)?.bookmarks ?? [] {
                library.removeBookmark(book.id, bookmarkID: bookmark.id)
            }
            for change in ["font size", "rotation"] {
                window?.frame.size = CGSize(width: 390, height: 720)
                model.applyPreferences(prefs)
                let initial = try await web.callAsyncJavaScript("""
                    const view = document.querySelector('foliate-view');
                    await view.goTo(1);
                    view.renderer.scrollToAnchor(0.52);
                    await new Promise(resolve => setTimeout(resolve, 500));
                    const visible = view.lastLocation.range;
                    const nearby = visible.cloneRange();
                    nearby.collapse(true);
                    const node = nearby.startContainer;
                    if (node.nodeType === Node.TEXT_NODE && nearby.startOffset < node.length) {
                        nearby.setStart(node, nearby.startOffset + 1);
                    } else nearby.setStart(visible.endContainer, visible.endOffset);
                    nearby.collapse(true);
                    return { saved: view.lastLocation.cfi, nearby: view.getCFI(1, nearby) };
                    """, arguments: [:], in: nil, contentWorld: .page)
                let positions = try XCTUnwrap(initial as? [String: String])
                let saved = try XCTUnwrap(positions["saved"]), nearby = try XCTUnwrap(positions["nearby"])
                try await waitUntil { model.locator == saved }
                XCTAssertNotEqual(saved, nearby)
                model.toggleBookmark()
                let original = try XCTUnwrap(library.book(book.id)?.bookmarks.first)
                XCTAssertEqual(original.locator, saved)
                // Identical progress is not evidence that two CFIs are the same place.
                library.toggleBookmark(book.id, locator: nearby, fraction: original.fraction, label: "Nearby text")
                let other = try XCTUnwrap(library.book(book.id)?.bookmarks.first(where: { $0.locator == nearby }))
                XCTAssertNotEqual(other.id, original.id)
                if change == "font size" {
                    var larger = prefs
                    larger.fontSize = 32
                    model.applyPreferences(larger)
                } else {
                    window?.frame.size = CGSize(width: 720, height: 390)
                }
                try await Task.sleep(for: .milliseconds(700))
                let visible = try await web.callAsyncJavaScript("""
                    const view = document.querySelector('foliate-view');
                    const end = view.lastLocation.range.cloneRange();
                    end.collapse(false);
                    return [saved, nearby].map(cfi => {
                        if (!window.Leaf.isLocationVisible(cfi)) return false;
                        const target = view.resolveCFI(cfi);
                        const doc = view.renderer.getContents().find(content => content.index === target.index).doc;
                        const anchor = target.anchor(doc);
                        return end.comparePoint(anchor.startContainer, anchor.startOffset) < 0;
                    });
                    """, arguments: ["saved": saved, "nearby": nearby], in: nil, contentWorld: .page)
                let visibility = try XCTUnwrap(visible as? [Bool])
                let trace = "\(scrolling ? "Scroll" : "Pages") \(change): saved \(saved), current \(model.locator), visible \(visibility)"
                if (scrolling && change == "font size") || (!scrolling && change == "rotation") {
                    XCTAssertTrue(visibility[0], trace)
                }
                if change == "rotation", !scrolling { XCTAssertTrue(visibility[1], trace) }
                XCTAssertEqual(model.isBookmarked, visibility.contains(true), trace)
                model.toggleBookmark()
                let after = library.book(book.id)?.bookmarks ?? []
                let evidence = XCTAttachment(string: "\(trace)\nBefore: \([original, other])\nAfter: \(after)")
                evidence.name = "Bookmark identity — \(scrolling ? "Scroll" : "Pages"), \(change)"
                evidence.lifetime = .keepAlways
                add(evidence)
                if visibility[0] {
                    XCTAssertEqual(after, [other], trace)
                } else if visibility[1] {
                    XCTAssertEqual(after, [original], trace)
                } else {
                    XCTAssertEqual(after.count, 3, trace)
                    XCTAssertEqual(Array(after.prefix(2)), [original, other], trace)
                    XCTAssertEqual(after.last?.locator, model.locator, trace)
                }
                for bookmark in after { library.removeBookmark(book.id, bookmarkID: bookmark.id) }
            }
            model.webView?.stopLoading(); window?.isHidden = true; window = nil
        }
    }
    func testBookmarkAtSharedParagraphBreakBelongsToTheNextPage() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let library = try XCTUnwrap(store)
        var prefs = preferences
        prefs.fontSize = 32
        let model = try show(book, url: url, readerPreferences: prefs)
        try await assertOpened(model, contains: "attention")
        let web = try XCTUnwrap(model.webView)
        let found = try await web.callAsyncJavaScript("""
            const view = document.querySelector('foliate-view');
            await view.goTo(1);
            view.renderer.removeAttribute('animated');
            for (let page = 0; page < 20; page++) {
                const before = view.lastLocation;
                await view.next();
                const current = view.lastLocation;
                const end = before.range, start = current.range;
                const node = start?.startContainer;
                if (before.cfi !== current.cfi && node?.nodeType === Node.TEXT_NODE &&
                    node.parentElement?.closest('p') && start.startOffset > 0 &&
                    node === end?.endContainer && start.startOffset === end.endOffset) {
                    return [before.cfi, current.cfi];
                }
            }
            throw new Error('The fixture did not render a shared offset inside a paragraph.');
            """, arguments: [:], in: nil, contentWorld: .page)
        let locations = try XCTUnwrap(found as? [String])
        XCTAssertEqual(locations.count, 2)
        let previous = try XCTUnwrap(locations.first), bookmarked = try XCTUnwrap(locations.last)
        XCTAssertEqual(try XCTUnwrap(BookCFI(previous, endpoint: .end)), try XCTUnwrap(BookCFI(bookmarked)))
        try await waitUntil { model.locator == bookmarked }
        model.toggleBookmark()
        let original = try XCTUnwrap(library.book(book.id)?.bookmarks.first)
        XCTAssertEqual(original.locator, bookmarked)

        model.send("previous")
        try await waitUntil { model.locator == previous }
        XCTAssertFalse(model.isBookmarked, "The next page's first character belongs to that page")
        model.toggleBookmark()
        let two = try XCTUnwrap(library.book(book.id)?.bookmarks)
        XCTAssertEqual(two.map(\.locator), [bookmarked, previous])
        XCTAssertEqual(two.first?.id, original.id)

        model.send("next")
        try await waitUntil { model.locator == bookmarked }
        XCTAssertTrue(model.isBookmarked)
        model.send("next")
        try await waitUntil { model.locator != bookmarked }
        let following = model.locator
        XCTAssertNotEqual(following, previous)
        XCTAssertFalse(model.isBookmarked)
        model.toggleBookmark()
        let three = try XCTUnwrap(library.book(book.id)?.bookmarks)
        XCTAssertEqual(Array(three.prefix(2)), two)
        XCTAssertEqual(three.map(\.locator), [bookmarked, previous, following])
    }
    private func verifyChapterBoundariesAndRestoration(bold: Bool) async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling; prefs.boldText = bold
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            model.setReadingClearance(280)
            let result = try await model.webView?.callAsyncJavaScript("""
                const view = document.querySelector('foliate-view'), r = view.renderer;
                const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
                const snapshot=()=>{const contents=r.getContents(),doc=contents[0]?.doc,container=doc?.defaultView?.frameElement?.parentElement?.parentElement;return {active:contents[0]?.index,top:container?.scrollTop,max:container?container.scrollHeight-container.clientHeight:0,endSpace:container?.style.getPropertyValue('--leaf-book-end-space'),frames:contents.map(x=>({index:x.index,y:x.doc?.defaultView?.frameElement?.parentElement?.getBoundingClientRect().top,height:x.doc?.defaultView?.frameElement?.parentElement?.getBoundingClientRect().height}))};};
                await view.goTo(1); r.scrollToAnchor(1); await sleep(100); await r.next(); await sleep(100);
                const forward = r.getContents()[0].index;
                r.scrollToAnchor(0); await sleep(100); await r.prev(); await sleep(100);
                const backward = r.getContents()[0].index;
                await view.goTo(0); r.scrollToAnchor(0); await sleep(100); await r.prev();
                const beginning = r.getContents()[0].index;
                const last = view.book.sections.length - 1;
                await view.goTo(last); r.scrollToAnchor(1); await sleep(100); await r.next();
                const end = r.getContents()[0].index,endState=snapshot();
                await view.goTo(1); r.scrollToAnchor(0.35); await sleep(100);
                return {forward,backward,beginning,end,last,documents:r.getContents().length,endState};
                """, arguments: [:], in: nil, contentWorld: .page)
            let metrics = try XCTUnwrap(result as? [String: Any])
            let attachment=XCTAttachment(data:try JSONSerialization.data(withJSONObject:metrics),uniformTypeIdentifier:"public.json");attachment.name="Boundary trace scrolling=\(scrolling)";attachment.lifetime = .keepAlways;add(attachment)
            XCTAssertEqual(metrics["forward"] as? Int, 2, "scrolling=\(scrolling)")
            XCTAssertEqual(metrics["backward"] as? Int, 1, "scrolling=\(scrolling)")
            XCTAssertEqual(metrics["beginning"] as? Int, 0)
            XCTAssertEqual(metrics["end"] as? Int, metrics["last"] as? Int, "scrolling=\(scrolling), \(metrics)")
            XCTAssertLessThanOrEqual(metrics["documents"] as? Int ?? 99, scrolling ? 3 : 1)
            let locator = model.locator
            model.toggleBookmark(); store?.flush()
            model.webView?.stopLoading(); window?.isHidden = true; window = nil
            let reopened = try show(book, url: url, locator: locator, readerPreferences: prefs)
            try await waitUntil { reopened.isReady || reopened.error != nil }
            XCTAssertNil(reopened.error)
            let encoded = String(decoding: try JSONEncoder().encode(locator), as: UTF8.self)
            let visible = try await reopened.webView?.evaluateJavaScript("window.Leaf.isLocationVisible(\(encoded))") as? Bool
            if visible != true {
                let diagnostic=try await reopened.webView?.evaluateJavaScript("""
                    (()=>{const view=document.querySelector('foliate-view'),r=view.renderer,target=view.resolveCFI(\(encoded)),content=r.getContents().find(c=>c.index===target.index),doc=content?.doc,range=doc&&target.anchor(doc),current=view.lastLocation?.range;
                    const rects=value=>[...(value?.getClientRects()??[])].slice(0,4).map(({x,y,width,height})=>({x,y,width,height}));
                    const point=range?.cloneRange();point?.collapse(true);
                    if(point?.startContainer.nodeType===3&&point.startOffset<point.startContainer.length)point.setEnd(point.startContainer,point.startOffset+1);
                    const frame=doc?.defaultView.frameElement,container=frame?.parentElement.parentElement;
                    return JSON.stringify({saved:\(encoded),current:view.lastLocation?.cfi,index:r.getContents()[0]?.index,targetIndex:target.index,top:container?.scrollTop,frameY:frame?.getBoundingClientRect().top,
                        margin:r.getAttribute('margin'),font:doc&&doc.defaultView.getComputedStyle(doc.documentElement).fontSize,
                        savedStart:range&&{node:range.startContainer.nodeName,offset:range.startOffset},currentStart:current&&{node:current.startContainer.nodeName,offset:current.startOffset},
                        savedRects:rects(range),pointRects:rects(point),currentRects:rects(current)});})()
                    """) as? String
                let attachment=XCTAttachment(string:diagnostic ?? "No reopened geometry")
                attachment.name="Reopened CFI failure geometry scrolling=\(scrolling)";attachment.lifetime = .keepAlways;add(attachment)
            }
            XCTAssertEqual(visible, true, "scrolling=\(scrolling), locator=\(locator)")
            XCTAssertTrue(store?.book(book.id)?.bookmarks.contains { $0.locator == locator } == true)
            reopened.webView?.stopLoading(); window?.isHidden = true; window = nil
        }
    }
    /// Moves through a book the way a reader does. In Scroll only the scroll position
    /// changes, `stride` of a screen at a time, never by a page or chapter command.
    /// `travel(direction, goal)` stops at chapter `goal`, or when nothing moves any more.
    private static let readThrough = """
        const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
        const last=view.book.sections.length-1,active=()=>r.getContents()[0]?.index;
        const container=()=>r.getContents()[0].doc.defaultView.frameElement.parentElement.parentElement;
        let seen=[active()],documents=r.getContents().length;
        const note=()=>{const index=active();if(seen.at(-1)!==index)seen.push(index);documents=Math.max(documents,r.getContents().length);};
        const place=()=>{const c=container();return {index:active(),top:Math.round(c.scrollTop),furthest:Math.round(c.scrollHeight-c.clientHeight),screen:Math.round(c.clientHeight),
            mounted:r.getContents().map(x=>({index:x.index,height:Math.round(x.doc.defaultView.frameElement.parentElement.getBoundingClientRect().height)})).sort((a,b)=>a.index-b.index)};};
        const travel=async(direction,goal=null)=>{
            seen=[active()];
            const stride=Math.round(container().clientHeight*(typeof step==='number'?step:1/3));
            for(let count=0,idle=0;count<2500&&idle<(scrolling?25:6);count++){
                if(goal!=null&&(direction>0?active()>=goal:active()<=goal))break;
                const before=scrolling?container().scrollTop:`${active()}:${r.start}`;
                if(scrolling)container().scrollTop=before+direction*stride;
                else await (direction>0?r.next():r.prev());
                await sleep(60);note();
                const after=scrolling?container().scrollTop:`${active()}:${r.start}`;
                idle=(scrolling?Math.abs(after-before)<1:after===before)?idle+1:0;
            }
            return {index:active(),seen:[...seen],text:(r.getContents()[0]?.doc?.body?.innerText||'').slice(0,400),start:r.start,place:place()};
        };
        """
    /// Developer probe for a real book, skipped unless a file is placed at
    /// build/local-probe/ScrollProbe.epub in this checkout (ignored by Git, never committed).
    /// On a phone-sized screen it reads from the first page to the tenth chapter in Scroll.
    func testLocalBookCanBeReadThroughFromItsFirstPageInScroll() async throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/local-probe/ScrollProbe.epub")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: source.path), "No local book at \(source.path)")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = directory
        let (book, url) = try prepare(file: source, directory: directory, disk: try LibraryDisk(root: directory))
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, locator: "section:0", readerPreferences: prefs)
        window?.frame.size = CGSize(width: 402, height: 874)
        try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
        XCTAssertNil(model.error)
        let web = try XCTUnwrap(model.webView)
        try await Task.sleep(for: .milliseconds(500))
        func snapshot(_ name: String) async {
            let image: UIImage? = await withCheckedContinuation { continuation in web.takeSnapshot(with: nil) { image, _ in continuation.resume(returning: image) } }
            if let image { let shot = XCTAttachment(image: image); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        }
        let forward = try await web.callAsyncJavaScript(Self.readThrough + """
            const sections=view.book.sections.length,goal=Math.min(9,last),opened=place(),forward=await travel(1,goal);
            return {sections,goal,opened,forward,documents};
            """, arguments: ["scrolling": true, "step": 0.6], in: nil, contentWorld: .page) as? [String: Any]
        let down = try XCTUnwrap(forward), goal = try XCTUnwrap(down["goal"] as? Int)
        let trace = XCTAttachment(data: try JSONSerialization.data(withJSONObject: down, options: [.prettyPrinted, .sortedKeys]), uniformTypeIdentifier: "public.json")
        trace.name = "Local book forward trace"; trace.lifetime = .keepAlways; add(trace)
        await snapshot("Local book where forward reading ended")
        let reached = (down["forward"] as? [String: Any])?["index"] as? Int ?? -1
        XCTAssertGreaterThanOrEqual(reached, goal, "Scroll stopped at chapter \(reached) of \(down["sections"] ?? "?"): \(down["forward"] ?? "")")
        let backward = try await web.callAsyncJavaScript(Self.readThrough + "const backward=await travel(-1);return {backward,documents};",
            arguments: ["scrolling": true, "step": 0.6], in: nil, contentWorld: .page) as? [String: Any]
        let up = try XCTUnwrap(backward)
        let back = XCTAttachment(data: try JSONSerialization.data(withJSONObject: up, options: [.prettyPrinted, .sortedKeys]), uniformTypeIdentifier: "public.json")
        back.name = "Local book backward trace"; back.lifetime = .keepAlways; add(back)
        await snapshot("Local book back at its first page")
        XCTAssertEqual((up["backward"] as? [String: Any])?["index"] as? Int, 0, "Did not get back to the first page: \(up)")
    }

    /// A cover followed by pages shorter than the screen (title page, dedication, a part
    /// title). Moving a part of a screen at a time, as a finger does, must carry the reader
    /// through every one of them to the end of the book and back to the cover.
    func testChaptersShorterThanTheScreenCanBeReadThroughAndBackInBothFlows() async throws {
        let (book, url) = try prepare("ShortChapters.epub", format: .epub, fixtures: true)
        let travel = Self.readThrough
        for (scrolling, size) in [(true, 19.0), (true, 12.0), (true, 32.0), (false, 19.0)] {
            var prefs = preferences; prefs.scrolling = scrolling; prefs.fontSize = size
            let model = try show(book, url: url, locator: "section:0", readerPreferences: prefs)
            try await waitUntil { model.isReady || model.error != nil }
            XCTAssertNil(model.error)
            let web = try XCTUnwrap(model.webView), context = "scrolling=\(scrolling), size=\(size)"
            let result = try await web.callAsyncJavaScript(travel + """
                const opened=active(),forward=await travel(1),backward=await travel(-1);
                return {opened,forward,backward,last,documents};
                """, arguments: ["scrolling": scrolling], in: nil, contentWorld: .page) as? [String: Any]
            let metrics = try XCTUnwrap(result), last = try XCTUnwrap(metrics["last"] as? Int)
            let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: metrics), uniformTypeIdentifier: "public.json")
            attachment.name = "Short chapters trace \(context)"; attachment.lifetime = .keepAlways; add(attachment)
            let forward = try XCTUnwrap(metrics["forward"] as? [String: Any]), backward = try XCTUnwrap(metrics["backward"] as? [String: Any])
            XCTAssertEqual(metrics["opened"] as? Int, 0, context)
            XCTAssertEqual(forward["index"] as? Int, last, "Stopped before the end of the book: \(context), \(metrics)")
            XCTAssertTrue((forward["text"] as? String)?.contains("Colophon: the last page.") == true, "\(context), \(forward)")
            let down = try XCTUnwrap(forward["seen"] as? [Int]), up = try XCTUnwrap(backward["seen"] as? [Int])
            XCTAssertEqual(down, down.sorted(), "Went back while moving forward: \(context)")
            XCTAssertEqual(Set(down).count, down.count, context)
            XCTAssertEqual(backward["index"] as? Int, 0, "Stopped before the cover: \(context), \(metrics)")
            if scrolling { XCTAssertEqual(backward["start"] as? Double ?? -1, 0, accuracy: 1, "Not at the top of the cover: \(context)") }
            XCTAssertEqual(up, up.sorted(by: >), "Went forward while moving back: \(context)")
            // Short chapters may bring one more chapter along; the book is still never loaded whole.
            XCTAssertLessThanOrEqual(metrics["documents"] as? Int ?? 99, scrolling ? 5 : 1, context)
            XCTAssertLessThan(metrics["documents"] as? Int ?? 99, last + 1, context)
            let image: UIImage? = await withCheckedContinuation { continuation in web.takeSnapshot(with: nil) { image, _ in continuation.resume(returning: image) } }
            if let image { let shot = XCTAttachment(image: image); shot.name = "Short chapters back at the cover \(context)"; shot.lifetime = .keepAlways; add(shot) }
            // Save a place inside a short chapter, reopen there, and read on to the end.
            let before = model.locator
            _ = try await web.callAsyncJavaScript("await document.querySelector('foliate-view').goTo(4)", arguments: [:], in: nil, contentWorld: .page)
            try await waitUntil { model.locator != before }
            try await Task.sleep(for: .milliseconds(400))
            let locator = model.locator
            model.webView?.stopLoading(); window?.isHidden = true; window = nil
            let reopened = try show(book, url: url, locator: locator, readerPreferences: prefs)
            try await waitUntil { reopened.isReady || reopened.error != nil }
            XCTAssertNil(reopened.error)
            let again = try XCTUnwrap(reopened.webView)
            // Restored means the saved line is on screen. A place saved by a chapter jump can
            // start at the heading element itself, which the text-range comparison in
            // isLocationVisible places just before the visible text, so Scroll is also measured.
            let shown = try await again.callAsyncJavaScript(travel + """
                const target=view.resolveCFI(saved),doc=r.getContents().find(c=>c.index===target.index)?.doc,range=doc&&target.anchor(doc);
                const line=range&&[...range.getClientRects()].find(rect=>rect.height>0),frame=doc?.defaultView.frameElement.getBoundingClientRect(),host=container().getBoundingClientRect();
                return {strict:window.Leaf.isLocationVisible(saved)===true,current:view.lastLocation?.cfi??null,index:active()??-1,screen:Math.round(host.height),
                    top:line&&frame?Math.round(frame.top+line.top-host.top):-1,bottom:line&&frame?Math.round(frame.top+line.bottom-host.top):-1};
                """, arguments: ["scrolling": scrolling, "saved": locator], in: nil, contentWorld: .page) as? [String: Any]
            let restored = try XCTUnwrap(shown), top = restored["top"] as? Double ?? -1, bottom = restored["bottom"] as? Double ?? -1
            let onScreen = scrolling && top >= 0 && bottom > top && bottom <= (restored["screen"] as? Double ?? 0)
            XCTAssertTrue(restored["strict"] as? Bool == true || onScreen, "Saved place is not on screen: \(context), locator=\(locator), \(restored)")
            XCTAssertEqual(restored["index"] as? Int, 4, "Reopened in another chapter: \(context), \(restored)")
            let onward = try await again.callAsyncJavaScript(travel + "const opened=active(),forward=await travel(1);return {opened,forward,last};",
                arguments: ["scrolling": scrolling], in: nil, contentWorld: .page) as? [String: Any]
            let rest = try XCTUnwrap(onward)
            XCTAssertEqual((rest["forward"] as? [String: Any])?["index"] as? Int, last, "Reopened in a short chapter and stopped early: \(context), \(rest)")
            reopened.webView?.stopLoading(); window?.isHidden = true; window = nil
        }
    }
    func testScrollRestoresCFIStartingAtAZeroWidthLineBreak() async throws {
        let (book,url)=try prepare("The Art of Noticing.epub",format:.epub)
        var prefs=preferences;prefs.scrolling=true
        let model=try show(book,url:url,readerPreferences:prefs)
        try await assertOpened(model,contains:"attention")
        let result=try await model.webView?.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view');await view.goTo(1);
            const doc=view.renderer.getContents()[0].doc,walker=doc.createTreeWalker(doc.body,NodeFilter.SHOW_TEXT);
            for(let node=walker.nextNode();node;node=walker.nextNode())for(let offset=1;offset<node.length-1;offset++){
                const point=doc.createRange();point.setStart(node,offset);point.setEnd(node,offset+1);
                const rect=point.getClientRects()[0];
                if(!rect||rect.width!==0||rect.height<=0)continue;
                const next=doc.createRange();next.setStart(node,offset+1);next.setEnd(node,offset+2);
                const following=next.getClientRects()[0];
                if(!following||following.width<=0||following.top<rect.top+rect.height/2)continue;
                point.setEnd(node,Math.min(node.length,offset+60));
                return {locator:view.getCFI(1,point),text:point.toString()};
            }
            throw new Error('Fixture has no zero-width line-break CFI');
            """,arguments:[:],in:nil,contentWorld:.page)
        let state=try XCTUnwrap(result as? [String:String]),locator=try XCTUnwrap(state["locator"])
        model.webView?.stopLoading();window?.isHidden=true;window=nil
        let reopened=try show(book,url:url,locator:locator,readerPreferences:prefs)
        try await waitUntil {reopened.isReady||reopened.error != nil}
        XCTAssertNil(reopened.error)
        let encoded=String(decoding:try JSONEncoder().encode(locator),as:UTF8.self)
        let restored=try await reopened.webView?.evaluateJavaScript("""
            (()=>{const view=document.querySelector('foliate-view'),target=view.resolveCFI(\(encoded)),doc=view.renderer.getContents().find(c=>c.index===target.index).doc,range=target.anchor(doc),rect=range.getClientRects()[0];
            return {visible:window.Leaf.isLocationVisible(\(encoded)),text:range.toString(),width:rect.width,top:rect.top+doc.defaultView.frameElement.getBoundingClientRect().top};})()
            """) as? [String:Any]
        XCTAssertEqual(restored?["visible"] as? Bool,true,"\(restored ?? [:])")
        XCTAssertEqual(restored?["text"] as? String,state["text"])
        XCTAssertEqual(restored?["width"] as? Double,0)
        XCTAssertGreaterThanOrEqual(restored?["top"] as? Double ?? -999,0)
    }

    func testHeadingRangeCFIRestoresInBothFlows() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        // The first visible range starts at an element boundary, not a text offset.
        let locator = "epubcfi(/6/2!/4,/2,/8/1:243)"
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, locator: locator, readerPreferences: prefs)
            try await waitUntil { model.isReady || model.error != nil }
            let state = try await model.webView?.evaluateJavaScript("""
                JSON.stringify({ready:document.readyState,leaf:!!window.Leaf,
                  view:!!document.querySelector('foliate-view'),
                  contents:document.querySelector('foliate-view')?.renderer?.getContents()?.map(c=>({index:c.index,text:c.doc.body?.textContent.slice(0,100)})),
                  visible:window.Leaf?.isLocationVisible('epubcfi(/6/2!/4,/2,/8/1:243)')})
                """) as? String
            let attachment = XCTAttachment(string: state ?? "No JavaScript state")
            attachment.name = "Heading CFI restore scrolling=\(scrolling)"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertTrue(model.isReady, state ?? "")
            XCTAssertNil(model.error)
            let visible = try await model.webView?.evaluateJavaScript("window.Leaf.isLocationVisible('epubcfi(/6/2!/4,/2,/8/1:243)')") as? Bool
            XCTAssertEqual(visible, true, state ?? "")
            model.webView?.stopLoading(); window?.isHidden = true; window = nil
        }
    }
    func testFictionBookRenders() async throws {
        let (book, url) = try prepare("A Short History of Stars.fb2", format: .fb2)
        try await assertOpened(show(book, url: url), contains: "light")
    }
    func testDiskByteRangesRejectInvalidAndOverflowingRequests() {
        XCTAssertEqual(ReaderAssetHandler.byteRange("bytes=0-9", size: 100), 0..<10)
        XCTAssertEqual(ReaderAssetHandler.byteRange("bytes=95-999", size: 100), 95..<100)
        XCTAssertEqual(ReaderAssetHandler.byteRange("bytes=50-", size: 100), 50..<100)
        XCTAssertEqual(ReaderAssetHandler.byteRange("bytes=-5", size: 100), 95..<100)
        XCTAssertEqual(ReaderAssetHandler.byteRange("bytes=-999", size: 100), 0..<100)
        for header in ["bytes=100-", "bytes=5-4", "bytes=-0", "bytes=-", "bytes=0-1,3-4", "bytes=+1-2", "bytes=0-9999999999999999999999999", "items=0-1"] {
            XCTAssertNil(ReaderAssetHandler.byteRange(header, size: 100), header)
        }
        XCTAssertNil(ReaderAssetHandler.byteRange("bytes=0-1", size: 0))
    }
    func testNativeDiskDeliveryIsChunkedAndStopsAfterCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("book.epub")
        try Data(repeating: 7, count: 1024 * 1024).write(to: file)
        let handler = ReaderAssetHandler(bookURL: file, format: .epub, assets: root)
        let web = WKWebView()
        var request = URLRequest(url: URL(string: "leaf-reader://reader/book")!)
        request.setValue("bytes=100-300099", forHTTPHeaderField: "Range")
        let ranged = MemorySchemeTask(request: request)
        handler.webView(web, start: ranged)
        try await waitUntil { ranged.finished || ranged.error != nil }
        XCTAssertNil(ranged.error)
        XCTAssertEqual(ranged.response?.statusCode, 206)
        XCTAssertEqual(ranged.response?.value(forHTTPHeaderField: "Content-Range"), "bytes 100-300099/1048576")
        XCTAssertEqual(ranged.received, 300000)
        XCTAssertLessThanOrEqual(ranged.largestChunk, 64 * 1024)
        let cancelled = MemorySchemeTask(request: URLRequest(url: request.url!))
        cancelled.onChunk = { handler.webView(web, stop: cancelled) }
        handler.webView(web, start: cancelled)
        try await waitUntil { cancelled.received > 0 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(cancelled.received, 64 * 1024)
        XCTAssertFalse(cancelled.finished)
        XCTAssertNil(cancelled.error)
        cancelled.onChunk = nil
    }
    func testEPUBResourcesStayBoundedAcrossManyChapterChanges() async throws {
        let (book, url) = try prepare("MemoryStress.epub", format: .epub, fixtures: true)
        let model = try show(book, url: url)
        try await waitUntil { model.isReady || model.error != nil }
        XCTAssertNil(model.error)
        let web = try XCTUnwrap(model.webView)
        let result = try await web.callAsyncJavaScript("""
            const active = new Map(); let peakCount = 0, peakBytes = 0, requests = 0, largestRead = 0;
            let nonRangeReads = 0, heads = 0;
            const create = URL.createObjectURL.bind(URL), revoke = URL.revokeObjectURL.bind(URL);
            const fetchOriginal = window.fetch.bind(window);
            URL.createObjectURL = blob => {
                const url = create(blob); active.set(url, blob.size);
                peakCount = Math.max(peakCount, active.size);
                peakBytes = Math.max(peakBytes, [...active.values()].reduce((a,b) => a+b, 0));
                return url;
            };
            URL.revokeObjectURL = url => { active.delete(url); revoke(url); };
            window.fetch = async (url, options) => {
                const response = await fetchOriginal(url, options);
                if (String(url).endsWith('/book')) {
                    if (options?.method === 'HEAD') heads++;
                    else {
                        requests++;
                        if (!options?.headers?.Range) nonRangeReads++;
                        largestRead = Math.max(largestRead, Number(response.headers.get('Content-Length')));
                    }
                }
                return response;
            };
            try {
                await window.Leaf.open(config);
                const view = document.querySelector('foliate-view');
                const count = view.book.sections.length;
                let maxDocuments = 0;
                for (let n = 0; n < 160; n++) {
                    await view.goTo((n * 37) % count);
                    maxDocuments = Math.max(maxDocuments, view.renderer.getContents().length);
                    if (n % 20 === 0) await new Promise(resolve => setTimeout(resolve, 10));
                }
                const finalCount = active.size;
                window.Leaf.close();
                return {count, heads, requests, nonRangeReads, largestRead, peakCount, peakBytes,
                    finalCount, afterClose:active.size, maxDocuments};
            } finally {
                window.fetch = fetchOriginal; URL.createObjectURL = create; URL.revokeObjectURL = revoke;
            }
            """, arguments: ["config": ["name": "MemoryStress.epub", "format": "epub", "locator": "", "preferences": preferences.payload]], in: nil, contentWorld: .page)
        let metrics = try XCTUnwrap(result as? [String: Int])
        XCTAssertGreaterThanOrEqual(metrics["count"] ?? 0, 128)
        XCTAssertEqual(metrics["heads"], 1)
        XCTAssertGreaterThan(metrics["requests"] ?? 0, 160)
        XCTAssertEqual(metrics["nonRangeReads"], 0)
        XCTAssertLessThanOrEqual(metrics["largestRead"] ?? .max, 256 * 1024)
        XCTAssertLessThanOrEqual(metrics["peakCount"] ?? .max, 16)
        XCTAssertLessThanOrEqual(metrics["peakBytes"] ?? .max, 16 * 1024 * 1024)
        XCTAssertLessThanOrEqual(metrics["finalCount"] ?? .max, 8)
        XCTAssertEqual(metrics["afterClose"], 0)
        XCTAssertEqual(metrics["maxDocuments"], 1)
        let attachment = XCTAttachment(data: try JSONEncoder().encode(metrics), uniformTypeIdentifier: "public.json")
        attachment.name = "160 chapter changes and released resources"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testRendererTerminationRestoresPassageAndLimitsRecoveryLoops() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "attention")
        model.send("seek", value: 0.55)
        try await waitUntil { model.fraction > 0.4 }
        let locator = model.locator, oldID = model.reloadID
        let oldWeb = try XCTUnwrap(model.webView)
        let now = Date()
        model.webProcessTerminated(oldWeb, now: now)
        XCTAssertNotEqual(model.reloadID, oldID)
        XCTAssertFalse(model.isReady)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.locator, locator)
        // Rebuild the surface as ReaderView's reloadID does in production.
        window?.rootViewController = UIHostingController(rootView: WebBookSurface(model: model, url: url, preferences: preferences))
        try await waitUntil { model.isReady || model.error != nil }
        XCTAssertNil(model.error)
        let encoded = String(decoding: try JSONEncoder().encode(locator), as: UTF8.self)
        let visible = try await model.webView?.evaluateJavaScript("window.Leaf.isLocationVisible(\(encoded))") as? Bool
        XCTAssertEqual(visible, true)
        let restoredID = model.reloadID
        model.webProcessTerminated(oldWeb, now: now.addingTimeInterval(1))
        XCTAssertEqual(model.reloadID, restoredID) // Ignore callbacks from a discarded surface.
        model.webProcessTerminated(try XCTUnwrap(model.webView), now: now.addingTimeInterval(2))
        XCTAssertEqual(model.reloadID, restoredID)
        XCTAssertTrue(model.error?.contains("renderer stopped") == true)
        XCTAssertFalse(model.error?.contains("memory") == true)
    }
    func testSelectionCleanupStillClosesBookAfterNativeBridgeIsDetached() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "attention")
        let web = try XCTUnwrap(model.webView)
        web.configuration.userContentController.removeScriptMessageHandler(forName: "leaf")
        let closed = try await web.evaluateJavaScript("window.Leaf.close(); document.querySelector('foliate-view') === null") as? Bool
        XCTAssertEqual(closed, true, "Selection notifications must not interrupt releasing a book after its message handler is removed")
    }
    func testClosingReaderReleasesNativeWebView() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "attention")
        weak let closedView = model.webView
        XCTAssertNotNil(closedView)
        window?.rootViewController = nil
        try await waitUntil({ closedView == nil }, timeout: 10)
        XCTAssertNil(model.webView)
    }
    func testChatContextUsesVisiblePassageOrSelectionWithoutMovingTheBook() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        _ = try await waitForLayout(model, preferences: preferences)
        let web = try XCTUnwrap(model.webView)
        let location = model.locator
        let visible = try await web.evaluateJavaScript("document.querySelector('foliate-view').lastLocation.range.toString()") as? String
        let whole = try await web.evaluateJavaScript("window.Leaf.visibleText()") as? String
        let snapshot = try await model.readingChatContext()
        let context = try XCTUnwrap(snapshot)
        XCTAssertFalse(context.isEmpty)
        XCTAssertEqual(context.text, String((visible ?? "").prefix(ReadingContextLimits.capture.characters)))
        XCTAssertLessThan(context.text.count, (whole ?? "").count)
        XCTAssertEqual(context.locator, location)
        XCTAssertEqual(context.source, "page")
        let selected = try await web.evaluateJavaScript("""
            (() => {
                const doc = document.querySelector('foliate-view').renderer.getContents()[0].doc;
                const range = doc.createRange(); range.selectNodeContents(doc.querySelector('p'));
                const selection = doc.getSelection(); selection.removeAllRanges(); selection.addRange(range);
                return selection.toString();
            })()
            """) as? String
        let selectedSnapshot = try await model.readingChatContext()
        let selection = try XCTUnwrap(selectedSnapshot)
        XCTAssertEqual(selection.source, "selection")
        XCTAssertEqual(selection.text, selected)
        try await waitUntil { model.selectedReadingContext()?.text == selected }
        model.askAboutSelection(.explain, context: try XCTUnwrap(model.selectedReadingContext()))
        _ = try await web.evaluateJavaScript("document.querySelector('foliate-view').renderer.getContents()[0].doc.getSelection().removeAllRanges()")
        try await waitUntil { model.selectedReadingContext() == nil }
        XCTAssertEqual(model.selectionRequest?.context.text, selected, "The menu action keeps a stable selection snapshot")
        XCTAssertEqual(model.locator, location)
    }
    func testHighlightsKeepExactCFITextAndGeometryAtEverySizeInBothFlows() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        _ = try await waitForLayout(model, preferences: preferences)
        let web = try XCTUnwrap(model.webView)
        _ = try await web.evaluateJavaScript("""
            (() => {
                const {doc} = document.querySelector('foliate-view').renderer.getContents()[0];
                const node = doc.querySelector('p').firstChild, range = doc.createRange();
                range.setStart(node, 3); range.setEnd(node, 24);
                const selected = doc.getSelection(); selected.removeAllRanges(); selected.addRange(range);
            })()
            """)
        try await waitUntil { model.selectedAnnotationSelection() != nil }
        let selection = try XCTUnwrap(model.selectedAnnotationSelection()), before = model.locator
        model.annotateSelection(.highlight, selection: selection)
        let annotation = try XCTUnwrap(store?.book(book.id)?.annotations.first)
        let result = try await web.callAsyncJavaScript("""
            const view = document.querySelector('foliate-view'), sleep = ms => new Promise(r => setTimeout(r, ms));
            const originalText = view.renderer.getContents()[0].doc.body.textContent, rows = [];
            const speech=await window.Leaf.readAloudChunk({locator:anchor});
            await window.Leaf.setSpokenRange({passage:speech,locator:speech.locator,location:0,length:6,follow:false});
            for (const [variant, font] of ['Georgia', 'Palatino', 'System'].entries()) {
              for (const scrolling of [false, true]) {
                for (let size = 12; size <= 32; size++) {
                    window.Leaf.applyPreferences({...base, scrolling, fontSize:size, font,
                        horizontalMargin:[12,20,36][variant], background:['#FFFFFF','#F4EDDD','#17232E'][variant],
                        foreground:['#263440','#493F30','#D7DEE4'][variant], colorScheme:variant === 2 ? 'dark' : 'light'});
                    await sleep(160);
                    const content = view.renderer.getContents().find(c => c.index === view.resolveCFI(anchor).index);
                    const range = view.resolveCFI(anchor).anchor(content.doc);
                    const actual = [...content.overlayer.element.querySelectorAll(`[data-leaf-highlight="${id}"] rect`)];
                    const expected = [...range.getClientRects()];
                    const sameBounds = actual.length === expected.length && actual.every((rect, i) =>
                        ['x','y','width','height'].every((name,j) => Math.abs(Number(rect.getAttribute(name)) - expected[i][['left','top','width','height'][j]]) < 0.75));
                    const spokenRange=view.resolveCFI(speech.segments[0].locator).anchor(content.doc);
                    spokenRange.setEnd(spokenRange.startContainer,spokenRange.startOffset+6);
                    const seed=spokenRange.getClientRects()[0],all=content.doc.createRange();all.selectNodeContents(spokenRange.startContainer);
                    const fragments=[...all.getClientRects()].filter(r=>Math.abs(r.top-seed.top)<1&&r.left<=seed.right&&r.right>=seed.left);
                    const expectedLine=fragments[0],spokenActual=[...content.overlayer.element.querySelectorAll('[data-leaf-spoken-line] rect')];
                    const spokenBounds=!!expectedLine&&spokenActual.length===1&&
                        ['x','y','width','height'].every((name,j)=>Math.abs(Number(spokenActual[0].getAttribute(name))-expectedLine[['left','top','width','height'][j]])<0.75);
                    rows.push({font, scrolling, size, quote:range.toString() === quote,
                        text:content.doc.body.textContent === originalText, sameBounds, spokenBounds, rectangles:actual.length});
                }
              }
            }
            return rows;
            """, arguments: ["base": preferences.payload, "anchor": annotation.locator, "id": annotation.id.uuidString, "quote": selection.text], in: nil, contentWorld: .page)
        let rows = try XCTUnwrap(result as? [[String: Any]])
        XCTAssertEqual(rows.count, 126)
        for row in rows {
            XCTAssertEqual(row["quote"] as? Bool, true, "\(row)")
            XCTAssertEqual(row["text"] as? Bool, true, "\(row)")
            XCTAssertEqual(row["sameBounds"] as? Bool, true, "\(row)")
            XCTAssertEqual(row["spokenBounds"] as? Bool, true, "\(row)")
            XCTAssertGreaterThan(row["rectangles"] as? Int ?? 0, 0, "\(row)")
        }
        XCTAssertFalse(before.isEmpty)
        XCTAssertEqual(store?.book(book.id)?.annotations.first?.locator, selection.locator)
        XCTAssertNil(model.error)
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: rows), uniformTypeIdentifier: "public.json")
        attachment.name = "126 exact highlight ranges across fonts sizes themes margins and flows"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testHighlightsAndNotesRestoreAcrossLazyChaptersAndReaderReopenInBothFlows() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "attention")
            let web = try XCTUnwrap(model.webView)
            _ = try await web.evaluateJavaScript("""
                (() => { const {doc} = document.querySelector('foliate-view').renderer.getContents()[0];
                    const range = doc.createRange(); range.selectNodeContents(doc.querySelector('p'));
                    const selection = doc.getSelection(); selection.removeAllRanges(); selection.addRange(range); })()
                """)
            try await waitUntil { model.selectedAnnotationSelection() != nil }
            let selection = try XCTUnwrap(model.selectedAnnotationSelection())
            model.annotateSelection(.note, selection: selection)
            var saved = try XCTUnwrap(model.annotationDraft); saved.note = "A note that survives closing the book"; saved.color = .green
            try model.saveAnnotation(saved); model.annotationDraft = nil
            let state = try await web.callAsyncJavaScript("""
                const view = document.querySelector('foliate-view'), sleep = ms => new Promise(r => setTimeout(r, ms));
                const initialDocuments = view.renderer.getContents().length;
                const unloaded = view.getCFI(view.book.sections.length - 1);
                await window.Leaf.setAnnotations({items:[...items, {id:'unloaded-test',value:unloaded,color:'#F2C94C'}]});
                const noExtraLoads = view.renderer.getContents().length === initialDocuments;
                await window.Leaf.setAnnotations({items});
                await view.goTo(1); await sleep(180); await view.goTo(anchor); await sleep(180);
                const content = view.renderer.getContents().find(c => c.index === view.resolveCFI(anchor).index);
                return {noExtraLoads, documents:view.renderer.getContents().length,
                    exact: view.resolveCFI(anchor).anchor(content.doc).toString() === quote,
                    rendered: content.overlayer.element.querySelectorAll('[data-leaf-highlight]').length};
                """, arguments: ["items": [saved.webPayload], "anchor": saved.locator, "quote": saved.text], in: nil, contentWorld: .page)
            let values = try XCTUnwrap(state as? [String: Any])
            XCTAssertEqual(values["noExtraLoads"] as? Bool, true)
            XCTAssertLessThanOrEqual(values["documents"] as? Int ?? 100, 3)
            XCTAssertEqual(values["exact"] as? Bool, true)
            XCTAssertEqual(values["rendered"] as? Int, 1)
            model.webView?.stopLoading(); window?.isHidden = true; window = nil
            let reopened = try show(book, url: url, locator: saved.locator, readerPreferences: prefs)
            try await waitUntil { reopened.isReady || reopened.error != nil }
            let encoded = String(decoding: try JSONEncoder().encode(saved.locator), as: UTF8.self)
            let visible = try await reopened.webView?.evaluateJavaScript("window.Leaf.isLocationVisible(\(encoded))") as? Bool
            XCTAssertEqual(visible, true)
            XCTAssertEqual(store?.book(book.id)?.annotations.first?.note, saved.note)
            try reopened.removeAnnotation(saved.id)
            let removed = try await reopened.webView?.callAsyncJavaScript("await new Promise(r=>setTimeout(r,150)); return document.querySelector('foliate-view').renderer.getContents().every(c=>!c.overlayer?.element.querySelector('[data-leaf-highlight]'));", arguments: [:], in: nil, contentWorld: .page) as? Bool
            XCTAssertEqual(removed, true)
            reopened.webView?.stopLoading(); window?.isHidden = true; window = nil
        }
    }
    func testPDFChatContextUsesCurrentPageAndSelection() async throws {
        let (book, url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
        self.model = model
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        model.configurePDF(view, url: url)
        model.send("navigate", value: "pdf:2"); model.pdfPageChanged()
        let page = try XCTUnwrap(view.currentPage)
        let snapshot = try await model.readingChatContext()
        let context = try XCTUnwrap(snapshot)
        XCTAssertEqual(context.text, String((page.string ?? "").prefix(ReadingContextLimits.capture.characters)))
        XCTAssertEqual(context.locator, "pdf:2")
        let pageText = (page.string ?? "") as NSString
        view.currentSelection = page.selection(for: NSRange(location: min(20, pageText.length / 2), length: min(8, pageText.length / 2)))
        let selectedSnapshot = try await model.readingChatContext()
        let selection = try XCTUnwrap(selectedSnapshot)
        XCTAssertEqual(selection.source, "selection")
        XCTAssertFalse(selection.isEmpty)
        XCTAssertFalse((selection.precedingText ?? "").isEmpty)
        XCTAssertNotNil(selection.progress)
        XCTAssertEqual(model.selectedReadingContext()?.text, selection.text)
        try await waitUntil { model.liveSelection == selection }
        view.clearSelection()
        XCTAssertNil(model.selectedReadingContext())
        try await waitUntil { model.liveSelection == nil }
    }
    func testPDFAgentSearchStopsAtSelectedPositionAndPreservesReaderState() async throws {
        let (book, url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
        self.model = model
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        model.configurePDF(view, url: url); model.send("navigate", value: "pdf:2"); model.pdfPageChanged()
        let page = try XCTUnwrap(view.currentPage), place = model.locator
        let context = ReadingChatContext(title: book.title, author: book.author, chapter: "Page 3", text: "the", source: "selection", locator: PDFLocator.position(page: 2, offset: 0), progress: model.fraction)
        let agentBook = try await model.readingAgentBook(for: context)
        let agent = try XCTUnwrap(agentBook)
        let coverage = try await agent.index.prepare(through: agent.boundary, deadline: .distantFuture)
        XCTAssertEqual(coverage.eligible, 3)
        let hits = agent.index.search(["the"], within: agent.boundary, limit: 10).hits
        XCTAssertFalse(hits.isEmpty)
        XCTAssertTrue(hits.allSatisfy { $0.section < 2 }, "Nothing from the selected page onward")
        XCTAssertEqual(model.locator, place); XCTAssertTrue(view.currentPage === page)
    }
    func testClosingPDFChatClearsNativeSelectionButKeepsQuote() async throws {
        let (book, url) = try prepare("Notes from the Coast.pdf", format:.pdf)
        let model = ReaderModel(bookID:book.id,library:try XCTUnwrap(store),initialLocator:nil)
        self.model = model
        let view = PDFView(frame:CGRect(x:0,y:0,width:390,height:700))
        model.configurePDF(view,url:url)
        let page = try XCTUnwrap(view.currentPage)
        view.currentSelection = page.selection(for:page.bounds(for:.cropBox))
        try await waitUntil { model.liveSelection != nil }
        let chat = ReaderChatSession()
        chat.attachLiveSelection(model.liveSelection,chatIsPresented:true)
        let quote = chat.selectedContext
        let tap = CenteredReaderTestTap();view.addGestureRecognizer(tap)
        let coordinator = PDFBookSurface.Coordinator(model)
        model.clearNativeSelection()
        try await waitUntil { model.liveSelection == nil }
        chat.attachLiveSelection(model.liveSelection,chatIsPresented:false)
        XCTAssertNil(view.currentSelection)
        XCTAssertFalse(model.controlsVisible)
        XCTAssertEqual(chat.selectedContext,quote,"Clearing PDF selection keeps the saved chat quote")
        coordinator.tapped(tap)
        XCTAssertTrue(model.controlsVisible,"The first center tap after closing chat must show reader controls")
    }
    func testLiveSelectionTracksWebRangeChangesInBothFlowsWithoutMovingPassage() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var value = preferences; value.scrolling = scrolling
            let model = try show(book,url:url,readerPreferences:value)
            try await assertOpened(model,contains:"窗外")
            let web = try XCTUnwrap(model.webView)
            let flow = try await web.evaluateJavaScript("document.querySelector('foliate-view').renderer.getAttribute('flow')") as? String
            XCTAssertEqual(flow,scrolling ? "scrolled" : "paginated")
            let location = model.locator
            for index in 0..<4 {
                let snapshot = try await web.evaluateJavaScript("""
                    (() => {
                        const doc = document.querySelector('foliate-view').renderer.getContents()[0].doc;
                        const paragraphs = doc.querySelectorAll('p');
                        const range = doc.createRange();
                        if (\(index) === 1) { range.setStart(paragraphs[0].firstChild,5); range.setEnd(paragraphs[0].firstChild,20); }
                        else if (\(index) === 3) { range.setStart(paragraphs[0],0); range.setEnd(paragraphs[1].firstChild,12); }
                        else range.selectNodeContents(paragraphs[\(index) === 2 ? 1 : 0]);
                        const selection = doc.getSelection(); selection.removeAllRanges(); selection.addRange(range);
                        return { selectedText:selection.toString(), rangeText:range.toString() };
                    })()
                    """) as? [String:String]
                let selected = try XCTUnwrap(snapshot?["selectedText"])
                try await waitUntil { model.liveSelection?.text == selected }
                XCTAssertEqual(model.liveSelection?.source, "selection")
                let quoteLocator = try XCTUnwrap(model.liveSelection?.locator)
                let encoded = String(decoding:try JSONEncoder().encode(quoteLocator),as:UTF8.self)
                let anchored = try await web.evaluateJavaScript("""
                    (() => {
                        const view = document.querySelector('foliate-view');
                        const resolved = view.resolveCFI(\(encoded));
                        const doc = view.renderer.getContents().find(item => item.index === resolved.index).doc;
                        return resolved.anchor(doc).toString();
                    })()
                    """) as? String
                // Selection.toString() adds visual paragraph breaks that Range.toString()
                // does not. Validate the exact original DOM range as well as quoted text.
                XCTAssertEqual(anchored,snapshot?["rangeText"],"The quote CFI must identify the selected range, not just the viewport")
                XCTAssertEqual(model.locator, location, "Quoting must not navigate or change the viewport")
            }
            _ = try await web.evaluateJavaScript("window.Leaf.clearSelection()")
            try await waitUntil { model.liveSelection == nil }
            model.webView?.stopLoading();window?.isHidden = true;window = nil
        }
    }
    func testMultilineQuotePreviewShowsFollowingParagraphInBothFlows() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            prefs.theme = scrolling ? .night : .paper
            let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
            let chat = ReaderChatSession()
            let state = QuotePreviewTestState()
            try showQuotePreview(model, book: book, url: url, preferences: prefs, chat: chat, state: state)
            try await assertOpened(model, contains: "窗外")
            let web = try XCTUnwrap(model.webView)
            let selected = try await web.evaluateJavaScript("""
                (() => {
                    const doc = document.querySelector('foliate-view').renderer.getContents()[0].doc;
                    const [first, next] = doc.querySelectorAll('p');
                    const range = doc.createRange();
                    range.setStart(first.firstChild, first.firstChild.length - 1);
                    range.setEnd(next.firstChild, 16);
                    const selection = doc.getSelection(); selection.removeAllRanges(); selection.addRange(range);
                    return selection.toString();
                })()
                """) as? String
            let raw = try XCTUnwrap(selected)
            XCTAssertTrue(raw.hasPrefix("。\n\n"), "Reproduce a punctuation-only first line followed by a blank line")
            try await waitUntil { chat.selectedContext?.text == raw }
            XCTAssertTrue(chat.selectedContext?.previewText.hasPrefix("。 第2段。午后的阳光") == true)
            let location = model.locator
            try await captureQuotePreview(scrolling ? "Scroll Night" : "Pages Paper", chat: chat, state: state)
            XCTAssertEqual(model.locator, location, "Quote presentation must not navigate the book")
            XCTAssertEqual(chat.selectedContext?.text, raw, "Presentation must keep the exact selected range text")
            XCTAssertEqual(chat.draft, "为什么这么说？")
            model.webView?.stopLoading(); window?.isHidden = true; window = nil
        }
    }
    func testMultilineQuotePreviewInRenderedPDF() async throws {
        let (book, url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
        let chat = ReaderChatSession(), state = QuotePreviewTestState()
        try showQuotePreview(model, book: book, url: url, preferences: preferences, chat: chat, state: state)
        try await waitUntil { model.isReady && model.pdfView?.document != nil }
        let pdf = try XCTUnwrap(model.pdfView), page = try XCTUnwrap(pdf.document?.page(at: 1))
        pdf.go(to: page)
        let rawPage = try XCTUnwrap(page.string) as NSString
        let start = rawPage.range(of: ".").location
        XCTAssertNotEqual(start, NSNotFound)
        let selection = try XCTUnwrap(page.selection(for: NSRange(location: start, length: min(230, rawPage.length - start))))
        pdf.setCurrentSelection(selection, animate: false)
        let raw = try XCTUnwrap(selection.string)
        try await waitUntil { chat.selectedContext?.text == raw }
        XCTAssertFalse(chat.selectedContext?.previewText.contains("\n") ?? true)
        let location = model.locator
        try await captureQuotePreview("PDF Day", chat: chat, state: state)
        XCTAssertEqual(model.locator, location)
        XCTAssertEqual(chat.selectedContext?.text, raw)
        XCTAssertEqual(chat.draft, "为什么这么说？")
    }
    private func showQuotePreview(_ model: ReaderModel, book: Book, url: URL, preferences: ReaderPreferences,
                                  chat: ReaderChatSession, state: QuotePreviewTestState) throws {
        self.model = model
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "quote-preview-\(UUID())"))
        let settings = AISettingsStore(defaults: defaults)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        chat.draft = "为什么这么说？"
        window.rootViewController = UIHostingController(rootView: QuotePreviewReaderHarness(model: model, chat: chat, state: state,
            url: url, format: book.format, preferences: preferences).environmentObject(settings))
        window.makeKeyAndVisible(); self.window = window
    }
    private func captureQuotePreview(_ name: String, chat: ReaderChatSession, state: QuotePreviewTestState) async throws {
        for (size, composing) in [(CGSize(width: 390, height: 720), false), (CGSize(width: 720, height: 390), false),
                                  (CGSize(width: 390, height: 720), true)] {
            window?.frame.size = size; state.composing = composing
            try await Task.sleep(for: .milliseconds(250))
            let window = try XCTUnwrap(window)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let attachment = XCTAttachment(image: image)
            attachment.name = name + (composing ? " composing-header preview" : size.width > size.height ? " landscape preview" : " portrait preview")
            attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertFalse(chat.selectedContext?.previewText.contains("\n") ?? true)
        }
    }
    func testTouchStopsSlowAndFastNativeMotionInRenderedBooks() async throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Native scroll-animation state requires iOS 17.4") }
        var trace: [[String: Any]] = []
        // Pages lifts its overflow:hidden viewport in JavaScript, without native
        // inertia. Its stop/stationary tap behavior is covered separately below.
        for flow in ["Scroll", "PDF"] {
            let (book, url) = try prepare(flow == "PDF" ? "Notes from the Coast.pdf" : "Density.html",
                                          format: flow == "PDF" ? .pdf : .html, fixtures: flow != "PDF")
            let surface: UIView
            let accepts: (UITapGestureRecognizer, UITouch) -> Bool
            if flow == "PDF" {
                let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil); self.model = model
                let pdf = ReaderPDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 720))
                pdf.autoScales = true; pdf.displayMode = .singlePageContinuous; pdf.displayDirection = .vertical
                model.configurePDF(pdf, url: url)
                let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
                let window = UIWindow(windowScene: scene), controller = UIViewController(); window.rootViewController = controller
                controller.view.addSubview(pdf); window.makeKeyAndVisible(); self.window = window
                pdf.frame = controller.view.bounds; pdf.layoutIfNeeded(); surface = pdf
                let coordinator = PDFBookSurface.Coordinator(model)
                accepts = { coordinator.gestureRecognizer($0, shouldReceive: $1) }
            } else {
                var prefs = preferences; prefs.scrolling = flow == "Scroll"
                let model = try show(book, url: url, readerPreferences: prefs)
                try await assertOpened(model, contains: "窗外")
                surface = try XCTUnwrap(model.webView)
                let coordinator = WebBookSurface.Coordinator(model)
                accepts = { coordinator.gestureRecognizer($0, shouldReceive: $1) }
            }
            try await Task.sleep(for: .milliseconds(350))
            func scrollViews(_ view: UIView) -> [UIScrollView] {
                ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
            }
            let native = scrollViews(surface)
            let hierarchy = native.map { scroll -> [String: Any] in
                ["type": String(describing: type(of: scroll)), "enabled": scroll.isScrollEnabled,
                 "height": scroll.bounds.height, "contentHeight": scroll.contentSize.height]
            }
            let diagnostic = XCTAttachment(data: try JSONSerialization.data(withJSONObject: hierarchy), uniformTypeIdentifier: "public.json")
            diagnostic.name = flow + " native book scroll viewports"; diagnostic.lifetime = .keepAlways; add(diagnostic)
            let candidates = native.filter {
                $0.isScrollEnabled && $0.bounds.height > 100 && $0.contentSize.height - $0.bounds.height > 100
            }
            let scroll = try XCTUnwrap(candidates.max { $0.bounds.height < $1.bounds.height }, "A real \(flow) book scroll viewport must exist")
            let maximum = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            let baseline = maximum / 2
            let tap = UITapGestureRecognizer(), doubleTap = UITapGestureRecognizer(); doubleTap.numberOfTapsRequired = 2
            surface.addGestureRecognizer(tap); surface.addGestureRecognizer(doubleTap)
            for distance: CGFloat in [24, -24, min(180, maximum / 3), -min(180, maximum / 3)] {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: baseline), animated: false)
                let start = scroll.contentOffset.y
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: start + distance), animated: true)
                try await Task.sleep(for: .milliseconds(60))
                XCTAssertTrue(scroll.isScrollAnimating, "Exercise ongoing motion, not an already settled page")
                XCTAssertFalse(scroll.isDecelerating, "This is the animated-motion path missed by the old deceleration-only check")
                let before = scroll.contentOffset.y
                XCTAssertGreaterThan(abs(before - start), 0.5, "The rendered viewport must actually have moved before the touch")
                let touch = UITouch()
                XCTAssertFalse(accepts(tap, touch), "A moving-book touch stops motion without becoming a reader tap")
                XCTAssertFalse(accepts(doubleTap, touch), "Both recognizers must consume the same stopping touch")
                let stopped = scroll.contentOffset.y
                var samples = [stopped]
                for _ in 0..<8 { try await Task.sleep(for: .milliseconds(40)); samples.append(scroll.contentOffset.y) }
                XCTAssertFalse(scroll.isScrollAnimating)
                XCTAssertLessThanOrEqual((samples.max() ?? stopped) - (samples.min() ?? stopped), 1, "The book must stay at the stopped location")
                XCTAssertEqual(stopped, before, accuracy: 1, "Stopping must not jump the passage")
                XCTAssertTrue(accepts(tap, UITouch()), "The next stationary touch is available immediately")
                // UIKit halts a slow coast as soon as the finger lands, before the
                // recognizers ask, so that touch sees a still viewport. A finger-free
                // move just before it must still make it a stop, not a reader tap.
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: stopped > 2 ? stopped - 2 : stopped + 2), animated: false)
                XCTAssertFalse(scroll.isDecelerating || scroll.isScrollAnimating, "Reproduce the already-halted coast")
                let halting = TimedTouch(at: CACurrentMediaTime())
                XCTAssertFalse(accepts(tap, halting), "The touch that halted a slow slide stops it instead of opening the controls")
                XCTAssertFalse(accepts(doubleTap, halting), "Both recognizers must consume the halting touch")
                XCTAssertTrue(accepts(tap, TimedTouch(at: CACurrentMediaTime())), "Once stopped, the next touch is an ordinary tap")
                // On a device the touch-down stamp precedes delivery, so the last
                // coast frame can be a little newer than the touch that halts it.
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: stopped), animated: false)
                XCTAssertTrue(accepts(tap, TimedTouch(at: CACurrentMediaTime() + 0.2)), "A touch well after the slide ended is an ordinary tap")
                XCTAssertFalse(accepts(tap, TimedTouch(at: CACurrentMediaTime() - 0.03)), "A touch stamped before the last coast frame still stops the slide")
                trace.append(["flow": flow, "distance": distance, "nativeViewport": String(describing: type(of: scroll)), "before": before, "stopped": stopped, "samples": samples])
            }
            surface.removeGestureRecognizer(tap); surface.removeGestureRecognizer(doubleTap)
            model?.webView?.stopLoading(); window?.isHidden = true; window = nil
        }
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: trace), uniformTypeIdentifier: "public.json")
        attachment.name = "Actual slow and fast native book motion stopped at touch"; attachment.lifetime = .keepAlways; add(attachment)
    }

    /// Recorded on an iPhone (build 104): after a slow short pull, a tap landed
    /// while the book still reported dragging and decelerating but UIKit did
    /// not track it, and the drift kept going because the stop skipped any
    /// dragging viewport.
    func testTouchStopsADriftThatStillReportsDragging() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("stopScrollingAndZooming requires iOS 17.4") }
        let (book, _) = try prepare("Density.html", format: .html, fixtures: true)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil); self.model = model
        let coordinator = WebBookSurface.Coordinator(model)
        // A recognizer holds its view weakly, so the surfaces live for the whole test.
        var surfaces: [UIView] = []
        func surface(with scroll: ScriptedScroll) -> UITapGestureRecognizer {
            let view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 720))
            scroll.frame = view.bounds; scroll.contentSize = CGSize(width: 390, height: 9000)
            view.addSubview(scroll)
            let tap = UITapGestureRecognizer(); view.addGestureRecognizer(tap)
            surfaces.append(view)
            return tap
        }
        let drifting = ScriptedScroll(dragging: true, decelerating: true, tracking: false)
        let tap = surface(with: drifting)
        XCTAssertFalse(coordinator.gestureRecognizer(tap, shouldReceive: UITouch()), "A touch on a drifting page is a stop, not a reader tap")
        XCTAssertTrue(drifting.stopped, "The drift must be stopped even though UIKit still reports dragging")

        let held = ScriptedScroll(dragging: true, decelerating: false, tracking: true)
        let otherTap = surface(with: held)
        XCTAssertFalse(coordinator.gestureRecognizer(otherTap, shouldReceive: UITouch()), "A second touch during a drag is not a reader tap")
        XCTAssertFalse(held.stopped, "A page under a dragging finger is left to the finger")
        XCTAssertEqual(surfaces.count, 2)
    }

    /// Recorded on an iPhone (build 109): three short slow pulls of 21-39 points
    /// each ended in UIKit's tap recognizer firing, which opened the controls
    /// until the settled scroll hid them again. The reader's tap gives up once
    /// the finger has moved as far as a scroll takes to begin.
    func testReaderTapGivesUpOnceTheFingerHasMovedAScrollDistance() {
        var gate = TapMovementGate()
        XCTAssertFalse(gate.scrolled(to: CGPoint(x: 200, y: 200)), "Nothing has landed yet")
        gate.begin(at: CGPoint(x: 120, y: 500))
        XCTAssertFalse(gate.scrolled(to: CGPoint(x: 121, y: 496)), "4 pt may still be a tap")
        XCTAssertFalse(gate.scrolled(to: CGPoint(x: 122, y: 491)), "9 pt may still be a tap")
        XCTAssertTrue(gate.scrolled(to: CGPoint(x: 122, y: 489)), "11 pt from where the finger landed scrolled, however many moves it took")
        XCTAssertTrue(gate.scrolled(to: CGPoint(x: 115, y: 461)), "The recorded 39 pt pull")
        gate.begin(at: CGPoint(x: 300, y: 300))
        XCTAssertFalse(gate.scrolled(to: CGPoint(x: 303, y: 304)), "A new touch measures from its own landing point")
        let recognizer = ReaderTapRecognizer()
        XCTAssertTrue(recognizer.delaysTouchesEnded, "The reader keeps native tap delivery while filtering scrolls and selection holds")
    }

    func testReaderTapRejectsStationarySelectionHoldsAndAllowsTheNextShortTap() {
        var gate = TapMovementGate()
        XCTAssertFalse(gate.isLongPress(endingAt: 10), "An unstarted gesture has no duration")
        gate.begin(at: CGPoint(x: 120, y: 300), timestamp: 10)
        XCTAssertFalse(gate.scrolled(to: CGPoint(x: 120, y: 300)), "A stationary selection never crosses the movement threshold")
        XCTAssertFalse(gate.isLongPress(endingAt: 10.2), "A normal short book tap is allowed")
        XCTAssertTrue(gate.isLongPress(endingAt: 11.2), "The real selection gesture must not toggle reader controls")
        gate.begin(at: CGPoint(x: 120, y: 300), timestamp: 12)
        XCTAssertFalse(gate.isLongPress(endingAt: 12.1), "Selecting text must not suppress a later intentional short tap")
        gate.begin(at: .zero, timestamp: 0)
        XCTAssertTrue(gate.isLongPress(endingAt: TapMovementGate.selectionDuration))
    }

    func testStoppingScrollTapDoesNotToggleControlsAfterInertiaEndsInBothFlows() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
            XCTAssertNil(model.error)
            let web = try XCTUnwrap(model.isReady ? model.webView : nil)
            if !scrolling { _ = try await waitForLayout(model, preferences: prefs) }
            model.setReadingClearance(280)
            let coordinator = WebBookSurface.Coordinator(model)
            var chatControlTaps = 0
            coordinator.onReaderTap = { chatControlTaps += 1; return true }
            let nativeTap = UITapGestureRecognizer(); web.addGestureRecognizer(nativeTap)
            var trace: [[String: Any]] = []
            for forward in [true, false] {
                model.hideControls()
                let result = try await web.callAsyncJavaScript("""
                    const view=document.querySelector('foliate-view'),r=view.renderer,doc=r.getContents()[0].doc;
                    await doc.fonts.ready;
                    const surface=scrolled ? doc.defaultView.frameElement.parentElement.parentElement : document.getElementById('reading-viewport');
                    const before=surface.scrollTop;
                    const moved=new Promise((resolve,reject)=>{
                        const timer=setTimeout(()=>reject(new Error('Expected actual book scrolling')),3000);
                        surface.addEventListener('scroll',()=>{clearTimeout(timer);resolve();},{once:true});
                    });
                    surface.scrollTop+=forward ? 32 : -32;
                    await moved;
                    const touch=(type)=>{
                        const e=new Event(type,{bubbles:true,cancelable:true}),point={screenX:180,screenY:220,clientX:180,clientY:220};
                        Object.defineProperties(e,{changedTouches:{value:[point]},touches:{value:type==='touchend'?[]:[point]}});doc.dispatchEvent(e);
                    };
                    touch('touchstart');touch('touchend');
                    // UIKit waits for its double-tap recognizer before invoking
                    // single tap. Inertia is already over by that callback.
                    await new Promise(resolve=>setTimeout(resolve,350));
                    window.Leaf.tap({x:0.5,y:0.5});
                    return {forward,moved:Math.abs(surface.scrollTop-before)>1,allowedAfterDelay:window.Leaf.allowsReaderTap()};
                    """, arguments: ["scrolled": scrolling, "forward": forward], in: nil, contentWorld: .page)
                let row = try XCTUnwrap(result as? [String: Any])
                XCTAssertEqual(row["moved"] as? Bool, true)
                XCTAssertEqual(row["allowedAfterDelay"] as? Bool, false)
                coordinator.tapped(nativeTap)
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertFalse(model.controlsVisible, "A stop-scrolling tap must not become a delayed controls toggle")
                XCTAssertEqual(chatControlTaps, forward ? 0 : 1, "The open-chat controls callback must also ignore a stopping tap")
                let saved = model.locator
                let stationary = try await web.callAsyncJavaScript("""
                    const doc=document.querySelector('foliate-view').renderer.getContents()[0].doc;
                    for(const type of ['touchstart','touchend']) {
                        const e=new Event(type,{bubbles:true,cancelable:true}),p={screenX:180,screenY:220,clientX:180,clientY:220};
                        Object.defineProperties(e,{changedTouches:{value:[p]},touches:{value:type==='touchend'?[]:[p]}});doc.dispatchEvent(e);
                    }
                    return window.Leaf.allowsReaderTap();
                    """, arguments: [:], in: nil, contentWorld: .page) as? Bool
                XCTAssertEqual(stationary, true, "The next stationary tap must work immediately")
                coordinator.tapped(nativeTap)
                try await waitUntil { chatControlTaps == (forward ? 1 : 2) }
                model.evaluate("tap", ["x": 0.5, "y": 0.5])
                try await waitUntil { model.controlsVisible }
                XCTAssertEqual(model.locator, saved)
                trace.append(row)
            }
            let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: trace), uniformTypeIdentifier: "public.json")
            attachment.name = scrolling ? "Scroll stopping versus stationary tap" : "Pages lifted-book stopping versus stationary tap"
            attachment.lifetime = .keepAlways; add(attachment)
            web.removeGestureRecognizer(nativeTap)
            web.stopLoading(); window?.isHidden = true; window = nil
        }
    }

    func testNativeSelectionTouchesYieldWithoutTurningPagesAndClearRestoresNavigationInBothFlows() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            try await assertOpened(model, contains: "窗外")
            if !scrolling { _ = try await waitForLayout(model, preferences: prefs) }
            else {
                try await waitUntil { model.isReady }
                let ready = try await model.webView?.callAsyncJavaScript("await document.querySelector('foliate-view').renderer.getContents()[0].doc.fonts.ready; return true;", arguments: [:], in: nil, contentWorld: .page) as? Bool
                XCTAssertEqual(ready, true)
            }
            let web = try XCTUnwrap(model.webView)
            let value = try await web.callAsyncJavaScript("""
                const view=document.querySelector('foliate-view'),renderer=view.renderer;
                const doc=renderer.getContents()[0].doc, node=doc.querySelector('p').firstChild;
                const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
                const select=()=>{const range=doc.createRange();range.setStart(node,2);range.setEnd(node,12);const selection=doc.getSelection();selection.removeAllRanges();selection.addRange(range);return range.toString()};
                const touch=(type,x)=>{
                    const event=new Event(type,{bubbles:true,cancelable:true});
                    const point={screenX:x,screenY:220,clientX:x,clientY:220};
                    Object.defineProperties(event,{changedTouches:{value:[point]},touches:{value:type==='touchend'?[]:[point]}});
                    doc.dispatchEvent(event);return event.defaultPrevented;
                };
                const rows=[];
                for(const atStart of [true,false]) {
                    doc.getSelection().removeAllRanges();
                    if(atStart)select();
                    const origin=renderer.start,place=view.lastLocation.cfi;
                    touch('touchstart',280);
                    // A native long press can create its range after touchstart.
                    const text=atStart?doc.getSelection().toString():select();
                    const cfi=view.getCFI(renderer.getContents()[0].index,doc.getSelection().getRangeAt(0));
                    await sleep(40);const prevented=touch('touchmove',50);touch('touchend',50);await sleep(500);
                    rows.push({atStart,prevented,stableOffset:Math.abs(renderer.start-origin)<1,stablePlace:view.lastLocation.cfi===place,stableText:doc.getSelection().toString()===text,stableRange:view.getCFI(renderer.getContents()[0].index,doc.getSelection().getRangeAt(0))===cfi});
                    await view.goTo(place);
                }
                window.Leaf.clearSelection();
                const place=view.lastLocation.cfi;
                touch('touchstart',280);await sleep(50);const clearedPrevented=touch('touchmove',40);touch('touchend',40);await sleep(500);
                const pageSwipeWorks=scrolled||view.lastLocation.cfi!==place;
                const beforeCommand=view.lastLocation.cfi;await view.next();
                return {rows,clearedPrevented,pageSwipeWorks,commandWorks:view.lastLocation.cfi!==beforeCommand};
                """, arguments: ["scrolled": scrolling], in: nil, contentWorld: .page)
            let result = try XCTUnwrap(value as? [String: Any])
            let rows = try XCTUnwrap(result["rows"] as? [[String: Any]])
            for row in rows {
                XCTAssertEqual(row["prevented"] as? Bool, false, "Native selection gestures must retain browser default handling, scrolling=\(scrolling)")
                for key in ["stableOffset", "stablePlace", "stableText", "stableRange"] { XCTAssertEqual(row[key] as? Bool, true, "\(key), scrolling=\(scrolling)") }
            }
            XCTAssertEqual(result["clearedPrevented"] as? Bool, !scrolling, "Page swipes resume once selection clears; Scroll stays native")
            XCTAssertEqual(result["pageSwipeWorks"] as? Bool, true)
            XCTAssertEqual(result["commandWorks"] as? Bool, true)
            let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: result, options: .prettyPrinted), uniformTypeIdentifier: "public.json")
            attachment.name = scrolling ? "Scroll selection-touch geometry" : "Pages selection-touch geometry"; attachment.lifetime = .keepAlways; add(attachment)
            web.stopLoading(); window?.isHidden = true; window = nil
        }
    }
    func testPageTurnsAnimateAndCancelledSwipesKeepThePassage() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        _ = try await waitForLayout(model, preferences: preferences)
        let web = try XCTUnwrap(model.webView)
        let result = try await web.callAsyncJavaScript("""
            const view = document.querySelector('foliate-view');
            const renderer = view.renderer;
            const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
            // Use the real document touch handlers, including their time stamps.
            const touch = (type, x) => {
                const doc = renderer.getContents()[0].doc;
                const event = new Event(type, { bubbles:true, cancelable:true });
                const point = { screenX:x, screenY:250, clientX:x, clientY:250 };
                Object.defineProperties(event, {
                    changedTouches: { value:[point] },
                    touches: { value:type === 'touchend' || type === 'touchcancel' ? [] : [point] }
                });
                doc.dispatchEvent(event);
            };
            const origin = renderer.start;
            const locator = view.lastLocation.cfi;
            const size = renderer.size;
            touch('touchstart', 280);
            await sleep(30);
            touch('touchmove', 240);
            await sleep(120); // Short drag held still: must return, not become a stale flick.
            touch('touchend', 240);
            await sleep(110);
            const returning = renderer.start;
            await sleep(400);
            const returned = renderer.start;
            const cancelledKeepsPassage = view.lastLocation.cfi === locator;
            const began = performance.now();
            const forward = view.next();
            await sleep(110);
            const advancing = renderer.start;
            // A second command/gesture during settling must not skip another page.
            view.next();
            touch('touchstart', 280); touch('touchmove', 40); touch('touchend', 40);
            await forward;
            const forwardDuration = performance.now() - began;
            const advanced = renderer.start;
            const advancedLocator = view.lastLocation.cfi;
            await view.prev();
            const back = renderer.start;
            const restored = view.lastLocation.cfi === locator;
            touch('touchstart', 280);
            await sleep(50);
            touch('touchmove', 40);
            touch('touchcancel', 40); // System interruption must return even after a long drag.
            await sleep(500);
            const interrupted = renderer.start;
            const interruptedKeepsPassage = view.lastLocation.cfi === locator;
            // A long, slow swipe commits even without flick velocity.
            touch('touchstart', 280);
            await sleep(100);
            touch('touchmove', 40);
            await sleep(120);
            touch('touchend', 40);
            await sleep(500);
            const swiped = renderer.start;
            return { origin, size, returning, returned, cancelledKeepsPassage, advancing,
                advanced, forwardDuration, changed:view.lastLocation.cfi !== locator,
                advancedLocator, back, restored, interrupted, interruptedKeepsPassage, swiped };
            """, arguments: [:], in: nil, contentWorld: .page)
        let metrics = try XCTUnwrap(result as? [String: Any])
        func number(_ key: String) throws -> Double { try XCTUnwrap(metrics[key] as? Double, key) }
        let origin = try number("origin"), size = try number("size")
        XCTAssertGreaterThan(try number("returning"), origin + 1)
        XCTAssertLessThan(try number("returning"), origin + 40)
        XCTAssertEqual(try number("returned"), origin, accuracy: 1)
        XCTAssertEqual(metrics["cancelledKeepsPassage"] as? Bool, true)
        XCTAssertGreaterThan(try number("advancing"), origin + 1)
        XCTAssertLessThan(try number("advancing"), origin + size - 1)
        XCTAssertEqual(try number("advanced"), origin + size, accuracy: 1)
        XCTAssertGreaterThan(try number("forwardDuration"), 300)
        XCTAssertLessThan(try number("forwardDuration"), 1000)
        XCTAssertEqual(try number("back"), origin, accuracy: 1)
        XCTAssertEqual(metrics["restored"] as? Bool, true)
        XCTAssertEqual(try number("interrupted"), origin, accuracy: 1)
        XCTAssertEqual(metrics["interruptedKeepsPassage"] as? Bool, true)
        XCTAssertEqual(try number("swiped"), origin + size, accuracy: 1)
        XCTAssertEqual(metrics["changed"] as? Bool, true)
        XCTAssertNil(model.error)
        let data = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "Page turn timing and swipe outcomes"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testFloatingOverlayLeavesFullTextWidthAtEverySizeInBothFlows() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        _ = try await waitForLayout(model, preferences: preferences)
        let web = try XCTUnwrap(model.webView)
        let result = try await web.callAsyncJavaScript("""
            const view = document.querySelector('foliate-view');
            const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
            const initialDoc = view.renderer.getContents()[0].doc;
            const first = initialDoc.querySelector('p').firstChild;
            const savedRange = initialDoc.createRange();
            savedRange.setStart(first, 8); savedRange.setEnd(first, 20);
            const saved = view.getCFI(0, savedRange), savedText = savedRange.toString();
            const originalText = initialDoc.body.textContent;
            const metrics = [];
            const measure = (scrolling,size,step) => {
                const doc = view.renderer.getContents()[0].doc;
                const frame = doc.defaultView.frameElement.getBoundingClientRect();
                const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
                const range = doc.createRange();
                let farRight = 0;
                for (let node = walker.nextNode(); node; node = walker.nextNode()) {
                    if (node.parentElement.closest('script,style')) continue;
                    range.selectNodeContents(node);
                    for (const r of range.getClientRects()) {
                        const y = r.top + frame.top, x = r.right + frame.left;
                        if (y > 0 && y < innerHeight && x > 0 && x <= innerWidth)
                            farRight = Math.max(farRight, x);
                    }
                }
                return {scrolling,size,step,farRight,expectedRight:innerWidth-base.horizontalMargin,
                    paragraphWidth:doc.querySelector('p').getBoundingClientRect().width, expectedWidth:innerWidth-2*base.horizontalMargin,
                    markers:doc.querySelectorAll('[data-leaf-reading-exclusion]').length,
                    rendererExclusion:view.renderer.hasAttribute('reading-exclusion'),
                    viewportWidth:view.getBoundingClientRect().width,
                    sameText:doc.body.textContent === originalText,
                    sameCFIText:view.resolveCFI(saved).anchor(doc).toString() === savedText};
            };
            for (const scrolling of [false,true]) {
                for (const size of Array.from({length:21}, (_, i) => i + 12)) {
                    window.Leaf.applyPreferences({...base, scrolling, fontSize:size});
                    await sleep(100);
                    await view.goTo(0); await sleep(80);
                    for (let step = 0; step < 5; step++) {
                        if (scrolling) {
                            const doc = view.renderer.getContents()[0].doc;
                            const container = doc.defaultView.frameElement.parentElement.parentElement;
                            container.scrollTop = [0,250,700,1200,100][step];
                            await sleep(100);
                        }
                        metrics.push(measure(scrolling,size,step));
                        if (!scrolling) { await view.goRight(); await sleep(30); }
                    }
                }
            }
            return metrics;
            """, arguments: ["base": preferences.payload], in: nil, contentWorld: .page)
        let metrics = try XCTUnwrap(result as? [[String: Any]])
        XCTAssertEqual(metrics.count, 210)
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys]), uniformTypeIdentifier: "public.json")
        attachment.name = "Pages and Scroll full text width without exclusions"; attachment.lifetime = .keepAlways; add(attachment)
        for row in metrics {
            XCTAssertEqual(row["markers"] as? Int, 0, "\(row)")
            XCTAssertEqual(row["rendererExclusion"] as? Bool, false, "\(row)")
            XCTAssertEqual(try XCTUnwrap(row["paragraphWidth"] as? Double), try XCTUnwrap(row["expectedWidth"] as? Double), accuracy: 2, "\(row)")
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(row["farRight"] as? Double), try XCTUnwrap(row["expectedRight"] as? Double) - (row["size"] as? Double ?? 0) - 6, "\(row)")
            XCTAssertEqual(row["sameText"] as? Bool, true)
            XCTAssertEqual(row["sameCFIText"] as? Bool, true)
        }
        XCTAssertNil(model.error)
    }
    func testFloatingButtonPositionClampsAndSurvivesRotation() {
        let portrait = CGSize(width: 402, height: 800), landscape = CGSize(width: 800, height: 340)
        let initial = ReaderChatPlacement.center(x: -1, y: -1, in: portrait, bottom: 112)
        // The small theme button above it needs room at the edge, so the default sits a little inward.
        XCTAssertEqual(initial.x, 402 - ReaderChatPlacement.satelliteReach - 6, accuracy: 0.01)
        XCTAssertEqual(initial.y, 662)
        for point in [CGPoint(x: -500, y: -200), CGPoint(x: 3000, y: 900), CGPoint(x: 88, y: 275)] {
            let normalized = ReaderChatPlacement.normalized(point, in: portrait)
            XCTAssertTrue((0...1).contains(normalized.x)); XCTAssertTrue((0...1).contains(normalized.y))
            let rotated = ReaderChatPlacement.center(x: normalized.x, y: normalized.y, in: landscape, bottom: 112)
            XCTAssertTrue(ReaderChatPlacement.bounds(in: landscape).insetBy(dx: -0.1, dy: -0.1).contains(rotated))
            let restored = ReaderChatPlacement.center(x: normalized.x, y: normalized.y, in: portrait, bottom: 112)
            XCTAssertEqual(restored.x, ReaderChatPlacement.clamp(point, in: portrait).x, accuracy: 0.01)
            XCTAssertEqual(restored.y, ReaderChatPlacement.clamp(point, in: portrait).y, accuracy: 0.01)
        }
        XCTAssertEqual(ReaderChatPlacement.center(x: .nan, y: .infinity, in: portrait, bottom: 112), initial)
        XCTAssertEqual(ReaderChatPlacement.clamp(.zero, in: CGSize(width: 30, height: 20)), CGPoint(x: 15, y: 10))
    }
    func testSmallThemeButtonSitsOnTheEdgeSideAndStaysOnScreen() {
        let size = CGSize(width: 402, height: 800)
        // Right half: top right; left half: top left. Near the middle it keeps its side until clearly past.
        XCTAssertTrue(ReaderChatPlacement.satelliteOnRight(CGPoint(x: 300, y: 400), in: size, wasRight: false))
        XCTAssertFalse(ReaderChatPlacement.satelliteOnRight(CGPoint(x: 100, y: 400), in: size, wasRight: true))
        XCTAssertTrue(ReaderChatPlacement.satelliteOnRight(CGPoint(x: 195, y: 400), in: size, wasRight: true))
        XCTAssertFalse(ReaderChatPlacement.satelliteOnRight(CGPoint(x: 207, y: 400), in: size, wasRight: false))
        let right = ReaderChatPlacement.satelliteOffset(angle: ReaderChatPlacement.satelliteAngle(right: true))
        let left = ReaderChatPlacement.satelliteOffset(angle: ReaderChatPlacement.satelliteAngle(right: false))
        XCTAssertGreaterThan(right.width, 0); XCTAssertLessThan(left.width, 0)
        XCTAssertLessThan(right.height, 0); XCTAssertEqual(right.height, left.height, accuracy: 0.001)
        // Halfway through the glide it passes straight over the top, never through the big circle.
        let top = ReaderChatPlacement.satelliteOffset(angle: 0)
        XCTAssertEqual(top.width, 0, accuracy: 0.001)
        XCTAssertGreaterThan(-top.height, ReaderChatPlacement.diameter / 2)
        // Dragged into any corner, the small circle stays fully on screen on its side.
        for target in [CGPoint(x: -100, y: -100), CGPoint(x: 900, y: -100), CGPoint(x: -100, y: 900), CGPoint(x: 900, y: 900)] {
            let center = ReaderChatPlacement.clamp(target, in: size)
            let onRight = ReaderChatPlacement.satelliteOnRight(center, in: size, wasRight: center.x > size.width / 2)
            let offset = ReaderChatPlacement.satelliteOffset(angle: ReaderChatPlacement.satelliteAngle(right: onRight))
            let small = CGRect(x: center.x + offset.width - 13, y: center.y + offset.height - 13, width: 26, height: 26)
            XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4).contains(small), "\(target) -> \(small)")
            XCTAssertEqual(onRight, target.x > 0)
        }
    }
    func testTwinOutlineIsOneDropAroundBothCircles() {
        let center = CGPoint(x: 100, y: 100)
        let angles: [Double] = [ReaderChatPlacement.satelliteAngle, 0, -ReaderChatPlacement.satelliteAngle]
        for angle in angles {
            let path = ReaderChatPlacement.twinOutline(center: center, angle: angle)
            let offset = ReaderChatPlacement.satelliteOffset(angle: angle)
            let small = CGPoint(x: center.x + offset.width, y: center.y + offset.height)
            XCTAssertTrue(path.contains(center)); XCTAssertTrue(path.contains(small))
            // The waist between them is filled, and the far side of the big circle is not cut away.
            XCTAssertTrue(path.contains(CGPoint(x: (center.x + small.x) / 2, y: (center.y + small.y) / 2)))
            XCTAssertTrue(path.contains(CGPoint(x: center.x - offset.width * 0.6, y: center.y - offset.height * 0.6)))
            let box = path.boundingRect
            XCTAssertLessThanOrEqual(box.minY, small.y - 12.5)
            XCTAssertGreaterThanOrEqual(box.maxY, center.y + 25.5)
            XCTAssertLessThanOrEqual(box.maxY, center.y + 26.5, "No loop outside the big circle")
        }
    }
    func testThemeRingOpensTowardTheMiddleAndKeepsEveryChoiceTappable() {
        let size = CGSize(width: 402, height: 800), count = ReadingTheme.allCases.count
        let corners = [ReaderChatPlacement.center(x: -1, y: -1, in: size, bottom: 112), ReaderChatPlacement.clamp(.zero, in: size),
                       ReaderChatPlacement.clamp(CGPoint(x: 0, y: 900), in: size), ReaderChatPlacement.clamp(CGPoint(x: 900, y: 0), in: size),
                       CGPoint(x: 201, y: 400)]
        let safe = CGRect(origin: .zero, size: size).insetBy(dx: ReaderChatPlacement.ThemeRing.swatch / 2 + 7.9, dy: ReaderChatPlacement.ThemeRing.swatch / 2 + 7.9)
        for center in corners {
            let ring = ReaderChatPlacement.themeRing(count: count, around: center, in: size)
            let points = ring.points
            XCTAssertEqual(points.count, count)
            for point in points { XCTAssertTrue(safe.contains(point), "\(center): \(point)") }
            // The track's rounded ends stay on screen too.
            let track = CGRect(origin: .zero, size: size).insetBy(dx: ReaderChatPlacement.ThemeRing.track / 2, dy: ReaderChatPlacement.ThemeRing.track / 2)
            for point in [points.first!, points.last!] { XCTAssertTrue(track.contains(point), "\(center): \(point)") }
            for (a, b) in zip(points, points.dropFirst()) {
                XCTAssertGreaterThanOrEqual(hypot(a.x - b.x, a.y - b.y), 44, "Each choice keeps a 44 pt target")
            }
            // The arc's middle points toward the screen's middle.
            let middle = points[count / 2]
            XCTAssertEqual(middle.x < ring.center.x, center.x > size.width / 2)
            XCTAssertEqual(middle.y < ring.center.y, center.y > size.height / 2)
        }
        // Away from the edges the arc stays centered on the button.
        XCTAssertEqual(ReaderChatPlacement.themeRing(count: count, around: CGPoint(x: 201, y: 400), in: size).center, CGPoint(x: 201, y: 400))
    }
    func testScrollPreservesTheVisibleAnchorAcrossMarginsAndRepeatedScrolls() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        let result = try await model.webView?.callAsyncJavaScript("""
            const view = document.querySelector('foliate-view');
            const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
            const rows = [];
            for (const margin of [12,20,36,48]) {
                window.Leaf.applyPreferences({...base,scrolling:true,font:'System',fontSize:20,horizontalMargin:margin});
                await sleep(100);
                const doc = view.renderer.getContents()[0].doc;
                const container = doc.defaultView.frameElement.parentElement.parentElement;
                for (const offset of [0,200,700,1300,350,50]) {
                    container.scrollTop = offset;
                    const range = doc.caretRangeFromPoint(margin+5,container.scrollTop+24);
                    if (!range || range.startContainer.nodeType!==3) continue;
                    if (range.startOffset < range.startContainer.length) range.setEnd(range.startContainer,range.startOffset+1);
                    const y = range.getBoundingClientRect().top-container.scrollTop;
                    await sleep(120);
                    rows.push({margin,offset,drift:range.getBoundingClientRect().top-container.scrollTop-y});
                }
            }
            return rows;
            """, arguments: ["base": preferences.payload], in: nil, contentWorld: .page)
        let rows = try XCTUnwrap(result as? [[String: Double]])
        XCTAssertGreaterThan(rows.count, 12)
        for row in rows { XCTAssertLessThan(abs(row["drift"] ?? 999), 2, "\(row)") }
    }
    func testScrollWindowCrossesReadyChapterEdgesWithoutReplacingDocuments() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, readerPreferences: prefs)
        try await assertOpened(model, contains: "attention")
        let result = try await model.webView?.callAsyncJavaScript("""
            const view = document.querySelector('foliate-view'), r = view.renderer;
            const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
            const ready = async indices => {
                const until = performance.now()+8000;
                while(performance.now()<until) {
                    if(indices.every(i=>r.getContents().some(x=>x.index===i && x.doc.readyState==='complete' && x.doc.URL!=='about:blank'))) { await sleep(60);return; }
                    await sleep(20);
                }
                throw new Error('Nearby chapter window not ready: '+JSON.stringify(r.getContents().map(x=>x.index)));
            };
            await view.goTo(1); await ready([0,1,2]);
            const first = r.getContents().find(x=>x.index===1).doc;
            const nextContent = r.getContents().find(x=>x.index===2),next = nextContent.doc;
            const {Overlayer}=await import('./foliate/overlayer.js');
            const marker=next.createRange(),node=next.querySelector('p').firstChild;
            marker.setStart(node,2);marker.setEnd(node,12);
            nextContent.overlayer.add('continuous-marker',marker,Overlayer.highlight);
            const container = first.defaultView.frameElement.parentElement.parentElement;
            const offset = doc=>doc.defaultView.frameElement.parentElement.getBoundingClientRect().top-container.getBoundingClientRect().top+container.scrollTop;
            const boundary = offset(next);
            container.scrollTop=boundary-container.clientHeight/2;await sleep(80);
            const overlap = first.defaultView.frameElement.getBoundingClientRect().bottom>container.getBoundingClientRect().top
                && next.defaultView.frameElement.getBoundingClientRect().top<container.getBoundingClientRect().bottom;
            const before = next.defaultView.frameElement.getBoundingClientRect().top;
            container.scrollTop+=container.clientHeight/2+40;
            await new Promise(requestAnimationFrame);await new Promise(requestAnimationFrame);
            const forward = r.getContents()[0].index;
            const glyph=marker.getClientRects()[0],highlight=nextContent.overlayer.element.querySelector('rect').getBoundingClientRect();
            const overlayOffset=highlight.top-next.defaultView.frameElement.getBoundingClientRect().top-glyph.top;
            const overlayHit=nextContent.overlayer.hitTest({x:glyph.left+1,y:glyph.top+1})[0];
            const markerCFI=view.getCFI(2,marker),sameMarker=view.resolveCFI(markerCFI).anchor(next).toString()===marker.toString();
            const retained = r.getContents()[0].doc===next && first.defaultView.frameElement?.isConnected;
            const movement = before-next.defaultView.frameElement.getBoundingClientRect().top;
            const maxDocuments=r.getContents().length;
            container.scrollTop=offset(first)+40;await sleep(100);
            const backward=r.getContents()[0].index;
            const restoredDocument=r.getContents()[0].doc===first;
            await view.goTo(0);r.scrollToAnchor(0);await sleep(100);await r.prev();
            const beginning=r.getContents()[0].index;
            const last=view.book.sections.length-1;await view.goTo(last);r.scrollToAnchor(1);await sleep(100);await r.next();
            return {overlap,forward,retained,movement,overlayOffset,overlayHit,sameMarker,expected:container.clientHeight/2+40,maxDocuments,backward,restoredDocument,beginning,end:r.getContents()[0].index,last};
            """, arguments: [:], in: nil, contentWorld: .page)
        let metrics = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(metrics["overlap"] as? Bool, true, "Both chapters must share a viewport before crossing")
        XCTAssertEqual(metrics["forward"] as? Int, 2)
        XCTAssertEqual(metrics["retained"] as? Bool, true, "Crossing must reuse the prepared document")
        XCTAssertEqual(metrics["overlayOffset"] as? Double ?? 999,0,accuracy:1,"A prepared chapter’s highlight must align with its text")
        XCTAssertEqual(metrics["overlayHit"] as? String,"continuous-marker")
        XCTAssertEqual(metrics["sameMarker"] as? Bool,true)
        XCTAssertEqual(metrics["movement"] as? Double ?? 0, metrics["expected"] as? Double ?? 999, accuracy: 3)
        XCTAssertLessThanOrEqual(metrics["maxDocuments"] as? Int ?? 99, 3)
        XCTAssertEqual(metrics["backward"] as? Int, 1)
        XCTAssertEqual(metrics["restoredDocument"] as? Bool, true)
        XCTAssertEqual(metrics["beginning"] as? Int, 0)
        XCTAssertEqual(metrics["end"] as? Int, metrics["last"] as? Int)
        XCTAssertNil(model.error)
        let attachment = XCTAttachment(data:try JSONSerialization.data(withJSONObject:metrics),uniformTypeIdentifier:"public.json")
        attachment.name="Continuous chapter boundary geometry";attachment.lifetime = .keepAlways;add(attachment)
    }
    /// iOS drops scrollTop changes made during a finger drag. Reading back after
    /// a Contents jump, each earlier chapter must be prepended without moving
    /// the scroll position or the passage on screen.
    func testPrependingEarlierChaptersAfterContentsJumpNeedsNoScrollChange() async throws {
        let (book, url) = try prepare("MemoryStress.epub", format: .epub, fixtures: true)
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, readerPreferences: prefs)
        try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
        XCTAssertNil(model.error)
        let web = try XCTUnwrap(model.isReady ? model.webView : nil, "The reader must open before the regression starts")
        let result = try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms)),rows=[];
            const ready=async indices=>{const end=performance.now()+8000;while(!indices.every(i=>r.getContents().some(c=>c.index===i&&c.doc?.readyState==='complete'))){if(performance.now()>end)throw new Error('Window not ready');await sleep(10);}await new Promise(requestAnimationFrame);await new Promise(requestAnimationFrame);};
            const delayed=[68,67,66].map(i=>[view.book.sections[i],view.book.sections[i].load]);
            try {
                await view.goTo(70);await ready([69,70,71]);
                // Slow the earlier loads so each prepend lands after the measurement.
                for(const [section,load] of delayed)section.load=async()=>{await sleep(400);return load();};
                const container=r.getContents()[0].doc.defaultView.frameElement.parentElement.parentElement;
                const frame=index=>r.getContents().find(c=>c.index===index).doc.defaultView.frameElement.parentElement;
                const offset=index=>frame(index).getBoundingClientRect().top-container.getBoundingClientRect().top+container.scrollTop;
                for(const index of [69,68,67]) {
                    // Pull back into the end of the previous chapter.
                    container.scrollTop=offset(index+1)-container.clientHeight*0.4;
                    await sleep(60);
                    const before=container.scrollTop,boundaryBefore=frame(index+1).getBoundingClientRect().top;
                    const preparedBefore=r.getContents().some(c=>c.index===index-1);
                    await ready([index-1,index,index+1]);await sleep(60);
                    rows.push({index,active:r.getContents()[0].index,preparedBefore,before,after:container.scrollTop,
                        boundaryBefore,boundaryAfter:frame(index+1).getBoundingClientRect().top,documents:r.getContents().length});
                }
                return rows;
            } finally {for(const [section,load] of delayed)section.load=load;}
            """, arguments: [:], in: nil, contentWorld: .page)
        let rows = try XCTUnwrap(result as? [[String: Any]])
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: rows, options: .prettyPrinted), uniformTypeIdentifier: "public.json")
        attachment.name = "Prepending after a Contents jump"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertEqual(rows.count, 3)
        for row in rows {
            XCTAssertEqual(row["preparedBefore"] as? Bool, false, "The earlier chapter must still be loading when measured: \(row)")
            XCTAssertEqual(row["active"] as? Int, row["index"] as? Int, "\(row)")
            XCTAssertEqual(try XCTUnwrap(row["after"] as? Double), try XCTUnwrap(row["before"] as? Double), accuracy: 1, "Prepending must not change scrollTop: \(row)")
            XCTAssertEqual(try XCTUnwrap(row["boundaryAfter"] as? Double), try XCTUnwrap(row["boundaryBefore"] as? Double), accuracy: 1, "The passage on screen must not move: \(row)")
            XCTAssertLessThanOrEqual(row["documents"] as? Int ?? 99, 3)
        }
        XCTAssertNil(model.error)
    }
    func testBackwardFlingKeepsPaintedChaptersWhileEvictedContentReloads() async throws {
        let (book, url) = try prepare("MemoryStress.epub", format: .epub, fixtures: true)
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, readerPreferences: prefs)
        try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
        XCTAssertNil(model.error)
        let web = try XCTUnwrap(model.isReady ? model.webView : nil, "The reader must open before the fling regression starts")
        let result = try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms)),rows=[];
            const ready=async indices=>{const end=performance.now()+8000;while(!indices.every(i=>r.getContents().some(c=>c.index===i&&c.doc?.readyState==='complete'))){if(performance.now()>end)throw new Error('Window not ready');await sleep(10);}await new Promise(requestAnimationFrame);await new Promise(requestAnimationFrame);};
            const section=view.book.sections[69],load=section.load;
            try {
                for(const locked of [false,true]) {
                    section.load=load;await view.goTo(95);await ready([94,95,96]);
                    await view.goTo(70);await ready([69,70,71]);
                    const container=r.getContents()[0].doc.defaultView.frameElement.parentElement.parentElement;
                    const offset=doc=>doc.defaultView.frameElement.parentElement.getBoundingClientRect().top-container.getBoundingClientRect().top+container.scrollTop;
                    section.load=async()=>{await sleep(600);return load();};
                    container.scrollTop=offset(r.getContents().find(c=>c.index===71).doc)+100;
                    await ready([70,71,72]);
                    if(locked)await r.continueScroll(-1);
                    const navigation=locked?r.continueScroll(-1):Promise.resolve();
                    await sleep(20);container.scrollTop=0;
                    for(let frame=0;frame<30;frame++) {
                        await new Promise(requestAnimationFrame);
                        const viewport=container.getBoundingClientRect(),contents=r.getContents();
                        const visible=contents.some(c=>{const rect=c.doc.defaultView.frameElement.getBoundingClientRect();return rect.top<viewport.bottom&&rect.bottom>viewport.top;});
                        rows.push({locked,frame,visible,documents:contents.length,active:contents[0].index});
                        await sleep(25);
                    }
                    await navigation;await sleep(200);
                    const active=r.getContents()[0].index;await ready([active-1,active,active+1]);
                    rows.at(-1).finalIndex=r.getContents()[0].index;
                    const doc=r.getContents()[0].doc,range=doc.createRange(),node=doc.querySelector('p').firstChild;
                    range.setStart(node,2);range.setEnd(node,12);
                    rows.at(-1).sameCFI=view.resolveCFI(view.getCFI(r.getContents()[0].index,range)).anchor(doc).toString()===range.toString();
                }
                // A new explicit destination supersedes any backward movement
                // waiting for an older chapter; late loads must not pull it back.
                section.load=load;await view.goTo(95);await ready([94,95,96]);
                await view.goTo(70);await ready([69,70,71]);
                const container=r.getContents()[0].doc.defaultView.frameElement.parentElement.parentElement;
                const next=r.getContents().find(c=>c.index===71).doc.defaultView.frameElement.parentElement;
                section.load=async()=>{await sleep(600);return load();};
                container.scrollTop+=next.getBoundingClientRect().top-container.getBoundingClientRect().top+100;
                await ready([70,71,72]);container.scrollTop=0;await sleep(40);
                await view.goTo(90);await ready([89,90,91]);await sleep(100);
                return {rows,explicitIndex:r.getContents()[0].index,finalLocator:view.lastLocation.cfi,restoredVisible:window.Leaf.isLocationVisible(view.lastLocation.cfi)};
            } finally {section.load=load;}
            """, arguments: [:], in: nil, contentWorld: .page)
        let metrics = try XCTUnwrap(result as? [String: Any]), rows = try XCTUnwrap(metrics["rows"] as? [[String: Any]])
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: metrics, options: .prettyPrinted), uniformTypeIdentifier: "public.json")
        attachment.name = "Fast backward fling delayed chapters frame geometry"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertEqual(rows.count, 60)
        for row in rows {
            XCTAssertEqual(row["visible"] as? Bool, true, "A fling must never expose the evicted spacer: \(row)")
            XCTAssertLessThanOrEqual(row["documents"] as? Int ?? 99, 3)
            if let index = row["finalIndex"] as? Int {
                if row["locked"] as? Bool == true { XCTAssertTrue((68...69).contains(index)) }
                else { XCTAssertEqual(index, 69) }
            }
            if let same = row["sameCFI"] as? Bool { XCTAssertTrue(same) }
        }
        XCTAssertEqual(metrics["explicitIndex"] as? Int, 90)
        XCTAssertEqual(metrics["restoredVisible"] as? Bool, true)
        XCTAssertNil(model.error)
        let finalLocator = try XCTUnwrap(metrics["finalLocator"] as? String)
        try await waitUntil { model.locator == finalLocator }
        let saved = model.locator
        model.toggleBookmark(); store?.flush()
        let bookmarks = store?.book(book.id)?.bookmarks
        model.webView?.stopLoading(); window?.isHidden = true; window = nil
        let reopened = try show(book, url: url, locator: saved, readerPreferences: prefs)
        try await waitUntil { reopened.isReady || reopened.error != nil }
        let visible = try await reopened.webView?.callAsyncJavaScript("return window.Leaf.isLocationVisible(saved);", arguments: ["saved": saved], in: nil, contentWorld: .page) as? Bool
        XCTAssertEqual(visible, true, "The passage reached after a fast fling must reopen at the saved CFI")
        XCTAssertEqual(store?.book(book.id)?.bookmarks, bookmarks)
    }
    func testDelayedPreviousChapterKeepsFinalPassageDuringEndNavigation() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, readerPreferences: prefs)
        try await assertOpened(model, contains: "attention")
        let result = try await model.webView?.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
            const last=view.book.sections.length-1,previous=view.book.sections[last-1],load=previous.load,rows=[];
            const ready=async indices=>{const end=performance.now()+8000;while(performance.now()<end){if(indices.every(i=>r.getContents().some(c=>c.index===i&&c.doc?.body)))return;await sleep(10);}throw new Error('Delayed neighbor not ready');};
            try {
                for(const delay of [40,90,130,210]){
                    previous.load=load;
                    await view.goTo(0);await ready([0,1]);
                    previous.load=async()=>{await sleep(delay);return load();};
                    await view.goTo(last);await r.scrollToAnchor(1);
                    const doc=r.getContents()[0].doc,frame=doc.defaultView.frameElement;
                    const marker=view.lastLocation.range.cloneRange();
                    if(marker.startContainer.nodeType===3)marker.setStart(marker.startContainer,Math.min(marker.startContainer.length,marker.startOffset+40));
                    marker.collapse(true);
                    const saved=view.getCFI(last,marker),before=frame.getBoundingClientRect().top,caretRanges=doc.getSelection().rangeCount;
                    await sleep(80);await r.next();await ready([last-1,last]);await sleep(300);
                    rows.push({delay,caretRanges,active:r.getContents()[0].index,savedVisible:window.Leaf.isLocationVisible(saved),before,after:frame.getBoundingClientRect().top,
                        saved,current:view.lastLocation.cfi});
                }
                const doc=r.getContents()[0].doc,node=doc.querySelector('p').firstChild,range=doc.createRange();
                range.setStart(node,2);range.setEnd(node,12);await r.scrollToAnchor(range,true);
                rows.at(-1).explicitSelection=doc.getSelection().toString()===range.toString();
                return rows;
            } finally {previous.load=load;}
            """,arguments:[:],in:nil,contentWorld:.page)
        let rows=try XCTUnwrap(result as? [[String:Any]])
        let attachment=XCTAttachment(data:try JSONSerialization.data(withJSONObject:rows),uniformTypeIdentifier:"public.json")
        attachment.name="Delayed previous chapter with final-page navigation";attachment.lifetime = .keepAlways;add(attachment)
        for row in rows {
            XCTAssertEqual(row["active"] as? Int,3,"\(row)")
            XCTAssertEqual(row["caretRanges"] as? Int,0,"Scroll navigation must not create a synthetic caret: \(row)")
            if let selected=row["explicitSelection"] as? Bool { XCTAssertTrue(selected,"Explicit selection still installs its range") }
            XCTAssertEqual(row["savedVisible"] as? Bool,true,"\(row)")
            XCTAssertEqual(row["before"] as? Double ?? 0,row["after"] as? Double ?? 999,accuracy:3,"\(row)")
        }
    }

    func testBackwardWarmUpKeepsPassageWhenOlderChaptersWereNeverLoaded() async throws {
        let (book,url)=try prepare("The Art of Noticing.epub",format:.epub)
        var prefs=preferences;prefs.scrolling=true
        let model=try show(book,url:url,readerPreferences:prefs)
        try await assertOpened(model,contains:"attention")
        let result=try await model.webView?.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
            await view.goTo(3);
            const section=view.book.sections[1],load=section.load;
            section.load=async()=>{await sleep(150);return load();};
            try {
                await view.goTo(2);
                const frame=r.getContents()[0].doc.defaultView.frameElement,before=frame.getBoundingClientRect().top;
                await sleep(450);
                return {before,after:frame.getBoundingClientRect().top,active:r.getContents()[0].index,indices:r.getContents().map(c=>c.index)};
            } finally {section.load=load;}
            """,arguments:[:],in:nil,contentWorld:.page)
        let state=try XCTUnwrap(result as? [String:Any])
        XCTAssertEqual(state["active"] as? Int,2,"\(state)")
        XCTAssertEqual(state["before"] as? Double ?? 0,state["after"] as? Double ?? 999,accuracy:2,"\(state)")
        XCTAssertEqual(Set(state["indices"] as? [Int] ?? []),Set([1,2,3]))
    }

    func testNavigationReusesAnAdjacentChapterStillBeingPrepared() async throws {
        let (book,url)=try prepare("The Art of Noticing.epub",format:.epub)
        var prefs=preferences;prefs.scrolling=true
        let model=try show(book,url:url,readerPreferences:prefs)
        try await assertOpened(model,contains:"attention")
        let result=try await model.webView?.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
            const ready=async index=>{const end=performance.now()+8000;while(!r.getContents().some(c=>c.index===index&&c.doc?.body)){if(performance.now()>end)throw new Error('Prepared chapter timed out');await sleep(10);}};
            await view.goTo(3);await ready(2);
            const section=view.book.sections[1],load=section.load;
            let loads=0,preparedDoc;const events=[];
            const state=()=>r.getContents().map(c=>c.index);
            section.load=async()=>{loads++;events.push({type:'read',loads,state:state(),stack:new Error().stack});await sleep(150);return load();};
            const loaded=({detail})=>{events.push({type:'load',index:detail.index,preload:!!detail.preload,state:state()});if(detail.index===1&&detail.preload)preparedDoc=detail.doc;};
            r.addEventListener('load',loaded);
            try {
                await view.goTo(2);events.push({type:'at2',state:state()});await sleep(20);events.push({type:'before1',state:state()});await view.goTo(1);await ready(1);
                return {loads,events,active:r.getContents()[0].index,reused:r.getContents()[0].doc===preparedDoc,documents:r.getContents().length};
            } finally {section.load=load;r.removeEventListener('load',loaded);}
            """,arguments:[:],in:nil,contentWorld:.page)
        let state=try XCTUnwrap(result as? [String:Any])
        XCTAssertEqual(state["loads"] as? Int,1,"An in-flight neighbor must not be cancelled and read again: \(state)")
        XCTAssertEqual(state["active"] as? Int,1)
        XCTAssertEqual(state["reused"] as? Bool,true)
        XCTAssertLessThanOrEqual(state["documents"] as? Int ?? 99,3)
    }

    func testSelectingVisibleNeighborKeepsItsOwnCFIWithoutMovingScrollPassage() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        var prefs=preferences; prefs.scrolling=true
        let model=try show(book,url:url,readerPreferences:prefs)
        try await assertOpened(model,contains:"attention")
        let web=try XCTUnwrap(model.webView)
        let passage=try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
            await view.goTo(1);
            const end=performance.now()+8000;
            while(!r.getContents().some(c=>c.index===2&&c.doc?.body)) {if(performance.now()>end)throw new Error('Neighbor not ready');await sleep(10);}
            const next=r.getContents().find(c=>c.index===2).doc,frame=next.defaultView.frameElement,container=frame.parentElement.parentElement;
            const offset=frame.parentElement.getBoundingClientRect().top-container.getBoundingClientRect().top+container.scrollTop;
            container.scrollTop=offset-container.clientHeight*0.45;await sleep(300);
            return view.lastLocation.cfi;
            """,arguments:[:],in:nil,contentWorld:.page) as? String
        let locator=try XCTUnwrap(passage)
        try await waitUntil {model.locator==locator}
        let result=try await web.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,doc=r.getContents().find(c=>c.index===2).doc;
            const container=doc.defaultView.frameElement.parentElement.parentElement,top=container.scrollTop,active=r.getContents()[0].index;
            const range=doc.createRange(),node=doc.querySelector('p').firstChild;
            range.setStart(node,2);range.setEnd(node,12);
            const selection=doc.getSelection();selection.removeAllRanges();selection.addRange(range);
            const expected=view.getCFI(2,range),chapter=view.getProgressOf(2,range).tocItem?.label;
            await new Promise(resolve=>setTimeout(resolve,100));
            return {text:selection.toString(),expected,chapter,active,afterActive:r.getContents()[0].index,top,afterTop:container.scrollTop};
            """,arguments:[:],in:nil,contentWorld:.page)
        let state=try XCTUnwrap(result as? [String:Any]),text=try XCTUnwrap(state["text"] as? String)
        try await waitUntil {model.selectedReadingContext()?.text==text}
        let context=try XCTUnwrap(model.selectedReadingContext())
        XCTAssertEqual(context.locator,state["expected"] as? String,"The quote belongs to the selected neighboring chapter")
        XCTAssertEqual(context.chapter,state["chapter"] as? String)
        XCTAssertEqual(model.locator,locator,"Selecting an already visible neighbor must preserve the reading passage")
        XCTAssertEqual(state["active"] as? Int,1)
        XCTAssertEqual(state["afterActive"] as? Int,1)
        XCTAssertEqual(state["top"] as? Double ?? 0,state["afterTop"] as? Double ?? 999,accuracy:1)
        let snapshot=try await model.readingChatContext()
        XCTAssertEqual(snapshot?.locator,context.locator)
        XCTAssertEqual(snapshot?.text,text)
    }

    func testContinuousScrollEvictsDistantChaptersAndReleasesQueuedResourcesOnClose() async throws {
        let (book, url) = try prepare("MemoryStress.epub", format: .epub, fixtures: true)
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, readerPreferences: prefs)
        try await waitUntil { model.isReady || model.error != nil }
        let web = try XCTUnwrap(model.webView)
        let result = try await web.callAsyncJavaScript("""
            const active=new Map(),create=URL.createObjectURL.bind(URL),revoke=URL.revokeObjectURL.bind(URL);
            let peakCount=0,peakBytes=0,maxDocuments=0,maxFrames=0;
            const errors=[],error=console.error;console.error=(...args)=>{errors.push(args.map(String).join(' '));error(...args);};
            URL.createObjectURL=blob=>{const url=create(blob);active.set(url,blob.size);peakCount=Math.max(peakCount,active.size);peakBytes=Math.max(peakBytes,[...active.values()].reduce((a,b)=>a+b,0));return url;};
            URL.revokeObjectURL=url=>{active.delete(url);revoke(url);};
            const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
            try {
                await window.Leaf.open(config);
                const view=document.querySelector('foliate-view'),r=view.renderer,count=view.book.sections.length;
                const ready=async()=>{
                    const until=performance.now()+8000;
                    while(performance.now()<until){
                        if(r.getContents().some(x=>!x.doc))throw new Error('Null mounted document: '+JSON.stringify(r.getContents().map(x=>({index:x.index,doc:!!x.doc,connected:x.doc?.defaultView?.frameElement?.isConnected})))+' errors='+JSON.stringify(errors));
                        if(r.getContents().length===3 && r.getContents().every(x=>x.doc.URL!=='about:blank' && x.doc.body.textContent.trim())){await sleep(20);return;}
                        await sleep(10);
                    }
                    throw new Error('Bounded nearby chapters did not finish');
                };
                for(let n=0;n<48;n++){
                    await view.goTo(1+(n*37)%(count-2));await ready();
                    const contents=r.getContents();
                    maxDocuments=Math.max(maxDocuments,contents.length);
                    maxFrames=Math.max(maxFrames,contents[0].doc.defaultView.frameElement.getRootNode().querySelectorAll('iframe').length);
                    const current=contents[0].index;
                    if(contents.some(x=>Math.abs(x.index-current)>1))throw new Error('Distant chapter retained');
                }
                // Close with an adjacent chapter read still queued/in flight.
                await view.goTo(20);window.Leaf.close();await sleep(350);
                return {count,peakCount,peakBytes,maxDocuments,maxFrames,afterClose:active.size};
            } finally { URL.createObjectURL=create;URL.revokeObjectURL=revoke;console.error=error; }
            """, arguments: ["config": ["name":"MemoryStress.epub","format":"epub","locator":"","preferences":prefs.payload]], in:nil,contentWorld:.page)
        let metrics = try XCTUnwrap(result as? [String:Int])
        XCTAssertGreaterThanOrEqual(metrics["count"] ?? 0,128)
        XCTAssertEqual(metrics["maxDocuments"],3)
        XCTAssertLessThanOrEqual(metrics["maxFrames"] ?? 99,5)
        XCTAssertLessThanOrEqual(metrics["peakCount"] ?? 99,24)
        XCTAssertLessThanOrEqual(metrics["peakBytes"] ?? .max,16*1024*1024)
        XCTAssertEqual(metrics["afterClose"],0)
        let attachment = XCTAttachment(data:try JSONEncoder().encode(metrics),uniformTypeIdentifier:"public.json")
        attachment.name="Scroll chapter-window resource bounds and queued-close cleanup";attachment.lifetime = .keepAlways;add(attachment)
    }
    func testContinuousScrollWindowStylesAndSavedCFIAcrossEveryTextSizeAndFlowSwitch() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        var prefs = preferences; prefs.scrolling = true
        let model = try show(book, url: url, readerPreferences: prefs)
        try await assertOpened(model, contains: "attention")
        let result = try await model.webView?.callAsyncJavaScript("""
            const view=document.querySelector('foliate-view'),r=view.renderer,sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
            await view.goTo(1);await sleep(250);
            const doc=r.getContents()[0].doc,range=doc.createRange(),p=doc.querySelector('p').firstChild;
            range.setStart(p,8);range.setEnd(p,20);
            const saved=view.getCFI(1,range),text=range.toString(),rows=[],events=[];
            const measure=()=>{const current=r.getContents()[0],frame=current.doc.defaultView.frameElement,container=frame.parentElement.parentElement;return {index:current.index,top:container.scrollTop,frameY:frame.getBoundingClientRect().top,start:r.start,locator:view.lastLocation?.cfi};};
            r.addEventListener('relocate',({detail})=>{events.push({reason:detail.reason,...measure()});if(events.length>16)events.shift();});
            await view.goTo(saved);
            const initial={...measure(),visible:window.Leaf.isLocationVisible(saved)};
            for(const scrolling of [true,false,true])for(let size=12;size<=32;size++){
                const font=['Georgia','Palatino','System'][(size-12)%3],margin=[8,20,48][(size-12)%3],theme=themes[(size-12)%themes.length];
                window.Leaf.applyPreferences({...base,...theme,scrolling,font,fontSize:size,horizontalMargin:margin});
                await sleep(70);
                const contents=r.getContents();
                const valid=contents.every(({doc})=>{
                    const root=doc.defaultView.getComputedStyle(doc.documentElement);
                    return Math.abs(parseFloat(root.fontSize)-size)<0.1 && root.colorScheme===theme.colorScheme
                        && [...doc.querySelector('p').getClientRects()].every(rect=>Math.abs(rect.width-(view.clientWidth-2*margin))<2);
                });
                rows.push({scrolling,size,font,margin,valid,initial,state:measure(),events:[...events],visible:window.Leaf.isLocationVisible(saved),documents:contents.length,
                    sameText:view.resolveNavigation(saved).anchor(doc).toString()===text,
                    actual:contents.map(({index,doc})=>({index,size:doc.defaultView.getComputedStyle(doc.documentElement).fontSize,
                        scheme:doc.defaultView.getComputedStyle(doc.documentElement).colorScheme,
                        widths:[...doc.querySelector('p').getClientRects()].map(rect=>rect.width),expectedWidth:view.clientWidth-2*margin,
                        styles:[...doc.querySelectorAll('style')].map(s=>({namespace:s.namespaceURI,applied:!!s.sheet}))}))});
            }
            return rows;
            """, arguments:["base":prefs.payload,"themes":[ReadingTheme.day,ReadingTheme.paper,ReadingTheme.night].map { ReaderPreferences(fontSize:19,lineHeight:1.65,font:"Georgia",theme:$0,scrolling:true).payload }],in:nil,contentWorld:.page)
        let rows = try XCTUnwrap(result as? [[String:Any]])
        XCTAssertEqual(rows.count,63)
        for row in rows {
            XCTAssertEqual(row["valid"] as? Bool,true,"\(row)")
            XCTAssertEqual(row["visible"] as? Bool,true,"\(row)")
            XCTAssertEqual(row["sameText"] as? Bool,true,"\(row)")
            XCTAssertLessThanOrEqual(row["documents"] as? Int ?? 99,(row["scrolling"] as? Bool) == true ? 3 : 1)
        }
        let attachment = XCTAttachment(data:try JSONSerialization.data(withJSONObject:rows),uniformTypeIdentifier:"public.json")
        attachment.name="Nearby chapter styles and saved CFI at 12–32 pt in both flows";attachment.lifetime = .keepAlways;add(attachment)
    }
    func testPlainTextRenders() async throws {
        let (book, url) = try prepare("A Field Guide to Slow Days.txt", format: .txt)
        try await assertOpened(show(book, url: url), contains: "morning")
    }
    func testEveryThemeUpdatesRenderedColorsWithoutChangingPassageOrGeometry() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        let web = try XCTUnwrap(model.webView)
        let themes: [[String: Any]] = ReadingTheme.allCases.map { theme in
            var prefs = preferences; prefs.theme = theme
            return ["id": theme.id, "preferences": prefs.payload]
        }
        for size in [CGSize(width: 390, height: 720), CGSize(width: 720, height: 390)] {
            window?.frame.size = size
            try await Task.sleep(for: .milliseconds(300))
            let result = try await web.callAsyncJavaScript("""
                const view = document.querySelector('foliate-view'), renderer = view.renderer;
                const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
                const rows = [];
                for (const scrolling of [false, true]) {
                  for (const [index, font] of ['Georgia','Palatino','System'].entries()) {
                    const fontSize = [12,22,32][index], horizontalMargin = [12,20,36][index];
                    const settings = {...themes[0].preferences, scrolling, font, fontSize, horizontalMargin};
                    window.Leaf.applyPreferences(settings); await sleep(180);
                    await view.goToFraction(0.4); await sleep(120);
                    const doc = renderer.getContents()[0].doc;
                    const originalText = doc.body.textContent;
                    const saved = view.lastLocation.cfi;
                    const before = doc.querySelector('p').getBoundingClientRect().width;
                    for (const theme of themes) {
                      window.Leaf.applyPreferences({...settings, ...theme.preferences, scrolling, font, fontSize, horizontalMargin});
                      await sleep(150);
                      const current = renderer.getContents()[0].doc;
                      const style = current.defaultView.getComputedStyle(current.querySelector('p'));
                      const rootStyle = current.defaultView.getComputedStyle(current.documentElement);
                      const probe = current.createElement('span'); current.body.append(probe);
                      probe.style.color = theme.preferences.foreground;
                      const expectedInk = current.defaultView.getComputedStyle(probe).color;
                      probe.style.color = theme.preferences.background;
                      const expectedPage = current.defaultView.getComputedStyle(probe).color;
                      probe.remove();
                      rows.push({theme:theme.id, scrolling, font, fontSize, horizontalMargin,
                        expectedInk, expectedPage, ink:style.color, page:rootStyle.backgroundColor,
                        scheme:rootStyle.colorScheme, expectedScheme:theme.preferences.colorScheme,
                        sameDocument:current===doc, sameText:originalText===current.body.textContent,
                        width:current.querySelector('p').getBoundingClientRect().width, before,
                        actualSize:parseFloat(style.fontSize), keptPassage:window.Leaf.isLocationVisible(saved),
                        documents:renderer.getContents().length});
                    }
                  }
                }
                return rows;
                """, arguments: ["themes": themes], in: nil, contentWorld: .page)
            let rows = try XCTUnwrap(result as? [[String: Any]])
            XCTAssertEqual(rows.count, ReadingTheme.allCases.count * 6)
            let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: rows), uniformTypeIdentifier: "public.json")
            attachment.name = "Theme geometry \(Int(size.width))x\(Int(size.height))"
            attachment.lifetime = .keepAlways; add(attachment)
            for row in rows {
                let label = "\(size) \(row)"
                XCTAssertEqual(row["ink"] as? String, row["expectedInk"] as? String, label)
                XCTAssertEqual(row["page"] as? String, row["expectedPage"] as? String, label)
                XCTAssertEqual(row["scheme"] as? String, row["expectedScheme"] as? String, label)
                XCTAssertEqual(row["sameDocument"] as? Bool, true, label)
                XCTAssertEqual(row["sameText"] as? Bool, true, label)
                XCTAssertEqual(row["keptPassage"] as? Bool, true, label)
                XCTAssertEqual(row["documents"] as? Int, 1, label)
                XCTAssertEqual(try XCTUnwrap(row["width"] as? Double), try XCTUnwrap(row["before"] as? Double), accuracy: 1, label)
                XCTAssertEqual(try XCTUnwrap(row["actualSize"] as? Double), try XCTUnwrap(row["fontSize"] as? Double), accuracy: 0.1, label)
            }
        }
    }

    func testBoldTextAtEverySizeAndTypefaceInPages() async throws { try await verifyBoldTypography(scrolling: false) }
    func testBoldTextAtEverySizeAndTypefaceInScroll() async throws { try await verifyBoldTypography(scrolling: true) }

    private func verifyBoldTypography(scrolling: Bool) async throws {
        let (book, url) = try prepare("ChapterDividerChinese.epub", format: .epub, fixtures: true)
        var base = preferences; base.scrolling = scrolling
        let model = try show(book, url: url, readerPreferences: base)
        // Match native book-opening checks: cold WebKit services can outlast
        //20s under parallel simulator load; this waits on readiness, not a fixed sleep.
        try await assertOpened(model, contains: "窗外", timeout: 60)
        let web = try XCTUnwrap(model.webView)
        var rows: [[String: Any]] = []
        for viewport in [CGSize(width: 390, height: 720), CGSize(width: 720, height: 390)] {
            window?.frame.size = viewport; try await Task.sleep(for: .milliseconds(250))
            for (index, face) in ReaderTypeface.allCases.enumerated() {
                base.font = face.rawValue
                let result = try await web.callAsyncJavaScript("""
                    const view=document.querySelector('foliate-view'),sleep=ms=>new Promise(r=>setTimeout(r,ms)),rows=[];
                    for (let size=12;size<=32;size++) {
                        const variant=(size+index)%3,margin=[12,20,36][variant],theme=themes[variant];
                        const settings={...base,...theme,fontSize:size,horizontalMargin:margin,boldText:false};
                        window.Leaf.applyPreferences(settings);
                        // Pages replaces its chapter stylesheet on every setting.
                        // Start this face's load before reading fonts.ready: the
                        // previous resolved promise can precede style resolution.
                        if (!base.scrolling && base.fontFile) await Promise.all(view.renderer.getContents().map(c=>c.doc.fonts.load(`${size}px "${base.font}"`,'阅读')));
                        await Promise.all(view.renderer.getContents().map(c=>c.doc.fonts.ready));await sleep(100);
                        const doc=view.renderer.getContents()[0].doc,p=doc.querySelector('p');
                        p.style.fontWeight='400';
                        const probe=doc.createElement('span');probe.textContent='阅读';probe.style.cssText='position:fixed;left:-1000px;font-weight:400';
                        const strong=doc.createElement('strong');strong.textContent='Bold';probe.append(strong);doc.body.append(probe);
                        const before=doc.body.textContent,saved=view.lastLocation.cfi;
                        const normal=doc.defaultView.getComputedStyle(probe).fontWeight,normalWidth=p.getBoundingClientRect().width;
                        window.Leaf.applyPreferences({...settings,boldText:true});
                        if (!base.scrolling && base.fontFile) await Promise.all(view.renderer.getContents().map(c=>c.doc.fonts.load(`${size}px "${base.font}"`,'阅读')));
                        await Promise.all(view.renderer.getContents().map(c=>c.doc.fonts.ready));await sleep(100);
                        const style=doc.defaultView.getComputedStyle(p),child=doc.defaultView.getComputedStyle(probe);
                        const glyph=doc.createRange();glyph.setStart(p.firstChild,0);glyph.setEnd(p.firstChild,1);
                        const rect=glyph.getBoundingClientRect(),frame=doc.defaultView.frameElement.getBoundingClientRect();
                        rows.push({size,font:base.font,margin,normal,weight:style.fontWeight,childWeight:child.fontWeight,synthesis:child.fontSynthesis,
                            actual:parseFloat(style.fontSize),glyphWidth:rect.width,left:rect.left+frame.left,right:rect.right+frame.left,
                            paragraphWidth:p.getBoundingClientRect().width,normalWidth,viewportWidth:view.clientWidth,
                            visible:window.Leaf.isLocationVisible(saved),sameText:before===doc.body.textContent,
                            loaded:view.renderer.getContents().length,
                            fontLoaded:!base.fontFile||[...doc.fonts].some(f=>f.family.replace(/"/g,'')===base.font&&f.status==='loaded')});
                        window.Leaf.applyPreferences({...settings,boldText:false});await sleep(80);
                        rows[rows.length-1].restoredWeight=doc.defaultView.getComputedStyle(probe).fontWeight;
                        rows[rows.length-1].authoredBold=doc.defaultView.getComputedStyle(strong).fontWeight;
                        probe.remove();
                    }
                    window.Leaf.applyPreferences({...base,boldText:true,fontSize:19});await sleep(120);
                    return rows;
                    """, arguments: ["base": base.payload, "index": index,
                        "themes": [ReadingTheme.day, .paper, .night].map { theme -> [String: Any] in var prefs = base; prefs.theme = theme; return prefs.payload }], in: nil, contentWorld: .page)
                for row in try XCTUnwrap(result as? [[String: Any]]) {
                    let label = "\(scrolling ? "Scroll" : "Pages") \(face.title) \(viewport) \(row)"
                    XCTAssertEqual(row["normal"] as? String, "400", label)
                    XCTAssertEqual(row["weight"] as? String, "700", label); XCTAssertEqual(row["childWeight"] as? String, "700", label)
                    XCTAssertEqual(row["restoredWeight"] as? String, "400", label)
                    XCTAssertGreaterThanOrEqual(Double(row["authoredBold"] as? String ?? "0") ?? 0, 700, label)
                    XCTAssertTrue((row["synthesis"] as? String ?? "").contains("weight"), label)
                    XCTAssertEqual(try XCTUnwrap(row["actual"] as? Double), try XCTUnwrap(row["size"] as? Double), accuracy: 0.1, label)
                    XCTAssertEqual(try XCTUnwrap(row["glyphWidth"] as? Double), try XCTUnwrap(row["size"] as? Double), accuracy: 1, label)
                    let width = try XCTUnwrap(row["paragraphWidth"] as? Double)
                    if scrolling {
                        XCTAssertEqual(width, min(680, try XCTUnwrap(row["viewportWidth"] as? Double) - 2 * (row["margin"] as? Double ?? 0)), accuracy: 2, label)
                    } else {
                        // Landscape Pages may use two columns. Bold must keep the
                        // normal column width, rather than reserving a text gutter.
                        XCTAssertEqual(width, try XCTUnwrap(row["normalWidth"] as? Double), accuracy: 2, label)
                        XCTAssertGreaterThan(width, 280, label)
                        // Pages divides the spread into columns; unlike Scroll,
                        // max-inline-size chooses the count, not a hard width cap.
                        XCTAssertLessThanOrEqual(width, try XCTUnwrap(row["viewportWidth"] as? Double) - 2 * (row["margin"] as? Double ?? 0) + 2, label)
                    }
                    XCTAssertTrue(row["visible"] as? Bool == true, label); XCTAssertTrue(row["sameText"] as? Bool == true, label)
                    XCTAssertTrue(row["fontLoaded"] as? Bool == true, label)
                    XCTAssertLessThanOrEqual(row["loaded"] as? Int ?? 99, scrolling ? 3 : 1, label)
                    rows.append(row)
                }
                if face == .georgia || face == .wenKai {
                    let snapshot: UIImage? = await withCheckedContinuation { continuation in
                        web.takeSnapshot(with: nil) { image, error in XCTAssertNil(error); continuation.resume(returning: image) }
                    }
                    let attachment = XCTAttachment(image: try XCTUnwrap(snapshot)); attachment.name = "Bold \(scrolling ? "Scroll" : "Pages") \(face.title) \(Int(viewport.width)) wide"; attachment.lifetime = .keepAlways; add(attachment)
                }
            }
        }
        XCTAssertEqual(rows.count, 2 * ReaderTypeface.allCases.count * 21)
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]), uniformTypeIdentifier: "public.json")
        attachment.name = "Bold typography matrix \(scrolling ? "Scroll" : "Pages")"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertNil(model.error)
    }

    func testEveryTextSizeAcrossScrollAndPageLayout() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        _ = try await waitForLayout(model, preferences: preferences)
        let web = try XCTUnwrap(model.webView)
        let result = try await web.callAsyncJavaScript("""
            const view = document.querySelector('foliate-view');
            const renderer = view.renderer;
            const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
            const results = [];
            await view.goToFraction(0.4);
            await sleep(100);
            for (const [fontIndex,font] of ['Georgia','Palatino','System'].entries()) {
              const horizontalMargin = [12,20,36][fontIndex];
              const background = ['#FFFFFF','#F4EDDD','#17232E'][fontIndex];
              const foreground = ['#263440','#493F30','#D7DEE4'][fontIndex];
              const colorScheme = fontIndex === 2 ? 'dark' : 'light';
              for (const scrolling of [true, false]) {
                const sizes = Array.from({length:21}, (_, i) => scrolling ? i + 12 : 32 - i);
                for (const fontSize of sizes) {
                    const saved = view.lastLocation.cfi;
                    window.Leaf.applyPreferences({...base, scrolling, fontSize, font, horizontalMargin, background, foreground, colorScheme});
                    await sleep(130);
                    const doc = renderer.getContents()[0].doc;
                    const p = doc.querySelector('p');
                    const style = doc.defaultView.getComputedStyle(p);
                    const root = doc.documentElement;
                    const glyph = doc.createRange();
                    glyph.setStart(p.firstChild, 0); glyph.setEnd(p.firstChild, 1);
                    const rect = glyph.getBoundingClientRect();
                    const savedRange = view.resolveCFI(saved).anchor(doc);
                    savedRange.collapse(true);
                    if (savedRange.startContainer.nodeType === 3 && savedRange.startOffset < savedRange.startContainer.length)
                        savedRange.setEnd(savedRange.startContainer, savedRange.startOffset + 1);
                    const savedRect = savedRange.getBoundingClientRect();
                    results.push({scrolling, font, horizontalMargin, requested:fontSize, actual:parseFloat(style.fontSize),
                        saved, current:view.lastLocation.cfi, savedTop:savedRect.top, savedBottom:savedRect.bottom,
                        lineHeight:parseFloat(style.lineHeight), glyphWidth:rect.width, glyphHeight:rect.height,
                        paragraphWidth:p.getBoundingClientRect().width, bodyWidth:doc.body.clientWidth,
                        rootWidth:root.clientWidth, rootHeight:root.clientHeight, viewportWidth:view.clientWidth,
                        viewportHeight:view.clientHeight, start:renderer.start, size:renderer.size,
                        visibleCharacters:view.lastLocation.range.toString().replace(/\\s/g, '').length,
                        keptPassage:window.Leaf.isLocationVisible(saved)});
                }
            }
            }
            return results;
            """, arguments: ["base": preferences.payload], in: nil, contentWorld: .page)
        let metrics = try XCTUnwrap(result as? [[String: Any]])
        XCTAssertEqual(metrics.count, 126)
        let data = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "Every font size and flow geometry"; attachment.lifetime = .keepAlways; add(attachment)
        for row in metrics {
            let size = try XCTUnwrap(row["requested"] as? Double)
            let scrolling = row["scrolling"] as? Bool == true
            let label = "\(scrolling ? "Scroll" : "Pages") \(row["font"] ?? "") at \(size) pt"
            XCTAssertEqual(try XCTUnwrap(row["actual"] as? Double), size, accuracy: 0.1, label)
            XCTAssertEqual(try XCTUnwrap(row["glyphWidth"] as? Double), size, accuracy: 1, label)
            XCTAssertEqual(try XCTUnwrap(row["lineHeight"] as? Double), size * preferences.lineHeight, accuracy: 0.2, label)
            XCTAssertEqual(try XCTUnwrap(row["paragraphWidth"] as? Double),
                           try XCTUnwrap(row["viewportWidth"] as? Double) - 2 * (row["horizontalMargin"] as? Double ?? 0), accuracy: 2, label)
            XCTAssertTrue(row["keptPassage"] as? Bool == true, label)
            XCTAssertGreaterThan(try XCTUnwrap(row["visibleCharacters"] as? Double), 5, label)
        }
        XCTAssertNil(model.error)
    }
    /// Each bundled Chinese face must load inside the chapter documents and set the
    /// paragraphs at every size in both flows and orientations while the saved
    /// passage stays in view.
    func testBundledChineseTypefacesRenderAtEverySizeInBothFlowsAndOrientations() async throws {
        let (book, url) = try prepare("ChapterDividerChinese.epub", format: .epub, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        let web = try XCTUnwrap(model.webView)
        var rows: [[String: Any]] = []
        for viewport in [CGSize(width: 390, height: 720), CGSize(width: 720, height: 390)] {
            window?.frame.size = viewport; try await Task.sleep(for: .milliseconds(250))
            for scrolling in [false, true] {
                for (variant, face) in ReaderTypeface.bundled.enumerated() {
                    var prefs = preferences; prefs.scrolling = scrolling; prefs.font = face.rawValue
                    prefs.theme = [.day, .paper, .night, .sepia][variant]; prefs.horizontalMargin = [12, 20, 36, 20][variant]
                    let result = try await web.callAsyncJavaScript("""
                        const view=document.querySelector('foliate-view'),sleep=ms=>new Promise(r=>setTimeout(r,ms)),results=[];
                        for (const fontSize of sizes) {
                            const saved=view.lastLocation.cfi;
                            window.Leaf.applyPreferences({...base,fontSize});
                            await Promise.all(view.renderer.getContents().map(c=>c.doc.fonts.ready));await sleep(120);
                            const doc=view.renderer.getContents()[0].doc,p=doc.querySelector('p'),style=doc.defaultView.getComputedStyle(p);
                            const face=[...doc.fonts].find(f=>f.family.replace(/"/g,'')===base.font);
                            const glyph=doc.createRange();glyph.setStart(p.firstChild,0);glyph.setEnd(p.firstChild,1);
                            const rect=glyph.getBoundingClientRect(),frame=doc.defaultView.frameElement.getBoundingClientRect();
                            results.push({fontSize,family:style.fontFamily,status:face?.status??'missing',actual:parseFloat(style.fontSize),
                                glyphWidth:rect.width,glyphLeft:rect.left+frame.left,glyphRight:rect.right+frame.left,
                                paragraphWidth:p.getBoundingClientRect().width,viewportWidth:view.clientWidth,
                                keptPassage:window.Leaf.isLocationVisible(saved),
                                visibleCharacters:view.lastLocation.range.toString().replace(/\\s/g,'').length});
                        }
                        return results;
                        """, arguments: ["base": prefs.payload, "sizes": Array(12...32)], in: nil, contentWorld: .page)
                    for row in try XCTUnwrap(result as? [[String: Any]]) {
                        let size = try XCTUnwrap(row["fontSize"] as? Double)
                        let label = "\(scrolling ? "Scroll" : "Pages") \(face.title) at \(size) pt in \(Int(viewport.width))×\(Int(viewport.height))"
                        XCTAssertEqual(row["status"] as? String, "loaded", label)
                        // The bundled face must lead the computed list. iOS 27.2 WebKit serialises the
                        // family without quotes ("LXGW WenKai Lite, serif"); 26.5 quoted it.
                        let leading = (row["family"] as? String ?? "").split(separator: ",").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" '")) }
                        XCTAssertEqual(leading, face.rawValue, "\(label): \(row["family"] ?? "")")
                        XCTAssertEqual(try XCTUnwrap(row["actual"] as? Double), size, accuracy: 0.1, label)
                        // Han glyphs are one em wide in every bundled face.
                        XCTAssertEqual(try XCTUnwrap(row["glyphWidth"] as? Double), size, accuracy: 1, label)
                        XCTAssertGreaterThanOrEqual(try XCTUnwrap(row["glyphLeft"] as? Double), -1, label)
                        XCTAssertLessThanOrEqual(try XCTUnwrap(row["glyphRight"] as? Double), viewport.width + 1, label)
                        let paragraphWidth = try XCTUnwrap(row["paragraphWidth"] as? Double)
                        XCTAssertGreaterThan(paragraphWidth, 300, label)
                        XCTAssertLessThanOrEqual(paragraphWidth, try XCTUnwrap(row["viewportWidth"] as? Double) - 2 * prefs.horizontalMargin + 2, label)
                        XCTAssertTrue(row["keptPassage"] as? Bool == true, label)
                        XCTAssertGreaterThan(try XCTUnwrap(row["visibleCharacters"] as? Double), 5, label)
                        rows.append(row.merging(["face": face.rawValue, "scrolling": scrolling, "viewport": [viewport.width, viewport.height]]) { $1 })
                    }
                }
            }
        }
        XCTAssertEqual(rows.count, 2 * 2 * 4 * 21)
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "Chinese typefaces at every size"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertNil(model.error)
    }
    /// A jump keeps the spot reading left; page turns do not; the first spot
    /// survives further jumps; returning shows it again and clears the point.
    func testJumpsRememberTheReadingSpotUntilYouReturnInBothFlows() async throws {
        let (book, url) = try prepare("The Art of Noticing.epub", format: .epub)
        for scrolling in [false, true] {
            var prefs = preferences; prefs.scrolling = scrolling
            let model = try show(book, url: url, readerPreferences: prefs)
            // A freshly booted simulator can take WebKit longer than the usual open wait.
            try await waitUntil({ model.isReady || model.error != nil }, timeout: 60)
            try await assertOpened(model, contains: "attention")
            let label = scrolling ? "Scroll" : "Pages"
            func expect(_ what: String, _ condition: () -> Bool) async throws {
                let deadline = Date().addingTimeInterval(20)
                while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertTrue(condition(), "\(label): \(what) — fraction=\(model.fraction) locator=\(model.locator) point=\(String(describing: model.returnPoint))")
            }
            // Let the first relocate land before driving the reader.
            try await expect("the book reports its first location") { !model.locator.isEmpty }
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertNil(model.returnPoint, label)
            let start = model.fraction
            model.send("next"); try await expect("a page turn moves forward") { model.fraction > start }
            XCTAssertNil(model.returnPoint, "\(label): page turns are reading, not jumps")
            // Scroll keeps loading its chapter window after a page turn; a seek
            // issued over that load never relocates, so let it finish first.
            try await Task.sleep(for: .milliseconds(800))
            let origin = model.locator, originFraction = model.fraction
            model.send("seek", value: 0.85); try await expect("the progress jump lands") { model.fraction > 0.6 }
            XCTAssertEqual(model.returnPoint?.locator, origin, label)
            XCTAssertEqual(model.returnPoint?.label, "\(Int(originFraction * 100))%", label)
            model.send("navigate", value: model.chapters[1].href)
            try await expect("the Contents jump lands") { model.currentChapterID == model.chapters[1].id }
            XCTAssertEqual(model.returnPoint?.locator, origin, "\(label): the first spot is kept across further jumps")
            // Let the jump settle (Scroll keeps loading neighbouring chapters after the
            // relocate); a return issued over an in-flight navigation would overlap it.
            try await Task.sleep(for: .milliseconds(800))
            model.returnToReadingPoint()
            XCTAssertNil(model.returnPoint, label)
            let encoded = String(decoding: try JSONEncoder().encode(origin), as: UTF8.self)
            let probe = """
                JSON.stringify({visible:window.Leaf.isLocationVisible(\(encoded)), current:window.Leaf.currentLocation(),
                  contents:document.querySelector('foliate-view').renderer.getContents().map(c=>c.index)})
                """
            var state = ""
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                state = try await model.webView?.evaluateJavaScript(probe) as? String ?? ""
                if state.contains("\"visible\":true") { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let attachment = XCTAttachment(string: "origin=\(origin) fraction=\(originFraction) model.fraction=\(model.fraction) state=\(state)")
            attachment.name = "\(label) return state"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertTrue(state.contains("\"visible\":true"), "\(label): returning must show the passage reading left: \(state)")
            try await expect("the model's progress is back at the spot") { abs(model.fraction - originFraction) < 0.02 }
            try await Task.sleep(for: .milliseconds(400))
            // The next jump records where the reader now is. That is the visible spot
            // checked above; Scroll on iOS 27.2 reports it from the start of the same
            // line (a few characters before the saved CFI), so compare with the
            // reported location rather than the original offset.
            let returned = model.locator
            model.send("seek", value: 0.5)
            XCTAssertEqual(model.returnPoint?.locator, returned, label)
            // A trailing relocate that still reports the spot must not take a fresh point down.
            model.receive(["type": "relocate", "locator": returned, "fraction": originFraction])
            XCTAssertNotNil(model.returnPoint, "\(label): the point stays until the reader has left and come back")
            try await expect("the second jump marks the point as left") { model.returnPoint?.left == true }
            model.dismissReturnPoint(); XCTAssertNil(model.returnPoint, label)
            try await Task.sleep(for: .milliseconds(400))
            model.send("seek", value: 0.1); XCTAssertNotNil(model.returnPoint, label)
            try await expect("the third jump lands") { model.fraction < 0.3 }
            model.reload(); XCTAssertNil(model.returnPoint, "\(label): a reload drops the point")
        }
    }
    func testPDFJumpRemembersThePageUntilYouReturn() throws {
        let (book, url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
        self.model = model
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        model.configurePDF(view, url: url)
        model.send("next"); model.pdfPageChanged()
        XCTAssertEqual(model.locator, "pdf:1"); XCTAssertNil(model.returnPoint)
        model.send("seek", value: 1.0); model.pdfPageChanged()
        XCTAssertEqual(model.locator, "pdf:3")
        XCTAssertEqual(model.returnPoint, ReaderModel.ReturnPoint(locator: "pdf:1", fraction: 1.0 / 3.0, label: "33%", left: true))
        model.send("navigate", value: "pdf:0"); model.pdfPageChanged()
        XCTAssertEqual(model.returnPoint?.locator, "pdf:1")
        model.returnToReadingPoint(); model.pdfPageChanged()
        XCTAssertEqual(model.locator, "pdf:1"); XCTAssertNil(model.returnPoint)
        model.send("seek", value: 1.0); model.pdfPageChanged()
        XCTAssertNotNil(model.returnPoint)
        // Reading back to the page by hand clears it too.
        model.send("previous"); model.pdfPageChanged(); model.send("previous"); model.pdfPageChanged()
        XCTAssertEqual(model.locator, "pdf:1"); XCTAssertNil(model.returnPoint)
    }
    private func pageMetrics(_ model: ReaderModel) async throws -> [String: Double] {
        let result = try await model.webView?.evaluateJavaScript("""
            (() => {
                const view = document.querySelector('foliate-view');
                const doc = view.renderer.getContents()[0].doc;
                const style = doc.defaultView.getComputedStyle(doc.querySelector('p'));
                const rootStyle = doc.defaultView.getComputedStyle(doc.documentElement);
                return { viewportHeight: view.clientHeight, contentHeight: doc.documentElement.clientHeight,
                    viewportWidth: view.clientWidth, columnWidth: parseFloat(rootStyle.columnWidth) || 0,
                    sidePadding: parseFloat(rootStyle.paddingLeft),
                    scrolling: Number(view.renderer.getAttribute('flow') === 'scrolled'),
                    fontSize: parseFloat(style.fontSize), lineHeight: parseFloat(style.lineHeight),
                    paragraphSpacing: parseFloat(style.marginBottom),
                    visibleCharacters: view.lastLocation.range.toString().replace(/\\s/g, '').length };
            })()
            """)
        return try XCTUnwrap(result as? [String: Double])
    }
    private func waitForLayout(_ model: ReaderModel, preferences: ReaderPreferences) async throws -> [String: Double] {
        let deadline = Date().addingTimeInterval(8)
        var metrics: [String: Double] = [:]
        var settled = 0
        while Date() < deadline {
            let next = try await pageMetrics(model)
            let correct = abs((next["contentHeight"] ?? 0) - (next["viewportHeight"] ?? 0) + 2 * preferences.verticalMargin) < 2
                && abs((next["columnWidth"] ?? 0) - (next["viewportWidth"] ?? 0) + 2 * preferences.horizontalMargin) < 2
                && abs((next["fontSize"] ?? 0) - preferences.fontSize) < 0.1
                && abs((next["paragraphSpacing"] ?? 0) - preferences.paragraphSpacing * preferences.fontSize) < 0.1
            settled = correct && next == metrics ? settled + 1 : 0
            metrics = next
            if settled >= 3 { return metrics }
            try await Task.sleep(for: .milliseconds(75))
        }
        XCTFail("Page layout did not settle: \(metrics)")
        return metrics
    }
    func testPageDensityUsesFullHeightAndKeepsSavedPassage() async throws {
        let (book, url) = try prepare("Density.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "窗外")
        let initial = try await waitForLayout(model, preferences: preferences)
        XCTAssertGreaterThan(try XCTUnwrap(initial["contentHeight"]), try XCTUnwrap(initial["viewportHeight"]) * 0.9)
        model.send("seek", value: 0.45)
        try await waitUntil { model.fraction > 0.3 }
        let locator = model.locator
        let saved = String(decoding: try JSONEncoder().encode(locator), as: UTF8.self)
        let spacious = ReaderPreferences(fontSize: 25, lineHeight: 2, font: "Georgia", theme: .day, scrolling: false,
                                          horizontalMargin: 48, verticalMargin: 48, paragraphSpacing: 1.2)
        let host = try XCTUnwrap(window?.rootViewController as? UIHostingController<WebBookSurface>)
        host.rootView = WebBookSurface(model: model, url: url, preferences: spacious)
        let fewer = try await waitForLayout(model, preferences: spacious)
        let spaciousShowsSavedPassage = try await model.webView?.evaluateJavaScript("window.Leaf.isLocationVisible(\(saved))") as? Bool
        XCTAssertEqual(spaciousShowsSavedPassage, true)
        let compact = ReaderPreferences(fontSize: 17, lineHeight: 1.35, font: "Georgia", theme: .day, scrolling: false,
                                         horizontalMargin: 12, verticalMargin: 8, paragraphSpacing: 0.35)
        host.rootView = WebBookSurface(model: model, url: url, preferences: compact)
        let more = try await waitForLayout(model, preferences: compact)
        XCTAssertGreaterThan(try XCTUnwrap(more["visibleCharacters"]), try XCTUnwrap(fewer["visibleCharacters"]) * 1.5)
        let compactShowsSavedPassage = try await model.webView?.evaluateJavaScript("window.Leaf.isLocationVisible(\(saved))") as? Bool
        XCTAssertEqual(compactShowsSavedPassage, true)
        XCTAssertNil(model.error)
        let metrics = try JSONSerialization.data(withJSONObject: ["default": initial, "spacious": fewer, "compact": more], options: [.prettyPrinted, .sortedKeys])
        let result = XCTAttachment(data: metrics, uniformTypeIdentifier: "public.json")
        result.name = "Page density measurements"; result.lifetime = .keepAlways; add(result)
        let webView = try XCTUnwrap(model.webView)
        let image: UIImage? = await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: nil) { image, error in
                XCTAssertNil(error)
                continuation.resume(returning: image)
            }
        }
        let screenshot = XCTAttachment(image: try XCTUnwrap(image))
        screenshot.name = "Chinese compact page"; screenshot.lifetime = .keepAlways; add(screenshot)
        var scrolling = compact
        scrolling.scrolling = true
        host.rootView = WebBookSurface(model: model, url: url, preferences: scrolling)
        let deadline = Date().addingTimeInterval(5)
        var scrolled: [String: Double] = [:]
        while Date() < deadline {
            scrolled = try await pageMetrics(model)
            if scrolled["scrolling"] == 1, abs((scrolled["sidePadding"] ?? 0) - compact.horizontalMargin) < 1 { break }
            try await Task.sleep(for: .milliseconds(75))
        }
        XCTAssertEqual(scrolled["scrolling"], 1)
        XCTAssertEqual(try XCTUnwrap(scrolled["sidePadding"]), compact.horizontalMargin, accuracy: 1)
        let scrollShowsSavedPassage = try await model.webView?.evaluateJavaScript("window.Leaf.isLocationVisible(\(saved))") as? Bool
        XCTAssertEqual(scrollShowsSavedPassage, true)
    }
    func testMOBIWithPalmDOCCompressionRenders() async throws {
        let (book, url) = try prepare("Afternoon.mobi", format: .mobi, fixtures: true)
        try await assertOpened(show(book, url: url), contains: "afternoon")
    }
    func testEncryptedMOBIShowsUsefulError() async throws {
        let (book, url) = try prepare("Protected.mobi", format: .mobi, fixtures: true)
        let model = try show(book, url: url)
        try await waitUntil { model.error != nil }
        XCTAssertEqual(model.error, "This Kindle book is DRM-protected. Import a DRM-free copy.")
        XCTAssertFalse(model.isReady)
    }
    func testHTMLScriptsAreRemoved() async throws {
        let (book, url) = try prepare("Safe.html", format: .html, fixtures: true)
        let model = try show(book, url: url)
        try await assertOpened(model, contains: "safe passage")
        let executed = try await model.webView?.evaluateJavaScript("window.Leaf.visibleText().includes('SCRIPT EXECUTED')") as? Bool
        XCTAssertEqual(executed, false)
    }
    func testCBZRendersAndNavigates() async throws {
        let (book, url) = try prepare("Panels.cbz", format: .cbz, fixtures: true)
        let model = try show(book, url: url)
        try await waitUntil { model.isReady || model.error != nil }
        XCTAssertNil(model.error)
        XCTAssertEqual(model.chapters.count, 2)
        model.send("seek", value: 1.0)
        try await waitUntil { model.fraction > 0.5 }
    }
    func testReaderEdgeTapsFollowTheEffectiveLayout() async throws {
        for (file, format) in [("Panels.cbz", BookFormat.cbz), ("FixedPages.epub", .epub), ("The Art of Noticing.epub", .epub)] {
            let (book, url) = try prepare(file, format: format, fixtures: file != "The Art of Noticing.epub")
            let fixed = file != "The Art of Noticing.epub"
            for scrolling in [false, true] {
                var prefs = preferences
                prefs.scrolling = scrolling
                let model = try show(book, url: url, locator: "", readerPreferences: prefs)
                try await waitUntil { model.isReady || model.error != nil }
                XCTAssertNil(model.error)
                XCTAssertEqual(model.isFixedLayout, fixed, file)
                if scrolling, !fixed {
                    let web = try XCTUnwrap(model.webView)
                    let settled = try await web.callAsyncJavaScript("""
                        const view = document.querySelector('foliate-view');
                        await Promise.all(view.renderer.getContents().map(({ doc }) => doc.fonts.ready));
                        let previous = '', stable = 0;
                        for (let sample = 0; sample < 35; sample++) {
                            await new Promise(resolve => setTimeout(resolve, 80));
                            const current = window.Leaf.currentLocation();
                            stable = current && current === previous ? stable + 1 : 0;
                            if (stable >= 4) return current;
                            previous = current;
                        }
                        throw new Error('The Scroll viewport did not settle before the edge tap.');
                        """, arguments: [:], in: nil, contentWorld: .page)
                    let locator = try XCTUnwrap(settled as? String)
                    try await waitUntil { model.locator == locator }
                }
                let start = model.locator
                XCTAssertFalse(start.isEmpty)
                model.evaluate("tap", ["x": 0.9, "y": 0.5])
                if fixed || !scrolling {
                    try await waitUntil({ model.locator != start }, timeout: 5)
                    let next = model.locator
                    model.evaluate("tap", ["x": 0.1, "y": 0.5])
                    try await waitUntil({ model.locator != next }, timeout: 5)
                    XCTAssertEqual(model.locator, start)
                    XCTAssertFalse(model.controlsVisible)
                } else {
                    try await waitUntil { model.controlsVisible }
                    // Scroll can settle the end of its visible range while the
                    // chapter loads. The tap must leave the start at the same text.
                    XCTAssertEqual(try XCTUnwrap(BookCFI(model.locator)), try XCTUnwrap(BookCFI(start)))
                }
                model.webView?.stopLoading(); window?.isHidden = true; window = nil
            }
        }
    }
    func testPDFRendersSearchesAndNavigates() throws {
        let (book, url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let model = ReaderModel(bookID: book.id, library: try XCTUnwrap(store), initialLocator: nil)
        self.model = model
        let pdf = PDFView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        model.configurePDF(pdf, url: url)
        XCTAssertTrue(model.isReady)
        XCTAssertEqual(pdf.document?.pageCount, 4)
        model.search("coast")
        XCTAssertFalse(model.searchResults.isEmpty)
        model.send("navigate", value: "pdf:2")
        model.pdfPageChanged()
        XCTAssertEqual(model.locator, "pdf:2")
        XCTAssertEqual(model.fraction, 2.0 / 3.0, accuracy: 0.001)
    }
    func testPDFRestoresSavedPageAfterInitialLayoutBeforeWritingProgress() async throws {
        let (book, url) = try prepare("Notes from the Coast.pdf", format: .pdf)
        let library = try XCTUnwrap(store)
        library.setPosition(book.id, locator: "pdf:2", fraction: 2.0 / 3.0); library.flush()
        let model = ReaderModel(bookID: book.id, library: library, initialLocator: nil)
        self.model = model
        let pdf = ReaderPDFView(frame: .zero)
        pdf.autoScales = true; pdf.displayMode = .singlePageContinuous; pdf.displayDirection = .vertical
        model.configurePDF(pdf, url: url); model.pdfPageChanged()
        XCTAssertEqual(model.locator, "pdf:2", "Ignore PDFKit's default first page until layout can restore the saved page")
        XCTAssertEqual(library.book(book.id)?.locator, "pdf:2")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        let controller = UIViewController(); window.rootViewController = controller
        controller.view.addSubview(pdf); window.makeKeyAndVisible(); self.window = window
        pdf.frame = controller.view.bounds; pdf.setNeedsLayout(); pdf.layoutIfNeeded()
        try await waitUntil { pdf.currentPage === pdf.document?.page(at: 2) && model.locator == "pdf:2" }
        XCTAssertEqual(library.book(book.id)?.locator, "pdf:2")
        for index in [0, 3, 2, 0] {
            model.send("navigate", value: "pdf:\(index)"); model.pdfPageChanged()
            XCTAssertEqual(model.locator, "pdf:\(index)")
        }
    }
}

@MainActor private final class QuotePreviewTestState: ObservableObject {
    @Published var composing = false
}

private struct QuotePreviewReaderHarness: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var chat: ReaderChatSession
    @ObservedObject var state: QuotePreviewTestState
    let url: URL
    let format: BookFormat
    let preferences: ReaderPreferences
    var body: some View {
        ZStack(alignment: .bottom) {
            if format == .pdf { PDFBookSurface(model: model, url: url, theme: preferences.theme) }
            else { WebBookSurface(model: model, url: url, preferences: preferences) }
            ReaderChatPanel(session: chat, bookTitle: "Quote preview", isComposing: state.composing,
                onClose: {}, onSettings: {}, onButtonSettings: {}, onSend: {}, onResize: { _, _ in },
                onResizeStep: { _ in }, onResetSize: {})
                .frame(height: 280)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous)).padding(8)
        }
        .environment(\.leafTheme, preferences.theme)
        .foregroundStyle(preferences.theme.foreground).tint(preferences.theme.accent)
        .preferredColorScheme(preferences.theme.colorScheme)
        .onChange(of: model.liveSelection) { _, selection in chat.attachLiveSelection(selection, chatIsPresented: true) }
    }
}

@MainActor private final class CenteredReaderTestTap: UITapGestureRecognizer {
    override func location(in view: UIView?) -> CGPoint {
        CGPoint(x:(view?.bounds.width ?? 0)/2,y:(view?.bounds.height ?? 0)/2)
    }
}

/// A scroll view reporting chosen UIKit motion states, recording whether it was stopped.
@MainActor private final class ScriptedScroll: UIScrollView {
    private let scriptedDragging: Bool, scriptedTracking: Bool
    private var scriptedDecelerating: Bool
    private(set) var stopped = false
    init(dragging: Bool, decelerating: Bool, tracking: Bool) {
        scriptedDragging = dragging; scriptedDecelerating = decelerating; scriptedTracking = tracking
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isDragging: Bool { scriptedDragging && !stopped }
    override var isDecelerating: Bool { scriptedDecelerating }
    override var isTracking: Bool { scriptedTracking }
    @available(iOS 17.4, *)
    override func stopScrollingAndZooming() { stopped = true; scriptedDecelerating = false }
}

/// A touch on the media clock; `UITouch()` reports a zero timestamp.
@MainActor private final class TimedTouch: UITouch {
    private let at: TimeInterval
    init(at: TimeInterval) { self.at = at; super.init() }
    override var timestamp: TimeInterval { at }
}

@MainActor private final class MemorySchemeTask: NSObject, @MainActor WKURLSchemeTask {
    let request: URLRequest
    var response: HTTPURLResponse?
    var received = 0
    var largestChunk = 0
    var finished = false
    var error: Error?
    var onChunk: (() -> Void)?
    init(request: URLRequest) { self.request = request }
    func didReceive(_ response: URLResponse) { self.response = response as? HTTPURLResponse }
    func didReceive(_ data: Data) { received += data.count; largestChunk = max(largestChunk, data.count); onChunk?() }
    func didFinish() { finished = true }
    func didFailWithError(_ error: Error) { self.error = error }
}
