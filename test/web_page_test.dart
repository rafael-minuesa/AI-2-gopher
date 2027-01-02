import 'dart:convert';
import 'dart:io';

import 'package:ai_2_gopher/companion/library.dart' show checkedPage;
import 'package:ai_2_gopher/services/web_page.dart';
import 'package:flutter_test/flutter_test.dart';

final fixtureUrl = Uri.parse('https://fixture.test/guides/article');

/// A page of the extension's own tests, without its style sheets, as
/// `extension/scripts/reading-copies.mjs` gives it to the extension.
String fixture(String name) => File('extension/test/fixtures/$name.html')
    .readAsStringSync()
    .replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), '');

String expected(String file) => File('test/web_page/$file').readAsStringSync();

WebPage convert(String html, [String url = 'https://fixture.test/a']) =>
    convertWebPage(html, Uri.parse(url));

Matcher fails(WebPageFailure failure) => throwsA(
  isA<WebPageException>().having((e) => e.failure, 'failure', failure),
);

void main() {
  group('the same reading copy as the extension', () {
    for (final name in ['article', 'directory', 'rtl']) {
      test(name, () {
        final page = convertWebPage(fixture(name), fixtureUrl);
        final theirs = jsonDecode(expected('$name.json')) as Map;
        expect(page.url, theirs['url']);
        expect(page.title, theirs['title']);
        expect(page.byline, theirs['byline']);
        expect(page.lang, theirs['lang']);
        expect(page.rtl, theirs['dir'] == 'rtl');
        expect(page.fallback, theirs['fallback']);
        expect(page.notices, theirs['notices']);
        expect([
          for (final link in page.links)
            {'id': link.id, 'url': link.url, 'label': link.label},
        ], theirs['links']);
        expect(page.article.map((b) => b.kind.name), theirs['article']);
        expect(page.page.map((b) => b.kind.name), theirs['page']);
        for (final view in WebPageView.values) {
          expect(
            page.plainText(view),
            expected('$name.${view.name}.txt'),
            reason: '${view.name} view',
          );
        }
      });
    }
  });

  test('what is hidden, scripted or typed into a form stays out', () {
    final page = convert('''
<html><head><title>Safe</title><script>var a = "SCRIPT TEXT";</script></head>
<body><p>Readable text.</p>
<p hidden>HIDDEN ATTRIBUTE</p><div aria-hidden="true">ARIA HIDDEN</div>
<div inert>INERT PART</div><div contenteditable>EDITABLE PART</div>
<div style="display: none">NOT DISPLAYED</div>
<div style="color:red; VISIBILITY:hidden">NOT VISIBLE</div>
<div style="opacity:0">TRANSPARENT</div>
<div style="content-visibility: hidden !important">NOT RENDERED</div>
<div style="opacity:0.5">Half visible.</div>
<form><input name="remove" value="INPUT VALUE"><textarea>FORM TEXT</textarea>
<button>BUTTON</button></form><noscript>NOSCRIPT TEXT</noscript>
<template>TEMPLATE TEXT</template><svg><title>SVG TITLE</title></svg>
</body></html>''');
    final text =
        page.plainText(WebPageView.page) + jsonEncode(page.toSavedPage());
    expect(text, contains('Readable text.'));
    expect(text, contains('Half visible.'));
    for (final secret in [
      'SCRIPT TEXT', 'HIDDEN ATTRIBUTE', 'ARIA HIDDEN', 'INERT PART', //
      'EDITABLE PART', 'NOT DISPLAYED', 'NOT VISIBLE', 'TRANSPARENT',
      'NOT RENDERED', 'INPUT VALUE', 'FORM TEXT', 'BUTTON', 'NOSCRIPT TEXT',
      'TEMPLATE TEXT', 'SVG TITLE',
    ]) {
      expect(text, isNot(contains(secret)), reason: secret);
    }
  });

  test('links resolve against the page or its base, once each', () {
    final page = convert(
      '''
<html><head><title>Links</title><base href="/docs/"></head><body>
<p><a href="one">One</a> <a href="./one#part">One again</a>
<a href="../two?x=1">Two</a> <a href="//other.test">Other</a>
<a href="HTTPS://Example.ORG:443/a/../b">Example</a>
<a href="one">One, repeated</a>
<a href="gopher://gopher.test/1/menu">Menu</a>
<a href="javascript:alert(1)">Script</a> <a href="data:text/html,x">Data</a>
<a href="mailto:a@example.org">Mail</a>
<a href="https://user:password@example.org/">Login</a>
<a href="gopher://gopher.test/1/menu?query">Query</a>
<a href=" https://spaced.test/a b ">Spaced</a></p></body></html>''',
      'https://fixture.test/guides/article',
    );
    expect(page.links.map((link) => link.url), [
      'https://fixture.test/docs/one',
      'https://fixture.test/docs/one#part',
      'https://fixture.test/two?x=1',
      'https://other.test/',
      'https://example.org/b',
      'gopher://gopher.test/1/menu',
      'https://spaced.test/a%20b',
    ]);
    expect(page.links.map((link) => link.id), [1, 2, 3, 4, 5, 6, 7]);
    final text = page.plainText();
    expect(text, contains('One [1] One again [2] Two [3]'));
    expect(text, contains('One, repeated [1]'));
    // A link that cannot be kept stays as its words.
    expect(text, contains('Script Data Mail Login Query'));
  });

  test('an address is kept only in a form the saved pages accept', () {
    expect(safeWebUrl('https://example.org'), 'https://example.org/');
    expect(
      safeWebUrl('/next', Uri.parse('https://example.org/current')),
      'https://example.org/next',
    );
    expect(safeWebUrl('javascript:alert(1)'), isNull);
    expect(safeWebUrl('https://user:password@example.org/'), isNull);
    expect(safeWebUrl('file:///etc/passwd'), isNull);
    expect(safeWebUrl('https:///path'), isNull);
    expect(safeWebUrl('relative/path'), isNull);
    expect(safeWebUrl('https://example.org/${'a' * 4100}'), isNull);
    expect(safeWebUrl('http://[::1'), isNull);
    expect(safeWebUrl(null), isNull);
  });

  test('a reading copy is a page the library accepts', () {
    for (final name in ['article', 'directory', 'rtl']) {
      final page = convertWebPage(
        fixture(name),
        fixtureUrl,
        capturedAt: DateTime.utc(2027, 1, 2, 12),
      );
      final saved = page.toSavedPage();
      expect(checkedPage(saved), saved);
      expect(saved['capturedAt'], '2027-01-02T12:00:00.000Z');
      expect(saved['article'], page.plainText());
    }
  });

  test('paragraphs inside a quote or a table cell stay apart', () {
    final text = convert(
      '<html><head><title>Nested blocks</title></head><body>'
      '<blockquote><p>First quote.</p><p>Second quote.</p></blockquote>'
      '<table><tr><td><p>First cell.</p><p>Second cell.</p></td></tr></table>'
      '</body></html>',
    ).plainText(WebPageView.page);
    expect(text, contains('> First quote.\n> Second quote.'));
    expect(text, contains('First cell.\nSecond cell.'));
  });

  test('a table lists its header rows first and its footer rows last', () {
    final text = convert(
      '<html><head><title>Table</title></head><body><table>'
      '<tfoot><tr><td>Total</td><td>3</td></tr></tfoot>'
      '<tbody><tr><td>One</td><td>1</td></tr><tr><td>Two</td><td>2</td></tr>'
      '</tbody><thead><tr><th>Name</th><th>Count</th></tr></thead>'
      '</table></body></html>',
    ).plainText(WebPageView.page);
    expect(text, contains('Name\tCount\nOne\t1\nTwo\t2\nTotal\t3'));
  });

  test('a page without a title is named after its heading, then its host', () {
    expect(
      convert('<body><h1>Only a heading</h1><p>Text.</p>').title,
      'Only a heading',
    );
    expect(
      convert('<p>Text alone.</p>', 'https://host.test/x').title,
      'host.test',
    );
  });

  group('pages that cannot be converted', () {
    test('an address that is not a web address', () {
      expect(
        () => convertWebPage('<p>Text</p>', Uri.parse('file:///secret')),
        fails(WebPageFailure.notWeb),
      );
      expect(
        () => convertWebPage('<p>Text</p>', Uri.parse('gopher://host.test/')),
        fails(WebPageFailure.notWeb),
      );
    });

    test('a page of nothing but a form', () {
      expect(
        () => convert('<html><body><form><input value="x"></form></body>'),
        fails(WebPageFailure.noText),
      );
      expect(() => convert(''), fails(WebPageFailure.noText));
    });

    test('a page of more than 50,000 elements', () {
      expect(
        () => convert('<body>${'<span>x</span>' * 50001}<p>Text.</p>'),
        fails(WebPageFailure.tooLarge),
      );
    });
  });

  group('large and broken pages', () {
    test('a long page is cut short and says so', () {
      final page = convert(
        '<html><head><title>Long</title></head><body><main>'
        '<p>words ${'a' * 240000}</p><p>Later</p></main></body></html>',
      );
      expect(page.notices, [
        'Some content was shortened because this page is large.',
      ]);
      expect(page.plainText(), contains('Note: ${page.notices.single}'));
      expect(jsonEncode(page.toSavedPage()).length, lessThan(1800000));
    });

    test('one oversized paragraph keeps its beginning', () {
      final page = convert(
        '<html><head><title>Long paragraph</title></head><body>'
        '<p>The beginning matters. ${'text ' * 60000}</p></body></html>',
      );
      expect(page.notices, isNotEmpty);
      expect(page.plainText(), contains('The beginning matters'));
      expect(page.plainText(), contains('…'));
    });

    test('a page of many blocks stops at the limit', () {
      final page = convert('<body>${'<p>x</p>' * 6000}</body>');
      expect(page.page.length, 4500);
      expect(page.notices, isNotEmpty);
    });

    test('a table of many rows keeps the first two hundred', () {
      final page = convert(
        '<body><table>${'<tr><td>Cell</td></tr>' * 300}</table></body>',
      );
      expect(page.page.single.rows, hasLength(200));
      expect(page.notices, isNotEmpty);
    });

    test('markup that is not well formed still gives its text', () {
      final page = convert(
        '<<<>>><p <a href="x">unclosed <table><tr><p>Loose text'
        '<b><i>crossed</b></i>\u0000${'</div></span>' * 500}<p>Last words.',
      );
      final text = page.plainText(WebPageView.page);
      expect(text, contains('unclosed'));
      expect(text, contains('Loose text'));
      expect(text, contains('Last words.'));
    });

    test('lower-case XHTML keeps its structure and drops its form', () {
      final page = convert(
        '<html xmlns="http://www.w3.org/1999/xhtml"><head>'
        '<title>XHTML reading</title></head><body><main><h1>Reading</h1>'
        '<p>Visible paragraph.</p><form><textarea>PRIVATE FORM</textarea>'
        '</form><pre>  keep indentation</pre></main></body></html>',
      );
      final text = page.plainText(WebPageView.page);
      expect(text, isNot(contains('PRIVATE FORM')));
      expect(text, contains('Visible paragraph.'));
      expect(text, contains('  keep indentation'));
      expect(page.page.first.kind, WebBlockKind.heading);
    });
  });

  group('in the background', () {
    test('a page converts to the same reading copy', () async {
      final page = await convertWebPageInBackground(
        fixture('article'),
        fixtureUrl,
      );
      expect(page.plainText(), expected('article.article.txt'));
      expect(page.links, hasLength(6));
    });

    test('a failure arrives as the same failure', () async {
      await expectLater(
        convertWebPageInBackground('<form></form>', fixtureUrl),
        fails(WebPageFailure.noText),
      );
    });

    test('markup nested 20,000 deep is stopped at the time limit', () async {
      final html = '<body>${'<div>' * 20000}<p>Deep text.</p>';
      final watch = Stopwatch()..start();
      await expectLater(
        convertWebPageInBackground(
          html,
          fixtureUrl,
          limit: const Duration(seconds: 1),
        ),
        fails(WebPageFailure.timedOut),
      );
      // The work is ended, not left running behind a timeout.
      expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
    });

    test('markup too deep to walk fails and does not crash', () async {
      final html = '<body>${'<div>' * 6000}<p>Deep text.</p>';
      WebPage? page;
      WebPageFailure? failure;
      try {
        page = await convertWebPageInBackground(
          html,
          fixtureUrl,
          limit: const Duration(seconds: 60),
        );
      } on WebPageException catch (error) {
        failure = error.failure;
      }
      expect(
        page?.plainText(WebPageView.page).contains('Deep text.') ??
            failure == WebPageFailure.failed,
        isTrue,
      );
    });
  });
}
