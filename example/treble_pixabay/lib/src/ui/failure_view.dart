import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:treble/treble.dart';

import '../pixabay/failures.dart';

/// What the screen tells the user about a failure.
final class FailureInfo {
  const FailureInfo(this.icon, this.title, this.detail);

  final IconData icon;
  final String title;
  final String detail;
}

/// Gives the text for each kind of failure.
///
/// A `switch` on the type of the failure selects the text. The set of
/// failures is open, so the switch ends with a default case.
FailureInfo describeFailure(HttpFailure failure) => switch (failure) {
  RateLimitFailure(local: true) => const FailureInfo(
    Icons.hourglass_top,
    'Pixabay rate limit reached',
    'No request is left in this minute, so the app sent nothing. The pages and images that the app has stay.',
  ),
  RateLimitFailure() => FailureInfo(Icons.hourglass_top, 'Pixabay rate limit reached', failure.message),
  ApiKeyFailure() => FailureInfo(
    Icons.key_off,
    'Pixabay refused the API key',
    '${failure.message}\nCheck PIXABAY_API_KEY.',
  ),
  PixabayFailure(status: >= 500) => FailureInfo(Icons.cloud_off, 'Pixabay has a problem', failure.message),
  PixabayFailure() => FailureInfo(Icons.report_outlined, 'Pixabay refused the request', failure.message),
  ConnectionFailure() => FailureInfo(Icons.wifi_off, 'No connection', failure.message),
  TimeoutFailure() => FailureInfo(Icons.timer_off_outlined, 'Pixabay took too long', failure.message),
  DecodeFailure() => FailureInfo(Icons.data_object, 'Unexpected reply from Pixabay', failure.message),
  _ => FailureInfo(Icons.error_outline, 'Something went wrong', failure.message),
};

/// A full-screen message for a failure of the first page.
class FailureView extends StatelessWidget {
  const FailureView({super.key, required this.failure, required this.retryAt, required this.onRetry});

  final HttpFailure failure;
  final DateTime? retryAt;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final info = describeFailure(failure);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(info.icon, size: 48, color: Theme.of(context).colorScheme.error),
            const SizedBox(height: 12),
            Text(info.title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(info.detail, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            RetryButton(retryAt: retryAt, onRetry: onRetry),
          ],
        ),
      ),
    );
  }
}

/// A bar under the grid for a failure of a later page.
class FailureBanner extends StatelessWidget {
  const FailureBanner({super.key, required this.failure, required this.retryAt, required this.onRetry});

  final HttpFailure failure;
  final DateTime? retryAt;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final info = describeFailure(failure);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: ListTile(
        leading: Icon(info.icon, color: scheme.onErrorContainer),
        title: Text(info.title, style: TextStyle(color: scheme.onErrorContainer)),
        subtitle: Text(info.detail, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: RetryButton(retryAt: retryAt, onRetry: onRetry),
      ),
    );
  }
}

/// A "Try again" button. During a rate limit, the button is off and counts down
/// the seconds. At the end of the wait, the feed tries again by itself.
class RetryButton extends StatefulWidget {
  const RetryButton({super.key, required this.retryAt, required this.onRetry});

  final DateTime? retryAt;
  final VoidCallback onRetry;

  @override
  State<RetryButton> createState() => _RetryButtonState();
}

class _RetryButtonState extends State<RetryButton> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(RetryButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    _tick?.cancel();
    _tick = widget.retryAt == null ? null : Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final retryAt = widget.retryAt;
    if (retryAt == null) {
      return FilledButton.tonal(
        key: const ValueKey('retry-page'),
        onPressed: widget.onRetry,
        child: const Text('Try again'),
      );
    }
    final left = (retryAt.difference(clock.now()).inMilliseconds / 1000).ceil().clamp(1, 1 << 31);
    return FilledButton.tonal(
      key: const ValueKey('retry-page'),
      onPressed: null,
      child: Text('Trying again in $left s'),
    );
  }
}
