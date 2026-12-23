import 'dart:convert';

import 'package:http/http.dart' as http;

import '../data/quiz_store.dart';

class SyncService {
  SyncService(this.store, this.client, this.endpoint);
  final QuizStore store;
  final http.Client client;
  final Uri endpoint;
  bool _running = false;

  Future<void> sync() async {
    if (_running) return;
    _running = true;
    final budget = Stopwatch()..start();
    try {
      // Bound each worker run; another pass picks up any remaining records.
      for (var i = 0; i < 20 && budget.elapsed.inSeconds < 18; i++) {
        final event = await store.nextUpload();
        if (event == null) break;
        final id = event['event_id'] as String;
        try {
          final response = await client
              .post(
                endpoint,
                headers: {
                  'Content-Type': 'application/json',
                  'Idempotency-Key': id,
                },
                body: jsonEncode({
                  'eventId': id,
                  'attemptId': event['attempt_id'],
                  'questionId': event['question_id'],
                  'selected': event['selected'],
                  'revision': event['revision'],
                }),
              )
              .timeout(const Duration(seconds: 8));
          if (response.statusCode < 200 ||
              response.statusCode >= 300 ||
              (jsonDecode(response.body) as Map<String, dynamic>)['eventId'] !=
                  id) {
            throw const FormatException(
              'Server did not acknowledge this answer.',
            );
          }
          await store.acknowledge(id);
        } catch (_) {
          // A timed-out request might already have committed at the server.
          // Keep the same event ID so retrying cannot apply it a second time.
          await store.retryLater(event);
          break;
        }
      }
    } finally {
      _running = false;
    }
  }
}
