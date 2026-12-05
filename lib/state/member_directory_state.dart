import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shared_models/shared_models.dart';

part 'member_directory_state.freezed.dart';

/// Combines a [SectionMember] record with the resolved [UserProfile], if available.
class const MemberDirectoryEntry({required this.member, this.profile}) {
  final SectionMember member;
  final UserProfile? profile;

  String get userId => member.id;
  SectionRole get role => member.sectionRole;
  DateTime get joinedAt => member.joinedAt;

  String get firstName => profile?.firstName ?? '';
  String get lastName => profile?.lastName ?? '';

  String get fullName => '$firstName $lastName'.trim();

  String get displayName {
    if (fullName.isNotEmpty) return fullName;
    final email = profile?.email;
    if (email != null && email.isNotEmpty) return email;
    final idPart = userId.length > 6 ? userId.substring(0, 6) : userId;
    return 'Member ($idPart)';
  }

  String get initials {
    final fn = firstName.trim();
    final ln = lastName.trim();
    if (fn.isNotEmpty && ln.isNotEmpty) {
      return '${fn[0]}${ln[0]}'.toUpperCase();
    }
    if (fn.isNotEmpty) {
      return fn.substring(0, fn.length >= 2 ? 2 : 1).toUpperCase();
    }
    final dn = displayName.trim();
    if (dn.isNotEmpty) {
      return dn.substring(0, dn.length >= 2 ? 2 : 1).toUpperCase();
    }
    return '?';
  }

  String? get email => profile?.email;
  String? get photoUrl => profile?.photoUrl;
  String? get phone => profile?.phone;
  List<String> get certifications => profile?.certifications ?? const [];

  String get roleDisplayName => switch (role) {
    SectionRole.sectionManager => 'Section Manager',
    SectionRole.tripLeader => 'Trip Leader',
    SectionRole.member => 'Member',
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MemberDirectoryEntry &&
          runtimeType == other.runtimeType &&
          member == other.member &&
          profile == other.profile;

  @override
  int get hashCode => member.hashCode ^ profile.hashCode;
}

@freezed
abstract class const MemberDirectoryState._() with _$MemberDirectoryState {
  const factory MemberDirectoryState({
    required String sectionId,
    @Default(<MemberDirectoryEntry>[]) List<MemberDirectoryEntry> entries,
    @Default(true) bool isLoading,
    Object? error,
    @Default('') String searchQuery,
    SectionRole? selectedRole,

    /// True while the loaded window may not cover the whole section and a
    /// further page of members can be fetched with
    /// [MemberDirectoryCubit.loadMore].
    @Default(false) bool hasMoreMembers,

    /// True while a "load more" page fetch is in flight.
    @Default(false) bool isLoadingMore,

    /// Section-wide member count fetched with an inexpensive aggregate count
    /// query (1 read per 1000 docs). `null` while loading or on failure — the
    /// UI then falls back to counts over the loaded window.
    @Default(null) int? allTotal,

    /// Results returned by the directory-wide Firestore search for [searchQuery].
    @Default(<MemberDirectoryEntry>[]) List<MemberDirectoryEntry> searchResults,

    /// True while a directory-wide Firestore search is debouncing or in flight.
    @Default(false) bool isSearching,
  }) = _MemberDirectoryState;

  /// Count preferred for display: aggregate total when available, otherwise
  /// the count over the loaded window.
  int get displayAllCount => allTotal ?? totalCount;

  int get totalCount => entries.length;
  int get managerCount => entries.where((e) => e.role == SectionRole.sectionManager).length;
  int get tripLeaderCount => entries.where((e) => e.role == SectionRole.tripLeader).length;
  int get memberCount => entries.where((e) => e.role == SectionRole.member).length;

  List<MemberDirectoryEntry> get filteredEntries {
    final query = searchQuery.trim().toLowerCase();
    final terms = query.isEmpty ? const <String>[] : query.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();

    final source = <String, MemberDirectoryEntry>{for (final e in entries) e.userId: e};
    if (terms.isNotEmpty) {
      for (final e in searchResults) {
        source.putIfAbsent(e.userId, () => e);
      }
    }

    final filtered = source.values.where((entry) {
      if (selectedRole != null && entry.role != selectedRole) {
        return false;
      }
      if (terms.isEmpty) {
        return true;
      }
      return terms.every((term) => _matchesTerm(entry, term));
    }).toList();

    // Sort by role hierarchy (Managers -> Leaders -> Members) and then alphabetically by displayName
    filtered.sort((a, b) {
      final roleOrderA = _roleOrder(a.role);
      final roleOrderB = _roleOrder(b.role);
      if (roleOrderA != roleOrderB) {
        return roleOrderA.compareTo(roleOrderB);
      }
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });

    return filtered;
  }

  static bool _matchesTerm(MemberDirectoryEntry entry, String term) {
    if (entry.displayName.toLowerCase().contains(term)) return true;
    if (entry.email?.toLowerCase().contains(term) ?? false) return true;
    if (entry.phone?.toLowerCase().contains(term) ?? false) return true;
    if (entry.roleDisplayName.toLowerCase().contains(term)) return true;
    if (entry.certifications.any((c) => c.toLowerCase().contains(term))) return true;
    return false;
  }

  static int _roleOrder(SectionRole role) => switch (role) {
    SectionRole.sectionManager => 0,
    SectionRole.tripLeader => 1,
    SectionRole.member => 2,
  };
}
