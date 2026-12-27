import 'dart:typed_data';

import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Checkbox,
        Chip,
        Divider,
        FilledButton,
        IconButton,
        LinearProgressIndicator,
        OutlinedButton,
        Switch,
        TextButton;

import '../core/server_icon.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'monogram.dart';
import 'prism.dart';

Future<ServerIconChoice?> showServerIconPicker(
  BuildContext context,
  ServerIconChoice selected, {
  Uint8List? serverIconBytes,
}) => showAppModal<ServerIconChoice>(
  context,
  title: AppLocalizations.of(context).serverIconTitle,
  builder: (context) => ServerIconGrid(
    selected: selected,
    serverIconBytes: serverIconBytes,
    onSelected: (icon) => Navigator.of(context).pop(icon),
  ),
);

class ServerIconGrid extends StatelessWidget {
  const ServerIconGrid({
    required this.selected,
    required this.onSelected,
    this.serverIconBytes,
    super.key,
  });

  final ServerIconChoice selected;
  final ValueChanged<ServerIconChoice> onSelected;
  final Uint8List? serverIconBytes;

  static const int _columns = 5;
  static const double _iconSize = 44;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final l10n = AppLocalizations.of(context);
    final choices = <ServerIconChoice>[
      ServerIconChoice.auto,
      for (final preset in ServerIcon.values) ServerIconChoice.preset(preset),
    ];
    final rowCount = (choices.length + _columns - 1) ~/ _columns;

    Widget buildTile(ServerIconChoice icon) => Semantics(
      key: ValueKey('server-icon-${icon.id}'),
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: selected == icon,
      selected: selected == icon,
      enabled: true,
      label: icon.label(l10n),
      onTap: () => onSelected(icon),
      child: ExcludeSemantics(
        child: AnimatedInkWell(
          onTap: () => onSelected(icon),
          borderRadius: Radii.largeAll,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ServerIconGlyph(
                  choice: icon,
                  serverIconBytes: serverIconBytes,
                  size: _iconSize,
                  frameColor: selected == icon
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHigh,
                  useAutoGlyph: true,
                  fallbackColor: selected == icon
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(height: 4),
                Text(
                  icon.label(l10n),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.labelSmall?.copyWith(
                    color: selected == icon
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        for (var row = 0; row < rowCount; row++)
          Row(
            spacing: 4,
            children: [
              for (var col = 0; col < _columns; col++)
                Expanded(
                  child: row * _columns + col < choices.length
                      ? buildTile(choices[row * _columns + col])
                      : const SizedBox.shrink(),
                ),
            ],
          ),
      ],
    );
  }
}
