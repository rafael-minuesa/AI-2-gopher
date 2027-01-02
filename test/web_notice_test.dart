import 'package:ai_2_gopher/l10n/l10n.dart';
import 'package:ai_2_gopher/models/gopher_item.dart';
import 'package:ai_2_gopher/screens/home_screen.dart';
import 'package:ai_2_gopher/services/app_state.dart';
import 'package:ai_2_gopher/services/gopher_client.dart';
import 'package:ai_2_gopher/services/speech.dart';
import 'package:ai_2_gopher/services/web_fetch.dart';
import 'package:ai_2_gopher/services/web_notice.dart';
import 'package:ai_2_gopher/services/web_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const words =
    'It has enough words to count as the text of an article, and then a few '
    'more words to be sure of it.';

String article(String name, {int paragraphs = 4, String more = ''}) =>
    '<html><head><title>Page $name</title><script src="a.js"></script></head>'
    '<body><article><h1>Page $name</h1>'
    '${[for (var i = 0; i < paragraphs; i++) '<p>Paragraph $i of $name. $words</p>'].join()}'
    '$more</article></body></html>';

const shell =
    '<html><head><title>App</title></head><body><div id="root"></div>'
    '<noscript>You need to enable JavaScript to run this app.</noscript>'
    '<script src="/static/main.js"></script></body></html>';

const signInForm =
    '<html><head><title>Sign in</title></head><body><h1>Members</h1>'
    '<p>Sign in to go on reading.</p><form><input type="text" name="user">'
    '<input name="pass" type="password"><button>Sign in</button></form>'
    '</body></html>';

class FakeWeb extends WebFetcher {
  final pages = <String, String>{};
  final leads = <String, String>{};
  final asked = <Uri>[];
  WebFetchException? failure;

  @override
  Future<WebDownload> fetch(Uri url, {WebRequest? request}) async {
    asked.add(url);
    if (failure != null) throw failure!;
    final arrived = leads['$url'] ?? '$url';
    final html = pages[arrived];
    if (html == null) {
      throw const WebFetchException(WebFetchFailure.status, status: 404);
    }
    return WebDownload(html, Uri.parse(arrived));
  }
}

class NoClient extends GopherClient {}

GopherItem webLink(String url) =>
    GopherItem.fromLine('hA web link\tURL:$url\t127.0.0.1\t7070');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeWeb web;
  late List<Uri> opened;
  late AppState state;
  late List<String> said;
  final deliver = Speech.deliver;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    opened = [];
    said = [];
    Speech.deliver = (message, assertive) async => said.add(message);
    web = FakeWeb()
      ..pages['https://example.org/a'] = article('A')
      ..pages['https://example.org/app'] = shell
      ..pages['https://example.org/members'] = signInForm
      ..pages['https://example.org/account/login'] = article('Login')
      ..leads['https://example.org/private'] =
          'https://example.org/account/login';
    state = AppState(
      client: NoClient(),
      web: web,
      convert: (html, url) async => convertWebPage(html, url),
      openUrl: (uri) async {
        opened.add(uri);
        return true;
      },
    );
  });
  tearDown(() {
    state.dispose();
    Speech.deliver = deliver;
    localeOverride = null;
  });

  group('which pages get a notice', () {
    WebNoticeReason? of(String html, {String? arrived, String? asked}) {
      final to = Uri.parse(arrived ?? 'https://example.org/page');
      return noticeForPage(
        html,
        Uri.parse(asked ?? '$to'),
        convertWebPage(html, to),
      )?.reason;
    }

    test('a page to read gets none, scripts and all', () {
      expect(of(article('A')), isNull);
      // Short, and nothing on it runs.
      expect(
        of('<html><body><h1>Example Domain</h1><p>Short.</p></body></html>'),
        isNull,
      );
      // Short, with a script, and all there: example.org is such a page.
      expect(
        of(
          '<html><body><p>This domain is for use in documentation examples '
          'without needing permission. This is not a service.</p>'
          '<script src=/s.js></script></body></html>',
        ),
        isNull,
      );
      // A long article with a sign-in box in its margin is still an article.
      expect(
        of(
          article(
            'B',
            paragraphs: 20,
            more: '<form><input type="password"></form>',
          ),
        ),
        isNull,
      );
      // Its own address says login, and that is what was asked for.
      expect(of(article('C'), arrived: 'https://example.org/login'), isNull);
    });

    test('a page whose text scripts would make needs JavaScript', () {
      expect(
        of(
          '<html><body><div id="app"><p>Welcome to the dashboard of this '
          'application, please wait.</p></div><noscript>Enable JavaScript.'
          '</noscript><script src="app.js"></script></body></html>',
        ),
        WebNoticeReason.needsJavaScript,
      );
      expect(
        of('<html><body><p>Loading</p><script>render()</script></body></html>'),
        WebNoticeReason.needsJavaScript,
      );
      expect(
        noticeForConversion(
          const WebPageException(WebPageFailure.noText),
          shell,
          Uri.parse('https://example.org/app'),
        )!.reason,
        WebNoticeReason.needsJavaScript,
      );
      expect(
        noticeForConversion(
          const WebPageException(WebPageFailure.noText),
          '<html><body></body></html>',
          Uri.parse('https://example.org/empty'),
        )!.reason,
        WebNoticeReason.noReadingCopy,
      );
    });

    test('a sign-in form, or being sent to one, is a sign-in', () {
      expect(of(signInForm), WebNoticeReason.signIn);
      expect(
        of(
          article('Login'),
          arrived: 'https://example.org/account/login',
          asked: 'https://example.org/private',
        ),
        WebNoticeReason.signIn,
      );
      expect(
        of(
          article(
            'D',
            paragraphs: 20,
            more: '<form><input type=password></form>',
          ),
          arrived: 'https://example.org/sign-in',
        ),
        WebNoticeReason.signIn,
      );
    });

    test('a refusal is not a sign-in, and each failure has its reason', () {
      WebNoticeReason? of(WebFetchFailure failure, [int? status]) =>
          noticeForDownload(
            WebFetchException(failure, status: status),
            Uri.parse('https://example.org/'),
          )?.reason;
      expect(of(WebFetchFailure.status, 403), WebNoticeReason.blocked);
      expect(of(WebFetchFailure.status, 429), WebNoticeReason.blocked);
      expect(of(WebFetchFailure.status, 401), WebNoticeReason.signIn);
      expect(of(WebFetchFailure.status, 404), WebNoticeReason.siteError);
      expect(of(WebFetchFailure.status, 500), WebNoticeReason.siteError);
      expect(of(WebFetchFailure.unreachable), WebNoticeReason.unreachable);
      expect(of(WebFetchFailure.redirects), WebNoticeReason.unreachable);
      expect(of(WebFetchFailure.timedOut), WebNoticeReason.timedOut);
      expect(of(WebFetchFailure.notHtml), WebNoticeReason.notAPage);
      expect(of(WebFetchFailure.encoding), WebNoticeReason.notAPage);
      expect(of(WebFetchFailure.tooLarge), WebNoticeReason.tooLarge);
      expect(of(WebFetchFailure.notWeb), isNull);
      expect(of(WebFetchFailure.cancelled), isNull);
    });
  });

  test('a notice is a page: Back returns to the copy before it', () async {
    await state.navigateToItem(webLink('https://example.org/a'));
    web.failure = const WebFetchException(WebFetchFailure.status, status: 403);
    await state.navigateToItem(webLink('https://example.org/refused'));
    expect(state.error, isNull);
    expect(state.webNotice!.reason, WebNoticeReason.blocked);
    expect(state.webNotice!.url, Uri.parse('https://example.org/refused'));
    expect(state.webPage, isNull);
    expect(state.currentContent, isNull);
    expect(opened, isEmpty);
    expect(state.history, isEmpty);

    await state.goBack();
    expect(state.webNotice, isNull);
    expect(state.webPage!.page.title, 'Page A');
    // Forward shows the notice again without asking the site again.
    final asked = web.asked.length;
    await state.goForward();
    expect(state.webNotice!.reason, WebNoticeReason.blocked);
    expect(web.asked.length, asked);

    // Try again asks the site, and shows the page once it is there.
    web.failure = null;
    web.pages['https://example.org/refused'] = article('Now allowed');
    await state.reload();
    expect(web.asked.length, asked + 1);
    expect(state.webNotice, isNull);
    expect(state.currentTitle, 'Page Now allowed');
    await state.goBack();
    await state.goForward();
    expect(state.webNotice, isNull);
  });

  test('what was read of a page with a notice can be shown', () async {
    await state.navigateToItem(webLink('https://example.org/a'));
    await state.navigateToItem(webLink('https://example.org/private'));
    expect(state.webNotice!.reason, WebNoticeReason.signIn);
    expect(state.webNotice!.recovered, isNotNull);
    await state.readRecovered();
    expect(state.webNotice, isNull);
    expect(state.currentContent, contains('Paragraph 0 of Login'));
    expect(web.asked.length, 2);
    await state.goBack();
    expect(state.currentTitle, 'Page A');
    await state.goForward();
    expect(state.currentContent, contains('Paragraph 0 of Login'));

    await state.navigateToItem(webLink('https://example.org/app'));
    expect(state.webNotice!.reason, WebNoticeReason.needsJavaScript);
    expect(state.webNotice!.recovered, isNull);
    await state.readRecovered();
    expect(state.webNotice, isNotNull);
  });

  group('in the window', () {
    Future<void> show(WidgetTester tester) => tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          locale: localeOverride,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const HomeScreen(),
        ),
      ),
    );

    for (final (code, reason, open, again) in [
      (
        'en',
        'This page builds its text with JavaScript',
        'Open in browser',
        'Try again',
      ),
      (
        'de',
        'Diese Seite baut ihren Text mit JavaScript auf',
        'Im Browser öffnen',
        'Erneut versuchen',
      ),
      (
        'es',
        'Esta página genera su texto con JavaScript',
        'Abrir en el navegador',
        'Intentar de nuevo',
      ),
    ]) {
      testWidgets('$code: the reason is said once, the browser is first, and '
          'nothing opens by itself', (tester) async {
        localeOverride = Locale(code);
        await show(tester);
        await state.navigateToItem(webLink('https://example.org/a'));
        await tester.pumpAndSettle();
        await state.navigateToItem(webLink('https://example.org/app'));
        await tester.pumpAndSettle();

        expect(find.textContaining(reason), findsOneWidget);
        expect(opened, isEmpty);
        // The focus is on the browser button before the reason is said.
        final button = tester.element(find.text(open));
        expect(Focus.of(button).hasPrimaryFocus, isTrue);
        expect(said, isEmpty);
        await tester.pump(const Duration(milliseconds: 700));
        expect(said.length, 1);
        expect(said.single, contains(reason));
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(said.length, 1);

        // Enter opens the browser, and only then.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(opened, [Uri.parse('https://example.org/app')]);
        expect(state.webNotice, isNotNull);

        // Back returns to the copy the link was on.
        await state.goBack();
        await tester.pumpAndSettle();
        expect(find.textContaining('Paragraph 0 of A'), findsOneWidget);
        expect(find.text(open), findsNothing);
        expect(said.length, 1);

        // Try again asks the site again.
        await state.goForward();
        await tester.pumpAndSettle();
        final asked = web.asked.length;
        await tester.tap(find.text(again));
        await tester.pumpAndSettle();
        expect(web.asked.length, asked + 1);
      });
    }

    testWidgets('what was read stays within reach of the keyboard', (
      tester,
    ) async {
      await show(tester);
      await state.navigateToItem(webLink('https://example.org/members'));
      await tester.pumpAndSettle();
      expect(find.textContaining('asks you to sign in'), findsOneWidget);
      expect(
        Focus.of(tester.element(find.text('Open in browser'))).hasPrimaryFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        Focus.of(
          tester.element(find.text('Show what Gopher could read')),
        ).hasPrimaryFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.textContaining('Sign in to go on reading.'), findsOneWidget);
      expect(find.text('Article'), findsOneWidget);
      expect(opened, isEmpty);
    });

    testWidgets('a refusal says so, and does not speak of signing in', (
      tester,
    ) async {
      web.failure = const WebFetchException(
        WebFetchFailure.status,
        status: 403,
      );
      await show(tester);
      await state.navigateToItem(webLink('https://example.org/a'));
      await tester.pumpAndSettle();
      expect(
        find.text('This site did not allow Gopher to read this page.'),
        findsOneWidget,
      );
      expect(find.textContaining('sign in'), findsNothing);
      expect(find.text('Show what Gopher could read'), findsNothing);
    });
  });
}
