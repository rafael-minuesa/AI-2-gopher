import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:html_readability/html_readability.dart';

import '../models/gopher_item.dart';

/// Turns the HTML of a web page into the reading copy the Gopher Reader
/// extension makes of it: the article and the whole page as plain text, and
/// one numbered list of links.
///
/// This file follows `extension/src/extract.js` and `extension/src/core.js`
/// step by step, so that a page converted here reads like the same page sent
/// from the browser. It takes HTML that is already in memory and downloads
/// nothing.
///
/// The browser knows which elements a site's style sheets hide. Here only an
/// element that says so itself is left out: `hidden`, `inert`,
/// `aria-hidden="true"`, `contenteditable`, or an inline style.

const _maxElements = 50000;
const _maxText = 220000;
const _maxBlocks = 4500;
const _maxLinks = 2000;
const _maxPlainText = 600000;

const _omit = {
  'script', 'style', 'noscript', 'template', 'form', 'input', 'select', //
  'textarea', 'button', 'svg', 'canvas',
};
const _block = {
  'p', 'div', 'section', 'main', 'article', 'nav', 'header', 'footer', //
  'aside', 'blockquote', 'pre', 'ul', 'ol', 'li', 'table', 'dl', 'dt', 'dd',
  'figure', 'figcaption', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'hr',
};
const _embedded = {'iframe', 'video', 'audio'};
final _space = RegExp(r'\s+');
final _heading = RegExp(r'^h[1-6]$');

String _clean(String? value) => (value ?? '').replaceAll(_space, ' ').trim();

/// Why a page could not be converted. The app chooses the words.
enum WebPageFailure {
  /// The address is not an ordinary web address.
  notWeb,

  /// The page has more elements or text than a reading copy may hold.
  tooLarge,

  /// Nothing readable is left once forms and hidden parts are gone.
  noText,

  /// The conversion did not finish in the time allowed.
  timedOut,

  /// The conversion stopped on markup it could not handle.
  failed,
}

class WebPageException implements Exception {
  final WebPageFailure failure;
  const WebPageException(this.failure);
  @override
  String toString() => 'WebPageException(${failure.name})';
}

/// A host name as a browser sends it: a name with letters outside ASCII
/// becomes its xn-- form, bücher.de is xn--bcher-kva.de. Dart leaves such a
/// name percent-encoded, which no name server knows. Lower case only: the
/// other mappings a browser applies to a name are not made here.
String? _asciiHost(String host) {
  if (host.contains(':')) return host;
  if (!host.contains('%') && !host.runes.any((rune) => rune > 0x7f)) {
    return host;
  }
  String name;
  try {
    name = Uri.decodeComponent(host).toLowerCase();
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
  if (RegExp(r'[\x00-\x20\x7f/?#@\\%]').hasMatch(name)) return null;
  return name
      .split('.')
      .map(
        (label) => label.runes.any((rune) => rune > 0x7f)
            ? 'xn--${_punycode(label)}'
            : label,
      )
      .join('.');
}

/// RFC 3492, encoding only.
String _punycode(String label) {
  const base = 36, least = 1, most = 26, skew = 38, damp = 700;
  String digit(int value) =>
      String.fromCharCode(value < 26 ? 97 + value : 22 + value);
  final input = label.runes.toList();
  final out = StringBuffer();
  for (final rune in input) {
    if (rune < 0x80) out.writeCharCode(rune);
  }
  final basic = out.length;
  var handled = basic;
  if (basic > 0) out.write('-');
  var n = 0x80, delta = 0, bias = 72;
  while (handled < input.length) {
    final next = input
        .where((rune) => rune >= n)
        .reduce((a, b) => a < b ? a : b);
    delta += (next - n) * (handled + 1);
    n = next;
    for (final rune in input) {
      if (rune < n) delta++;
      if (rune != n) continue;
      var q = delta;
      for (var k = base; ; k += base) {
        final t = k <= bias
            ? least
            : k >= bias + most
            ? most
            : k - bias;
        if (q < t) break;
        out.write(digit(t + (q - t) % (base - t)));
        q = (q - t) ~/ (base - t);
      }
      out.write(digit(q));
      delta = handled == basic ? delta ~/ damp : delta ~/ 2;
      delta += delta ~/ (handled + 1);
      var k = 0;
      while (delta > ((base - least) * most) ~/ 2) {
        delta ~/= base - least;
        k += base;
      }
      bias = k + (base * delta) ~/ (delta + skew);
      delta = 0;
      handled++;
    }
    delta++;
    n++;
  }
  return out.toString();
}

/// An address a reading copy may carry, in the form a browser gives it, or
/// null. Web and Gopher addresses only, and none that carries a login.
String? safeWebUrl(String? value, [Uri? base]) {
  if (value == null || value.length > 4096) return null;
  final text = value.trim().replaceAll(RegExp(r'[\t\n\r]'), '');
  Uri uri;
  try {
    uri = (base == null ? Uri.parse(text) : base.resolve(text)).normalizePath();
  } on FormatException {
    return null;
  }
  if (!const {'http', 'https', 'gopher'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  final host = _asciiHost(uri.host);
  if (host == null) return null;
  if (host != uri.host) uri = uri.replace(host: host);
  if (uri.path.isEmpty) uri = uri.replace(path: '/');
  final result = uri.toString();
  if (result.length > 4096 || RegExp(r'[\x00-\x20\x7f]').hasMatch(result)) {
    return null;
  }
  if (uri.scheme == 'gopher') {
    try {
      GopherAddress.fromUrl(result);
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
  }
  return result;
}

class WebLink {
  final int id;
  final String url;
  final String label;
  const WebLink(this.id, this.url, this.label);
}

/// A run of text inside a block, with the number of its link if it is one.
class WebInline {
  String text;
  final int? link;
  WebInline(this.text, [this.link]);
  Map<String, dynamic> toJson() => {
    'text': text,
    if (link != null) 'link': link,
  };
}

class WebCell {
  final bool header;
  final List<WebInline> inlines;
  const WebCell(this.header, this.inlines);
  Map<String, dynamic> toJson() => {'header': header, 'inlines': inlines};
}

enum WebBlockKind { paragraph, heading, quote, pre, listItem, table, image }

class WebBlock {
  final WebBlockKind kind;
  final int? level;
  final int? depth;
  final String? prefix;
  String? text;
  List<WebInline>? inlines;
  final List<List<WebCell>>? rows;
  WebBlock(
    this.kind, {
    this.level,
    this.depth,
    this.prefix,
    this.text,
    this.inlines,
    this.rows,
  });
  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    if (level != null) 'level': level,
    if (depth != null) 'depth': depth,
    if (prefix != null) 'prefix': prefix,
    if (text != null) 'text': text,
    if (inlines != null) 'inlines': inlines,
    if (rows != null) 'rows': rows,
  };
}

enum WebPageView { article, page, links }

class WebPage {
  final String url;
  final String title;
  final String capturedAt;
  final String byline;
  final String lang;
  final bool rtl;

  /// True when no article was found and [article] holds the main part of the
  /// page, or all of it.
  final bool fallback;
  final List<WebBlock> article;
  final List<WebBlock> page;
  final List<WebLink> links;
  final List<String> notices;

  const WebPage({
    required this.url,
    required this.title,
    required this.capturedAt,
    required this.byline,
    required this.lang,
    required this.rtl,
    required this.fallback,
    required this.article,
    required this.page,
    required this.links,
    required this.notices,
  });

  static String _inlineText(List<WebInline>? inlines, Set<int> used) {
    final buffer = StringBuffer();
    for (final part in inlines ?? const <WebInline>[]) {
      buffer.write(part.text);
      if (part.link != null) {
        used.add(part.link!);
        buffer.write(' [${part.link}]');
      }
    }
    return buffer.toString();
  }

  /// The text the extension exports for the same view.
  String plainText([WebPageView view = WebPageView.article]) {
    final used = <int>{};
    final lines = <String>[
      title,
      '=' * (title.length < 72 ? title.length : 72),
      url,
      '',
    ];
    if (notices.isNotEmpty) {
      for (final notice in notices) {
        lines.add('Note: $notice');
      }
      lines.add('');
    }
    if (view != WebPageView.links) {
      for (final block in view == WebPageView.page ? page : article) {
        switch (block.kind) {
          case WebBlockKind.pre:
            lines.add(block.text!);
          case WebBlockKind.image:
            lines.add('[Image: ${block.text}]');
          case WebBlockKind.table:
            for (final row in block.rows!) {
              lines.add(
                row.map((cell) => _inlineText(cell.inlines, used)).join('\t'),
              );
            }
          case WebBlockKind.heading:
            final text = _inlineText(block.inlines, used);
            lines.add(text);
            lines.add(
              (block.level == 1 ? '=' : '-') *
                  (text.length < 72 ? text.length : 72),
            );
          case WebBlockKind.quote:
            lines.add(
              _inlineText(
                block.inlines,
                used,
              ).split('\n').map((line) => '> $line').join('\n'),
            );
          case WebBlockKind.listItem:
            lines.add(
              '  ' * (block.depth ?? 0) +
                  block.prefix! +
                  _inlineText(block.inlines, used),
            );
          case WebBlockKind.paragraph:
            lines.add(_inlineText(block.inlines, used));
        }
        lines.add('');
      }
    }
    final listed = view == WebPageView.links
        ? links
        : links.where((link) => used.contains(link.id));
    if (listed.isNotEmpty) {
      lines.addAll(['Links', '-----']);
      for (final link in listed) {
        lines.add('[${link.id}] ${link.label}\n    ${link.url}');
      }
    }
    return lines.join('\n');
  }

  /// The page in the form the extension sends one to the app, which is what
  /// the saved pages hold.
  Map<String, dynamic> toSavedPage() {
    final articleText = plainText(WebPageView.article);
    final pageText = plainText(WebPageView.page);
    if (articleText.length > _maxPlainText || pageText.length > _maxPlainText) {
      throw const WebPageException(WebPageFailure.tooLarge);
    }
    return {
      'url': url,
      'title': title,
      'capturedAt': capturedAt,
      'article': articleText,
      'page': pageText,
      'links': [
        for (final link in links)
          {'id': link.id, 'url': link.url, 'label': link.label},
      ],
    };
  }
}

bool _hiddenByStyle(String? style) {
  if (style == null) return false;
  for (final declaration in style.toLowerCase().split(';')) {
    final colon = declaration.indexOf(':');
    if (colon < 0) continue;
    final name = declaration.substring(0, colon).trim();
    final value = declaration
        .substring(colon + 1)
        .replaceAll('!important', '')
        .trim();
    if (name == 'display' && value == 'none' ||
        name == 'visibility' && (value == 'hidden' || value == 'collapse') ||
        name == 'content-visibility' && value == 'hidden' ||
        name == 'opacity' && double.tryParse(value) == 0) {
      return true;
    }
  }
  return false;
}

bool _editable(Element element) {
  final value = element.attributes['contenteditable']?.trim().toLowerCase();
  return value == '' || value == 'true' || value == 'plaintext-only';
}

String _truncate(String text, int length) {
  if (text.length <= length) return text;
  var end = length < 0 ? 0 : length;
  // Never cut a character that takes two code units in half.
  if (end > 0 && (text.codeUnitAt(end - 1) & 0xFC00) == 0xD800) end--;
  return text.substring(0, end);
}

class _Converter {
  final Uri base;
  final links = <WebLink>[];
  final _linkIds = <String, int>{};
  bool shortened = false;

  _Converter(this.base);

  int? register(String value, String label) {
    final url = safeWebUrl(value, base);
    if (url == null) return null;
    final known = _linkIds[url];
    if (known != null) return known;
    if (links.length >= _maxLinks) {
      shortened = true;
      return null;
    }
    final id = links.length + 1;
    _linkIds[url] = id;
    final text = _truncate(_clean(label), 300);
    links.add(WebLink(id, url, text.isEmpty ? url : text));
    return id;
  }

  List<WebInline> inlines(Iterable<Node> nodes) {
    final result = <WebInline>[];
    void separate() {
      if (result.isNotEmpty && !result.last.text.endsWith('\n')) {
        result.add(WebInline('\n'));
      }
    }

    void visit(Node child) {
      if (child is Text) {
        result.add(WebInline(child.data.replaceAll(_space, ' ')));
        return;
      }
      if (child is! Element) return;
      final tag = child.localName;
      if (_omit.contains(tag)) return;
      if (tag == 'br') {
        result.add(WebInline('\n'));
      } else if (tag == 'img') {
        final alt = _clean(child.attributes['alt']);
        if (alt.isNotEmpty) result.add(WebInline('[Image: $alt]'));
      } else if (tag == 'a' && child.attributes.containsKey('href')) {
        final href = child.attributes['href']!;
        var label = _clean(child.text);
        if (label.isEmpty) {
          label = _clean(child.querySelector('img')?.attributes['alt']);
        }
        if (label.isEmpty) label = _clean(child.attributes['title']);
        if (label.isEmpty) label = href;
        result.add(WebInline(label, register(href, label)));
      } else {
        final isBlock = _block.contains(tag);
        if (isBlock) separate();
        child.nodes.forEach(visit);
        if (isBlock) separate();
      }
    }

    nodes.forEach(visit);
    if (result.isNotEmpty) {
      result.first.text = result.first.text.trimLeft();
      result.last.text = result.last.text.trimRight();
    }
    return result.where((part) => part.text.isNotEmpty).toList();
  }

  /// The rows of a table in the order a browser lists them: the header group,
  /// then the body, then the footer group.
  static List<Element> _rows(Element table) {
    final head = <Element>[], body = <Element>[], foot = <Element>[];
    for (final child in table.children) {
      switch (child.localName) {
        case 'tr':
          body.add(child);
        case 'thead':
          head.addAll(child.children.where((row) => row.localName == 'tr'));
        case 'tbody':
          body.addAll(child.children.where((row) => row.localName == 'tr'));
        case 'tfoot':
          foot.addAll(child.children.where((row) => row.localName == 'tr'));
      }
    }
    return [...head, ...body, ...foot];
  }

  List<WebBlock> blocks(Element? root) {
    final result = <WebBlock>[];
    var characters = 0;

    void append(WebBlock block) {
      if (result.length >= _maxBlocks) {
        shortened = true;
        return;
      }
      int size() => jsonEncode(block).length;
      var length = size();
      if (characters + length > _maxText) {
        shortened = true;
        var remaining = _maxText - characters - 1200;
        if (remaining < 100) return;
        if (block.text != null) {
          block.text = '${_truncate(block.text!, remaining)}…';
        } else if (block.inlines != null) {
          final parts = <WebInline>[];
          for (final part in block.inlines!) {
            if (remaining <= 0) break;
            final text = _truncate(part.text, remaining);
            parts.add(WebInline(text, part.link));
            remaining -= text.length + 80;
          }
          if (parts.isEmpty) return;
          parts.last.text += '…';
          block.inlines = parts;
        } else if (block.rows != null) {
          while (block.rows!.isNotEmpty && size() > _maxText - characters) {
            block.rows!.removeLast();
          }
          if (block.rows!.isEmpty) return;
        } else {
          return;
        }
        length = size();
        if (characters + length > _maxText) return;
      }
      characters += length;
      result.add(block);
    }

    void visit(Node node, [int depth = 0]) {
      if (result.length >= _maxBlocks || characters >= _maxText) {
        shortened = true;
        return;
      }
      if (node is! Element) return;
      final tag = node.localName!;
      if (_omit.contains(tag)) return;
      if (_heading.hasMatch(tag)) {
        append(
          WebBlock(
            WebBlockKind.heading,
            level: int.parse(tag[1]),
            inlines: inlines(node.nodes),
          ),
        );
      } else if (tag == 'pre') {
        append(
          WebBlock(
            WebBlockKind.pre,
            text: _truncate(
              node.text.replaceAll(RegExp(r'\r\n?'), '\n'),
              _maxText,
            ),
          ),
        );
      } else if (tag == 'img') {
        final alt = _clean(node.attributes['alt']);
        if (alt.isNotEmpty) {
          append(WebBlock(WebBlockKind.image, text: _truncate(alt, 1000)));
        }
      } else if (tag == 'table') {
        final all = _rows(node);
        final rows = [
          for (final row in all.take(200))
            [
              for (final cell
                  in row.children
                      .where((c) => c.localName == 'td' || c.localName == 'th')
                      .take(20))
                WebCell(cell.localName == 'th', inlines(cell.nodes)),
            ],
        ];
        if (all.length > 200) shortened = true;
        for (final child in node.children) {
          if (child.localName == 'caption') {
            append(
              WebBlock(WebBlockKind.paragraph, inlines: inlines(child.nodes)),
            );
            break;
          }
        }
        if (rows.isNotEmpty) append(WebBlock(WebBlockKind.table, rows: rows));
      } else if (tag == 'ul' || tag == 'ol') {
        var index = tag == 'ol'
            ? int.tryParse(node.attributes['start']?.trim() ?? '') ?? 1
            : 1;
        for (final child in node.children) {
          if (child.localName != 'li') continue;
          final own = child.clone(true);
          for (final nested in own.querySelectorAll('ul, ol')) {
            nested.remove();
          }
          final value = child.attributes['value']?.trim();
          if (value != null) {
            final number = value.isEmpty ? 0 : int.tryParse(value);
            if (number != null) index = number;
          }
          append(
            WebBlock(
              WebBlockKind.listItem,
              depth: depth < 8 ? depth : 8,
              prefix: tag == 'ol' ? '${index++}. ' : '- ',
              inlines: inlines(own.nodes),
            ),
          );
          for (final nested in child.children) {
            if (nested.localName == 'ul' || nested.localName == 'ol') {
              visit(nested, depth + 1);
            }
          }
        }
      } else if (const {
        'p',
        'blockquote',
        'figcaption',
        'dt',
        'dd',
      }.contains(tag)) {
        final parts = inlines(node.nodes);
        if (parts.isNotEmpty) {
          append(
            WebBlock(
              tag == 'blockquote' ? WebBlockKind.quote : WebBlockKind.paragraph,
              inlines: parts,
            ),
          );
        }
      } else if (_embedded.contains(tag)) {
        append(
          WebBlock(
            WebBlockKind.paragraph,
            inlines: [
              WebInline(
                '[Embedded content: open the original page to use it.]',
              ),
            ],
          ),
        );
      } else {
        var group = <Node>[];
        void flush() {
          if (group.isEmpty) return;
          final parts = inlines(group);
          if (parts.isNotEmpty) {
            append(WebBlock(WebBlockKind.paragraph, inlines: parts));
          }
          group = [];
        }

        for (final child in node.nodes) {
          if (child is Element &&
              (_block.contains(child.localName) ||
                  child.localName == 'img' ||
                  _embedded.contains(child.localName))) {
            flush();
            visit(child, depth);
          } else {
            group.add(child);
          }
        }
        flush();
      }
    }

    if (root != null) visit(root);
    return result
        .where((block) => block.inlines == null || block.inlines!.isNotEmpty)
        .toList();
  }
}

/// Converts [html], which was read from [url], into a reading copy.
///
/// Throws a [WebPageException] when the page cannot be converted. On markup
/// made to be hostile this can take long or run out of stack, so the app
/// calls [convertWebPageInBackground].
WebPage convertWebPage(String html, Uri url, {DateTime? capturedAt}) {
  if (!const {'http', 'https'}.contains(url.scheme) || url.host.isEmpty) {
    throw const WebPageException(WebPageFailure.notWeb);
  }
  final address = safeWebUrl(url.toString());
  if (address == null) throw const WebPageException(WebPageFailure.notWeb);

  final document = html_parser.parse(html);
  final elements = document.querySelectorAll('*');
  if (elements.length > _maxElements) {
    throw const WebPageException(WebPageFailure.tooLarge);
  }
  final language = document.documentElement?.attributes['lang'] ?? '';
  final direction =
      document.documentElement?.attributes['dir']?.trim().toLowerCase() ?? '';
  final head = document.head;
  for (final element in elements) {
    final attributes = element.attributes;
    if (_omit.contains(element.localName) ||
        attributes.containsKey('hidden') ||
        attributes.containsKey('inert') ||
        attributes['aria-hidden'] == 'true' ||
        _editable(element) ||
        (element != head &&
            element.parent != head &&
            _hiddenByStyle(attributes['style']))) {
      element.remove();
    }
  }
  final body = document.body;
  if (body == null) throw const WebPageException(WebPageFailure.noText);

  var base = Uri.parse(address);
  final baseHref = document.querySelector('base[href]')?.attributes['href'];
  if (baseHref != null) {
    final resolved = safeWebUrl(baseHref, base);
    if (resolved != null) base = Uri.parse(resolved);
  }

  ReadabilityArticle<Element>? article;
  try {
    article = Readability(
      document.outerHtml,
      documentUri: Uri.parse(address),
      options: const ReadabilityOptions(
        disableJSONLD: true,
        charThreshold: 250,
        maxElemsToParse: _maxElements,
      ),
    ).parseWith(serializer: (element) => element);
  } on StateError {
    article = null;
  } on FormatException {
    article = null;
  }
  if (article != null && article.length < 250) article = null;

  final converter = _Converter(base);
  final fallback =
      document.querySelector("main, [role='main'], article") ?? body;
  final articleBlocks = converter.blocks(article?.content ?? fallback);
  final pageBlocks = converter.blocks(body);
  if (pageBlocks.isEmpty) throw const WebPageException(WebPageFailure.noText);

  var title = _clean(article?.title);
  if (title.isEmpty) title = _clean(document.querySelector('title')?.text);
  if (title.isEmpty) title = _clean(document.querySelector('h1')?.text);
  if (title.isEmpty) title = Uri.parse(address).host;
  final articleDirection = article?.dir ?? '';
  final articleLanguage = article?.lang ?? '';
  final page = WebPage(
    url: address,
    title: _truncate(title, 1000),
    capturedAt: (capturedAt ?? DateTime.now()).toUtc().toIso8601String(),
    byline: _truncate(_clean(article?.byline), 300),
    lang: _truncate(
      articleLanguage.isNotEmpty ? articleLanguage : language,
      40,
    ),
    rtl: (articleDirection.isNotEmpty ? articleDirection : direction) == 'rtl',
    fallback: article == null,
    article: articleBlocks.isNotEmpty ? articleBlocks : pageBlocks,
    page: pageBlocks,
    links: converter.links,
    notices: [
      if (converter.shortened)
        'Some content was shortened because this page is large.',
    ],
  );
  // The limits of a saved page apply to every reading copy.
  page.toSavedPage();
  return page;
}

void _convertAndExit((SendPort, String, String) message) {
  final (port, html, url) = message;
  Object result;
  try {
    result = convertWebPage(html, Uri.parse(url));
  } on WebPageException catch (error) {
    result = error.failure;
  } catch (_) {
    // Among them a stack overflow on markup nested thousands of levels deep.
    result = WebPageFailure.failed;
  }
  Isolate.exit(port, result);
}

/// [convertWebPage] on another isolate, so that the window stays responsive,
/// and stopped for good when it takes longer than [limit].
Future<WebPage> convertWebPageInBackground(
  String html,
  Uri url, {
  Duration limit = const Duration(seconds: 10),
}) async {
  final port = ReceivePort();
  final isolate = await Isolate.spawn(
    _convertAndExit,
    (port.sendPort, html, url.toString()),
    onExit: port.sendPort,
    errorsAreFatal: true,
  );
  final result = Completer<Object?>();
  final subscription = port.listen((message) {
    if (!result.isCompleted) result.complete(message);
  });
  final timer = Timer(limit, () {
    if (result.isCompleted) return;
    // A timeout on the future alone would leave the work running.
    isolate.kill(priority: Isolate.immediate);
    result.complete(WebPageFailure.timedOut);
  });
  try {
    final value = await result.future;
    if (value is WebPage) return value;
    throw WebPageException(
      value is WebPageFailure ? value : WebPageFailure.failed,
    );
  } finally {
    timer.cancel();
    await subscription.cancel();
    port.close();
  }
}
