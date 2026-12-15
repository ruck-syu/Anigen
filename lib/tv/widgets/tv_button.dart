import 'package:flutter/material.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_focusable.dart';

class TvButton extends StatelessWidget {
  const TvButton({
    super.key,
    required this.label,
    required this.onSelect,
    this.icon,
    this.subtitle,
    this.focusNode,
    this.autofocus = false,
    this.primary = false,
  }) : iconOnly = false;

  const TvButton.icon({
    super.key,
    required this.label,
    required this.icon,
    required this.onSelect,
    this.focusNode,
    this.autofocus = false,
  }) : iconOnly = true,
       primary = false,
       subtitle = null;

  final String label;
  final IconData? icon;
  final String? subtitle;
  final bool primary;
  final bool iconOnly;
  final FocusNode? focusNode;
  final bool autofocus;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) => TvFocusable(
    focusNode: focusNode,
    autofocus: autofocus,
    onSelect: onSelect,
    child: Container(
      height: subtitle == null ? 50 : 68,
      padding: EdgeInsets.symmetric(horizontal: iconOnly ? 12 : 20),
      decoration: BoxDecoration(
        color: primary ? accent : panel,
        borderRadius: TvStyle.radius,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 10,
        children: [
          if (icon != null)
            Icon(icon, size: 26, semanticLabel: iconOnly ? label : null),
          if (!iconOnly)
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    label,
                    style: TvStyle.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      style: const TextStyle(fontSize: 16),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

class TvChip extends StatelessWidget {
  const TvChip({
    super.key,
    required this.label,
    required this.onSelect,
    this.focusNode,
    this.selected = false,
  });
  final String label;
  final FocusNode? focusNode;
  final bool selected;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) => TvFocusable(
    focusNode: focusNode,
    onSelect: onSelect,
    child: Container(
      constraints: const BoxConstraints(maxWidth: 320),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: selected ? const Color(0xff531c27) : panel,
        borderRadius: TvStyle.radius,
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TvStyle.label,
      ),
    ),
  );
}
