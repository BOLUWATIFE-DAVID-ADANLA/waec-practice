import 'dart:convert';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../models/question.dart';

typedef Clock = DateTime Function();

class Attempt {
  Attempt({
    required this.id,
    required this.deadline,
    required this.questions,
    required this.answers,
    required this.submitted,
  });
  final String id;
  final DateTime deadline;
  final List<Question> questions;
  final Map<String, int> answers;
  final bool submitted;

  Duration remaining(DateTime now) => Duration(
    milliseconds: math.max(0, deadline.difference(now).inMilliseconds),
  );
  bool isFinished(DateTime now) => submitted || !now.isBefore(deadline);
  int get score =>
      questions.where((q) => answers[q.id] == q.correctIndex).length;
}

class QuizClosed implements Exception {}

class QuizStore {
  QuizStore(this.db, {Clock? clock}) : now = clock ?? DateTime.now;
  final Database db;
  final Clock now;

  static Future<QuizStore> open() async {
    final db = await openDatabase(
      p.join(await getDatabasesPath(), 'waec.db'),
      version: 1,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
        await db.execute('PRAGMA busy_timeout = 5000');
      },
      onCreate: createSchema,
    );
    return QuizStore(db);
  }

  static Future<void> createSchema(Database db, int version) async {
    await db.execute('''CREATE TABLE attempts (
      id TEXT PRIMARY KEY, deadline_ms INTEGER NOT NULL,
      questions_json TEXT NOT NULL, submitted INTEGER NOT NULL DEFAULT 0)''');
    await db.execute('''CREATE TABLE answers (
      attempt_id TEXT NOT NULL REFERENCES attempts(id), question_id TEXT NOT NULL,
      selected INTEGER NOT NULL, revision INTEGER NOT NULL,
      PRIMARY KEY(attempt_id, question_id))''');
    await db.execute(
      '''CREATE TABLE outbox (
      event_id TEXT PRIMARY KEY, attempt_id TEXT NOT NULL REFERENCES attempts(id),
      question_id TEXT NOT NULL, selected INTEGER NOT NULL, revision INTEGER NOT NULL,
      failures INTEGER NOT NULL DEFAULT 0, next_attempt_ms INTEGER NOT NULL DEFAULT 0)''',
    );
  }

  Future<Attempt> loadOrCreate(List<Question> questions) async {
    await db.transaction((tx) async {
      if ((await tx.query('attempts', limit: 1)).isEmpty) {
        await tx.insert('attempts', {
          'id': const Uuid().v4(),
          'deadline_ms': now()
              .add(const Duration(minutes: 10))
              .millisecondsSinceEpoch,
          'questions_json': jsonEncode(
            questions.map((q) => q.toJson()).toList(),
          ),
        });
      }
    });
    return readAttempt();
  }

  Future<Attempt> readAttempt() => db.transaction((tx) async {
    final row = (await tx.query('attempts', limit: 1)).single;
    final rows = await tx.query(
      'answers',
      where: 'attempt_id = ?',
      whereArgs: [row['id']],
    );
    return Attempt(
      id: row['id'] as String,
      deadline: DateTime.fromMillisecondsSinceEpoch(row['deadline_ms'] as int),
      questions: parseQuestions(row['questions_json'] as String),
      answers: {
        for (final a in rows) a['question_id'] as String: a['selected'] as int,
      },
      submitted: row['submitted'] == 1,
    );
  });

  // Persist the answer AND its upload in a single transaction, before updating UI.
  Future<void> saveAnswer(
    String attemptId,
    String questionId,
    int selected,
  ) async {
    await db.transaction((tx) async {
      final attempt = (await tx.query(
        'attempts',
        where: 'id = ?',
        whereArgs: [attemptId],
      )).single;
      if (attempt['submitted'] == 1 ||
          now().millisecondsSinceEpoch >= (attempt['deadline_ms'] as int)) {
        throw QuizClosed();
      }
      final question = parseQuestions(attempt['questions_json'] as String)
          .firstWhere((q) => q.id == questionId);
      if (selected < 0 || selected >= question.options.length) {
        throw ArgumentError.value(selected, 'selected');
      }
      final old = await tx.query(
        'answers',
        where: 'attempt_id = ? AND question_id = ?',
        whereArgs: [attemptId, questionId],
      );
      if (old.isNotEmpty && old.single['selected'] == selected) return;
      final revision = old.isEmpty ? 1 : (old.single['revision'] as int) + 1;
      final answer = {
        'attempt_id': attemptId,
        'question_id': questionId,
        'selected': selected,
        'revision': revision,
      };
      await tx.insert(
        'answers',
        answer,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      // Deterministic per revision, unchanged across every network retry.
      await tx.insert('outbox', {
        ...answer,
        'event_id': '$attemptId:$questionId:$revision',
      });
    });
  }

  Future<void> finish(String attemptId) async {
    await db.update(
      'attempts',
      {'submitted': 1},
      where: 'id = ?',
      whereArgs: [attemptId],
    );
  }

  Future<int> pendingCount() async =>
      Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM outbox')) ??
      0;

  Future<Map<String, Object?>?> nextUpload() async {
    final rows = await db.query(
      'outbox',
      where: 'next_attempt_ms <= ?',
      whereArgs: [now().millisecondsSinceEpoch],
      orderBy: 'revision, event_id',
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single;
  }

  Future<void> acknowledge(String eventId) async {
    await db.delete('outbox', where: 'event_id = ?', whereArgs: [eventId]);
  }

  Future<void> retryLater(Map<String, Object?> event) async {
    final failures = (event['failures'] as int) + 1;
    final seconds = math.min(120, 1 << math.min(failures, 7));
    await db.update(
      'outbox',
      {
        'failures': failures,
        'next_attempt_ms': now()
            .add(Duration(seconds: seconds))
            .millisecondsSinceEpoch,
      },
      where: 'event_id = ?',
      whereArgs: [event['event_id']],
    );
  }
}
