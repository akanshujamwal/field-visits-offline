import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'core/app_log.dart';
import 'data/sqlite_visit_repository.dart';
import 'screens/startup_error_screen.dart';
import 'screens/visits_screen.dart';
import 'sync/sync_engine.dart';
import 'sync/sync_scheduler.dart';
import 'sync/visit_api.dart';
import 'visits_controller.dart';

/// The network simulator is a developer tool. It is shown in debug builds, or
/// in a release build made with `--dart-define=SHOW_NETWORK_SIMULATOR=true`.
const bool showNetworkSimulator =
    kDebugMode || bool.fromEnvironment('SHOW_NETWORK_SIMULATOR');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  _installGlobalErrorHandlers();
  runApp(const AppRoot());
}

/// Nothing uncaught may crash the app or vanish silently: log it, keep going.
/// Data is already safe in SQLite, so the app can carry on after most errors.
void _installGlobalErrorHandlers() {
  FlutterError.onError = (details) {
    AppLog.error('Flutter framework error', details.exception, details.stack);
    if (kDebugMode) FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    AppLog.error('Uncaught async error', error, stack);
    return true; // handled: do not crash the app
  };
  if (kReleaseMode) {
    // Replace the red error screen with something calm and generic.
    ErrorWidget.builder = (_) => const Material(
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('Something went wrong showing this part of the '
                  'screen. Your saved visits are safe.'),
            ),
          ),
        );
  }
}

/// Everything the app needs, built once at startup.
class AppServices {
  AppServices(this.controller, this.scheduler);
  final VisitsController controller;
  final SyncScheduler scheduler;
}

/// Wiring lives here and only here. To use a real backend, replace
/// [FakeVisitApi] with an HTTP implementation of VisitApi.
Future<AppServices> createServices() async {
  final repository = await SqliteVisitRepository.open();
  final api = FakeVisitApi();
  final engine = SyncEngine(repository: repository, api: api);
  final scheduler = SyncScheduler(engine: engine, repository: repository);
  final controller = VisitsController(
    repository: repository,
    scheduler: scheduler,
    fakeApi: api,
  );
  await controller.reload();
  await scheduler.start();
  return AppServices(controller, scheduler);
}

/// Opens storage, then shows the app. If storage cannot open (disk full,
/// damaged database, newer schema from a downgrade) it shows a clear message
/// with a retry button instead of a blank or crashed screen.
class AppRoot extends StatefulWidget {
  const AppRoot({super.key, this.servicesFactory = createServices});

  final Future<AppServices> Function() servicesFactory;

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  late Future<AppServices> _services;

  @override
  void initState() {
    super.initState();
    _services = _start();
  }

  Future<AppServices> _start() async {
    try {
      return await widget.servicesFactory();
    } catch (e, st) {
      AppLog.error('Startup failed', e, st);
      rethrow;
    }
  }

  void _retry() {
    final next = _start();
    setState(() {
      _services = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AppServices>(
      future: _services,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          return FieldVisitsApp(controller: snapshot.data!.controller);
        }
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme,
          home: snapshot.hasError
              ? StartupErrorScreen(onRetry: _retry)
              : const Scaffold(body: Center(child: CircularProgressIndicator())),
        );
      },
    );
  }
}

final appTheme = ThemeData(
  colorSchemeSeed: const Color(0xFF1B6E5A),
  useMaterial3: true,
);

class FieldVisitsApp extends StatelessWidget {
  const FieldVisitsApp({super.key, required this.controller});

  final VisitsController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Field Visits',
      debugShowCheckedModeBanner: false,
      theme: appTheme,
      home: VisitsScreen(
        controller: controller,
        showNetworkSimulator: showNetworkSimulator,
      ),
    );
  }
}
