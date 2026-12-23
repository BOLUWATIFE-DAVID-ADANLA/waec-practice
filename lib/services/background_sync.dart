import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:workmanager/workmanager.dart';

import '../data/quiz_store.dart';
import 'sync_service.dart';

const periodicTask = 'com.example.waecPractice.answerSync';

Uri get answerEndpoint {
  const override = String.fromEnvironment('API_BASE_URL');
  final base = override.isNotEmpty
      ? override
      : (Platform.isAndroid ? 'http://10.0.2.2:8080' : 'http://127.0.0.1:8080');
  return Uri.parse('$base/answers');
}

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, data) async {
    WidgetsFlutterBinding.ensureInitialized();
    final client = http.Client();
    QuizStore? store;
    try {
      store = await QuizStore.open();
      await SyncService(store, client, answerEndpoint).sync();
      return await store.pendingCount() == 0;
    } catch (_) {
      return false;
    } finally {
      client.close();
      // sqflite can share a DB with a foreground worker in the same isolate.
      // Do not close it here; a headless engine releases it on termination.
    }
  });
}

class BackgroundSync {
  bool available = false;

  Future<void> initialize() async {
    try {
      await Workmanager().initialize(callbackDispatcher);
      await Workmanager().registerPeriodicTask(
        periodicTask,
        'answer-sync',
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
      available = true;
      await enqueue();
    } catch (_) {
      available = false; // Local saving and foreground retries still work.
    }
  }

  Future<void> enqueue() async {
    if (!available) return;
    try {
      // iOS one-off tasks run in-process; periodic BGTaskScheduler is the fallback.
      await Workmanager().registerOneOffTask(
        'waec-answer-upload',
        'answer-sync',
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingWorkPolicy.keep,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(seconds: 30),
      );
    } catch (_) {
      available = false;
    }
  }
}
