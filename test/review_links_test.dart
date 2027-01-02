import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_2_gopher/models/gopher_item.dart';
import 'package:ai_2_gopher/screens/home_screen.dart';
import 'package:ai_2_gopher/services/app_state.dart';
import 'package:ai_2_gopher/services/gopher_client.dart';
import 'package:ai_2_gopher/services/review.dart';
import 'package:ai_2_gopher/services/speech.dart';
import 'app_state_test.dart' show FixtureClient;
import 'widgets_test.dart' show ChatClient;

GopherItem _info(String text) => GopherItem.fromLine('i$text\t\t(NULL)\t0');
GopherItem _status(String text) =>
    GopherItem.fromLine('i$text\t/chat-status\t(NULL)\t0');
GopherItem _menu(String text, String selector) =>
    GopherItem.fromLine('1$text\t$selector\t127.0.0.1\t7071');
final _box = GopherItem.fromLine(
  '7Ask the next question\t/chat/k\t127.0.0.1\t7071',
);
final _fresh = GopherItem.fromLine(
  '7Start a new conversation\t/chat\t127.0.0.1\t7071',
);

/// A saved conversation as AI-2 0.43.1 sends it after an answer taken from
/// a Knowledge Pack: Chat._shown(), then Chat._items().
final _fromPack = [
  _info('> how do I stop bleeding'),
  _info(''),
  _info('Press firmly on the wound [1].'),
  _info(''),
  _box,
  _fresh,
  _menu('Read the complete topic [1]', '/topic/first-aid/bleeding'),
  _menu('Search Knowledge Packs', '/knowledge'),
  _menu('Ask this collection', '/collections'),
  _menu('Earlier conversations', '/chats'),
  _menu('Delete this conversation', '/chats/forget/k'),
];

void main() {
  const page = 'gopher://127.0.0.1:7071/7/chat/k';
  late List<(String, bool)> said;
  final deliver = Speech.deliver;

  setUp(() {
    said = [];
    Speech.deliver = (message, assertive) async {
      said.add((message, assertive));
    };
  });
  tearDown(() => Speech.deliver = deliver);

  test('the links of the answer follow the conversation, the menus do not', () {
    final review = Review.of(_fromPack);
    expect(
      [for (final part in review.parts) (part.text, part.isLink)],
      [
        ('how do I stop bleeding', false),
        ('Press firmly on the wound [1].', false),
        ('Read the complete topic [1]', true),
      ],
    );
    // It still begins at the answer, not at its link.
    expect(review.start, 1);
  });

  test('a choice of topics and the way to the model are links of it', () {
    final review = Review.of([
      _info('> bleeding'),
      _info(''),
      _info('Which of these do you mean?'),
      _info(''),
      _box,
      _menu('[1] Severe bleeding', '/topic/first-aid/severe'),
      _menu('None of these topics, ask the AI model', '/chat/k/anyway/ab12'),
      _menu('Search Knowledge Packs', '/knowledge'),
    ]);
    expect(
      [
        for (final part in review.parts)
          if (part.isLink) part.text,
      ],
      ['[1] Severe bleeding', 'None of these topics, ask the AI model'],
    );
  });

  test('a link to another computer is not one of the answer', () {
    final review = Review.of([
      _info('An answer.'),
      GopherItem.fromLine('1Elsewhere\t/topic/x\texample.org\t70'),
    ]);
    expect(review.parts.where((part) => part.isLink), isEmpty);
  });

  group('on the chat page', () {
    Future<(ChatClient, AppState)> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final client = ChatClient([..._fromPack]);
      final state = AppState(client: client);
      addTearDown(state.dispose);
      await state.init();
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await state.navigate(page);
      await tester.pumpAndSettle();
      said.clear();
      return (client, state);
    }

    Future<void> settled(WidgetTester tester) async {
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 700));
    }

    test('a Knowledge Pack offer belongs to the answer', () {
      final offer = _menu('Ask "First Aid" this question', '/asked/k');
      final parts = Review.of([_info('An offer.'), _box, offer]).parts;
      expect(parts.last.link, same(offer));
    });

    testWidgets('Back follows the same link after the saved chat changes', (
      tester,
    ) async {
      final (client, state) = await open(tester);
      await tester.tap(find.text('Review answer'));
      await settled(tester);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open link'));
      await tester.pumpAndSettle();
      final changed = _info('An additional paragraph.');
      client.first.insert(4, changed);

      said.clear();
      await state.goBack();
      await settled(tester);
      expect(said.single.$1, contains('Link: Read the complete topic [1]'));
      expect(find.text('Open link'), findsOneWidget);
    });

    testWidgets('a link that is gone on return ends the review', (
      tester,
    ) async {
      final (client, state) = await open(tester);
      await tester.tap(find.text('Review answer'));
      await settled(tester);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open link'));
      await tester.pumpAndSettle();
      client.first.removeWhere((item) => item.selector.startsWith('/topic/'));

      said.clear();
      await state.goBack();
      await settled(tester);
      expect(said, [('The conversation has changed.', false)]);
      expect(find.text('Previous'), findsNothing);
      expect(find.text('Review answer'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byType(TextField).last)
            .focusNode!
            .hasFocus,
        isTrue,
      );
    });

    testWidgets(
      'Dismiss cancels pending speech for a discarded partial answer',
      (tester) async {
        final (client, state) = await open(tester);
        unawaited(state.askChat('one'));
        await tester.pump();
        client.partial!([
          _info('> one'),
          _status('Processing ...'),
          _info('Discarded fragment'),
        ]);
        client.fail(GopherException('Connection lost'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Review answer'));
        await tester.pump();
        said.clear();
        await tester.tap(find.text('Dismiss'));
        await settled(tester);
        expect(
          said.map((s) => s.$1),
          isNot(contains(contains('Discarded fragment'))),
        );
        expect(find.text('Review answer'), findsOneWidget);
      },
    );

    testWidgets(
      'Back after another turn does not read the new answer unasked',
      (tester) async {
        final (client, state) = await open(tester);
        await tester.tap(find.text('Review answer'));
        await settled(tester);
        await tester.tap(find.text('Next'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open link'));
        await tester.pumpAndSettle();
        client.first.removeWhere((item) => item.selector.startsWith('/topic/'));
        client.first.insertAll(4, [
          _info('> Another question'),
          _info(''),
          _info('Unrelated later answer'),
          _info(''),
        ]);
        said.clear();
        await state.goBack();
        await settled(tester);
        expect(
          said.map((s) => s.$1),
          isNot(contains(contains('Unrelated later answer'))),
        );
      },
    );

    testWidgets('Dismiss by keyboard restores focus in review', (tester) async {
      final (client, state) = await open(tester);
      unawaited(state.askChat('one'));
      await tester.pump();
      client.partial!([
        _info('> one'),
        _status('Processing ...'),
        _info('Discarded fragment'),
      ]);
      client.fail(GopherException('Connection lost'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review answer'));
      await tester.pumpAndSettle();
      bool focused() =>
          Focus.of(tester.element(find.text('Dismiss'))).hasPrimaryFocus;
      for (var i = 0; i < 40 && !focused(); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(focused(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settled(tester);
      expect(
        tester
            .widget<TextField>(find.byType(TextField).last)
            .focusNode!
            .hasFocus,
        isTrue,
      );
    });

    testWidgets('a link is read as one, and only a link can be opened', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.text('Review answer'));
      await settled(tester);
      expect(said.last.$1, '2 of 3. Press firmly on the wound [1].');
      expect(find.text('Open link'), findsNothing);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(said.last.$1, '3 of 3. Link: Read the complete topic [1]');
      expect(find.text('Open link'), findsOneWidget);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(said.last.$1, 'End of the conversation.');
    });

    testWidgets('coming back from an opened link goes on from that link', (
      tester,
    ) async {
      final (client, state) = await open(tester);
      await tester.tap(find.text('Review answer'));
      await settled(tester);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open link'));
      await tester.pumpAndSettle();
      expect(client.opened.last.selector, '/topic/first-aid/bleeding');
      expect(find.text('Previous'), findsNothing);
      said.clear();

      await state.goBack();
      await settled(tester);
      // Not announced as a conversation just opened, and nothing asked.
      expect(said, [('3 of 3. Link: Read the complete topic [1]', false)]);
      expect(client.asked, isEmpty);
      expect(find.text('Open link'), findsOneWidget);
      final next = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, 'Next'),
      );
      expect(next.focusNode!.hasFocus, isTrue);
      await tester.tap(find.text('Previous'));
      await tester.pumpAndSettle();
      expect(said.last.$1, '2 of 3. Press firmly on the wound [1].');
    });

    testWidgets('the place is not kept once another question is asked', (
      tester,
    ) async {
      final (client, state) = await open(tester);
      await tester.tap(find.text('Review answer'));
      await settled(tester);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open link'));
      await tester.pumpAndSettle();
      await state.goBack();
      await settled(tester);
      await tester.tap(find.text('Back to question'));
      await tester.pumpAndSettle();
      unawaited(state.askChat('and a burn'));
      await tester.pump();
      client.finish(_fromPack);
      await settled(tester);
      expect(find.text('Previous'), findsNothing);
      expect(state.reviewPlace, isNull);
    });
  });

  group('what arrived before a failure', () {
    late FixtureClient client;
    late AppState state;
    late ChatSpeech speech;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      client = FixtureClient();
      client.answers['/chat'] = [_box];
      state = AppState(client: client);
      await state.init();
      speech = ChatSpeech(state, patience: const Duration(seconds: 5));
      await state.navigate('gopher://127.0.0.1:7071/7/chat');
      said.clear();
    });
    tearDown(() {
      speech.dispose();
      state.dispose();
    });

    test('is said to be incomplete, once, with what can be done', () async {
      final answer = Completer<List<GopherItem>>();
      client.delayed['/chat/k'] = answer;
      final asked = state.askChat('one');
      await Future<void>.delayed(Duration.zero);
      client.partial!([
        _info('> one'),
        _status('Processing ...'),
        _info('Two'),
      ]);
      answer.completeError(GopherException('The connection was lost'));
      await asked;
      expect(said, [
        (
          'The connection was lost\n'
              'What arrived before this is incomplete.\n'
              'Retry tries again. Dismiss removes what arrived.',
          true,
        ),
      ]);
      // What arrived is kept, and can be gone through.
      expect(Review.of(state.chatItems).parts.last.text, 'Two');
      state.clearError();
      expect(said, hasLength(1));
    });

    test('a failure with nothing arrived is not called incomplete', () async {
      client.failure = '/chat/k';
      await state.askChat('one');
      expect(said, [('Fixture failure', true)]);
    });
  });
}
