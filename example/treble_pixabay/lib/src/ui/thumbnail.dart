import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:treble/treble.dart';

import '../pixabay/photos.dart';
import '../pixabay/pixabay_client.dart';

/// An image of one post that Treble downloads.
///
/// The tile owns a [CancelToken]. When the tile leaves the tree, for example
/// because the grid scrolls it far off the screen or a new search replaces
/// the posts, [State.dispose] cancels the token. Then the download stops,
/// and a request that waits for a pooled connection never starts.
class PhotoThumbnail extends StatefulWidget {
  const PhotoThumbnail({super.key, required this.client, required this.item, this.size = ThumbnailSize.medium});

  /// The client that downloads the image.
  final PixabayClient client;

  /// The image to show.
  final Photo item;

  /// The size of the image to download.
  final ThumbnailSize size;

  @override
  State<PhotoThumbnail> createState() => _PhotoThumbnailState();
}

class _PhotoThumbnailState extends State<PhotoThumbnail> {
  CancelToken _token = CancelToken();
  Uint8List? _bytes;
  HttpFailure? _failure;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PhotoThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id || oldWidget.size != widget.size) {
      _token.cancel();
      _token = CancelToken();
      _bytes = null;
      _failure = null;
      _load();
    }
  }

  @override
  void dispose() {
    _token.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final token = _token;
    final result = await widget.client.thumbnail(widget.item, size: widget.size, cancelToken: token);
    if (!mounted || !identical(token, _token)) return;
    setState(() {
      switch (result) {
        case Ok(:final value):
          _bytes = value;
        case Err(:final failure):
          _failure = failure;
      }
    });
  }

  void _retry() {
    setState(() => _failure = null);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bytes = _bytes;
    final Widget child;
    if (bytes != null) {
      child = Image.memory(
        bytes,
        key: const ValueKey('image'),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        // Decode at the size on the screen, not at the size of the file.
        cacheHeight: widget.size == ThumbnailSize.medium ? 340 : null,
        errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: scheme.outline),
      );
    } else if (_failure is CancelledFailure) {
      child = const SizedBox.shrink();
    } else if (_failure != null) {
      child = Tooltip(
        message: _failure!.message,
        child: IconButton(
          key: const ValueKey('retry'),
          icon: Icon(Icons.refresh, color: scheme.error),
          onPressed: _retry,
        ),
      );
    } else {
      child = const SizedBox.square(
        key: ValueKey('loading'),
        dimension: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: AnimatedSwitcher(duration: const Duration(milliseconds: 150), child: child),
      ),
    );
  }
}
