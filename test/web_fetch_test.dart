import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_2_gopher/services/web_fetch.dart';
import 'package:ai_2_gopher/services/web_page.dart';
import 'package:flutter_test/flutter_test.dart';

// No Flutter test binding here: it answers every HTTP request itself.
void main() {
  late HttpServer server;
  late Uri base;
  final seen = <HttpRequest>[];
  final held = <HttpRequest>[];
  var fetcher = WebFetcher();

  void html(HttpRequest request, String body, {String? type}) {
    request.response.headers.set(
      HttpHeaders.contentTypeHeader,
      type ?? 'text/html; charset=utf-8',
    );
    request.response.add(utf8.encode(body));
    request.response.close();
  }

  setUp(() async {
    fetcher = WebFetcher();
    seen.clear();
    held.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}/');
    server.listen((request) {
      seen.add(request);
      final response = request.response;
      switch (request.uri.path) {
        case '/page':
          html(request, '<p>Grüße</p>');
        case '/moved':
          response.headers.set(HttpHeaders.locationHeader, 'page?x=1#part');
          response.statusCode = 302;
          response.close();
        case '/loop':
          response.headers.set(HttpHeaders.locationHeader, '/loop');
          response.statusCode = 301;
          response.close();
        case '/to-file':
          response.headers.set(
            HttpHeaders.locationHeader,
            'file:///etc/passwd',
          );
          response.statusCode = 302;
          response.close();
        case '/to-login':
          response.headers.set(
            HttpHeaders.locationHeader,
            'http://user:secret@127.0.0.1:${server.port}/page',
          );
          response.statusCode = 302;
          response.close();
        case '/nowhere':
          response.statusCode = 302;
          response.close();
        case '/pdf':
          response.headers.set(
            HttpHeaders.contentTypeHeader,
            'application/pdf',
          );
          response.add(List.filled(2000, 37));
          response.close();
        case '/untyped':
          response.headers.removeAll(HttpHeaders.contentTypeHeader);
          response.add(utf8.encode('<p>Untyped</p>'));
          response.close();
        case '/xhtml':
          html(request, '<p>X</p>', type: 'application/xhtml+xml');
        case '/large':
          html(request, '<p>${'a' * 5000}</p>');
        case '/endless':
          response.headers.set(HttpHeaders.contentTypeHeader, 'text/html');
          response.bufferOutput = false;
          Timer.periodic(const Duration(milliseconds: 5), (timer) {
            try {
              response.add(List.filled(1000, 97));
            } catch (_) {
              timer.cancel();
            }
          });
        case '/forbidden':
          response.statusCode = 403;
          html(request, '<p>No</p>');
        case '/latin':
          response.headers.set(
            HttpHeaders.contentTypeHeader,
            'text/html; charset=ISO-8859-1',
          );
          response.add([0x3c, 0x70, 0x3e, 0xfc, 0x80, 0x96]);
          response.close();
        case '/cyrillic':
          response.headers.set(
            HttpHeaders.contentTypeHeader,
            'text/html; charset=windows-1251',
          );
          response.add([0xcf, 0xf0]);
          response.close();
        case '/silent':
          held.add(request);
      }
    });
  });

  tearDown(() async {
    for (final request in held) {
      request.response.close().catchError((Object _) {});
    }
    await server.close(force: true);
  });

  Future<WebFetchFailure> failure(String path, {WebRequest? request}) async {
    try {
      await fetcher.fetch(base.resolve(path), request: request);
    } on WebFetchException catch (error) {
      return error.failure;
    }
    fail('$path was downloaded');
  }

  test('downloads a page and says where it came from', () async {
    final page = await fetcher.fetch(base.resolve('page#top'));
    expect(page.html, '<p>Grüße</p>');
    expect(page.url, base.resolve('page'));
    expect(seen.single.headers.value('cookie'), isNull);
    expect(seen.single.headers.value('authorization'), isNull);
    expect(seen.single.headers.value('user-agent'), 'AI-2-Gopher');
    expect(seen.single.headers.value('accept-language'), isNull);
  });

  test('asks for the language of the app', () async {
    fetcher = WebFetcher(language: 'de');
    await fetcher.fetch(base.resolve('page'));
    expect(seen.single.headers.value('accept-language'), 'de');
  });

  test('follows a redirect, and links are relative to where it led', () async {
    final page = await fetcher.fetch(base.resolve('moved'));
    expect(page.url, base.resolve('page?x=1'));
    expect(seen.length, 2);
  });

  test('stops after the allowed number of redirects', () async {
    expect(await failure('loop'), WebFetchFailure.redirects);
    expect(seen.length, 6);
  });

  test('a redirect cannot leave the web or carry a login', () async {
    expect(await failure('to-file'), WebFetchFailure.notWeb);
    expect(await failure('to-login'), WebFetchFailure.notWeb);
    expect(seen.length, 2);
    expect(await failure('nowhere'), WebFetchFailure.status);
  });

  test('only web addresses are downloaded', () async {
    for (final url in [
      'gopher://example.org/1',
      'file:///etc/passwd',
      'https://user:secret@example.org/',
    ]) {
      await expectLater(
        fetcher.fetch(Uri.parse(url)),
        throwsA(
          isA<WebFetchException>().having(
            (e) => e.failure,
            'failure',
            WebFetchFailure.notWeb,
          ),
        ),
      );
    }
    expect(seen, isEmpty);
  });

  test('what is not HTML is not downloaded', () async {
    expect(await failure('pdf'), WebFetchFailure.notHtml);
    expect((await fetcher.fetch(base.resolve('xhtml'))).html, '<p>X</p>');
    expect(
      (await fetcher.fetch(base.resolve('untyped'))).html,
      '<p>Untyped</p>',
    );
  });

  test('a page over the size limit is refused, announced or not', () async {
    fetcher = WebFetcher(maxBytes: 4000);
    expect(await failure('large'), WebFetchFailure.tooLarge);
    expect(await failure('endless'), WebFetchFailure.tooLarge);
  });

  test('an error answer keeps its status', () async {
    try {
      await fetcher.fetch(base.resolve('forbidden'));
      fail('downloaded');
    } on WebFetchException catch (error) {
      expect(error.failure, WebFetchFailure.status);
      expect(error.status, 403);
    }
  });

  test('a site that stays silent ends at the time limit', () async {
    fetcher = WebFetcher(timeout: const Duration(milliseconds: 300));
    final watch = Stopwatch()..start();
    expect(await failure('silent'), WebFetchFailure.timedOut);
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('nothing listens at the address', () async {
    final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = free.port;
    await free.close();
    await expectLater(
      fetcher.fetch(Uri.parse('http://127.0.0.1:$port/')),
      throwsA(
        isA<WebFetchException>().having(
          (e) => e.failure,
          'failure',
          WebFetchFailure.unreachable,
        ),
      ),
    );
  });

  test('a download can be stopped, before and while it runs', () async {
    final early = WebRequest()..cancel();
    expect(await failure('page', request: early), WebFetchFailure.cancelled);
    expect(seen, isEmpty);

    final request = WebRequest();
    final result = failure('silent', request: request);
    while (held.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    request.cancel();
    expect(await result, WebFetchFailure.cancelled);
  });

  test('reads the encodings of western pages', () async {
    expect((await fetcher.fetch(base.resolve('latin'))).html, '<p>ü€–');
    expect(await failure('cyrillic'), WebFetchFailure.encoding);
    Uint8List bytes(List<int> values) => Uint8List.fromList(values);
    expect(decodeHtml(bytes([0xef, 0xbb, 0xbf, 0xc3, 0xbc])), 'ü');
    expect(decodeHtml(bytes([0xc3, 0xbc])), 'ü');
    expect(decodeHtml(bytes([0xfc])), 'ü');
    expect(
      decodeHtml(bytes([...latin1.encode('<meta charset="latin1">'), 0xdf])),
      '<meta charset="latin1">ß',
    );
    expect(
      decodeHtml(
        bytes([
          ...latin1.encode(
            '<meta http-equiv="Content-Type" '
            'content="text/html; charset=utf-8">',
          ),
          0xc3,
          0x9f,
        ]),
      ),
      endsWith('ß'),
    );
    expect(
      () => decodeHtml(bytes(latin1.encode('<meta charset="shift_jis">'))),
      throwsA(isA<WebFetchException>()),
    );
    expect(
      () => decodeHtml(bytes([0xff, 0xfe, 0x41, 0x00])),
      throwsA(isA<WebFetchException>()),
    );
  });

  test('a name with letters outside ASCII is sent as a browser sends it', () {
    expect(safeWebUrl('https://bücher.de/'), 'https://xn--bcher-kva.de/');
    expect(
      safeWebUrl('https://www.Bücher.de/a?b=ü'),
      'https://www.xn--bcher-kva.de/a?b=%C3%BC',
    );
    expect(
      safeWebUrl('http://münchen.example/'),
      'http://xn--mnchen-3ya.example/',
    );
    expect(safeWebUrl('https://例え.jp/'), 'https://xn--r8jz45g.jp/');
    expect(safeWebUrl('https://b%C3%BCcher.de/'), 'https://xn--bcher-kva.de/');
    expect(
      safeWebUrl('https://xn--bcher-kva.de/'),
      'https://xn--bcher-kva.de/',
    );
    expect(safeWebUrl('https://example.org/'), 'https://example.org/');
    expect(safeWebUrl('http://[::1]:8080/'), 'http://[::1]:8080/');
    expect(safeWebUrl('https://a%2Fb.example/'), isNull);
  });
}
