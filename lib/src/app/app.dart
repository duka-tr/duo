import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../core/node/node_api.dart';
import '../platform/platform_services.dart';
import '../ui/home_screen.dart';
import '../ui/pairing_dialog.dart';
import 'duo_controller.dart';
import 'settings.dart';
import 'theme.dart';

/// Makes the app's services available to every widget below it.
class DuoScope extends InheritedWidget {
  const DuoScope({
    super.key,
    required this.controller,
    required this.settings,
    required this.platform,
    required this.deviceId,
    required super.child,
  });

  final DuoController controller;
  final AppSettings settings;
  final PlatformServices platform;

  /// This device's ID, for the settings screen.
  final String deviceId;

  NodeApi get node => controller.node;

  static DuoScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<DuoScope>();
    assert(scope != null, 'No DuoScope above this widget');
    return scope!;
  }

  @override
  bool updateShouldNotify(DuoScope oldWidget) =>
      controller != oldWidget.controller || settings != oldWidget.settings || platform != oldWidget.platform;
}

/// Root widget: theme, language and the pairing dialogs on top of the home
/// screen.
class DuoApp extends StatelessWidget {
  const DuoApp({
    super.key,
    required this.controller,
    required this.settings,
    required this.platform,
    required this.deviceId,
  });

  final DuoController controller;
  final AppSettings settings;
  final PlatformServices platform;
  final String deviceId;

  @override
  Widget build(BuildContext context) {
    return DuoScope(
      controller: controller,
      settings: settings,
      platform: platform,
      deviceId: deviceId,
      child: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => MaterialApp(
          onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: settings.themeMode,
          locale: settings.languageCode == null ? null : Locale(settings.languageCode!),
          supportedLocales: AppLocalizations.supportedLocales,
          // The plural `delegates` also brings the Cupertino localizations
          // that text fields need in every supported language.
          localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
          home: const PairingCoordinator(child: HomeScreen()),
        ),
      ),
    );
  }
}
