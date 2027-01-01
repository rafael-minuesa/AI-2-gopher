import '../models/gopher_item.dart';

/// One paragraph of the conversation, as it is read out in review: a
/// question, or a paragraph of an answer.
class ReviewPart {
  final String text;

  /// Shown as a question: the server puts "> " before each of its lines, and
  /// the page shows those lines in bold. Nothing else is taken from it.
  final bool isQuestion;

  /// Its first and last line among the lines the chat page shows.
  final int first;
  final int last;

  const ReviewPart(this.text, this.isQuestion, this.first, this.last);
}

/// The conversation on a chat page, paragraph by paragraph, for someone who
/// goes through it without seeing it. Made from the page when it is asked
/// for: nothing of the conversation is kept a second time.
class Review {
  final List<ReviewPart> parts;

  /// Where going through it begins: the answer to the last question, where
  /// the page says where that is, or else its last paragraph.
  final int start;

  const Review(this.parts, this.start);

  bool get isEmpty => parts.isEmpty;

  factory Review.of(List<GopherItem> menu) {
    final parts = <ReviewPart>[];
    final words = <String>[];
    var question = false;
    var first = 0;
    var line = 0;
    int? start;
    void close() {
      if (words.isNotEmpty) {
        parts.add(ReviewPart(words.join(' '), question, first, line - 1));
      }
      words.clear();
    }

    for (final item in menu) {
      // The box and the page's menus are controls, and have their buttons.
      if (item.type == GopherItemType.search ||
          item.type == GopherItemType.directory) {
        continue;
      }
      // Not shown on a finished page, so it is not one of its lines.
      if (item.isChatStatus) {
        close();
        start = parts.length;
        continue;
      }
      final text = item.displayText.trim();
      final asks = text.startsWith('> ');
      if (text.isEmpty || (words.isNotEmpty && asks != question)) close();
      if (text.isNotEmpty) {
        if (words.isEmpty) {
          first = line;
          question = asks;
        }
        words.add(asks ? text.substring(2).trim() : text);
      }
      line++;
    }
    close();
    final last = parts.isEmpty ? 0 : parts.length - 1;
    return Review(parts, start == null || start > last ? last : start);
  }
}
