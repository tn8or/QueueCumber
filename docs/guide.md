---
layout: page
title: User guide
permalink: /guide.html
---
<!-- This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/. -->

*Queuecumber is still being built. This guide describes how version 1 will work.*

## Bringing your shows from Apple Podcasts

Apple Podcasts has no export button, so Queuecumber uses a Shortcut:

1. In Queuecumber, choose **Import from Apple Podcasts** and add the Shortcut it offers.
2. Run it. iOS asks whether the Shortcut may share your podcasts with another app. Choose **Allow once** or **Always allow**.
3. Queuecumber opens with the list and subscribes to every show.

Everything happens on your iPhone. The list goes straight from Apple Podcasts to Queuecumber.

You can also import or export a standard OPML file to move to or from any other podcast app.

## How the queue is built

Your queue ranks new and unfinished episodes by a few simple rules:

- **Shows you finish** move up. **Shows you skip** early move down. Skipping near the end, or switching to another episode halfway through, counts for nothing.
- **Something different:** the 5th place in Up Next goes to a show you haven't listened to lately, so the queue doesn't only feed itself.
- **Newer episodes** rank higher. Daily news shows fade faster than weekly ones.
- **Episodes you've started** stay near the top. For serial shows, the next episode follows the last one you finished.
- **Pinned shows** always go first.

Move or remove anything by hand: your changes stay put and also teach the ranking. Queuecumber can tell you why an episode is where it is.

**Autoplay** (on or off) decides whether the next episode starts by itself.

## Downloads

- **Auto-download** (on by default) keeps the top 5 of your queue downloaded.
- Per show you can choose **Follow the queue**, **Always download** (with a maximum number of episodes, 3 by default) or **Never download**.
- A **storage cap** (5 GB by default) limits the total. When it's full, fewer episodes are downloaded; nothing in your top 5 is deleted to make room.
- **Wi-Fi only** keeps downloads and sync off mobile data.

Downloads clean up after themselves:

| Download | Removed |
|---|---|
| From the queue | 24 h after it's played, skipped, or drops below the top 5 (it stays if it climbs back within those 24 h) |
| Manual, or from an "Always download" show | 24 h after it's played |
| Manual or "Always", never played | Kept, unless **Keep manual downloads for X days** is on (7 days by default) |
| From a show you unsubscribed from | 24 h after unsubscribing, so you can undo it |

## "Not available securely"

Queuecumber only connects over encrypted connections. If a show's feed is only offered over plain `http://`, Queuecumber tries the secure address instead. If the host doesn't offer a secure connection there, the show is marked **Not available securely** and isn't updated. If the secure address answers with an error instead, the show is shown as broken, like any feed that stops working. Ask the show's host to offer an https feed.

## Sync between devices

iCloud sync is optional. When it's on, your subscriptions, listening positions and listening history follow you between your devices. It uses your own private iCloud storage, which the developer cannot read.

Each device chooses its queue mode:

- **Separate queue** (default): the device ranks its own queue. It still learns from everything you hear on your other devices.
- **Shared queue:** the device joins one queue shared with your other devices that have it on, including your manual changes and pins.

Downloads and settings stay on each device.
