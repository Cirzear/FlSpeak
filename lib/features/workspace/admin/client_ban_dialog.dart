import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputDecoration,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;

import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/prism.dart';

/// Opens the ban-member modal with preset `TonalChip` durations, custom minutes
/// input, reason input, and a destructive primary action.
Future<void> showClientBanDialog(BuildContext context, ClientView client) =>
    showAppModal<void>(
      context,
      title: AppLocalizations.of(context).adminBanMemberTitle(client.nickname),
      builder: (_) => _ClientBanForm(client: client),
    );

class _ClientBanForm extends ConsumerStatefulWidget {
  const _ClientBanForm({required this.client});

  final ClientView client;

  @override
  ConsumerState<_ClientBanForm> createState() => _ClientBanFormState();
}

class _ClientBanFormState extends ConsumerState<_ClientBanForm> {
  final _customMinutes = TextEditingController();
  final _reason = TextEditingController();
  int _selectedSeconds = 3600; // Default 1 hour
  bool _useCustom = false;
  bool _busy = false;

  @override
  void dispose() {
    _customMinutes.dispose();
    _reason.dispose();
    super.dispose();
  }

  int _effectiveDurationSeconds() {
    if (_useCustom) {
      final mins = int.tryParse(_customMinutes.text.trim()) ?? 0;
      return mins > 0 ? mins * 60 : 0;
    }
    return _selectedSeconds;
  }

  Future<void> _ban() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .banClient(
            widget.client,
            durationSeconds: _effectiveDurationSeconds(),
            reason: _reason.text,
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
        Text(
          l10n.adminBanDuration,
          style: context.texts.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (label, seconds) in presets)
              TonalChip(
                key: ValueKey('admin-ban-preset-$seconds'),
                label: label,
                color: !_useCustom && _selectedSeconds == seconds
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHigh,
                foregroundColor: !_useCustom && _selectedSeconds == seconds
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
        const SizedBox(height: 12),
        Text(
          l10n.adminBanCustomMinutes,
          style: context.texts.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.adminBanCustomMinutes,
          child: TextField(
            key: const ValueKey('admin-ban-custom-minutes-field'),
            controller: _customMinutes,
            enabled: !_busy,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (value) =>
                setState(() => _useCustom = value.trim().isNotEmpty),
            decoration: const InputDecoration(),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          l10n.adminBanReason,
          style: context.texts.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.adminBanReason,
          child: TextField(
            key: const ValueKey('admin-ban-reason-field'),
            controller: _reason,
            enabled: !_busy,
            maxLines: 2,
            decoration: const InputDecoration(),
          ),
        ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('admin-ban-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('admin-ban-confirm'),
              label: l10n.adminBanConfirm,
              tone: ModalActionTone.destructive,
              onPressed: _busy ? null : () => unawaited(_ban()),
            ),
          ],
        ),
      ],
    );
  }
}
