import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:shared_models/shared_models.dart';
import 'package:logging/logging.dart';

import 'services/avatar_storage.dart';

final _log = Logger("Repository");

const String defaultSectionId = "national";

final repository = AlpineRepository();

/// One bounded page of section members (see [AlpineRepository.getSectionMembersPage]).
class MembersPage({required this.members, this.nextCursor}) {
  final List<SectionMember> members;

  /// Firestore `QueryDocumentSnapshot` used to fetch the next page. `null`
  /// once the whole subcollection has been paged through.
  final Object? nextCursor;

  bool get hasMore => nextCursor != null;
}

class _CachedUserProfile({required this.profile, required this.cachedAt}) {
  final UserProfile? profile;
  final DateTime cachedAt;
}

class AlpineRepository({
  FirebaseFirestore? firestore,
  FirebaseStorage? storage,
  AvatarStorageStrategy? avatarStorage,
  AvatarStorageBackend? avatarStorageBackend,
}) {
  final FirebaseFirestore? _customFirestore = firestore;
  final FirebaseStorage? _customStorage = storage;
  final AvatarStorageStrategy? _customAvatarStorage = avatarStorage;
  final AvatarStorageBackend? _avatarStorageBackend = avatarStorageBackend;
  FirebaseFirestore get _firestore => _customFirestore ?? FirebaseFirestore.instance;
  late final AvatarStorageStrategy _avatarStorage = _customAvatarStorage ??
      createAvatarStorageStrategy(
        backend: _avatarStorageBackend,
        firestore: _customFirestore,
        storage: _customStorage,
      );

  this;

  Stream<List<Section>> streamSections() {
    return _firestore.collection('sections').snapshots().map((snapshot) {
      return snapshot.docs.map((doc) => Section.fromJson({...doc.data(), 'id': doc.id})).toList();
    });
  }

  // Listen for updates for a user in a section
  Stream<SectionMember?> streamMember(String sectionId, String uid) {
    _log.fine('streamMember for section $sectionId, for user $uid');
    return _firestore.collection('sections').doc(sectionId).collection('members').doc(uid).snapshots().map((doc) {
      if (!doc.exists || doc.data() == null) return null;
      return SectionMember.fromJson({...?doc.data(), 'id': doc.id});
    });
  }

  Future<List<SectionMember>> getSectionMembers(String sectionId) async {
    final snapshot = await _firestore.collection('sections').doc(sectionId).collection('members').get();
    return snapshot.docs.map((doc) => SectionMember.fromJson({...doc.data(), 'id': doc.id})).toList();
  }

  /// Fetches a bounded page of section members.
  ///
  /// Unlike [getSectionMembers] (which reads the whole subcollection, costing
  /// one read per member), this costs at most [limit] document reads per call,
  /// making picker-style UIs scale with the visible page rather than with the
  /// size of the section. Pass the previous page's [MembersPage.nextCursor] as
  /// [startAfter] to fetch the next page.
  Future<MembersPage> getSectionMembersPage(String sectionId, {int limit = 40, Object? startAfter}) async {
    var query = _firestore.collection('sections').doc(sectionId).collection('members').limit(limit);
    if (startAfter != null) {
      query = query.startAfterDocument(startAfter as QueryDocumentSnapshot<Map<String, dynamic>>);
    }
    final snapshot = await query.get();
    return MembersPage(
      members: snapshot.docs.map((doc) => SectionMember.fromJson({...doc.data(), 'id': doc.id})).toList(),
      // Only a full page can have a successor. A short (or empty) page means
      // the collection is exhausted, so clear the cursor and `hasMore` with
      // it; otherwise callers keep requesting empty pages forever.
      nextCursor: snapshot.docs.length == limit ? snapshot.docs.last : null,
    );
  }

  /// Counts section members with an aggregate query.
  ///
  /// Aggregate count queries are billed as 1 read per 1000 matching documents
  /// instead of 1 read per document, so they are a cheap way to show true
  /// counts alongside a windowed member list (see [streamSectionMembers]).
  /// Filter to a [SectionRole] by passing [role].
  Future<int> getSectionMemberCount(String sectionId, {SectionRole? role}) async {
    Query<Map<String, dynamic>> query = _firestore.collection('sections').doc(sectionId).collection('members');
    if (role != null) {
      query = query.where('sectionRole', isEqualTo: role.name);
    }
    final snapshot = await query.count().get();
    return snapshot.count ?? 0;
  }

  /// Searches section members by name or email using normalized `searchTokens`
  /// stored on `/sections/{sectionId}/members/{userId}`.
  ///
  /// Uses a single Firestore `array-contains` query scoped to [sectionId] and
  /// bounded by [limit], so it finds matching members anywhere in the section
  /// (even outside the initial loaded window) without requiring composite
  /// indexes or reading the entire subcollection.
  Future<List<SectionMember>> searchSectionMembers(String sectionId, String query, {int limit = 40}) async {
    final token = pickMemberSearchQueryToken(query);
    if (token == null) return const [];
    final snapshot = await _firestore
        .collection('sections')
        .doc(sectionId)
        .collection('members')
        .where('searchTokens', arrayContains: token)
        .limit(limit)
        .get();
    return snapshot.docs.map((doc) => SectionMember.fromJson({...doc.data(), 'id': doc.id})).toList();
  }

  /// Streams a bounded realtime window of at most [limit] section members
  /// (cost model matches [getSectionMembersPage]: reads scale with [limit],
  /// not with the size of the section). The [MembersPage.nextCursor] of the
  /// current window can be passed to [getSectionMembersPage] to page beyond
  /// what the listener covers.
  Stream<MembersPage> streamSectionMembers(String sectionId, {int limit = 40}) {
    return _firestore.collection('sections').doc(sectionId).collection('members').limit(limit).snapshots().map((
      snapshot,
    ) {
      return MembersPage(
        members: snapshot.docs.map((doc) => SectionMember.fromJson({...doc.data(), 'id': doc.id})).toList(),
        // A short window cannot have a successor (see getSectionMembersPage).
        nextCursor: snapshot.docs.length == limit ? snapshot.docs.last : null,
      );
    });
  }

  /// Streams published section events, optionally including drafts created or
  /// led by [includeDraftsForUserId].
  Stream<List<Event>> streamSectionEvents(String sectionId, {String? includeDraftsForUserId}) {
    final events = _firestore.collection('sections').doc(sectionId).collection('events');
    final query = includeDraftsForUserId == null
        ? events.where('status', isEqualTo: 'published')
        : events.where(
            Filter.or(
              Filter('status', isEqualTo: 'published'),
              Filter.and(
                Filter('status', isEqualTo: 'draft'),
                Filter.or(
                  Filter('creatorId', isEqualTo: includeDraftsForUserId),
                  Filter('tripLeaderIds', arrayContains: includeDraftsForUserId),
                ),
              ),
            ),
          );

    return query.snapshots().map((snapshot) {
      return snapshot.docs.map((doc) => Event.fromJson({...doc.data(), 'id': doc.id})).toList();
    });
  }

  Future<List<Event>> getSectionEvents(String sectionId) async {
    final snapshot = await _firestore.collection('sections').doc(sectionId).collection('events').get();
    return snapshot.docs.map((doc) => Event.fromJson({...doc.data(), 'id': doc.id})).toList();
  }

  Future<Event?> getEvent(String sectionId, String eventId) async {
    final doc = await _firestore.collection('sections').doc(sectionId).collection('events').doc(eventId).get();
    if (!doc.exists || doc.data() == null) return null;
    return Event.fromJson({...doc.data()!, 'id': doc.id});
  }

  Stream<Event?> streamEvent(String sectionId, String eventId) {
    return _firestore.collection('sections').doc(sectionId).collection('events').doc(eventId).snapshots().map((doc) {
      if (!doc.exists || doc.data() == null) return null;
      return Event.fromJson({...doc.data()!, 'id': doc.id});
    });
  }

  Future<String> createEvent(String sectionId, Event event) async {
    _log.fine('Creating event $event');
    if (event.id.isNotEmpty) {
      await _firestore.collection('sections').doc(sectionId).collection('events').doc(event.id).set(event.toJson());
      return event.id;
    }
    final docRef = await _firestore.collection('sections').doc(sectionId).collection('events').add(event.toJson());
    return docRef.id;
  }

  Future<void> updateEvent(String sectionId, Event event) async {
    _log.fine('Updating event $event');
    await _firestore.collection('sections').doc(sectionId).collection('events').doc(event.id).set(event.toJson());
  }

  Future<void> deleteEvent(String sectionId, String eventId) async {
    await _firestore.collection('sections').doc(sectionId).collection('events').doc(eventId).delete();
  }

  /// Creates a new [Event] that is a copy of [source] (see
  /// [Event.copyForDuplicate] for how dates, title, and trip leaders are
  /// handled). When [copyParticipantsAndLeaders] is true, the source's
  /// registrations are also copied to the new event.
  ///
  /// Returns the created event (with its Firestore document ID).
  Future<Event> duplicateEvent(
    String sectionId, {
    required Event source,
    required bool copyParticipantsAndLeaders,
    required String creatorId,
  }) async {
    final copy = source.copyForDuplicate(
      now: DateTime.now(),
      copyParticipantsAndLeaders: copyParticipantsAndLeaders,
      creatorId: creatorId,
    );

    try {
      final newId = await createEvent(sectionId, copy);
      final newEvent = copy.copyWith(id: newId);

      if (copyParticipantsAndLeaders) {
        final registrations = await getEventRegistrations(sectionId, source.id);
        final activeRegistrations = registrations
            .where((r) => r.status != RegistrationStatus.withdrawn && r.status != RegistrationStatus.rejected)
            .toList();
        _log.info('duplicateEvent(${source.id}) → new event $newId, copying ${activeRegistrations.length} registrations');
        for (final registration in activeRegistrations) {
          try {
            await registerForEvent(sectionId, newId, registration);
          } catch (e, st) {
            // Name the exact registration that failed so permission problems
            // (e.g. rules denying a leader copying another member's
            // registration) can be traced straight from the log.
            _log.warning(
              'duplicateEvent(${source.id}) → failed to copy registration '
              '${registration.id} (userId=${registration.userId}, '
              'status=${registration.status}) to event $newId in section $sectionId',
              e,
              st,
            );
            rethrow;
          }
        }
      }

      return newEvent;
    } on FirebaseException catch (e) {
      _log.warning(
        'duplicateEvent(${source.id}) → ${e.code} (section $sectionId, '
        'copyParticipantsAndLeaders=$copyParticipantsAndLeaders): ${e.message}',
        e,
      );
      rethrow;
    }
  }

  Stream<List<Registration>> streamEventRegistrations(String sectionId, String eventId) {
    _log.fine('streamEventRegistrations for section $sectionId, event $eventId');
    return _firestore
        .collection('sections')
        .doc(sectionId)
        .collection('events')
        .doc(eventId)
        .collection('registrations')
        .snapshots()
        .map((snapshot) {
          final list = snapshot.docs.map((doc) => Registration.fromJson({...doc.data(), 'id': doc.id})).toList();
          list.sort((a, b) => a.registeredAt.compareTo(b.registeredAt));
          return list;
        });
  }

  /// Streams the set of event IDs that [userId] is currently registered for.
  /// Uses a collectionGroup query on 'registrations'.
  Stream<Set<String>> streamUserRegisteredEventIds(String userId) {
    if (userId.isEmpty) return Stream.value(const <String>{});
    _log.fine('streamUserRegisteredEventIds for user $userId');
    return _firestore.collectionGroup('registrations').where('userId', isEqualTo: userId).snapshots().map((snapshot) {
      final eventIds = <String>{};
      for (final doc in snapshot.docs) {
        final data = doc.data();
        if (data['status'] != RegistrationStatus.rejected.name &&
            data['status'] != RegistrationStatus.withdrawn.name) {
          final eventId = doc.reference.parent.parent?.id;
          if (eventId != null) {
            eventIds.add(eventId);
          }
        }
      }
      return eventIds;
    });
  }

  Future<List<Registration>> getEventRegistrations(String sectionId, String eventId) async {
    final snapshot = await _firestore
        .collection('sections')
        .doc(sectionId)
        .collection('events')
        .doc(eventId)
        .collection('registrations')
        .get();
    _log.fine(
      'getEventRegistrations for section $sectionId, event $eventId found ${snapshot.docs.length} registrations',
    );
    final list = snapshot.docs.map((doc) => Registration.fromJson({...doc.data(), 'id': doc.id})).toList();
    list.sort((a, b) => a.registeredAt.compareTo(b.registeredAt));
    return list;
  }

  Future<void> registerForEvent(String sectionId, String eventId, Registration registration) async {
    await _firestore
        .collection('sections')
        .doc(sectionId)
        .collection('events')
        .doc(eventId)
        .collection('registrations')
        .doc(registration.userId)
        .set(registration.toJson());
  }

  Future<void> updateRegistrationStatus(String sectionId, String eventId, String userId, String newStatus) async {
    await _firestore
        .collection('sections')
        .doc(sectionId)
        .collection('events')
        .doc(eventId)
        .collection('registrations')
        .doc(userId)
        .update({'status': newStatus});
  }

  /// Withdraws a registration for [userId] (soft-delete).
  ///
  /// Updates status to [RegistrationStatus.withdrawn] and stamps [withdrawnByUserId]
  /// and [withdrawnAt]. If [withdrawnByUserId] matches [userId], it is treated as a
  /// self-withdrawal; otherwise, it is treated as a leader/admin removal.
  Future<void> withdrawRegistration(
    String sectionId,
    String eventId,
    String userId, {
    String? withdrawnByUserId,
  }) async {
    final now = DateTime.now();
    await _firestore
        .collection('sections')
        .doc(sectionId)
        .collection('events')
        .doc(eventId)
        .collection('registrations')
        .doc(userId)
        .update({
          'status': RegistrationStatus.withdrawn.name,
          'withdrawnByUserId': withdrawnByUserId ?? userId,
          'withdrawnAt': now,
          'updatedAt': now,
        });
  }

  /// Hard-deletes a registration for [userId] from [eventId] in [sectionId].
  ///
  /// NOTE: Prefer [withdrawRegistration] (soft-delete) to preserve the audit trail
  /// and ensure reliable notification delivery without delete-update race conditions.
  Future<void> removeRegistration(String sectionId, String eventId, String userId, {String? deletedByUserId}) async {
    final ref = _firestore
        .collection('sections')
        .doc(sectionId)
        .collection('events')
        .doc(eventId)
        .collection('registrations')
        .doc(userId);

    // Stamp who is performing the deletion so any onDelete Cloud Function
    // trigger can distinguish a self-withdrawal from a leader removal if called directly.
    if (deletedByUserId != null) {
      await ref.update({'deletedByUserId': deletedByUserId});
    }
    await ref.delete();
  }

  /// Templates
  Stream<List<Template>> streamTemplates() {
    return _firestore.collection('templates').snapshots().map((snapshot) {
      return snapshot.docs.map((doc) => Template.fromJson({...doc.data(), 'id': doc.id})).toList();
    });
  }

  Future<Template?> getTemplate(String templateId) async {
    final doc = await _firestore.collection('templates').doc(templateId).get();
    if (!doc.exists || doc.data() == null) return null;
    return Template.fromJson({...doc.data()!, 'id': doc.id});
  }

  Future<String> createTemplate(Template template) async {
    if (template.id.isNotEmpty) {
      await _firestore.collection('templates').doc(template.id).set(template.toJson());
      return template.id;
    }
    final docRef = await _firestore.collection('templates').add(template.toJson());
    return docRef.id;
  }

  Future<void> updateTemplate(Template template) async {
    await _firestore.collection('templates').doc(template.id).set(template.toJson());
  }

  Future<void> deleteTemplate(Template template) async {
    await _firestore.collection('templates').doc(template.id).delete();
  }

  static const _profileCacheTtl = Duration(minutes: 10);
  static const _profileCacheMaxEntries = 100;
  final _profileCache = <String, _CachedUserProfile>{};
  final _profileLoads = <String, Future<UserProfile?>>{};

  _CachedUserProfile? _cachedProfileFor(String uid) {
    final cached = _profileCache[uid];
    if (cached == null) return null;
    if (DateTime.now().difference(cached.cachedAt) > _profileCacheTtl) {
      _profileCache.remove(uid);
      return null;
    }

    // Refresh the insertion order so the map behaves as an LRU cache.
    _profileCache.remove(uid);
    _profileCache[uid] = cached;
    return cached;
  }

  void _cacheProfile(String uid, UserProfile? profile) {
    _profileCache.remove(uid);
    _profileCache[uid] = _CachedUserProfile(profile: profile, cachedAt: DateTime.now());
    while (_profileCache.length > _profileCacheMaxEntries) {
      _profileCache.remove(_profileCache.keys.first);
    }
  }

  /// User profile
  ///
  Future<UserProfile?> getUser(String uid) async {
    return await getUserProfile(uid);
  }

  Future<void> createUserProfile(UserProfile u) async {
    await _firestore.collection('users').doc(u.id).set(u.toJson());
    _cacheProfile(u.id, u);
    await _syncMemberSearchTokens(u);
  }

  Future<void> updateUserProfile(UserProfile u) async {
    await _firestore.collection('users').doc(u.id).set(u.toJson());
    _cacheProfile(u.id, u);
    await _syncMemberSearchTokens(u);
  }

  /// Keeps denormalized `searchTokens` on each of the user's `SectionMember`
  /// documents in sync with their current name and email.
  Future<void> _syncMemberSearchTokens(UserProfile u) async {
    try {
      final tokens = buildMemberSearchTokens(firstName: u.firstName, lastName: u.lastName, email: u.email);
      final sections = await getSections();
      if (sections.isEmpty) return;
      await Future.wait(
        sections.map((section) async {
          final memberRef = _firestore.collection('sections').doc(section.id).collection('members').doc(u.id);
          try {
            final snap = await memberRef.get();
            if (!snap.exists) return;
            await memberRef.update({'searchTokens': tokens});
          } catch (e, st) {
            _log.warning('Failed to sync searchTokens for ${u.id} in ${section.id}: $e', e, st);
          }
        }),
      );
    } catch (e, st) {
      _log.warning('Failed to sync searchTokens for ${u.id}: $e', e, st);
    }
  }

  /// Uploads a profile avatar image for [uid] using the configured
  /// [AvatarStorageStrategy] and returns its URL/URI.
  Future<String> uploadUserAvatar({
    required String uid,
    required Uint8List bytes,
    String contentType = 'image/jpeg',
  }) {
    return _avatarStorage.uploadAvatar(
      uid: uid,
      bytes: bytes,
      contentType: contentType,
    );
  }

  /// Deletes any custom profile avatar stored for [uid] using the configured
  /// [AvatarStorageStrategy].
  Future<void> deleteUserAvatar(String uid) {
    return _avatarStorage.deleteAvatar(uid);
  }

  /// Atomically registers an FCM token for the given [uid].
  Future<void> addFcmToken(String uid, String token) async {
    _log.fine('Adding FCM token for $uid');
    await _firestore.collection('users').doc(uid).update({
      'fcmTokens': FieldValue.arrayUnion([token]),
    });
  }

  /// Atomically unregisters an FCM token for the given [uid].
  Future<void> removeFcmToken(String uid, String token) async {
    _log.fine('Removing FCM token for $uid');
    await _firestore.collection('users').doc(uid).update({
      'fcmTokens': FieldValue.arrayRemove([token]),
    });
  }

  /// Records the current date/time as the user's waiver signing date.
  /// Uses a targeted `update` call so only `waiverSignedDate` is written,
  /// leaving all other profile fields unchanged.
  Future<void> updateWaiverSignedDate(String uid) async {
    final now = DateTime.now();
    await _firestore.collection('users').doc(uid).update({'waiverSignedDate': now});
    final cached = _cachedProfileFor(uid);
    if (cached?.profile != null) {
      _cacheProfile(uid, cached!.profile!.copyWith(waiverSignedDate: now));
    }
    _log.info('Waiver signed for $uid at $now');
  }

  Future<String> createSection(Section section) async {
    if (section.id.isNotEmpty) {
      await _firestore.collection('sections').doc(section.id).set(section.toJson());
      return section.id;
    }
    final ref = await _firestore.collection('sections').add(section.toJson());
    return ref.id;
  }

  Future<void> updateSection(Section section) async {
    await _firestore.collection('sections').doc(section.id).set(section.toJson());
  }

  Future<List<Section>> getSections() async {
    final snapshot = await _firestore.collection('sections').get();
    return snapshot.docs.map((doc) => Section.fromJson({...doc.data(), 'id': doc.id})).toList();
  }

  Future<Section?> getSection(String sectionId) async {
    final doc = await _firestore.collection('sections').doc(sectionId).get();
    if (!doc.exists) return null;
    return Section.fromJson({...doc.data()!, 'id': doc.id});
  }

  Future<void> deleteSection(Section section) async {
    await _firestore.collection('sections').doc(section.id).delete();
  }

  Future<UserProfile?> getUserProfile(String uid, {bool reload = false}) async {
    if (!reload) {
      final cached = _cachedProfileFor(uid);
      if (cached != null) return cached.profile;
    }

    final inFlight = _profileLoads[uid];
    if (inFlight != null) return inFlight;

    final load = _firestore.collection('users').doc(uid).get().then((doc) {
      final profile = doc.exists ? UserProfile.fromJson({...doc.data()!, 'id': doc.id}) : null;
      _cacheProfile(uid, profile);
      return profile;
    });
    _profileLoads[uid] = load;
    return load.whenComplete(() {
      if (identical(_profileLoads[uid], load)) _profileLoads.remove(uid);
    });
  }

  void clearProfileCache() {
    _profileCache.clear();
    _profileLoads.clear();
  }

  /// Batch loads UserProfiles for the given [uids].
  Future<Map<String, UserProfile>> getUserProfiles(List<String> uids) async {
    final uniqueIds = uids.where((id) => id.isNotEmpty).toSet().toList();
    if (uniqueIds.isEmpty) return {};

    final result = <String, UserProfile>{};
    final missingIds = <String>[];
    for (final uid in uniqueIds) {
      final cached = _cachedProfileFor(uid);
      if (cached == null) {
        missingIds.add(uid);
      } else if (cached.profile != null) {
        result[uid] = cached.profile!;
      }
    }

    // Chunk requests into max 30 documents per query (Firestore whereIn limit)
    for (var i = 0; i < missingIds.length; i += 30) {
      final chunk = missingIds.sublist(i, i + 30 > missingIds.length ? missingIds.length : i + 30);
      try {
        final snap = await _firestore.collection('users').where(FieldPath.documentId, whereIn: chunk).get();
        final loadedIds = <String>{};
        for (final doc in snap.docs) {
          final profile = UserProfile.fromJson({...doc.data(), 'id': doc.id});
          loadedIds.add(doc.id);
          result[doc.id] = profile;
          _cacheProfile(doc.id, profile);
        }
        for (final uid in chunk) {
          if (!loadedIds.contains(uid)) _cacheProfile(uid, null);
        }
      } catch (e) {
        _log.warning('Failed to batch load user profiles for chunk, falling back to point reads: $e');
        for (final uid in chunk) {
          try {
            final p = await getUserProfile(uid);
            if (p != null) result[uid] = p;
          } catch (_) {}
        }
      }
    }
    return result;
  }

  /// The sections the user is a member of, sourced from the
  /// `sections/{sectionId}/members/{userId}` subcollection (the source of
  /// truth for membership — the profile does not store section membership).
  ///
  /// Uses per-section point reads, since querying a collection group by
  /// `FieldPath.documentId` with a bare user ID is not supported.
  Future<List<SectionMember>> getUserMemberships(String uid, {List<Section>? sections}) async {
    final allSections = sections ?? await getSections();
    final results = await Future.wait(
      allSections.map((section) async {
        final doc = await _firestore.collection('sections').doc(section.id).collection('members').doc(uid).get();
        if (!doc.exists || doc.data() == null) return null;
        return SectionMember.fromJson({...doc.data()!, 'id': doc.id, 'sectionId': section.id});
      }),
    );
    return results.whereType<SectionMember>().toList();
  }

  // Add to section
  Future<void> addMemberToSection({
    required String sectionId,
    required String userId,
    SectionRole sectionRole = SectionRole.member,
  }) async {
    _log.info("Adding user $userId to section $sectionId");
    UserProfile? profile;
    try {
      profile = await getUserProfile(userId);
    } catch (_) {}
    final tokens = profile == null
        ? const <String>[]
        : buildMemberSearchTokens(firstName: profile.firstName, lastName: profile.lastName, email: profile.email);
    var s = SectionMember(
      sectionId: sectionId,
      id: userId,
      sectionRole: sectionRole,
      joinedAt: DateTime.now(),
      searchTokens: tokens,
    );
    await _firestore.collection('sections').doc(sectionId).collection('members').doc(userId).set(s.toJson());
  }

  // Remove from section
  Future<void> removeMemberFromSection({required String sectionId, required String userId}) async {
    _log.info("Removing user $userId from section $sectionId");
    await _firestore.collection('sections').doc(sectionId).collection('members').doc(userId).delete();
  }

  /// Updates the [SectionRole] of a user in a section.
  Future<void> updateMemberRole({
    required String sectionId,
    required String userId,
    required SectionRole newRole,
  }) async {
    _log.info("Updating role of user $userId in section $sectionId to ${newRole.name}");
    await _firestore.collection('sections').doc(sectionId).collection('members').doc(userId).update({
      'sectionRole': newRole.name,
    });
  }

  // Set user's chosen sections. The authoritative membership record is the
  // members subcollection (`sections/{sectionId}/members/{userId}`); the
  // profile does not store section membership.
  Future<void> setUserSections({required String userId, required List<String> sectionIds}) async {
    final currentMemberships = await getUserMemberships(userId);
    final currentSectionIds = currentMemberships.map((m) => m.sectionId).toSet();

    for (final sectionId in sectionIds) {
      if (!currentSectionIds.contains(sectionId)) {
        await addMemberToSection(sectionId: sectionId, userId: userId);
      }
    }

    for (final currentId in currentSectionIds) {
      if (!sectionIds.contains(currentId)) {
        await removeMemberFromSection(sectionId: currentId, userId: userId);
      }
    }
  }

  // Called on login. Checks to see if the user has a complated profile.
  // if not, creates a stub profile for them.
  //
  // Uses a `merge` write (not a transaction) so concurrent invocations — the
  // router guard and the sign-in action can both run right after login —
  // converge on the same stub instead of racing a get-then-set.
  Future<void> checkProfile(User userInfo) async {
    final up = await getUserProfile(userInfo.uid);
    if (up != null) {
      if (up.photoUrl == null && userInfo.photoURL != null) {
        final updated = up.copyWith(photoUrl: userInfo.photoURL);
        await updateUserProfile(updated);
      }
      return;
    }

    _log.info("Creating stub profile for ${userInfo.email}");

    final user = UserProfile(
      id: userInfo.uid,
      firstName: '',
      lastName: '',
      email: userInfo.email,
      photoUrl: userInfo.photoURL,
      phone: null,
      emergencyContactName: '',
      emergencyContactPhone: '',
      notificationPreferences: NotificationPreferences(),
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      complatedProfile: false,
      waiverSignedDate: null,
    );

    // merge: concurrent stub creations (e.g. guard + sign-in action) converge
    // on the same stub instead of racing a get-then-set.
    await _firestore.collection('users').doc(user.id).set(user.toJson(), SetOptions(merge: true));

    _log.info("Created stub profile for ${userInfo.email}");
  }

  // ── Notifications ──────────────────────────────────────────────────────────

  /// Streams notifications for a given recipient [userId], newest first.
  Stream<List<NotificationModel>> streamNotifications(String userId) {
    _log.fine('streamNotifications for user $userId');
    return _firestore.collection('notifications').where('recipientId', isEqualTo: userId).snapshots().map((snapshot) {
      final list = snapshot.docs.map((doc) => NotificationModel.fromJson({...doc.data(), 'id': doc.id})).toList();
      list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return list;
    });
  }

  /// Gets all notifications for a given recipient [userId], newest first.
  Future<List<NotificationModel>> getNotifications(String userId) async {
    final snapshot = await _firestore.collection('notifications').where('recipientId', isEqualTo: userId).get();
    final list = snapshot.docs.map((doc) => NotificationModel.fromJson({...doc.data(), 'id': doc.id})).toList();
    list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  /// Gets a single notification by [notificationId].
  Future<NotificationModel?> getNotification(String notificationId) async {
    final doc = await _firestore.collection('notifications').doc(notificationId).get();
    if (!doc.exists || doc.data() == null) return null;
    return NotificationModel.fromJson({...doc.data()!, 'id': doc.id});
  }

  /// Marks a notification as read or unread.
  Future<void> markNotificationAsRead(String notificationId, {bool isRead = true}) async {
    _log.fine('Marking notification $notificationId as read=$isRead');
    await _firestore.collection('notifications').doc(notificationId).update({'isRead': isRead});
  }

  /// Deletes a notification by [notificationId].
  Future<void> deleteNotification(String notificationId) async {
    _log.fine('Deleting notification $notificationId');
    await _firestore.collection('notifications').doc(notificationId).delete();
  }

  /// Firestore caps a single [WriteBatch] at 500 operations.
  static const int _maxBatchSize = 500;

  /// Applies [apply] to [docs], committing in batches of at most
  /// [_maxBatchSize]. Any operation built from an unbounded query must use
  /// this helper; a single oversized batch fails the whole commit.
  Future<void> _writeInBatches(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    void Function(WriteBatch batch, QueryDocumentSnapshot<Map<String, dynamic>> doc) apply,
  ) async {
    for (var start = 0; start < docs.length; start += _maxBatchSize) {
      final end = start + _maxBatchSize < docs.length ? start + _maxBatchSize : docs.length;
      final batch = _firestore.batch();
      for (final doc in docs.sublist(start, end)) {
        apply(batch, doc);
      }
      await batch.commit();
    }
  }

  /// Deletes all notifications for a given recipient [userId].
  Future<void> deleteAllNotifications(String userId) async {
    _log.fine('Deleting all notifications for user $userId');
    final snapshot = await _firestore.collection('notifications').where('recipientId', isEqualTo: userId).get();
    await _writeInBatches(snapshot.docs, (batch, doc) => batch.delete(doc.reference));
  }

  /// Marks every unread notification for [userId] as read, in bounded batches.
  Future<void> markAllNotificationsAsRead(String userId) async {
    _log.fine('Marking all notifications as read for user $userId');
    final snapshot = await _firestore.collection('notifications').where('recipientId', isEqualTo: userId).get();
    final unread = snapshot.docs.where((doc) => doc.data()['isRead'] != true).toList();
    await _writeInBatches(unread, (batch, doc) => batch.update(doc.reference, {'isRead': true}));
  }

  /// Creates a new notification document.
  Future<String> createNotification(NotificationModel notification) async {
    _log.fine('Creating notification for ${notification.recipientId}');
    if (notification.id.isNotEmpty) {
      await _firestore.collection('notifications').doc(notification.id).set(notification.toJson());
      return notification.id;
    }
    final docRef = await _firestore.collection('notifications').add(notification.toJson());
    return docRef.id;
  }
}
