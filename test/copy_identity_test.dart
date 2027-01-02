import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'web_library_test.dart' show LibraryClient, openLibrary;

void main() {
  for (final damaged in [false, true]) {
    testWidgets(
      'removal identifies each copy and confirmation, damaged=$damaged',
      (tester) async {
        final client = LibraryClient();
        client.pages.clear();
        for (final n in [1, 2]) {
          final id = '11111111-1111-4111-8111-11111111111$n';
          client.pages.add({
            'id': id,
            'title': damaged ? 'Unreadable saved copy' : 'Today',
            'source': damaged ? '' : 'https://example.org/today',
            'url': damaged ? null : 'gopher://127.0.0.1:7070/1/page/$id',
            if (!damaged) 'capturedAt': '2027-01-0${n}T12:00:00Z',
          });
        }
        await openLibrary(tester, client);
        final buttons = find.widgetWithIcon(IconButton, Icons.delete_outline);
        expect(buttons, findsNWidgets(2));
        final labels = <String>[];
        final confirmations = <String>[];
        for (final button in [buttons.first, buttons.last]) {
          labels.add(tester.getSemantics(button).label);
          await tester.tap(button);
          await tester.pumpAndSettle();
          confirmations.add(
            tester
                .widgetList<Text>(
                  find.descendant(
                    of: find.byType(AlertDialog),
                    matching: find.byType(Text),
                  ),
                )
                .map((w) => w.data)
                .join(' '),
          );
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
        }
        expect(client.calls, ['list']);
        expect([
          labels.toSet(),
          confirmations.toSet(),
        ], everyElement(hasLength(2)));
      },
    );
  }
}
