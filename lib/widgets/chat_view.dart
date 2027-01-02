import 'copyable_text.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/gopher_item.dart';
import '../services/app_state.dart';
import '../services/find_state.dart';
import '../services/review.dart';
import '../services/speech.dart';
import 'find_bar.dart';
import '../l10n/l10n.dart';

/// The conversation and the box for the next question, on one page. A chat
/// page is still a Gopher menu: its two search items become the box and the
/// button here, and any other client shows them as items.
class ChatView extends StatefulWidget {
  const ChatView({super.key});

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  // What the server reads as one request is 4096 bytes, and these are at most
  // 3 bytes each. It is also more than a small model can take in.
  static const _maxQuestion = 1300;
  static const _afterFocus = Duration(milliseconds: 600);

  final ScrollController _scroll = ScrollController();
  late final ListFinder _finder = ListFinder(_scroll);
  final TextEditingController _box = TextEditingController();
  final FocusNode _focus = FocusNode();
  final FocusNode _reviewFocus = FocusNode();
  bool _following = true;

  /// The paragraph being gone through, and the page it is a paragraph of.
  int? _reviewing;
  int? _reviewPage;
  Timer? _opening;

  /// The page is what arrived before a failure, and not all of it.
  bool _incomplete = false;

  @override
  void initState() {
    super.initState();
    // Whoever scrolled up to reread stays where they are.
    _scroll.addListener(() => _following = _scroll.position.extentAfter < 64);
    // The box asks for the focus only where nothing has it. Coming from a
    // menu something had, and the focus was left on a button of the toolbar.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _finder.stop();
    _scroll.dispose();
    _box.dispose();
    _focus.dispose();
    _reviewFocus.dispose();
    _opening?.cancel();
    super.dispose();
  }

  void _follow([int tries = 4]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_following || !_scroll.hasClients) return;
      // Whoever goes through the conversation stays at their paragraph.
      if (_reviewing != null) return;
      if (_scroll.position.extentAfter <= 0) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
      // Lines not laid out yet only have an estimated height.
      if (tries > 1) _follow(tries - 1);
    });
  }

  void _send(AppState state) {
    if (state.isLoading) return;
    // Gopher asks in one line.
    final question = _box.text
        .replaceAll(RegExp(r'\s*[\r\n\t]+\s*'), ' ')
        .trim();
    if (question.isEmpty) return;
    _box.clear();
    _following = true;
    _reviewing = null;
    state.askChat(question);
    _focus.requestFocus();
  }

  KeyEventResult _onKey(AppState state, KeyEvent event) {
    final enter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (event is! KeyDownEvent ||
        !enter ||
        HardwareKeyboard.instance.isShiftPressed ||
        _box.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    _send(state);
    return KeyEventResult.handled;
  }

  /// Reads out one paragraph, with where it is and who asked. Asked for by
  /// the person, so it is said at once, in place of what was being said.
  void _read(Review review, int index, {bool assertive = true}) {
    _opening?.cancel();
    final part = review.parts[index];
    final place = t.reviewPosition(index + 1, review.parts.length);
    final words = part.isQuestion
        ? t.reviewQuestion(part.text)
        : part.isLink
        ? t.reviewLink(part.text)
        : part.text;
    _finder.goTo(part.first);
    Speech.say('$place. $words', assertive: assertive);
  }

  void _review(AppState state, Review review) {
    if (review.isEmpty) return;
    setState(() {
      _reviewing = review.start;
      _reviewPage = state.pageId;
    });
    _reviewFocus.requestFocus();
    _finder.goTo(review.parts[review.start].first);
    // A screen reader names the button the focus lands on. Said at the same
    // moment, the paragraph would be cut off by that, so it waits its turn.
    _opening?.cancel();
    _opening = Timer(_afterFocus, () {
      if (mounted && _reviewing == review.start) {
        _read(review, review.start, assertive: false);
      }
    });
  }

  void _step(Review review, int by) {
    final at = _reviewing;
    if (at == null) return;
    // What was about to be read is no longer what was asked for.
    _opening?.cancel();
    final to = at + by;
    if (to < 0 || to >= review.parts.length) {
      // Said, and the buttons stay: one that goes away takes the focus along.
      Speech.say(
        to < 0
            ? t.reviewStart
            : _incomplete
            ? t.reviewEndIncomplete
            : t.reviewEnd,
        assertive: true,
      );
      return;
    }
    setState(() => _reviewing = to);
    _read(review, to);
  }

  /// Back to the box, with what was typed in it and the caret where it was.
  void _leaveReview() {
    if (_reviewing == null) return;
    final typed = _box.value;
    _opening?.cancel();
    setState(() => _reviewing = null);
    _focus.requestFocus();
    _box.value = typed;
  }

  /// Escape ends the review from anywhere on the chat page: the focus may
  /// have been moved on to the box or to another button.
  KeyEventResult _onReviewKey(KeyEvent event) {
    if (_reviewing == null ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    _leaveReview();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final items = state.chatItems;
    final lines = items
        .where(
          (item) =>
              item.type != GopherItemType.search &&
              item.type != GopherItemType.directory,
        )
        .toList();
    // Only until the first words of the answer.
    if (!state.isLoading || lines.isEmpty || !lines.last.isChatStatus) {
      lines.removeWhere((item) => item.isChatStatus);
    }
    final fresh = items
        .where((i) => i.isSearchItem && i.selector == '/chat')
        .firstOrNull;
    final hasConversation = items.any(
      (i) => i.isSearchItem && i.selector.startsWith('/chat/'),
    );
    // Another page, or an answer on its way: its paragraphs are others.
    if (state.isLoading || state.pageId != _reviewPage) _reviewing = null;
    final review = state.isLoading ? const Review([], 0) : Review.of(items);
    _incomplete = state.error != null && state.partialMenu != null;
    // Back from a link opened in review: on from that link.
    final link = _reviewing == null ? state.takeReviewPlace() : null;
    // The same link, wherever it is now.
    final place = link == null ? null : review.placeOf(link);
    if (link != null && place == null) {
      // Gone: the conversation is no longer the one that was gone through,
      // and what it says now is private. None of it is read unasked.
      Speech.say(t.conversationUpdated);
    }
    if (place != null) {
      _reviewing = place;
      _reviewPage = state.pageId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _reviewing != place) return;
        _reviewFocus.requestFocus();
        _finder.goTo(review.parts[place].first);
        _opening?.cancel();
        _opening = Timer(_afterFocus, () {
          if (mounted && _reviewing == place) {
            _read(review, place, assertive: false);
          }
        });
      });
    }
    final at = _reviewing != null && _reviewing! < review.parts.length
        ? review.parts[_reviewing!]
        : null;
    if (at == null) _reviewing = null;
    final find = FindState.of(context);
    find?.report([for (final line in lines) line.displayText]);
    _finder.follow(find);
    // Someone looking for a word is not reading the end of the answer.
    if (find == null || find.query.isEmpty) _follow();
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) => _onReviewKey(event),
      child: _page(context, state, lines, review, at, fresh, hasConversation),
    );
  }

  Widget _page(
    BuildContext context,
    AppState state,
    List<GopherItem> lines,
    Review review,
    ReviewPart? at,
    GopherItem? fresh,
    bool hasConversation,
  ) {
    // Whatever else the server offers: earlier conversations, delete this one.
    final menus = state.chatItems.where(
      (i) => i.type == GopherItemType.directory,
    );
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SelectionArea(
              child: ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: lines.length,
                itemBuilder: (context, index) => _finder.keep(
                  index,
                  _ChatLine(
                    item: lines[index],
                    line: index,
                    marked:
                        at != null &&
                        !at.isLink &&
                        index >= at.first &&
                        index <= at.last,
                  ),
                ),
              ),
            ),
          ),
          if (state.error != null) _problem(context, state),
          if (at != null)
            FocusTraversalGroup(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ExcludeSemantics(
                      child: Text(
                        t.reviewPosition(_reviewing! + 1, review.parts.length),
                      ),
                    ),
                    OutlinedButton(
                      onPressed: () => _step(review, -1),
                      child: Text(t.reviewPrevious),
                    ),
                    OutlinedButton(
                      focusNode: _reviewFocus,
                      onPressed: () => _step(review, 1),
                      child: Text(t.reviewNext),
                    ),
                    OutlinedButton(
                      onPressed: () => _read(review, _reviewing!),
                      child: Text(t.reviewRepeat),
                    ),
                    if (at.isLink)
                      OutlinedButton(
                        onPressed: () => state.openFromReview(at.link!),
                        child: Text(t.reviewOpenLink),
                      ),
                    OutlinedButton(
                      onPressed: _leaveReview,
                      child: Text(t.backToQuestion),
                    ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Focus(
                    // Only listens for Enter. Able to take the focus it
                    // was a stop for Tab with no name, before the box.
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) => _onKey(state, event),
                    // A thing of its own: without this the page itself
                    // became the text field, with the buttons inside it.
                    child: Semantics(
                      container: true,
                      child: TextField(
                        controller: _box,
                        focusNode: _focus,
                        autofocus: true,
                        minLines: 1,
                        maxLines: 5,
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.newline,
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(_maxQuestion),
                        ],
                        decoration: InputDecoration(
                          hintText: t.yourQuestion,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (state.isLoading)
                  OutlinedButton.icon(
                    onPressed: state.cancelLoading,
                    icon: const Icon(Icons.close),
                    label: Text(t.cancel),
                  )
                else
                  FilledButton.icon(
                    onPressed: () => _send(state),
                    icon: const Icon(Icons.send),
                    label: Text(t.ask),
                  ),
              ],
            ),
          ),
          if (!state.isLoading)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Wrap(
                spacing: 8,
                children: [
                  if (at == null && !review.isEmpty)
                    TextButton.icon(
                      onPressed: () => _review(state, review),
                      icon: const Icon(Icons.record_voice_over_outlined),
                      label: Text(t.reviewAnswer),
                    ),
                  if (fresh != null && hasConversation)
                    TextButton.icon(
                      onPressed: () {
                        _following = true;
                        state.navigateToItem(fresh);
                        _focus.requestFocus();
                      },
                      icon: const Icon(Icons.add_comment_outlined),
                      label: Text(fresh.displayText),
                    ),
                  for (final menu in menus)
                    TextButton.icon(
                      onPressed: () => state.navigateToItem(menu),
                      icon: Icon(_menuIcon(menu.selector)),
                      label: Text(menu.displayText),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  IconData _menuIcon(String selector) {
    if (selector == '/knowledge') return Icons.menu_book_outlined;
    if (selector.contains('/forget/')) return Icons.delete_outline;
    return Icons.history;
  }

  Widget _problem(BuildContext context, AppState state) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: CopyableText(
              state.partialMenu == null
                  ? state.error!
                  : '${state.error!}\n${t.incomplete}',
            ),
          ),
          const SizedBox(width: 8),
          if (state.canRetry)
            OutlinedButton(onPressed: state.retry, child: Text(t.retry)),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: () {
              // What arrived goes with it: nothing of it is read after that.
              if (_incomplete) _leaveReview();
              state.clearError();
            },
            child: Text(t.dismiss),
          ),
        ],
      ),
    );
  }
}

class _ChatLine extends StatelessWidget {
  final GopherItem item;
  final int line;

  /// Part of the paragraph being gone through.
  final bool marked;

  const _ChatLine({
    required this.item,
    required this.line,
    this.marked = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = item.displayText;
    if (text.isEmpty) return const SizedBox(height: 12);
    final style = Theme.of(context).textTheme.bodyMedium;
    if (marked) {
      return ColoredBox(
        color: scheme.secondaryContainer,
        child: _ChatLine(item: item, line: line),
      );
    }
    if (item.isChatStatus) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 1),
        child: _Dots(
          text: text,
          style: style?.copyWith(color: scheme.onSurface),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 1),
      child: FoundText(
        text,
        line: line,
        style: item.type == GopherItemType.error
            ? style?.copyWith(color: scheme.error)
            : text.startsWith('> ')
            ? style?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.bold,
              )
            : style?.copyWith(color: scheme.onSurface),
      ),
    );
  }
}

/// One, two, three dots, while the model is silent. Twice a second on one line:
/// a smooth animation would take processor time from the model.
class _Dots extends StatefulWidget {
  final String text;
  final TextStyle? style;

  const _Dots({required this.text, this.style});

  @override
  State<_Dots> createState() => _DotsState();
}

class _DotsState extends State<_Dots> {
  late final Timer _timer;
  int _dots = 1;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      setState(() => _dots = _dots % 3 + 1);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final words = widget.text.replaceFirst(RegExp(r'[\s.]+$'), '');
    return Text('$words ${'.' * _dots}', style: widget.style);
  }
}
