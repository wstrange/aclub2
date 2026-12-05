import 'package:aclub2/repo.dart';
import 'package:aclub2/state/member_directory_cubit.dart';
import 'package:aclub2/state/member_directory_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';

void main() {
  group('MemberDirectoryEntry', () {
    final now = DateTime(2026, 9, 1);

    test('resolves full name and initials when profile has first and last name', () {
      final member = SectionMember(
        id: 'user-1',
        sectionId: 'calgary',
        sectionRole: SectionRole.sectionManager,
        joinedAt: now,
      );
      final profile = UserProfile(
        id: 'user-1',
        firstName: 'Alice',
        lastName: 'Smith',
        email: 'alice@example.com',
        phone: '403-555-0100',
        emergencyContactName: 'Bob',
        emergencyContactPhone: '403-555-0101',
        notificationPreferences: NotificationPreferences(),
        createdAt: now,
        updatedAt: now,
      );

      final entry = MemberDirectoryEntry(member: member, profile: profile);

      expect(entry.displayName, equals('Alice Smith'));
      expect(entry.initials, equals('AS'));
      expect(entry.roleDisplayName, equals('Section Manager'));
      expect(entry.email, equals('alice@example.com'));
      expect(entry.phone, equals('403-555-0100'));
    });

    test('falls back to email or user id when names are missing', () {
      final member = SectionMember(
        id: 'u-123456789',
        sectionId: 'calgary',
        sectionRole: SectionRole.member,
        joinedAt: now,
      );
      final profileWithEmailOnly = UserProfile(
        id: 'u-123456789',
        firstName: '',
        lastName: '',
        email: 'climber@mountain.org',
        emergencyContactName: 'E',
        emergencyContactPhone: 'P',
        notificationPreferences: NotificationPreferences(),
        createdAt: now,
        updatedAt: now,
      );

      final entryWithEmail = MemberDirectoryEntry(member: member, profile: profileWithEmailOnly);
      expect(entryWithEmail.displayName, equals('climber@mountain.org'));
      expect(entryWithEmail.initials, equals('CL'));

      final entryWithoutProfile = MemberDirectoryEntry(member: member);
      expect(entryWithoutProfile.displayName, equals('Member (u-1234)'));
      expect(entryWithoutProfile.initials, equals('ME'));
    });
  });

  group('MemberDirectoryState filtering and sorting', () {
    final now = DateTime(2026, 9, 1);

    final manager = MemberDirectoryEntry(
      member: SectionMember(id: 'm1', sectionId: 'sec-1', sectionRole: SectionRole.sectionManager, joinedAt: now),
      profile: UserProfile(
        id: 'm1',
        firstName: 'Zachary',
        lastName: 'Manager',
        email: 'zach@club.org',
        certifications: ['AST 2', 'First Aid'],
        emergencyContactName: 'E',
        emergencyContactPhone: 'P',
        notificationPreferences: NotificationPreferences(),
        createdAt: now,
        updatedAt: now,
      ),
    );

    final leaderA = MemberDirectoryEntry(
      member: SectionMember(id: 'l1', sectionId: 'sec-1', sectionRole: SectionRole.tripLeader, joinedAt: now),
      profile: UserProfile(
        id: 'l1',
        firstName: 'Bob',
        lastName: 'Leader',
        email: 'bob@club.org',
        certifications: ['First Aid'],
        emergencyContactName: 'E',
        emergencyContactPhone: 'P',
        notificationPreferences: NotificationPreferences(),
        createdAt: now,
        updatedAt: now,
      ),
    );

    final leaderB = MemberDirectoryEntry(
      member: SectionMember(id: 'l2', sectionId: 'sec-1', sectionRole: SectionRole.tripLeader, joinedAt: now),
      profile: UserProfile(
        id: 'l2',
        firstName: 'Alice',
        lastName: 'Leader',
        email: 'alice@club.org',
        certifications: ['AST 1'],
        emergencyContactName: 'E',
        emergencyContactPhone: 'P',
        notificationPreferences: NotificationPreferences(),
        createdAt: now,
        updatedAt: now,
      ),
    );

    final regularMember = MemberDirectoryEntry(
      member: SectionMember(id: 'mem1', sectionId: 'sec-1', sectionRole: SectionRole.member, joinedAt: now),
      profile: UserProfile(
        id: 'mem1',
        firstName: 'Charlie',
        lastName: 'Climber',
        email: 'charlie@gmail.com',
        emergencyContactName: 'E',
        emergencyContactPhone: 'P',
        notificationPreferences: NotificationPreferences(),
        createdAt: now,
        updatedAt: now,
      ),
    );

    final allEntries = [regularMember, leaderA, manager, leaderB];

    test('counts members by role correctly', () {
      final state = MemberDirectoryState(sectionId: 'sec-1', entries: allEntries, isLoading: false);

      expect(state.totalCount, equals(4));
      expect(state.managerCount, equals(1));
      expect(state.tripLeaderCount, equals(2));
      expect(state.memberCount, equals(1));
    });

    test('display count prefers aggregate total and falls back to window count', () {
      final windowOnly = MemberDirectoryState(sectionId: 'sec-1', entries: allEntries, isLoading: false);
      expect(windowOnly.displayAllCount, equals(4));

      final withTotal = MemberDirectoryState(sectionId: 'sec-1', entries: allEntries, isLoading: false, allTotal: 120);
      expect(withTotal.displayAllCount, equals(120));
    });

    test('sorts by role hierarchy (Managers -> Leaders -> Members) and then alphabetically', () {
      final state = MemberDirectoryState(sectionId: 'sec-1', entries: allEntries, isLoading: false);

      final sorted = state.filteredEntries;
      expect(sorted.length, equals(4));
      // Manager first (even though name is Zachary)
      expect(sorted[0].displayName, equals('Zachary Manager'));
      // Trip Leaders next, sorted alphabetically: Alice Leader then Bob Leader
      expect(sorted[1].displayName, equals('Alice Leader'));
      expect(sorted[2].displayName, equals('Bob Leader'));
      // Regular member last
      expect(sorted[3].displayName, equals('Charlie Climber'));
    });

    test('filters entries by role', () {
      final state = MemberDirectoryState(
        sectionId: 'sec-1',
        entries: allEntries,
        isLoading: false,
        selectedRole: SectionRole.tripLeader,
      );

      final filtered = state.filteredEntries;
      expect(filtered.length, equals(2));
      expect(filtered.map((e) => e.displayName), containsAll(['Alice Leader', 'Bob Leader']));
    });

    test('filters entries by search query on name', () {
      final state = MemberDirectoryState(
        sectionId: 'sec-1',
        entries: allEntries,
        isLoading: false,
        searchQuery: 'charlie',
      );

      final filtered = state.filteredEntries;
      expect(filtered.length, equals(1));
      expect(filtered.first.displayName, equals('Charlie Climber'));
    });

    test('filters entries by search query on email', () {
      final state = MemberDirectoryState(
        sectionId: 'sec-1',
        entries: allEntries,
        isLoading: false,
        searchQuery: 'gmail.com',
      );

      final filtered = state.filteredEntries;
      expect(filtered.length, equals(1));
      expect(filtered.first.displayName, equals('Charlie Climber'));
    });

    test('filters entries by search query on certification', () {
      final state = MemberDirectoryState(
        sectionId: 'sec-1',
        entries: allEntries,
        isLoading: false,
        searchQuery: 'AST 2',
      );

      final filtered = state.filteredEntries;
      expect(filtered.length, equals(1));
      expect(filtered.first.displayName, equals('Zachary Manager'));
    });
  });

  group('MemberDirectoryCubit', () {
    test('updates search query and role filter synchronously', () async {
      final cubit = MemberDirectoryCubit(sectionId: 'test-section', autoSubscribe: false);
      addTearDown(cubit.close);

      expect(cubit.value.searchQuery, isEmpty);
      expect(cubit.value.selectedRole, isNull);

      cubit.setSearchQuery('alpine');
      expect(cubit.value.searchQuery, equals('alpine'));

      cubit.setRoleFilter(SectionRole.sectionManager);
      expect(cubit.value.selectedRole, equals(SectionRole.sectionManager));

      cubit.setRoleFilter(null);
      expect(cubit.value.selectedRole, isNull);
    });

    test('updateMemberRole calls repository and updates entries optimistically', () async {
      final fakeRepo = _FakeAlpineRepository();
      final cubit = MemberDirectoryCubit(sectionId: 'calgary', repository: fakeRepo, autoSubscribe: false);
      addTearDown(cubit.close);

      final initialEntry = MemberDirectoryEntry(
        member: SectionMember(
          id: 'u-1',
          sectionId: 'calgary',
          sectionRole: SectionRole.member,
          joinedAt: DateTime(2026, 1, 1),
        ),
      );
      cubit.emit(cubit.value.copyWith(entries: [initialEntry]));

      await cubit.updateMemberRole('u-1', SectionRole.tripLeader);

      expect(fakeRepo.updatedSectionId, equals('calgary'));
      expect(fakeRepo.updatedUserId, equals('u-1'));
      expect(fakeRepo.updatedRole, equals(SectionRole.tripLeader));
      expect(cubit.value.entries.first.role, equals(SectionRole.tripLeader));
    });

    test('setSearchQuery runs directory-wide search for unloaded members', () async {
      final now = DateTime(2026, 9, 1);
      final unloadedMember = SectionMember(
        id: 'u-remote',
        sectionId: 'calgary',
        sectionRole: SectionRole.member,
        joinedAt: now,
        searchTokens: buildMemberSearchTokens(firstName: 'Diana', lastName: 'Climber', email: 'diana@peak.org'),
      );
      final unloadedProfile = UserProfile(
        id: 'u-remote',
        firstName: 'Diana',
        lastName: 'Climber',
        email: 'diana@peak.org',
        emergencyContactName: 'E',
        emergencyContactPhone: 'P',
        notificationPreferences: NotificationPreferences(),
        createdAt: now,
        updatedAt: now,
      );

      final fakeRepo = _FakeAlpineRepository(
        searchMembersResult: [unloadedMember],
        profilesResult: {'u-remote': unloadedProfile},
      );
      final cubit = MemberDirectoryCubit(
        sectionId: 'calgary',
        repository: fakeRepo,
        autoSubscribe: false,
        searchDebounceDuration: Duration.zero,
      );
      addTearDown(cubit.close);

      // Entries list is empty (simulating unloaded window).
      expect(cubit.value.entries, isEmpty);

      cubit.setSearchQuery('diana');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(fakeRepo.lastSearchedSectionId, equals('calgary'));
      expect(fakeRepo.lastSearchQuery, equals('diana'));
      expect(cubit.value.isSearching, isFalse);
      expect(cubit.value.filteredEntries.length, equals(1));
      expect(cubit.value.filteredEntries.first.displayName, equals('Diana Climber'));

      // Clearing search clears remote search results.
      cubit.setSearchQuery('');
      expect(cubit.value.searchResults, isEmpty);
      expect(cubit.value.filteredEntries, isEmpty);
    });
  });

  group('buildMemberSearchTokens & pickMemberSearchQueryToken', () {
    test('indexes first name, last name, full name, and email prefixes', () {
      final tokens = buildMemberSearchTokens(firstName: 'Alice', lastName: 'Smith', email: 'alice@club.org');

      expect(tokens, containsAll(['a', 'al', 'ali', 'alic', 'alice']));
      expect(tokens, containsAll(['s', 'sm', 'smi', 'smit', 'smith']));
      expect(tokens, containsAll(['alice s', 'alice sm', 'alice smith']));
      expect(tokens, containsAll(['alice@', 'alice@club', 'alice@club.org', 'club.org', 'org']));
    });

    test('pickMemberSearchQueryToken selects longest term for multi-word queries', () {
      expect(pickMemberSearchQueryToken('  '), isNull);
      expect(pickMemberSearchQueryToken('Alice'), equals('alice'));
      expect(pickMemberSearchQueryToken('al smith'), equals('smith'));
      expect(pickMemberSearchQueryToken('alice@club.org'), equals('alice@club.org'));
    });
  });
}

class _FakeAlpineRepository({
  this.searchMembersResult = const [],
  this.profilesResult = const {},
}) extends AlpineRepository {
  final List<SectionMember> searchMembersResult;
  final Map<String, UserProfile> profilesResult;

  String? updatedSectionId;
  String? updatedUserId;
  SectionRole? updatedRole;
  String? lastSearchedSectionId;
  String? lastSearchQuery;

  @override
  Future<List<SectionMember>> searchSectionMembers(String sectionId, String query, {int limit = 40}) async {
    lastSearchedSectionId = sectionId;
    lastSearchQuery = query;
    return searchMembersResult;
  }

  @override
  Future<Map<String, UserProfile>> getUserProfiles(List<String> uids) async {
    return {for (final uid in uids) if (profilesResult.containsKey(uid)) uid: profilesResult[uid]!};
  }

  @override
  Future<void> updateMemberRole({
    required String sectionId,
    required String userId,
    required SectionRole newRole,
  }) async {
    updatedSectionId = sectionId;
    updatedUserId = userId;
    updatedRole = newRole;
  }
}
