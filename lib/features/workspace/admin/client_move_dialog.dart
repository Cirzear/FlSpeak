import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Divider,
        FilledButton,
        IconButton,
        OutlinedButton,
        Switch,
        TextButton;

import '../../../core/channel_display.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';
import '../widgets/channel_tree_model.dart';

/// Opens a modal displaying the flattened indented channel tree so an admin can
/// move [client] to another channel with one tap.
Future<void> showClientMoveDialog(BuildContext context, ClientView client) =>
    showAppModal<void>(
      context,
      title: AppLocalizations.of(context).adminMoveMemberTitle(client.nickname),
      builder: (_) => _ClientMoveList(client: client),
    );

class _ClientMoveList extends ConsumerStatefulWidget {
  const _ClientMoveList({required this.client});

  final ClientView client;

  @override
  ConsumerState<_ClientMoveList> createState() => _ClientMoveListState();
}

class _ClientMoveListState extends ConsumerState<_ClientMoveList> {
  bool _busy = false;

  Future<void> _moveTo(ChannelView channel) async {
    if (_busy || channel.id == widget.client.channelId) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .moveClientAdmin(widget.client, channel.id);
      if (mounted && ok) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final channels = ref.watch(
      sessionViewProvider.select((view) => view.channels),
    );
    final flattened = flattenChannelTree(
      channels: channels,
      clients: const <ClientView>[],
      collapsedChannelIds: const <int>{},
    );
    final rows = flattened.rows.whereType<ChannelTreeChannelRow>().toList();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final row in rows)
                  Padding(
                    padding: EdgeInsets.only(left: row.depth * 14.0),
                    child: AnimatedInkWell(
                      key: ValueKey('admin-move-target-${row.channel.id}'),
                      customBorder: AppShape.md,
                      onTap: _busy || row.channel.id == widget.client.channelId
                          ? null
                          : () => unawaited(_moveTo(row.channel)),
                      child: ListRow(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        title: Text(
                          channelDisplayName(row.channel),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.texts.bodyMedium?.copyWith(
                            color: row.channel.id == widget.client.channelId
                                ? scheme.onSurfaceVariant
                                : scheme.onSurface,
                          ),
                        ),
                        trailing: row.channel.id == widget.client.channelId
                            ? Icon(
                                Icons.check_rounded,
                                size: IconSizes.small + 2,
                                color: scheme.primary,
                              )
                            : null,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        ModalActionBar(
          actions: [
            ModalAction(
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ],
    );
  }
}
