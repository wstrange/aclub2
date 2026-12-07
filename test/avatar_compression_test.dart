import 'dart:math' as math;
import 'dart:typed_data';

import 'package:aclub2/utils/avatar_compression.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// Generates a noisy image so PNG/JPEG encoding produces realistic byte sizes.
img.Image _makeNoisyImage(int width, int height) {
  final image = img.Image(width: width, height: height);
  final rng = math.Random(42);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgba(
        x,
        y,
        rng.nextInt(256),
        rng.nextInt(256),
        rng.nextInt(256),
        255,
      );
    }
  }
  return image;
}

void main() {
  group('compressAvatarImage', () {
    test('returns small supported image unchanged', () async {
      final small = img.Image(width: 64, height: 64);
      img.fill(small, color: img.ColorRgb8(20, 100, 200));
      final pngBytes = Uint8List.fromList(img.encodePng(small));

      final result = await compressAvatarImage(
        pngBytes,
        contentType: 'image/png',
      );

      expect(result.bytes, same(pngBytes));
      expect(result.contentType, 'image/png');
    });

    test('compresses oversized PNG down to JPEG under maxBytes', () async {
      final large = _makeNoisyImage(900, 900);
      final pngBytes = Uint8List.fromList(img.encodePng(large));
      expect(pngBytes.length, greaterThan(maxAvatarBytes));

      final result = await compressAvatarImage(
        pngBytes,
        contentType: 'image/png',
      );

      expect(result.contentType, 'image/jpeg');
      expect(result.bytes.length, lessThanOrEqualTo(maxAvatarBytes));

      final decoded = img.decodeImage(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, lessThanOrEqualTo(maxAvatarDimension));
      expect(decoded.height, lessThanOrEqualTo(maxAvatarDimension));
    });

    test('normalizes unsupported contentType even when under maxBytes', () async {
      final small = img.Image(width: 100, height: 100);
      img.fill(small, color: img.ColorRgb8(255, 0, 0));
      final bmpBytes = Uint8List.fromList(img.encodeBmp(small));

      final result = await compressAvatarImage(
        bmpBytes,
        contentType: null,
      );

      expect(result.contentType, 'image/jpeg');
      expect(result.bytes.length, lessThanOrEqualTo(maxAvatarBytes));
    });

    test('steps down quality or dimension to fit strict maxBytes', () async {
      final noisy = _makeNoisyImage(512, 512);
      final jpgBytes = Uint8List.fromList(img.encodeJpg(noisy, quality: 95));
      const strictLimit = 25 * 1024;
      expect(jpgBytes.length, greaterThan(strictLimit));

      final result = await compressAvatarImage(
        jpgBytes,
        contentType: 'image/jpeg',
        maxBytes: strictLimit,
      );

      expect(result.contentType, 'image/jpeg');
      expect(result.bytes.length, lessThanOrEqualTo(strictLimit));
    });

    test('throws FormatException on invalid bytes', () async {
      final invalid = Uint8List.fromList([1, 2, 3, 4, 5]);

      await expectLater(
        compressAvatarImage(invalid, contentType: null),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
