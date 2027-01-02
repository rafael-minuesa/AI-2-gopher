import 'package:ai_2_gopher/screens/history_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_2_gopher/models/gopher_item.dart';
import 'package:ai_2_gopher/screens/home_screen.dart';
import 'package:ai_2_gopher/services/app_state.dart';
import 'package:ai_2_gopher/services/gopher_client.dart';
import 'package:ai_2_gopher/services/speech.dart';

GopherItem _info(String text) => GopherItem.fromLine('i$text\t\t(NULL)\t0');
GopherItem _chat(String text, String selector) =>
    GopherItem.fromLine('7$text\t$selector\t127.0.0.1\t7071');
GopherItem _menu(String text, String selector) =>
    GopherItem.fromLine('1$text\t$selector\t127.0.0.1\t7071');

// Pages as AI-2 0.43.1 sends them: Chat.conversations() and Chat.forget().
List<GopherItem> _list() => [
  _info('Earlier conversations'),
  _info(''),
  _chat('2027-01-02 13:16  What is two plus three?', '/chat/aa'),
  _chat('2027-01-01 09:00  How do I update AI-2?', '/chat/bb'),
  _info(''),
  _chat('Start a new conversation', '/chat'),
  _menu('Delete all conversations', '/chats/forget/all'),
];
final _empty = [
  _info('No saved conversations.'),
  _info(''),
  _info(''),
  _chat('Start a new conversation', '/chat'),
];
final _sure = [
  _info('Delete all conversations?'),
  _info(''),
  _menu('Yes, delete', '/chats/forget/all/yes'),
  _menu('No, keep them', '/chats'),
];
final _deleted = [
  _info('Deleted.'),
  _info(''),
  _info('No saved conversations.'),
  _info(''),
  _info(''),
  _chat('Start a new conversation', '/chat'),
];

class _Client extends GopherClient {
  final pages = <String, List<GopherItem>>{};
  @override
  Future<List<GopherItem>> fetchMenu(
    GopherAddress address, {
    GopherRequest? request,
    void Function(List<GopherItem>)? onPartial,
  }) async =>
      pages[address.selector] ??
      [
        _info('> a question'),
        _info(''),
        _info('An answer.'),
        _info(''),
        _chat('Ask the next question', address.selector),
        _menu('Earlier conversations', '/chats'),
      ];
}

void main() {
  const list = 'gopher://127.0.0.1:7071/1/chats';
  late List<(String, bool)> said;
  final deliver = Speech.deliver;

  setUp(() {
    said = [];
    Speech.deliver = (message, assertive) async {
      said.add((message, assertive));
    };
  });
  tearDown(() => Speech.deliver = deliver);

  Future<(_Client, AppState)> open(
    WidgetTester tester,
    String url,
    Map<String, List<GopherItem>> pages, {
    Size size = const Size(800, 640),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final client = _Client()..pages.addAll(pages);
    final state = AppState(client: client);
    addTearDown(state.dispose);
    await state.init();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await state.navigate(url);
    await settled(tester);
    return (client, state);
  }

  bool focused(WidgetTester tester, String text) =>
      Focus.of(tester.element(find.text(text))).hasPrimaryFocus;

  testWidgets('the list is named once and starts on its first conversation', (
    tester,
  ) async {
    await open(tester, list, {'/chats': _list()});
    expect(said, [('Earlier conversations', false)]);
    expect(
      focused(tester, '2027-01-02 13:16  What is two plus three?'),
      isTrue,
    );
    // Built again, it is not said again.
    await tester.pump(const Duration(seconds: 2));
    expect(said, hasLength(1));
  });

  testWidgets('the name waits until the focus has been named', (tester) async {
    tester.view.physicalSize = const Size(800, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final client = _Client()..pages['/chats'] = _list();
    final state = AppState(client: client);
    addTearDown(state.dispose);
    await state.init();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await state.navigate(list);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(said, isEmpty);
    await tester.pump(const Duration(milliseconds: 700));
    expect(said, hasLength(1));
  });

  testWidgets('Tab and Shift+Tab go on from there as usual', (tester) async {
    await open(tester, list, {'/chats': _list()});
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(focused(tester, '2027-01-01 09:00  How do I update AI-2?'), isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(
      focused(tester, '2027-01-02 13:16  What is two plus three?'),
      isTrue,
    );
  });

  testWidgets('with none saved it says so and starts on a new conversation', (
    tester,
  ) async {
    await open(tester, list, {'/chats': _empty});
    expect(said, [('No saved conversations.', false)]);
    expect(focused(tester, 'Start a new conversation'), isTrue);
  });

  testWidgets('the question before deleting is said, and nothing that '
      'deletes has the focus', (tester) async {
    await open(tester, 'gopher://127.0.0.1:7071/1/chats/forget/all', {
      '/chats/forget/all': _sure,
    });
    expect(said, [('Delete all conversations?', false)]);
    expect(focused(tester, 'Yes, delete'), isFalse);
    expect(focused(tester, 'No, keep them'), isTrue);
  });

  testWidgets('Tab and Shift Tab through ordinary menu and boundaries', (
    tester,
  ) async {
    await open(tester, 'gopher://127.0.0.1:7071/1/knowledge', {
      '/knowledge': [
        for (var n = 1; n <= 40; n++) _menu('Topic $n', '/topic/x/$n'),
      ],
    }, size: const Size(1024, 768));
    Future<void> step([bool back = false]) async {
      if (back) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      if (back) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
    }

    for (var i = 0; i < 20 && !focused(tester, 'Topic 1'); i++) {
      await step();
    }
    for (var i = 1; i <= 40; i++) {
      expect(focused(tester, 'Topic $i'), isTrue, reason: 'down $i');
      await step();
    }
    expect(Focus.of(tester.element(find.text('Browse'))).hasFocus, isTrue);
    for (var i = 40; i >= 1; i--) {
      await step(true);
      expect(focused(tester, 'Topic $i'), isTrue, reason: 'up $i');
    }
    await step(true);
    expect(focused(tester, 'Topic 1'), isFalse);
    await step();
    expect(focused(tester, 'Topic 1'), isTrue);
  });

  testWidgets('Shift Tab from first topic stays on visible controls', (
    tester,
  ) async {
    final (_, state) = await open(
      tester,
      'gopher://127.0.0.1:7071/1/knowledge',
      {
        '/knowledge': [
          for (var n = 1; n <= 40; n++) _menu('Topic $n', '/topic/x/$n'),
        ],
      },
      size: const Size(1024, 768),
    );
    for (var i = 0; i < 20 && !focused(tester, 'Topic 1'); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(focused(tester, 'Topic 1'), isTrue);
    for (var j = 0; j < 2; j++) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();

      expect(state.selectedTab, 0);
      expect(
        FocusManager.instance.primaryFocus!.context!
            .findAncestorWidgetOfExactType<HistoryScreen>(),
        isNull,
      );
    }
  });

  testWidgets('Tab visits each conversation once before leaving the list', (
    tester,
  ) async {
    await open(tester, list, {
      '/chats': [
        _info('Earlier conversations'),
        _info(''),
        for (var n = 1; n <= 50; n++)
          _chat(
            'Conversation $n',
            '/chat/${n.toRadixString(16).padLeft(16, '0')}',
          ),
        _info(''),
        _chat('Start a new conversation', '/chat'),
        _menu('Delete all conversations', '/chats/forget/all'),
      ],
    }, size: const Size(1280, 800));

    for (var n = 0; n < 20 && !focused(tester, 'Conversation 1'); n++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    for (var n = 1; n <= 50; n++) {
      expect(
        find.text('Conversation $n').evaluate().isNotEmpty &&
            focused(tester, 'Conversation $n'),
        isTrue,
        reason:
            'Expected conversation $n, focus is ${FocusManager.instance.primaryFocus?.debugLabel}, Browse focused: ${Focus.of(tester.element(find.text("Browse"))).hasFocus}',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
    }
    expect(focused(tester, 'Start a new conversation'), isTrue);
    // And back up the same way, one conversation for each Shift+Tab.
    for (var n = 50; n >= 35; n--) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(
        find.text('Conversation $n').evaluate().isNotEmpty &&
            focused(tester, 'Conversation $n'),
        isTrue,
        reason:
            'Shift+Tab to $n, focus is ${FocusManager.instance.primaryFocus?.debugLabel} ${FocusManager.instance.primaryFocus?.context?.widget.runtimeType}',
      );
    }
  });

  testWidgets('Back restores a saved conversation below the first screen', (
    tester,
  ) async {
    final (_, state) = await open(tester, list, {
      '/chats': [
        _info('Earlier conversations'),
        _info(''),
        for (var n = 1; n <= 50; n++)
          _chat(
            'Conversation $n',
            '/chat/${n.toRadixString(16).padLeft(16, '0')}',
          ),
        _info(''),
        _chat('Start a new conversation', '/chat'),
        _menu('Delete all conversations', '/chats/forget/all'),
      ],
    });
    final target = find.text('Conversation 40');
    await tester.scrollUntilVisible(
      target,
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(target);
    await settled(tester);
    expect(find.text('An answer.'), findsOneWidget);
    await state.goBack();
    await settled(tester);
    expect(target.hitTestable(), findsOneWidget);
    expect(focused(tester, 'Conversation 40'), isTrue);
  });

  testWidgets('single deletion starts on Keep and Enter returns to the list', (
    tester,
  ) async {
    const path = '/chats/forget/aa';
    final (_, state) = await open(tester, 'gopher://127.0.0.1:7071/1$path', {
      path: [
        _info('Delete this conversation?'),
        _info(''),
        _menu('Yes, delete', '$path/yes'),
        _menu('No, keep it', '/chats'),
      ],
      '/chats': _list(),
    });
    expect(said, [('Delete this conversation?', false)]);
    expect(focused(tester, 'No, keep it'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settled(tester);
    expect(state.currentAddress!.selector, '/chats');
  });

  testWidgets('after deleting, both lines are said and the focus is safe', (
    tester,
  ) async {
    await open(tester, 'gopher://127.0.0.1:7071/1/chats/forget/all/yes', {
      '/chats/forget/all/yes': _deleted,
    });
    expect(said, [('Deleted.\nNo saved conversations.', false)]);
    expect(focused(tester, 'Start a new conversation'), isTrue);
  });

  testWidgets('coming back from a conversation starts on that conversation', (
    tester,
  ) async {
    final (_, state) = await open(tester, list, {'/chats': _list()});
    await tester.tap(find.text('2027-01-01 09:00  How do I update AI-2?'));
    await settled(tester);
    expect(find.text('An answer.'), findsOneWidget);
    said.clear();
    await state.goBack();
    await settled(tester);
    expect(said, [('Earlier conversations', false)]);
    expect(focused(tester, '2027-01-01 09:00  How do I update AI-2?'), isTrue);
  });

  testWidgets('a chosen conversation that is gone gives way to the first', (
    tester,
  ) async {
    final (client, state) = await open(tester, list, {'/chats': _list()});
    await tester.tap(find.text('2027-01-01 09:00  How do I update AI-2?'));
    await settled(tester);
    client.pages['/chats'] = _list()
      ..removeWhere((item) => item.selector == '/chat/bb');
    await state.goBack();
    await settled(tester);
    expect(
      focused(tester, '2027-01-02 13:16  What is two plus three?'),
      isTrue,
    );
  });

  testWidgets('any other menu is not named and takes no focus', (tester) async {
    await open(tester, 'gopher://127.0.0.1:7071/1/knowledge', {
      '/knowledge': [
        _info('Knowledge Packs'),
        _info(''),
        _menu('First Aid', '/list/first-aid'),
        _chat('Start a new conversation', '/chat'),
      ],
    });
    expect(said, isEmpty);
    expect(focused(tester, 'First Aid'), isFalse);
    expect(focused(tester, 'Start a new conversation'), isFalse);
  });
}

Future<void> settled(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 700));
}
