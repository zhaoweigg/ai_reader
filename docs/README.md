# Leaf documentation

The [README](../README.md) explains how Leaf works with diagrams. These notes go deeper on one topic each.

| Document | What it covers |
| --- | --- |
| [automatic-chat-retry.md](automatic-chat-retry.md) | When Ask Leaf retries a failed model request, the backoff budget, and what a retry may never do |
| [daily-quotes.md](daily-quotes.md) | What may become a Quote of the day, its record, and how readers check it against its source. Nothing of it is in the app yet |
| [book-journey.md](book-journey.md) | Book journey's data: one book's visible visits as frames, tiles, a card summary and city candidates, for the player and the card still to come |
| [discovery-bestsellers.md](discovery-bestsellers.md) | Discover's public lists (Indie, NYT, Chinese charts, 豆瓣, Gutenberg, Apple Books, prizes, Open Library), the Library shelf, and ratings and reviews |
| [feature-guide/schema.md](feature-guide/schema.md) | How the in-app Leaf guide is written and checked; [controls.json](feature-guide/controls.json) lists the control labels it must cover, and [inventory.json](feature-guide/inventory.json) its entries |
| [simulator-ui-isolation.md](simulator-ui-isolation.md) | Running UI tests on several simulators at once: leases, measured isolation and remaining limits |
| [testflight.md](testflight.md) | The TestFlight build flavour, what comes from outside the repository, the privacy manifest and the encryption answer |
| [history/verification-log-2026-10.md](history/verification-log-2026-10.md) | Per-version verification runs and iPhone installations from Leaf 1.0 to 1.24 |
| [history/listen-natural-voice-plan-2026-10.md](history/listen-natural-voice-plan-2026-10.md) | The on-device natural-voice proposal for Listen (the engine it led to was later retired in favour of Apple voices) |
| [history/listen-on-device-tts-research-2026-10.md](history/listen-on-device-tts-research-2026-10.md) | Prior-art research behind that proposal |

Working agreements for agents (git workflow, simulator coordination, the reader verification checklist) live in [AGENTS.md](../AGENTS.md).
