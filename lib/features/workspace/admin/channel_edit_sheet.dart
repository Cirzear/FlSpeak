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
        Slider,
        Switch,
        TextButton,
        TextField;

import '../../../core/channel_display.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

/// Opens the channel creation or edit sheet (`showSheet`: side sheet on desktop,
/// bottom sheet on mobile).
Future<void> showChannelEditSheet(
  BuildContext context, {
  ChannelView? channel,
  int initialParentId = 0,
}) => showSheet<void>(
  context: context,
  builder: (_) =>
      _ChannelEditSheet(channel: channel, initialParentId: initialParentId),
);

Set<int> collectChannelSubtreeIds(List<ChannelView> channels, int rootId) {
  final result = <int>{rootId};
  var changed = true;
  while (changed) {
    changed = false;
    for (final channel in channels) {
      if (result.contains(channel.parentId) && result.add(channel.id)) {
        changed = true;
      }
    }
  }
  return result;
}

class _ChannelEditSheet extends ConsumerStatefulWidget {
  const _ChannelEditSheet({this.channel, this.initialParentId = 0});

  final ChannelView? channel;
  final int initialParentId;

  bool get isEdit => channel != null;

  @override
  ConsumerState<_ChannelEditSheet> createState() => _ChannelEditSheetState();
}

class _ChannelEditSheetState extends ConsumerState<_ChannelEditSheet> {
  final _name = TextEditingController();
  final _topic = TextEditingController();
  final _description = TextEditingController();
  final _password = TextEditingController();
  final _maxClients = TextEditingController(text: '32');
  final _neededTalkPower = TextEditingController(text: '0');

  bool _loading = false;
  bool _saving = false;
  bool _hasExistingPassword = false;
  bool _clearPassword = false;
  int _parentId = 0;
  int _order = 0;
  CoreChannelPersistence _persistence = CoreChannelPersistence.permanent;
  bool _isDefault = false;
  bool _unlimitedClients = true;
  CoreChannelCodecKind _codec = CoreChannelCodecKind.opusVoice;
  int _codecQuality = 6;
  bool _voiceEncrypted = true;

  @override
  void initState() {
    super.initState();
    final existing = widget.channel;
    if (existing != null) {
      _name.text = existing.name;
      _parentId = existing.parentId;
      _order = existing.order ?? 0;
      _hasExistingPassword = existing.passwordProtected == true;
      _unlimitedClients = existing.maxClientsLimited != true;
      if (existing.maxClients != null) {
        _maxClients.text = '${existing.maxClients}';
      }
      _loading = true;
      unawaited(_loadChannelDetails(existing.id));
    } else {
      _parentId = widget.initialParentId;
      final access = ref.read(sessionAccessProvider).asData?.value;
      _persistence = _defaultPersistence(access);
    }
  }

  CoreChannelPersistence _defaultPersistence(AccessView? access) {
    if (access == null || access.canCreatePermanentChannel) {
      return CoreChannelPersistence.permanent;
    }
    if (access.canCreateSemiPermanentChannel) {
      return CoreChannelPersistence.semiPermanent;
    }
    return CoreChannelPersistence.temporary;
  }

  Future<void> _loadChannelDetails(int channelId) async {
    final details = await ref
        .read(sessionViewProvider.notifier)
        .getChannelDetails(channelId);
    if (!mounted) return;
    if (details != null) {
      setState(() {
        _name.text = details.name;
        _parentId = details.parentId;
        _order = details.order;
        _topic.text = details.topic;
        _description.text = details.description;
        _hasExistingPassword = details.hasPassword;
        _persistence = details.persistence;
        _isDefault = details.isDefault;
        _unlimitedClients = details.maxClientsUnlimited;
        if (!details.maxClientsUnlimited && details.maxClients >= 0) {
          _maxClients.text = '${details.maxClients}';
        }
        _neededTalkPower.text = '${details.neededTalkPower}';
        _codec = details.codec;
        _codecQuality = details.codecQuality.clamp(0, 10);
        _voiceEncrypted = !details.isUnencrypted;
        _loading = false;
      });
    } else {
      setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _topic.dispose();
    _description.dispose();
    _password.dispose();
    _maxClients.dispose();
    _neededTalkPower.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final trimmedName = _name.text.trim();
    if (_saving || trimmedName.isEmpty) return;
    setState(() => _saving = true);
    try {
      final controller = ref.read(sessionViewProvider.notifier);
      final parsedMax = _unlimitedClients
          ? null
          : (int.tryParse(_maxClients.text.trim()) ?? 0).clamp(0, 10000);
      final parsedTalkPower = (int.tryParse(_neededTalkPower.text.trim()) ?? 0)
          .clamp(0, 100000);
      final bool ok;
      if (widget.isEdit) {
        final CorePasswordPatch passwordPatch;
        if (_clearPassword) {
          passwordPatch = const CorePasswordPatch.clear();
        } else if (_password.text.isNotEmpty) {
          passwordPatch = CorePasswordPatch.set_(value: _password.text);
        } else {
          passwordPatch = const CorePasswordPatch.keep();
        }
        ok = await controller.editChannel(
          CoreChannelEditInput(
            channelId: widget.channel!.id,
            name: trimmedName,
            parentId: _parentId,
            order: _order,
            topic: _topic.text,
            description: _description.text,
            password: passwordPatch,
            persistence: _persistence,
            isDefault: _isDefault,
            maxClients: parsedMax,
            neededTalkPower: parsedTalkPower,
            codec: _codec,
            codecQuality: _codecQuality,
            isUnencrypted: !_voiceEncrypted,
          ),
        );
      } else {
        final createdId = await controller.createChannel(
          CoreChannelCreateInput(
            name: trimmedName,
            parentId: _parentId,
            order: _order > 0 ? _order : null,
            topic: _topic.text,
            description: _description.text,
            password: _password.text.isEmpty ? null : _password.text,
            persistence: _persistence,
            isDefault: _isDefault,
            maxClients: parsedMax,
            neededTalkPower: parsedTalkPower,
            codec: _codec,
            codecQuality: _codecQuality,
            isUnencrypted: !_voiceEncrypted,
          ),
        );
        ok = createdId != null;
      }
      if (mounted && ok) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _persistenceLabel(
    AppLocalizations l10n,
    CoreChannelPersistence persistence,
  ) => switch (persistence) {
    CoreChannelPersistence.temporary => l10n.adminPersistenceTemporary,
    CoreChannelPersistence.semiPermanent => l10n.adminPersistenceSemiPermanent,
    CoreChannelPersistence.permanent => l10n.adminPersistencePermanent,
  };

  bool _canUsePersistence(
    AccessView? access,
    CoreChannelPersistence persistence,
  ) {
    if (widget.isEdit || access == null) return true;
    return switch (persistence) {
      CoreChannelPersistence.temporary => access.canCreateTemporaryChannel,
      CoreChannelPersistence.semiPermanent =>
        access.canCreateSemiPermanentChannel,
      CoreChannelPersistence.permanent => access.canCreatePermanentChannel,
    };
  }

  String _codecLabel(AppLocalizations l10n, CoreChannelCodecKind codec) =>
      switch (codec) {
        CoreChannelCodecKind.opusMusic => l10n.adminCodecOpusMusic,
        _ => l10n.adminCodecOpusVoice,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final channels = ref.watch(
      sessionViewProvider.select((view) => view.channels),
    );
    final access = ref.watch(
      sessionAccessProvider.select((value) => value.asData?.value),
    );
    final excludedParents = widget.channel == null
        ? const <int>{}
        : collectChannelSubtreeIds(channels, widget.channel!.id);
    final parentCandidates = [
      for (final ch in channels)
        if (!excludedParents.contains(ch.id)) ch,
    ];
    final siblingCandidates = [
      for (final ch in channels)
        if (ch.parentId == _parentId && ch.id != widget.channel?.id) ch,
    ];

    String parentName = l10n.adminChannelParentTopLevel;
    for (final ch in parentCandidates) {
      if (ch.id == _parentId) {
        parentName = channelDisplayName(ch);
        break;
      }
    }
    String orderName = l10n.adminChannelOrderFirst;
    for (final ch in siblingCandidates) {
      if (ch.id == _order) {
        orderName = channelDisplayName(ch);
        break;
      }
    }

    final title = widget.isEdit
        ? l10n.adminEditChannel
        : (widget.initialParentId > 0
              ? l10n.adminCreateSubchannel
              : l10n.adminCreateChannel);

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
                      title,
                      style: context.texts.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    semanticLabel: l10n.commonClose,
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _loading
                  ? const Center(child: ActivityIndicator(size: 36))
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                      child: SectionColumn(
                        children: [
                          ListHeader(title: l10n.adminSectionBasic),
                          _LabeledField(
                            label: l10n.adminChannelName,
                            child: TextField(
                              key: const ValueKey('admin-channel-name-field'),
                              controller: _name,
                              enabled: !_saving,
                              onChanged: (_) => setState(() {}),
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _PopupSelectorRow(
                            key: const ValueKey('admin-channel-parent-picker'),
                            label: l10n.adminChannelParent,
                            value: parentName,
                            enabled: !_saving,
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
                          const SizedBox(height: 8),
                          _PopupSelectorRow(
                            key: const ValueKey('admin-channel-order-picker'),
                            label: l10n.adminChannelOrder,
                            value: orderName,
                            enabled: !_saving,
                            items: [
                              PopupMenuItem(
                                label: l10n.adminChannelOrderFirst,
                                checked: _order == 0,
                                onPressed: () => setState(() => _order = 0),
                              ),
                              for (final ch in siblingCandidates)
                                PopupMenuItem(
                                  label: channelDisplayName(ch),
                                  checked: _order == ch.id,
                                  onPressed: () =>
                                      setState(() => _order = ch.id),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          _LabeledField(
                            label: l10n.adminChannelPassword,
                            child: TextField(
                              key: const ValueKey(
                                'admin-channel-password-field',
                              ),
                              controller: _password,
                              enabled: !_saving && !_clearPassword,
                              obscureText: true,
                              decoration: InputDecoration(
                                hintText: widget.isEdit && _hasExistingPassword
                                    ? l10n.adminPasswordKeepHint
                                    : null,
                              ),
                            ),
                          ),
                          if (widget.isEdit && _hasExistingPassword)
                            ListRow(
                              padding: const EdgeInsets.only(top: 6),
                              title: Text(l10n.adminPasswordClear),
                              trailing: Switch(
                                semanticLabel: l10n.adminPasswordClear,
                                value: _clearPassword,
                                onChanged: _saving
                                    ? null
                                    : (value) => setState(() {
                                        _clearPassword = value;
                                        if (value) _password.clear();
                                      }),
                              ),
                            ),
                          const SizedBox(height: 12),
                          _LabeledField(
                            label: l10n.adminChannelTopic,
                            child: TextField(
                              key: const ValueKey('admin-channel-topic-field'),
                              controller: _topic,
                              enabled: !_saving,
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _LabeledField(
                            label: l10n.adminChannelDescription,
                            child: TextField(
                              key: const ValueKey(
                                'admin-channel-description-field',
                              ),
                              controller: _description,
                              enabled: !_saving,
                              maxLines: 3,
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 20),
                          ListHeader(title: l10n.adminSectionTypeLimits),
                          _PopupSelectorRow(
                            key: const ValueKey(
                              'admin-channel-persistence-picker',
                            ),
                            label: l10n.adminChannelPersistence,
                            value: _persistenceLabel(l10n, _persistence),
                            enabled: !_saving && !_isDefault,
                            items: [
                              for (final p in CoreChannelPersistence.values)
                                PopupMenuItem(
                                  label: _persistenceLabel(l10n, p),
                                  checked: _persistence == p,
                                  onPressed: _canUsePersistence(access, p)
                                      ? () => setState(() => _persistence = p)
                                      : null,
                                ),
                            ],
                          ),
                          ListRow(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            title: Text(l10n.adminChannelDefault),
                            trailing: Switch(
                              semanticLabel: l10n.adminChannelDefault,
                              value: _isDefault,
                              onChanged: _saving
                                  ? null
                                  : (value) => setState(() {
                                      _isDefault = value;
                                      if (value) {
                                        _persistence =
                                            CoreChannelPersistence.permanent;
                                      }
                                    }),
                            ),
                          ),
                          ListRow(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            title: Text(l10n.adminChannelMaxClientsUnlimited),
                            trailing: Switch(
                              semanticLabel:
                                  l10n.adminChannelMaxClientsUnlimited,
                              value: _unlimitedClients,
                              onChanged: _saving
                                  ? null
                                  : (value) => setState(
                                      () => _unlimitedClients = value,
                                    ),
                            ),
                          ),
                          if (!_unlimitedClients)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: _LabeledField(
                                label: l10n.adminChannelMaxClients,
                                child: TextField(
                                  key: const ValueKey(
                                    'admin-channel-max-clients-field',
                                  ),
                                  controller: _maxClients,
                                  enabled: !_saving,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                  ],
                                  decoration: const InputDecoration(),
                                ),
                              ),
                            ),
                          const SizedBox(height: 12),
                          _LabeledField(
                            label: l10n.adminChannelNeededTalkPower,
                            child: TextField(
                              key: const ValueKey(
                                'admin-channel-talk-power-field',
                              ),
                              controller: _neededTalkPower,
                              enabled: !_saving,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 20),
                          ListHeader(title: l10n.adminSectionAudio),
                          _PopupSelectorRow(
                            key: const ValueKey('admin-channel-codec-picker'),
                            label: l10n.adminChannelCodec,
                            value: _codecLabel(l10n, _codec),
                            enabled: !_saving,
                            items: [
                              PopupMenuItem(
                                label: l10n.adminCodecOpusVoice,
                                checked:
                                    _codec == CoreChannelCodecKind.opusVoice,
                                onPressed: () => setState(
                                  () => _codec = CoreChannelCodecKind.opusVoice,
                                ),
                              ),
                              PopupMenuItem(
                                label: l10n.adminCodecOpusMusic,
                                checked:
                                    _codec == CoreChannelCodecKind.opusMusic,
                                onPressed: () => setState(
                                  () => _codec = CoreChannelCodecKind.opusMusic,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            l10n.adminChannelCodecQuality(_codecQuality),
                            style: context.texts.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          Slider(
                            value: _codecQuality.toDouble(),
                            min: 0,
                            max: 10,
                            divisions: 10,
                            onChanged: _saving
                                ? null
                                : (value) => setState(
                                    () => _codecQuality = value.round(),
                                  ),
                          ),
                          ListRow(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            title: Text(l10n.adminChannelVoiceEncrypted),
                            trailing: Switch(
                              semanticLabel: l10n.adminChannelVoiceEncrypted,
                              value: _voiceEncrypted,
                              onChanged: _saving
                                  ? null
                                  : (value) =>
                                        setState(() => _voiceEncrypted = value),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: ModalActionBar(
                actions: [
                  ModalAction(
                    key: const ValueKey('admin-channel-cancel'),
                    label: l10n.commonCancel,
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                  ),
                  ModalAction(
                    key: const ValueKey('admin-channel-submit'),
                    label: widget.isEdit ? l10n.adminSave : l10n.adminCreate,
                    tone: ModalActionTone.primary,
                    onPressed: _saving || _loading || _name.text.trim().isEmpty
                        ? null
                        : () => unawaited(_submit()),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LabeledField extends StatelessWidget {
  const _LabeledField({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: context.texts.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        Semantics(label: label, child: child),
      ],
    );
  }
}

class _PopupSelectorRow extends StatelessWidget {
  const _PopupSelectorRow({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    this.enabled = true,
  });

  final String label;
  final String value;
  final List<PopupMenuItem> items;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return PopupAnchor(
      placement: PopupPlacement.overAnchorEnd,
      targetBuilder: (open) => AnimatedInkWell(
        onTap: enabled ? open : null,
        customBorder: AppShape.md,
        child: ListRow(
          padding: const EdgeInsets.symmetric(vertical: 6),
          title: Text(label),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.bodyMedium?.copyWith(
                    color: context.scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.unfold_more_rounded,
                size: IconSizes.small + 2,
                color: context.scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
      popupBuilder: (_) => PopupMenu(items: items),
    );
  }
}
