import 'package:aclub2/repo.dart';
import 'package:aclub2/widgets/add_participant_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_models/shared_models.dart';

void main() {
  testWidgets('AddParticipantSheet finds unloaded members via directory search', (tester) async {
    final now = DateTime(2026, 9, 1);
    final loadedMember = SectionMember(
      id: 'u-1',
      sectionId: 'calgary',
      sectionRole: SectionRole.member,
      joinedAt: now,
    );
    final unloadedMember = SectionMember(
      id: 'u-remote',
      sectionId: 'calgary',
      sectionRole: SectionRole.member,
      joinedAt: now,
    );
    final profiles = {
      'u-1': UserProfile(
        id: 'u-1',
        firstName: 'Alice',
        lastName: 'Loaded',
        email: 'alice@peak.org',
        emergencyContactName: 'E',
        emergencyContactPhone: 'P',
        notificationPreferences: NotificationPreferences(),
        createdAt: now,
        updatedAt: now,
      ),
      'u-remote': UserProfile(
        id: 'u-remote',
        firstName: 'Diana',
        lastName: 'Remote',
        email: 'diana@peak.org',
        emergencyContactName: 'E',
        emergencyContactPhone: 'P',
        notificationPreferences: NotificationPreferences(),
        createdAt: now,
        updatedAt: now,
      ),
    };

    final fakeRepo = _FakeAddParticipantRepo(
      firstPage: MembersPage(members: [loadedMember]),
      searchResults: [unloadedMember],
      profiles: profiles,
    );
    final isSaving = ValueNotifier<bool>(false);
    String? pickedId;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AddParticipantSheet(
            sectionId: 'calgary',
            excludedIds: const {},
            isSaving: isSaving,
            repo: fakeRepo,
            onPickMember: (id) => pickedId = id,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Alice Loaded'), findsOneWidget);
    expect(find.text('Diana Remote'), findsNothing);

    await tester.enterText(find.byType(TextField), 'diana');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(fakeRepo.lastSearchQuery, equals('diana'));
    expect(find.text('Diana Remote'), findsOneWidget);

    await tester.tap(find.text('Diana Remote'));
    expect(pickedId, equals('u-remote'));
  });
}

class _FakeAddParticipantRepo({required this.firstPage, required this.searchResults, required this.profiles})
    extends AlpineRepository {
  final MembersPage firstPage;
  final List<SectionMember> searchResults;
  final Map<String, UserProfile> profiles;
  String? lastSearchQuery;

  @override
  Future<MembersPage> getSectionMembersPage(String sectionId, {int limit = 40, Object? startAfter}) async {
    return firstPage;
  }

  @override
  Future<List<SectionMember>> searchSectionMembers(String sectionId, String query, {int limit = 40}) async {
    lastSearchQuery = query;
    return searchResults;
  }

  @override
  Future<Map<String, UserProfile>> getUserProfiles(List<String> uids) async {
    return {for (final uid in uids) if (profiles.containsKey(uid)) uid: profiles[uid]!};
  }
}
