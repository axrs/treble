import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:treble/treble.dart';

import '../pixabay/failures.dart';
import '../pixabay/photos.dart';
import '../pixabay/pixabay_client.dart';

/// The state of the grid. It has the search text, the posts, and the page
/// numbers.
///
/// - [search] waits for [debounce] after the last key, then searches.
/// - A new search cancels the requests of the old search, also a request
///   that is in progress. Its late reply cannot replace the new results.
/// - [loadMore] gets the next page, one page at a time.
/// - After a [RateLimitFailure], the feed waits for its `retryAfter`, and
///   then tries again by itself. It does not send a request in that time.
final class GalleryFeed extends ChangeNotifier {
  GalleryFeed(
    this.client, {
    this.debounce = const Duration(milliseconds: 400),
    this.rateLimitWait = const Duration(seconds: 30),
  });

  /// The client that gets the pages.
  final PixabayClient client;

  /// The time to wait after the last change of the search text.
  final Duration debounce;

  /// The wait after a rate limit, if Pixabay does not say how long.
  final Duration rateLimitWait;

  /// The search text of the posts that the feed shows.
  String get query => _query;
  String _query = '';

  /// The posts of all pages, with no duplicates.
  List<Photo> get items => List.unmodifiable(_items);
  final List<Photo> _items = [];
  final Set<int> _ids = {};

  /// Whether a request for a page is in progress.
  bool get loading => _loading;
  bool _loading = false;

  /// Whether a later page can have more posts.
  bool get hasMore => _hasMore;
  bool _hasMore = true;

  /// The failure of the last page, or `null`.
  HttpFailure? get failure => _failure;
  HttpFailure? _failure;

  /// The time of the next attempt after a rate limit, or `null`.
  ///
  /// Until then, [retry] and [loadMore] send nothing.
  DateTime? get retryAt => _retryAt;
  DateTime? _retryAt;
  Timer? _cooldown;

  /// The number of searches that a newer search cancelled in flight.
  int get supersededSearches => _superseded;
  int _superseded = 0;

  /// Pixabay counts the pages from 1.
  int _nextPage = 1;
  bool _started = false;
  bool _disposed = false;
  Timer? _timer;

  /// The token of the current search. Each search has a new token, and
  /// all pages of one search share it.
  CancelToken _token = CancelToken();

  /// Shows the first page of the editors' choice, with no debounce.
  void start() {
    if (_started) return;
    _started = true;
    _restart(_query);
  }

  /// Searches for [text] after [debounce], if the text does not change
  /// again in that time.
  void search(String text) {
    _timer?.cancel();
    _timer = Timer(debounce, () => _restart(text.trim()));
  }

  /// Gets the next page, if no page is in progress and a page can follow.
  void loadMore() {
    if (_loading || !_hasMore || _failure != null || !_started) return;
    unawaited(_load());
  }

  /// Tries the failed page again.
  void retry() {
    if (_failure == null || _retryAt != null) return;
    _failure = null;
    unawaited(_load());
  }

  void _restart(String query) {
    if (_started && query == _query && (_items.isNotEmpty || _loading)) return;
    _started = true;
    if (_loading) _superseded++;
    // Cancel the old search in flight. Its page request stops. Then the pool
    // can use its connection for the new search.
    _token.cancel();
    _token = CancelToken();
    _query = query;
    _items.clear();
    _ids.clear();
    _nextPage = 1;
    _hasMore = true;
    _failure = null;
    _loading = false;
    // A new search is a new request of the user. It ends the wait of a rate
    // limit. If the limit is still there, Pixabay replies 429 again.
    _endCooldown();
    unawaited(_load());
  }

  Future<void> _load() async {
    final token = _token;
    _loading = true;
    notifyListeners();
    final result = await client.search(query: _query, page: _nextPage, cancelToken: token);
    // A newer search owns the state now. Its token cancelled this request.
    if (_disposed || !identical(token, _token)) return;
    _loading = false;
    switch (result) {
      case Ok(:final value):
        _nextPage = value.page + 1;
        _hasMore = value.hasMore;
        for (final item in value.items) {
          if (_ids.add(item.id)) _items.add(item);
        }
      case Err(failure: CancelledFailure()):
        break;
      case Err(:final failure):
        _failure = failure;
        if (failure is RateLimitFailure) _startCooldown(failure.retryAfter ?? rateLimitWait);
    }
    notifyListeners();
  }

  void _startCooldown(Duration wait) {
    _endCooldown();
    _retryAt = clock.now().add(wait);
    _cooldown = Timer(wait, () {
      _retryAt = null;
      _cooldown = null;
      retry();
    });
  }

  void _endCooldown() {
    _cooldown?.cancel();
    _cooldown = null;
    _retryAt = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _cooldown?.cancel();
    _token.cancel();
    super.dispose();
  }
}
