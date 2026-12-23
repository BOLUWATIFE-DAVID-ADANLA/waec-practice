import 'dart:async';

import 'package:flutter/material.dart';

import '../data/quiz_store.dart';
import '../theme.dart';
import '../models/question.dart';
import '../services/background_sync.dart';
import '../services/sync_service.dart';

class QuizScreen extends StatefulWidget {
  const QuizScreen({
    super.key,
    required this.store,
    required this.initialAttempt,
    required this.syncService,
    required this.background,
  });
  final QuizStore store;
  final Attempt initialAttempt;
  final SyncService syncService;
  final BackgroundSync background;

  @override
  State<QuizScreen> createState() => _QuizScreenState();
}

class _QuizScreenState extends State<QuizScreen> with WidgetsBindingObserver {
  late Attempt _attempt;
  Timer? _timer;
  final _scroll = ScrollController();
  bool _saving = false;
  bool _finishing = false;
  bool _syncing = false;
  int _pending = 0;
  String? _error;
  DateTime get _now => widget.store.now();
  bool get _finished => _attempt.isFinished(_now);

  @override
  void initState() {
    super.initState();
    _attempt = widget.initialAttempt;
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (_finished && !_attempt.submitted && !_finishing && !_saving) {
        unawaited(_finish());
      }
      if (_now.second % 3 == 0) unawaited(_sync());
    });
    unawaited(_sync());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      setState(() {});
      if (_finished && !_attempt.submitted) unawaited(_finish());
      unawaited(_sync());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scroll.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _sync() async {
    if (_syncing) return;
    _syncing = true;
    try {
      final before = await widget.store.pendingCount();
      if (mounted) setState(() => _pending = before);
      await widget.syncService.sync();
      final after = await widget.store.pendingCount();
      if (mounted) setState(() => _pending = after);
    } catch (_) {
      // The durable queue remains intact; later passes retry it.
    } finally {
      _syncing = false;
    }
  }

  Future<void> _choose(Question q, int index) async {
    if (_saving || _finishing || _finished) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.store.saveAnswer(_attempt.id, q.id, index);
      final attempt = await widget.store.readAttempt();
      final pending = await widget.store.pendingCount();
      if (!mounted) return;
      setState(() {
        _attempt = attempt;
        _pending = pending;
      });
      unawaited(widget.background.enqueue());
      unawaited(_sync());
    } on QuizClosed {
      if (mounted) setState(() {});
      await _finish();
    } catch (_) {
      if (mounted)
        setState(
          () => _error =
              'Couldn’t confirm the save. Please tap your answer again.',
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _finish() async {
    if (_finishing) return;
    setState(() => _finishing = true);
    try {
      await widget.store.finish(_attempt.id);
      final attempt = await widget.store.readAttempt();
      if (mounted) {
        setState(() {
          _attempt = attempt;
          _error = null;
        });
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
      unawaited(widget.background.enqueue());
      unawaited(_sync());
    } catch (_) {
      if (mounted)
        setState(
          () => _error = 'Couldn’t save submission. Your saved answers are safe; please retry.',
        );
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
  }

  Future<void> _confirmSubmit() async {
    final unanswered = _attempt.questions.length - _attempt.answers.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Ready to submit?'),
        content: Text(
          unanswered == 0
              ? 'Your answers will be locked and your results shown.'
              : '$unanswered unanswered ${unanswered == 1 ? 'question' : 'questions'} will score zero. Submit anyway?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep practising'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Submit quiz'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _finish();
  }

  @override
  Widget build(BuildContext context) {
    final finished = _finished;
    final answered = _attempt.answers.length;
    final seconds = (_attempt.remaining(_now).inMilliseconds / 1000).ceil();
    final time =
        '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            Icon(Icons.school_rounded, size: 24),
            SizedBox(width: 10),
            Text(
              'practice',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                letterSpacing: -0.6,
              ),
            ),
            SizedBox(width: 8),
            Text('WAEC', style: TextStyle(fontSize: 11, letterSpacing: 1.5)),
          ],
        ),
        actions: [
          if (!finished)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Semantics(
                label: '$time remaining',
                child: Chip(
                  backgroundColor: seconds <= 60
                      ? const Color(0xFFFFE7E0)
                      : const Color(0xFFE6EBCF),
                  avatar: const Icon(Icons.timer_outlined, size: 18),
                  label: Text(
                    time,
                    style: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  side: BorderSide.none,
                ),
              ),
            ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
            children: [
              Text(
                finished ? 'YOUR RESULTS' : 'MATHEMATICS • OBJECTIVE',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.6,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                finished
                    ? 'Every question is progress.'
                    : 'A little practice.\nA stronger you.',
                style: Theme.of(context).textTheme.headlineLarge,
              ),
              const SizedBox(height: 12),
              Text(
                finished ? 'Review your answers and learn from each solution.' : '5 questions · 10 minutes\nChoose one answer for each question. You can change it before submitting.',
              ),
              const SizedBox(height: 20),
              if (finished) _resultSummary(context),
              _syncNotice(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Material(
                    color: const Color(0xFFFFE7E0),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        _error!,
                        style: const TextStyle(color: Color(0xFF8C2A17)),
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 24),
              ..._attempt.questions.indexed.map(
                (entry) => _questionCard(context, entry.$2, entry.$1, finished),
              ),
              if (finished)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    'Original WAEC-style practice questions. Not an official WAEC examination.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: finished
          ? null
          : SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  border: Border(top: BorderSide(color: Color(0xFFE4E7DF))),
                ),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '$answered of 5 answered',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              _saving
                                  ? 'Saving to phone…'
                                  : 'Saved on this phone',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          value: answered / 5,
                          minHeight: 4,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _saving || _finishing
                              ? null
                              : _confirmSubmit,
                          child: Text(
                            _finishing ? 'Submitting…' : 'Submit & see results',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _syncNotice() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFFEAF0E8),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          _pending == 0
              ? Icons.cloud_done_outlined
              : Icons.cloud_upload_outlined,
          size: 21,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _pending == 0
                    ? (_attempt.answers.isEmpty
                          ? 'Ready for offline practice'
                          : 'All answers synced')
                    : 'Saved on phone · $_pending pending ${_pending == 1 ? 'upload' : 'uploads'}',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 2),
              const Text(
                'Uploads retry automatically when the server is reachable.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _resultSummary(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 16),
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: ink,
      borderRadius: BorderRadius.circular(22),
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'YOUR SCORE',
                style: TextStyle(
                  color: Color(0xFFCEDDBD),
                  fontSize: 11,
                  letterSpacing: 1.5,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '${_attempt.score} / 5',
                style: const TextStyle(
                  fontSize: 42,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              Text(
                '${_attempt.answers.length} answered · ${5 - _attempt.answers.length} unanswered',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ],
          ),
        ),
        Text(
          '${_attempt.score * 20}%',
          style: const TextStyle(
            color: Color(0xFFD9EDAC),
            fontWeight: FontWeight.w700,
            fontSize: 28,
          ),
        ),
      ],
    ),
  );

  Widget _questionCard(
    BuildContext context,
    Question q,
    int index,
    bool finished,
  ) {
    final selected = _attempt.answers[q.id];
    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE3E6DE)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'QUESTION ${(index + 1).toString().padLeft(2, '0')}',
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.4,
                ),
              ),
              const Spacer(),
              if (selected != null)
                Icon(
                  finished && selected != q.correctIndex
                      ? Icons.cancel_outlined
                      : Icons.check_circle_rounded,
                  size: 18,
                  color: finished && selected != q.correctIndex
                      ? const Color(0xFFB24A32)
                      : ink,
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(q.text, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 18),
          ...q.options.indexed.map((option) {
            final chosen = selected == option.$1;
            final correct = finished && q.correctIndex == option.$1;
            final wrong = finished && chosen && !correct;
            final color = wrong ? const Color(0xFFB24A32) : ink;
            final highlight = chosen || correct;
            return Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: Semantics(
                label: '${String.fromCharCode(65 + option.$1)}. ${option.$2}',
                checked: chosen,
                inMutuallyExclusiveGroup: true,
                enabled: !finished && !_saving && !_finishing,
                child: Material(
                  color: wrong
                      ? const Color(0xFFFFF0EB)
                      : highlight
                      ? const Color(0xFFEDF3E7)
                      : Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: highlight ? color : const Color(0xFFE1E5DD),
                      width: highlight ? 1.5 : 1,
                    ),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    key: ValueKey('${q.id}-${option.$1}'),
                    onTap: finished || _saving || _finishing
                        ? null
                        : () => _choose(q, option.$1),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: chosen ? color : const Color(0xFFF4F5F0),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              String.fromCharCode(65 + option.$1),
                              style: TextStyle(
                                color: chosen ? Colors.white : ink,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              option.$2,
                              style: TextStyle(
                                color: color,
                                fontWeight: highlight
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                          if (correct)
                            const Icon(
                              Icons.check_rounded,
                              color: ink,
                              size: 20,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
          if (finished) ...[
            const SizedBox(height: 8),
            Text(
              selected == null
                  ? 'Your answer: Unanswered'
                  : 'Your answer: ${String.fromCharCode(65 + selected)}. ${q.options[selected]}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            Text(
              'Correct answer: ${String.fromCharCode(65 + q.correctIndex)}. ${q.options[q.correctIndex]}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Text(q.explanation, style: const TextStyle(fontSize: 13)),
          ],
        ],
      ),
    );
  }
}
