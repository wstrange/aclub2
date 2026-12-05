import 'dart:async';
import 'dart:io';

import 'package:aclub2/firebase_options.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' hide EmailAuthProvider;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

import 'package:bloc_signals_flutter/bloc_signals_flutter.dart';

import 'routes.dart';
import 'services/facebook_auth_io.dart' show initializeFacebookAuth;
import 'services/fcm_service.dart';
import 'state/user_state_cubit.dart';

final _log = Logger('main');

void main() async {
  Logger.root.level = kDebugMode ? Level.ALL : Level.WARNING;
  Logger.root.onRecord.listen((record) {
    print('${record.level.name}: ${record.message}');
  });

  // BlocSignalObserver.observer = DevToolsBlocSignalObserver();

  // Only enable telemetry in debug mode to optimize production performance
  if (kDebugMode) {
    BlocSignalObserver.observer = DevToolsBlocSignalObserver();
  }

  try {
    WidgetsFlutterBinding.ensureInitialized();
    // 1. Still initialize Firebase normally first!
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

    // 2. Redirect to Local Emulators only during development
    if (kDebugMode) {
      await _connectToFirebaseEmulator();
    }

    // 3. macOS Facebook Auth uses the webview OAuth flow which needs a
    // one-time session bootstrap (keychain-backed). No-op until the Meta App
    // ID is configured (kFacebookAppId in services/facebook_auth_io.dart).
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
      await initializeFacebookAuth();
    }

    // 4. Determine the initial route by evaluating the guard pipeline
    final initialRoutes = await appGuard(const [], const [HomeRoute()]);
    final initialRoute = initialRoutes.last;
    routerConfig = createRouterConfig(initial: initialRoute);

    // 5. Initialize FCM notification service
    await fcmService.initialize();

    // 6. React to auth state changes (e.g. sign out) across the app lifecycle
    FirebaseAuth.instance.authStateChanges().listen((user) async {
      try {
        if (user == null) {
          final previousUid = userStateCubit.state.value?.user.uid;
          final previousSections = userStateCubit.state.value?.userSections.map((s) => s.id).toList() ?? const [];
          if (previousUid != null) {
            unawaited(fcmService.handleSignOut(previousUid, memberSectionIds: previousSections));
          }
          userStateCubit.clear();
          unawaited(routerConfig.router.reevaluate());
        }
      } catch (e) {
        _log.warning('Error in authStateChanges listener: $e');
      }
    });

    runApp(
      BlocSignalProvider<UserStateCubit>.value(
        value: userStateCubit,
        child: MaterialApp.router(
          routerConfig: routerConfig,
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
            // Explicitly declare Roboto (already bundled with Flutter Web) to
            // prevent the "Could not find Noto fonts" warning in Chrome.
            fontFamily: 'Roboto',
          ),
        ),
      ),
    );
  } catch (e, st) {
    _log.severe('Failed to initialize app: $e', e, st);
    // print(st);
    _runBootstrapErrorApp(e);
  }
}

/// Last-resort error UI when bootstrap (Firebase init, provider config, or
/// guard evaluation) fails. Without this, a bootstrap failure leaves the
/// app on a blank screen in release with no visible diagnostics.
void _runBootstrapErrorApp(Object error) {
  runApp(
    MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Error')),
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: Text('The app failed to start. Please try again later.\n\n$error', textAlign: TextAlign.center),
          ),
        ),
      ),
    ),
  );
}

Future<void> _connectToFirebaseEmulator() async {
  // Physical Android devices reach the host through `adb reverse`, which maps
  // the device's localhost; the Android emulator reaches it at 10.0.2.2.
  // Override explicitly with --dart-define=EMULATOR_HOST=localhost.
  const override = String.fromEnvironment('EMULATOR_HOST');
  final String localHost;
  if (override.isNotEmpty) {
    localHost = override;
  } else if (kIsWeb) {
    localHost = 'localhost';
  } else {
    localHost = Platform.isAndroid ? '10.0.2.2' : 'localhost';
  }

  _log.info('Connecting to Firebase Emulator at $localHost...');

  try {
    // Optional: Turn off SSL/Persistence constraints if hitting emulator sync lags
    FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: false, sslEnabled: false);

    // autohost mapping is disabled for running on a usb connected android device vs. an emulator

    // Connect Auth Emulator (default port: 9099)
    await FirebaseAuth.instance.useAuthEmulator(localHost, 9099, automaticHostMapping: false);

    // Connect Firestore Emulator (default port: 8080)
    FirebaseFirestore.instance.useFirestoreEmulator(localHost, 8080, automaticHostMapping: false);

    // Connect Storage Emulator (default port: 9199)
    await FirebaseStorage.instance.useStorageEmulator(localHost, 9199);
  } catch (e) {
    _log.warning('Error connecting to Firebase Emulator: $e');
  }
}
