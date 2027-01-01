import 'dart:async';
import 'package:flutter/semantics.dart';
import '../l10n/l10n.dart';
import '../models/gopher_item.dart';
import 'app_state.dart';

/// What a screen reader is told, and nothing else: with no screen reader
/// running nobody hears it and nothing is shown.
///
/// One way only. Flutter 3.32 on Linux passes neither an announcement nor a
/// live region to the desktop, so the app's own Linux runner does it
/// (linux/runner/my_application.cc). A live region as well would be read a
/// second time once a newer Flutter passes both.
class Speech {
  /// Replaced in tests, which have no screen reader to listen.
  static Future<void> Function(String message, bool assertive) deliver =
      _toScreenReader;

  static Future<void> _toScreenReader(String message, bool assertive) =>
      SemanticsService.announce(
        message,
        TextDirection.ltr,
        assertiveness: assertive
            ? Assertiveness.assertive
            : Assertiveness.polite,
      );

  static void say(String message, {bool assertive = false}) {
    final words = message.trim();
    if (words.isEmpty) return;
    // Nobody listening is not a failure of the page.
    unawaited(deliver(words, assertive).catchError((Object _) {}));
  }
}

/// The answer to the last question of a chat page, as words to read out, or
/// null when the page does not say where it begins.
///
/// The AI-2 server sends the conversation so far and the question, then its
/// status lines, then the answer. What follows the last status line is the
/// answer: nothing is guessed from a phrase or from punctuation. The box for
/// the next question and the page's menus are controls, not part of it.
String? newAnswer(List<GopherItem> menu) {
  final status = menu.lastIndexWhere((item) => item.isChatStatus);
  if (status < 0) return null;
  final paragraphs = <String>[];
  final lines = <String>[];
  void close() {
    if (lines.isNotEmpty) paragraphs.add(lines.join(' '));
    lines.clear();
  }

  for (final item in menu.skip(status + 1)) {
    if (item.type == GopherItemType.search ||
        item.type == GopherItemType.directory) {
      continue;
    }
    final text = item.displayText.trim();
    if (text.isEmpty) {
      close();
    } else {
      lines.add(text);
    }
  }
  close();
  return paragraphs.isEmpty ? null : paragraphs.join('\n');
}

/// Why the server gave no answer, in its own words, or null when it did not
/// refuse. It says so with an error line, and with nothing else to go by:
/// when the model is still busy with another question the page is that line
/// alone, without the status lines an answer follows.
String? refusal(List<GopherItem> menu) {
  final status = menu.lastIndexWhere((item) => item.isChatStatus);
  final reasons = [
    for (final item in menu.skip(status + 1))
      if (item.type == GopherItemType.error &&
          item.displayText.trim().isNotEmpty)
        item.displayText.trim(),
  ];
  return reasons.isEmpty ? null : reasons.join('\n');
}

/// Tells a screen reader what happened to a question: that the computer is
/// still working on it, the answer when it is complete, or why there is none.
/// Each once, and by the request, never by comparing texts: the same question
/// asked twice is answered aloud twice.
class ChatSpeech {
  /// A quick answer is not preceded by "please wait".
  final Duration patience;

  final AppState _state;
  int? _asking;
  Timer? _waiting;
  String? _saidError;

  ChatSpeech(
    this._state, {
    this.patience = const Duration(milliseconds: 1500),
  }) {
    _state.addListener(_changed);
  }

  void dispose() {
    _state.removeListener(_changed);
    _waiting?.cancel();
  }

  void _changed() {
    final id = _state.pageId;
    if (_state.isLoading) {
      if (_state.isChat && _state.isAskingAnew) {
        if (_asking != id) {
          _asking = id;
          _waiting?.cancel();
          _waiting = Timer(patience, () {
            if (_asking == id && _state.pageId == id && _state.isLoading) {
              Speech.say(t.workingOnThisComputer);
            }
          });
        }
      } else {
        // Another page is on its way: the question is no longer waited for.
        _forget();
      }
      return;
    }
    final asked = _asking;
    _forget();
    final error = _state.error;
    if (error != null) {
      final key = '$id $error';
      if (_saidError != key) {
        _saidError = key;
        Speech.say(error, assertive: true);
      }
      return;
    }
    _saidError = null;
    // Cancelled, or another page took its place: nothing to read out.
    if (asked == null || asked != id) return;
    final refused = refusal(_state.chatItems);
    if (refused != null) {
      Speech.say(refused, assertive: true);
      return;
    }
    Speech.say(newAnswer(_state.chatItems) ?? t.conversationUpdated);
  }

  void _forget() {
    _asking = null;
    _waiting?.cancel();
    _waiting = null;
  }
}
