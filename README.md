# Leaf for iOS

A native ebook reader for iPhone and iPad: offline reading of EPUB, PDF and eleven other file types, read-aloud with Apple voices, highlights and voice notes, a book catalog with bestseller, Chinese and other public lists, a place to stop for today, reading goals and statistics, a map of where you read, sync through your own iCloud Drive, and an optional AI reading companion ("Ask Leaf") that works with your ChatGPT subscription or your own Anthropic API key. Built with SwiftUI, WebKit and PDFKit. Requires iOS 17 or later and Xcode 16 or later.

```mermaid
mindmap
  root((Leaf))
    Read
      EPUB · PDF · Kindle files · FB2 · CBZ · TXT · MD · HTML · RTF
      Pages or Scroll
      7 themes · 7 typefaces · 12–32 pt
      Contents · search · bookmarks · return pill
      Today's portion · Series
    Listen
      Apple voices, sentence highlight
      Lock Screen player
      Resume saved position
    Annotate
      Highlights in 4 colors
      Written notes
      Voice notes
      Markdown export
    Ask Leaf
      ChatGPT subscription · Anthropic
      Passage, page or the book so far
      Also on Discover, Bookmarks and Library
      Dictation · pictures · Markdown
    Discover
      Z-Library catalog
      Indie and NYT bestsellers
      起点 · 微信读书 · 豆瓣
      Gutenberg · Apple Books · prizes · Open Library
    Look back
      Where I read, on a map
      Reading statistics
      Reading goals and a reminder
    Sync
      iCloud Drive folder
      Library, reading positions, notes, chats, settings
```

For what each feature does, open Settings → Leaf guide. You can search in English or Chinese.

## Run

Open `LeafReader.xcodeproj`, select the **LeafReader** scheme and an iPhone or iPad simulator, and press Run. There are no package-manager dependencies. Device signing is set up for one team and its bundle identifier; with another account, choose your own team and a unique identifier under Signing & Capabilities.

`project.yml` is the source of truth for targets, version and Info.plist keys. After changing it, or after moving source files, regenerate the project with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
xcodegen generate
```

To build and test from the command line, name a simulator you have (`xcrun simctl list devices available`):

```bash
xcodebuild -project LeafReader.xcodeproj -scheme LeafReader -destination 'platform=iOS Simulator,name=<simulator name>' -derivedDataPath build test CODE_SIGNING_ALLOWED=NO
```

### TestFlight

TestFlight gets the same app as Release: the same bundle ID, name and team, so it updates the Leaf already on the phone. Archive with `xcodebuild archive -configuration Release`, run `python3 scripts/check_testflight_archive.py <archive> --team TXCLU6TPCW`, then export with `scripts/testflight-export-options.plist`. Xcode signs for the App Store at that step with the account signed in on the Mac; no API key is needed. Each upload needs a higher build number, and Leaf's data should be copied off the phone before the first installation from TestFlight. [docs/testflight.md](docs/testflight.md) has the commands, the privacy manifest and the encryption answer.

## How Leaf is put together

Four tabs sit on a handful of observable stores. Views never talk to the network or the file system directly: a store or session owns each concern, and the reader itself is a WebKit or PDFKit surface driven by a view model.

```mermaid
flowchart TB
    subgraph UI["Views (SwiftUI)"]
        direction LR
        Library["Library"]
        Discover["Discover"]
        Bookmarks["Bookmarks"]
        Settings["Settings"]
        Reader["Reader<br/>Pages · Scroll · PDF"]
        Chat["Ask Leaf panel<br/>+ floating twin button"]
    end
    subgraph Stores["Stores and sessions (@MainActor, ObservableObject)"]
        direction LR
        LibraryStore["LibraryStore<br/>books, positions, annotations"]
        ReaderModel["ReaderModel<br/>one open book"]
        ChatSession["ReaderChatSession<br/>one conversation"]
        AISettings["AISettingsStore<br/>provider + credentials"]
        ZLibraryStore["ZLibraryStore"]
        ListStores["BestsellerStore · WebNovelStore<br/>BookListStore · BookReviewStore"]
        Records["ReadingPlaceJournal · ReadingHistoryStore<br/>ReadingGoalStore · ReadingPortionStore"]
        ReadAloud["ReadAloudSession"]
        Sync["ICloudSync"]
    end
    subgraph Engines["Engines and services"]
        direction LR
        Foliate["foliate-js in WKWebView<br/>leaf-reader:// scheme"]
        PDFKit["PDFKit"]
        Providers["ChatProvider<br/>HTTP · ChatGPT OAuth"]
        Agent["ReadingAgent tools<br/>BookTextIndex"]
        History["ChatHistoryStore<br/>SQLite"]
        Catalog["ZLibraryClient over<br/>ZLibraryBrowserSession (WebKit)"]
        Feeds["Public book sites<br/>charts, lists and ratings"]
        Speech["AVSpeechSynthesizer<br/>MPNowPlayingInfoCenter"]
        Folder["SyncFolder<br/>coordinated iCloud Drive files"]
        Disk["LibraryDisk<br/>Documents/Leaf"]
        Support["Application Support<br/>one folder per record"]
    end
    Library & Bookmarks --> LibraryStore
    Reader --> ReaderModel --> Foliate & PDFKit
    Chat --> ChatSession --> Providers & Agent & History
    ChatSession --> AISettings
    Library & Discover --> ZLibraryStore --> Catalog
    Library & Discover --> ListStores --> Feeds
    Library & Reader --> Records --> Support
    Reader --> ReadAloud --> Speech
    Settings --> Sync --> Folder
    LibraryStore --> Disk
    Sync -.-> LibraryStore & History & Records
```

Of the reading records, sync carries only the Today's portion plans and the books goal. Where I read, reading history and the weekly goal stay on the device.

### Repository map

```text
LeafReader/
├── LeafReaderApp.swift        app entry, tab bar, store wiring
├── Models/                    Book, annotations, chat records, PDF locators, reading preferences
├── Services/
│   ├── Library/               LibraryStore, LibraryDisk, cover and metadata extraction
│   ├── Reader/                ReaderModel, asset handler for leaf-reader://, scroll diagnostics
│   ├── Chat/                  providers, ReaderChatSession, agent tools, history, retry, dictation
│   ├── Catalog/               Z-Library client and browser session, public charts and lists, ratings, cover search
│   ├── ReadingPlaces/         ReadingPlaceJournal (where each stretch was read), ReadingPlaceCapture (what earns a place), the recovery copy, on-device place names (GeoNames towns, neighbourhoods and remote settlements, parks, and "Near" the closest town)
│   ├── History/               reading clock and history store behind Reading statistics
│   ├── Goals/                 books goal, weekly goal, pace and the reminder
│   ├── Portion/               Today's portion: plans, where a stop falls, pace
│   ├── Speech/                read-aloud session, Apple voice catalog, sentence splitter
│   ├── Sync/                  ICloudSync, SyncFolder, synced record types
│   └── VoiceNotes/            recorder and clip files
├── Views/
│   ├── Library/ Reader/ Chat/ Catalog/ Places/ ReadingPlaces/ History/ Goals/ Guide/ Settings/
├── UITesting/                 DEBUG-only fixtures, probes and the launch-flag registry
└── Resources/
    ├── Reader/                index.html, bridge.js, foliate/, reader.css, bundled CJK fonts
    ├── FeatureGuide/          the text of the in-app guide, one JSON file per area
    ├── Places/                bundled place names
    ├── SeriesLocalization/    English and Simplified Chinese interface strings
    └── Samples/               four sample books seeded on first launch: an EPUB, an FB2, a PDF and a TXT
LeafReaderTests/               unit and rendered-WebKit tests (+ Fixtures/)
LeafReaderUITests/             XCUITest flows (+ Fixtures/)
docs/                          design notes; docs/feature-guide holds the guide's schema and inventory, docs/history past verification logs
scripts/                       feature guide check, simulator lease, job runner, coordination audit and dashboard
ThirdParty/                    pinned dependency manifest and local foliate-js changes
```

## Quote of the day

The top of the Library shows one short line a day, in its original words, with who it is from. The date alone picks it: 183 in English and 183 in Chinese, alternating with **Both**, and it changes at local midnight. A tap shows the source (where it stands, its date and the edition it was checked against), with **Share quote** and a way to the book when it is clear which book is meant. **Settings › Library › Quote of the day** offers Both, English, 中文 and Off; the choice syncs. With Off, and on a day without a quote, the greeting stands there at the same height. The quotes are in the app, in `DailyQuotes/quotes.json`: showing one sends nothing. The record format and the check are in [docs/daily-quotes.md](docs/daily-quotes.md).

## Reading a book

```mermaid
flowchart LR
    Files["Files app · Share sheet<br/>Discover download · iCloud Drive"] --> Import
    Import["LibraryDisk.prepareImport<br/>copy · SHA-256 fingerprint · ≤100 MB"] --> Manifest["library.json<br/>atomic write"]
    Import --> Meta["BookMetadataLoader<br/>title · author · cover"]
    Manifest --> Shelf["Library grid<br/>search · sort · favorites · formats"]
    Shelf -->|open| Model["ReaderModel<br/>restores saved place"]
    Model -->|EPUB MOBI FB2 CBZ TXT MD HTML RTF| Web["WKWebView + foliate-js<br/>lazy chapters · CFI positions"]
    Model -->|PDF| PDF["PDFView<br/>page locators"]
    Web & PDF --> Surface["Reader surface<br/>tap center for controls"]
    Surface --> Places["Saved place · bookmarks · highlights<br/>written back to library.json"]
```

Books are copied into the app's own folder and never modified. The web engine fetches an archive's directory and only the requested entries, in ranges of at most 256 KB, so EPUB and CBZ files stay on disk. In **Scroll**, the current chapter and its two neighbours share one scrolling surface and distant chapters are released; **Pages** keeps a single-chapter page-turn layout. Saved places, bookmarks and highlights are EPUB CFIs or PDF page-and-character ranges, so they survive font, margin, theme and flow changes. Comics and fixed-layout EPUBs keep their own pages in either flow, turned by a tap near the left or right edge.

| Format | Engine | Notes |
| --- | --- | --- |
| EPUB 2/3 | foliate-js | Reflowable and fixed layout; contents, search, CFI restoration |
| PDF | PDFKit | Search, page navigation, pinch zoom, password unlocking |
| MOBI, PRC, AZW, AZW3/KF8 | foliate-js | DRM-free Mobipocket and Kindle Format 8 |
| FB2, FBZ, `.fb2.zip` | foliate-js | FictionBook, compressed or not |
| CBZ | foliate-js | ZIP comic archives in natural page order |
| TXT, Markdown | text adapter | UTF-8; Markdown headings, emphasis, code, quotes, lists |
| HTML, HTM | HTML adapter | Standalone documents; scripts and network loads blocked |
| RTF | Foundation + text adapter | Text extracted, rich formatting simplified |

Not supported: DRM removal, KFX, ACSM, CBR/RAR, DjVu, DOC and DOCX. Image-only PDFs and comics have no OCR, so no search or read-aloud.

### Appearance

```mermaid
flowchart LR
    Aa["Appearance panel"] --> Font["Font<br/>7 typefaces · 12–32 pt · Bold text · line spacing"]
    Aa --> Layout["Layout<br/>margins · Pages or Scroll"]
    Aa --> Themes["Themes<br/>Day Paper Night Sepia Sage Dusk Black<br/>Compact Standard Large presets"]
    Aa --> Fine["Fine tuning<br/>exact spacing and margin sliders"]
    Font & Layout & Themes & Fine --> Prefs["ReaderPreferences<br/>saved across books and launches"]
    Prefs --> Anchor["Reflow anchored to the current passage"]
```

Typefaces are Georgia, Palatino and the system font plus four bundled CJK faces: LXGW WenKai Lite, Noto Serif CJK SC, LXGW Neo ZhiSong and LXGW Neo XiHei. The theme also colours the library, bookmarks, menus and Ask Leaf; PDF pages and comic artwork keep their own colours. A **Return to reading** pill appears after a seek or a contents jump so you can go back, and **Contents** has a "Reading here" shortcut to the current chapter.

## Listen

```mermaid
flowchart LR
    Start["Listen from this page<br/>or Listen on a selection"] --> Passage["Bounded passage + CFI cursor<br/>read-aloud.js or PDFReadAloudSource"]
    Passage --> Split["Sentence splitter<br/>≤48 CJK / ≤160 Latin chars per utterance"]
    Split --> Synth["AVSpeechSynthesizer<br/>downloaded Enhanced/Premium Apple voices<br/>language matched automatically"]
    Synth --> Highlight["Amber highlight follows the spoken line<br/>Follow can be turned off"]
    Synth --> NowPlaying["Lock Screen / Control Center<br/>title · chapter · author · progress"]
    Synth --> Cursor["Saved listening cursor per book<br/>Resume saved position"]
    Passage -->|"end of passage"| Passage
```

Speech is entirely on device; no book text leaves the phone. A chosen voice that is not downloaded on a device falls back to Automatic there and stays the choice for the devices that have it. Playback continues in the background (the `audio` background mode) and pauses on interruptions or when headphones disconnect. Only the current and one prefetched passage are held in memory.

**Speed.** 0.75×, 1×, 1.25×, 1.5×, 1.75×, 2×, 2.5×, 3× and 4×. Apple's speech rate is not a speed (twice the default rate plays about four times as fast), so `ListenSpeed` holds the rate that really gives each number, timed live with the basic voices. `ListenVoiceCheck` measures each Enhanced or Premium voice once per iOS version on the device: it renders one sentence to memory, never plays it, only while Listen is not in use, and keeps a closer rate for a voice that is more than 6% off. The chosen speed syncs. Leaf before 1.80.0 saved speeds under other keys, whose numbers were not true; they are still read until a speed is picked, and never written. The learned speaking pace behind the Lock Screen's chapter time and the minutes of a portion set while listening stays on the device.

## Highlights, notes and voice notes

Select text and choose **Highlight**, **Note** or **Voice** from the selection toolbar (Ask Leaf, Listen, Translate, Highlight, Note, Voice, Copy; for a short selection also Look Up and Earlier mentions). **Translate** opens Ask Leaf with the passage quoted and asks your AI model to translate it at once: text with Chinese characters into English, anything else into Simplified Chinese. If you were already writing a question, or a reply is on its way, the request waits in the box instead. With text selected, Ask Leaf also shows your **quick prompts** (Explain and Summarize to start with): tapping one sends it with the passage at once, after anything you had already typed; during a reply it waits in the box. The pencil beside them, or **AI settings › Quick prompts**, lets you rename, rewrite, add, delete and reorder them; with iCloud Drive sync on, your prompts follow you to your other devices.

```mermaid
flowchart LR
    Select["Selection<br/>CFI range or PDF character range"] --> Highlight["Highlight<br/>yellow · green · blue · pink"]
    Select --> Note["Written note"]
    Select --> Voice["Voice note<br/>AAC clip · ≤10 min · mic permission"]
    Highlight & Note & Voice --> Annotation["BookAnnotation in library.json<br/>clip in Documents/Leaf/VoiceNotes"]
    Annotation --> Overlay["Painted as overlays<br/>book text untouched"]
    Annotation --> Lists["Saved → Highlights & notes<br/>Bookmarks tab across books"]
```

Recording stops when Leaf leaves the foreground or another Leaf audio feature starts. Recordings are never transcribed or sent to an AI provider.

## Ask Leaf

Ask Leaf is a resizable, frosted panel launched from a translucent **twin button**: the large leaf opens chat, the small satellite on its upper edge opens a quick theme arc. Long-press to drag the button anywhere; its position, transparency (20–95 %) and panel heights are saved. Text keeps its full width underneath the button. The same panel also answers questions about the **Discover**, **Bookmarks** and **Library** screens.

```mermaid
flowchart TB
    Q["Question + optional quote<br/>typed or dictated"] --> Session["ReaderChatSession"]
    Session --> Ctx{"Include current passage?"}
    Ctx -->|yes| Snap["Snapshot: selection, visible range<br/>or PDF page · up to the passage limit<br/>(12,000 characters by default)"]
    Ctx -->|no| NoCtx["Question and chat text only"]
    Snap & NoCtx --> Agent["Leaf agent<br/>ReadingAgentRunner"]
    Agent -->|"provider has tools"| Tools["Model calls read-only tools<br/>(table below)"]
    Agent -->|"provider or model has none"| Plain["One request without tools<br/>passage · earlier discussion · screen list as text"]
    Tools & Plain --> Provider["ChatProvider"]
    Provider --> ChatGPT["ChatGPT subscription (default)<br/>OAuth · Responses API · can draw pictures"]
    Provider --> Anthropic["Anthropic Messages<br/>API key"]
    ChatGPT & Anthropic --> Stream["SSE stream → ChatEvent"]
    Stream --> Panel["Markdown reply, 80 ms batches<br/>history follows unless you scroll"]
    Stream --> HistoryDB["SQLite history per book<br/>loaded as you scroll back · pictures beside it"]
```

The history is one conversation you scroll through. It opens on the latest 24 messages; scrolling back brings older ones in twelve at a time, a screen ahead of where you are reading, and the text on screen stays where it is while they join above it (`ChatHistoryWindow`). At most 72 messages stay loaded: past that the far end is let go and loads again on the way back. A round **↓** button returns to the latest message from anywhere, and carries a dot while a reply is printing or has finished below.

### What is sent, and when

Nothing goes to an AI until you set up a provider. A typed question goes when you tap **Send**. Translate, a quick prompt, **Recap the last scene** and **Summarize reviews with Ask Leaf** send as soon as you tap them.

| **Include current passage** | Sent with a question in a book | What enabled tools can add when the model asks |
| --- | --- | --- |
| On (the default) | the selection or visible page, some text near it, title, author, chapter, progress, and recent messages | text of your books up to where you stopped, your highlights and notes, and everything below |
| Off | the question and chat text | titles, authors, progress, catalog and chart listings, and the chapter, date and position of saved items, without their text |

**Passage and nearby text** can be set from 2,000 to 24,000 characters. Each tool has its own switch in **AI settings › Agent tools**. The reading position limits only the book text Leaf hands over: a passage you paste, an earlier reply, a web page or what the model already knows can go past it.

**Compare two books**, in the Library's General chat, sends your topic and one matching excerpt from each book with their titles and authors. It uses none of Leaf's tools, and sends nothing when either book has no match. On ChatGPT the hosted picture tool is still offered with it, so a comparison can come back with a picture.

### What the agent can read

Every Ask Leaf chat, in a book or on a tab, offers the read-only tools below. Leaf's own tools read the stores directly when they run, so a question works even if that screen was never opened this launch (a feed or chart is fetched then and kept for the screen).

| Tools | Reads | Where |
| --- | --- | --- |
| `search_book` · `read_passage` · `list_chapters` | the open book, only up to the reading position | reader chat |
| `get_current_view` · `get_item_details` | the screen the chat floats over, as it is now | Discover, Bookmarks, Library |
| `get_catalog_feed` · `search_catalog` · `get_catalog_book` | Z-Library popular / recommended lists, search, one book's details | every chat |
| `get_bestsellers` | Indie or NYT hardcover fiction / nonfiction chart | every chat |
| `get_web_novel_chart` | a 起点 web-novel chart (optionally one category) or a 微信读书 book chart | every chat |
| `list_library` · `search_saved` | your books with progress; bookmarks, highlights and notes | every chat |
| `search_my_books` | other books' text, each only up to where you stopped | every chat, passage sharing on |
| `search_conversation` | older messages in this chat | every chat |
| `web_search` | the web, through the provider's own hosted search, not Leaf | every chat |

```mermaid
flowchart LR
    Open["Ask Leaf opened<br/>while reading"] --> Warm["warmBookText<br/>sections to the reading position"]
    Warm --> Disk["ChatIndex/‹fingerprint›/v1<br/>section JSON + position.json"]
    Disk --> Other["search_my_books from any chat"]
    Other --> Check{"saved position still behind<br/>the book's current place?"}
    Check -->|yes| Hits["passages up to that position"]
    Check -->|"no (reader went back)"| Skip["listed as not searchable"]
```

Highlight text, notes and book passages follow the **Include current passage** switch; titles, authors, progress and catalog listings do not. The tools never download a book, add one or change anything. A ChatGPT request can also carry OpenAI's hosted picture tool, which has no switch; the pictures it draws are kept on this device.

### Passages Leaf read

When a reply about an EPUB used `search_book` or `read_passage`, a closed row under it, **Passages Leaf read · N**, opens the book text that was sent for that reply. It is a record of what the model was given, not a claim about which sentence supports which part of the answer.

```mermaid
flowchart LR
    Tool["search_book / read_passage<br/>(and the search Leaf runs for a selected name)"] --> Bound["result cut to the tool-result limit"]
    Bound --> Sent["sent to the provider"]
    Bound --> Parse["ChatPassageCapture<br/>reads the same cut text"]
    Parse --> Done{"did this attempt<br/>finish the reply?"}
    Done -->|yes| Keep["ChatPassages on the reply:<br/>6 places, 800 characters each"]
    Done -->|"no: failed, stopped, retried"| Drop["nothing kept"]
    Keep --> Store["ChatHistory, and the conversation's<br/>sync record when sync is on"]
```

- **Only what was sent.** The passages are parsed from the bounded result itself, so text past the limit is never shown; a passage the limit ended inside says so. Each attempt starts empty: a retry, a provider switch or a fallback answer inherits nothing, and a stopped or failed reply has no row.
- **What is kept.** Up to six distinct places (`ChatPassages.savedLimit`), up to 800 characters each, passages read before search hits. The same place sent twice is one entry; the same words at two places are two. Each keeps its section, chapter label, where it starts in the section's text and how long the sent text was, with the book's fingerprint and the reading position the request was limited to.
- **What is shown.** Three previews of up to 400 characters; **Show more** gives the saved text, and a button shows the remaining entries. The row says "6 of 9" when more were sent than saved. A section without a chapter title is named by its number. The list starts closed each time, because an old reply may quote text from past where you are now.
- **Where it lives.** Inside the reply (`ReaderChatMessage.passages`): it syncs with the conversation, is deleted with the message or the chat, and is read back without the book or a provider. It is never added to a later request. Replies saved before this feature open unchanged and have no row. If the passages cannot be written but the answer can, the chat says "Answer saved. Passages couldn’t be saved."

PDF, text and FB2 replies do not keep passages yet.

### Recap the last scene

Back in a book after days away, Leaf offers **Recap the last scene** beside the page. One tap sends a short stretch of the book, ending where you stopped, and shows up to three points with the book text under each. The same action is in Ask Leaf's menu and in an empty conversation at any time.

```mermaid
flowchart TD
    Turn["page turn or scroll"] --> Stop["reading stop on the book:<br/>place, chapter, time"]
    Jump["Contents, search, bookmark,<br/>progress bar, link"] -.->|"stop kept until you return<br/>or dismiss the way back"| Stop
    Stop --> Open{"book reopens at the stop<br/>72 hours later or more?"}
    Open -->|yes| Offer["offer on the page<br/>(nothing sent yet)"]
    Offer --> Tap["tap"]
    Menu["Recap the last scene<br/>in Ask Leaf"] --> Tap
    Tap --> Window["text before the first line of that page:<br/>6,000 characters at most, this section<br/>and the one before it"]
    Window --> Request["fresh request: instruction,<br/>section names, numbered blocks"]
    Request --> Check{"does each point cite<br/>a block that was sent?"}
    Check -->|"yes"| Save["one reply: points plus<br/>their blocks as saved passages"]
    Check -->|"no point does"| Fail["nothing shown;<br/>Try again sends the same text"]
```

- **The reading stop.** `ReadingMarker` on the book records the page you last reached by turning pages or scrolling. Opening the book, a reflow, listening and jumps do not move it; a jump keeps it until you come back or dismiss **Back to …**. It is kept on this device only.
- **When Leaf offers.** The screen the book reopens on shows the first text of that stop (compared by text position, so another font or rotation does not matter) at least 72 hours after it (`RecapPolicy.offerAfter`), a provider is set up and passage sharing is on. Reading on, or the ✕, takes the offer away. Showing it sends nothing.
- **What is sent.** `ReaderModel.recapSource` resolves the first text of the saved page and takes at most `RecapPolicy.windowCharacters` (6,000, or your passage limit if lower) immediately before it, from that section and one preceding section. `RecapBuilder` cuts it into numbered blocks of whole characters. The request has the instruction, the section names and the blocks: no title, no location, no earlier messages, no notes, and no tools, neither Leaf's nor the provider's.
- **What is shown.** Each line of the answer must end with a block number that was sent; other lines are dropped, and an answer with none is not shown at all. The cited blocks are saved with the reply in the same format as [Passages Leaf read](#passages-leaf-read), and each point opens its block. The label says how far the recap reaches. Opened again from a screen that ends before the recap does, or outside the book, the points wait behind that label.
- **When it cannot.** No stop yet, a stop from another copy of the file, or too little text before it: the card says so and offers **Keep reading**. Cancel, a page turn or switching sharing off abandons a recap in progress and nothing is saved. A failure stays in the card and never becomes an ordinary chat answer.

Recap covers EPUB and Kindle (MOBI, AZW, AZW3, PRC) files. It does not use the listening position.

### What happens to one request

```mermaid
sequenceDiagram
    participant U as Reader
    participant S as ReaderChatSession
    participant R as ChatRetryBudget
    participant P as Provider
    U->>S: Send
    S->>S: append question, checkpoint draft
    S->>S: begin background task (survives app switch)
    S->>P: stream(request)
    alt transient failure (connection lost, 408/409/429/5xx, socket dropped)
        P-->>S: error
        S->>R: may retry?
        R-->>S: yes, wait 0.6 s / 1.2 s (+jitter), 2 extra requests max
        S->>P: stream(request) again
    end
    P-->>S: text deltas, tool calls, images, finished
    S->>U: reply grows in 80 ms batches
    S->>S: save every 500 ms and on completion
    Note over S: Backgrounded mid-reply? The task keeps streaming.<br/>If iOS ends it the reply resumes on return with a notice.
```

Leaf considers up to 12 recent messages, questions and replies counted separately. Their character budget follows the passage limit: 48,000 at the default, 80,000 at most. Opaque locators never leave the device. API-key replies default to 2,048 output tokens (256–8,192); the subscription route follows OpenAI's limits. Authentication, quota and malformed-response errors are shown rather than retried. Details: [docs/automatic-chat-retry.md](docs/automatic-chat-retry.md).

### Providers and credentials

| Provider | Auth | Transport | Notes |
| --- | --- | --- | --- |
| ChatGPT subscription (the default) | OAuth via `ASWebAuthenticationSession`, loopback callback on 127.0.0.1 | `ChatGPTSubscriptionProvider`, `POST /v1/responses` with `store: false` | Account-specific model list; RS256 ID-token verification; image generation tool |
| Anthropic | API key in Keychain, one per endpoint | `AnthropicChatProvider`, Messages API streaming | Default model `claude-haiku-5-5`; any model ID can be typed |

ChatGPT is chosen only where no AI settings were ever saved. Until an account is connected, a question stays unsent and Leaf leads to AI settings. "Chat Completions compatible", offered until 1.87.1, is gone: saved settings that used it move to ChatGPT with their other choices kept, the move is saved first, and then its keys are deleted from the Keychain. Saved AI settings still carry the `legacyTokenLimit` field, which older versions of Leaf need to read them after a sync.

Keys and tokens are stored `WhenUnlockedThisDeviceOnly` and are not synced. Requests require HTTPS, refuse redirects and disable caching and cookies. Raw provider error bodies are never shown or logged. Each reply's caption says whether the agent used tools; for a question asked in a book, its steps can be inspected in an agent trace.

### Agent traces

**Record agent traces is on by default.** For every question first asked inside a book, retries included, Leaf writes a detailed record on this device: the full prompt with the passage and earlier messages, each model round, tool inputs and results, the reply, the model, timing, token usage and how it ended. The latest 50 are kept. Questions first asked on a tab, recaps, comparisons and review summaries are not recorded.

- **See, share, delete or stop them:** **Settings › AI settings › Troubleshooting**. **Agent traces** lists them. **Record agent traces** takes effect after **Save AI settings**.
- **Where they go:** nowhere, unless you copy or share one. The files do not sync. The switch does, as part of the AI settings, so the last saved settings decide it for every synced device. A device backup can include the files.
- **Clear conversation** in a book also deletes the traces linked to that book. Traces recorded before Leaf linked them carry no book ID and can remain; delete those in the list.

### Clearing a conversation

**Clear conversation** deletes its messages here and, with sync on, on your other devices. The draft and the pictures no other message uses are deleted from this device. Reading history keeps its counts. What the AI provider keeps follows the provider's policy.

## Discover

Discover shows one list at a time, chosen from a row of chips. The slider button at the end of the row opens **Discover lists**, where each list is switched on or off and dragged into order; at least one stays on. The arrangement syncs with your other devices (`discover.lists`); the chip last chosen is remembered on each device and Discover reopens on it.

| Chip | List | Starts |
| --- | --- | --- |
| Popular · For you | Z-Library's most downloaded books and its picks for your account | shown |
| NYT · Indie | New York Times and IndieBound hardcover fiction and nonfiction | shown |
| 起点 · 微信读书 | Chinese charts (below) | shown |
| 豆瓣 | 豆瓣读书 Top 250 and 新书速递 | shown |
| Gutenberg | Project Gutenberg's most downloaded public-domain books, added from their free EPUB | shown |
| Apple Books | Top paid and top free in the US, UK, Canada, Australia, Japan, Taiwan or Hong Kong store | hidden |
| Prize winners | Booker, International Booker, Pulitzer, National Book Award, Hugo, Nebula and 茅盾文学奖 winners, newest first | hidden |
| Open Library | What Open Library readers look at most today, this week or this month | hidden |

Search always searches Z-Library, whichever chip is chosen. Search results have eight sort orders; Popular and For you keep the order their feed gives.

**On the Library tab**, a Z-Library shelf and a Bestsellers shelf load by themselves, with or without an account; there is no switch for them. The Library's own search also asks Z-Library by itself, after a short pause, but only when no book in the whole library matches. When a tab or the format filter hides a match, it says so and sends nothing. **Search Z-Library** sends the typed words whenever you tap it. [What leaves the device](#what-leaves-the-device) names every service.

The 起点 and 微信读书 chips each show one chart at a time and remember the chart last chosen on each:

| Site | Charts | Each row shows |
| --- | --- | --- |
| 起点 (web novels) | 月票榜, 畅销榜, 阅读指数榜, 推荐票榜 (week, month or all time); whole site or one of fourteen categories; top 20 | author, category, length, the chart's count |
| 微信读书 (published books) | 总榜, 飙升榜, 新书榜, 神作榜; top 20, **Load more** up to 100 | author, category, recommendation rate, readers today |

Every row also has the book's cover and the start of its synopsis. A row offers **Add** when Z-Library has exactly one edition with the same title and author, and **Choose** or **Find** otherwise. Many books on 起点's charts are still being written, so Z-Library may not have them yet or may have only part.

```mermaid
flowchart LR
    subgraph ZLib["Z-Library (unofficial mobile API, your own account)"]
        Store["ZLibraryStore"] --> Client["ZLibraryClient<br/>popular · recommended · search · details · download"]
        Client --> Browser["ZLibraryBrowserSession<br/>hidden WKWebView shares the website's cookie jar"]
        Browser --> Site["z-library domain"]
        Site -->|"307 to same URL<br/>(DiamWall cookie handout)"| Browser
        Browser -->|"repeat once with the cookie"| Site
        Site -->|"517 access-check page"| Browser
        Browser -->|"load the page once,<br/>script sets the cookie"| Site
        Browser -->|"dropped request"| Browser
        Browser -->|"retry after 0.6 s, 1.5 s"| Site
    end
    subgraph Best["Bestsellers (public rankings)"]
        BStore["BestsellerStore<br/>6-hour cache"] --> Indie["IndieBound national list"]
        BStore --> NYT["NYT lists<br/>public relay, no key"]
        NYT -.->|"optional personal key"| NYTAPI["NYT Books API<br/>key in Keychain, sent only to api.nytimes.com"]
        BStore --> Match["BestsellerMatching<br/>finds editions in the catalog"]
    end
    subgraph Novels["中文 (public charts)"]
        NStore["WebNovelStore<br/>6-hour cache, 8 charts"] --> Qidian["起点 mobile chart page<br/>no account"]
        NStore --> WeRead["微信读书 chart data<br/>no account"]
        NStore --> Match
    end
    subgraph Lists["Other public lists"]
        LStore["BookListStore<br/>6-hour cache, 10 lists"] --> Douban["豆瓣 Top 250 · 新书速递 pages"]
        LStore --> Gutendex["Gutendex catalog data<br/>EPUB from gutenberg.org"]
        LStore --> Apple["Apple Books RSS charts"]
        LStore --> OL["Open Library trending"]
        LStore --> Prizes["PrizeWinners<br/>carried in the app"]
        LStore --> Match
    end
    Gutendex -->|"free EPUB"| Import
    Client -->|"download ≤100 MB<br/>to a protected temp file"| Import["Library import"]
    Match --> Client
```

Access checks, expired sessions, unavailable domains and download limits are reported as readable errors with a redacted **Request details** diagnostic. Since 2026-11-23 Z-Library refuses app searches without a `source` header (HTTP 400 "Access denied"); Leaf sends `source: ios`, and if search is still refused it reads the website's own search page (`/s/<query>`) in the same hidden browser for 15 minutes, and says "Z-Library is refusing searches" when both fail. Credentials are never sent to a different origin. The **sign-in website sheet** never stays blank: iOS can end a web page's process at any time (usually while Leaf is in the background), so the sheet loads the website again by itself once (a second end within 30 s stops and shows WebKit's reason, how long the load ran and whether Leaf was in front), offers **Reload** at all times, and says what happened when a load fails, is refused by the access check (HTTP 517), is limited (HTTP 429), answers with a file or a server error, or is sent to a different address. Its wait is one wait however many times the page loads: the access check's own page (HTTP 503, a script that works out a cookie and reloads) is not offered as the website, 20 s without the website says so whatever WebKit did or did not report, and a page that reloads more than 12 times is stopped. A website that redirects in circles is started again once without the cookies Leaf kept from earlier visits (the saved copy is dropped too; the account stays connected). A website can also keep a browser out for what it left there itself: Leaf's browser was answered HTTP 429 on a phone where a new browser, also one with only the account's two cookies, got in. On HTTP 429 Leaf therefore starts afresh once (at most every ten minutes): it drops every cookie of the website except the account's two, and the saved copy, and asks again; the reader stays signed in. The access check's own cookies (`c_token`, `c_time`, `__diamwall`) and the routing cookie `bsrv` are no longer saved or put back at launch: a browser forgets them when it is closed, and the pass Leaf's browser held when it was kept out was such a copy. Leaf's own requests hold back as well: after an HTTP 429 that is still there after starting afresh nothing is sent for the time the website asks (2 to 15 minutes), and a failed access check is not run again for every waiting request (60 s, or until the website has been opened). The sheet's **Website log** (also in Settings › Diagnostics) lists what the browser did, with Copy and Share: fixed words, counts, HTTP statuses, the browser's name, the kind of connection, cookie and header names and what a server says about itself (type, length, `Server`, `Retry-After`), never a cookie's value, an account detail or a page address; of a page only the first words of a 429 answer, with every number, code and address masked. Its **Test the connection** loads the front page up to four ways (a new browser, one with only the account's two cookies, Leaf's own, one under Safari's name), stops each at the first answer that is not the access check, and says what a limit or refusal is tied to; it finds out and repairs nothing. Cover pictures are downsampled and cached: up to 120 images or 24 MB in memory, and up to 512 files or 64 MB on disk for 30 days. Details: [docs/discovery-bestsellers.md](docs/discovery-bestsellers.md).

### Ratings & reviews

Every Discover book page has one **Ratings & reviews** section. It is filled when the page opens, from the sites that have something for that book, and kept for a week. **About this book** in the Library looks up the same scores by itself when it opens, but never asks The New York Times:

| Site | What it gives | How the book is found | Asked for |
| --- | --- | --- | --- |
| Z-Library | its own score, count and file quality | already in the catalog | catalog books |
| 微信读书 | recommendation rate, count, verdict such as 神作 | already in its chart; otherwise its search, by title and author | Chinese books |
| 豆瓣读书 | score, star breakdown, three most useful short reviews | ISBN, or its title suggestions by title and author | books with an ISBN, and Chinese books |
| Open Library | average, star breakdown, want-to-read and read counts | ISBN, or title and author | non-Chinese books |
| The New York Times | links to its critics' reviews, on Discover only | ISBN, with your own NYT Books key | non-Chinese books with an ISBN |

**More reviews** loads further 豆瓣 short reviews, up to the hundred it shows a visitor who is not signed in. They are not kept after Leaf closes.

**Summarize reviews with Ask Leaf** asks your AI once, with web search but none of Leaf's own tools, for four lines: what reviewers like, what divides them, who the book suits, and the pages it read. It sends the title, the author and, when there are any, the first ISBN and the scores and rating counts on the page. Without a web search the answer comes from the model's general knowledge, and the label under it says so. The summary is kept with the book until you ask again. Details: [docs/discovery-bestsellers.md](docs/discovery-bestsellers.md#ratings--reviews).

## iCloud Drive sync

Leaf has no server and no account. Sync works through a folder you pick in iCloud Drive (create one named **Leaf**, choose it on each device).

```mermaid
flowchart LR
    subgraph Device["This device"]
        Lib["library.json<br/>positions · bookmarks · annotations<br/>series · verdicts · finished"]
        Chats["ChatHistory (SQLite)"]
        Plans["Today's portion plans · books goal"]
        Prefs["Reading, voice, AI, Discover and quote settings"]
        Books["Book files · covers · voice clips"]
    end
    subgraph Folder["iCloud Drive / Leaf"]
        Records["JSON records in Library, Chats, Portions, Goals<br/>and Settings.json"]
        Blobs["Books, Covers, CustomCovers, VoiceNotes<br/>uploaded once"]
    end
    Lib & Chats & Plans & Prefs -->|"ICloudSync merges three ways<br/>and resolves iCloud conflict versions"| Records
    Books -->|"upload once"| Blobs
    Blobs -->|"download on open, or keep all books"| Books
    Records --> Other["Other iPhone or iPad"]
    Blobs --> Other
```

Every read and write goes through `NSFileCoordinator`, so iCloud never sees a half-written file and cloud-only files are downloaded before use. Concurrent edits on two devices are merged record by record; explicit removals win over stale copies. AI settings and quick prompts changed on another device take effect in the open app as soon as they sync. A voice note whose recording is neither on the device nor in the folder does not stop the rest; the iCloud screen names it. A library that could not be opened or saved, or that is new because its folder was deleted, never counts as books you removed: Leaf changes nothing in the folder in the first case, tries again in the second, and brings the books back in the third.

API keys, sign-ins, reading history, the weekly goal and the reminder, where Listen stopped, unsent questions, pictures Ask Leaf drew, agent traces, search caches and the floating button's position stay per device. Where I read does not sync either; its recovery copy is described below.

Removing a book on one device removes it from all of them and deletes its file, covers, recordings and portion plan from the folder. A record marked as removed stays there with the title, author, position, verdict, bookmarks, highlights and notes, and so does the Ask Leaf conversation; adding the same file again can bring them back, without the recordings. **Stop Syncing** leaves the library on both the device and in iCloud Drive. Leaf does not encrypt the folder: anyone who can open your iCloud Drive can read it.

## Storage and privacy

```mermaid
flowchart LR
    Docs["Documents/Leaf<br/>(shown in the Files app)"] --> B["Books/ your unmodified copies<br/>Covers/ · CustomCovers/ · VoiceNotes/"]
    Docs --> M["library.json<br/>metadata · positions · bookmarks · highlights · notes"]
    Docs --> H["ChatHistory/<br/>SQLite per library, pictures beside it"]
    Docs --> I["ChatIndex/ text prepared for Ask Leaf<br/>Audio/ where Listen stopped"]
    Docs --> T["AgentTraces/<br/>on by default, the latest 50"]
    AS["Application Support<br/>(not shown in Files)"] --> Out["Kept out of device backups<br/>ReadingPlaces/ · Portions/<br/>ReadingHistory/Device/"]
    AS --> In["Can be in a device backup<br/>ReadingHistory/ · ReadingGoals/<br/>LeafSync/sync-baseline.json"]
    KC["Keychain (this device only)"] --> K1["AI keys · ChatGPT tokens"]
    KC --> K2["Z-Library session · optional NYT key"]
    UD["UserDefaults"] --> P["Reading preferences · AI settings · theme · button position<br/>last lists and book scores<br/>times of up to five location checks"]
    CA["Caches"] --> CT["Discover cover pictures"]
```

iOS can include Documents and UserDefaults in a device backup; Leaf leaves nothing in them out. Whether something is backed up, and what a restore brings back, depends on the phone's settings.

### What leaves the device

Leaf has no server. These are the services it contacts, when, and what each one receives. Requests for public lists, ratings and cover searches carry no account and name the app as `LeafReader`; only the New York Times, with your own key, can tell whose they are.

| When | Who is contacted | What goes |
| --- | --- | --- |
| The Library opens, without any account | Z-Library, and the Bestsellers shelf's source: IndieBound at first, or the New York Times list if you last chose NYT in Discover (read from Team Book Club's public page, or from the New York Times with your own key) | a request for the list. With a Z-Library account connected, its recommendations for that account |
| A Library search that matches none of your books, after a short pause; or **Search Z-Library** | Z-Library | the words you typed |
| A list on Discover is shown | that list's site: Z-Library, IndieBound, Team Book Club or the New York Times, 起点, 微信读书, 豆瓣, Gutendex for Project Gutenberg, Apple, Open Library. Prize winners are built into the app | a request for the list. With a Z-Library account, also a Z-Library search for each chart book that scrolls into view, by its ISBN and, when that finds nothing, by title and author |
| **About this book**, or a Discover book page, opens | Open Library, for books that are not Chinese | the first ISBN, or the title and author |
| | 豆瓣, for books with an ISBN and for Chinese books | up to two ISBNs, or the title |
| | 微信读书, for Chinese books | the title |
| A Discover book page opens; **About this book** does not do this | The New York Times, only with your own key, for books with an ISBN that are not Chinese | the first ISBN and the key |
| **Find cover**, after you tap **Search online** | Open Library, 豆瓣 or 微信读书 | the ISBN or the title; Open Library may also get the author |
| A cover picture loads | the picture's host: `images.penguinrandomhouse.com` (NYT and Indie, by ISBN), `covers.openlibrary.org`, `bookcover.yuewen.com`, `doubanio.com` and `douban.com`, `gutenberg.org` or its mirror `gutenberg.pglaf.org`, `mzstatic.com`, 微信读书's image hosts under `weread.qq.com`, `myqcloud.com`, `qqmail.com` and `qpic.cn`, and the hosts Z-Library names | the picture's address |
| **Find in Discover** in the details of the quote of the day | Z-Library | the title and author of the book |
| You download a book | Z-Library with your account, or Project Gutenberg | the book asked for |
| You tap a link to a website in a PDF | that website, in your browser. In any other book the link does nothing | what your browser sends when it opens the address |
| You connect an account or check a key | Z-Library's website, OpenAI's sign-in page, or the service the key is for | what you type on that page, or the key |
| You ask Ask Leaf | the AI provider you set up, which also runs any web search | see [What is sent, and when](#what-is-sent-and-when) |
| You dictate a question | Apple, only when the phone cannot recognise that language itself | the speech |
| A reading map is open | Apple Maps | the area the map shows |
| Sync, or the Where I read recovery copy, is on | your own iCloud Drive | see [iCloud Drive sync](#icloud-drive-sync) and Where I read below |

A score or list already saved is not asked for again while it is fresh: a week for scores, six hours for the public charts and lists. A book counts as Chinese when its title or author has Chinese characters.

The reader's `leaf-reader://` scheme serves only bundled reader resources and the open book. Its WebView blocks outbound network loads and scripts, website data is non-persistent, and a sanitizer strips active markup from imported HTML. AI requests leave from the native chat service, never from the book's page. The book passages kept under a reply are a second copy of that text in the chat history, and in your iCloud Drive folder while sync is on; deleting the reply or the conversation removes them.

**Where I read** keeps its own journal, apart from the library: `ReadingPlaceJournal` in Application Support, excluded from device backups, protected on disk, never synced or merged between devices, and never exported or shown to Ask Leaf. A visit is one stretch of one book on one local day: the edition's fingerprint, the local day and sequence, Read or Listened, the locators and display range, linked highlight ids, a mark when it was heard while Leaf was not in front, and a coarse area or none ("No place recorded"). An area is a rounded cell with a radius, an offline label and an optional name of your own. A visit with a place also keeps the best position iOS supplied, its horizontal accuracy in metres and the time of the fix. With Precise Location off, the visit keeps the approximate position iOS supplied. Maps and grouping use rounded areas. Each book's title and chapter outline are kept beside its visits, so its timeline stays readable when the file is not on the device. The read-only queries (`visits`, `areas`, `books(at:)`, `search`, `timeline`) count places by distinct book and leave out hidden areas. An area's label is the town it is in; outside every town, a settlement of fewer than 500 people or a national park; else "Near" the closest town within 300 km, with the region and country the area is in (`OfflinePlaceNamer`, from the bundled `places.bin`). The visit's best exact position gives the name, but at a town's edge a neighbourhood or spot area keeps the town it is in. Only a town is a city: the others share no pin, join visits by distance alone and are never offered on a share card. The screens build on this model; `LEAF_UI_PLACES_FIXTURE` seeds two books and their visits for tests.

**The recovery copy** is the journal's only other copy. **Keep a recovery copy** starts on. Once there are places to save and a private iCloud Drive folder to use (your sync folder, or one you choose), Leaf writes one file for this device there, not encrypted, with the areas' centres and sizes, place names, book titles, authors and outlines, and the visits, including exact positions, their accuracy and their times when available. Leaf never writes it to a shared folder. Older Leaf versions can read a new copy and ignore the position field, so a restore on those versions drops it. It is not sync: you restore it yourself, and it then replaces the places on that device. Turning it off asks iCloud Drive to delete the file; until that works the deletion stays pending and the screen says so.

**Share card** on a book's **Where I read** page opens a preview. You can share a picture of one book, the number of days and the parts you read or listened to. The card leaves out your map and individual visits. Ask Leaf cannot see them. You see the picture before sharing. You can add up to two city names each time.

**What earns a place.** Nothing is asked or recorded until you turn on **Settings › Where I read › Remember where I read**; turning it on asks for location access, only While Using the App. If the switch is on and iOS has no answer, as after a restored phone or an **Allow Once**, Leaf asks again when reading or listening starts, once each time Leaf is opened. `ReadingPlaceCapture` then listens to what the reader already reports: a page that settles in Pages or Scroll, a PDF page changed by reading, a sentence actually spoken. Opening a book, a reflow, the progress bar, Contents, search, links and paging backwards are not reading.

| Rule | What Leaf does |
|---|---|
| Sitting | One book, read or listened to, until a pause, leaving the reader, the app leaving the front, or five minutes without progress. A jump starts a new stretch inside the sitting. |
| Location requests | One at the first page reached, one after about two minutes if you read on, then at most one every ten minutes; never more than five in any half hour on the device, failures included. One more when you reach the last page by reading. None while the app is not in front. So that the limit survives a restart, the times of up to five recent requests, without a place, are kept in UserDefaults, which a device backup can include. |
| A fix | Used only if it is under a minute old and arrives while the same sitting is still going; it is assigned to a rounded area (Neighbourhood, about 1 km across, or Nearby spot, about 200 m across; broader when the fix is less certain). Leaf asks iOS for 10 metres of accuracy in either grouping and saves the position with the visit. The least uncertain fix wins when visits are joined, with the earlier fix winning on a tie. A place you return to is the same area. |
| Placing a stretch | Before a sitting's first usable fix, reading has no recorded place, unless the sitting goes on with a visit to the same place earlier that day. After a fix, the stretch belongs to that area, however long you read on, until a fix somewhere else or the end of the sitting. |
| Listening | The place is the sentence spoken. With the phone locked or the app in the background the narration is "Listened" with no place, and stays so when the journal is opened again. It joins a place only if you listen on from there the same day with Leaf in front, and a fix finds you at the place where you were listening before. |
| Highlights, finishing | A highlight joins the visit it was made in, and leaves it when removed. "Finished here" needs a fix taken on the last page. |
| Pause, permission | Pausing, turning the feature off or losing location access stops requests and new entries at once, a request in flight included. What is recorded stays. |

**What the book page shows.** The timeline has one tile per top-level contents entry, named in the book's own words under the tile: a numbered chapter by its own number ("Chapter 7" → "Ch. 7"), anything else as written ("Cover", "Prologue", "Part One", 第七章). Front matter is a contents entry too, so a tile is never named by its position. A visit row names the chapter the reader showed on the page ("Chapter 1, 5%"), with the percent rounded down as the reader counts it. A pin shows a town's or neighbourhood's name only while it is selected or lit, because Apple's map prints that name already; a name of your own always shows. `LEAF_UI_PLACES_FRONT_MATTER` gives Night Ferry a memoir's contents (six entries of front matter) and one Bothell visit at the start of Chapter 1.

**Book journey.** **Play journey** on a book's Where I read page replays its visible visits in the page's order (`BookJourneyPlayer`, `BookJourneyView`, built on `BookJourney`; see `docs/book-journey.md`). The map glides from city to city, draws thin arcs in reading order and warms each arriving pin, while a page turns inside the visit's chapter tiles; the last visit shows the totals; a long book plays its middle in groups, at most 24 seconds. Reduce Motion, VoiceOver and the accessibility text sizes step one visit per tap with no timer and no motion. A visit with no place shows headphones or a book, a map that fails or takes more than two seconds gives way to the place names, and a book with no places makes no map. The player sits inside the privacy cover, rebuilds at once when a place is hidden, renamed or deleted, and records, stores and sends nothing.

For tests, `LEAF_UI_PLACES_PROBE` shows the journal and the request counts as an accessibility value in the reader and on the setup screen, and `LEAF_UI_PLACES_SCHEDULE` ("3,600") shortens the wait before the second and later requests. Both exist in Debug builds only.

## Tests

```mermaid
flowchart LR
    subgraph Unit["LeafReaderTests"]
        U1["Rendered WebKit and PDFKit<br/>every format, 12–32 pt, both flows, CFI meaning"]
        U2["Chat: providers, SSE, history, retry,<br/>agent tools, Markdown, dictation"]
        U3["Catalog: parsers, cookies, redirects,<br/>loopback WebKit server"]
        U4["Sync, speech, annotations, places,<br/>history, goals, portions, feature guide"]
    end
    subgraph UI["LeafReaderUITests"]
        X1["Reader flows in Pages, Scroll and PDF"]
        X2["Ask Leaf on every screen"]
        X3["Discover, bestsellers, annotations"]
        X4["Simulator isolation probes"]
    end
    App["App launched with --ui-testing<br/>+ LEAF_UI_TEST_ID + LEAF_UI_* flags"] --> Seams["LeafReader/UITesting<br/>UITestFlag registry · fixtures · probes<br/>DEBUG only, absent from Release"]
    UI --> App
    Seams --> App
```

Every UI launch gets its own temporary library, defaults suite and Keychain service, so tests never touch a real library. `UITestFlag` lists every launch flag the app understands; a fixture is added by adding a case there. Reader changes are verified in both Pages and Scroll, in portrait and landscape, across themes and the full font-size range, with chat closed, open and composing (the checklist is in `AGENTS.md`). Rendered-geometry tests measure actual WebKit layout rather than mocking it.

Simulators run jobs in parallel under exclusive leases, one job per device; `scripts/simulator_lease.py` fails closed before a launch and `scripts/simulator_job.py` runs one job and restores only that device's keyboard preference. See [docs/simulator-ui-isolation.md](docs/simulator-ui-isolation.md). Past per-version verification and iPhone installation logs are archived in [docs/history](docs/history/).

## Dependencies

[foliate-js](https://github.com/johnfactotum/foliate-js) (MIT), [zip.js](https://github.com/gildas-lormeau/zip.js) (BSD-3-Clause) and [fflate](https://github.com/101arrowz/fflate) (MIT) are vendored for offline use; the pinned commit, versions and checksums are in `ThirdParty/dependencies.json`, and Leaf's local changes to the paginator are listed in `ThirdParty/LOCAL_CHANGES.md`. The four bundled CJK typefaces ship under the SIL Open Font License with their license files next to them. Licenses are shown in Settings → Open-source acknowledgments.

Leaf is a personal app and not on the App Store.
