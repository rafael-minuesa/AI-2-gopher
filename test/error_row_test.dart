import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_2_gopher/models/gopher_item.dart';
import 'package:ai_2_gopher/screens/home_screen.dart';
import 'package:ai_2_gopher/services/app_state.dart';
import 'package:ai_2_gopher/services/gopher_client.dart';
import 'package:ai_2_gopher/services/speech.dart';
import 'widgets_test.dart' show ChatClient;

GopherItem _info(String text) => GopherItem.fromLine('i$text\t\t(NULL)\t0');
final _box = GopherItem.fromLine(
  '7Ask the next question\t/chat/k\t127.0.0.1\t7071',
);
final _earlier = GopherItem.fromLine(
  '1Earlier conversations\t/chats\t127.0.0.1\t7071',
);
final _page = [
  _info('> a question'),
  _info(''),
  _info('An answer.'),
  _info(''),
  _box,
  _earlier,
];

void main() {
  final deliver = Speech.deliver;
  setUp(() => Speech.deliver = (message, assertive) async {});
  tearDown(() => Speech.deliver = deliver);

  Future<void> failed(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final client = ChatClient(_page);
    final state = AppState(client: client);
    addTearDown(state.dispose);
    await state.init();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await state.navigate('gopher://127.0.0.1:7071/7/chat/k');
    await tester.pumpAndSettle();
    unawaited(state.askChat('one'));
    await tester.pump();
    client.fail(GopherException('Connection failed: Connection refused'));
    await tester.pumpAndSettle();
  }

  String? focusedLabel(WidgetTester tester) {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return null;
    final texts = find
        .descendant(
          of: find.byElementPredicate((e) => e == context),
          matching: find.byType(Text),
        )
        .evaluate();
    return texts.isEmpty
        ? context.widget.runtimeType.toString()
        : (texts.first.widget as Text).data;
  }

  testWidgets('the error message is text, and no text field', (tester) async {
    final handle = tester.ensureSemantics();
    await failed(tester);
    final message = find.text('Connection failed: Connection refused');
    expect(message, findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    // The text fields of the window are the address and the question.
    final fields = <SemanticsNode>[];
    void visit(SemanticsNode node) {
      // ignore: deprecated_member_use
      if (node.hasFlag(SemanticsFlag.isTextField)) fields.add(node);
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(tester.getSemantics(find.byType(Scaffold).first));
    expect(fields, hasLength(2));
    handle.dispose();
  });

  testWidgets('the message is a thing of its own, not the name of the page', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await failed(tester);
    final node = tester.getSemantics(
      find.text('Connection failed: Connection refused'),
    );
    expect(node.label, 'Connection failed: Connection refused');
    // What holds the buttons and the box has no words of the message.
    final box = tester.getSemantics(find.byType(EditableText).last);
    for (SemanticsNode? up = box.parent; up != null; up = up.parent) {
      expect(up.label, isNot(contains('Connection failed')));
      expect(up.id, isNot(node.id));
    }
    // And the box is not what holds the buttons.
    for (final name in ['Retry', 'Dismiss', 'Ask']) {
      final button = tester.getSemantics(find.text(name));
      for (SemanticsNode? up = button.parent; up != null; up = up.parent) {
        // ignore: deprecated_member_use
        expect(up.hasFlag(SemanticsFlag.isTextField), isFalse, reason: name);
      }
    }
    handle.dispose();
  });

  testWidgets('from the box, Shift+Tab goes straight to Dismiss and Retry', (
    tester,
  ) async {
    await failed(tester);
    Future<void> back() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
    }

    expect(
      tester.widget<TextField>(find.byType(TextField).last).focusNode!.hasFocus,
      isTrue,
    );
    await back();
    expect(focusedLabel(tester), 'Dismiss');
    await back();
    expect(focusedLabel(tester), 'Retry');
    // The message itself is no stop: the next one is outside the page.
    await back();
    expect(focusedLabel(tester), isNot(contains('Connection failed')));
  });

  testWidgets('Enter in the box still asks', (tester) async {
    tester.view.physicalSize = const Size(800, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final client = ChatClient(_page);
    final state = AppState(client: client);
    addTearDown(state.dispose);
    await state.init();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await state.navigate('gopher://127.0.0.1:7071/7/chat/k');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'typed');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(client.asked.single.query, 'typed');
    client.finish(_page);
    await tester.pumpAndSettle();
  });
}
