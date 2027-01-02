import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'web_page.dart';

/// Why a web page could not be downloaded. The app chooses the words.
enum WebFetchFailure {
  /// The address, or one a redirect led to, is not an ordinary web address.
  notWeb,

  /// No connection, or it broke.
  unreachable,

  /// Not finished in the time allowed.
  timedOut,

  /// The site answered with an error. [WebFetchException.status] has it.
  status,

  /// What the address holds is not an HTML page: a PDF, a picture, a download.
  notHtml,

  /// More bytes than a page may have.
  tooLarge,

  /// One redirect after another, past the limit.
  redirects,

  /// Text in an encoding this app does not read.
  encoding,

  /// Stopped by the person.
  cancelled,
}

class WebFetchException implements Exception {
  final WebFetchFailure failure;
  final int? status;
  const WebFetchException(this.failure, {this.status});
  @override
  String toString() =>
      'WebFetchException(${failure.name}${status == null ? '' : ' $status'})';
}

/// A page as downloaded: its HTML, and the address it came from in the end,
/// which is the one its links are relative to.
class WebDownload {
  final String html;
  final Uri url;
  const WebDownload(this.html, this.url);
}

/// Owns a download so navigation can stop one nobody waits for.
class WebRequest {
  HttpClient? _client;
  bool _cancelled = false;

  bool get cancelled => _cancelled;

  void _attach(HttpClient client) {
    if (_cancelled) {
      client.close(force: true);
      throw const WebFetchException(WebFetchFailure.cancelled);
    }
    _client = client;
  }

  void cancel() {
    _cancelled = true;
    _client?.close(force: true);
  }
}

/// Downloads one HTML page and nothing it refers to. It sends no cookies and
/// no login, and keeps none, so every site sees a first visit.
class WebFetcher {
  /// For the whole download, redirects included.
  final Duration timeout;
  final int maxBytes;
  final int maxRedirects;

  /// The language to ask the site for, as in en or de.
  final String? language;
  final HttpClient Function() _newClient;

  WebFetcher({
    this.timeout = const Duration(seconds: 30),
    this.maxBytes = 8 * 1024 * 1024,
    this.maxRedirects = 5,
    this.language,
    HttpClient Function()? newClient,
  }) : _newClient = newClient ?? HttpClient.new;

  Future<WebDownload> fetch(Uri url, {WebRequest? request}) async {
    final owner = request ?? WebRequest();
    final client = _newClient()
      ..connectionTimeout = timeout
      ..userAgent = 'AI-2-Gopher'
      ..autoUncompress = true;
    WebFetchException stopped(WebFetchFailure failure) => WebFetchException(
      owner.cancelled ? WebFetchFailure.cancelled : failure,
    );
    try {
      owner._attach(client);
      return await _follow(client, url).timeout(timeout);
    } on TimeoutException {
      throw stopped(WebFetchFailure.timedOut);
    } on WebFetchException catch (error) {
      if (owner.cancelled) throw stopped(error.failure);
      rethrow;
    } on IOException {
      // No connection, a certificate that does not hold, a broken answer.
      throw stopped(WebFetchFailure.unreachable);
    } on ArgumentError {
      throw stopped(WebFetchFailure.notWeb);
    } on FormatException {
      throw stopped(WebFetchFailure.notWeb);
    } on StateError {
      // The client was closed under a request: cancelled, or out of time.
      throw stopped(WebFetchFailure.unreachable);
    } finally {
      client.close(force: true);
    }
  }

  /// Every address on the way is held to the rules of the first.
  Uri _checked(Uri url) {
    final safe = safeWebUrl(url.removeFragment().toString());
    final uri = safe == null ? null : Uri.parse(safe);
    if (uri == null || !const {'http', 'https'}.contains(uri.scheme)) {
      throw const WebFetchException(WebFetchFailure.notWeb);
    }
    return uri;
  }

  Future<WebDownload> _follow(HttpClient client, Uri url) async {
    var at = _checked(url);
    for (var hop = 0; ; hop++) {
      final request = await client.getUrl(at);
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.acceptHeader,
        'text/html,application/xhtml+xml',
      );
      final language = this.language;
      if (language != null && RegExp(r'^[A-Za-z]{2,3}$').hasMatch(language)) {
        request.headers.set(HttpHeaders.acceptLanguageHeader, language);
      }
      final response = await request.close();
      final status = response.statusCode;
      if (const {301, 302, 303, 307, 308}.contains(status)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null) {
          throw WebFetchException(WebFetchFailure.status, status: status);
        }
        if (hop >= maxRedirects) {
          throw const WebFetchException(WebFetchFailure.redirects);
        }
        at = _checked(at.resolve(location));
        continue;
      }
      if (status < 200 || status > 299) {
        throw WebFetchException(WebFetchFailure.status, status: status);
      }
      final type = response.headers.contentType;
      if (type != null &&
          !const {
            'text/html',
            'application/xhtml+xml',
          }.contains(type.mimeType.toLowerCase())) {
        throw const WebFetchException(WebFetchFailure.notHtml);
      }
      if (response.contentLength > maxBytes) {
        throw const WebFetchException(WebFetchFailure.tooLarge);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const WebFetchException(WebFetchFailure.tooLarge);
        }
        bytes.add(chunk);
      }
      return WebDownload(decodeHtml(bytes.takeBytes(), type?.charset), at);
    }
  }
}

final _metaCharset = RegExp(
  r'''<meta[^>]+charset\s*=\s*["']?\s*([\w-]+)''',
  caseSensitive: false,
);

/// The text of a page, by the encoding its server named, or else the one it
/// names itself near its start, or else UTF-8 where it is valid UTF-8 and
/// Windows-1252 where it is not. Those two and their subsets are the ones
/// read. Any other throws [WebFetchFailure.encoding].
String decodeHtml(Uint8List bytes, [String? charset]) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf) {
    return utf8.decode(Uint8List.sublistView(bytes, 3), allowMalformed: true);
  }
  if (bytes.length >= 2 &&
      ((bytes[0] == 0xfe && bytes[1] == 0xff) ||
          (bytes[0] == 0xff && bytes[1] == 0xfe))) {
    throw const WebFetchException(WebFetchFailure.encoding);
  }
  final start = bytes.length < 2048 ? bytes.length : 2048;
  final named =
      charset ??
      _metaCharset.firstMatch(
        latin1.decode(Uint8List.sublistView(bytes, 0, start)),
      )?[1];
  switch (named?.trim().toLowerCase()) {
    case null:
      try {
        return utf8.decode(bytes);
      } on FormatException {
        return _windows1252(bytes);
      }
    case 'utf-8' || 'utf8':
      return utf8.decode(bytes, allowMalformed: true);
    case 'windows-1252' ||
        'cp1252' ||
        'iso-8859-1' ||
        'iso8859-1' ||
        'latin1' ||
        'us-ascii' ||
        'ascii':
      return _windows1252(bytes);
    default:
      throw const WebFetchException(WebFetchFailure.encoding);
  }
}

/// What the bytes 0x80 to 0x9F are in Windows-1252, which is what pages that
/// say ISO-8859-1 are written in: the euro sign, curly quotes, dashes.
const _high1252 = [
  0x20ac, 0x81, 0x201a, 0x192, 0x201e, 0x2026, 0x2020, 0x2021, //
  0x2c6, 0x2030, 0x160, 0x2039, 0x152, 0x8d, 0x17d, 0x8f, //
  0x90, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014, //
  0x2dc, 0x2122, 0x161, 0x203a, 0x153, 0x9d, 0x17e, 0x178, //
];

String _windows1252(Uint8List bytes) {
  final units = Uint16List(bytes.length);
  for (var i = 0; i < bytes.length; i++) {
    final byte = bytes[i];
    units[i] = byte >= 0x80 && byte <= 0x9f ? _high1252[byte - 0x80] : byte;
  }
  return String.fromCharCodes(units);
}
