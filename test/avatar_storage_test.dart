import 'dart:typed_data';

import 'package:aclub2/repo.dart';
import 'package:aclub2/services/avatar_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAvatarStorageStrategy() implements AvatarStorageStrategy {
  String? lastUploadedUid;
  Uint8List? lastUploadedBytes;
  String? lastUploadedContentType;
  String? lastDeletedUid;

  @override
  Future<String> uploadAvatar({
    required String uid,
    required Uint8List bytes,
    String contentType = 'image/jpeg',
  }) async {
    lastUploadedUid = uid;
    lastUploadedBytes = bytes;
    lastUploadedContentType = contentType;
    return 'fake://avatars/$uid';
  }

  @override
  Future<void> deleteAvatar(String uid) async {
    lastDeletedUid = uid;
  }
}

void main() {
  group('resolveAvatarStorageBackend', () {
    test('defaults to firestore', () {
      expect(resolveAvatarStorageBackend(), AvatarStorageBackend.firestore);
      expect(resolveAvatarStorageBackend(''), AvatarStorageBackend.firestore);
      expect(resolveAvatarStorageBackend('firestore'), AvatarStorageBackend.firestore);
    });

    test('resolves firebase_storage variants', () {
      expect(resolveAvatarStorageBackend('firebase_storage'), AvatarStorageBackend.firebaseStorage);
      expect(resolveAvatarStorageBackend('firebaseStorage'), AvatarStorageBackend.firebaseStorage);
      expect(resolveAvatarStorageBackend('storage'), AvatarStorageBackend.firebaseStorage);
      expect(resolveAvatarStorageBackend('  STORAGE  '), AvatarStorageBackend.firebaseStorage);
    });
  });

  group('createAvatarStorageStrategy', () {
    test('returns FirestoreAvatarStrategy for firestore backend', () {
      final strategy = createAvatarStorageStrategy(backend: AvatarStorageBackend.firestore);
      expect(strategy, isA<FirestoreAvatarStrategy>());
    });

    test('returns FirebaseStorageAvatarStrategy for firebaseStorage backend', () {
      final strategy = createAvatarStorageStrategy(backend: AvatarStorageBackend.firebaseStorage);
      expect(strategy, isA<FirebaseStorageAvatarStrategy>());
    });
  });

  group('FirestoreAvatarStrategy.parseUid', () {
    test('extracts uid with or without query string', () {
      expect(FirestoreAvatarStrategy.parseUid('firestore://avatars/user123'), 'user123');
      expect(FirestoreAvatarStrategy.parseUid('firestore://avatars/user123?v=1700000000'), 'user123');
    });

    test('returns null for non-firestore or empty URIs', () {
      expect(FirestoreAvatarStrategy.parseUid('https://example.com/a.jpg'), isNull);
      expect(FirestoreAvatarStrategy.parseUid('firestore://avatars/'), isNull);
      expect(FirestoreAvatarStrategy.parseUid('firestore://avatars/?v=1'), isNull);
    });
  });

  group('AlpineRepository avatar delegation', () {
    test('delegates uploadUserAvatar and deleteUserAvatar to injected strategy', () async {
      final fake = _FakeAvatarStorageStrategy();
      final repo = AlpineRepository(avatarStorage: fake);
      final bytes = Uint8List.fromList([1, 2, 3]);

      final url = await repo.uploadUserAvatar(
        uid: 'u1',
        bytes: bytes,
        contentType: 'image/png',
      );
      expect(url, 'fake://avatars/u1');
      expect(fake.lastUploadedUid, 'u1');
      expect(fake.lastUploadedBytes, bytes);
      expect(fake.lastUploadedContentType, 'image/png');

      await repo.deleteUserAvatar('u1');
      expect(fake.lastDeletedUid, 'u1');
    });
  });
}
