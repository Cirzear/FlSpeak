import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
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
        Switch,
        TextButton,
        TextField;

import '../../../core/channel_display.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/glyph_segmented_control.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/scaffold/scaffold.dart' as app_scaffold;

/// Pushes the full-page server & channel groups management page via `showExtend`.
Future<void> showGroupsPage(BuildContext context) => showExtend<void>(
  context,
  props: const ExtendProps(forceFull: true),
  builder: (_) => const GroupsPage(),
);

class GroupsPage extends ConsumerStatefulWidget {
  const GroupsPage({super.key});

  @override
  ConsumerState<GroupsPage> createState() => _GroupsPageState();
}

class _GroupsPageState extends ConsumerState<GroupsPage> {
  GroupKind _kind = GroupKind.server;
  CoreAdminGroups _groups = const CoreAdminGroups(
    serverGroups: <CoreAdminGroup>[],
    channelGroups: <CoreAdminGroup>[],
  );
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    final groups = await ref
        .read(sessionViewProvider.notifier)
        .listAdminGroups();
    if (!mounted) return;
    setState(() {
      if (groups != null) _groups = groups;
      _loading = false;
    });
  }

  List<CoreAdminGroup> get _activeList =>
      _kind == GroupKind.server ? _groups.serverGroups : _groups.channelGroups;

  Future<void> _openCreateGroup({CoreAdminGroup? copySource}) async {
    final created = await showAppModal<bool>(
      context,
      title: copySource != null
          ? AppLocalizations.of(context).adminGroupCopy
          : AppLocalizations.of(context).adminGroupCreate,
      builder: (_) => _CreateGroupForm(
        kind: _kind,
        existingGroups: _activeList,
        initialSource: copySource,
      ),
    );
    if (created == true && mounted) {
      await _refresh();
    }
  }

  Future<void> _openRenameGroup(CoreAdminGroup group) async {
    final renamed = await showAppModal<bool>(
      context,
      title: AppLocalizations.of(context).adminGroupRename,
      builder: (_) => _RenameGroupForm(group: group),
    );
    if (renamed == true && mounted) {
      await _refresh();
    }
  }

  Future<void> _openDeleteGroup(CoreAdminGroup group) async {
    final deleted = await showAppModal<bool>(
      context,
      title: AppLocalizations.of(context).adminGroupDelete,
      builder: (_) => _DeleteGroupForm(group: group),
    );
    if (deleted == true && mounted) {
      await _refresh();
    }
  }

  void _openGroupMembers(CoreAdminGroup group) {
    unawaited(
      showSheet<void>(
        context: context,
        builder: (_) => _GroupMembersSheet(group: group),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final list = _activeList;

    return app_scaffold.Scaffold(
      backgroundColor: context.pageColor,
      title: l10n.adminGroups,
      actions: [
        IconButton(
          key: const ValueKey('admin-groups-create-button'),
          icon: const Icon(Icons.add_rounded),
          semanticLabel: l10n.adminGroupCreate,
          onPressed: () => unawaited(_openCreateGroup()),
        ),
      ],
      body: Builder(
        builder: (context) => Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: EdgeInsets.only(top: context.appBarInset),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: GlyphSegmentedControl<GroupKind>(
                    key: const ValueKey('admin-groups-kind-segment'),
                    value: _kind,
                    onChanged: (next) => setState(() => _kind = next),
                    segments: [
                      GlyphSegment<GroupKind>(
                        value: GroupKind.server,
                        glyph: AppGlyphs.permissions,
                        label: l10n.adminServerGroups,
                      ),
                      GlyphSegment<GroupKind>(
                        value: GroupKind.channel,
                        glyph: AppGlyphs.layers,
                        label: l10n.adminChannelGroups,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                  child: Text(
                    _kind == GroupKind.server
                        ? l10n.adminServerGroups
                        : l10n.adminChannelGroups,
                    style: context.texts.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Expanded(
                  child: _loading
                      ? const Center(child: ActivityIndicator(size: 36))
                      : list.isEmpty
                      ? EmptyState(
                          icon: Icons.groups_outlined,
                          body: l10n.adminGroupsEmpty,
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          itemCount: list.length,
                          itemBuilder: (context, index) {
                            final group = list[index];
                            return AnimatedInkWell(
                              key: ValueKey(
                                'admin-group-row-${group.kind.name}-${group.id}',
                              ),
                              customBorder: AppShape.md,
                              onTap: () => _openGroupMembers(group),
                              child: ListRow(
                                title: Text(
                                  group.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '#${group.id}',
                                  style: context.texts.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                trailing: PopupAnchor(
                                  placement: PopupPlacement.overAnchorEnd,
                                  targetBuilder: (open) => IconButton(
                                    key: ValueKey(
                                      'admin-group-more-${group.kind.name}-${group.id}',
                                    ),
                                    icon: const Icon(Icons.more_vert_rounded),
                                    semanticLabel: group.name,
                                    onPressed: open,
                                  ),
                                  popupBuilder: (_) => PopupMenu(
                                    items: [
                                      PopupMenuItem(
                                        glyph: AppGlyphs.edit,
                                        label: l10n.adminGroupRename,
                                        onPressed: () =>
                                            unawaited(_openRenameGroup(group)),
                                      ),
                                      PopupMenuItem(
                                        glyph: AppGlyphs.add,
                                        label: l10n.adminGroupCopy,
                                        onPressed: () => unawaited(
                                          _openCreateGroup(copySource: group),
                                        ),
                                      ),
                                      PopupMenuItem(
                                        glyph: AppGlyphs.delete,
                                        label: l10n.adminGroupDelete,
                                        danger: true,
                                        onPressed: () =>
                                            unawaited(_openDeleteGroup(group)),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CreateGroupForm extends ConsumerStatefulWidget {
  const _CreateGroupForm({
    required this.kind,
    required this.existingGroups,
    this.initialSource,
  });

  final GroupKind kind;
  final List<CoreAdminGroup> existingGroups;
  final CoreAdminGroup? initialSource;

  @override
  ConsumerState<_CreateGroupForm> createState() => _CreateGroupFormState();
}

class _CreateGroupFormState extends ConsumerState<_CreateGroupForm> {
  final _name = TextEditingController();
  late int? _sourceGroupId = widget.initialSource?.id;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final trimmed = _name.text.trim();
    if (_busy || trimmed.isEmpty) return;
    setState(() => _busy = true);
    try {
      final controller = ref.read(sessionViewProvider.notifier);
      final id = widget.kind == GroupKind.server
          ? await controller.createServerGroup(
              name: trimmed,
              sourceGroupId: _sourceGroupId,
            )
          : await controller.createChannelGroup(
              name: trimmed,
              sourceGroupId: _sourceGroupId,
            );
      if (mounted && id != null) {
        Navigator.of(context).pop(true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    String sourceLabel = l10n.adminGroupCopyBlank;
    for (final g in widget.existingGroups) {
      if (g.id == _sourceGroupId) {
        sourceLabel = g.name;
        break;
      }
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.adminGroupName),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.adminGroupName,
          child: TextField(
            key: const ValueKey('admin-group-create-name-field'),
            controller: _name,
            enabled: !_busy,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(),
          ),
        ),
        const SizedBox(height: 10),
        PopupAnchor(
          placement: PopupPlacement.overAnchorEnd,
          targetBuilder: (open) => AnimatedInkWell(
            key: const ValueKey('admin-group-copy-source-picker'),
            onTap: _busy ? null : open,
            customBorder: AppShape.md,
            child: ListRow(
              padding: const EdgeInsets.symmetric(vertical: 8),
              title: Text(l10n.adminGroupCopySource),
              trailing: Text(
                sourceLabel,
                style: context.texts.bodyMedium?.copyWith(
                  color: context.scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          popupBuilder: (_) => PopupMenu(
            items: [
              PopupMenuItem(
                label: l10n.adminGroupCopyBlank,
                checked: _sourceGroupId == null,
                onPressed: () => setState(() => _sourceGroupId = null),
              ),
              for (final group in widget.existingGroups)
                PopupMenuItem(
                  label: group.name,
                  checked: _sourceGroupId == group.id,
                  onPressed: () => setState(() => _sourceGroupId = group.id),
                ),
            ],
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
              key: const ValueKey('admin-group-create-submit'),
              label: l10n.adminCreate,
              tone: ModalActionTone.primary,
              onPressed: _busy || _name.text.trim().isEmpty
                  ? null
                  : () => unawaited(_submit()),
            ),
          ],
        ),
      ],
    );
  }
}

class _RenameGroupForm extends ConsumerStatefulWidget {
  const _RenameGroupForm({required this.group});

  final CoreAdminGroup group;

  @override
  ConsumerState<_RenameGroupForm> createState() => _RenameGroupFormState();
}

class _RenameGroupFormState extends ConsumerState<_RenameGroupForm> {
  late final TextEditingController _name = TextEditingController(
    text: widget.group.name,
  );
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final trimmed = _name.text.trim();
    if (_busy || trimmed.isEmpty) return;
    setState(() => _busy = true);
    try {
      final controller = ref.read(sessionViewProvider.notifier);
      final ok = widget.group.kind == GroupKind.server
          ? await controller.renameServerGroup(
              groupId: widget.group.id,
              name: trimmed,
            )
          : await controller.renameChannelGroup(
              groupId: widget.group.id,
              name: trimmed,
            );
      if (mounted && ok) {
        Navigator.of(context).pop(true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.adminGroupName),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.adminGroupName,
          child: TextField(
            key: const ValueKey('admin-group-rename-name-field'),
            controller: _name,
            enabled: !_busy,
            onChanged: (_) => setState(() {}),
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
              key: const ValueKey('admin-group-rename-submit'),
              label: l10n.adminSave,
              tone: ModalActionTone.primary,
              onPressed: _busy || _name.text.trim().isEmpty
                  ? null
                  : () => unawaited(_submit()),
            ),
          ],
        ),
      ],
    );
  }
}

class _DeleteGroupForm extends ConsumerStatefulWidget {
  const _DeleteGroupForm({required this.group});

  final CoreAdminGroup group;

  @override
  ConsumerState<_DeleteGroupForm> createState() => _DeleteGroupFormState();
}

class _DeleteGroupFormState extends ConsumerState<_DeleteGroupForm> {
  bool _force = false;
  bool _busy = false;

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final controller = ref.read(sessionViewProvider.notifier);
      final ok = widget.group.kind == GroupKind.server
          ? await controller.deleteServerGroup(
              groupId: widget.group.id,
              force: _force,
            )
          : await controller.deleteChannelGroup(
              groupId: widget.group.id,
              force: _force,
            );
      if (mounted && ok) {
        Navigator.of(context).pop(true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.adminGroupDeleteConfirm(widget.group.name)),
        const SizedBox(height: 10),
        ListRow(
          padding: EdgeInsets.zero,
          title: Text(l10n.adminGroupDeleteForce),
          trailing: Switch(
            key: const ValueKey('admin-group-delete-force-switch'),
            semanticLabel: l10n.adminGroupDeleteForce,
            value: _force,
            onChanged: _busy ? null : (value) => setState(() => _force = value),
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
              key: const ValueKey('admin-group-delete-confirm'),
              label: l10n.adminDelete,
              tone: ModalActionTone.destructive,
              onPressed: _busy ? null : () => unawaited(_submit()),
            ),
          ],
        ),
      ],
    );
  }
}

class _GroupMembersSheet extends ConsumerStatefulWidget {
  const _GroupMembersSheet({required this.group});

  final CoreAdminGroup group;

  @override
  ConsumerState<_GroupMembersSheet> createState() => _GroupMembersSheetState();
}

class _GroupMembersSheetState extends ConsumerState<_GroupMembersSheet> {
  List<CoreGroupMember> _members = const [];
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
    final members = widget.group.kind == GroupKind.server
        ? await controller.listServerGroupMembers(widget.group.id)
        : await controller.listChannelGroupMembers(widget.group.id);
    if (!mounted) return;
    setState(() {
      if (members != null) _members = members;
      _loading = false;
    });
  }

  Future<void> _removeMember(CoreGroupMember member) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final controller = ref.read(sessionViewProvider.notifier);
      final bool ok;
      if (widget.group.kind == GroupKind.server) {
        ok = await controller.removeServerGroupMember(
          groupId: widget.group.id,
          clientDbId: member.databaseId,
        );
      } else if (member.channelId != null) {
        ok = await controller.removeChannelGroupMember(
          channelId: member.channelId!,
          clientDbId: member.databaseId,
        );
      } else {
        ok = false;
      }
      if (mounted && ok) {
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addOnlineMember(ClientView client) async {
    if (_busy || client.uid.isEmpty) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .addServerGroupMember(groupId: widget.group.id, uid: client.uid);
      if (mounted && ok) {
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
    final (:channels, :clients) = ref.watch(
      sessionViewProvider.select(
        (view) => (channels: view.channels, clients: view.clients),
      ),
    );
    final existingUids = {for (final m in _members) m.uid};
    final addableClients = [
      for (final c in clients)
        if (c.uid.isNotEmpty && !existingUids.contains(c.uid)) c,
    ];

    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (SheetProvider.of(context)?.type == SheetType.bottomSheet)
              const Center(child: SheetDragHandle()),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.adminGroupMembers(widget.group.name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (widget.group.kind == GroupKind.server &&
                      addableClients.isNotEmpty)
                    PopupAnchor(
                      placement: PopupPlacement.overAnchorEnd,
                      targetBuilder: (open) => IconButton(
                        key: const ValueKey('admin-group-add-member-button'),
                        icon: const Icon(Icons.person_add_alt_1_outlined),
                        semanticLabel: l10n.adminGroupAddOnlineMember,
                        onPressed: _busy ? null : open,
                      ),
                      popupBuilder: (_) => PopupMenu(
                        items: [
                          for (final client in addableClients)
                            PopupMenuItem(
                              label: client.nickname,
                              onPressed: () =>
                                  unawaited(_addOnlineMember(client)),
                            ),
                        ],
                      ),
                    ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    semanticLabel: l10n.commonClose,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _loading
                  ? const Center(child: ActivityIndicator(size: 36))
                  : _members.isEmpty
                  ? EmptyState(
                      icon: Icons.person_outline_rounded,
                      body: l10n.adminGroupMembersEmpty,
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                      itemCount: _members.length,
                      itemBuilder: (context, index) {
                        final member = _members[index];
                        final subtitleParts = <String>[
                          if (member.channelId != null)
                            _channelLabel(member.channelId, channels),
                          if (member.uid.isNotEmpty) member.uid,
                        ];
                        return ListRow(
                          key: ValueKey(
                            'admin-group-member-${member.databaseId}-${member.channelId ?? 0}',
                          ),
                          title: Text(
                            member.nickname.isNotEmpty
                                ? member.nickname
                                : '#${member.databaseId}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: subtitleParts.isEmpty
                              ? null
                              : Text(
                                  subtitleParts.join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.texts.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                          trailing: IconButton(
                            key: ValueKey(
                              'admin-group-member-remove-${member.databaseId}',
                            ),
                            icon: Icon(
                              Icons.person_remove_outlined,
                              color: scheme.error,
                            ),
                            semanticLabel: l10n.adminDelete,
                            onPressed: _busy
                                ? null
                                : () => unawaited(_removeMember(member)),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
