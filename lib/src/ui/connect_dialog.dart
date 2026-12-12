import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../app/app.dart';
import '../core/node/duo_node.dart';

/// Asks for an IP address and port and connects to it. Used when discovery
/// does not work on a network (for example, guest Wi-Fi that blocks
/// broadcast). Pairing then starts as usual.
Future<void> showConnectDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const ConnectDialog());

/// Parses an IPv4 or IPv6 address typed by a person. Returns null when invalid.
InternetAddress? parseAddress(String text) => InternetAddress.tryParse(text.trim());

/// Parses a TCP port typed by a person. Returns null when invalid.
int? parsePort(String text) {
  final port = int.tryParse(text.trim());
  return port != null && port >= 1 && port <= 65535 ? port : null;
}

class ConnectDialog extends StatefulWidget {
  const ConnectDialog({super.key});

  @override
  State<ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<ConnectDialog> {
  final _form = GlobalKey<FormState>();
  final _address = TextEditingController();
  final _port = TextEditingController(text: '$defaultTcpPort');
  bool _busy = false;

  @override
  void dispose() {
    _address.dispose();
    _port.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (!_form.currentState!.validate()) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final node = DuoScope.of(context).node;
    final address = parseAddress(_address.text)!;
    final port = parsePort(_port.text)!;
    setState(() => _busy = true);
    try {
      await node.connectToAddress(address, port);
      navigator.pop();
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
      }
      messenger.showSnackBar(SnackBar(content: Text(l10n.connectFailed('${address.address}:$port'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.connectByAddress),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.connectByAddressHelp),
              const SizedBox(height: 16),
              TextFormField(
                key: const Key('connect-address'),
                controller: _address,
                autofocus: true,
                enabled: !_busy,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(labelText: l10n.addressLabel, border: const OutlineInputBorder()),
                validator: (value) => parseAddress(value ?? '') == null ? l10n.invalidAddress : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const Key('connect-port'),
                controller: _port,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(labelText: l10n.portLabel, border: const OutlineInputBorder()),
                validator: (value) => parsePort(value ?? '') == null ? l10n.invalidPort : null,
                onFieldSubmitted: (_) => _connect(),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: Text(l10n.cancel)),
        FilledButton(
          onPressed: _busy ? null : _connect,
          child: _busy
              ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(l10n.connect),
        ),
      ],
    );
  }
}
