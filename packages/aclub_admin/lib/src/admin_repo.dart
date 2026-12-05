import 'dart:io';
import 'package:dart_firebase_admin/dart_firebase_admin.dart';
import 'package:dart_firebase_admin/auth.dart';
import 'package:dart_firebase_admin/firestore.dart';
import 'package:shared_models/shared_models.dart';

import 'sample_data.dart';

/// Administrative repository for executing batch operations, data migrations,
/// and management tasks against Cloud Firestore.
///
/// Works against both the Firebase Firestore Emulator (`localhost:8080`) and
/// Google Cloud Platform (GCP).
class AdminRepository {
  late final FirebaseAdminApp adminApp;
  late final Firestore firestore;

  AdminRepository({FirebaseAdminApp? app, String projectId = 'aclub2', bool? useEmulator, String? emulatorHost}) {
    if (app != null) {
      adminApp = app;
    } else {
      final effectiveProjectId =
          Platform.environment['GCLOUD_PROJECT'] ?? Platform.environment['FIREBASE_CONFIG_PROJECT_ID'] ?? projectId;

      adminApp = FirebaseAdminApp.initializeApp(effectiveProjectId, Credential.fromApplicationDefaultCredentials());

      final shouldEmulate =
          useEmulator ??
          (emulatorHost != null && emulatorHost.isNotEmpty) ||
              Platform.environment.containsKey('FIRESTORE_EMULATOR_HOST');

      if (shouldEmulate) {
        adminApp.useEmulator();
        final host = emulatorHost ?? Platform.environment['FIRESTORE_EMULATOR_HOST'];
        if (host != null && host.isNotEmpty) {
          //adminApp.firestoreApiHost = Uri.http(host, '/');
        }
      }
    }
    firestore = Firestore(adminApp);
  }

  // ── Sections ─────────────────────────────────────────────────────────────

  Future<void> createSection(Section section) async {
    await firestore.collection('sections').doc(section.id).set(section.toJson());
  }

  Future<List<Section>> listSections() async {
    final snapshot = await firestore.collection('sections').get();
    return snapshot.docs.map((doc) => Section.fromJson({...doc.data(), 'id': doc.id})).toList();
  }

  // ── Events ───────────────────────────────────────────────────────────────

  Future<void> createEvent(String sectionId, Event event) async {
    await firestore.collection('sections').doc(sectionId).collection('events').doc(event.id).set(event.toJson());
  }

  Future<List<Event>> listEvents(String sectionId) async {
    final snapshot = await firestore.collection('sections').doc(sectionId).collection('events').get();
    return snapshot.docs.map((doc) => Event.fromJson({...doc.data(), 'id': doc.id})).toList();
  }

  // ── Users & Members ──────────────────────────────────────────────────────

  /// Creates a Firebase Auth user from the given [SampleUser], including
  /// email/password credentials. Skips if a user with the same UID already
  /// exists so seeding stays idempotent.
  Future<void> createAuthUser(SampleUser user) async {
    final auth = Auth(adminApp);
    try {
      await auth.getUser(user.uid);
      stdout.writeln('  ℹ️ Auth user ${user.uid} already exists, skipping.');
      return;
    } catch (_) {
      // Not found — create below.
    }
    await auth.createUser(
      CreateRequest(
        uid: user.uid,
        email: user.email,
        password: samplePassword,
        displayName: user.displayName,
        emailVerified: true,
      ),
    );
    if (user.isAdmin) {
      await auth.setCustomUserClaims(user.uid, customUserClaims: {'role': 'admin'});
    }
  }

  Future<void> createUserProfile(UserProfile profile) async {
    await firestore.collection('users').doc(profile.id).set(profile.toJson());
  }

  Future<void> addSectionMember(String sectionId, SectionMember member) async {
    await firestore.collection('sections').doc(sectionId).collection('members').doc(member.id).set(member.toJson());
  }

  // ── Templates ────────────────────────────────────────────────────────────

  Future<List<Template>> listTemplates() async {
    final snapshot = await firestore.collection('templates').get();
    return snapshot.docs.map((doc) => Template.fromJson({...doc.data(), 'id': doc.id})).toList();
  }

  Future<Template?> getTemplate(String id) async {
    final doc = await firestore.collection('templates').doc(id).get();
    final data = doc.data();
    if (data == null) return null;
    return Template.fromJson({...data, 'id': doc.id});
  }

  /// Creates or replaces the template document with [template]'s ID.
  Future<void> saveTemplate(Template template) async {
    await firestore.collection('templates').doc(template.id).set(template.toJson());
  }

  Future<void> createTemplate(Template template) => saveTemplate(template);

  Future<void> deleteTemplate(String id) async {
    await firestore.collection('templates').doc(id).delete();
  }

  // ── Batch Operations & Seeding ───────────────────────────────────────────

  /// Seeds all default sections, sample events, sample users, and the
  /// [templates] loaded from `content/templates`.
  Future<Map<String, int>> seedAll({
    List<Section>? sections,
    List<Event>? events,
    List<SampleUser>? users,
    required List<Template> templates,
  }) async {
    final seedSections = sections ?? defaultSampleSections;
    final seedEvents = events ?? defaultSampleEvents;
    final seedUsers = users ?? defaultSampleUsers;
    final seedTemplates = templates;

    int sectionCount = 0;
    for (final s in seedSections) {
      await createSection(s);
      sectionCount++;
    }

    int eventCount = 0;
    for (final e in seedEvents) {
      await createEvent(e.sectionId, e);
      eventCount++;
    }

    int templateCount = 0;
    for (final t in seedTemplates) {
      await createTemplate(t);
      templateCount++;
    }

    int userCount = 0;
    int memberCount = 0;
    final now = DateTime.now();
    for (final u in seedUsers) {
      await createAuthUser(u);
      await createUserProfile(
        UserProfile(
          id: u.uid,
          firstName: u.firstName,
          lastName: u.lastName,
          email: u.email,
          emergencyContactName: '${u.firstName} ${u.lastName} (Emergency)',
          emergencyContactPhone: '555-0100${u.uid.substring(u.uid.length - 1)}',
          notificationPreferences: const NotificationPreferences(),
          complatedProfile: true,
          waiverSignedDate: now,
          createdAt: now,
          updatedAt: now,
        ),
      );
      for (final entry in u.sections.entries) {
        await addSectionMember(
          entry.key,
          SectionMember(
            id: u.uid,
            sectionId: entry.key,
            sectionRole: entry.value,
            joinedAt: now,
            searchTokens: buildMemberSearchTokens(firstName: u.firstName, lastName: u.lastName, email: u.email),
          ),
        );
        memberCount++;
      }
      userCount++;
    }

    return {
      'sections': sectionCount,
      'events': eventCount,
      'users': userCount,
      'members': memberCount,
      'templates': templateCount,
    };
  }

  /// Clears sections, events, and templates. Primarily intended for emulator environments.
  Future<void> resetAll() async {
    final sectionsSnap = await firestore.collection('sections').get();
    for (final secDoc in sectionsSnap.docs) {
      final eventsSnap = await secDoc.ref.collection('events').get();
      for (final evDoc in eventsSnap.docs) {
        await evDoc.ref.delete();
      }
      final membersSnap = await secDoc.ref.collection('members').get();
      for (final memDoc in membersSnap.docs) {
        await memDoc.ref.delete();
      }
      await secDoc.ref.delete();
    }

    final usersSnap = await firestore.collection('users').get();
    for (final uDoc in usersSnap.docs) {
      await uDoc.ref.delete();
    }

    final templatesSnap = await firestore.collection('templates').get();
    for (final tDoc in templatesSnap.docs) {
      await tDoc.ref.delete();
    }
  }

  /// Returns collection statistics.
  Future<Map<String, dynamic>> getStats() async {
    final sectionsSnap = await firestore.collection('sections').get();
    int totalEvents = 0;
    int totalMembers = 0;
    for (final secDoc in sectionsSnap.docs) {
      final eventsSnap = await secDoc.ref.collection('events').get();
      totalEvents += eventsSnap.docs.length;
      final membersSnap = await secDoc.ref.collection('members').get();
      totalMembers += membersSnap.docs.length;
    }
    final usersSnap = await firestore.collection('users').get();
    return {
      'sections': sectionsSnap.docs.length,
      'events': totalEvents,
      'members': totalMembers,
      'users': usersSnap.docs.length,
    };
  }

  /// Re-syncs `searchTokens` on `sections/{sectionId}/members/{userId}`
  /// documents from `/users/{userId}` profiles.
  ///
  /// When [sectionId] is provided, only that section is processed; otherwise
  /// all sections are processed. When [dryRun] is true, no writes are made.
  Future<Map<String, int>> syncSearchTokens({
    String? sectionId,
    bool dryRun = false,
  }) async {
    final usersSnap = await firestore.collection('users').get();
    final profilesById = <String, ({String? firstName, String? lastName, String? email})>{
      for (final doc in usersSnap.docs)
        doc.id: (
          firstName: doc.data()['firstName'] as String?,
          lastName: doc.data()['lastName'] as String?,
          email: doc.data()['email'] as String?,
        ),
    };

    final sectionIds = <String>[];
    if (sectionId != null && sectionId.isNotEmpty) {
      sectionIds.add(sectionId);
    } else {
      final sectionsSnap = await firestore.collection('sections').get();
      for (final secDoc in sectionsSnap.docs) {
        sectionIds.add(secDoc.id);
      }
    }

    int totalMembers = 0;
    int updated = 0;
    int unchanged = 0;
    int missingProfiles = 0;

    for (final secId in sectionIds) {
      final membersSnap = await firestore
          .collection('sections')
          .doc(secId)
          .collection('members')
          .get();
      for (final memDoc in membersSnap.docs) {
        totalMembers++;
        final profile = profilesById[memDoc.id];
        if (profile == null) {
          missingProfiles++;
          continue;
        }
        final expectedTokens = buildMemberSearchTokens(
          firstName: profile.firstName,
          lastName: profile.lastName,
          email: profile.email,
        );
        final rawExisting = memDoc.data()['searchTokens'];
        final existingTokens = rawExisting is List
            ? rawExisting.whereType<String>().toList()
            : const <String>[];
        if (_listsEqual(existingTokens, expectedTokens)) {
          unchanged++;
          continue;
        }
        if (!dryRun) {
          await memDoc.ref.update({'searchTokens': expectedTokens});
        }
        updated++;
      }
    }

    return {
      'sections': sectionIds.length,
      'members': totalMembers,
      'updated': updated,
      'unchanged': unchanged,
      'missingProfiles': missingProfiles,
    };
  }

  static bool _listsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> close() async {
    await adminApp.close();
  }
}
