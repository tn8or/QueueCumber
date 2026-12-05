# Queuecumber architecture

Status: **proposal, awaiting approval.** Decisions already made are referenced by their itsaplan issue (POD-n).

## Constraints

- iPhone, iPad and CarPlay, iOS/iPadOS 26+ (current and previous major), SwiftUI. The iPad app also runs on Apple silicon Macs ("Designed for iPad").
- Apple TV (tvOS 26+) is planned: `QueuecumberKit` builds for tvOS too. Apple TV apps only get cache storage, so downloads there are small or skipped, and there's no CarPlay or Picture in Picture.
- UI in English to start; all strings localisable from day one.
- Everything works offline and on-device. No Queuecumber server.
- No analytics, crash reporting or other third-party SDKs. The only planned dependency is [GRDB](https://github.com/groue/GRDB.swift) (MIT).
- Optional iCloud sync (POD-1). Turning it off must leave a fully working app.
- Open source, MPL 2.0.

## Modules

One local Swift package, `QueuecumberKit`, holds everything that isn't UI, so it can be tested without a simulator UI:

| Target | Responsibility |
|---|---|
| `Storage` | GRDB database, schema migrations, record types |
| `Feeds` | Fetch and parse RSS/Atom + Podcasting 2.0 tags, conditional GET, URL normalisation |
| `Queue` | Ranking and queue maintenance (pure functions over records) |
| `Playback` | `PlaybackController` over a `PlayerEngine` protocol: position, played state, speed, sleep timer, listening events |
| `Downloads` | Background `URLSession`, download policy, storage cap, cleanup |
| `Artwork` | Show and episode artwork: fetched once over https, scaled to 1000 px, kept as JPEG in the Caches folder |
| `Sync` | `CKSyncEngine` mapping between local records and CloudKit |
| `Search` | Podcast Index / Apple search clients (POD-11) |
| `Import` | Shortcut hand-off and OPML import/export (POD-2) |

The app target holds SwiftUI views, the player, and the CarPlay scene.

**Player:**
- Built on `AVPlayer`, with Now Playing and remote commands. It plays audio and video episodes; video gets an inline player and Picture in Picture.
- CarPlay is audio-only by Apple's rules, so a video episode plays its sound in the car.
- v1: playback speed per show (0.5–3×) and a sleep timer (a set time, or the end of the episode).
- Playback logic lives in the `Playback` module (`PlaybackController`), behind a small `PlayerEngine` protocol, so it's tested without a device and shared by iPhone, iPad and Apple TV. Defaults:
  - **autoplay off**: when an episode ends, the next one in the queue is loaded but waits;
  - back **15 s**, forward **30 s**; headphone/car/lock-screen next and previous skip time, or (a setting) episodes;
  - an episode counts as **played** in its last **120 s** (episodes over 10 minutes) or past **90 %**. It then leaves the queue and starts from the top next time.
- Audio goes through an audio-processing tap from the start, so silence trimming and volume levelling can be added later without rebuilding the player.

The feed parser is our own, built on Foundation's `XMLParser`, rather than a third-party feed library.

## Data model

All IDs are deterministic, so two devices create the same IDs for the same show and episode without talking to each other:

- podcast key = SHA-256 of the normalised feed URL;
- episode key = podcast key + SHA-256 of the item `<guid>`. If there is no GUID, the enclosure URL is used instead.

| Table | Key fields | Synced |
|---|---|---|
| `podcast` | key, feedURL, title, author, artworkURL, podcastGUID, etag, lastModified, lastRefreshAt, **downloadPolicy** (`followQueue` / `always` / `never`), **alwaysMaxEpisodes** (default 3), **playbackSpeed** (default 1.0), subscribedAt | Subscription, title, downloadPolicy, alwaysMaxEpisodes and playbackSpeed |
| `episode` | key, podcastKey, guid, title, publishedAt, duration, enclosureURL, enclosureLength, mimeType, summary, artworkURL (the episode's own image; the show's is used when empty) | **No.** Rebuilt from the feeds on each device |
| `playState` | episodeKey, position, completedAt, lastPlayedAt | Yes |
| `listeningEvent` | id, episodeKey, podcastKey, kind (`started`, `finished`, `skipped`, `abandoned`, `removedFromQueue`, `movedUp`, `movedDown`, `dismissed`: "Skip This Episode", `switched`: left unfinished for another episode), at, position; context (see below): duration, source, queuePosition, queueReason, speed, route, device, timeZone | Yes (append-only) |
| `queueEntry` | episodeKey, position, origin (`auto` / `manual`), pinned, reason (why the ranking put it there; device-local) | Only in shared-queue mode (see Sync), without reason |
| `download` | episodeKey, state, localFile, bytes, origin (`auto` / `manual`), finishedAt | **No.** Device-local |

### Listening context

Each listening event also records its context, so later on-device learning can find deeper patterns (time of day, commute, show fatigue) without a new schema. Every field is optional: older events, and events from older app versions, don't have it.

- **duration**: the episode's length, so position reads as a share heard.
- **source**: where the user did it: `upNext`, `latest`, `show`, `player`, `carPlay`, `remote` (headphones, lock screen, car buttons), `automatic` (an episode ended), `other`. For `finished`, where the episode was started.
- **queuePosition** and **queueReason**: its place in Up Next at the time, and why it was there (`new`, `favouriteShow`, `inProgress`, `pinnedShow`, `explore`, `manual`). Recording the reason lets learning tell the user's own choices from the ranking's suggestions.
- **speed**, **route** (`speaker`, `headphones`, `bluetooth`, `carPlay`, `airPlay`, `other`), **device** (`phone`, `pad`, `tv`, …) and **timeZone**, so `at` reads as local time.

Raw events are kept: they're small, and learning needs them. A value a newer app version sends that this one doesn't know is left out, and the event is kept.

Device settings (Wi-Fi only, auto-download, X, cap, manual-download expiry, autoplay, search provider, sync on/off, shared queue on/off) live in `UserDefaults` and are not synced.

## Sync (when enabled)

- Off until the user turns it on in Settings (as the privacy policy says).
- `CKSyncEngine` against the user's **private** database, in a custom zone `Library`. CloudKit container: `iCloud.dk.queuecumber.app`. Schema: `cloudkit/schema.ckdb`; setup in `docs/icloud.md`.
- Every field is stored encrypted (`encryptedValues`): paid feed addresses carry their token, and the history is private.
- **When changes arrive:** CloudKit sends a silent push when another device saves a change (`aps-environment`, `remote-notification` background mode), and the engine fetches it. The app also checks when it comes to the front and in background refresh, as pushes can be delayed or dropped.
- Record types: `Subscription`, `PlayState`, `ListeningEvent`, `SharedQueue`. Episodes are never uploaded; each device rebuilds them from the feeds.
- **Queue mode is a per-device switch:**
  - **Shared queue:** the device joins one queue shared by every device that has it switched on. That queue is a single `SharedQueue` record holding the ordered episode keys, manual edits and pins. Whichever device re-ranks or edits it writes the new order.
  - **Separate queue** (default): the device keeps its own queue, ranked locally. Listening history still syncs, so the show affinity is learnt from everything you hear, while the order and manual edits stay on this device.
- **Change tracking:** SQLite triggers note every change to a synced row in a `syncChange` table, whichever code made it. Changes that came from iCloud are applied with tracking switched off, so they aren't sent back. Columns that only describe the feed (title, validators, refresh status) don't count as changes.
- **Conflicts:** the later change wins, per record, by when the change was made on the device. A change waiting to be sent that is newer than the one coming in is kept and sent instead.
  - `PlayState`: in practice the most recent play wins.
  - `Subscription`: the subscription and the user's settings (download policy, max episodes, speed) travel as one record.
  - `ListeningEvent`: append-only, so it cannot conflict.
  - `SharedQueue`: last writer wins for the order. A device whose own edit lost keeps its manual places that the shared queue lacks and sends the merged queue back, so a manual change is never silently dropped.
- **First sync:** everything on the device is queued, dated by when it actually happened (last play, event time), so newer data already in iCloud still wins.
- Growth: listening events are a few hundred bytes each and are kept whole, locally and in CloudKit, for later on-device learning. The ranking only reads the last 180 days.
- Turning sync off stops the engine and keeps local data. A separate "Remove iCloud data" button deletes the zone.

## Feed refresh

- Conditional GET (`ETag` / `If-Modified-Since`), with a per-show backoff:
  - a show is fetched at most every 15 minutes;
  - a show with no new episode for 30 days, at most once a day;
  - a broken or insecure-only feed is retried every 6 hours;
  - a host that can't be reached (offline, timeout) is retried after 15 minutes, without counting as a refresh.

  Pull to refresh ignores the backoff. Four feeds are fetched at a time.
- Triggers: app open, CarPlay connect, `BGAppRefreshTask` (iOS decides the timing), and pull to refresh.
- **No cleartext.** A plain `http://` feed is upgraded to `https://` and tried there. If the https address can't be reached securely (certificate or connection failure), the show is marked with the status **"Not available securely"**; other errors (such as 404, or a feed that doesn't parse) mark it as broken, as for any feed. There is no App Transport Security exception, for feeds or for episodes.
- Requests carry no cookies and no identifiers, and use a `Queuecumber/<version>` User-Agent.

### Private (paid) feeds

Services like Supporting Cast, Patreon and Supercast give each subscriber a private feed address, added by pasting it in (POD-2). Paid shows sold through Apple Podcasts can't be supported: Apple only delivers them in its own app.

- The address is a secret: its token sits in the path or query, or it carries a login (`https://user:pass@host/feed`). It is stored like any feed address and, with sync on, goes only to the user's private iCloud.
- Logs and error messages only ever show the host (`FeedURL.redacted`).
- A login is sent as an HTTP Basic `Authorization` header, never in the URL, and only to the feed's own host: a redirect to another host drops it, and a permanent move to another host isn't stored, because the login can't go with it.

## CarPlay

The app has the CarPlay audio entitlement. A `CPTemplateApplicationScene` (declared in the scene manifest; the phone's window stays SwiftUI's) shows a tab bar with **Up Next**, **Latest** and **Library** (shows, then their episodes) as list templates, and the system **Now Playing** template with a playback-rate button and an Up Next button. It drives the same `AppModel` as the phone, so the queue, positions and history are shared, and the lists follow changes on the phone. Artwork in the lists is what's already on the device; the car never triggers a download. Test it with the Simulator's *I/O › External Displays › CarPlay*.

## Queue ranking v1

Plain, explainable rules, with no on-device ML yet. Each new or unplayed episode gets a score:

- **Show affinity:** the show's listening signals, decayed over about 60 days:

  | What you did | Counts |
  |---|---|
  | Heard to the end (the played rule above) | +1 |
  | Skipped in the player, less than halfway in | −1 |
  | Skipped in the player, halfway or more | 0 (you heard most of it; often just the outro) |
  | Chose another episode midway (`switched`) | 0, however far in: it stays in the queue, started |
  | "Skip This Episode", less than halfway in | −0.3 |
  | "Less From This Show" | −1 |
  | Moved up / down by hand | +0.5 / −0.5 |

  A skip or "Skip This Episode" of the exploration pick counts half: it was the ranking's idea, not yours.
- **Exploration:** the 5th place goes to a show you haven't started an episode of in your last **10** plays, so the ranking doesn't only feed itself. It takes the show heard longest ago (never counts as longest) and its newest episode, so the queue stays put between rebuilds. If the top 5 already holds such a show, nothing changes. Pinned shows and episodes placed by hand still go first, and a pinned show doesn't count as something different. Its reason is "Something different: a show you haven't heard lately".
- **Freshness:** decays with the episode's age; news-like shows (daily cadence) decay faster.
- **Continuity:** episodes already started rank high; for serial shows, the next episode in order follows the last finished one.
- **Pins:** pinned shows always go first. Manual queue edits are kept and never reordered by the ranking.

The app can show the user why an episode is where it is ("You finish most episodes of this show").

Starting values, to be tuned with real listening:
- affinity half-life 60 days, squashed so it never outweighs a brand-new episode by much;
- freshness half-life 7 days, or 1 day for shows that publish about daily;
- a started episode gets +2, so it stays near the top;
- finished, skipped and removed episodes leave the queue; the queue holds at most 50 entries, plus anything placed by hand.

Taking an episode out by hand comes in two kinds:
- **Skip This Episode** (`dismissed`, the full swipe in Up Next) takes it out and counts a little against the show (−0.3, see above), so many of them add up. The episode stays unplayed in Latest and on the show's page.
- **Less From This Show** (`removedFromQueue`) takes it out and counts against the show, like skipping it half-heard in the player (`skipped`).

`QueueMaintainer` rebuilds the queue in one transaction; the app runs it after each refresh and after adding a show. Candidates are the newest **3** unplayed episodes of each subscribed show from the last **90 days**, plus anything started or placed by hand, so a show with a long back catalogue doesn't flood the queue.

Serial shows (`itunes:type` serial) aren't handled yet; that needs the parser to read the tag.

## Downloads (POD-3 decisions)

- Background `URLSession` for downloads. Wi-Fi only maps to `allowsCellularAccess` / `allowsExpensiveNetworkAccess`.
  - **"Only on Wi-Fi"** (on by default): automatic downloads wait for Wi-Fi (no cellular, no Low Data Mode). With it off, or for downloads you start by hand, any connection is used. Changing it restarts waiting transfers under the new rule.
  - The app runs the rules on launch, after a refresh and whenever the queue changes, then lines the running transfers up with the records (`DownloadReconciler`): every queued record without a transfer is started (also ones left over when the app was closed), and every transfer whose record the rules removed is cancelled.
  - Background app refresh (`BGAppRefreshTask`, asked for about hourly; iOS decides when) checks the feeds and starts new downloads while the app isn't open.
  - Files live in Application Support, excluded from backups, and a downloaded episode plays from its file.
  - **Deleting a download by hand** keeps its record as *expired* (like the "keep for X days" rule), so it isn't downloaded straight back while it's still near the top of the queue. Downloading it again by hand starts over.
- **Settings** (playback and downloads) are stored on the device only, in `UserDefaults`, and are not synced.
- Auto-download (on by default) keeps the top **5** queue entries downloaded. Per-show `always` / `never` override this.
- **5 GB** cap. When full, fewer episodes are downloaded; nothing in the top 5 is deleted to make room.
- An auto-downloaded episode is removed **24 h after it stops being wanted**:
  - it has been played to the end;
  - it was skipped or removed from the queue;
  - it has been ranked below the top 5.
  
  If it climbs back into the top 5 within those 24 h, it stays.
- **Manual downloads and "Always download" shows** follow the same rules:
  - removed 24 h after they're played;
  - an unheard one is kept until played, unless **"Keep manual downloads for X days"** is switched on (off by default; X = 7 when switched on). Then it is removed X days after it was downloaded, heard or not. Its record stays as *expired*, so it isn't downloaded straight back while it's still in the top 5 or the show's newest N.
- **"Always download" shows also have a per-show maximum** (default 3 episodes). Only the newest N unheard episodes are kept; older ones are removed 24 h after dropping out of the newest N.
- **Unsubscribing** removes all of the show's downloads 24 h later, so an accidental unsubscribe can be undone.
- An episode you download again after playing it isn't removed until you play it again.
- **Failed downloads** are retried after 15 minutes, then 30, 60 and so on (at most a day apart), up to 5 times. After that the failure is shown, and you can retry by hand.

So every download has a cleanup path.

## Network calls (for the privacy policy)

1. The feeds, episode files and artwork of the shows the user subscribes to, fetched directly from their hosts. Artwork may sit on a different host than the feed (often an image CDN). It is fetched like feeds: https only (http addresses are tried as https), no cookies, no cache, the same User-Agent, and never with the feed's login. An episode's own artwork is used when it has one, otherwise the show's.
2. Search queries to the chosen provider (POD-9).
3. The user's own iCloud private database, if sync is enabled.

Nothing else.

## Decided in review

1. **Cleartext:** `http://` feeds are tried over https, otherwise reported as broken. No ATS exception.
2. **Queue order across devices:** a per-device switch between a shared queue and a separate one (see Sync).
