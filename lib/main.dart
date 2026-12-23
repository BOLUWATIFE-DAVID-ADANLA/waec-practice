import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'data/quiz_store.dart';
import 'models/question.dart';
import 'screens/quiz_screen.dart';
import 'services/background_sync.dart';
import 'services/sync_service.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const WaecApp());
}

class WaecApp extends StatelessWidget {
  const WaecApp({super.key, this.home});
  final Widget? home;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'WAEC Practice',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: paper,
      colorScheme: ColorScheme.fromSeed(
        seedColor: ink,
        primary: ink,
        surface: paper,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: paper,
        foregroundColor: ink,
      ),
      textTheme: const TextTheme(
        headlineLarge: TextStyle(
          fontSize: 32,
          fontWeight: FontWeight.w800,
          color: ink,
        ),
        headlineSmall: TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w700,
          color: ink,
        ),
        titleMedium: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
        bodyMedium: TextStyle(fontSize: 15, height: 1.5, color: ink),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 52),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
    ),
    home: home ?? const BootstrapScreen(),
  );
}

class BootstrapScreen extends StatefulWidget {
  const BootstrapScreen({super.key});
  @override
  State<BootstrapScreen> createState() => _BootstrapScreenState();
}

class _BootstrapScreenState extends State<BootstrapScreen> {
  late Future<Widget> _ready;
  final _client = http.Client();
  QuizStore? _store;

  @override
  void initState() {
    super.initState();
    _ready = _load();
  }

  Future<Widget> _load() async {
    final questions = parseQuestions(
      await rootBundle.loadString('assets/questions.json'),
    );
    final store = _store ??= await QuizStore.open();
    final attempt = await store.loadOrCreate(questions);
    final background = BackgroundSync();
    // Native scheduler availability must not delay starting an offline quiz.
    unawaited(background.initialize());
    return QuizScreen(
      store: store,
      initialAttempt: attempt,
      syncService: SyncService(store, _client, answerEndpoint),
      background: background,
    );
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Widget>(
    future: _ready,
    builder: (context, snapshot) {
      if (snapshot.hasData) return snapshot.data!;
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: snapshot.hasError
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.storage_rounded, size: 44, color: ink),
                      const SizedBox(height: 16),
                      const Text(
                        'We couldn’t open your quiz.',
                        style: TextStyle(fontSize: 22),
                      ),
                      const Text(
                        'Check that your phone has free storage, then try again.',
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () => setState(() => _ready = _load()),
                        child: const Text('Try again'),
                      ),
                    ],
                  )
                : const CircularProgressIndicator(),
          ),
        ),
      );
    },
  );
}
