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
        PopupMenuItem,
        Switch,
        TextButton;

import '../../../core/channel_display.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';
import 'channel_edit_sheet.dart' show collectChannelSubtreeIds;

/// Opens the move-channel modal to re-parent and reorder [channel].
Future<void> showChannelMoveDialog(BuildContext context, ChannelView channel) =>
    showAppModal<void>(
      context,
      title: AppLocalizations.of(context).adminMoveChannel,
      builder: (_) => _ChannelMoveForm(channel: channel),
    );

/// Opens the delete-channel confirmation modal, with a force-delete toggle when
/// the channel (or its descendants) currently has members.
Future<void> showChannelDeleteDialog(
  BuildContext context,
  ChannelView channel,
) => showAppModal<void>(
  context,
  title: AppLocalizations.of(context).adminDeleteChannel,
  builder: (_) => _ChannelDeleteForm(channel: channel),
);

class _ChannelMoveForm extends ConsumerStatefulWidget {
  const _ChannelMoveForm({required this.channel});

  final ChannelView channel;

  @override
  ConsumerState<_ChannelMoveForm> createState() => _ChannelMoveFormState();
}

class _ChannelMoveFormState extends ConsumerState<_ChannelMoveForm> {
  late int _parentId = widget.channel.parentId;
  late int _order = widget.channel.order ?? 0;
  bool _busy = false;

  Future<void> _move() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .moveChannel(
            channelId: widget.channel.id,
            parentId: _parentId,
            order: _order,
          );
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
    final channels = ref.watch(
      sessionViewProvider.select((view) => view.channels),
    );
    final excluded = collectChannelSubtreeIds(channels, widget.channel.id);
    final parentCandidates = [
      for (final ch in channels)
        if (!excluded.contains(ch.id)) ch,
    ];
    final siblings = [
      for (final ch in channels)
        if (ch.parentId == _parentId && ch.id != widget.channel.id) ch,
    ];

    String parentName = l10n.adminChannelParentTopLevel;
    for (final ch in parentCandidates) {
      if (ch.id == _parentId) {
        parentName = channelDisplayName(ch);
        break;
      }
    }
    String orderName = l10n.adminChannelOrderFirst;
    for (final ch in siblings) {
      if (ch.id == _order) {
        orderName = channelDisplayName(ch);
        break;
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PopupAnchor(
          placement: PopupPlacement.overAnchorEnd,
          targetBuilder: (open) => AnimatedInkWell(
            key: const ValueKey('admin-move-parent-picker'),
            onTap: _busy ? null : open,
            customBorder: AppShape.md,
            child: ListRow(
              padding: const EdgeInsets.symmetric(vertical: 8),
              title: Text(l10n.adminChannelParent),
              trailing: Text(
                parentName,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          popupBuilder: (_) => PopupMenu(
            items: [
              PopupMenuItem(
                label: l10n.adminChannelParentTopLevel,
                checked: _parentId == 0,
                onPressed: () => setState(() {
                  _parentId = 0;
                  _order = 0;
                }),
              ),
              for (final ch in parentCandidates)
                PopupMenuItem(
                  label: channelDisplayName(ch),
                  checked: _parentId == ch.id,
                  onPressed: () => setState(() {
                    _parentId = ch.id;
                    _order = 0;
                  }),
                ),
            ],
          ),
        ),
        PopupAnchor(
          placement: PopupPlacement.overAnchorEnd,
          targetBuilder: (open) => AnimatedInkWell(
            key: const ValueKey('admin-move-order-picker'),
            onTap: _busy ? null : open,
            customBorder: AppShape.md,
            child: ListRow(
              padding: const EdgeInsets.symmetric(vertical: 8),
              title: Text(l10n.adminChannelOrder),
              trailing: Text(
                orderName,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          popupBuilder: (_) => PopupMenu(
            items: [
              PopupMenuItem(
                label: l10n.adminChannelOrderFirst,
                checked: _order == 0,
                onPressed: () => setState(() => _order = 0),
              ),
              for (final ch in siblings)
                PopupMenuItem(
                  label: channelDisplayName(ch),
                  checked: _order == ch.id,
                  onPressed: () => setState(() => _order = ch.id),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('admin-move-channel-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('admin-move-channel-confirm'),
              label: l10n.adminSave,
              tone: ModalActionTone.primary,
              onPressed: _busy ? null : () => unawaited(_move()),
            ),
          ],
        ),
      ],
    );
  }
}

class _ChannelDeleteForm extends ConsumerStatefulWidget {
  const _ChannelDeleteForm({required this.channel});

  final ChannelView channel;

  @override
  ConsumerState<_ChannelDeleteForm> createState() => _ChannelDeleteFormState();
}

class _ChannelDeleteFormState extends ConsumerState<_ChannelDeleteForm> {
  bool _force = false;
  bool _busy = false;

  Future<void> _delete() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .deleteChannel(channelId: widget.channel.id, force: _force);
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
    final (:channels, :clients) = ref.watch(
      sessionViewProvider.select(
        (view) => (channels: view.channels, clients: view.clients),
      ),
    );
    final subtree = collectChannelSubtreeIds(channels, widget.channel.id);
    final occupantCount = clients
        .where((client) => subtree.contains(client.channelId))
        .length;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.adminDeleteChannelConfirm(channelDisplayName(widget.channel)),
        ),
        if (occupantCount > 0) ...[
          const SizedBox(height: 10),
          Text(
            l10n.adminDeleteChannelOccupiedHint(occupantCount),
            style: context.texts.bodySmall?.copyWith(
              color: context.scheme.error,
            ),
          ),
        ],
        const SizedBox(height: 10),
        ListRow(
          padding: EdgeInsets.zero,
          title: Text(l10n.adminDeleteChannelForce),
          trailing: Switch(
            key: const ValueKey('admin-delete-channel-force-switch'),
            semanticLabel: l10n.adminDeleteChannelForce,
            value: _force,
            onChanged: _busy ? null : (value) => setState(() => _force = value),
          ),
        ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('admin-delete-channel-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('admin-delete-channel-confirm'),
              label: l10n.adminDelete,
              tone: ModalActionTone.destructive,
              onPressed: _busy ? null : () => unawaited(_delete()),
            ),
          ],
        ),
      ],
    );
  }
}
