import 'package:flutter/material.dart';

/// A button that shows only an icon, and says what it does.
///
/// A tooltip alone names it nowhere a screen reader on Linux can hear:
/// Flutter 3.32 there passes a button's label and not its tooltip, so Orca
/// said "button" for each of them. The name is the button's label, and the
/// tooltip is kept for the eye without being read a second time elsewhere.
class NamedIconButton extends StatelessWidget {
  /// What a screen reader says. Where several of one kind are on a page it
  /// says which: "Delete bookmark Floodgap", never a bare "Delete".
  final String name;

  /// What is shown on hover, when shorter than the name.
  final String? tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool? isSelected;

  const NamedIconButton({
    super.key,
    required this.name,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.isSelected,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip ?? name,
      excludeFromSemantics: true,
      child: IconButton(
        icon: Icon(icon, semanticLabel: name),
        isSelected: isSelected,
        onPressed: onPressed,
      ),
    );
  }
}
