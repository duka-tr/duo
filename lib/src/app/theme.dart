import 'package:material_ui/material_ui.dart';

/// Brand colors, shared with the logo (`docs/images/logo.svg`).
abstract final class DuoColors {
  static const Color tealLight = Color(0xFF14B8A6);
  static const Color teal = Color(0xFF0F766E);
  static const Color amber = Color(0xFFFFB300);
  static const Color amberDark = Color(0xFFE09A00);
}

ThemeData buildTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(seedColor: DuoColors.teal, brightness: brightness);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    visualDensity: VisualDensity.adaptivePlatformDensity,
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}
