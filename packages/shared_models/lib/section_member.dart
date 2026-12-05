import 'package:freezed_annotation/freezed_annotation.dart';

import 'enums.dart';
import 'firestore_converter.dart';

part 'section_member.freezed.dart';
part 'section_member.g.dart';

/// Firestore path: `/sections/{sectionId}/members/{userId}`
///
/// Join record linking a user to a section. Supports syncing membership from
/// an external system via [externalSystemId].
@freezed
abstract class SectionMember with _$SectionMember {
  const factory SectionMember({
    /// Firestore document ID — matches the Firebase Auth UID.
    required String id,

    /// The section this record belongs to.
    required String sectionId,

    required SectionRole sectionRole,

    /// Optional ID from an external membership management system.
    String? externalSystemId,

    /// When the user joined this section.
    @TimestampConverter() required DateTime joinedAt,

    /// Normalized lowercase prefix tokens for directory search by name/email.
    @Default([]) List<String> searchTokens,
  }) = _SectionMember;

  factory SectionMember.fromJson(Map<String, dynamic> json) => _$SectionMemberFromJson(json);
}

/// Maximum number of search tokens stored on a [SectionMember] document.
/// Matches the Firestore security rule cap (`searchTokens.size() <= 200`).
const int maxMemberSearchTokens = 200;

/// Builds normalized lowercase prefix tokens for directory search on
/// `/sections/{sectionId}/members/{userId}`.
///
/// Indexes prefixes of [firstName], [lastName], full name (`"$firstName $lastName"`),
/// and [email] (full email, local part, and domain segments) so a single
/// Firestore `array-contains` query finds any matching member by name or email
/// without composite indexes.
List<String> buildMemberSearchTokens({String? firstName, String? lastName, String? email}) {
  final tokens = <String>{};

  void addPrefixes(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized.isEmpty) return;
    final maxLen = normalized.length > 32 ? 32 : normalized.length;
    for (var i = 1; i <= maxLen; i++) {
      if (tokens.length >= maxMemberSearchTokens) return;
      final prefix = normalized.substring(0, i);
      if (prefix.trim().isNotEmpty) {
        tokens.add(prefix);
      }
    }
  }

  final fn = (firstName ?? '').trim().toLowerCase();
  final ln = (lastName ?? '').trim().toLowerCase();
  final em = (email ?? '').trim().toLowerCase();

  for (final part in fn.split(RegExp(r'\s+'))) {
    addPrefixes(part);
  }
  for (final part in ln.split(RegExp(r'\s+'))) {
    addPrefixes(part);
  }
  final fullName = '$fn $ln'.trim();
  if (fullName.contains(' ')) {
    addPrefixes(fullName);
  }

  if (em.isNotEmpty) {
    addPrefixes(em);
    final atIdx = em.indexOf('@');
    if (atIdx > 0) {
      addPrefixes(em.substring(0, atIdx));
      final domain = em.substring(atIdx + 1);
      addPrefixes(domain);
      for (final seg in domain.split('.')) {
        addPrefixes(seg);
      }
    }
  }

  return tokens.toList(growable: false);
}

/// Picks the most selective single token from a user's search [query] for a
/// Firestore `array-contains` query on `searchTokens`.
///
/// Multi-word queries pick the longest whitespace-separated term so Firestore
/// returns a small candidate set that the client then filters against all terms.
String? pickMemberSearchQueryToken(String query) {
  final normalized = query.trim().toLowerCase();
  if (normalized.isEmpty) return null;
  final parts = normalized.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return null;
  parts.sort((a, b) => b.length.compareTo(a.length));
  final longest = parts.first;
  return longest.length > 32 ? longest.substring(0, 32) : longest;
}
