import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../services/app_state.dart';
import '../l10n/l10n.dart';
import 'named_icon_button.dart';

class AddressBar extends StatefulWidget {
  const AddressBar({super.key});

  @override
  State<AddressBar> createState() => _AddressBarState();
}

class _AddressBarState extends State<AddressBar> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(8.0),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.2),
          ),
        ),
      ),
      child: Consumer<AppState>(
        builder: (context, state, child) {
          // Update text field when address changes from navigation
          if (state.currentAddress != null &&
              !_focusNode.hasFocus &&
              _controller.text != state.currentAddress!.shownUrl) {
            _controller.text = state.currentAddress!.shownUrl;
          }

          return Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  decoration: InputDecoration(
                    hintText: t.enterUrl,
                    prefixIcon: const Icon(Icons.public),
                    suffixIcon: _controller.text.isNotEmpty
                        ? NamedIconButton(
                            name: t.clearAddress,
                            icon: Icons.clear,
                            onPressed: () {
                              _controller.clear();
                              // Back in the field, to type the next address.
                              // Left on a button that is gone with the text,
                              // the field would take the page's address
                              // again the moment it is built.
                              _focusNode.requestFocus();
                              setState(() {});
                            },
                          )
                        : null,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (value) {
                    if (value.isNotEmpty) {
                      _navigate(context, value);
                    }
                  },
                  textInputAction: TextInputAction.go,
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _controller.text.isNotEmpty
                    ? () => _navigate(context, _controller.text)
                    : null,
                icon: const Icon(Icons.arrow_forward),
                label: Text(t.go),
              ),
            ],
          );
        },
      ),
    );
  }

  void _navigate(BuildContext context, String url) {
    context.read<AppState>().navigate(url.trim());
    _focusNode.unfocus();
  }
}
