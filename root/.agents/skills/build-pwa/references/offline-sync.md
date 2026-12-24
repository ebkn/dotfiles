# Offline writing and sync (level 4)

How changes made on the device reach the server once, without loss, and how the app stays honest while they wait. The marks are defined in `SKILL.md`. These patterns come from one phone-first app (a review log kept in IndexedDB, synced to a Cloudflare Worker and D1); each names the failure it prevents.

## Settle these first

| Decision | Default | Why it cannot wait |
| --- | --- | --- |
| What may be written offline? (rework) | Only facts that are only ever appended, never undone or edited (an answer, an open). Other changes wait for the network, and the screen says so | An undo that deletes the server's record cannot be ordered against a queued change: the queue, sent after an undo made online meanwhile, brings back what was undone. One reading app built an outbox for every move, then removed it and went read-only offline, keeping only opens |
| Which copy is the source of truth? | The device's until the server confirms an entry, the server's after | It decides the conflict rule and what "clear offline data" loses |
| Store facts or results? | An append-only log of facts; compute state from it | State computed on the device can be recomputed when a rule or threshold changes, for past entries too |
| How does an entry say it was sent? | A field `synced: 0 \| 1` on the entry | IndexedDB cannot index booleans. A missing field counts as unsent, so entries stored before sync existed are sent without a migration |

## Criteria

- [ ] **The server confirms by id, and writes are idempotent** (rework)
      `verify:` send a batch, drop the response, send it again · `pass:` one row each. The server answers `{ stored: id[] }`; the client marks only those ids. Server writes are `INSERT OR IGNORE` or `ON CONFLICT … DO UPDATE` with a merge that only moves one way
- [ ] **Conflicts resolve by fields that move one way**
      `verify:` change an entry on two devices, or change it here while a sync runs · `pass:` the result does not depend on order. An undo goes false → true only (`MAX(undone, excluded.undone)`), and a local change not yet sent wins over the server's copy of the same entry
- [ ] **Read-modify-write happens in one transaction** (rework)
      `verify:` finish a write while a sync stores its merge · `pass:` both survive. Do the `put` from the `get`'s `onsuccess` in the same transaction; the transaction stays open for requests made there
- [ ] **One function holds each rule: each merge, and "not sent yet"** (rework)
      `verify:` search for every place that merges the same kind of entry, and every test of the sent mark · `pass:` all call one function. A copy changed in one place is silently undone by the next; the count shown before "clear offline data" must be what the sync really sends
- [ ] **One sync runs at a time, and a request during it is not lost** (rework)
      `verify:` answer twice quickly while a slow sync runs · `pass:` both reach the server without reopening the app. Keep the running sync's promise; a request while it runs sets an "again" flag, and the sync runs once more when it ends
- [ ] **Reading the store back does not drop newer in-memory changes** (rework)
      `verify:` make a change while a sync re-reads the store · `pass:` the change stays on screen and is sent. Merge the stored list with memory: keep entries not stored yet, and let an in-memory change win over its stored copy
- [ ] **One bad record does not block the rest**
      `verify:` store a record the server always refuses, then sync · `pass:` the other steps (pull, media) still run, and the refusal is logged. A signed-out error still stops the whole sync
- [ ] **What waits is visible**
      `verify:` go offline and make changes · `pass:` the app shows how many are not sent, says the server is not reached, and offers a retry. When storage may be evicted (`persist()` said no), it says those entries may be lost
- [ ] **Media for the next session is fetched ahead, into IndexedDB**
      `verify:` prepare a session online, then run it offline · `pass:` its media plays. Store Blobs in IndexedDB, not in the shell's Cache Storage; fetch in priority order with a cap a request; skip what the store already holds, asked from the store, not from a flag
- [ ] **Only what the device holds is offered, and a fallback never skews data**
      `verify:` start a session with some media missing · `pass:` items that need it are left out or fall back. A fallback (the device's speech for a missing clip) is fine where it changes only comfort, never where it changes what is measured
- [ ] **The rules can be tested without a browser** (rework)
      `verify:` read the tests · `pass:` merges are pure functions; watchers and recovery steps take `document`, `window`, the worker container, `caches` or the storage factory as parameters, and a `fetch` that throws stands for offline. The service worker the build writes is itself run in a test with stand-ins for `self`, `caches` and `fetch` (stand-in responses need `type: "basic"`, or `"opaqueredirect"` for a manual redirect, as a browser gives). The test runtime (workerd, Node) has no DOM, so a rule left in a component or in `sw.js` alone has no test

## Sources

- IndexedDB keys and indexes — https://developer.mozilla.org/en-US/docs/Web/API/IndexedDB_API/Basic_Terminology
- Transaction lifetime — https://developer.mozilla.org/en-US/docs/Web/API/IDBTransaction
- Background Sync support — https://caniuse.com/background-sync
