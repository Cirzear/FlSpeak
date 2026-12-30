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

import '../../../core/models.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/scaffold/scaffold.dart' as app_scaffold;

/// Pushes the full-page server ban list management page via `showExtend`.
Future<void> showBansPage(BuildContext context) => showExtend<void>(
  context,
  props: const ExtendProps(forceFull: true),
  builder: (_) => const BansPage(),
);

class BansPage extends ConsumerStatefulWidget {
  const BansPage({super.key});

  @override
  ConsumerState<BansPage> createState() => _BansPageState();
}

class _BansPageState extends ConsumerState<BansPage> {
  List<CoreBanEntry> _bans = const [];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    final entries = await ref.read(sessionViewProvider.notifier).listBans();
    if (!mounted) return;
    setState(() {
      if (entries != null) {
        _bans = entries;
      }
      _loading = false;
    });
  }

  Future<void> _deleteOne(CoreBanEntry entry) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .deleteBan(entry.id);
      if (mounted && ok) {
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmClearAll() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showAppModal<bool>(
      context,
      title: l10n.adminBanClearAllTitle,
      builder: (modalContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.adminBanClearAllBody),
          const SizedBox(height: 16),
          ModalActionBar(
            actions: [
              ModalAction(
                label: l10n.commonCancel,
                onPressed: () => Navigator.of(modalContext).pop(false),
              ),
              ModalAction(
                key: const ValueKey('admin-bans-clear-all-confirm'),
                label: l10n.adminBanClearAll,
                tone: ModalActionTone.destructive,
                onPressed: () => Navigator.of(modalContext).pop(true),
              ),
            ],
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final ok = await ref.read(sessionViewProvider.notifier).deleteAllBans();
      if (mounted && ok) {
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAddRule() async {
    final added = await showAppModal<bool>(
      context,
      title: AppLocalizations.of(context).adminBanAddRule,
      builder: (_) => const _AddBanRuleForm(),
    );
    if (added == true && mounted) {
      await _refresh();
    }
  }

  String _formatTarget(CoreBanEntry entry) {
    final parts = <String>[
      if (entry.lastNickname.trim().isNotEmpty) entry.lastNickname.trim(),
      if (entry.uid.trim().isNotEmpty) 'UID: ${entry.uid.trim()}',
      if (entry.ip.trim().isNotEmpty) 'IP: ${entry.ip.trim()}',
      if (entry.name.trim().isNotEmpty) entry.name.trim(),
    ];
    return parts.isEmpty ? '#${entry.id}' : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    return app_scaffold.Scaffold(
      backgroundColor: context.pageColor,
      title: l10n.adminBanList,
      actions: [
        IconButton(
          key: const ValueKey('admin-bans-add-button'),
          icon: const Icon(Icons.add_rounded),
          semanticLabel: l10n.adminBanAddRule,
          onPressed: _busy ? null : () => unawaited(_openAddRule()),
        ),
        if (_bans.isNotEmpty)
          IconButton(
            key: const ValueKey('admin-bans-clear-all-button'),
            icon: Icon(Icons.delete_sweep_outlined, color: scheme.error),
            semanticLabel: l10n.adminBanClearAll,
            onPressed: _busy ? null : () => unawaited(_confirmClearAll()),
          ),
      ],
      body: Builder(
        builder: (context) => Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: EdgeInsets.only(top: context.appBarInset),
            child: _loading
                ? const Center(child: ActivityIndicator(size: 36))
                : _bans.isEmpty
                ? EmptyState(
                    icon: Icons.gpp_good_outlined,
                    body: l10n.adminBanListEmpty,
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    itemCount: _bans.length,
                    itemBuilder: (context, index) {
                      final entry = _bans[index];
                      final duration = formatBanDuration(
                        entry.durationMs,
                        l10n,
                      );
                      final subtitleParts = <String>[
                        duration,
                        if (entry.reason.trim().isNotEmpty) entry.reason.trim(),
                        if (entry.invokerName.trim().isNotEmpty)
                          l10n.adminBanInvoker(entry.invokerName.trim()),
                      ];
                      return ListRow(
                        key: ValueKey('admin-ban-row-${entry.id}'),
                        title: Text(
                          _formatTarget(entry),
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
                        trailing: IconButton(
                          key: ValueKey('admin-ban-delete-${entry.id}'),
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            color: scheme.error,
                          ),
                          semanticLabel: l10n.adminDelete,
                          onPressed: _busy
                              ? null
                              : () => unawaited(_deleteOne(entry)),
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

class _AddBanRuleForm extends ConsumerStatefulWidget {
  const _AddBanRuleForm();

  @override
  ConsumerState<_AddBanRuleForm> createState() => _AddBanRuleFormState();
}

class _AddBanRuleFormState extends ConsumerState<_AddBanRuleForm> {
  final _uid = TextEditingController();
  final _ip = TextEditingController();
  final _name = TextEditingController();
  final _customMinutes = TextEditingController();
  final _reason = TextEditingController();
  int _selectedSeconds = 3600;
  bool _useCustom = false;
  bool _busy = false;

  @override
  void dispose() {
    _uid.dispose();
    _ip.dispose();
    _name.dispose();
    _customMinutes.dispose();
    _reason.dispose();
    super.dispose();
  }

  bool get _hasTarget =>
      _uid.text.trim().isNotEmpty ||
      _ip.text.trim().isNotEmpty ||
      _name.text.trim().isNotEmpty;

  int _durationSeconds() {
    if (_useCustom) {
      final mins = int.tryParse(_customMinutes.text.trim()) ?? 0;
      return mins > 0 ? mins * 60 : 0;
    }
    return _selectedSeconds;
  }

  Future<void> _submit() async {
    if (_busy || !_hasTarget) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .addBan(
            CoreBanAddInput(
              uid: _uid.text.trim().isEmpty ? null : _uid.text.trim(),
              ip: _ip.text.trim().isEmpty ? null : _ip.text.trim(),
              name: _name.text.trim().isEmpty ? null : _name.text.trim(),
              durationSeconds: _durationSeconds(),
              reason: _reason.text.trim(),
            ),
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
    final scheme = context.scheme;
    final presets = <(String, int)>[
      (l10n.adminBanPreset10m, 600),
      (l10n.adminBanPreset1h, 3600),
      (l10n.adminBanPreset1d, 86400),
      (l10n.adminBanPreset7d, 604800),
      (l10n.adminBanPresetPermanent, 0),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.adminBanTargetHint,
                  style: context.texts.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                Text(l10n.adminBanTargetUid),
                const SizedBox(height: 4),
                Semantics(
                  label: l10n.adminBanTargetUid,
                  child: TextField(
                    key: const ValueKey('admin-ban-add-uid-field'),
                    controller: _uid,
                    enabled: !_busy,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(),
                  ),
                ),
                const SizedBox(height: 10),
                Text(l10n.adminBanTargetIp),
                const SizedBox(height: 4),
                Semantics(
                  label: l10n.adminBanTargetIp,
                  child: TextField(
                    key: const ValueKey('admin-ban-add-ip-field'),
                    controller: _ip,
                    enabled: !_busy,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(),
                  ),
                ),
                const SizedBox(height: 10),
                Text(l10n.adminBanTargetName),
                const SizedBox(height: 4),
                Semantics(
                  label: l10n.adminBanTargetName,
                  child: TextField(
                    key: const ValueKey('admin-ban-add-name-field'),
                    controller: _name,
                    enabled: !_busy,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(),
                  ),
                ),
                const SizedBox(height: 12),
                Text(l10n.adminBanDuration),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (label, seconds) in presets)
                      TonalChip(
                        label: label,
                        color: !_useCustom && _selectedSeconds == seconds
                            ? scheme.primaryContainer
                            : scheme.surfaceContainerHigh,
                        foregroundColor:
                            !_useCustom && _selectedSeconds == seconds
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant,
                        onPressed: _busy
                            ? null
                            : () => setState(() {
                                _useCustom = false;
                                _selectedSeconds = seconds;
                                _customMinutes.clear();
                              }),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(l10n.adminBanCustomMinutes),
                const SizedBox(height: 4),
                Semantics(
                  label: l10n.adminBanCustomMinutes,
                  child: TextField(
                    controller: _customMinutes,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (value) =>
                        setState(() => _useCustom = value.trim().isNotEmpty),
                    decoration: const InputDecoration(),
                  ),
                ),
                const SizedBox(height: 10),
                Text(l10n.adminBanReason),
                const SizedBox(height: 4),
                Semantics(
                  label: l10n.adminBanReason,
                  child: TextField(
                    key: const ValueKey('admin-ban-add-reason-field'),
                    controller: _reason,
                    enabled: !_busy,
                    decoration: const InputDecoration(),
                  ),
                ),
              ],
            ),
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
              key: const ValueKey('admin-ban-add-submit'),
              label: l10n.adminCreate,
              tone: ModalActionTone.destructive,
              onPressed: _busy || !_hasTarget
                  ? null
                  : () => unawaited(_submit()),
            ),
          ],
        ),
      ],
    );
  }
}
