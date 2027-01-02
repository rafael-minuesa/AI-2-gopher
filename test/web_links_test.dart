import 'dart:async';
import 'dart:io';

import 'package:ai_2_gopher/companion/client.dart';
import 'package:ai_2_gopher/companion/library.dart';
import 'package:ai_2_gopher/models/gopher_item.dart';
import 'package:ai_2_gopher/screens/home_screen.dart';
import 'package:ai_2_gopher/screens/web_library_screen.dart';
import 'package:ai_2_gopher/services/app_state.dart';
import 'package:ai_2_gopher/services/gopher_client.dart';
import 'package:ai_2_gopher/services/web_fetch.dart';
import 'package:ai_2_gopher/services/web_page.dart';
import 'package:ai_2_gopher/services/web_session.dart';
import 'package:ai_2_gopher/widgets/menu_view.dart';
import 'package:ai_2_gopher/widgets/text_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

String page(String name, {int paragraphs = 3, String? next}) =>
    '''
<html lang="en"><head><title>Page $name</title></head><body><article>
<h1>Page $name</h1>
${[for (var i = 0; i < paragraphs; i++) '<p>Paragraph $i of page $name. It has enough words to count as the text of an article, and then a few more words to be sure of it.</p>'].join('\n')}
<p>Go on to <a href="${next ?? '/next'}">the next page</a> or to
<a href="gopher://gopher.example/1/menu">a Gopher menu</a>.</p>
</article></body></html>''';

class FakeWeb extends WebFetcher {
  final pages = <String, String>{};
  final asked = <Uri>[];
  final requests = <WebRequest>[];
  WebFetchException? failure;
  Completer<void>? hold;

  @override
  Future<WebDownload> fetch(Uri url, {WebRequest? request}) async {
    asked.add(url);
    if (request != null) requests.add(request);
    await hold?.future;
    if (failure != null) throw failure!;
    final html = pages[url.removeFragment().toString()];
    if (html == null) {
      throw const WebFetchException(WebFetchFailure.status, status: 404);
    }
    return WebDownload(html, url);
  }
}

class MenuClient extends GopherClient {
  final List<GopherItem> menu;
  MenuClient(this.menu);

  @override
  Future<List<GopherItem>> fetchMenu(
    GopherAddress address, {
    GopherRequest? request,
    void Function(List<GopherItem>)? onPartial,
  }) async => menu;
}

/// A companion that holds what the app saved, and removes it when asked.
class SavedClient extends CompanionClient {
  final List<(String, Map<String, dynamic>)> saves;
  SavedClient(this.saves)
    : super(CompanionPaths('/unused', '/unused/socket'), '/unused');

  @override
  Future<Map<String, dynamic>> request(
    Map<String, dynamic> message, {
    bool start = false,
  }) async {
    if (message['action'] == 'remove') {
      saves.removeWhere((save) => save.$1 == message['id']);
    }
    return {
      'ok': true,
      'pages': [
        for (final (id, page) in saves)
          {'id': id, 'title': page['title'], 'source': page['url']},
      ],
    };
  }
}

GopherItem webLink(String url, [String label = 'A web link']) =>
    GopherItem.fromLine('h$label\tURL:$url\t127.0.0.1\t7070');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeWeb web;
  late List<Uri> opened;
  late AppState state;
  late List<(String, Map<String, dynamic>)> saves;
  String? saveFailure;
  Completer<void>? saveHold;

  AppState make({GopherClient? client, SessionPages? pages}) => AppState(
    client: client ?? MenuClient(const []),
    web: web,
    pages: pages,
    savePage: (id, page) async {
      await saveHold?.future;
      if (saveFailure != null) throw FormatException(saveFailure!);
      saves.add((id, page));
    },
    convert: (html, url) async => convertWebPage(html, url),
    openUrl: (uri) async {
      opened.add(uri);
      return true;
    },
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    opened = [];
    saves = [];
    saveFailure = null;
    saveHold = null;
    web = FakeWeb()
      ..pages['https://example.org/a'] = page('A')
      ..pages['https://example.org/next'] = page('B', next: '/third')
      ..pages['https://example.org/third'] = page('C');
    state = make();
    await state.init();
  });
  tearDown(() => state.dispose());

  test('a web link opens as a reading copy, not in the browser', () async {
    await state.navigateToItem(webLink('https://example.org/a#part'));
    expect(state.error, isNull);
    expect(opened, isEmpty);
    expect(web.asked.single.toString(), 'https://example.org/a#part');
    expect(state.webPage!.page.title, 'Page A');
    expect(state.webView, WebPageView.article);
    expect(state.currentTitle, 'Page A');
    expect(state.currentContent, contains('Paragraph 0 of page A'));
    expect(state.currentContent, contains('the next page [1]'));
    expect(state.currentMenu, isNull);
    expect(state.exportName, 'Page-A-article');
    expect(state.canReload, isTrue);
  });

  test('it stays out of the list of visited pages', () async {
    await state.navigate('gopher://example.org/1menu');
    await state.navigateToItem(webLink('https://example.org/a'));
    await state.showWebView(WebPageView.links);
    expect(state.history.map((entry) => entry.url), [
      'gopher://example.org:70/1menu',
    ]);
  });

  test(
    'its views need no second download, and Back steps through them',
    () async {
      await state.navigateToItem(webLink('https://example.org/a'));
      await state.showWebView(WebPageView.links);
      final menu = state.currentMenu!;
      expect(menu.map((item) => item.displayText), [
        'Page A',
        'Links',
        '[1] the next page',
        '[2] a Gopher menu',
      ]);
      expect(menu[2].type, GopherItemType.html);
      expect(menu[2].selector, 'URL:https://example.org/next');
      expect(menu[2].host, '127.0.0.1');
      expect(menu[3].type, GopherItemType.directory);
      expect(menu[3].host, 'gopher.example');
      expect(state.exportName, 'Page-A-links');
      await state.showWebView(WebPageView.page);
      expect(state.webView, WebPageView.page);
      expect(state.currentContent, contains('Paragraph 0 of page A'));
      await state.showWebView(WebPageView.page);
      await state.goBack();
      expect(state.webView, WebPageView.links);
      await state.goBack();
      expect(state.webView, WebPageView.article);
      expect(state.canGoBack, isFalse);
      expect(web.asked.length, 1);
    },
  );

  test(
    'Back and Forward show the copy made earlier, Reload makes another',
    () async {
      await state.navigateToItem(webLink('https://example.org/a'));
      await state.showWebView(WebPageView.links);
      await state.navigateToItem(state.currentMenu![2]);
      expect(state.currentTitle, 'Page B');
      expect(web.asked.length, 2);
      await state.goBack();
      expect(state.webPage!.page.title, 'Page A');
      expect(state.webView, WebPageView.links);
      await state.goForward();
      expect(state.currentContent, contains('Paragraph 0 of page B'));
      expect(web.asked.length, 2);

      web.pages['https://example.org/next'] = page('B again');
      await state.reload();
      expect(web.asked.length, 3);
      expect(state.currentTitle, 'Page B again');
      expect(state.canGoBack, isTrue);
      await state.goBack();
      await state.goForward();
      expect(state.currentTitle, 'Page B again');
      expect(web.asked.length, 3);
    },
  );

  test('a copy that has left the session is downloaded again', () async {
    state.dispose();
    state = make(pages: SessionPages(maxPages: 2));
    await state.navigateToItem(webLink('https://example.org/a'));
    await state.navigateToItem(webLink('https://example.org/next'));
    await state.navigateToItem(webLink('https://example.org/third'));
    await state.goBack();
    expect(web.asked.length, 3);
    await state.goBack();
    expect(state.currentTitle, 'Page A');
    expect(web.asked.length, 4);
  });

  test('the session holds a bounded number and size of copies', () {
    SessionPage copy(String name, int paragraphs) => SessionPage(
      convertWebPage(
        page(name, paragraphs: paragraphs),
        Uri.parse('https://example.org/$name'),
      ),
    );
    Uri url(String name) => Uri.parse('https://example.org/$name');
    final few = SessionPages(maxPages: 2);
    few.put(url('a'), copy('a', 3));
    few.put(url('b'), copy('b', 3));
    expect(few[url('a#part')], isNotNull);
    few.put(url('c'), copy('c', 3));
    expect(few.length, 2);
    expect(few[url('b')], isNull);
    expect(few[url('a')], isNotNull);

    final small = SessionPages(maxSize: copy('a', 40).size + 100);
    small.put(url('a'), copy('a', 40));
    small.put(url('b'), copy('b', 3));
    expect(small.length, 1);
    expect(small[url('b')], isNotNull);
    // One page is kept whatever its size: it is the one being read.
    small.put(url('c'), copy('c', 200));
    expect(small.length, 1);
  });

  test(
    'a page that cannot be shown offers the browser, and nothing opens by itself',
    () async {
      await state.navigateToItem(webLink('https://example.org/a'));
      web.failure = const WebFetchException(
        WebFetchFailure.status,
        status: 403,
      );
      await state.navigateToItem(webLink('https://example.org/next'));
      expect(state.error, contains('403'));
      expect(state.browserFallback, Uri.parse('https://example.org/next'));
      expect(opened, isEmpty);
      expect(state.webPage!.page.title, 'Page A');
      expect(await state.openInBrowser(state.browserFallback!), isTrue);
      expect(opened.single, Uri.parse('https://example.org/next'));

      web.failure = null;
      await state.retry();
      expect(state.error, isNull);
      expect(state.browserFallback, isNull);
      expect(state.currentTitle, 'Page B');

      for (final (failure, words) in [
        (WebFetchFailure.notHtml, 'does not lead to a web page'),
        (WebFetchFailure.encoding, 'does not lead to a web page'),
        (WebFetchFailure.unreachable, 'Could not reach'),
        (WebFetchFailure.redirects, 'Could not reach'),
        (WebFetchFailure.timedOut, 'timed out'),
        (WebFetchFailure.tooLarge, 'size limit'),
      ]) {
        web.failure = WebFetchException(failure);
        await state.navigateToItem(webLink('https://example.org/third'));
        expect(state.error, contains(words), reason: failure.name);
        expect(state.browserFallback, isNotNull);
      }
      web.failure = null;
      web.pages['https://example.org/empty'] = '<html><body></body></html>';
      await state.navigateToItem(webLink('https://example.org/empty'));
      expect(state.error, contains('reading copy'));
      expect(state.browserFallback, Uri.parse('https://example.org/empty'));
      expect(opened.length, 1);
    },
  );

  test('Cancel stops the download and keeps the page before it', () async {
    await state.navigateToItem(webLink('https://example.org/a'));
    web.hold = Completer<void>();
    final loading = state.navigateToItem(webLink('https://example.org/next'));
    await Future<void>.delayed(Duration.zero);
    expect(state.isLoading, isTrue);
    state.cancelLoading();
    expect(web.requests.last.cancelled, isTrue);
    expect(state.isLoading, isFalse);
    web.hold!.complete();
    await loading;
    expect(state.currentTitle, 'Page A');
    expect(state.error, isNull);
    expect(state.canGoForward, isFalse);
  });

  test(
    'a page keeps where it was left, and a page opened anew has no place',
    () async {
      await state.navigateToItem(webLink('https://example.org/a'));
      expect(state.place, isNull);
      state.notePlace(state.pageId, offset: 120);
      await state.showWebView(WebPageView.links);
      expect(state.place, isNull);
      state.notePlace(state.pageId, offset: 40);
      state.notePlace(state.pageId, line: 2);
      // A view of a page that is gone has nothing to say about this one.
      state.notePlace(state.pageId - 1, offset: 999);
      state.notePlace(state.pageId, offset: 48);
      await state.navigateToItem(state.currentMenu![2]);
      expect(state.place, isNull);
      await state.goBack();
      expect(state.place!.offset, 48);
      expect(state.place!.line, 2);
      await state.goBack();
      expect(state.place!.offset, 120);
      expect(state.place!.line, isNull);
      await state.goForward();
      await state.reload();
      expect(state.place!.offset, 48);
    },
  );

  test('Save page keeps the copy, once, and again after Reload', () async {
    expect(await state.saveWebPage(), isNull);
    expect(saves, isEmpty);
    await state.navigateToItem(webLink('https://example.org/a'));
    expect(state.webPage!.saved, isFalse);
    expect(await state.saveWebPage(), isNull);
    final (id, saved) = saves.single;
    expect(pageIdPattern.hasMatch(id), isTrue);
    expect(checkedPage(saved), saved);
    expect(saved['url'], 'https://example.org/a');
    expect(saved['article'], state.currentContent);
    expect(state.webPage!.saved, isTrue);
    expect(await state.saveWebPage(), isNull);
    expect(saves.length, 1);

    // The other views are the same copy.
    await state.showWebView(WebPageView.links);
    expect(state.webPage!.saved, isTrue);

    web.pages['https://example.org/a'] = page('A again');
    await state.reload();
    expect(state.webPage!.saved, isFalse);
    expect(await state.saveWebPage(), isNull);
    expect(saves.length, 2);
    expect(saves.last.$1, id);
    expect(saves.last.$2['title'], 'Page A again');

    await state.navigateToItem(webLink('https://example.org/next'));
    await state.saveWebPage();
    expect(saves.last.$1, isNot(id));
  });

  test(
    'a page that could not be saved says why and can be tried again',
    () async {
      await state.navigateToItem(webLink('https://example.org/a'));
      saveFailure = 'The library contains 100 pages.';
      expect(await state.saveWebPage(), contains('100 pages'));
      expect(state.webPage!.saved, isFalse);
      saveFailure = null;
      expect(await state.saveWebPage(), isNull);
      expect(state.webPage!.saved, isTrue);
    },
  );

  test('a save under way takes no second request', () async {
    await state.navigateToItem(webLink('https://example.org/a'));
    saveHold = Completer<void>();
    final first = state.saveWebPage();
    expect(state.webPage!.saving, isTrue);
    expect(await state.saveWebPage(), isNull);
    expect(await state.saveWebPage(), isNull);
    saveHold!.complete();
    expect(await first, isNull);
    expect(saves.length, 1);
    expect(state.webPage!.saving, isFalse);
    expect(state.webPage!.saved, isTrue);

    // Nor does one that ends in a failure leave the button stuck.
    await state.navigateToItem(webLink('https://example.org/next'));
    saveHold = Completer<void>();
    saveFailure = 'No room';
    final failing = state.saveWebPage();
    saveHold!.complete();
    expect(await failing, contains('No room'));
    expect(state.webPage!.saving, isFalse);
    expect(state.webPage!.saved, isFalse);
  });

  test('a copy removed from the library can be saved again at once', () async {
    await state.navigateToItem(webLink('https://example.org/a'));
    await state.saveWebPage();
    final id = saves.single.$1;
    await state.navigateToItem(webLink('https://example.org/next'));
    await state.saveWebPage();
    state.savedPageRemoved('00000000-0000-4000-8000-000000000000');
    expect(state.webPage!.saved, isTrue);
    state.savedPageRemoved(id);
    expect(state.webPage!.saved, isTrue);
    await state.goBack();
    expect(state.webPage!.page.title, 'Page A');
    expect(state.webPage!.saved, isFalse);
    expect(await state.saveWebPage(), isNull);
    expect(saves.length, 3);
    expect(state.webPage!.saved, isTrue);
  });

  test('the saved copy is one the library serves', () async {
    final folder = await Directory.systemTemp.createTemp('gopher-save-test');
    addTearDown(() => folder.delete(recursive: true));
    final library = PageLibrary(folder.path);
    await library.load();
    state.dispose();
    state = AppState(
      client: MenuClient(const []),
      web: web,
      convert: (html, url) async => convertWebPage(html, url),
      savePage: library.save,
    );
    await state.navigateToItem(webLink('https://example.org/a'));
    expect(await state.saveWebPage(), isNull);
    final id = library.pages.keys.single;
    final again = PageLibrary(folder.path);
    await again.load();
    expect(again.unreadable, isEmpty);
    final menu = again.response('/page/$id');
    expect(menu, contains('iPage A\t'));
    expect(
      menu,
      contains('h[1] the next page\tURL:https://example.org/next\t'),
    );
    expect(
      again.response('/text/$id/article'),
      contains('Paragraph 0 of page A'),
    );
  });

  group('in the window', () {
    Future<void> show(WidgetTester tester, AppState state) async {
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
    }

    ScrollPosition list(WidgetTester tester, Type view) => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(view),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;

    testWidgets('Back shows a menu where it was left, on the link chosen', (
      tester,
    ) async {
      state.dispose();
      state = make(
        client: MenuClient([
          for (var i = 0; i < 80; i++)
            GopherItem.fromLine('1Folder $i\t/f$i\texample.org\t70'),
          webLink('https://example.org/a', 'The web link'),
          for (var i = 80; i < 120; i++)
            GopherItem.fromLine('1Folder $i\t/f$i\texample.org\t70'),
        ]),
      );
      await show(tester, state);
      await state.navigate('gopher://example.org/1menu');
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('The web link'),
        300,
        scrollable: find
            .descendant(
              of: find.byType(MenuView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      final left = list(tester, MenuView).pixels;
      expect(left, greaterThan(1000));

      await tester.tap(find.text('The web link'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Paragraph 0 of page A'), findsOneWidget);
      expect(find.text('Article'), findsOneWidget);
      expect(find.text('Original page'), findsOneWidget);
      expect(opened, isEmpty);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(list(tester, MenuView).pixels, closeTo(left, 1));
      final line = tester.element(find.text('The web link'));
      expect(Focus.of(line).hasPrimaryFocus, isTrue);
    });

    testWidgets('Back shows a text where it was left', (tester) async {
      web.pages['https://example.org/long'] = page('Long', paragraphs: 150);
      await show(tester, state);
      await state.navigateToItem(webLink('https://example.org/long'));
      await tester.pumpAndSettle();
      final text = list(tester, TextView);
      text.jumpTo(2345);
      await tester.pumpAndSettle();
      expect(text.pixels, 2345);

      await tester.tap(find.text('Links'));
      await tester.pumpAndSettle();
      expect(find.text('[1] the next page'), findsOneWidget);
      expect(list(tester, MenuView).pixels, 0);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(list(tester, TextView).pixels, closeTo(2345, 1));

      // Another text straight after a text starts at its own top.
      await tester.tap(find.text('Full page'));
      await tester.pumpAndSettle();
      expect(list(tester, TextView).pixels, 0);
    });

    testWidgets('Save page says it is saved and cannot be pressed twice', (
      tester,
    ) async {
      await show(tester, state);
      expect(find.text('Save page'), findsNothing);
      await state.navigateToItem(webLink('https://example.org/a'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save page'));
      await tester.pumpAndSettle();
      expect(saves.length, 1);
      expect(find.textContaining('Saved web pages'), findsOneWidget);
      expect(find.text('Save page'), findsNothing);
      final button = tester.widget<TextButton>(
        find.ancestor(
          of: find.text('Saved'),
          matching: find.bySubtype<TextButton>(),
        ),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('the button waits while the page is being saved', (
      tester,
    ) async {
      await show(tester, state);
      await state.navigateToItem(webLink('https://example.org/a'));
      await tester.pumpAndSettle();
      saveHold = Completer<void>();
      await tester.tap(find.text('Save page'));
      await tester.pump();
      TextButton button() => tester.widget<TextButton>(
        find.ancestor(
          of: find.text('Save page'),
          matching: find.bySubtype<TextButton>(),
        ),
      );
      expect(button().onPressed, isNull);
      await tester.tap(find.text('Save page'), warnIfMissed: false);
      await tester.pump();
      saveHold!.complete();
      await tester.pumpAndSettle();
      expect(saves.length, 1);
      expect(find.text('Saved'), findsOneWidget);
    });

    testWidgets('removing the copy in Saved web pages brings Save page back', (
      tester,
    ) async {
      await show(tester, state);
      await state.navigateToItem(webLink('https://example.org/a'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save page'));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsOneWidget);

      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => WebLibraryScreen(client: SavedClient(saves)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove saved copy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(saves, isEmpty);
      navigator.pop();
      await tester.pumpAndSettle();

      expect(find.text('Saved'), findsNothing);
      await tester.tap(find.text('Save page'));
      await tester.pumpAndSettle();
      expect(saves.length, 1);
    });

    testWidgets(
      'Original page and a failed page go to the browser when asked',
      (tester) async {
        await show(tester, state);
        await state.navigateToItem(webLink('https://example.org/a'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Original page'));
        await tester.pumpAndSettle();
        expect(opened, [Uri.parse('https://example.org/a')]);
        expect(state.webPage, isNotNull);

        web.failure = const WebFetchException(
          WebFetchFailure.status,
          status: 403,
        );
        await state.navigateToItem(webLink('https://example.org/next'));
        await tester.pumpAndSettle();
        expect(find.textContaining('403'), findsOneWidget);
        expect(opened.length, 1);
        await tester.tap(find.text('Open in browser'));
        await tester.pumpAndSettle();
        expect(opened.last, Uri.parse('https://example.org/next'));
      },
    );
  });
}
