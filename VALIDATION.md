# Verification performed

Verified on 24 December 2026 with Flutter 3.47.9 / Dart 3.13.7.

- `flutter analyze`: passed, no issues.
- `flutter test`: passed, 9 tests.
- `python3 -m unittest discover -s server -v`: passed, 5 tests, including real HTTP timeout after server commit.
- `flutter build ios --simulator --debug`: passed.
- `flutter build apk --debug`: passed.
- Installed and launched on an iPhone 17 simulator running iOS 27.0; visually checked the results screen with a persisted answer and queued upload. Started the mock server, observed the automatic retry, verified one unique server event and an empty phone outbox.

Tests exercise storage rollback, restart recovery, expiry, answer revision ordering, submission, grading, retries, acknowledgement validation, and server deduplication. Actual scheduling while the app is terminated is OS-controlled and was not verified on a physical device. Android was compiled but not exercised in an emulator.
