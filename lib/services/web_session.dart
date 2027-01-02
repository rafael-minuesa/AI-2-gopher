import '../models/gopher_item.dart';
import 'web_page.dart';

/// A reading copy made from a web link, as the reader shows it.
class SessionPage {
  final WebPage page;
  final String article;
  final String full;

  /// What the library of saved pages calls this copy, once it is there.
  String? savedAs;

  /// It is on its way there.
  bool saving = false;

  bool get saved => savedAs != null;

  SessionPage(this.page)
    : article = page.plainText(WebPageView.article),
      full = page.plainText(WebPageView.page);

  int get size => article.length + full.length;

  String text(WebPageView view) => view == WebPageView.page ? full : article;

  /// Its links as a menu, numbered as in the text. [from] is the menu line
  /// that led here: a web link is a line of the same server, as that one was.
  List<GopherItem> menu(GopherAddress from, String heading) => [
    GopherItem(
      type: GopherItemType.info,
      displayText: page.title,
      selector: '',
      host: '',
      port: 70,
    ),
    GopherItem(
      type: GopherItemType.info,
      displayText: heading,
      selector: '',
      host: '',
      port: 70,
    ),
    for (final link in page.links) _item(link, from),
  ];

  static GopherItem _item(WebLink link, GopherAddress from) {
    final label = '[${link.id}] ${link.label}';
    if (Uri.parse(link.url).scheme == 'gopher') {
      final address = GopherAddress.fromUrl(link.url);
      return GopherItem(
        type: address.type,
        displayText: label,
        selector: address.selector,
        host: address.host,
        port: address.port,
      );
    }
    return GopherItem(
      type: GopherItemType.html,
      displayText: label,
      selector: 'URL:${link.url}',
      host: from.host,
      port: from.port,
    );
  }
}

/// The reading copies of this session, in memory only: the newest twenty, and
/// fewer when they are long. Closing the app discards them. A page that has
/// gone from here is downloaded again when someone comes back to it.
class SessionPages {
  final int maxPages;
  final int maxSize;
  final _pages = <String, SessionPage>{};

  SessionPages({this.maxPages = 20, this.maxSize = 8000000});

  int get length => _pages.length;

  Iterable<SessionPage> get all => _pages.values;

  /// One page, whichever part of it a link points at.
  static String keyOf(Uri url) => url.removeFragment().toString();

  SessionPage? operator [](Uri url) {
    final key = keyOf(url);
    final page = _pages.remove(key);
    if (page != null) _pages[key] = page;
    return page;
  }

  void put(Uri url, SessionPage page) {
    _pages.remove(keyOf(url));
    _pages[keyOf(url)] = page;
    var size = _pages.values.fold(0, (sum, each) => sum + each.size);
    while (_pages.length > 1 && (_pages.length > maxPages || size > maxSize)) {
      size -= _pages.remove(_pages.keys.first)!.size;
    }
  }
}
