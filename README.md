# WAEC Practice

A Flutter phone app with one scrollable Mathematics quiz screen and a results screen. It includes five original WAEC-style objective questions, a ten-minute timer, immediate SQLite answer storage, a durable upload queue, background retry, and a Python mock server with persistent deduplication.

## Run

Requirements: Flutter 3.47.9 / Dart 3.13.7 or compatible newer SDK, Python 3.9+, and an Android emulator/phone or iOS simulator/phone. iOS targets 15+ and needs Xcode; Flutter resolves native plugin dependencies during the build. This project targets Android and iOS, not Flutter web.

From this directory:

```sh
flutter pub get
python3 server/mock_server.py
```

Leave the server running. In another terminal:

```sh
flutter devices
flutter run -d <device-id>
```

Default server address:

| Target | Address |
| --- | --- |
| Android Studio emulator | `http://10.0.2.2:8080` |
| iOS simulator | `http://127.0.0.1:8080` |

For a physical phone, use the computer's LAN address and keep both devices on the same network:

```sh
python3 server/mock_server.py --host 0.0.0.0
flutter run -d <device-id> --dart-define=API_BASE_URL=http://192.168.1.20:8080
```

Replace the example IP. Omit a trailing slash from `API_BASE_URL`. iOS may ask for Local Network permission; allow it for the mock server. Android permits cleartext HTTP only in the debug manifest. iOS permits local networking through its local-network ATS exception. Use an HTTPS URL for release builds or nonlocal servers. The LAN mock server has no authentication: bind to localhost unless testing on a phone.

The quiz starts on its first successful local initialization. There is one persistent attempt: reopening resumes the quiz or its results. To start a fresh demonstration, clear app data or uninstall/reinstall. A hot restart alone intentionally preserves it. Resetting app data removes unsynced answers; keep it until uploads complete if those answers matter.

## Walkthrough and choices

### 1. Questions and screen

`assets/questions.json` contains all five questions, four options each, answer indices, and explanations. `Question` validates the file. The file is bundled as a Flutter asset, so the quiz loads offline. The first attempt snapshots those questions in SQLite; a later app update cannot change the question text or answer key halfway through that attempt.

`lib/screens/quiz_screen.dart` shows all five questions in a scrolling list, a pinned timer, answered progress, storage/sync status, and a submit button. Answers may be changed until submission or expiry. A confirmation warns about unanswered questions. Submitting scrolls to results, showing score, the student's answer, the correct answer, and an explanation for each question. Unanswered questions score zero. Results work without a server.

### 2. Countdown across restarts

`attempts.deadline_ms` is saved once as `now + 10 minutes`. Each tick and app resume displays `max(0, deadline - now)`. The periodic timer only repaints; it never subtracts one from a persisted counter. Closing the process, suspension, reboot, and timezone changes do not restart the quiz. Reopening after the deadline shows results immediately. The storage layer also rejects answers at or beyond the deadline, so a delayed UI tick cannot allow late answers.

This offline practice timer trusts the device clock. Manually changing the system clock can affect remaining time. A high-stakes examination would require trusted server time and a separate timing policy.

### 3. Immediate local saving

`lib/data/quiz_store.dart` uses SQLite via `sqflite`, rather than an in-memory cache or a deferred preferences write. Each accepted option tap awaits a transaction that writes both:

- the current answer and its revision;
- its pending outbox event.

Only after that commit does the UI show the new selection as saved. Input is briefly disabled while saving to preserve tap order. A crash cannot commit the answer without also queuing its upload. A failed save leaves the old selection and shows a retry message. No network request is required to answer or submit. No application can retain a tap if the process dies before its local write commits; the saved-state indicator represents completed storage.

### 4. Reliable upload and deduplication

`lib/services/sync_service.dart` drains SQLite's outbox. It runs after saving, at startup/resume, and on a three-second foreground polling cycle. It attempts the actual endpoint rather than treating a connectivity signal as proof of internet access. Failed uploads remain on disk with an exponential retry delay (2, 4, 8 seconds, up to 120 seconds). Retry state survives restarting the app. Requests time out after eight seconds. A valid success response must acknowledge the matching event ID before the queue record is removed.

Each event has an immutable ID:

```text
attempt UUID : question ID : revision
```

Every retry uses the same ID in the body and `Idempotency-Key` header. Repeating the current selection creates no event. Changing an answer creates a new revision and retains earlier events until acknowledged. This preserves every accepted change.

**Delivery is at least once; the server applies each revision at most once.** A network client cannot promise that a request is never transmitted twice: the server may commit, then lose its reply. The durable mock server solves that ambiguity by storing the event ID and applying the answer in the same SQLite transaction. Duplicate events return the same acknowledgement without reapplying. Reusing an ID with a different body is rejected. Only a higher revision can replace the server's current answer, so concurrent or out-of-order uploads cannot restore an old choice. Server deduplication survives restarts too.

`lib/services/background_sync.dart` uses Workmanager for network-constrained one-off jobs and a periodic fallback. Android's periodic minimum is 15 minutes. iOS uses BGTaskScheduler with its permitted ID, native plugin registrant callback, and Background Modes already configured. Background timing is controlled by the OS, battery settings, and app usage. Force-stopping Android or force-quitting iOS can prevent work until the app is opened again. Instant upload while a terminated app has no execution time cannot be guaranteed. Pending answers stay safe and retry on the next allowed worker run or app resume. Foreground retry works even if background scheduling is unavailable.

The mock API uploads answer revisions only; it does not implement account authentication, a server-side final-submission protocol, or authoritative exam grading. Correct answers are bundled for offline practice. A production assessment needs those separate services.

### 5. Mock server and failure demonstrations

The server uses only Python's standard library. It keeps `server/mock.sqlite3` across restarts.

```sh
# Inspect current answers and count of uniquely processed events:
curl http://127.0.0.1:8080/answers

# Fail the first three uploads, then recover:
python3 server/mock_server.py --fail-first 3

# Commit an answer but delay its first reply beyond the app timeout:
python3 server/mock_server.py --delay-after-commit 10
```

Stop the old server before starting one on the same port. For the delayed-reply demonstration, use a new question/revision: an existing duplicate gets an immediate acknowledgement. Retries may appear in HTTP logs, while the unique event count increases only once for that revision. The server keeps only the newest revision per question in its `answers` table, alongside the complete deduplication ledger in `events`.

To demonstrate offline recovery: stop the server, choose answers, close and reopen the app, confirm answers and remaining time, then restart the server. With the app foregrounded, uploads drain automatically after their retry deadlines. Closing the app for more than ten minutes should reopen to results.

## Verification

```sh
flutter analyze
flutter test
python3 -m unittest discover -s server -v
flutter build ios --simulator --debug
# With an Android SDK configured:
flutter build apk --debug
```

Flutter tests cover the real SQLite store (FFI for desktop tests), file-backed database close/reopen, countdown recovery, late-answer rejection, atomic rollback when the outbox fails, answer revisions, lost acknowledgements, durable backoff, HTTP failure, mismatched acknowledgements, overlapping sync calls, grading, submission, and widget flows. Python tests cover concurrent retries, server restarts, revision ordering, conflicting ID reuse, and a real localhost HTTP timeout after commit. Native background scheduling still requires device testing; unit tests do not simulate the operating system's scheduler.

## Files to read in order

1. `assets/questions.json` and `lib/models/question.dart`
2. `lib/data/quiz_store.dart`
3. `lib/services/sync_service.dart` and `server/mock_server.py`
4. `lib/services/background_sync.dart`
5. `lib/screens/quiz_screen.dart` and `lib/main.dart`
6. `test/quiz_test.dart` and `server/test_mock_server.py`

Package references: [sqflite transactions](https://pub.dev/packages/sqflite), [Workmanager setup and platform limits](https://docs.page/fluttercommunity/flutter_workmanager/quickstart).
