import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_2_gopher/models/gopher_item.dart';
import 'package:ai_2_gopher/services/app_state.dart';
import 'package:ai_2_gopher/services/speech.dart';
import 'app_state_test.dart' show FixtureClient;

GopherItem _info(String text) => GopherItem.fromLine('i$text\t\t(NULL)\t0');
GopherItem _status(String text) =>
    GopherItem.fromLine('i$text\t/chat-status\t(NULL)\t0');
final _box = GopherItem.fromLine(
  '7Ask the next question\t/chat/k\t127.0.0.1\t7071',
);
final _earlier = GopherItem.fromLine(
  '1Earlier conversations\t/chats\t127.0.0.1\t7071',
);

/// A chat page as the AI-2 server sends it: what was said before, the
/// question, the status lines, the answer, the controls.
List<GopherItem> _page(String question, List<String> answer) => [
  _info('> an earlier question'),
  _info('An earlier answer.'),
  _info(''),
  _info('> $question'),
  _status('Processing ...'),
  _status(''),
  for (final line in answer) _info(line),
  _info(''),
  _box,
  _earlier,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const page = 'gopher://127.0.0.1:7071/7/chat';
  late FixtureClient client;
  late AppState state;
  late ChatSpeech speech;
  late List<(String, bool)> said;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    said = [];
    Speech.deliver = (message, assertive) async {
      said.add((message, assertive));
    };
    client = FixtureClient();
    client.answers['/chat'] = [_box];
    state = AppState(client: client);
    await state.init();
    speech = ChatSpeech(state, patience: const Duration(milliseconds: 20));
    await state.navigate(page);
  });
  tearDown(() {
    speech.dispose();
    state.dispose();
  });

  group('the answer of a chat page', () {
    test('is what follows the last status line, without the controls', () {
      expect(
        newAnswer(_page('two plus three', ['Two plus three', 'is 5.'])),
        'Two plus three is 5.',
      );
    });

    test('keeps its paragraphs, a warning before the advice', () {
      expect(
        newAnswer(
          _page('q', ['Not from a Knowledge Pack.', '', 'Boil it', 'first.']),
        ),
        'Not from a Knowledge Pack.\nBoil it first.',
      );
    });

    test('is not guessed on a page without a status line', () {
      expect(newAnswer([_info('> q'), _info('An answer.'), _box]), isNull);
    });

    test('is none when nothing follows the status lines', () {
      expect(
        newAnswer([_info('> q'), _status('Processing ...'), _box]),
        isNull,
      );
    });
  });

  test('opening the chat says nothing', () {
    expect(said, isEmpty);
  });

  test('a quick answer is read once, with no "please wait"', () async {
    client.answers['/chat/k'] = _page('one', ['Two plus three is 5.']);
    await state.askChat('one');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(said, [('Two plus three is 5.', false)]);
  });

  test('the same question asked twice is answered aloud twice', () async {
    client.answers['/chat/k'] = _page('one', ['Two plus three is 5.']);
    await state.askChat('one');
    await state.askChat('one');
    expect(said, [
      ('Two plus three is 5.', false),
      ('Two plus three is 5.', false),
    ]);
  });

  test('a slow answer is announced as being worked on, once', () async {
    final answer = Completer<List<GopherItem>>();
    client.delayed['/chat/k'] = answer;
    final asked = state.askChat('one');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(said, hasLength(1));
    expect(said.single.$2, isFalse);
    // The words as they arrive are shown, not read out one by one.
    client.partial!([_info('> one'), _status('Processing ...'), _info('Two')]);
    client.partial!(_page('one', ['Two plus']));
    expect(said, hasLength(1));
    answer.complete(_page('one', ['Two plus three is 5.']));
    await asked;
    expect(said.last, ('Two plus three is 5.', false));
    expect(said, hasLength(2));
  });

  test('a failure is said once, with its reason', () async {
    client.failure = '/chat/k';
    await state.askChat('one');
    expect(said, [('Fixture failure', true)]);
    state.clearError();
    expect(said, hasLength(1));
  });

  test('a retry that fails again is said again', () async {
    client.failure = '/chat/k';
    await state.askChat('one');
    await state.retry();
    expect(said, [('Fixture failure', true), ('Fixture failure', true)]);
  });

  test('a cancelled question is never read out', () async {
    final answer = Completer<List<GopherItem>>();
    client.delayed['/chat/k'] = answer;
    final asked = state.askChat('one');
    state.cancelLoading();
    answer.complete(_page('one', ['Too late.']));
    await asked;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(said, isEmpty);
  });

  test('a question replaced by another is not read out', () async {
    final first = Completer<List<GopherItem>>();
    client.delayed['/chat/k'] = first;
    final one = state.askChat('one');
    client.delayed.remove('/chat/k');
    client.answers['/chat/k'] = _page('two', ['The second answer.']);
    await state.askChat('two');
    first.complete(_page('one', ['The first answer.']));
    await one;
    expect(said, [('The second answer.', false)]);
  });

  test('an answer with no boundary says only that the page changed', () async {
    client.answers['/chat/k'] = [_info('> one'), _info('An answer.'), _box];
    await state.askChat('one');
    expect(said, hasLength(1));
    expect(said.single.$1, isNot(contains('An answer.')));
  });

  test('a page that fails to load outside the chat is said too', () async {
    client.failure = 'A';
    await state.navigate('gopher://example.org/1A');
    expect(said, [('Fixture failure', true)]);
  });

  test('nothing is said after it is disposed', () async {
    speech.dispose();
    client.answers['/chat/k'] = _page('one', ['Unheard.']);
    await state.askChat('one');
    expect(said, isEmpty);
  });
}
