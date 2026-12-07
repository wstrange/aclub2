import 'dart:typed_data';

import 'package:aclub2/widgets/user_avatar.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

void main() {
  group('UserAvatar Widget', () {
    testWidgets('renders initials when photoUrl is null', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: UserAvatar(photoUrl: null, initials: 'JD', radius: 20)),
        ),
      );

      expect(find.text('JD'), findsOneWidget);
      expect(find.byType(CircleAvatar), findsOneWidget);
    });

    testWidgets('renders initials when photoUrl is empty', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: UserAvatar(photoUrl: '   ', initials: 'AB'),
          ),
        ),
      );

      expect(find.text('AB'), findsOneWidget);
      expect(find.byType(CircleAvatar), findsOneWidget);
    });

    testWidgets('applies custom background and text color on fallback', (tester) async {
      const bgColor = Colors.purple;
      const fgColor = Colors.white;

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: UserAvatar(photoUrl: null, initials: 'TL', backgroundColor: bgColor, foregroundColor: fgColor),
          ),
        ),
      );

      final circleAvatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
      expect(circleAvatar.backgroundColor, bgColor);
      expect(find.text('TL'), findsOneWidget);
    });

    testWidgets('renders cached network image when photoUrl is valid', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: UserAvatar(photoUrl: 'https://example.com/avatar.jpg', initials: 'OK'),
          ),
        ),
      );

      expect(find.byType(ClipOval), findsOneWidget);
      expect(find.byType(CachedNetworkImage), findsOneWidget);
    });

    testWidgets('renders memory image when photoUrl is a firestore:// URI', (tester) async {
      final sample = img.Image(width: 8, height: 8);
      img.fill(sample, color: img.ColorRgb8(0, 128, 255));
      final pngBytes = Uint8List.fromList(img.encodePng(sample));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UserAvatar(
              photoUrl: 'firestore://avatars/user-1?v=123',
              initials: 'FS',
              firestoreLoader: (_) async => pngBytes,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ClipOval), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(CachedNetworkImage), findsNothing);
    });
  });
}
