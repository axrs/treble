import 'package:flutter/material.dart';

import '../feed/gallery_feed.dart';
import '../pixabay/faults.dart';
import '../pixabay/photos.dart';
import '../pixabay/pixabay_client.dart';
import 'failure_view.dart';
import 'thumbnail.dart';
import 'traffic_bar.dart';

/// The search box, the grid of thumbnails, and the traffic counts.
class GalleryScreen extends StatefulWidget {
  const GalleryScreen({super.key, required this.client, this.feed});

  /// The client that gets the pages and the images.
  final PixabayClient client;

  /// The feed to show. If `null`, the screen makes and owns one.
  final GalleryFeed? feed;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  late final GalleryFeed _feed = widget.feed ?? GalleryFeed(widget.client);

  /// The number of tiles from the end at which the grid asks for the next page.
  static const _prefetchTiles = 12;

  @override
  void initState() {
    super.initState();
    _feed.start();
  }

  @override
  void dispose() {
    if (widget.feed == null) _feed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Treble × Pixabay'),
        actions: [
          if (widget.client.faults case final faults?) _FaultMenu(faults: faults, feed: _feed),
          const SizedBox(width: 8),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: TextField(
              key: const ValueKey('search'),
              decoration: const InputDecoration(
                hintText: 'Search Pixabay photos',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              textInputAction: TextInputAction.search,
              onChanged: _feed.search,
            ),
          ),
        ),
      ),
      body: ListenableBuilder(listenable: _feed, builder: (context, _) => _body(context)),
      bottomNavigationBar: TrafficBar(meter: widget.client.meter, feed: _feed),
    );
  }

  Widget _body(BuildContext context) {
    final items = _feed.items;
    final failure = _feed.failure;
    if (items.isEmpty) {
      if (failure != null) return FailureView(failure: failure, retryAt: _feed.retryAt, onRetry: _feed.retry);
      if (_feed.loading) return const Center(child: CircularProgressIndicator());
      return Center(child: Text(_feed.query.isEmpty ? 'No posts.' : 'No posts for "${_feed.query}".'));
    }
    // One more cell at the end while a next page can come.
    final footer = _feed.hasMore && failure == null;
    final grid = GridView.builder(
      // A new search gives a new grid, at the top.
      key: PageStorageKey(_feed.query),
      padding: const EdgeInsets.all(4),
      // Keep few tiles off the screen. A tile that leaves this area is
      // disposed, and its download is cancelled.
      cacheExtent: 200,
      addAutomaticKeepAlives: false,
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 180,
        mainAxisSpacing: 4,
        crossAxisSpacing: 4,
      ),
      itemCount: items.length + (footer ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= items.length - _prefetchTiles) {
          // When the grid comes near its end, ask for the next page after this
          // frame.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _feed.loadMore();
          });
        }
        if (index == items.length) return const Center(child: CircularProgressIndicator());
        final item = items[index];
        return _Tile(key: ValueKey(item.id), client: widget.client, item: item);
      },
    );
    // The grid is always in the column. Thus the banner of a failure of a
    // later page does not rebuild the tiles, and their downloads continue.
    return Column(
      children: [
        Expanded(child: grid),
        if (failure != null) FailureBanner(failure: failure, retryAt: _feed.retryAt, onRetry: _feed.retry),
      ],
    );
  }
}

/// A debug menu that makes the next search request fail on purpose. It
/// shows how the app handles each failure, without a real outage.
class _FaultMenu extends StatelessWidget {
  const _FaultMenu({required this.faults, required this.feed});

  final FaultInjector faults;
  final GalleryFeed feed;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<Fault>(
      key: const ValueKey('faults'),
      icon: const Icon(Icons.bug_report_outlined),
      tooltip: 'Simulate a failure',
      onSelected: (fault) {
        faults.arm(fault);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('The next search request gets: ${fault.label}.')),
        );
        // Ask for the next page now, so that the fault shows at once. A cached
        // page does not get to the fault, because it does not leave the app.
        feed
          ..retry()
          ..loadMore();
      },
      itemBuilder: (context) => [
        for (final fault in Fault.values) PopupMenuItem(value: fault, child: Text(fault.label)),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({super.key, required this.client, required this.item});

  final PixabayClient client;
  final Photo item;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: item.tags,
      waitDuration: const Duration(milliseconds: 600),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Material(
          child: InkWell(
            onTap: () => showDialog<void>(
              context: context,
              builder: (_) => _DetailDialog(client: client, item: item),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                PhotoThumbnail(client: client, item: item),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A larger image. When the user closes the dialog, its download stops.
class _DetailDialog extends StatelessWidget {
  const _DetailDialog({required this.client, required this.item});

  final PixabayClient client;
  final Photo item;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: AspectRatio(
                aspectRatio: 4 / 3,
                child: PhotoThumbnail(client: client, item: item, size: ThumbnailSize.large),
              ),
            ),
            ListTile(
              title: Text(item.tags, maxLines: 2, overflow: TextOverflow.ellipsis),
              // Pixabay asks each app to show where the images come from.
              subtitle: SelectableText('Photo by ${item.user} on Pixabay\n${item.pageUrl}'),
              trailing: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).pop()),
            ),
          ],
        ),
      ),
    );
  }
}
