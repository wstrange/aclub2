import 'package:cached_network_image/cached_network_image.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../services/avatar_storage.dart';
import '../utils/avatar_cache.dart';

/// Bounded in-memory cache of Firestore avatar bytes keyed by full URI
/// (including `?v=<timestamp>`), avoiding redundant reads on list rebuilds.
final Map<String, Uint8List> _firestoreAvatarCache = {};
const int _maxCachedFirestoreAvatars = 100;

/// Loads avatar bytes for a `firestore://avatars/<uid>?v=...` URI.
Future<Uint8List?> loadFirestoreAvatarBytes(
  String uri, {
  FirebaseFirestore? firestore,
}) async {
  final cached = _firestoreAvatarCache[uri];
  if (cached != null) return cached;

  final uid = FirestoreAvatarStrategy.parseUid(uri);
  if (uid == null) return null;

  final doc = await (firestore ?? FirebaseFirestore.instance)
      .collection(FirestoreAvatarStrategy.collectionName)
      .doc(uid)
      .get();
  final data = doc.data();
  final blob = data?['data'];
  if (blob is! Blob) return null;

  final bytes = blob.bytes;
  if (_firestoreAvatarCache.length >= _maxCachedFirestoreAvatars) {
    _firestoreAvatarCache.remove(_firestoreAvatarCache.keys.first);
  }
  _firestoreAvatarCache[uri] = bytes;
  return bytes;
}

/// A circular user avatar that displays a profile image if [photoUrl]
/// is available (supporting both HTTP(S) URLs and `firestore://avatars/...`
/// URIs), falling back to [initials] rendered on a colored background if the
/// photo is missing, loading, or fails to load.
class const UserAvatar({
  super.key,
  this.photoUrl,
  required this.initials,
  this.radius = 20,
  this.backgroundColor,
  this.foregroundColor,
  this.textStyle,
  this.firestoreLoader,
}) extends StatelessWidget {
  final String? photoUrl;
  final String initials;
  final double radius;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final TextStyle? textStyle;
  final Future<Uint8List?> Function(String uri)? firestoreLoader;

  @override
  Widget build(BuildContext context) {
    final url = photoUrl?.trim();
    if (url != null && url.isNotEmpty) {
      if (FirestoreAvatarStrategy.parseUid(url) != null) {
        return _FirestoreAvatarImage(
          uri: url,
          size: radius * 2,
          fallback: _fallback(context),
          loader: firestoreLoader ?? loadFirestoreAvatarBytes,
        );
      }

      return ClipOval(
        child: CachedNetworkImage(
          // Disk-backed, throttled cache: see utils/avatar_cache.dart for the
          // rate-limit rationale (Google avatar CDN → HTTP 429 on bursts).
          cacheManager: avatarCacheManager,
          imageUrl: url,
          width: radius * 2,
          height: radius * 2,
          fit: BoxFit.cover,
          // Show the initials fallback while loading, matching the old
          // loadingBuilder behaviour.
          placeholder: (context, _) => _fallback(context),
          errorWidget: (context, url, error) {
            if (kDebugMode) {
              debugPrint('UserAvatar: image load failed (url=$url): $error');
            }
            return _fallback(context);
          },
        ),
      );
    }
    return _fallback(context);
  }

  Widget _fallback(BuildContext context) {
    final theme = Theme.of(context);
    final bg = backgroundColor ?? theme.colorScheme.primaryContainer;
    final fg = foregroundColor ?? theme.colorScheme.onPrimaryContainer;
    final style = textStyle ?? TextStyle(color: fg, fontWeight: FontWeight.bold, fontSize: radius * 0.75);

    return CircleAvatar(
      radius: radius,
      backgroundColor: bg,
      child: Text(initials, style: style),
    );
  }
}

class const _FirestoreAvatarImage({
  required this.uri,
  required this.size,
  required this.fallback,
  required this.loader,
}) extends StatefulWidget {
  final String uri;
  final double size;
  final Widget fallback;
  final Future<Uint8List?> Function(String uri) loader;

  @override
  State<_FirestoreAvatarImage> createState() => _FirestoreAvatarImageState();
}

class _FirestoreAvatarImageState() extends State<_FirestoreAvatarImage> {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.loader(widget.uri);
  }

  @override
  void didUpdateWidget(covariant _FirestoreAvatarImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri || oldWidget.loader != widget.loader) {
      _future = widget.loader(widget.uri);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          if (snapshot.hasError && kDebugMode) {
            debugPrint('UserAvatar: Firestore image load failed (uri=${widget.uri}): ${snapshot.error}');
          }
          return widget.fallback;
        }
        return ClipOval(
          child: Image.memory(
            bytes,
            width: widget.size,
            height: widget.size,
            fit: BoxFit.cover,
            errorBuilder: (context, error, _) {
              if (kDebugMode) {
                debugPrint('UserAvatar: memory image decode failed (uri=${widget.uri}): $error');
              }
              return widget.fallback;
            },
          ),
        );
      },
    );
  }
}
