---
layout: page
title: iCloud setup
permalink: /icloud.html
---
<!-- This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/. -->

How the iCloud side of sync is set up. This is for the maintainer; forks use their own container.

## What's in iCloud

Sync uses `CKSyncEngine` against the user's **private** database in the container `iCloud.dk.queuecumber.app`, zone `Library`. The record types and their fields are in [`cloudkit/schema.ckdb`](https://github.com/tn8or/QueueCumber/blob/main/cloudkit/schema.ckdb). Every field is encrypted, so not even the CloudKit Console shows their contents. How it maps to the database is in [ARCHITECTURE.md](https://github.com/tn8or/QueueCumber/blob/main/docs/ARCHITECTURE.md) under "Sync".

## One-time setup

1. **App ID.** *Certificates, Identifiers & Profiles › Identifiers › dk.queuecumber.app*: iCloud enabled with CloudKit, and the container `iCloud.dk.queuecumber.app` assigned.
2. **Schema in Development.** TestFlight and App Store builds use the **Production** environment, where CloudKit doesn't create record types on its own. Load the schema into Development first, on a Mac with Xcode:
   1. In the [CloudKit Console](https://icloud.developer.apple.com/), open *Settings › Tokens* (top right) and create a **management token**.
   2. Save it for `cktool`:
      ```sh
      xcrun cktool save-token --type management
      ```
   3. Import the schema from the repository root:
      ```sh
      xcrun cktool import-schema \
        --team-id 4Q57LAWR77 \
        --container-id iCloud.dk.queuecumber.app \
        --environment development \
        --file cloudkit/schema.ckdb
      ```
3. **Deploy to Production.** In the CloudKit Console, open the container and choose *Deploy Schema Changes…*, check the four record types and deploy.

## When the schema changes

Add fields or record types in `cloudkit/schema.ckdb` together with the code, import it to Development as above and deploy before the TestFlight build that needs it. Production never loses fields or record types, so only ever add.

Until a record type is in Production, the app keeps that kind of change on the device and shows the error under *Settings › iCloud*. Nothing is lost: it's sent at the next launch after the schema is deployed.
