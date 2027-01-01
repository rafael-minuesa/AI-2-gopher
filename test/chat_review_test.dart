import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_2_gopher/models/gopher_item.dart';
import 'package:ai_2_gopher/screens/home_screen.dart';
import 'package:ai_2_gopher/services/app_state.dart';
import 'package:ai_2_gopher/services/review.dart';
import 'package:ai_2_gopher/services/speech.dart';
import 'widgets_test.dart' show ChatClient;

GopherItem _info(String text) => GopherItem.fromLine('i$text\t\t(NULL)\t0');
GopherItem _status(String text) =>
    GopherItem.fromLine('i$text\t/chat-status\t(NULL)\t0');
final _box = GopherItem.fromLine(
  '7Ask the next question\t/chat/k\t127.0.0.1\t7071',
);
final _earlier = GopherItem.fromLine(
  '1Earlier conversations\t/chats\t127.0.0.1\t7071',
);

/// A chat page as the AI-2 server sends it after an answer.
final _answered = [
  _info('> an earlier question'),
  _info(''),
  _info('An earlier answer.'),
  _info(''),
  _info('> what is two plus three, asked at such'),
  _info('> length that it is wrapped'),
  _info(''),
  _status('Processing ...'),
  _status(''),
  _info('Not from a Knowledge Pack.'),
  _info(''),
  _info('Two plus three'),
  _info('is 5.'),
  _info(''),
  _box,
  _earlier,
];

/// The same conversation opened again later: no status lines.
final _reopened = _answered.where((item) => !item.isChatStatus).toList();

void main() {
  group('the conversation, paragraph by paragraph', () {
    test('is its questions and the paragraphs of its answers', () {
      final review = Review.of(_answered);
      expect(
        [for (final part in review.parts) (part.text, part.isQuestion)],
        [
          ('an earlier question', true),
          ('An earlier answer.', false),
          (
            'what is two plus three, asked at such length that it is wrapped',
            true,
          ),
          ('Not from a Knowledge Pack.', false),
          ('Two plus three is 5.', false),
        ],
      );
    });

    test('begins at the answer to the last question, warning first', () {
      final review = Review.of(_answered);
      expect(review.parts[review.start].text, 'Not from a Knowledge Pack.');
    });

    test('begins at its last paragraph when the page marks no answer', () {
      final review = Review.of(_reopened);
      expect(review.parts[review.start].text, 'Two plus three is 5.');
    });

    test('knows the lines of each paragraph as the page shows them', () {
      final review = Review.of(_answered);
      expect((review.parts[2].first, review.parts[2].last), (4, 5));
      expect((review.parts.last.first, review.parts.last.last), (9, 10));
    });

    test('a question right after an answer is a paragraph of its own', () {
      final review = Review.of([_info('An answer.'), _info('> next')]);
      expect(review.parts.map((part) => part.text), ['An answer.', 'next']);
    });

    test('is empty on a page with only its controls', () {
      expect(Review.of([_box, _earlier]).isEmpty, isTrue);
      expect(Review.of([_status('Processing ...'), _box]).isEmpty, isTrue);
    });
  });

  group('Review answer', () {
    const page = 'gopher://127.0.0.1:7071/7/chat';
    late List<(String, bool)> said;
    final deliver = Speech.deliver;

    setUp(() {
      said = [];
      Speech.deliver = (message, assertive) async {
        said.add((message, assertive));
      };
    });
    tearDown(() => Speech.deliver = deliver);

    Future<ChatClient> open(WidgetTester tester, List<GopherItem> first) async {
      tester.view.physicalSize = const Size(800, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final client = ChatClient(first);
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
      // That a conversation was opened has been said: what follows is what
      // the review says.
      said.clear();
      return client;
    }

    /// The paragraph is said once the screen reader has named the button.
    Future<void> opened(WidgetTester tester) async {
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 700));
    }

    testWidgets('waits for the focus to be named before it reads', (
      tester,
    ) async {
      await open(tester, _answered);
      await tester.tap(find.text('Review answer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(said, isEmpty);
      await tester.pump(const Duration(milliseconds: 700));
      expect(said, [('4 of 5. Not from a Knowledge Pack.', false)]);
    });

    testWidgets('a step taken at once is read in place of the first reading', (
      tester,
    ) async {
      await open(tester, _answered);
      await tester.tap(find.text('Review answer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Previous'));
      await opened(tester);
      expect(said.map((s) => s.$1), [
        '3 of 5. Question: what is two plus three, asked at such length '
            'that it is wrapped',
      ]);
    });

    bool boxHasFocus(WidgetTester tester) => tester
        .widget<EditableText>(find.byType(EditableText).last)
        .focusNode
        .hasFocus;

    testWidgets('reads the answer on request, and asks the model nothing', (
      tester,
    ) async {
      final client = await open(tester, _answered);
      expect(said, isEmpty);
      await tester.tap(find.text('Review answer'));
      await opened(tester);
      expect(said, [('4 of 5. Not from a Knowledge Pack.', false)]);
      expect(find.text('Review answer'), findsNothing);

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(said.last.$1, '5 of 5. Two plus three is 5.');
      await tester.tap(find.text('Repeat'));
      await tester.pumpAndSettle();
      expect(said.last.$1, '5 of 5. Two plus three is 5.');
      expect(said, hasLength(3));

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(said.last.$1, 'End of the conversation.');
      // Still there, and still at the last paragraph.
      await tester.tap(find.text('Repeat'));
      await tester.pumpAndSettle();
      expect(said.last.$1, '5 of 5. Two plus three is 5.');
      expect(client.asked, isEmpty);
    });

    testWidgets('goes back through earlier exchanges, naming the questions', (
      tester,
    ) async {
      await open(tester, _answered);
      await tester.tap(find.text('Review answer'));
      await opened(tester);
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('Previous'));
        await tester.pumpAndSettle();
      }
      expect(said.skip(1).map((s) => s.$1), [
        '3 of 5. Question: what is two plus three, asked at such length '
            'that it is wrapped',
        '2 of 5. An earlier answer.',
        '1 of 5. Question: an earlier question',
      ]);
      await tester.tap(find.text('Previous'));
      await tester.pumpAndSettle();
      expect(said.last.$1, 'Beginning of the conversation.');
    });

    testWidgets('works from the keyboard alone', (tester) async {
      await open(tester, _answered);
      expect(boxHasFocus(tester), isTrue);
      // From the box: Ask, then Review answer.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await opened(tester);
      expect(said, [('4 of 5. Not from a Knowledge Pack.', false)]);
      // The focus is on Next.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(said.last.$1, '5 of 5. Two plus three is 5.');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(said, hasLength(3));
      expect(said.last.$1, '5 of 5. Two plus three is 5.');
    });

    testWidgets('Escape returns to the box, with the draft and the caret', (
      tester,
    ) async {
      await open(tester, _answered);
      await tester.enterText(find.byType(TextField).last, 'a draft');
      final box = tester.widget<EditableText>(find.byType(EditableText).last);
      box.controller.selection = const TextSelection.collapsed(offset: 2);
      await tester.tap(find.text('Review answer'));
      await opened(tester);
      expect(boxHasFocus(tester), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(boxHasFocus(tester), isTrue);
      expect(box.controller.text, 'a draft');
      expect(box.controller.selection.baseOffset, 2);
      expect(find.text('Next'), findsNothing);
      expect(find.text('Review answer'), findsOneWidget);
    });

    testWidgets('Back to question does the same', (tester) async {
      await open(tester, _answered);
      await tester.tap(find.text('Review answer'));
      await opened(tester);
      await tester.tap(find.text('Back to question'));
      await tester.pumpAndSettle();
      expect(boxHasFocus(tester), isTrue);
      expect(find.text('Review answer'), findsOneWidget);
      expect(said, hasLength(1));
    });

    testWidgets('a conversation opened again starts at its last paragraph', (
      tester,
    ) async {
      await open(tester, _reopened);
      await tester.tap(find.text('Review answer'));
      await opened(tester);
      expect(said, [('5 of 5. Two plus three is 5.', false)]);
    });

    testWidgets('is not offered while an answer is on its way, and a new '
        'question ends it', (tester) async {
      final client = await open(tester, _answered);
      await tester.tap(find.text('Review answer'));
      await opened(tester);
      await tester.enterText(find.byType(TextField).last, 'another');
      await tester.tap(find.text('Ask'));
      await tester.pump();
      expect(find.text('Next'), findsNothing);
      expect(find.text('Review answer'), findsNothing);
      client.finish(_answered);
      await tester.pumpAndSettle();
      expect(find.text('Review answer'), findsOneWidget);
      expect(find.text('Next'), findsNothing);
    });

    testWidgets('earlier paragraph scrolls into view', (tester) async {
      final rows = <GopherItem>[
        for (int i = 0; i < 120; i++) ...[_info('Paragraph $i.'), _info('')],
        _box,
      ];
      await open(tester, rows);
      await tester.tap(find.text('Review answer'));
      await opened(tester);
      for (int i = 0; i < 30; i++) {
        await tester.tap(find.text('Previous'));
        await tester.pumpAndSettle();
      }
      expect(said.last.$1, contains('Paragraph 89.'));
      expect(
        find.text('Paragraph 89.', findRichText: true).hitTestable(),
        findsOneWidget,
      );
    });
    testWidgets('quick Next at end supersedes pending speech', (tester) async {
      await open(tester, _reopened);
      await tester.tap(find.text('Review answer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await opened(tester);
      expect(said, [('End of the conversation.', true)]);
    });
    testWidgets('Escape works after tabbing to the question', (tester) async {
      await open(tester, _answered);
      await tester.tap(find.text('Review answer'));
      await opened(tester);
      for (int i = 0; i < 12 && !boxHasFocus(tester); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      expect(boxHasFocus(tester), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Review answer'), findsOneWidget);
    });

    testWidgets('a saved conversation chosen by keyboard opens with the '
        'focus in the question box, and is named', (tester) async {
      await open(tester, _reopened);
      final state = tester.element(find.byType(HomeScreen)).read<AppState>();
      await state.navigate('gopher://127.0.0.1:7071/1/chats');
      await tester.pumpAndSettle();
      Focus.of(tester.element(find.text('Saved one'))).requestFocus();
      await tester.pump();
      expect(boxHasFocus(tester), isFalse);
      said.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Review answer'), findsOneWidget);
      expect(boxHasFocus(tester), isTrue);
      expect(said, [
        (
          'Saved conversation: Saved one\n'
              'Review answer reads it one paragraph at a time.',
          false,
        ),
      ]);
    });

    testWidgets('is not offered on an empty chat', (tester) async {
      await open(tester, [
        GopherItem.fromLine('7Chat with the AI\t/chat\t127.0.0.1\t7071'),
      ]);
      expect(find.text('Review answer'), findsNothing);
    });
  });
}
