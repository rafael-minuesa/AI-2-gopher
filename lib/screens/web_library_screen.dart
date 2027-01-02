import '../widgets/copyable_text.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../services/app_state.dart';
import '../services/saved_page.dart';
import '../services/native_companion.dart';
import '../companion/client.dart';
import '../l10n/l10n.dart';
import '../widgets/named_icon_button.dart';

class WebLibraryScreen extends StatefulWidget {
  final CompanionClient? client;
  const WebLibraryScreen({super.key, this.client});
  @override
  State<WebLibraryScreen> createState() => _WebLibraryScreenState();
}

class _WebLibraryScreenState extends State<WebLibraryScreen> {
  List<dynamic> _pages = [];
  String? _error;
  bool _loading = true;
  CompanionClient get _client => widget.client ?? NativeCompanion.client;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _client.request({'action': 'list'}, start: true);
      if (mounted) {
        setState(() {
          _pages = result['pages'] as List;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  Future<void> _remove(Map<String, dynamic> page) async {
    final state = context.read<AppState>();
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.removeSavedCopyQuestion),
        content: Text(_name(page)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(t.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.remove),
          ),
        ],
      ),
    );
    if (remove != true) return;
    try {
      await _client.request({'action': 'remove', 'id': page['id']});
      state.savedPageRemoved('${page['id']}');
      await _load();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
        });
      }
    }
  }

  /// What a saved copy is called where it is removed: its title, and only
  /// as much more as tells it from the other copies. That is where it came
  /// from, then when it was saved, then its place among those still alike.
  String _name(Map<String, dynamic> page) {
    String text(Map<dynamic, dynamic> p, String key) =>
        (p[key] as String?) ?? '';
    final parts = [text(page, 'title')];
    var alike = _pages.cast<Map<dynamic, dynamic>>().where(
      (p) => p['title'] == page['title'],
    );
    for (final key in ['source', 'capturedAt']) {
      if (alike.length < 2) break;
      final value = text(page, key);
      if (value.isNotEmpty) parts.add(value);
      alike = alike.where((p) => text(p, key) == value);
    }
    if (alike.length > 1) {
      final place = alike.toList().indexWhere((p) => identical(p, page)) + 1;
      parts.add(t.copyPlace(place, alike.length));
    }
    return parts.join(', ');
  }

  Future<void> _stop() async {
    try {
      await _client.request({'action': 'stop'});
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(t.servingStopped)));
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(t.savedWebPages),
      actions: [
        NamedIconButton(
          onPressed: _loading ? null : _load,
          icon: Icons.refresh,
          name: t.refreshLibrary,
        ),
        TextButton(
          onPressed: _loading || _error != null ? null : _stop,
          child: Text(t.stopServing),
        ),
      ],
    ),
    body: _loading
        ? const Center(child: CircularProgressIndicator())
        : Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(t.libraryIntro),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: CopyableText(_error!),
                ),
              if (_error != null)
                TextButton(onPressed: _load, child: Text(t.tryAgain)),
              if (_pages.isEmpty && _error == null)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(t.libraryEmpty),
                ),
              Expanded(
                child: ListView.builder(
                  itemCount: _pages.length,
                  itemBuilder: (context, index) {
                    final page = _pages[index] as Map<String, dynamic>;
                    return ListTile(
                      leading: const Icon(Icons.description_outlined),
                      title: Text(page['title'] as String),
                      subtitle: Text(page['source'] as String),
                      onTap: page['url'] == null
                          ? null
                          : () {
                              final state = context.read<AppState>();
                              Navigator.pop(context);
                              state.selectTab(0);
                              state.navigate(
                                SavedPage.opening(page['url'] as String),
                                title: page['title'] as String,
                              );
                            },
                      trailing: NamedIconButton(
                        icon: Icons.delete_outline,
                        name: t.removeSavedCopyNamed(_name(page)),
                        tooltip: t.removeSavedCopy,
                        onPressed: () => _remove(page),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
  );
}
