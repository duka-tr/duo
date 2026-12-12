import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../app/theme.dart';
import 'logo.dart';

/// Shown instead of the app when it cannot start. When the identity file
/// is damaged, [onReset] lets the person create a new one.
class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({super.key, required this.error, this.onReset});

  final Object error;
  final Future<void> Function()? onReset;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      home: Builder(
        builder: (context) {
          final l10n = AppLocalizations.of(context);
          return Scaffold(
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const DuoLogo(size: 64),
                      const SizedBox(height: 24),
                      Text(l10n.startupFailedTitle, style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 12),
                      SelectableText(
                        onReset != null ? l10n.identityDamagedBody : l10n.startupFailedBody('$error'),
                        textAlign: TextAlign.center,
                      ),
                      if (onReset != null) ...[
                        const SizedBox(height: 24),
                        FilledButton(onPressed: onReset, child: Text(l10n.resetIdentity)),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
