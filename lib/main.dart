import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import 'src/app/app.dart';
import 'src/app/bootstrap.dart';
import 'src/platform/platform_services.dart';
import 'src/ui/startup_error_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _launch(IoPlatformServices());
}

Future<void> _launch(PlatformServices platform) async {
  try {
    final services = await startDuo(platform);
    runApp(
      _Lifecycle(
        services: services,
        child: DuoApp(
          controller: services.controller,
          settings: services.settings,
          platform: services.platform,
          deviceId: services.identity.id,
        ),
      ),
    );
  } on DamagedIdentityException catch (e) {
    runApp(
      StartupErrorApp(
        error: e,
        onReset: () async {
          await resetIdentity(e.file);
          await _launch(platform);
        },
      ),
    );
  } catch (e) {
    runApp(StartupErrorApp(error: e));
  }
}

/// Announces the device when the app returns to the foreground, so other
/// devices see it again at once, and shuts the node down on exit.
class _Lifecycle extends StatefulWidget {
  const _Lifecycle({required this.services, required this.child});

  final DuoServices services;
  final Widget child;

  @override
  State<_Lifecycle> createState() => _LifecycleState();
}

class _LifecycleState extends State<_Lifecycle> {
  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onResume: () => unawaited(widget.services.node.refreshNetwork()),
      onExitRequested: () async {
        await widget.services.dispose();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
