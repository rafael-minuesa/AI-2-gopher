import 'package:flutter/material.dart';

/// A message that can be selected and copied with the mouse, and is plain
/// text to a screen reader.
///
/// Not a text field: a read-only field has no name, and on Linux its role
/// went to whatever held it, so a screen reader said "read only text" before
/// every control of the page. A thing of its own, so its words do not become
/// the name of the page. No stop for Tab: it would be a silent one, and the
/// message is said when it appears.
class CopyableText extends StatefulWidget {
  final String text;
  final TextStyle? style;

  const CopyableText(this.text, {super.key, this.style});

  @override
  State<CopyableText> createState() => _CopyableTextState();
}

class _CopyableTextState extends State<CopyableText> {
  final FocusNode _focus = FocusNode(skipTraversal: true);

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    child: SelectionArea(
      focusNode: _focus,
      child: Text(widget.text, style: widget.style),
    ),
  );
}
