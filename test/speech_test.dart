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

  group('an answer shown again, with no question asked', () {
    const chats = 'gopher://127.0.0.1:7071/1/chats';

    test('is not read out when Back returns to it', () async {
      client.answers['/chat/k'] = _page('one', ['Two plus three is 5.']);
      await state.askChat('one');
      await state.navigate(chats);
      final asked = client.visits.length;
      await state.goBack();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      // It is on screen again, and the model was not asked for it.
      expect(newAnswer(state.chatItems), 'Two plus three is 5.');
      expect(client.visits, hasLength(asked));
      expect(said, [('Two plus three is 5.', false)]);
    });

    test('is not read out when Forward returns to it', () async {
      client.answers['/chat/k'] = _page('one', ['The first answer.']);
      await state.askChat('one');
      await state.navigate(chats);
      await state.navigate(page);
      client.answers['/chat/k'] = _page('two', ['The second answer.']);
      await state.askChat('two');
      await state.goBack();
      await state.goForward();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(newAnswer(state.chatItems), 'The second answer.');
      expect(said, [
        ('The first answer.', false),
        ('The second answer.', false),
      ]);
    });

    test('a new question after it is read out as usual', () async {
      client.answers['/chat/k'] = _page('one', ['The first answer.']);
      await state.askChat('one');
      await state.navigate(chats);
      await state.goBack();
      client.answers['/chat/k'] = _page('two', ['The second answer.']);
      await state.askChat('two');
      expect(said.last, ('The second answer.', false));
      expect(said, hasLength(2));
    });
  });

  group('a question the server refuses', () {
    // The whole reply of the AI-2 server while the model is busy.
    final busy = GopherItem.fromLine(
      '3The AI is still answering another question, try again in a moment'
      '\t\t(NULL)\t0',
    );
    const reason =
        'The AI is still answering another question, try again in a moment';

    test('is said with its reason, once and at once', () async {
      client.answers['/chat/k'] = [busy];
      await state.askChat('one');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(said, [(reason, true)]);
    });

    test('is said again when the next try is refused too', () async {
      client.answers['/chat/k'] = [busy];
      await state.askChat('one');
      await state.askChat('one');
      expect(said, [(reason, true), (reason, true)]);
    });

    test('after the status lines is the reason, not an answer', () async {
      client.answers['/chat/k'] = [
        _info('> one'),
        _status('Processing ...'),
        _status(''),
        busy,
        _box,
      ];
      await state.askChat('one');
      expect(said, [(reason, true)]);
    });

    test('an error line of an earlier exchange is not its reason', () {
      expect(
        refusal([
          busy,
          ..._page('one', ['An answer.']),
        ]),
        isNull,
      );
    });
  });

  group('a saved conversation opened again', () {
    final saved = GopherItem.fromLine(
      '72027-01-01 10:00  two plus three\t/chat/k\t127.0.0.1\t7071',
    );
    // As the server sends it later: no status lines.
    final conversation = [
      _info('> two plus three'),
      _info(''),
      _info('Two plus three is 5.'),
      _info(''),
      _box,
    ];

    test('is named, with the way to hear it, and not read out', () async {
      client.answers['/chat/k'] = conversation;
      await state.navigateToItem(saved);
      expect(said, [
        (
          'Saved conversation: 2027-01-01 10:00  two plus three\n'
              'Review answer reads it one paragraph at a time.',
          false,
        ),
      ]);
    });

    test('opened by its address has no name to say', () async {
      client.answers['/chat/k'] = conversation;
      await state.navigate('gopher://127.0.0.1:7071/7/chat/k');
      expect(said, [
        (
          'Saved conversation. Review answer reads it one paragraph at a time.',
          false,
        ),
      ]);
    });

    test('a conversation with nothing in it is not announced', () async {
      client.answers['/chat/k'] = [_box];
      await state.navigateToItem(saved);
      expect(said, isEmpty);
    });

    test('that fails to open says why, and nothing else', () async {
      client.failure = '/chat/k';
      await state.navigateToItem(saved);
      expect(said, [('Fixture failure', true)]);
    });

    test('a question asked in it is answered aloud as usual', () async {
      client.answers['/chat/k'] = conversation;
      await state.navigateToItem(saved);
      client.answers['/chat/k'] = _page('one', ['The answer.']);
      await state.askChat('one');
      expect(said.last, ('The answer.', false));
      expect(said, hasLength(2));
    });

    test('another menu of the chat is not a conversation', () async {
      await state.navigate('gopher://127.0.0.1:7071/1/chats');
      expect(said, isEmpty);
    });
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

  // Wire responses from AI-2 0.43.1 Chat.page() and error().
  test('AI-2 fresh chat stays silent', () async {
    client.answers['/chat'] = client.parseMenu(
      "iType your question. Nothing you write leaves this computer.\t\t(NULL)\t0\r\n"
      "i\t\t(NULL)\t0\r\n"
      "7Chat with the AI\t/chat\t127.0.0.1\t7071\r\n"
      "1Search Knowledge Packs\t/knowledge\t127.0.0.1\t7071\r\n"
      "1Ask this collection\t/collections\t127.0.0.1\t7071\r\n"
      ".\r\n",
    );
    await state.navigate(page);
    expect(said, isEmpty);
  });
  test('AI-2 stale chat link does not announce a saved conversation', () async {
    client.answers['/chat/k'] = client.parseMenu(
      "iType your question. Nothing you write leaves this computer.\t\t(NULL)\t0\r\n"
      "i\t\t(NULL)\t0\r\n"
      "7Chat with the AI\t/chat\t127.0.0.1\t7071\r\n"
      "1Search Knowledge Packs\t/knowledge\t127.0.0.1\t7071\r\n"
      "1Ask this collection\t/collections\t127.0.0.1\t7071\r\n"
      ".\r\n",
    );
    await state.navigate(
      'gopher://127.0.0.1:7071/7/chat/k',
      title: 'Deleted conversation',
    );
    expect(said, isEmpty);
  });
  test('Gopher error opening saved conversation', () async {
    client.answers['/chat/k'] = client.parseMenu(
      "3Chat is not available on this server\t\t(NULL)\t0\r\n"
      ".\r\n",
    );
    await state.navigate(
      'gopher://127.0.0.1:7071/7/chat/k',
      title: 'Saved one',
    );
    expect(said, [('Chat is not available on this server', true)]);
  });
  test('AI-2 saved chat says title only once and sends no question', () async {
    client.answers['/chat/k'] = client.parseMenu(
      "i> Original question\t\t(NULL)\t0\r\n"
      "i\t\t(NULL)\t0\r\n"
      "iPrivate response.\t\t(NULL)\t0\r\n"
      "i\t\t(NULL)\t0\r\n"
      "7Ask the next question\t/chat/k\t127.0.0.1\t7071\r\n"
      "7Start a new conversation\t/chat\t127.0.0.1\t7071\r\n"
      "1Search Knowledge Packs\t/knowledge\t127.0.0.1\t7071\r\n"
      "1Ask this collection\t/collections\t127.0.0.1\t7071\r\n"
      ".\r\n",
    );
    final visits = client.visits.length;
    await state.navigate(
      'gopher://127.0.0.1:7071/7/chat/k',
      title: 'Saved one',
    );
    expect(said, hasLength(1));
    expect(said.single.$1, contains('Saved one'));
    expect(said.single.$1, isNot(contains('Private response.')));
    expect(client.visits.length, visits + 1);
    expect(client.visits.last.query, isNull);
  });
}
