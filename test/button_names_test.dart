import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_2_gopher/models/gopher_item.dart';
import 'package:ai_2_gopher/screens/bookmarks_screen.dart';
import 'package:ai_2_gopher/screens/home_screen.dart';
import 'package:ai_2_gopher/services/app_state.dart';
import 'package:ai_2_gopher/services/gopher_client.dart';
import 'web_library_test.dart' show LibraryClient, openLibrary;
import 'widgets_test.dart' show ChatClient;

// The chat page of AI-2 0.43.1 with a saved conversation, as its server
// sends it (Chat.page and Chat._items).
final _conversation = [
  for (final line in [
    'i> Original question\t\t(NULL)\t0',
    'i\t\t(NULL)\t0',
    'iAn answer.\t\t(NULL)\t0',
    'i\t\t(NULL)\t0',
    '7Ask the next question\t/chat/k\t127.0.0.1\t7071',
    '7Start a new conversation\t/chat\t127.0.0.1\t7071',
    '1Search Knowledge Packs\t/knowledge\t127.0.0.1\t7071',
    '1Ask this collection\t/collections\t127.0.0.1\t7071',
    '1Earlier conversations\t/chats\t127.0.0.1\t7071',
    '1Delete this conversation\t/chats/forget/k\t127.0.0.1\t7071',
  ])
    GopherItem.fromLine(line),
];

void main() {
  const page = 'gopher://127.0.0.1:7071/7/chat/k';

  Future<(ChatClient, AppState)> open(
    WidgetTester tester, {
    Size size = const Size(1000, 640),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final client = ChatClient(_conversation);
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
    return (client, state);
  }

  /// Tab, as someone without a mouse gets there, until the button with this
  /// text has the focus.
  Future<void> tabTo(WidgetTester tester, String text) async {
    bool there() =>
        find.text(text).evaluate().isNotEmpty &&
        Focus.of(tester.element(find.text(text))).hasPrimaryFocus;
    for (var i = 0; i < 40 && !there(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(there(), isTrue, reason: 'Tab never reaches "$text"');
  }

  /// The names a screen reader is given for the buttons that show an icon
  /// and no text.
  List<String> iconButtonNames(WidgetTester tester) => [
    for (final element in find.byType(IconButton).evaluate())
      tester.getSemantics(find.byWidget(element.widget)).label,
  ];

  for (final (what, size) in [
    ('a wide window', const Size(1000, 640)),
    ('a narrow window', const Size(420, 640)),
  ]) {
    testWidgets('every icon-only button has a name of its own in $what', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await open(tester, size: size);
      final names = iconButtonNames(tester);
      expect(names, isNotEmpty);
      expect(names.where((name) => name.trim().isEmpty), isEmpty);
      expect(names.toSet(), hasLength(names.length), reason: '$names');
      handle.dispose();
    });
  }

  testWidgets('a button that cannot be used says so', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester);
    final back = tester.getSemantics(
      find.widgetWithIcon(IconButton, Icons.arrow_back),
    );
    expect(back.label, 'Back');
    final data = back.getSemanticsData();
    expect(data.hasFlag(SemanticsFlag.isButton), isTrue);
    expect(data.hasFlag(SemanticsFlag.hasEnabledState), isTrue);
    expect(data.hasFlag(SemanticsFlag.isEnabled), isFalse);
    handle.dispose();
  });

  testWidgets('the address has a named button to clear it', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester);
    expect(
      tester.getSemantics(find.widgetWithIcon(IconButton, Icons.clear)).label,
      'Clear address',
    );
    handle.dispose();
  });

  testWidgets('deleting a bookmark says which bookmark', (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    final state = AppState(client: ChatClient(const []));
    addTearDown(state.dispose);
    await state.init();
    await state.addBookmark('Floodgap', 'gopher://gopher.floodgap.com/1/');
    await state.addBookmark('Quux', 'gopher://gopher.quux.org/1/');
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: Scaffold(body: BookmarksScreen())),
      ),
    );
    await tester.pumpAndSettle();
    expect(iconButtonNames(tester).toSet(), {
      'Delete bookmark Floodgap',
      'Delete bookmark Quux',
    });
    handle.dispose();
  });

  testWidgets('Clear address with keyboard', (tester) async {
    await open(tester);
    final button = find.widgetWithIcon(IconButton, Icons.clear);
    bool focused() =>
        Focus.of(tester.element(find.byIcon(Icons.clear))).hasPrimaryFocus;
    for (var i = 0; i < 40 && !focused(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(focused(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller!.text,
      isEmpty,
    );
    expect(button, findsNothing);
  });

  testWidgets('narrow menu has one accessible name', (tester) async {
    await open(tester, size: const Size(420, 640));
    final data = tester
        .getSemantics(find.widgetWithIcon(IconButton, Icons.text_fields))
        .getSemanticsData();
    expect(data.label, 'Text size and find');
    expect(data.tooltip, isEmpty);
  });

  testWidgets('removal distinguishes saved copies with the same title', (
    tester,
  ) async {
    final client = LibraryClient();
    const id = '22222222-2222-4222-8222-222222222222';
    client.pages.add({
      ...client.pages.first,
      'id': id,
      'source': 'https://example.org/other',
      'url': 'gopher://127.0.0.1:7070/1/page/$id',
    });
    await openLibrary(tester, client);
    final buttons = find.widgetWithIcon(IconButton, Icons.delete_outline);
    expect(buttons, findsNWidgets(2));
    expect(
      tester.getSemantics(buttons.first).label,
      isNot(tester.getSemantics(buttons.last).label),
    );
  });

  testWidgets('deletion distinguishes bookmarks with the same title', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    final state = AppState(client: ChatClient(const []));
    addTearDown(state.dispose);
    await state.init();
    await state.addBookmark('Floodgap', 'gopher://gopher.floodgap.com/1/');
    await state.addBookmark('Floodgap', 'gopher://gopher.quux.org/1/');
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: Scaffold(body: BookmarksScreen())),
      ),
    );
    await tester.pumpAndSettle();
    expect(iconButtonNames(tester).toSet(), hasLength(2));
    handle.dispose();
  });

  testWidgets('the question before deleting says which of two bookmarks with '
      'one title', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(client: ChatClient(const []));
    addTearDown(state.dispose);
    await state.init();
    await state.addBookmark('Floodgap', 'gopher://gopher.floodgap.com/1/');
    await state.addBookmark('Floodgap', 'gopher://gopher.quux.org/1/');
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: Scaffold(body: BookmarksScreen())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithIcon(IconButton, Icons.delete).last);
    await tester.pumpAndSettle();
    final asked = tester
        .widget<Text>(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('Floodgap'),
          ),
        )
        .data!;
    final address = state.bookmarks.last.url;
    expect(asked, contains(address));
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(state.bookmarks.map((b) => b.url), isNot(contains(address)));
    expect(state.bookmarks, hasLength(1));
  });

  testWidgets('the question before removing says which of two saved copies '
      'with one title', (tester) async {
    final client = LibraryClient();
    const id = '22222222-2222-4222-8222-222222222222';
    client.pages.add({
      ...client.pages.first,
      'id': id,
      'source': 'https://example.org/other',
      'url': 'gopher://127.0.0.1:7070/1/page/$id',
    });
    await openLibrary(tester, client);
    await tester.tap(
      find.widgetWithIcon(IconButton, Icons.delete_outline).last,
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('https://example.org/other'),
      ),
      findsOneWidget,
    );
  });

  group('by keyboard alone', () {
    testWidgets('Retry asks again and Dismiss clears the failure', (
      tester,
    ) async {
      final (client, state) = await open(tester);
      await tester.enterText(find.byType(TextField).last, 'a question');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      client.fail(GopherException('The server stopped'));
      await tester.pumpAndSettle();
      expect(find.text('The server stopped'), findsOneWidget);

      await tabTo(tester, 'Retry');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(client.asked, hasLength(2));
      client.fail(GopherException('The server stopped'));
      await tester.pumpAndSettle();

      await tabTo(tester, 'Dismiss');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('The server stopped'), findsNothing);
      expect(state.error, isNull);
      expect(client.asked, hasLength(2));
    });

    testWidgets('Delete this conversation is named, and asks before it '
        'deletes', (tester) async {
      final handle = tester.ensureSemantics();
      final (client, _) = await open(tester);
      expect(
        tester.getSemantics(find.text('Delete this conversation')).label,
        'Delete this conversation',
      );
      await tabTo(tester, 'Delete this conversation');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      // The server's page that asks "Delete this conversation?", not the
      // deletion itself.
      expect(client.opened.last.selector, '/chats/forget/k');
      expect(client.opened.last.selector, isNot(endsWith('/yes')));
      handle.dispose();
    });
  });
}
