import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';

import '../utils/avatar_compression.dart';

/// Backend used to persist user profile avatars.
enum AvatarStorageBackend() {
  /// Demo mode: stores compressed image bytes inside a Firestore document.
  firestore,

  /// Production mode: stores image files in Firebase Storage.
  firebaseStorage,
}

/// Compile-time switch (`--dart-define=AVATAR_STORAGE=firebase_storage` or
/// `firestore`). Defaults to `firestore` for demo purposes; change
/// `defaultValue` to `firebase_storage` (or pass the dart-define) for
/// production.
const String _avatarStorageEnv = String.fromEnvironment(
  'AVATAR_STORAGE',
  defaultValue: 'firestore',
);

/// Resolves which [AvatarStorageBackend] to use from [value].
AvatarStorageBackend resolveAvatarStorageBackend([
  String value = _avatarStorageEnv,
]) {
  return switch (value.trim().toLowerCase()) {
    'storage' || 'firebase_storage' || 'firebasestorage' => AvatarStorageBackend.firebaseStorage,
    _ => AvatarStorageBackend.firestore,
  };
}

/// Strategy for uploading and deleting user profile avatars.
abstract interface class AvatarStorageStrategy() {
  /// Uploads [bytes] for [uid] and returns the URL/URI to store in
  /// `UserProfile.photoUrl`.
  Future<String> uploadAvatar({
    required String uid,
    required Uint8List bytes,
    String contentType = 'image/jpeg',
  });

  /// Deletes any stored avatar for [uid].
  Future<void> deleteAvatar(String uid);
}

/// Production strategy backed by Firebase Storage (`avatars/$uid/avatar.$ext`).
class FirebaseStorageAvatarStrategy({FirebaseStorage? storage})
    implements AvatarStorageStrategy {
  final FirebaseStorage? _customStorage = storage;
  FirebaseStorage get _storage => _customStorage ?? FirebaseStorage.instance;

  @override
  Future<String> uploadAvatar({
    required String uid,
    required Uint8List bytes,
    String contentType = 'image/jpeg',
  }) async {
    final ext = switch (contentType) {
      'image/png' => 'png',
      'image/webp' => 'webp',
      _ => 'jpg',
    };
    final ref = _storage.ref('avatars/$uid/avatar.$ext');
    await ref.putData(
      bytes,
      SettableMetadata(
        contentType: contentType,
        cacheControl: 'public, max-age=86400',
      ),
    );
    return ref.getDownloadURL();
  }

  @override
  Future<void> deleteAvatar(String uid) async {
    for (final ext in const ['jpg', 'png', 'webp']) {
      try {
        await _storage.ref('avatars/$uid/avatar.$ext').delete();
      } on FirebaseException catch (e) {
        if (e.code != 'object-not-found') rethrow;
      }
    }
  }
}

/// Demo strategy backed by Cloud Firestore (`avatars/{uid}`).
///
/// Stores the raw image bytes in a `Blob` field and returns a synthetic
/// `firestore://avatars/$uid?v=<timestamp>` URI for `UserProfile.photoUrl`.
class FirestoreAvatarStrategy({FirebaseFirestore? firestore})
    implements AvatarStorageStrategy {
  /// Collection holding avatar documents, keyed by user UID.
  static const String collectionName = 'avatars';

  /// URI scheme prefix written to `UserProfile.photoUrl`.
  static const String uriPrefix = 'firestore://avatars/';

  /// Firestore documents are capped at 1 MiB including field/path overhead.
  /// Keep the binary payload under 950 KB so the document always fits.
  static const int maxDocumentPayloadBytes = 950 * 1024;

  final FirebaseFirestore? _customFirestore = firestore;
  FirebaseFirestore get _firestore => _customFirestore ?? FirebaseFirestore.instance;

  @override
  Future<String> uploadAvatar({
    required String uid,
    required Uint8List bytes,
    String contentType = 'image/jpeg',
  }) async {
    var payload = bytes;
    var resolvedType = contentType;
    if (payload.length > maxDocumentPayloadBytes) {
      final compressed = await compressAvatarImage(
        payload,
        contentType: resolvedType,
        maxBytes: maxDocumentPayloadBytes,
      );
      payload = compressed.bytes;
      resolvedType = compressed.contentType;
    }

    await _firestore.collection(collectionName).doc(uid).set({
      'data': Blob(payload),
      'contentType': resolvedType,
      'updatedAt': FieldValue.serverTimestamp(),
    });

    final version = DateTime.now().millisecondsSinceEpoch;
    return '$uriPrefix$uid?v=$version';
  }

  @override
  Future<void> deleteAvatar(String uid) async {
    await _firestore.collection(collectionName).doc(uid).delete();
  }

  /// Extracts the user UID from a `firestore://avatars/<uid>?v=...` URI, or
  /// returns `null` if [uri] is not a Firestore avatar URI.
  static String? parseUid(String uri) {
    if (!uri.startsWith(uriPrefix)) return null;
    final rest = uri.substring(uriPrefix.length);
    final queryIndex = rest.indexOf('?');
    final uid = (queryIndex >= 0 ? rest.substring(0, queryIndex) : rest).trim();
    return uid.isEmpty ? null : uid;
  }
}

/// Creates the [AvatarStorageStrategy] for [backend].
AvatarStorageStrategy createAvatarStorageStrategy({
  AvatarStorageBackend? backend,
  FirebaseFirestore? firestore,
  FirebaseStorage? storage,
}) {
  final resolved = backend ?? resolveAvatarStorageBackend();
  return switch (resolved) {
    AvatarStorageBackend.firestore => FirestoreAvatarStrategy(firestore: firestore),
    AvatarStorageBackend.firebaseStorage => FirebaseStorageAvatarStrategy(storage: storage),
  };
}
