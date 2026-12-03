import 'package:treble/treble.dart';

/// The image sizes of a [Photo].
///
/// The docs of Pixabay say: replace `_640` in the `webformatURL` with `_180`,
/// `_340`, or `_960` for a different size. But the signed `/get/` addresses
/// that the API now gives accept only `_180`, `_340`, and `_640`. With `_960`
/// the server replies 400 Bad Request. Thus [large] uses the
/// `largeImageURL` of the hit.
enum ThumbnailSize {
  /// 180 pixels high.
  small('_180'),

  /// 340 pixels high. The grid uses this size.
  medium('_340'),

  /// A maximum of 1280 x 1280 pixels, from the `largeImageURL`. The detail
  /// view uses this size. A hit with no `largeImageURL` gives the 640 pixel
  /// image.
  large('_640');

  const ThumbnailSize(this.suffix);

  /// The text in place of `_640` in the `webformatURL`.
  final String suffix;
}

/// One image of a Pixabay search.
final class Photo {
  const Photo({
    required this.id,
    required this.tags,
    required this.user,
    required this.pageUrl,
    required this.webformatUrl,
    this.largeImageUrl,
  });

  /// The ID of the image.
  final int id;

  /// The tags, for example `cat, animal, pet`.
  final String tags;

  /// The name of the user that uploaded the image.
  final String user;

  /// The page of the image on Pixabay.
  final Uri pageUrl;

  /// The address of the medium image, 640 pixels at most. It is valid for
  /// 24 hours.
  final Uri webformatUrl;

  /// The address of the image, 1280 pixels at most, or `null`. It is valid
  /// for 24 hours.
  final Uri? largeImageUrl;

  /// The address of the image in [size].
  Uri thumbnail(ThumbnailSize size) => switch ((size, largeImageUrl)) {
    (ThumbnailSize.large, final Uri large) => large,
    _ => Uri.parse(webformatUrl.toString().replaceFirst('_640', size.suffix)),
  };

  /// Decodes one hit, or returns `null` for a hit with no image address.
  static Photo? fromJson(Object? json) => switch (json) {
    {'id': final int id, 'webformatURL': final String web, 'pageURL': final String page} => Photo(
      id: id,
      tags: switch (json['tags']) {
        final String tags when tags.trim().isNotEmpty => tags.trim(),
        _ => 'Untitled',
      },
      user: switch (json['user']) {
        final String user => user,
        _ => 'unknown',
      },
      pageUrl: Uri.parse(page),
      webformatUrl: Uri.parse(web),
      largeImageUrl: switch (json['largeImageURL']) {
        final String large => Uri.tryParse(large),
        _ => null,
      },
    ),
    _ => null,
  };

  @override
  String toString() => 'Photo($id)';
}

/// One page of search results.
final class PhotoPage {
  const PhotoPage({required this.page, required this.items, required this.hasMore, required this.totalHits});

  /// The page number. The first page is `1`.
  final int page;

  /// The images of the page.
  final List<Photo> items;

  /// Whether a later page has more images.
  final bool hasMore;

  /// The number of images that the API gives for the search. Pixabay gives
  /// 500 at most.
  final int totalHits;

  /// Decodes the body `{"total": 4692, "totalHits": 500, "hits": [...]}`.
  static Result<PhotoPage> fromJson(Object? json, {required int page, required int perPage}) => switch (json) {
    {'totalHits': final int totalHits, 'hits': final List<Object?> hits} => Ok(
      PhotoPage(
        page: page,
        items: List.unmodifiable(hits.map(Photo.fromJson).nonNulls),
        hasMore: hits.isNotEmpty && page * perPage < totalHits,
        totalHits: totalHits,
      ),
    ),
    _ => const Err(DecodeFailure('The reply has no list of hits.')),
  };
}
