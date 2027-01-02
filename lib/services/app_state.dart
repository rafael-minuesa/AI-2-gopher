import 'dart:io' show FileSystemException;
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/gopher_item.dart';
import 'export_text.dart';
import 'gopher_client.dart';
import 'native_companion.dart';
import 'saved_page.dart';
import 'storage_service.dart';
import 'web_fetch.dart';
import 'web_notice.dart';
import 'web_page.dart';
import 'web_session.dart';
import '../l10n/l10n.dart';

class _Visit {
  final GopherAddress address;
  final String title;

  /// The answer to a local question. Back and Forward show it again rather
  /// than ask the model a second time.
  List<GopherItem>? answer;

  /// Which view of a web page this is.
  final WebPageView view;

  /// Where the reader was on this page when it was left.
  PagePlace? place;

  /// What this visit found in place of a web page to read.
  WebNotice? notice;
  _Visit(this.address, this.title, {this.view = WebPageView.article});

  /// The web address of a link that is one, in the form menus carry it.
  Uri? get webUrl =>
      address.type == GopherItemType.html && address.selector.startsWith('URL:')
      ? Uri.tryParse(address.selector.substring(4))
      : null;
}

/// Where someone was on a page: how far down, and on a menu the line they
/// chose, if they left by one.
class PagePlace {
  final double offset;
  final int? line;
  const PagePlace(this.offset, [this.line]);
}

/// Loads every page through the same typed navigation path.
class AppState extends ChangeNotifier {
  final GopherClient _client;
  final StorageService _storage;
  final Future<bool> Function(Uri) _openUrl;
  final WebFetcher? _givenWeb;
  final Future<WebPage> Function(String html, Uri url) _convert;
  final SessionPages _pages;
  final Future<void> Function(String id, Map<String, dynamic> page)? _savePage;

  AppState({
    GopherClient? client,
    StorageService? storage,
    Future<bool> Function(Uri)? openUrl,
    WebFetcher? web,
    Future<WebPage> Function(String html, Uri url)? convert,
    SessionPages? pages,
    Future<void> Function(String id, Map<String, dynamic> page)? savePage,
  }) : _client = client ?? GopherClient(),
       _storage = storage ?? StorageService(),
       _openUrl =
           openUrl ??
           ((uri) => launchUrl(uri, mode: LaunchMode.externalApplication)),
       _givenWeb = web,
       _convert = convert ?? convertWebPageInBackground,
       _pages = pages ?? SessionPages(),
       _savePage = savePage;

  late final WebFetcher _web =
      _givenWeb ?? WebFetcher(language: appLocale.languageCode);

  GopherAddress? _currentAddress;
  String? _currentTitle;
  List<GopherItem>? _currentMenu;
  List<GopherItem>? _partialMenu;
  String? _currentContent;
  bool _isLoading = false;
  String? _error;
  String? _storageWarning;
  int _selectedTab = 0;
  double _textSize = 1.0;
  final List<_Visit> _navigationHistory = [];
  int _navigationIndex = -1;
  List<Bookmark> _bookmarks = [];
  List<HistoryEntry> _history = [];
  GopherRequest? _request;
  WebRequest? _webRequest;
  SessionPage? _webPage;
  WebNotice? _webNotice;
  (int, PagePlace)? _noted;
  int _requestId = 0;
  bool _disposed = false;
  _Visit? _retryVisit;

  /// The saved conversation last opened from the list of them, by its
  /// selector. Only where the focus starts when the list is shown again.
  String? chosenConversation;
  String? _reviewPlace;
  int _reviewPlaceAt = -1;
  int? _retryIndex;
  SavedPageInfo? _savedInfo;

  GopherAddress? get currentAddress => _currentAddress;
  String? get currentTitle => _currentTitle;
  List<GopherItem>? get currentMenu => _currentMenu;

  /// What has arrived so far of the page being loaded.
  List<GopherItem>? get partialMenu => _partialMenu;

  /// Changes with every load, so a page starts at its own scroll position
  /// and keeps it from its first lines to its last.
  int get pageId => _requestId;
  String? get currentContent => _currentContent;

  /// The page saved from the browser being shown, if it is one.
  SavedPage? get savedPage => SavedPage.of(_currentAddress);

  /// Its title and original address, once known.
  SavedPageInfo? get savedInfo {
    final info = _savedInfo;
    return info != null && info.id == savedPage?.id ? info : null;
  }

  /// The web page being shown, if it is one opened from a link. It lasts
  /// until the app closes, and is in no list of visited pages.
  SessionPage? get webPage => _webPage;

  /// Which of its views is shown.
  WebPageView? get webView => _webPage == null || _navigationIndex < 0
      ? null
      : _navigationHistory[_navigationIndex].view;

  /// Another view of the web page being shown.
  Future<void> showWebView(WebPageView view) async {
    final address = _currentAddress;
    if (_webPage == null || address == null || view == webView) return;
    await _load(_Visit(address, _currentTitle ?? '', view: view));
  }

  /// The saved pages are kept by the companion, which Linux has.
  bool get canSavePages => _savePage != null || NativeCompanion.supported;

  /// The library's name for each web page saved this session, by its
  /// address: saving it again after Reload replaces that copy.
  final _savedIds = <String, String>{};

  static String _newPageId() {
    final random = Random.secure();
    final hex = [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  /// Keeps the web page being shown among the saved pages, where it stays
  /// after the app closes. Null when done, or else why it could not be.
  Future<String?> saveWebPage() async {
    final web = _webPage;
    // One request at a time: the companion may take a while to start.
    if (web == null || web.saved || web.saving) return null;
    web.saving = true;
    _notify();
    try {
      final page = web.page.toSavedPage();
      final id = _savedIds[web.page.url] ??= _newPageId();
      final save = _savePage;
      if (save != null) {
        await save(id, page);
      } else {
        await NativeCompanion.client.request({
          'action': 'import',
          'id': id,
          'page': page,
        }, start: true);
      }
      web.savedAs = id;
      return null;
    } catch (error) {
      final text = error is FormatException
          ? error.message
          : error is FileSystemException
          ? error.message
          : '$error';
      return t.couldNotSavePage(text);
    } finally {
      web.saving = false;
      _notify();
    }
  }

  /// A saved page was removed from the library. A copy of this session that
  /// was saved as it can be saved again.
  void savedPageRemoved(String id) {
    _savedIds.removeWhere((_, saved) => saved == id);
    for (final page in [..._pages.all, if (_webPage != null) _webPage!]) {
      if (page.savedAs == id) page.savedAs = null;
    }
    _notify();
  }

  /// What is shown in place of a web page that could not be read. It is a
  /// page of its own, so Back goes to the page the link was on.
  WebNotice? get webNotice => _webNotice;

  /// Shows what was made of the page all the same, as any reading copy.
  Future<void> readRecovered() async {
    final notice = _webNotice;
    final recovered = notice?.recovered;
    if (notice == null || recovered == null || _navigationIndex < 0) return;
    final visit = _navigationHistory[_navigationIndex];
    _pages.put(notice.url, recovered);
    visit.notice = null;
    await _load(visit, historyIndex: _navigationIndex);
  }

  static bool _isWeb(Uri url) =>
      const {'http', 'https'}.contains(url.scheme) && url.host.isNotEmpty;

  /// Opens a web address in the browser. False when that did not work.
  Future<bool> openInBrowser(Uri url) async {
    if (!_isWeb(url)) return false;
    try {
      return await _openUrl(url);
    } catch (_) {
      return false;
    }
  }

  /// Where the page being shown, or the one on its way, was left: the place
  /// to show it at again. Null for a page opened anew.
  PagePlace? get place =>
      (_retryVisit ??
              (_navigationIndex < 0
                  ? null
                  : _navigationHistory[_navigationIndex]))
          ?.place;

  /// A view says where the reader is on the page it shows, [page] being the
  /// [pageId] it was built for.
  void notePlace(int page, {double? offset, int? line}) {
    // A view of a page that is gone has nothing to say about this one.
    if (page != _requestId) return;
    final old = _noted?.$1 == page ? _noted!.$2 : null;
    _noted = (page, PagePlace(offset ?? old?.offset ?? 0, line ?? old?.line));
  }

  /// Before another page takes its place, the page being shown keeps where
  /// it was read, for Back, Forward and Reload to come back to.
  void _keepPlace() {
    final noted = _noted;
    if (noted == null || noted.$1 != _requestId) return;
    if (_isLoading || _error != null || _navigationIndex < 0) return;
    _navigationHistory[_navigationIndex].place = noted.$2;
  }

  void _cancelRequests() {
    _request?.cancel();
    _webRequest?.cancel();
  }

  /// The menu as it reads: on a saved page, without what its buttons replace.
  List<GopherItem>? get shownMenu {
    final menu = _currentMenu;
    final info = savedInfo;
    return menu == null || info == null ? menu : info.withoutViews(menu);
  }

  bool get canExport =>
      canExportText &&
      !_isLoading &&
      _selectedTab == 0 &&
      (isChat || _currentMenu != null || _currentContent != null);

  /// What to call the file Export text writes.
  String get exportName {
    final address = _currentAddress;
    final saved = savedPage;
    final info = savedInfo;
    if (saved != null && info != null) {
      return exportFileName('${info.title} ${saved.view.name}');
    }
    final web = _webPage;
    if (web != null) {
      return exportFileName('${web.page.title} ${webView!.name}');
    }
    if (address != null && address.isLocalChat) return 'ai-2-chat';
    if (address != null && address.type == GopherItemType.file) {
      final last = address.selector.split('/').last;
      final dot = last.lastIndexOf('.');
      if (dot > 0) return exportFileName(last.substring(0, dot));
    }
    return exportFileName(_currentTitle ?? '');
  }

  bool get isLoading => _isLoading;
  String? get error => _error;
  String? get storageWarning => _storageWarning;
  int get selectedTab => _selectedTab;

  /// The sizes A- and A+ step through.
  static const textSizes = [0.8, 0.9, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0];

  double get textSize => _textSize;
  bool get canShrinkText => _textSize > textSizes.first;
  bool get canGrowText => _textSize < textSizes.last;

  void growText() => _setTextSize(
    textSizes.firstWhere((s) => s > _textSize, orElse: () => textSizes.last),
  );

  void shrinkText() => _setTextSize(
    textSizes.lastWhere((s) => s < _textSize, orElse: () => textSizes.first),
  );

  void resetTextSize() => _setTextSize(1.0);

  void _setTextSize(double size) {
    if (size == _textSize) return;
    _textSize = size;
    _notify();
    // Not saved means it lasts until the app closes, which is no reason to
    // interrupt someone who is reading.
    _storage.saveTextSize(size).catchError((Object _) {});
  }

  bool get canGoBack => !_isLoading && _navigationIndex > 0;
  bool get canGoForward =>
      !_isLoading && _navigationIndex < _navigationHistory.length - 1;
  bool get canRetry => _retryVisit != null;

  /// An answer being written on this computer is read as it grows. A menu
  /// from a server is read from the top.
  bool get isAskingLocally =>
      _isLoading && (_retryVisit?.address.isLocalQuestion ?? false);

  /// The model is being asked now. Back and Forward to a question already
  /// answered show its answer again without asking, which is no news to
  /// anyone: a screen reader is not told it a second time.
  bool get isAskingAnew => isAskingLocally && _retryVisit?.answer == null;

  /// Reloading the answer to a local question would ask the model again.
  bool get canReload =>
      _currentAddress != null &&
      !_isLoading &&
      !_currentAddress!.isLocalQuestion &&
      !_currentAddress!.isLocalChat;

  /// The page being shown or loaded is the chat.
  bool get isChat =>
      (_retryVisit?.address ?? _currentAddress)?.isLocalChat ?? false;

  /// The conversation on the chat page: what has arrived of this answer, or
  /// else the page before it, so nothing blinks away while the model reads.
  List<GopherItem> get chatItems =>
      _partialMenu ??
      ((_currentAddress?.isLocalChat ?? false) ? _currentMenu : null) ??
      const [];
  List<Bookmark> get bookmarks => List.unmodifiable(_bookmarks);
  List<HistoryEntry> get history => List.unmodifiable(_history);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void selectTab(int index) {
    _selectedTab = index;
    _notify();
  }

  Future<void> init() async {
    await _withStorage(() async {
      await _storage.init();
      _bookmarks = await _storage.getBookmarks();
      _history = await _storage.getHistory();
      final size = await _storage.getTextSize();
      if (size != null && textSizes.contains(size)) _textSize = size;
    });
  }

  Future<void> _withStorage(Future<void> Function() action) async {
    try {
      await action();
      _storageWarning = _storage.warning;
    } catch (_) {
      _storageWarning = t.storageUnavailable;
    }
    _notify();
  }

  Future<void> navigate(String url, {String? title}) async {
    try {
      var address = GopherAddress.fromUrl(url);
      // The chat's "ask the AI model" item is a question, whatever kind of
      // link it came as.
      if (address.isLocalChatModelLink) address = address.asLocalChatQuestion;
      await _load(_Visit(address, title ?? address.toUrl()));
    } on ArgumentError catch (e) {
      _invalidAddress(localizedAddressError(e.message.toString()));
    } on FormatException catch (e) {
      _invalidAddress(e.message);
    }
  }

  void _invalidAddress(String message) {
    _requestId++;
    _cancelRequests();
    _isLoading = false;
    _partialMenu = null;
    _retryVisit = null;
    _error = message;
    _selectedTab = 0;
    _notify();
  }

  /// An address from outside the window. Choosing AI-2 Chat while chatting only
  /// brings the window up: it must not end the conversation or its answer. After
  /// a failure it loads again, because that is how the server comes back.
  Future<void> openFromOutside(String url) async {
    GopherAddress? address;
    try {
      address = GopherAddress.fromUrl(url);
    } on ArgumentError {
      address = null;
    } on FormatException {
      address = null;
    }
    if (address != null &&
        address.isLocalChat &&
        address.query == null &&
        isChat &&
        _error == null) {
      selectTab(0);
      return;
    }
    await navigate(SavedPage.opening(url));
  }

  /// Opens a link met while going through the conversation, and keeps which
  /// one, so that coming back to this page goes on from it. Not its number:
  /// the conversation may have changed by then.
  Future<void> openFromReview(GopherItem item) {
    _reviewPlace = item.toUrl();
    _reviewPlaceAt = _navigationIndex;
    return navigateToItem(item);
  }

  /// The link kept by [openFromReview], once its page is shown again.
  String? get reviewPlace =>
      _reviewPlace != null &&
          !_isLoading &&
          _error == null &&
          _navigationIndex == _reviewPlaceAt &&
          (_currentAddress?.isLocalChat ?? false)
      ? _reviewPlace
      : null;

  /// Taken up once: the page goes on from it, and then no longer has it.
  String? takeReviewPlace() {
    final place = reviewPlace;
    if (place != null) _reviewPlace = null;
    return place;
  }

  /// The next question of the conversation on the page.
  Future<void> askChat(String question) async {
    _reviewPlace = null;
    final page = _retryVisit?.address ?? _currentAddress;
    if (page == null) return;
    final next = chatItems
        .where((i) => i.isSearchItem && i.address.isLocalChat)
        .fold<GopherItem?>(
          null,
          (best, i) => i.selector != '/chat' ? i : best ?? i,
        );
    final selector = next?.selector ?? page.chatQuestionSelector;
    try {
      await _load(
        _Visit(
          GopherAddress(
            host: page.host,
            port: page.port,
            selector: selector,
            type: GopherItemType.search,
            query: question,
          ),
          question,
        ),
      );
    } on ArgumentError catch (e) {
      _invalidAddress(localizedAddressError(e.message.toString()));
    }
  }

  Future<void> _load(
    _Visit visit, {
    int? historyIndex,
    bool fresh = false,
  }) async {
    if (_disposed) return;
    _keepPlace();
    final id = ++_requestId;
    _cancelRequests();
    final request = GopherRequest();
    _request = request;
    _retryVisit = visit;
    _retryIndex = historyIndex;
    _selectedTab = 0;
    _isLoading = true;
    _partialMenu = null;
    _error = null;
    _notify();
    try {
      final address = visit.address;
      List<GopherItem>? menu;
      String? content;
      SessionPage? web;
      WebNotice? notice;
      if (address.type == GopherItemType.html &&
          address.selector.startsWith('URL:')) {
        final url = visit.webUrl;
        if (url == null || !_isWeb(url)) {
          throw GopherException(t.onlyWebLinks);
        }
        // Back and Forward show what was found earlier. Reload asks again.
        notice = fresh ? null : visit.notice;
        web = fresh || notice != null ? null : _pages[url];
        if (web == null && notice == null) {
          final download = WebRequest();
          _webRequest = download;
          String? html;
          try {
            final got = await _web.fetch(url, request: download);
            if (id != _requestId || _disposed) return;
            html = got.html;
            final page = await _convert(got.html, got.url);
            if (id != _requestId || _disposed) return;
            notice = noticeForPage(got.html, url, page);
            if (notice == null) {
              web = SessionPage(page);
              _pages.put(url, web);
            }
          } on WebFetchException catch (error) {
            if (id != _requestId || _disposed) return;
            notice = noticeForDownload(error, url);
            if (notice == null) rethrow;
          } on WebPageException catch (error) {
            if (id != _requestId || _disposed) return;
            notice = noticeForConversion(error, html ?? '', url);
            if (notice == null) rethrow;
          }
        }
        visit.notice = notice;
        if (web == null) {
          // The notice is the page.
        } else if (visit.view == WebPageView.links) {
          menu = web.menu(address, t.links);
        } else {
          content = web.text(visit.view);
        }
      }
      switch (web == null && notice == null ? address.type : null) {
        case null:
          break;
        case GopherItemType.directory:
          menu = await _client.fetchMenu(
            address,
            request: request,
            onPartial: (soFar) => _showPartial(id, soFar),
          );
        case GopherItemType.search:
          if (!address.isLocalChat &&
              (address.query == null || address.query!.trim().isEmpty)) {
            throw GopherException(t.chooseSearchItem);
          }
          menu =
              visit.answer ??
              await _client.fetchMenu(
                address,
                request: request,
                onPartial: (soFar) => _showPartial(id, soFar),
              );
          if (address.isLocalQuestion) visit.answer = menu;
        case GopherItemType.file:
        case GopherItemType.html:
          content = await _client.fetchText(address, request: request);
        default:
          throw GopherException(t.itemTypeNotSupported);
      }
      if (id != _requestId || _disposed) return;
      if (historyIndex == null &&
          address.isLocalChat &&
          (_currentAddress?.isLocalChat ?? false) &&
          _navigationIndex >= 0) {
        // Back leaves the chat, rather than step through its questions.
        _navigationHistory[_navigationIndex] = visit;
        // Another page of the chat: the place was a paragraph of the old one.
        if (_navigationIndex == _reviewPlaceAt) _reviewPlace = null;
      } else if (historyIndex == null) {
        if (_navigationIndex < _navigationHistory.length - 1) {
          _navigationHistory.removeRange(
            _navigationIndex + 1,
            _navigationHistory.length,
          );
        }
        _navigationHistory.add(visit);
        _navigationIndex = _navigationHistory.length - 1;
      } else {
        _navigationIndex = historyIndex;
      }
      _currentAddress = address;
      _currentTitle = web == null || web.page.title.isEmpty
          ? visit.title
          : web.page.title;
      _currentMenu = menu;
      _partialMenu = null;
      _currentContent = content;
      _webPage = web;
      _webNotice = notice;
      _isLoading = false;
      _retryVisit = null;
      _notify();
      _learnSavedPage(address, menu);
      // A question to this computer stays out of the saved history, which
      // would ask it again when opened. So does a web page opened from a
      // link, which is kept for this session only.
      if (web != null ||
          notice != null ||
          address.isLocalQuestion ||
          address.isLocalChat ||
          address.isLocalChatMenu) {
        return;
      }
      // A persistence error must not hide the successfully loaded page.
      await _withStorage(() async {
        await _storage.addToHistory(
          HistoryEntry(url: address.toUrl(), title: visit.title),
        );
        _history = await _storage.getHistory();
      });
    } catch (e) {
      if (id != _requestId || _disposed) return;
      _error = switch (e) {
        GopherException() => e.message,
        // The others are a notice, which is a page and no error.
        WebFetchException() || WebPageException() => t.onlyWebLinks,
        _ => t.couldNotLoadPage('$e'),
      };
      // What already arrived stays on screen, above the error.
      _isLoading = false;
      _notify();
    }
  }

  /// The buttons of a saved page need its menu, which a text view of it has
  /// not fetched. Without it they just lack Original page.
  Future<void> _learnSavedPage(
    GopherAddress address,
    List<GopherItem>? menu,
  ) async {
    final saved = SavedPage.of(address);
    if (saved == null) return;
    if (menu != null) {
      _savedInfo = SavedPageInfo.fromMenu(saved.id, menu);
      _notify();
      return;
    }
    if (_savedInfo?.id == saved.id) return;
    try {
      final items = await _client.fetchMenu(
        GopherAddress.fromUrl(saved.urlOf(SavedView.links)),
      );
      _savedInfo = SavedPageInfo.fromMenu(saved.id, items);
      _notify();
    } catch (_) {
      // Reading the page is not affected.
    }
  }

  void _showPartial(int id, List<GopherItem> soFar) {
    if (id != _requestId || _disposed) return;
    _partialMenu = soFar;
    _notify();
  }

  /// Stops the page being loaded and goes back to showing the one before it.
  void cancelLoading() {
    if (!_isLoading) return;
    _requestId++;
    _cancelRequests();
    _isLoading = false;
    _partialMenu = null;
    _retryVisit = null;
    _notify();
  }

  Future<void> navigateToItem(GopherItem item) => navigate(
    SavedPage.opening(item.toUrl()),
    title: item.address.localDocumentName ?? item.displayText,
  );

  Future<void> viewFile(GopherItem item) => navigateToItem(item);

  Future<void> search(GopherItem item, String query) async {
    try {
      await navigate(
        GopherAddress(
          host: item.host,
          port: item.port,
          selector: item.selector,
          type: GopherItemType.search,
          query: query.trim(),
        ).toUrl(),
        title: '${item.displayText}: ${query.trim()}',
      );
    } on ArgumentError catch (e) {
      _invalidAddress(localizedAddressError(e.message.toString()));
    }
  }

  Future<void> goBack() async {
    if (canGoBack) {
      final index = _navigationIndex - 1;
      await _load(_navigationHistory[index], historyIndex: index);
    }
  }

  Future<void> goForward() async {
    if (canGoForward) {
      final index = _navigationIndex + 1;
      await _load(_navigationHistory[index], historyIndex: index);
    }
  }

  Future<void> reload() async {
    if (_navigationIndex >= 0 && canReload) {
      await _load(
        _navigationHistory[_navigationIndex],
        historyIndex: _navigationIndex,
        fresh: true,
      );
    }
  }

  Future<void> retry() async {
    final visit = _retryVisit;
    if (visit != null && !_isLoading) {
      await _load(visit, historyIndex: _retryIndex);
    }
  }

  Future<void> loadBookmarks() => _withStorage(() async {
    _bookmarks = await _storage.getBookmarks();
  });

  Future<bool> addBookmark(String title, String url) async {
    var saved = false;
    await _withStorage(() async {
      await _storage.addBookmark(Bookmark(title: title, url: url));
      _bookmarks = await _storage.getBookmarks();
      saved = true;
    });
    return saved;
  }

  Future<bool> removeBookmark(String url) async {
    var saved = false;
    await _withStorage(() async {
      await _storage.removeBookmark(url);
      _bookmarks = await _storage.getBookmarks();
      saved = true;
    });
    return saved;
  }

  Future<bool> isBookmarked(String url) async =>
      _bookmarks.any((b) => b.url == url);

  Future<void> loadHistory() => _withStorage(() async {
    _history = await _storage.getHistory();
  });

  Future<bool> clearHistory() async {
    var cleared = false;
    await _withStorage(() async {
      await _storage.clearHistory();
      _history = [];
      cleared = true;
    });
    return cleared;
  }

  void clearError() {
    _error = null;
    _partialMenu = null;
    _retryVisit = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _requestId++;
    _cancelRequests();
    super.dispose();
  }
}
