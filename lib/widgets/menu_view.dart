import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/gopher_item.dart';
import '../services/app_state.dart';
import '../services/find_state.dart';
import '../services/speech.dart';
import 'find_bar.dart';
import '../l10n/l10n.dart';

class MenuView extends StatefulWidget {
  final List<GopherItem> items;

  /// More lines are on their way; keep the newest in sight.
  final bool follow;

  /// The page of the AI-2 chat's saved conversations, or one that belongs
  /// to it. Someone who does not see it is told what it is, and starts on
  /// its list instead of on the toolbar. Any other menu is left as it is.
  final bool conversations;

  const MenuView({
    super.key,
    required this.items,
    this.follow = false,
    this.conversations = false,
  });

  @override
  State<MenuView> createState() => _MenuViewState();
}

class _MenuViewState extends State<MenuView> {
  final ScrollController _scroll = ScrollController();
  late final ListFinder _finder = ListFinder(_scroll);
  static const _afterFocus = Duration(milliseconds: 600);
  final FocusNode _start = FocusNode();

  /// What lets the text be selected takes the focus for copying, but is no
  /// stop for Tab: it has no name, and going up a long list it came between
  /// two rows.
  final FocusNode _selection = FocusNode(skipTraversal: true);
  int? _startAt;
  Timer? _heading;

  @override
  void initState() {
    super.initState();
    final state = context.read<AppState>();
    final page = state.pageId;
    _scroll.addListener(() => state.notePlace(page, offset: _scroll.offset));
    if (!widget.conversations) {
      _comeBack(state.place);
      return;
    }
    _startAt = _whereToStart(widget.items, state.chosenConversation);
    // What the page says of itself, in the server's words and language:
    // its lines before the first thing to choose.
    final heading = widget.items
        .takeWhile((item) => item.type == GopherItemType.info)
        .map((item) => item.displayText.trim())
        .where((text) => text.isNotEmpty)
        .join('\n');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_startAt != null) {
        // A distant row needs to be built before it can receive focus.
        if (_start.context == null) _finder.goTo(_startAt!);
        _start.requestFocus();
      }
      // A screen reader names what the focus lands on. Said at the same
      // moment the heading would be cut off by that, so it waits its turn.
      _heading = Timer(_afterFocus, () {
        if (mounted) Speech.say(heading);
      });
    });
  }

  /// A page someone comes back to is shown where they left it, with the
  /// keyboard and a screen reader on the line they had chosen.
  void _comeBack(PagePlace? place) {
    if (place == null) return;
    final line = place.line;
    if (line != null && line < widget.items.length) _startAt = line;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _finder.goToOffset(place.offset);
      if (!mounted || _startAt == null) return;
      // A distant row needs to be built before it can receive focus.
      if (_start.context == null) _finder.goTo(_startAt!);
      _start.requestFocus();
    });
  }

  /// The conversation last chosen here, if the list still has it, or else
  /// the first one, or else the way to start one. On a deletion prompt,
  /// the link back to the list keeps all conversations.
  static int? _whereToStart(List<GopherItem> items, String? chosen) {
    bool opens(GopherItem item) =>
        item.type == GopherItemType.search && item.address.isLocalChat;
    bool saved(GopherItem item) =>
        opens(item) && item.selector.startsWith('/chat/');
    var at = chosen == null
        ? -1
        : items.indexWhere((i) => saved(i) && i.selector == chosen);
    if (at < 0) at = items.indexWhere(saved);
    if (at < 0) at = items.indexWhere(opens);
    if (at < 0) {
      at = items.indexWhere(
        (item) =>
            item.type == GopherItemType.directory &&
            item.address.isLoopback &&
            item.selector == '/chats',
      );
    }
    return at < 0 ? null : at;
  }

  @override
  void didUpdateWidget(MenuView old) {
    super.didUpdateWidget(old);
    // Whoever scrolled up to reread stays where they are.
    if (old.follow &&
        widget.items.length > old.items.length &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 64) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  @override
  void dispose() {
    _finder.stop();
    _scroll.dispose();
    _start.dispose();
    _selection.dispose();
    _heading?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final find = FindState.of(context);
    find?.report([for (final item in widget.items) item.displayText]);
    _finder.follow(find);
    // The list is gone through to its end before Tab leaves it. Left to the
    // window's order, a row below the visible part came after the bar at the
    // bottom, and every second Tab landed there.
    return FocusTraversalGroup(
      child: SelectionArea(
        focusNode: _selection,
        child: ListView.builder(
          controller: _scroll,
          itemCount: widget.items.length,
          itemBuilder: (context, index) => _finder.keep(
            index,
            _MenuItemTile(
              item: widget.items[index],
              line: index,
              focusNode: index == _startAt ? _start : null,
              conversations: widget.conversations,
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuItemTile extends StatelessWidget {
  final GopherItem item;
  final int line;

  final FocusNode? focusNode;
  final bool conversations;

  const _MenuItemTile({
    required this.item,
    required this.line,
    this.focusNode,
    this.conversations = false,
  });

  @override
  Widget build(BuildContext context) {
    // Info items are not clickable
    if (item.type == GopherItemType.info) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
        child: FoundText(
          item.displayText,
          line: line,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    // Error items
    if (item.type == GopherItemType.error) {
      return ListTile(
        leading: const Icon(Icons.error, color: Colors.red),
        title: FoundText(
          item.displayText,
          line: line,
          style: const TextStyle(color: Colors.red),
        ),
      );
    }

    // Navigable items
    return ListTile(
      focusNode: focusNode,
      leading: _getIcon(item.type),
      title: FoundText(item.displayText, line: line),
      // The address only says something about another computer.
      subtitle:
          (item.type == GopherItemType.directory ||
                  item.type == GopherItemType.file) &&
              !item.address.isLoopback
          ? Text(
              '${item.host}:${item.port}',
              style: Theme.of(context).textTheme.bodySmall,
            )
          : null,
      trailing: item.type.isNavigable ? const Icon(Icons.chevron_right) : null,
      onTap: item.type.isNavigable
          ? () {
              final state = context.read<AppState>();
              // Back comes to this line again.
              state.notePlace(state.pageId, line: line);
              if (item.type == GopherItemType.search &&
                  !item.address.isLocalChat) {
                _showSearchDialog(context, item);
              } else {
                // Coming back to the list goes on from this conversation.
                if (conversations && item.address.isLocalChat) {
                  state.chosenConversation = item.selector;
                }
                state.navigateToItem(item);
              }
            }
          : null,
    );
  }

  Widget _getIcon(GopherItemType type) {
    IconData iconData;
    Color? color;

    switch (type) {
      case GopherItemType.directory:
        iconData = Icons.folder;
        color = Colors.blue;
        break;
      case GopherItemType.file:
        iconData = Icons.description;
        color = Colors.grey;
        break;
      case GopherItemType.search:
        iconData = Icons.search;
        color = Colors.green;
        break;
      case GopherItemType.gif:
      case GopherItemType.image:
        iconData = Icons.image;
        color = Colors.purple;
        break;
      case GopherItemType.binary:
      case GopherItemType.binhex:
      case GopherItemType.dos:
        iconData = Icons.file_download;
        color = Colors.orange;
        break;
      case GopherItemType.html:
        iconData = Icons.language;
        color = Colors.teal;
        break;
      case GopherItemType.error:
        iconData = Icons.error;
        color = Colors.red;
        break;
      case GopherItemType.info:
        iconData = Icons.info;
        color = Colors.grey;
        break;
      case GopherItemType.telnet:
      case GopherItemType.tn3270:
        iconData = Icons.terminal;
        color = Colors.cyan;
        break;
      default:
        iconData = Icons.insert_drive_file;
        color = Colors.grey;
    }

    return Icon(iconData, color: color);
  }

  Future<void> _showSearchDialog(BuildContext context, GopherItem item) async {
    var query = '';
    // A search item on this computer is answered, often by a language model.
    // The Knowledge Packs are searched instead, apart from any conversation.
    final address = GopherAddress(
      host: item.host,
      port: item.port,
      selector: item.selector,
      type: item.type,
    );
    final knowledge = address.isLocalKnowledgeSearch;
    final asking = address.isLoopback && !knowledge;

    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(item.displayText),
        content: TextFormField(
          onChanged: (value) => query = value,
          decoration: InputDecoration(
            labelText: knowledge
                ? t.knowledgeSearchQuery
                : asking
                ? t.yourQuestion
                : t.searchQuery,
            border: const OutlineInputBorder(),
            prefixIcon: Icon(asking ? Icons.question_answer : Icons.search),
          ),
          autofocus: true,
          onFieldSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(t.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, query),
            child: Text(asking ? t.ask : t.search),
          ),
        ],
      ),
    );

    if (result != null && result.isNotEmpty && context.mounted) {
      await context.read<AppState>().search(item, result);
    }
  }
}
