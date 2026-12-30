import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Divider,
        FilledButton,
        IconButton,
        InputDecoration,
        OutlinedButton,
        PopupMenuItem,
        SelectableText,
        Switch,
        TextButton,
        TextField;

import '../../../core/channel_display.dart';
import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/scaffold/scaffold.dart' as app_scaffold;

/// Pushes the full-page privilege keys management page via `showExtend`.
Future<void> showPrivilegeKeysPage(BuildContext context) => showExtend<void>(
  context,
  props: const ExtendProps(forceFull: true),
  builder: (_) => const PrivilegeKeysPage(),
);

class PrivilegeKeysPage extends ConsumerStatefulWidget {
  const PrivilegeKeysPage({super.key});

  @override
  ConsumerState<PrivilegeKeysPage> createState() => _PrivilegeKeysPageState();
}

class _PrivilegeKeysPageState extends ConsumerState<PrivilegeKeysPage> {
  List<CorePrivilegeKey> _keys = const [];
  CoreAdminGroups _groups = const CoreAdminGroups(
    serverGroups: <CoreAdminGroup>[],
    channelGroups: <CoreAdminGroup>[],
  );
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    final controller = ref.read(sessionViewProvider.notifier);
    final keys = await controller.listPrivilegeKeys();
    final groups = await controller.listAdminGroups();
    if (!mounted) return;
    setState(() {
      if (keys != null) _keys = keys;
      if (groups != null) _groups = groups;
      _loading = false;
    });
  }

  Future<void> _copyToken(String token) async {
    await Clipboard.setData(ClipboardData(text: token));
    if (!mounted) return;
    ref
        .read(noticeCenterProvider.notifier)
        .show(
          AppLocalizations.of(context).adminPrivilegeKeyCopied,
          tone: NoticeTone.info,
        );
  }

  Future<void> _deleteKey(CorePrivilegeKey keyEntry) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .deletePrivilegeKey(keyEntry.token);
      if (mounted && ok) {
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openCreateModal() async {
    final token = await showAppModal<String>(
      context,
      title: AppLocalizations.of(context).adminPrivilegeKeyCreate,
      builder: (_) => _CreatePrivilegeKeyForm(groups: _groups),
    );
    if (token == null || !mounted) return;
    await _refresh();
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    await showAppModal<void>(
      context,
      title: l10n.adminPrivilegeKeyCreatedTitle,
      builder: (modalContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DecoratedBox(
            decoration: ShapeDecoration(
              color: modalContext.scheme.surfaceContainerHigh,
              shape: AppShape.md,
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                token,
                key: const ValueKey('admin-created-privilege-key-token'),
              ),
            ),
          ),
          const SizedBox(height: 16),
          ModalActionBar(
            actions: [
              ModalAction(
                label: l10n.commonClose,
                onPressed: () => Navigator.of(modalContext).pop(),
              ),
              ModalAction(
                key: const ValueKey('admin-created-privilege-key-copy'),
                label: l10n.adminCopy,
                tone: ModalActionTone.primary,
                onPressed: () => unawaited(_copyToken(token)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _groupLabel(CorePrivilegeKey keyEntry) {
    final list = keyEntry.kind == CorePrivilegeKeyKind.serverGroup
        ? _groups.serverGroups
        : _groups.channelGroups;
    for (final g in list) {
      if (g.id == keyEntry.groupId) return g.name;
    }
    return '#${keyEntry.groupId}';
  }

  String _channelLabel(int? channelId, List<ChannelView> channels) {
    if (channelId == null) return '';
    for (final ch in channels) {
      if (ch.id == channelId) return channelDisplayName(ch);
    }
    return '#$channelId';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final channels = ref.watch(
      sessionViewProvider.select((view) => view.channels),
    );

    return app_scaffold.Scaffold(
      backgroundColor: context.pageColor,
      title: l10n.adminPrivilegeKeys,
      actions: [
        IconButton(
          key: const ValueKey('admin-privilege-keys-create-button'),
          icon: const Icon(Icons.add_rounded),
          semanticLabel: l10n.adminPrivilegeKeyCreate,
          onPressed: _busy ? null : () => unawaited(_openCreateModal()),
        ),
      ],
      body: Builder(
        builder: (context) => Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: EdgeInsets.only(top: context.appBarInset),
            child: _loading
                ? const Center(child: ActivityIndicator(size: 36))
                : _keys.isEmpty
                ? EmptyState(
                    icon: Icons.vpn_key_outlined,
                    body: l10n.adminPrivilegeKeysEmpty,
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    itemCount: _keys.length,
                    itemBuilder: (context, index) {
                      final entry = _keys[index];
                      final typeLabel =
                          entry.kind == CorePrivilegeKeyKind.serverGroup
                          ? l10n.adminPrivilegeKeyServerGroup
                          : l10n.adminPrivilegeKeyChannelGroup;
                      final targetLabel =
                          entry.kind == CorePrivilegeKeyKind.channelGroup &&
                              entry.channelId != null
                          ? '${_groupLabel(entry)} · ${_channelLabel(entry.channelId, channels)}'
                          : _groupLabel(entry);
                      final subtitleParts = <String>[
                        if (entry.description.trim().isNotEmpty)
                          entry.description.trim(),
                        if (entry.createdAtMs != null && entry.createdAtMs! > 0)
                          formatLocalEpochDateTime(entry.createdAtMs! ~/ 1000),
                        entry.token,
                      ];
                      return ListRow(
                        key: ValueKey('admin-privilege-key-row-$index'),
                        title: Text(
                          '$typeLabel · $targetLabel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          subtitleParts.join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.texts.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              key: ValueKey('admin-privilege-key-copy-$index'),
                              icon: const Icon(Icons.copy_rounded),
                              semanticLabel: l10n.adminCopy,
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_copyToken(entry.token)),
                            ),
                            IconButton(
                              key: ValueKey(
                                'admin-privilege-key-delete-$index',
                              ),
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                color: scheme.error,
                              ),
                              semanticLabel: l10n.adminDelete,
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_deleteKey(entry)),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}

class _CreatePrivilegeKeyForm extends ConsumerStatefulWidget {
  const _CreatePrivilegeKeyForm({required this.groups});

  final CoreAdminGroups groups;

  @override
  ConsumerState<_CreatePrivilegeKeyForm> createState() =>
      _CreatePrivilegeKeyFormState();
}

class _CreatePrivilegeKeyFormState
    extends ConsumerState<_CreatePrivilegeKeyForm> {
  final _note = TextEditingController();
  CorePrivilegeKeyKind _kind = CorePrivilegeKeyKind.serverGroup;
  int? _groupId;
  int? _channelId;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.groups.serverGroups.isNotEmpty) {
      _groupId = widget.groups.serverGroups.first.id;
    } else if (widget.groups.channelGroups.isNotEmpty) {
      _kind = CorePrivilegeKeyKind.channelGroup;
      _groupId = widget.groups.channelGroups.first.id;
    }
    final channels = ref.read(sessionViewProvider).channels;
    if (channels.isNotEmpty) {
      _channelId = channels.first.id;
    }
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  bool get _canSubmit {
    if (_groupId == null || _groupId! <= 0) return false;
    if (_kind == CorePrivilegeKeyKind.channelGroup &&
        (_channelId == null || _channelId! <= 0)) {
      return false;
    }
    return true;
  }

  Future<void> _submit() async {
    if (_busy || !_canSubmit) return;
    setState(() => _busy = true);
    try {
      final token = await ref
          .read(sessionViewProvider.notifier)
          .createPrivilegeKey(
            CorePrivilegeKeyCreateInput(
              kind: _kind,
              groupId: _groupId!,
              channelId: _kind == CorePrivilegeKeyKind.channelGroup
                  ? _channelId
                  : null,
              description: _note.text.trim(),
            ),
          );
      if (mounted && token != null) {
        Navigator.of(context).pop(token);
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
    final groupCandidates = _kind == CorePrivilegeKeyKind.serverGroup
        ? widget.groups.serverGroups
        : widget.groups.channelGroups;

    String selectedGroupName = '-';
    for (final g in groupCandidates) {
      if (g.id == _groupId) {
        selectedGroupName = g.name;
        break;
      }
    }
    String selectedChannelName = '-';
    for (final ch in channels) {
      if (ch.id == _channelId) {
        selectedChannelName = channelDisplayName(ch);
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
            key: const ValueKey('admin-privilege-key-type-picker'),
            onTap: _busy ? null : open,
            customBorder: AppShape.md,
            child: ListRow(
              padding: const EdgeInsets.symmetric(vertical: 8),
              title: Text(l10n.adminPrivilegeKeyType),
              trailing: Text(
                _kind == CorePrivilegeKeyKind.serverGroup
                    ? l10n.adminPrivilegeKeyServerGroup
                    : l10n.adminPrivilegeKeyChannelGroup,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          popupBuilder: (_) => PopupMenu(
            items: [
              PopupMenuItem(
                label: l10n.adminPrivilegeKeyServerGroup,
                checked: _kind == CorePrivilegeKeyKind.serverGroup,
                onPressed: () => setState(() {
                  _kind = CorePrivilegeKeyKind.serverGroup;
                  _groupId = widget.groups.serverGroups.isNotEmpty
                      ? widget.groups.serverGroups.first.id
                      : null;
                }),
              ),
              PopupMenuItem(
                label: l10n.adminPrivilegeKeyChannelGroup,
                checked: _kind == CorePrivilegeKeyKind.channelGroup,
                onPressed: () => setState(() {
                  _kind = CorePrivilegeKeyKind.channelGroup;
                  _groupId = widget.groups.channelGroups.isNotEmpty
                      ? widget.groups.channelGroups.first.id
                      : null;
                }),
              ),
            ],
          ),
        ),
        PopupAnchor(
          placement: PopupPlacement.overAnchorEnd,
          targetBuilder: (open) => AnimatedInkWell(
            key: const ValueKey('admin-privilege-key-group-picker'),
            onTap: _busy || groupCandidates.isEmpty ? null : open,
            customBorder: AppShape.md,
            child: ListRow(
              padding: const EdgeInsets.symmetric(vertical: 8),
              title: Text(l10n.adminPrivilegeKeyTargetGroup),
              trailing: Text(
                selectedGroupName,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          popupBuilder: (_) => PopupMenu(
            items: [
              for (final group in groupCandidates)
                PopupMenuItem(
                  label: group.name,
                  checked: _groupId == group.id,
                  onPressed: () => setState(() => _groupId = group.id),
                ),
            ],
          ),
        ),
        if (_kind == CorePrivilegeKeyKind.channelGroup)
          PopupAnchor(
            placement: PopupPlacement.overAnchorEnd,
            targetBuilder: (open) => AnimatedInkWell(
              key: const ValueKey('admin-privilege-key-channel-picker'),
              onTap: _busy || channels.isEmpty ? null : open,
              customBorder: AppShape.md,
              child: ListRow(
                padding: const EdgeInsets.symmetric(vertical: 8),
                title: Text(l10n.adminPrivilegeKeyTargetChannel),
                trailing: Text(
                  selectedChannelName,
                  style: context.texts.bodyMedium?.copyWith(
                    color: context.scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            popupBuilder: (_) => PopupMenu(
              items: [
                for (final ch in channels)
                  PopupMenuItem(
                    label: channelDisplayName(ch),
                    checked: _channelId == ch.id,
                    onPressed: () => setState(() => _channelId = ch.id),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Text(l10n.adminPrivilegeKeyNote),
        const SizedBox(height: 4),
        Semantics(
          label: l10n.adminPrivilegeKeyNote,
          child: TextField(
            key: const ValueKey('admin-privilege-key-note-field'),
            controller: _note,
            enabled: !_busy,
            decoration: const InputDecoration(),
          ),
        ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('admin-privilege-key-submit'),
              label: l10n.adminCreate,
              tone: ModalActionTone.primary,
              onPressed: _busy || !_canSubmit
                  ? null
                  : () => unawaited(_submit()),
            ),
          ],
        ),
      ],
    );
  }
}
