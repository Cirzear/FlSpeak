import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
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

/// Opens a single-field modal pre-filled with [client.description] for admins
/// holding `b_client_modify_description`.
Future<void> showClientDescriptionDialog(
  BuildContext context,
  ClientView client,
) => showAppModal<void>(
  context,
  title: AppLocalizations.of(context)
      .adminEditDescriptionTitle(client.nickname),
  builder: (_) => _ClientDescriptionForm(client: client),
);

class _ClientDescriptionForm extends ConsumerStatefulWidget {
  const _ClientDescriptionForm({required this.client});

  final ClientView client;

  @override
  ConsumerState<_ClientDescriptionForm> createState() =>
      _ClientDescriptionFormState();
}

class _ClientDescriptionFormState
    extends ConsumerState<_ClientDescriptionForm> {
  late final TextEditingController _description = TextEditingController(
    text: widget.client.description ?? '',
  );
  bool _busy = false;

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(sessionViewProvider.notifier)
          .editClientDescription(widget.client, _description.text);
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.adminChannelDescription,
          style: context.texts.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        Semantics(
          label: l10n.adminChannelDescription,
          child: TextField(
            key: const ValueKey('admin-client-description-field'),
            controller: _description,
            enabled: !_busy,
            maxLines: 3,
            decoration: const InputDecoration(),
          ),
        ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('admin-client-description-cancel'),
              label: l10n.commonCancel,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
            ModalAction(
              key: const ValueKey('admin-client-description-save'),
              label: l10n.adminSave,
              tone: ModalActionTone.primary,
              onPressed: _busy ? null : () => unawaited(_save()),
            ),
          ],
        ),
      ],
    );
  }
}
