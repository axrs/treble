import 'package:flutter/material.dart';

import '../feed/gallery_feed.dart';
import '../pixabay/traffic.dart';

/// A line with the counts of the [TrafficMeter]. It shows that the cache and
/// the cancels work.
class TrafficBar extends StatelessWidget {
  const TrafficBar({super.key, required this.meter, required this.feed});

  final TrafficMeter meter;
  final GalleryFeed feed;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelMedium;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: ListenableBuilder(
            listenable: Listenable.merge([meter, feed]),
            builder: (context, _) => Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                // Pixabay asks each app to show where the images come from.
                Text('Images from Pixabay', style: style?.copyWith(fontWeight: FontWeight.bold)),
                _Count(Icons.cloud_download_outlined, 'Network', meter.sent, style),
                _Count(Icons.sync, 'In flight', meter.inFlight, style),
                _Count(Icons.bolt, 'Cache hits', meter.cacheHits, style),
                _Count(Icons.cancel_outlined, 'Cancelled', meter.cancelled, style),
                _Count(Icons.manage_search, 'Searches superseded', feed.supersededSearches, style),
                if (meter.failed > 0) _Count(Icons.error_outline, 'Failed', meter.failed, style),
                if (meter.quotaRemaining case final quota?)
                  _Count(Icons.speed, 'Requests left this minute', quota, style),
                if (meter.heldBack > 0) _Count(Icons.front_hand_outlined, 'Held back', meter.heldBack, style),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Count extends StatelessWidget {
  const _Count(this.icon, this.label, this.value, this.style);

  final IconData icon;
  final String label;
  final int value;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16),
        const SizedBox(width: 4),
        Text('$label: $value', key: ValueKey(label), style: style),
      ],
    );
  }
}
