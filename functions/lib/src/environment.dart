import 'dart:io';

/// Whether [environment] looks like a Firebase Emulator Suite process.
///
/// The emulator exports different markers depending on how the process was
/// started (`firebase emulators:start`, a standalone functions emulator, or a
/// test harness), so any of them is treated as "local".
bool isFirebaseEmulatorEnvironment(Map<String, String> environment) =>
    environment['FUNCTIONS_EMULATOR'] == 'true' ||
    environment.containsKey('FIRESTORE_EMULATOR_HOST') ||
    environment.containsKey('FIREBASE_EMULATOR_HUB') ||
    environment.containsKey('FIREBASE_AUTH_EMULATOR_HOST');

/// The current process environment, as a map.
Map<String, String> get processEnvironment => Platform.environment;
