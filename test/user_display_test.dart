import 'package:aclub2/widgets/user_display.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_models/shared_models.dart';

UserProfile _profile({String firstName = 'Chloe', String lastName = 'Nguyen', String? email = 'chloe203.nguyen@example.com'}) =>
    UserProfile(
      id: 'u1',
      firstName: firstName,
      lastName: lastName,
      email: email,
      emergencyContactName: 'Emergency Contact',
      emergencyContactPhone: '555-0100',
      notificationPreferences: const NotificationPreferences(),
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
    );

void main() {
  group('display helpers', () {
    test('resolveUserDisplay includes the email in parentheses', () {
      expect(
        resolveUserDisplay('u1', _profile()),
        'Chloe Nguyen (chloe203.nguyen@example.com)',
      );
    });

    test('resolveUserDisplayName omits the email', () {
      expect(resolveUserDisplayName('u1', _profile()), 'Chloe Nguyen');
    });

    test('falls back to the email when there is no name', () {
      final profile = _profile(firstName: '', lastName: '');

      expect(resolveUserDisplayName('u1', profile), 'chloe203.nguyen@example.com');
      expect(resolveUserDisplay('u1', profile), 'chloe203.nguyen@example.com');
    });
  });

  group('UserChip', () {
    testWidgets('includes the email by default', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UserChip(userId: 'u1', profile: _profile(), profileResolved: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Chloe Nguyen (chloe203.nguyen@example.com)'), findsOneWidget);
    });

    testWidgets('showEmail: false renders only the name', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UserChip(userId: 'u1', profile: _profile(), profileResolved: true, showEmail: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Chloe Nguyen'), findsOneWidget);
      expect(find.textContaining('@example.com'), findsNothing);
    });
  });
}
