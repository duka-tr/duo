import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../app/app.dart';
import '../app/app_info.dart';
import '../app/settings.dart';
import '../core/identity/device_identity.dart';
import 'logo.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scope = DuoScope.of(context);
    final settings = scope.settings;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              key: const Key('settings-list'),
              children: [
                _Section(l10n.sectionThisDevice),
                ListTile(
                  key: const Key('device-name'),
                  leading: const Icon(Icons.badge_outlined),
                  title: Text(l10n.deviceName),
                  subtitle: Text(settings.deviceName),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => unawaited(_editName(context, settings)),
                ),
                ListTile(
                  leading: const Icon(Icons.fingerprint),
                  title: Text(l10n.deviceId),
                  subtitle: SelectableText(formatDeviceId(scope.deviceId)),
                ),
                const _AddressTile(),
                _Section(l10n.sectionApp),
                _ChoiceTile<String?>(
                  key: const Key('language'),
                  icon: Icons.language,
                  title: l10n.language,
                  value: settings.languageCode,
                  options: {
                    null: l10n.languageSystem,
                    for (final code in supportedLanguageCodes) code: languageNames[code]!,
                  },
                  onChanged: (value) => unawaited(settings.setLanguageCode(value)),
                ),
                _ChoiceTile<ThemeMode>(
                  key: const Key('theme'),
                  icon: Icons.brightness_6_outlined,
                  title: l10n.theme,
                  value: settings.themeMode,
                  options: {
                    ThemeMode.system: l10n.themeSystem,
                    ThemeMode.light: l10n.themeLight,
                    ThemeMode.dark: l10n.themeDark,
                  },
                  onChanged: (value) => unawaited(settings.setThemeMode(value)),
                ),
                const _DownloadFolderTile(),
                SwitchListTile(
                  key: const Key('accept-files'),
                  secondary: const Icon(Icons.download_done_outlined),
                  title: Text(l10n.acceptFiles),
                  subtitle: Text(l10n.acceptFilesHelp),
                  value: settings.acceptFiles,
                  onChanged: (value) => unawaited(settings.setAcceptFiles(value)),
                ),
                SwitchListTile(
                  key: const Key('auto-copy'),
                  secondary: const Icon(Icons.content_paste_outlined),
                  title: Text(l10n.autoCopy),
                  subtitle: Text(l10n.autoCopyHelp),
                  value: settings.autoCopy,
                  onChanged: (value) => unawaited(settings.setAutoCopy(value)),
                ),
                _Section(l10n.sectionAbout),
                ListTile(
                  leading: const DuoLogo(size: 40),
                  title: Text(l10n.appTitle),
                  subtitle: Text('${l10n.version(appVersion)} · ${l10n.madeBy(makerName)}'),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(l10n.privacyNote, style: Theme.of(context).textTheme.bodyMedium),
                ),
                _LinkTile(
                  key: const Key('website'),
                  icon: Icons.language,
                  title: l10n.website,
                  uri: websiteUri,
                  label: websiteLabel,
                ),
                _LinkTile(
                  key: const Key('support'),
                  icon: Icons.mail_outline,
                  title: l10n.support,
                  uri: supportUri,
                  label: supportUri.path,
                ),
                _LinkTile(
                  key: const Key('privacy-policy'),
                  icon: Icons.privacy_tip_outlined,
                  title: l10n.privacyPolicy,
                  uri: privacyPolicyUri,
                ),
                ListTile(
                  leading: const Icon(Icons.code),
                  title: Text(l10n.sourceCode),
                  subtitle: Text(sourceCodeUri.toString()),
                  onTap: () => unawaited(scope.platform.openWebPage(sourceCodeUri)),
                ),
                ListTile(
                  leading: const Icon(Icons.description_outlined),
                  title: Text(l10n.licenses),
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: l10n.appTitle,
                    applicationVersion: appVersion,
                    applicationIcon: const Padding(padding: EdgeInsets.all(8), child: DuoLogo(size: 48)),
                    applicationLegalese: '© 2026 $makerName · Apache License 2.0',
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _editName(BuildContext context, AppSettings settings) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NameDialog(initial: settings.deviceName),
    );
    if (name != null) {
      await settings.setDeviceName(name);
    }
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
    );
  }
}

/// A row under About that opens a web page or the mail app.
class _LinkTile extends StatelessWidget {
  const _LinkTile({super.key, required this.icon, required this.title, required this.uri, this.label});

  final IconData icon;
  final String title;
  final Uri uri;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final scope = DuoScope.of(context);
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: label == null ? null : Text(label!),
      onTap: () async {
        final messenger = ScaffoldMessenger.of(context);
        final failed = AppLocalizations.of(context).openLinkFailed(uri.scheme == 'mailto' ? uri.path : uri.toString());
        if (!await scope.platform.openWebPage(uri)) {
          messenger.showSnackBar(SnackBar(content: Text(failed)));
        }
      },
    );
  }
}

class _ChoiceTile<T> extends StatelessWidget {
  const _ChoiceTile({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: DropdownButton<T>(
        value: value,
        underline: const SizedBox.shrink(),
        items: [for (final entry in options.entries) DropdownMenuItem<T>(value: entry.key, child: Text(entry.value))],
        onChanged: (selected) {
          if (selected != null || null is T) {
            onChanged(selected as T);
          }
        },
      ),
    );
  }
}

class _AddressTile extends StatelessWidget {
  const _AddressTile();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scope = DuoScope.of(context);
    return FutureBuilder<List<String>>(
      future: scope.platform.localAddresses(),
      builder: (context, snapshot) {
        final addresses = snapshot.data ?? const [];
        final port = scope.node.port;
        final text = addresses.isEmpty || port == null
            ? l10n.networkAddressUnknown
            : addresses.map((address) => '$address:$port').join('\n');
        return ListTile(
          leading: const Icon(Icons.lan_outlined),
          title: Text(l10n.networkAddress),
          subtitle: SelectableText(text),
          trailing: addresses.isEmpty
              ? null
              : IconButton(
                  tooltip: l10n.copy,
                  icon: const Icon(Icons.copy_rounded),
                  onPressed: () => unawaited(Clipboard.setData(ClipboardData(text: text))),
                ),
        );
      },
    );
  }
}

class _DownloadFolderTile extends StatelessWidget {
  const _DownloadFolderTile();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scope = DuoScope.of(context);
    if (!scope.platform.canChooseDownloadFolder) {
      return ListTile(
        leading: const Icon(Icons.folder_outlined),
        title: Text(l10n.receivedFiles),
        subtitle: Text(l10n.receivedFilesAndroid),
      );
    }
    return FutureBuilder(
      future: scope.platform.defaultDownloadDirectory(),
      builder: (context, snapshot) {
        final path = scope.settings.downloadFolder ?? snapshot.data?.path ?? '';
        return ListTile(
          key: const Key('download-folder'),
          leading: const Icon(Icons.folder_outlined),
          title: Text(l10n.receivedFiles),
          subtitle: Text(path),
          trailing: TextButton(
            onPressed: () async {
              final chosen = await getDirectoryPath(initialDirectory: path.isEmpty ? null : path);
              if (chosen != null) {
                await scope.settings.setDownloadFolder(chosen);
              }
            },
            child: Text(l10n.changeFolder),
          ),
        );
      },
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.initial});

  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial);
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_form.currentState!.validate()) {
      Navigator.of(context).pop(_controller.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.deviceName),
      content: Form(
        key: _form,
        child: TextFormField(
          key: const Key('device-name-field'),
          controller: _controller,
          autofocus: true,
          maxLength: 64,
          decoration: InputDecoration(helperText: l10n.deviceNameHelp),
          validator: (value) => (value ?? '').trim().isEmpty ? l10n.deviceNameEmpty : null,
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.cancel)),
        FilledButton(onPressed: _submit, child: Text(l10n.save)),
      ],
    );
  }
}
