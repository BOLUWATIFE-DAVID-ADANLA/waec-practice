import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:waec_practice/data/quiz_store.dart';
import 'package:waec_practice/main.dart';
import 'package:waec_practice/models/question.dart';
import 'package:waec_practice/screens/quiz_screen.dart';
import 'package:waec_practice/services/background_sync.dart';
import 'package:waec_practice/services/sync_service.dart';

void main() {
  late Database db;
  late QuizStore store;
  late List<Question> questions;
  late DateTime now;
  late Attempt attempt;

  setUpAll(sqfliteFfiInit);
  setUp(() async {
    questions = parseQuestions(
      File('assets/questions.json').readAsStringSync(),
    );
    now = DateTime.utc(2026, 12, 24, 9);
    db = await databaseFactoryFfiNoIsolate.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: QuizStore.createSchema,
      ),
    );
    store = QuizStore(db, clock: () => now);
    attempt = await store.loadOrCreate(questions);
  });
  tearDown(() async => db.close());

  test('loads five independent four-option questions', () {
    expect(questions, hasLength(5));
    expect(questions.every((q) => q.options.length == 4), isTrue);
  });

  test('reopening preserves committed answers and absolute deadline', () async {
    final directory = await Directory.systemTemp.createTemp('waec-reopen-');
    final path = '${directory.path}/quiz.db';
    Future<Database> open() => databaseFactoryFfiNoIsolate.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: QuizStore.createSchema,
      ),
    );
    final firstDb = await open();
    final firstStore = QuizStore(firstDb, clock: () => now);
    final first = await firstStore.loadOrCreate(questions);
    await firstStore.saveAnswer(first.id, questions.first.id, 2);
    await firstDb.close();
    now = now.add(const Duration(minutes: 3, seconds: 15));
    final reopenedDb = await open();
    try {
      final reopenedStore = QuizStore(reopenedDb, clock: () => now);
      final restored = await reopenedStore.loadOrCreate(questions);
      expect(restored.id, first.id);
      expect(restored.deadline, first.deadline);
      expect(restored.answers[questions.first.id], 2);
      expect(restored.remaining(now), const Duration(minutes: 6, seconds: 45));
      expect(await reopenedStore.pendingCount(), 1);
      now = now.add(const Duration(minutes: 8));
      expect(restored.isFinished(now), isTrue);
      expect(restored.remaining(now), Duration.zero);
      await expectLater(
        reopenedStore.saveAnswer(first.id, questions[1].id, 0),
        throwsA(isA<QuizClosed>()),
      );
    } finally {
      await reopenedDb.close();
      await directory.delete(recursive: true);
    }
  });

  test(
    'answer and outbox roll back together if the queue write fails',
    () async {
      await db.execute('''CREATE TRIGGER reject_upload BEFORE INSERT ON outbox
      BEGIN SELECT RAISE(ABORT, 'simulated full storage'); END''');
      await expectLater(
        store.saveAnswer(attempt.id, questions.first.id, 0),
        throwsA(isA<DatabaseException>()),
      );
      expect((await store.readAttempt()).answers, isEmpty);
      expect(await store.pendingCount(), 0);
    },
  );

  test(
    'same selection is a no-op; changes have stable increasing revisions',
    () async {
      await store.saveAnswer(attempt.id, questions.first.id, 0);
      await store.saveAnswer(attempt.id, questions.first.id, 0);
      expect(await store.pendingCount(), 1);
      await store.saveAnswer(attempt.id, questions.first.id, 1);
      expect(await store.pendingCount(), 2);
      expect((await store.readAttempt()).answers[questions.first.id], 1);
      expect(
        (await db.query(
          'outbox',
          orderBy: 'revision',
        )).map((e) => e['revision']),
        [1, 2],
      );
    },
  );

  test(
    'timeout after server commit retries the same event and drains queue',
    () async {
      await store.saveAnswer(attempt.id, questions.first.id, 1);
      final applied = <String>{};
      final ids = <String>[];
      var calls = 0;
      final client = MockClient((request) async {
        final payload = jsonDecode(request.body) as Map<String, dynamic>;
        final id = payload['eventId'] as String;
        ids.add(id);
        applied.add(id);
        expect(request.headers['Idempotency-Key'], id);
        if (++calls == 1) throw const SocketException('Acknowledgement lost');
        return http.Response(jsonEncode({'eventId': id}), 200);
      });
      addTearDown(client.close);
      final sync = SyncService(store, client, Uri.parse('http://mock/answers'));
      await sync.sync();
      expect(await store.pendingCount(), 1);
      // Backoff survives reconstruction of the store/service.
      await SyncService(
        QuizStore(db, clock: () => now),
        client,
        sync.endpoint,
      ).sync();
      expect(calls, 1);
      now = now.add(const Duration(seconds: 2));
      await sync.sync();
      expect(ids, [ids.first, ids.first]);
      expect(applied, hasLength(1));
      expect(await store.pendingCount(), 0);
    },
  );

  test(
    'HTTP errors and mismatched ACKs keep uploads; sync calls do not overlap',
    () async {
      await store.saveAnswer(attempt.id, questions.first.id, 2);
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        if (calls == 1) return http.Response('unavailable', 503);
        if (calls == 2) return http.Response('{"eventId":"someone-else"}', 200);
        return http.Response(
          jsonEncode({'eventId': jsonDecode(request.body)['eventId']}),
          200,
        );
      });
      addTearDown(client.close);
      final sync = SyncService(store, client, Uri.parse('http://mock/answers'));
      await Future.wait([sync.sync(), sync.sync()]);
      expect(calls, 1);
      now = now.add(const Duration(seconds: 2));
      await sync.sync();
      expect(await store.pendingCount(), 1);
      now = now.add(const Duration(seconds: 4));
      await sync.sync();
      expect(await store.pendingCount(), 0);
    },
  );

  test(
    'submission locks answers and grading includes unanswered questions',
    () async {
      await store.saveAnswer(
        attempt.id,
        questions[0].id,
        questions[0].correctIndex,
      );
      await store.saveAnswer(attempt.id, questions[1].id, 0);
      await store.finish(attempt.id);
      final result = await store.loadOrCreate(questions);
      expect(result.submitted, isTrue);
      expect(result.score, 1);
      expect(result.answers, hasLength(2));
      await expectLater(
        store.saveAnswer(attempt.id, questions[2].id, 0),
        throwsA(isA<QuizClosed>()),
      );
      expect(
        await store.pendingCount(),
        2,
      ); // Submission does not drop offline answers.
    },
  );

  testWidgets(
    'tap saves locally, then submission shows answers and solutions',
    (tester) async {
      final client = MockClient(
        (request) async => throw const SocketException('Offline'),
      );
      addTearDown(client.close);
      final sync = SyncService(store, client, Uri.parse('http://mock/answers'));
      await tester.pumpWidget(
        WaecApp(
          home: QuizScreen(
            store: store,
            initialAttempt: attempt,
            syncService: sync,
            background: BackgroundSync(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('10:00'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('math-01-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('math-01-0')));
      await tester.pumpAndSettle();
      expect((await store.readAttempt()).answers['math-01'], 0);
      expect(find.text('1 of 5 answered'), findsOneWidget);
      await tester.tap(find.text('Submit & see results'));
      await tester.pumpAndSettle();
      expect(find.textContaining('4 unanswered questions'), findsOneWidget);
      await tester.tap(find.text('Submit quiz'));
      await tester.pumpAndSettle();
      expect(find.text('YOUR RESULTS'), findsOneWidget);
      expect(find.text('1 / 5'), findsOneWidget);
      await tester.ensureVisible(find.text('Your answer: A. 11x − 12'));
      await tester.pumpAndSettle();
      expect(find.text('Your answer: A. 11x − 12'), findsOneWidget);
      expect(find.text('Correct answer: A. 11x − 12'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('expiry automatically shows results and ignores further taps', (
    tester,
  ) async {
    final client = MockClient((request) async => http.Response('{}', 500));
    addTearDown(client.close);
    await tester.pumpWidget(
      WaecApp(
        home: QuizScreen(
          store: store,
          initialAttempt: attempt,
          syncService: SyncService(
            store,
            client,
            Uri.parse('http://mock/answers'),
          ),
          background: BackgroundSync(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    now = now.add(const Duration(minutes: 11));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('YOUR RESULTS'), findsOneWidget);
    expect(find.text('0 / 5'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('math-01-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('math-01-0')));
    await tester.pumpAndSettle();
    expect((await store.readAttempt()).answers, isEmpty);
    expect((await store.readAttempt()).submitted, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
