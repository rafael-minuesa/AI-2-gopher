import 'web_fetch.dart';
import 'web_page.dart';
import 'web_session.dart';

/// Why a web page is not shown as a reading copy.
enum WebNoticeReason {
  /// Its text is put there by JavaScript, which is not run here.
  needsJavaScript,

  /// It asks for a sign-in.
  signIn,

  /// The site refused this app: 403 and the like. Not a sign-in.
  blocked,

  /// The site answered with another error. [WebNotice.status] has it.
  siteError,
  unreachable,
  timedOut,

  /// Not an HTML page, or not in an encoding that is read.
  notAPage,
  tooLarge,

  /// Nothing readable came out of it, and nothing says why.
  noReadingCopy,
}

/// What is shown in place of a web page that could not be read, with the
/// browser one key away.
class WebNotice {
  final WebNoticeReason reason;
  final Uri url;
  final int? status;

  /// What was made of the page all the same, for whoever wants to read it.
  final SessionPage? recovered;

  const WebNotice(this.reason, this.url, {this.status, this.recovered});
}

/// The notice for a download that failed. Null where there is no page to
/// speak of: the address is not a web address, or the person cancelled.
WebNotice? noticeForDownload(WebFetchException error, Uri url) {
  final reason = switch (error.failure) {
    WebFetchFailure.notWeb || WebFetchFailure.cancelled => null,
    WebFetchFailure.status => switch (error.status) {
      401 || 407 => WebNoticeReason.signIn,
      403 || 429 || 451 => WebNoticeReason.blocked,
      _ => WebNoticeReason.siteError,
    },
    WebFetchFailure.unreachable ||
    WebFetchFailure.redirects => WebNoticeReason.unreachable,
    WebFetchFailure.timedOut => WebNoticeReason.timedOut,
    WebFetchFailure.notHtml ||
    WebFetchFailure.encoding => WebNoticeReason.notAPage,
    WebFetchFailure.tooLarge => WebNoticeReason.tooLarge,
  };
  return reason == null ? null : WebNotice(reason, url, status: error.status);
}

final _script = RegExp(r'<script\b', caseSensitive: false);

/// What a page that is drawn by scripts carries before they run: words for
/// those without JavaScript, or the empty box the scripts fill.
final _shell = RegExp(
  r'''<noscript\b|<div\b[^>]*\bid\s*=\s*["']?(root|app|__next|__nuxt)\b''',
  caseSensitive: false,
);
final _password = RegExp(
  r'''<input\b[^>]*\btype\s*=\s*["']?password''',
  caseSensitive: false,
);
final _signInPath = RegExp(
  r'(^|[/._-])(log-?in|sign-?in|sso|auth|authenticate)([/._-]|$)',
  caseSensitive: false,
);

/// The notice for a page that downloaded but gave no reading copy. Null for
/// an address that is not a web address.
WebNotice? noticeForConversion(WebPageException error, String html, Uri url) =>
    switch (error.failure) {
      WebPageFailure.notWeb => null,
      WebPageFailure.tooLarge => WebNotice(WebNoticeReason.tooLarge, url),
      // A page with scripts and no text has its text made by them.
      WebPageFailure.noText when _script.hasMatch(html) => WebNotice(
        WebNoticeReason.needsJavaScript,
        url,
      ),
      _ => WebNotice(WebNoticeReason.noReadingCopy, url),
    };

/// How much there is to read on a page, its title and list of links aside.
int _readable(WebPage page) {
  final lines = page.plainText(WebPageView.page).split('\n').skip(4);
  var count = 0;
  String? before;
  for (final line in lines) {
    if (line == '-----' && before == 'Links') {
      count -= 5;
      break;
    }
    count += line.trim().length;
    before = line;
  }
  return count;
}

/// The notice for a page that did give a reading copy, when the copy is not
/// the page: a sign-in form, or the little there is before JavaScript runs.
/// A short page is not taken for that unless next to nothing is on it, or it
/// carries what pages drawn by scripts carry.
/// Null for a page to read. [requested] is the address that was asked for
/// and [page] what came of where it led.
WebNotice? noticeForPage(String html, Uri requested, WebPage page) {
  final arrived = Uri.tryParse(page.url) ?? requested;
  final readable = _readable(page);
  final signInAddress = _signInPath.hasMatch(arrived.path);
  final sentToSignIn = signInAddress && !_signInPath.hasMatch(requested.path);
  final WebNoticeReason reason;
  if (sentToSignIn ||
      (_password.hasMatch(html) && (signInAddress || readable < 1500))) {
    reason = WebNoticeReason.signIn;
  } else if (_script.hasMatch(html) &&
      (readable < 40 || (readable < 200 && _shell.hasMatch(html)))) {
    reason = WebNoticeReason.needsJavaScript;
  } else {
    return null;
  }
  return WebNotice(reason, requested, recovered: SessionPage(page));
}
