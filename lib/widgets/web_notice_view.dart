import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/l10n.dart';
import '../services/app_state.dart';
import '../services/speech.dart';
import '../services/web_notice.dart';

/// The browser gets a web address. Said when it could not be started.
Future<void> openInBrowser(BuildContext context, Uri url) async {
  final messenger = ScaffoldMessenger.of(context);
  if (await context.read<AppState>().openInBrowser(url)) return;
  messenger.showSnackBar(SnackBar(content: Text(t.couldNotOpenBrowser)));
}

/// Why the page is not shown, in the language of the app.
String noticeText(WebNotice notice) => switch (notice.reason) {
  WebNoticeReason.needsJavaScript => t.noticeNeedsJavaScript,
  WebNoticeReason.signIn => t.noticeSignIn,
  WebNoticeReason.blocked => t.noticeBlocked,
  WebNoticeReason.siteError => t.webSiteError(notice.status ?? 0),
  WebNoticeReason.unreachable => t.webUnreachable,
  WebNoticeReason.timedOut => t.connectionTimedOut,
  WebNoticeReason.notAPage => t.webNotAPage,
  WebNoticeReason.tooLarge => t.responseTooLarge,
  WebNoticeReason.noReadingCopy => t.webNoReadingCopy,
};

/// What is shown in place of a web page that could not be read: the reason,
/// and the browser as the first thing to choose. Nothing opens by itself.
class WebNoticeView extends StatefulWidget {
  final WebNotice notice;

  const WebNoticeView({super.key, required this.notice});

  @override
  State<WebNoticeView> createState() => _WebNoticeViewState();
}

class _WebNoticeViewState extends State<WebNoticeView> {
  static const _afterFocus = Duration(milliseconds: 600);
  final FocusNode _browser = FocusNode();
  Timer? _reason;

  @override
  void initState() {
    super.initState();
    final words = '${noticeText(widget.notice)} ${t.noticeOpenHint}';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _browser.requestFocus();
      // A screen reader names what the focus lands on. Said at the same
      // moment the reason would be cut off by that, so it waits its turn,
      // and is said once: the page is built once for each time it is shown.
      _reason = Timer(_afterFocus, () {
        if (mounted) Speech.say(words);
      });
    });
  }

  @override
  void dispose() {
    _reason?.cancel();
    _browser.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = context.read<AppState>();
    final notice = widget.notice;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  noticeText(notice),
                  style: theme.textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: 8),
              Text(t.noticeOpenHint, style: theme.textTheme.bodyLarge),
              const SizedBox(height: 8),
              SelectableText(
                notice.url.toString(),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    focusNode: _browser,
                    onPressed: () => openInBrowser(context, notice.url),
                    icon: const Icon(Icons.open_in_browser),
                    label: Text(t.openInBrowser),
                  ),
                  OutlinedButton(
                    onPressed: state.reload,
                    child: Text(t.tryAgain),
                  ),
                  if (notice.recovered != null)
                    OutlinedButton(
                      onPressed: state.readRecovered,
                      child: Text(t.showRecovered),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
