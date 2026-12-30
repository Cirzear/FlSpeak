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
        Switch,
        TextButton,
        TextField;

import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

/// Opens the virtual server settings editor sheet (`showSheet`).
Future<void> showServerEditSheet(BuildContext context) =>
    showSheet<void>(context: context, builder: (_) => const _ServerEditSheet());

class _ServerEditSheet extends ConsumerStatefulWidget {
  const _ServerEditSheet();

  @override
  ConsumerState<_ServerEditSheet> createState() => _ServerEditSheetState();
}

class _ServerEditSheetState extends ConsumerState<_ServerEditSheet> {
  final _name = TextEditingController();
  final _welcome = TextEditingController();
  final _maxClients = TextEditingController(text: '32');
  final _password = TextEditingController();
  final _hostMessage = TextEditingController();
  final _hostBannerUrl = TextEditingController();
  final _hostBannerGfxUrl = TextEditingController();
  final _hostButtonTooltip = TextEditingController();
  final _securityLevel = TextEditingController(text: '8');

  bool _loading = true;
  bool _saving = false;
  bool _hasExistingPassword = false;
  bool _clearPassword = false;
  CoreServerHostMessageMode _hostMessageMode = CoreServerHostMessageMode.none;
  int? _defaultServerGroup;
  int? _defaultChannelGroup;
  List<CoreAdminGroup> _serverGroups = const [];
  List<CoreAdminGroup> _channelGroups = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final controller = ref.read(sessionViewProvider.notifier);
    final details = await controller.getServerDetails();
    final groups = await controller.listAdminGroups();
    if (!mounted) return;
    setState(() {
      if (details != null) {
        _name.text = details.name;
        _welcome.text = details.welcomeMessage;
        _maxClients.text = '${details.maxClients}';
        _hasExistingPassword = details.hasPassword;
        _hostMessage.text = details.hostMessage;
        _hostMessageMode = details.hostMessageMode;
        _hostBannerUrl.text = details.hostBannerUrl;
        _hostBannerGfxUrl.text = details.hostBannerGfxUrl;
        _hostButtonTooltip.text = details.hostButtonTooltip;
        _securityLevel.text = '${details.neededIdentitySecurityLevel}';
        _defaultServerGroup = details.defaultServerGroup;
        _defaultChannelGroup = details.defaultChannelGroup;
      }
      if (groups != null) {
        _serverGroups = groups.serverGroups;
        _channelGroups = groups.channelGroups;
      }
      _loading = false;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _welcome.dispose();
    _maxClients.dispose();
    _password.dispose();
    _hostMessage.dispose();
    _hostBannerUrl.dispose();
    _hostBannerGfxUrl.dispose();
    _hostButtonTooltip.dispose();
    _securityLevel.dispose();
    super.dispose();
  }

  String _hostModeLabel(
    AppLocalizations l10n,
    CoreServerHostMessageMode mode,
  ) => switch (mode) {
    CoreServerHostMessageMode.none => l10n.adminHostMessageModeNone,
    CoreServerHostMessageMode.log => l10n.adminHostMessageModeLog,
    CoreServerHostMessageMode.modal => l10n.adminHostMessageModeModal,
    CoreServerHostMessageMode.modalQuit => l10n.adminHostMessageModeModalQuit,
  };

  Future<void> _submit() async {
    final trimmedName = _name.text.trim();
    if (_saving || trimmedName.isEmpty) return;
    setState(() => _saving = true);
    try {
      final CorePasswordPatch passwordPatch;
      if (_clearPassword) {
        passwordPatch = const CorePasswordPatch.clear();
      } else if (_password.text.isNotEmpty) {
        passwordPatch = CorePasswordPatch.set_(value: _password.text);
      } else {
        passwordPatch = const CorePasswordPatch.keep();
      }
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .editServer(
            CoreServerEditInput(
              name: trimmedName,
              welcomeMessage: _welcome.text,
              maxClients: (int.tryParse(_maxClients.text.trim()) ?? 32).clamp(
                1,
                100000,
              ),
              password: passwordPatch,
              hostMessage: _hostMessage.text,
              hostMessageMode: _hostMessageMode,
              hostBannerUrl: _hostBannerUrl.text.trim(),
              hostBannerGfxUrl: _hostBannerGfxUrl.text.trim(),
              hostButtonTooltip: _hostButtonTooltip.text,
              neededIdentitySecurityLevel:
                  (int.tryParse(_securityLevel.text.trim()) ?? 8).clamp(0, 64),
              defaultServerGroup: _defaultServerGroup,
              defaultChannelGroup: _defaultChannelGroup,
            ),
          );
      if (mounted && ok) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _groupName(List<CoreAdminGroup> groups, int? id) {
    if (id == null) return '-';
    for (final g in groups) {
      if (g.id == id) return g.name;
    }
    return '#$id';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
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
                      l10n.adminEditVirtualServer,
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
                          _ServerField(
                            label: l10n.adminServerName,
                            child: TextField(
                              key: const ValueKey('admin-server-name-field'),
                              controller: _name,
                              enabled: !_saving,
                              onChanged: (_) => setState(() {}),
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _ServerField(
                            label: l10n.adminServerWelcomeMessage,
                            child: TextField(
                              key: const ValueKey('admin-server-welcome-field'),
                              controller: _welcome,
                              enabled: !_saving,
                              maxLines: 3,
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _ServerField(
                            label: l10n.adminServerMaxClients,
                            child: TextField(
                              key: const ValueKey(
                                'admin-server-max-clients-field',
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
                          const SizedBox(height: 12),
                          _ServerField(
                            label: l10n.adminServerPassword,
                            child: TextField(
                              key: const ValueKey(
                                'admin-server-password-field',
                              ),
                              controller: _password,
                              enabled: !_saving && !_clearPassword,
                              obscureText: true,
                              decoration: InputDecoration(
                                hintText: _hasExistingPassword
                                    ? l10n.adminPasswordKeepHint
                                    : null,
                              ),
                            ),
                          ),
                          if (_hasExistingPassword)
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
                          const SizedBox(height: 20),
                          ListHeader(title: l10n.adminSectionHostDisplay),
                          _ServerField(
                            label: l10n.adminServerHostMessage,
                            child: TextField(
                              key: const ValueKey(
                                'admin-server-host-message-field',
                              ),
                              controller: _hostMessage,
                              enabled: !_saving,
                              maxLines: 2,
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 8),
                          PopupAnchor(
                            placement: PopupPlacement.overAnchorEnd,
                            targetBuilder: (open) => AnimatedInkWell(
                              key: const ValueKey(
                                'admin-server-host-mode-picker',
                              ),
                              onTap: _saving ? null : open,
                              customBorder: AppShape.md,
                              child: ListRow(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                title: Text(l10n.adminServerHostMessageMode),
                                trailing: Text(
                                  _hostModeLabel(l10n, _hostMessageMode),
                                  style: context.texts.bodyMedium?.copyWith(
                                    color: context.scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                            popupBuilder: (_) => PopupMenu(
                              items: [
                                for (final mode
                                    in CoreServerHostMessageMode.values)
                                  PopupMenuItem(
                                    label: _hostModeLabel(l10n, mode),
                                    checked: _hostMessageMode == mode,
                                    onPressed: () =>
                                        setState(() => _hostMessageMode = mode),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          _ServerField(
                            label: l10n.adminServerHostBannerUrl,
                            child: TextField(
                              controller: _hostBannerUrl,
                              enabled: !_saving,
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _ServerField(
                            label: l10n.adminServerHostBannerGfxUrl,
                            child: TextField(
                              controller: _hostBannerGfxUrl,
                              enabled: !_saving,
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _ServerField(
                            label: l10n.adminServerHostButtonTooltip,
                            child: TextField(
                              controller: _hostButtonTooltip,
                              enabled: !_saving,
                              decoration: const InputDecoration(),
                            ),
                          ),
                          const SizedBox(height: 20),
                          ListHeader(title: l10n.adminSectionSecurityDefaults),
                          _ServerField(
                            label: l10n.adminServerSecurityLevel,
                            child: TextField(
                              controller: _securityLevel,
                              enabled: !_saving,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              decoration: const InputDecoration(),
                            ),
                          ),
                          if (_serverGroups.isNotEmpty)
                            PopupAnchor(
                              placement: PopupPlacement.overAnchorEnd,
                              targetBuilder: (open) => AnimatedInkWell(
                                onTap: _saving ? null : open,
                                customBorder: AppShape.md,
                                child: ListRow(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 8,
                                  ),
                                  title: Text(
                                    l10n.adminServerDefaultServerGroup,
                                  ),
                                  trailing: Text(
                                    _groupName(
                                      _serverGroups,
                                      _defaultServerGroup,
                                    ),
                                    style: context.texts.bodyMedium?.copyWith(
                                      color: context.scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                              popupBuilder: (_) => PopupMenu(
                                items: [
                                  for (final group in _serverGroups)
                                    PopupMenuItem(
                                      label: group.name,
                                      checked: _defaultServerGroup == group.id,
                                      onPressed: () => setState(
                                        () => _defaultServerGroup = group.id,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          if (_channelGroups.isNotEmpty)
                            PopupAnchor(
                              placement: PopupPlacement.overAnchorEnd,
                              targetBuilder: (open) => AnimatedInkWell(
                                onTap: _saving ? null : open,
                                customBorder: AppShape.md,
                                child: ListRow(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 8,
                                  ),
                                  title: Text(
                                    l10n.adminServerDefaultChannelGroup,
                                  ),
                                  trailing: Text(
                                    _groupName(
                                      _channelGroups,
                                      _defaultChannelGroup,
                                    ),
                                    style: context.texts.bodyMedium?.copyWith(
                                      color: context.scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                              popupBuilder: (_) => PopupMenu(
                                items: [
                                  for (final group in _channelGroups)
                                    PopupMenuItem(
                                      label: group.name,
                                      checked: _defaultChannelGroup == group.id,
                                      onPressed: () => setState(
                                        () => _defaultChannelGroup = group.id,
                                      ),
                                    ),
                                ],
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
                    key: const ValueKey('admin-server-cancel'),
                    label: l10n.commonCancel,
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                  ),
                  ModalAction(
                    key: const ValueKey('admin-server-save'),
                    label: l10n.adminSave,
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

class _ServerField extends StatelessWidget {
  const _ServerField({required this.label, required this.child});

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
