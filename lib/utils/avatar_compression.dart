import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Maximum allowed avatar upload size in bytes (1 MB).
const int maxAvatarBytes = 1024 * 1024;

/// Target maximum width/height in pixels when resizing oversized avatars.
const int maxAvatarDimension = 512;

const _supportedContentTypes = {'image/jpeg', 'image/png', 'image/webp'};
const _jpegQualitySteps = [85, 70, 55, 40, 25];

/// Result of compressing or validating an avatar image for upload.
typedef CompressedAvatar = ({Uint8List bytes, String contentType});

/// Ensures [bytes] is in a supported format and at most [maxBytes] bytes.
///
/// If [bytes] is already within [maxBytes] and [contentType] is one of the
/// supported formats (`image/jpeg`, `image/png`, `image/webp`), it is returned
/// unchanged. Otherwise it is decoded, orientation-normalized, resized to fit
/// within [maxDimension]x[maxDimension], and encoded as JPEG at decreasing
/// quality levels until it fits within [maxBytes].
///
/// Runs the CPU-intensive decode/encode work in a background isolate on native
/// platforms. Throws [FormatException] if [bytes] cannot be decoded or cannot
/// be compressed under [maxBytes].
Future<CompressedAvatar> compressAvatarImage(
  Uint8List bytes, {
  String? contentType,
  int maxBytes = maxAvatarBytes,
  int maxDimension = maxAvatarDimension,
}) async {
  if (bytes.length <= maxBytes &&
      contentType != null &&
      _supportedContentTypes.contains(contentType)) {
    return (bytes: bytes, contentType: contentType);
  }

  if (kIsWeb) {
    return _compressSync(bytes, maxBytes: maxBytes, maxDimension: maxDimension);
  }

  return Isolate.run(
    () => _compressSync(bytes, maxBytes: maxBytes, maxDimension: maxDimension),
  );
}

CompressedAvatar _compressSync(
  Uint8List bytes, {
  required int maxBytes,
  required int maxDimension,
}) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const FormatException('Could not decode selected image.');
  }

  var current = img.bakeOrientation(decoded);
  current = _resizeToFit(current, maxDimension);

  for (final quality in _jpegQualitySteps) {
    final encoded = Uint8List.fromList(img.encodeJpg(current, quality: quality));
    if (encoded.length <= maxBytes) {
      return (bytes: encoded, contentType: 'image/jpeg');
    }
  }

  // If even low-quality JPEG at maxDimension exceeds maxBytes, scale down
  // further as a last resort.
  var targetDim = maxDimension ~/ 2;
  while (targetDim >= 128) {
    current = _resizeToFit(current, targetDim);
    final encoded = Uint8List.fromList(img.encodeJpg(current, quality: 60));
    if (encoded.length <= maxBytes) {
      return (bytes: encoded, contentType: 'image/jpeg');
    }
    targetDim ~/= 2;
  }

  throw FormatException(
    'Image could not be compressed below $maxBytes bytes.',
  );
}

img.Image _resizeToFit(img.Image image, int maxDimension) {
  if (image.width <= maxDimension && image.height <= maxDimension) {
    return image;
  }
  if (image.width >= image.height) {
    return img.copyResize(
      image,
      width: maxDimension,
      interpolation: img.Interpolation.average,
    );
  }
  return img.copyResize(
    image,
    height: maxDimension,
    interpolation: img.Interpolation.average,
  );
}
