import 'dart:convert';

class Question {
  const Question({
    required this.id,
    required this.text,
    required this.options,
    required this.correctIndex,
    required this.explanation,
  });
  final String id;
  final String text;
  final List<String> options;
  final int correctIndex;
  final String explanation;

  factory Question.fromJson(Map<String, dynamic> json) {
    final options = List<String>.from(json['options'] as List);
    final correct = json['correctIndex'] as int;
    if (options.length != 4 || correct < 0 || correct >= options.length) {
      throw const FormatException(
        'Each question needs four options and a valid answer.',
      );
    }
    return Question(
      id: json['id'] as String,
      text: json['text'] as String,
      options: List.unmodifiable(options),
      correctIndex: correct,
      explanation: json['explanation'] as String,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'options': options,
    'correctIndex': correctIndex,
    'explanation': explanation,
  };
}

List<Question> parseQuestions(String source) {
  final questions = (jsonDecode(source) as List)
      .map((q) => Question.fromJson(Map<String, dynamic>.from(q as Map)))
      .toList();
  if (questions.length != 5 || questions.map((q) => q.id).toSet().length != 5) {
    throw const FormatException('Expected five questions with unique IDs.');
  }
  return List.unmodifiable(questions);
}
