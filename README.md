# Field Visits: works without signal

A Flutter app for a field agent who visits shops all day. Log a visit, see
today's visits, and trust that nothing is lost when the network drops.

| Log a visit | No signal: saved on phone | After restart: synced | Unsaved text is protected |
|---|---|---|---|
| ![](docs/log-visit.png) | ![](docs/offline.png) | ![](docs/synced-after-restart.png) | ![](docs/discard-prompt.png) |

## Run it

Needs the stable Flutter SDK (built and tested with Flutter 3.47.9 / Dart 3.13)
and an Android emulator or iOS simulator.

```bash
flutter pub get
flutter run
```

Run the tests (no device needed):

```bash
flutter test
```

### Try the offline behaviour

In a debug build (`flutter run`), tap the **sliders icon** (top right) to open
the network simulator. Release builds hide it unless built with
`--dart-define=SHOW_NETWORK_SIMULATOR=true`.

1. Turn on **Simulate no signal**, then log a visit. It shows **Will retry**,
   and the banner says it is saved on the phone.
2. Kill the app and open it again. The visit is still there.
3. Turn the switch off, or pull down on the list. The visit syncs and shows **Synced**.

The **random failure rate** slider (30% by default) makes the fake server
fail some uploads at random, so you can watch the retries work. Turning on
airplane mode on the emulator also works.

## What's in it

- **Two screens.** *Today's visits* lists visits newest first, each with a
  sync badge (Saved on phone / Syncing / Synced / Will retry) and the last
  error. *Log a visit* has the shop name (required), the outcome (four fixed
  choices, quick to tap with one thumb) and an optional note.
- **Saved on the phone first.** A visit goes into SQLite before any network
  call. Saving never waits on the network, so the form works the same with or
  without signal.
- **Outbox sync with retries.** Failed uploads retry with exponential backoff
  (2s, 4s, 8s … up to 5 minutes, plus random jitter). They never give up and
  are never deleted.

## How it works

```
 LogVisitScreen ──save──▶ VisitsController ──insert──▶ SQLite (source of truth)
                                 │                           ▲      │ changes stream
                                 │ requestSync               │      ▼
 VisitsScreen ◀──────────────────┼─────────────────────── reload today's visits
                                 ▼
                          SyncScheduler   (when: on save, on start, signal back,
                                 │         app resumed, every 30s, next retry due)
                                 ▼
                           SyncEngine     (how: lock, mark syncing, upload,
                                 │         mark synced or failed + backoff)
                                 ▼
                          VisitApi  ◀── FakeVisitApi today; an HTTP client later
```

| File | Role |
|---|---|
| `lib/models/visit.dart` | The `Visit` model, `Outcome`, `SyncStatus` |
| `lib/data/sqlite_visit_repository.dart` | SQLite storage with versioned migrations |
| `lib/sync/sync_engine.dart` | Retry, backoff and concurrency rules. Plain Dart, fully tested |
| `lib/sync/sync_scheduler.dart` | *When* to sync: connectivity, app lifecycle, timers |
| `lib/sync/visit_api.dart` | The backend interface, and the fake server that misbehaves on purpose |
| `lib/models/visit_draft.dart` | Cleans and checks what the agent typed (shared by the form and the controller) |
| `lib/core/` | Safe-to-show error types, and a logger that never records shop names or notes |

### Decisions that keep data safe

1. **The phone makes the ID.** Each visit gets a UUID when it is saved, and
   that UUID is also the idempotency key. If the server stored a visit but the
   reply was lost, the retry overwrites the same record instead of creating a
   duplicate. A real backend must upsert on this ID too.
2. **Mark the visit, then upload it.** A visit is marked `syncing` before the
   upload starts. If the app is killed mid-upload, it starts up with rows
   still in `syncing`, and `recover()` puts them back in the queue.
3. **One sync at a time.** If something asks for a sync while one is running,
   the engine runs one more pass afterwards, so a visit saved mid-sync does not
   wait for the 30-second timer. Two passes never send the same visit twice.
4. **Some triggers skip the backoff.** When signal returns, the app comes to
   the foreground, or the agent pulls to refresh, waiting visits retry
   straight away. Timers respect the backoff.
5. **Every upload has a timeout** (20s), so a hung connection can't stall the
   queue.
6. **Uploads go oldest first**, and one failed visit does not block the rest.

## Error handling: what can go wrong, and what the app does

The rule is that a visit the agent saved is never lost or duplicated, the app
never crashes or freezes, and the agent only ever sees plain words, never raw
error text.

| What goes wrong | What the app does | Tested in |
|---|---|---|
| No signal, or the server is down | Visit saved on the phone, marked **Will retry**, retried with backoff | `sync_engine_test`, `log_visit_flow_test` |
| Signal returns / app reopened / pull to refresh | Waiting visits retry straight away, skipping the backoff | `sync_engine_test` |
| Upload hangs | Times out after 20s and is retried | `sync_engine_test` |
| Server stored it but the reply was lost | Retry sends the same ID; the server upserts, so no duplicate | `sync_engine_test`, `sync_engine_failures_test` |
| Server rejects it permanently (e.g. 422) | Kept and shown with the reason; retried only every 5 min, not hammered | `sync_engine_failures_test` |
| Unknown or long server error text | Shown as "Unexpected error" or cut to 120 chars; details go to the log only | `sync_engine_failures_test` |
| App killed or crashes mid-upload | Visit left in `syncing` is put back in the queue on the next sync | `sync_engine_test` |
| Storage write fails during sync (disk full, locked) | That visit stays queued; the others carry on; sync never throws | `sync_engine_failures_test` |
| Storage fails when saving the form | Friendly message; the form keeps the typed text | `visits_controller_test` |
| Storage can't open at startup | "Can't open your saved visits" screen with **Try again**, not a blank or crashed app | `error_screens_test` |
| List fails to load | Message with **Retry**; if a list was already on screen, it stays | `visits_controller_test` |
| A damaged row (or one from a newer app version) | That row is skipped and logged by ID; the rest load; nothing is deleted | `sqlite_visit_repository_test` |
| Phone clock moves backwards | Retry times too far ahead count as due, so nothing stalls | `sync_engine_failures_test`, `sqlite_visit_repository_test` |
| Unsynced visits from yesterday | Listed under "From earlier days, not synced yet" so they never vanish | `visits_controller_test` |
| Midnight passes with the app open | The list rolls over to the new day | (timer in `VisitsController`) |
| Agent presses back with typed text | "Discard this visit?" asks first | `error_screens_test` |
| Double tap on **Save** | Saved once (button locks while saving) | (form logic) |
| Bad input: blank, too long, control characters | Blocked with a clear message, cleaned before storing | `visit_draft_test` |
| Connectivity plugin fails | Assumes online; upload failures still drive retries | `visits_controller_test` |
| Any other uncaught error | Logged by global handlers; release builds show a calm fallback, not a red screen | (`main.dart`) |

## Security

| Area | What's in place |
|---|---|
| SQL injection | Every query uses `?` placeholders; there's a test that stores `'); DROP TABLE visits;--` and reads it back unchanged |
| Input | Shop name and note are trimmed, length-limited (counted in visible characters) and stripped of control characters, both in the form and again before saving |
| Data on the phone | SQLite sits in the app's private sandbox. Android backup, cloud backup and device-to-device transfer of it are **off** (`allowBackup="false"` plus `data_extraction_rules.xml`), checked on the emulator |
| Network | Cleartext HTTP is blocked on Android (`usesCleartextTraffic="false"`); iOS enforces HTTPS by default. No network calls exist yet (the server is a stub) |
| IDs | Visit IDs are UUID v4 from a cryptographic random source, so they can't be guessed or collide |
| Logs | Only visit IDs and error types are logged, never shop names or notes |
| Error text | Raw exceptions (which can hold URLs, tokens or stack traces) are never shown; the agent sees fixed, plain messages |
| Debug tools | The network simulator is hidden in release builds |
| Secrets | None in the repo; the stub needs no keys |

**Not done yet (needed before a real launch):** encrypting the database
(SQLCipher, with the key in Keystore/Keychain); authentication for the real
API (short-lived tokens in secure storage, never in SQLite); certificate
pinning, if the threat model needs it; a crash reporter wired into
`AppLog.error`; and release builds with `--obfuscate --split-debug-info`.

## Tests

49 tests, run with `flutter test`:

- `test/sync_engine_test.dart` covers the sync engine with a scripted server
  and a fake clock: success, failure plus backoff, waiting out the backoff,
  doubling and the 5-minute cap, forced retry, no duplicate when a reply is
  lost, one failure not blocking others, overlapping syncs, a visit saved
  mid-sync, timeouts, and crash recovery.
- `test/sqlite_visit_repository_test.dart` runs against real SQLite (through
  FFI). It covers data surviving a close and reopen (an app restart), the
  "today" filter and order, the backoff query, and stuck-row recovery.
  It also covers damaged rows, earlier-day queries, clock skew, SQL-looking
  text and duplicate IDs.
- `test/sync_engine_failures_test.dart` covers storage faults during sync,
  permanent and unknown server errors, and a clock that jumps backwards.
- `test/visits_controller_test.dart` covers load and save failures, input
  cleaning, earlier-day visits and a broken connectivity plugin.
- `test/visit_draft_test.dart` covers input rules and damaged-row parsing.
- `test/log_visit_flow_test.dart` is a widget test of the whole journey: form
  validation, saving with no signal, the "Will retry" badge, then signal
  returning and the badge changing to "Synced".
- `test/error_screens_test.dart` covers the startup failure screen and its
  retry, and the discard prompt.

I also checked it by hand on an Android 16 emulator: logged a visit with no
signal, force-stopped the app, reopened it, and the visit was still there and
then synced (see the screenshots above). After the hardening pass I installed
over the old build (the saved visit still loaded), checked the "too short"
and "choose an outcome" messages, the discard prompt, and that Android
reports backup as off for the app.

## Trade-offs and limits

- **Sync only runs while the app is open.** If the agent logs visits offline
  and closes the app, they sync the next time it opens.
- **The fake server is in memory**, so its data resets when the app restarts.
  The phone's data does not.
- **The database is not encrypted.** It's protected by the app sandbox and
  kept out of backups, but a rooted phone could read it. SQLCipher is the
  next step if the data is sensitive.
- **No edit or delete**, so a visit saved by mistake stays (and syncs).
- **"Today" uses the phone's clock and time zone.**

## What I'd do next

1. **Background sync**, with `workmanager` (Android WorkManager / iOS
   BGTaskScheduler), so visits upload even when the app is closed. This is
   the one thing I'd change first: today the promise "it will sync" quietly
   depends on the agent opening the app again.
2. A real `HttpVisitApi`, with auth and a server that upserts on the visit ID.
   Map timeouts, 5xx and 429 to retryable `SyncException`s, and 4xx to
   `retryable: false`; the engine already handles both.
3. A photo of the shop front: save the file locally, then upload it as its own
   outbox item, so a large photo never holds up the visit record.
4. Batch uploads when many visits are waiting, and record the GPS location
   with each visit.
5. Edit or delete a visit before it syncs.

## How I used the coding agent

I had the agent read the brief and propose a plan first, then pushed back
before any code was written. I chose SQLite over a key-value store (so each
visit can be queried and updated by sync state), had the IDs made on the
phone (so retries can't create duplicates), and kept the sync engine as plain
Dart outside the UI (so it can be tested with a fake clock). The end-to-end
widget test caught a real bug: after signal returned, visits waited out their
backoff (up to 5 minutes) before retrying. I added a forced retry for
signal-back, app-resume and pull-to-refresh, plus a test for it.
