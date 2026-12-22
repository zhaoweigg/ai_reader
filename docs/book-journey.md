# Book journey: the data (part 1 of 3)

Book journey replays one book's Where I read visits in order and makes one still card of
it to share. It ships in three pull requests:

1. **Visible visits** (this code): frames, tiles, the card summary, city candidates and a
   fingerprint, with tests and a UI-test fixture. It adds no screen.
2. **Playback**: Play journey on the book's Where I read page, the player, the map fallback,
   manual mode, the privacy cover, Chinese and accessibility.
3. **Card**: the rendered image, the city choice, system sharing, the wording and the guide entry.

The code is in `LeafReader/Views/Places/BookJourney.swift` and `BookJourney+Card.swift`,
beside `BookPlaces`, which builds the Where I read page. The tests are
`LeafReaderTests/BookJourneyTests.swift` and `LeafReaderUITests/BookJourneyFixtureUITests.swift`.

Nothing here is stored, synced, logged or sent to Ask Leaf. It asks for no location and
changes no position, Listen state, Finished, goal or portion. It uses public Apple API only
(Foundation and CryptoKit).

## Getting a journey

```swift
let journey = BookJourney.load(edition: book.fingerprint, journal: journal, library: library)
```

`load` returns nil when the journal cannot be read right now (it shows nothing and guesses
nothing) or when the book has no visible visit. Nil means the page offers neither
**Play journey** nor **Share card**.

A removed book whose places were kept still loads from the title and outline the journal
stored. Its `bookID` is nil, so there is no cover to show.

### Filter first

Everything starts from what the book's Where I read page shows (`BookPlaces.load`). The map uses the rounded area. The private journal can also hold a visit's exact position, accuracy and fix time. Those fields stay in the journal and its optional unencrypted recovery copy. The journey, card and sharing provider use the public-facing book and rounded-area data. The
journal already leaves out hidden places and their visits, and deleted visits are gone. On
top of that, a visit whose area the journal cannot find is left out. The page shows such a
visit as one with no place, but the journey never relabels a visit that may belong to a
hidden place as unplaced. The journal's own changes never leave such a visit behind.

When one of two areas behind a city pin is hidden, `BookPlaces` builds the pin again from
the area that is left, so the pin, its title and its position come from visible areas only.

## Steps and frames

`journey.steps` lists every visible visit once, in the page's order: local day, then journal
order. Manual mode (Reduce Motion, VoiceOver, accessibility text sizes, or a pause) steps
through these one at a time, all of them, even for a book with 100 visits. Each step carries:

| Field | Meaning |
| --- | --- |
| `day`, `mode` | The local day and Read or Listened. |
| `pinID` | The pin to light, or nil for no place recorded. |
| `placeTitle`, `placeLocation` | As the visit row names the place: "Café by the river" over "Kyoto · Japan", "Tokyo" over "Japan", 家 over "博塞尔 · 美国华盛顿州". Both are nil with no place. |
| `visitLabel` | The reader's own name for the visit, which the page shows as the row's title. |
| `rangeName` | The chapters in the book's own words and in full ("Chapter 2 – Chapter 3", a Chinese book's named chapters on an English phone), a PDF's pages ("pp. 48–51"), or "Whole book". |
| `percent` | "10–24%", "about 31–35%", or nil for a PDF. |
| `units` | The timeline units the visit covers. |
| `mark` | `.finishedHere` only on a visit that carries it. Otherwise `.lastRecorded` on the last visit, also when Finished was set by hand. |
| `tiles` | The Chapters row after this step, with only this visit active. |

`journey.frames` is what plays on the timer. A frame is one step or a group of steps
(`steps`, `isGroup`), with `duration`, the pins it lights (`pinIDs`), its first and last
day, its modes, its `mark` and its `tiles`. Pausing on a group opens `firstStep`.
`rows(of:)` gives a group's rows: three, or two and "+ N more". `frameIndex(ofStep:)` finds
the frame showing a step.

### Pacing

Each rule is one constant in `BookJourney.Rules`.

| Book | Frames | Each frame |
| --- | --- | --- |
| One visible visit | One still frame (`pacing == .still`, duration 0), with Done | no timer |
| Two or more pins, 2–8 visits | One per visit | 3 s |
| Two or more pins, 9 or more visits | First and last alone; the middle in 6 even groups | 3 s (24 s in all) |
| No pin or one pin, 2–5 visits | One per visit | min(3 s, 10 s ÷ frames) |
| No pin or one pin, 6 or more visits | First and last alone; the middle in 3 even groups | 2 s (10 s in all) |

100 visits with two pins play as 1/17/17/16/16/16/16/1 in 24 s. Three visits at one place
take 9 s. The write-up gives two rules for a book with zero or one pin and six to eight
visits. The few-places rule wins: the whole run lasts at most 10 seconds.

### Tiles during playback

`journey.cells` is the page's Chapters row (top-level chapters, pages, or about 20 page bands
above 40 pages). It never marks "you are here". A `Tile` is one cell's state at a moment:

- `visitsSoFar == 0`: nothing has touched the cell yet. It is `.noRecord`.
  - `isUpcoming` (`laterSteps` is not empty) means a later visit will touch it: draw the faint outline.
  - Otherwise it is grey, No record.
- Touched cells follow the page's rule: any visit with a place makes the cell `.mapped`,
  otherwise `.noPlace`. The one exception is a cell an active visit with no place touches,
  which shows `.noPlace` stripes while that visit plays.
- `isActive` marks the cells of the current frame or step (the outline).
- `badge` is the page's count for the visits so far: "2×".

A step's or frame's tiles depend only on that step or frame, so stepping back rebuilds the
earlier state exactly. `finalTiles` is the row once the run is over, which is the page's row.

### The map

`journey.pins` is the fit set: every visible pin. Fit it once when Play starts and keep
those bounds. `hasPlaces` is false when every visit has no place. That book needs no map, so
part 2 never asks MapKit for one.

## The card summary

`journey.card` is everything a city-free card says, and nothing else:

- `title`, and `author`, which is nil when the book names none.
- `days`: the number of distinct visible local days. Visits with no place count, and the same
  day twice counts once, including a day repeated across the date line.
- `cells`: the chapter row from the book's first unit to its last, each `.read`, `.listened`,
  `.both` or `.noRecord`, from modes only. It has up to 24 cells. With more units, it has 24
  even groups and `isBySection` is true ("By section").
- `ends`:
  - `.chapters(first:last:)` when both end chapters carry an explicit number ("Chapter 1",
    "Ch. 12", "12. Title", 第12章, 第十二章).
  - `.pages(first: 1, last: N)` for a PDF.
  - `.startEnd` otherwise, because a chapter title can hold a place, a private name or a spoiler.

The summary holds no place, so turning a mapped visit into an unplaced one leaves it
identical. A test checks this.

## City candidates

The owner has not yet decided whether a card may name cities, and the card starts with them
off. `journey.cityCandidates` (and `BookJourney.cityCandidates(areas:)`) is kept apart from
the summary, so part 3 can use it or leave it out:

- Names come only from the offline city names in the labels of visible areas behind this book's pins.
- Each city appears once, by the map's city key, and the list is sorted by name.
- It never offers a neighbourhood, a region, a country, a name the reader gave a place, or a
  name shared by cities in different regions.

`BookJourney.CityChoice` starts with nothing ticked and refuses a third city
(`Rules.cityChoiceLimit` is 2).

## Noticing changes

`journey.fingerprint` is a SHA-256 digest of everything the journey shows: the steps, pins,
cells, card and cities. It stays in memory. `isCurrent(journal:library:)` builds the journey
again and compares the two. Parts 2 and 3 call it whenever the journal publishes a change
(hide, delete, restore, rename) and just before sharing. When it returns false, they drop
the stale frames or image and rebuild, or close if `load` now returns nil.

## Fixture for UI tests

`LEAF_UI_JOURNEY_FIXTURE=1` (test builds only, `UITestJourneyFixture`) adds five made-up books
with generated text and a journal:

| Book | Visits |
| --- | --- |
| Night Ferry (featured) | The write-up's sample: three areas, two pins, five visits on five days. |
| The Lantern Keeper | Three visits, none with a place. |
| A Hundred Mornings | 100 visits at two pins and with no place, 30 chapters, the last visit Finished here. |
| 窗边的树 | One area the reader named 家, three visits, chapters 第1章 to 第6章. |
| 河边的灯 | Named Chinese chapters, one visit in 京都 and one with no place. |

Each opens on its Where I read page from its Continue reading card's menu.

## Playback (part 2)

**Play journey** sits below the header of a book's Where I read page, in `BookJourneyActions`
(part 3 adds **Share card** beside it). It reads **Play whole journey** while a pin or chapter
is selected and **Replay journey** once the journey has played on the page. It opens
`BookJourneyScreen` full screen, inside the privacy cover. × leaves the page exactly as it was;
Done clears the selection and fits the map to every place again.

`BookJourneyPlayer` holds the run in memory:

- **Timer.** Each frame waits its `duration`, then the next shows. The last frame waits for
  Done; nothing closes by itself. Pause opens the frame's first visit, and Previous and Next
  then step one visit at a time; Play goes on from the frame holding that visit.
- **Manual mode.** Reduce Motion, VoiceOver or an accessibility text size starts on visit one
  and steps one visit per tap, through every visit, with no timer. Turning one on mid-play
  stops the timer for the rest of the run.
- **The map.** `overview` is fitted once (`ReadingMapCamera.fit`) to every visible pin and
  passed to a `ReadingMapView` with `still: true`: no controls, gestures or pin taps. It is
  fitted again only when the pins themselves change. Part 4 moves the camera from there (below).
  A book with no place never makes a map (`mapState == .none`). If MapKit fails, or has not
  loaded the map after two seconds, the run shows "Map unavailable · Your places are still here"
  to the end.
- **Changes.** The screen rebuilds the journey whenever the journal changes. A new fingerprint
  replaces the frames at once and the run goes on from the same visit, or the next one still
  there; with no visible visit left the screen closes.
- **Privacy.** The cover (lock, another app, recording or mirroring) pauses the run and
  replaces the screen, VoiceOver content included. Nothing is recorded, stored, synced or sent.

**Motion.** Every playback timing, transition and animation sits in `BookJourneyMotion`
(`BookJourneyMotion.swift`). Frame lengths and grouping stay in part 1's `BookJourney.Rules`.
Manual mode never animates.

VoiceOver reads one sentence per visit (`BookJourneyText.sentence`): "Visit 3 of 5. November 15.
Listened. No place recorded. Chapter 4, 36 to 44 percent." Leaf's own words come from
`Localizable.strings` (`journey.*`, English and Simplified Chinese); days follow the phone's
first language, as the map's do; titles, chapter names and place names stay as recorded.

UI tests: `LEAF_UI_JOURNEY_PROBE` reports the player's position, timer, map and fitted area;
`LEAF_UI_JOURNEY_MANUAL` stands in for Reduce Motion or VoiceOver; `LEAF_UI_JOURNEY_MAP_FAILS`
for an offline phone; `LEAF_UI_JOURNEY_DURING_PLAY` hides, shows, renames or deletes during play,
or covers the screen (`UITestJourneyPlayback`).

## Fancier playback (part 4)

The map travels inside each 3-second frame; the frames, their order, captions, tiles, stepping
and lengths are unchanged, and it stays silent with no haptics. `BookJourneyMotion` holds it all:

- **What a visit shows once settled** is `scene(_:at:calm:)`, a pure function of the journey and
  the position: the arcs so far, the camera (`View`), the pin that warms and the tiles the page
  turns across.
- **What plays on the way** is an `Effect`, made only when a frame arrives on the timer. Its
  `Beat` times it: with a glide, the arc draws over 0–0.8 s, the glow starts at 0.6 s and peaks
  on arrival at 0.8 s, and the tile settles by 1.2 s; without one, the glow peaks at 0.2 s and is
  gone by 0.5 s, and the page turns over 0.06–0.6 s. Every effect is drawn from the clock, so a
  frame that renders late shows the settled visit on time instead of catching up.
- **Interruptions.** Pause, a step, Calm playback coming on, the privacy cover, a changed journal
  and Close drop the effect at once and show the settled visit. Resuming never replays it.

| Effect | Rule |
| --- | --- |
| Glide | 0.8 s, only between consecutive single visits at different pins. The view fits both pins with room for the arriving label and leans toward it, never closer than half the overview (`closestGlide`) and never narrower than a fit's 27 km. The same pin keeps the camera; a visit with no place resets it behind its panel; the last visit pulls back to the overview. A map still loading tiles (`.loading` without `.loaded`) stays at the overview for that frame, and never zooms late. |
| Arcs | One per direction between adjacent visits at different known pins, in reading order, never across a visit with no place. On the timer, both visits must play alone, so a group never draws a sequence. The return bows the other way. The newest is strong, earlier ones faint; a **Reading order** key shows from the first. Stepping back removes later arcs; a hidden or deleted place takes its arcs with it. |
| Glow | Amber, once, when the active pin changes or the map returns after a visit with no place. Never on a group, an unavailable map or in Calm playback. |
| Page turn | A curved paper edge sweeps across this visit's tiles only, from how each looked before. A visit with no place shows its stripes at once and the edge passes over them. |
| Playback line | Fills smoothly through the frame on the timer. |
| Last visit | The line under the title reads the totals ("5 days · 5 visits · 2 places", no place count without pins), and VoiceOver reads them after the visit's sentence. |

**Calm playback** (Reduce Motion, VoiceOver, the accessibility text sizes) stays at the overview
with the arcs so far drawn and the tiles complete, with no glow, glide, page turn or timer.

The arcs and the glow are drawn by `ReadingMapCanvas` (`ReadingMapArc`, `ReadingMapGlow`); the
page's other maps never pass them. Moves arrive as `ReadingMapMove`. UI tests:
`LEAF_UI_JOURNEY_MAP_SLOW` stands in for a slow network, and the probe adds `view`, `glides`,
`arcs`, `newest`, `effect`, `glow`, `turn`, `drawing`, `key`, `totals` and `area`.

