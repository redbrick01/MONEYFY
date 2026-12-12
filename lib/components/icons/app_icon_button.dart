import 'package:flutter/material.dart';

import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'app_icon.dart';

class AppIconButton extends StatelessWidget {
  const AppIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    this.onPressed,
    this.color,
    this.size,
  });

  final String tooltip;
  final AppIconName icon;
  final VoidCallback? onPressed;
  final Color? color;
  final double? size;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      constraints: BoxConstraints(
        minWidth: VisualSpec.icon.minTapTarget,
        minHeight: VisualSpec.icon.minTapTarget,
      ),
      visualDensity: VisualDensity.standard,
      icon: AppIcon(
        icon,
        size: size ?? VisualSpec.icon.sizeDefault,
        color: color,
      ),
    );
  }
}

class AppExpandIconButton extends StatelessWidget {
  const AppExpandIconButton({
    super.key,
    required this.label,
    required this.expanded,
    required this.onPressed,
  });

  final String label;
  final bool expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      expanded: expanded,
      label: '$label ${expanded ? '접기' : '펼치기'}',
      child: IconButton(
        alignment: const Alignment(0, -0.5),
        padding: EdgeInsets.zero,
        icon: AppIcon(
          expanded ? AppIconName.expandLess : AppIconName.expandMore,
          color: context.colors.neutralTextMuted,
        ),
        onPressed: onPressed,
      ),
    );
  }
}
