import 'package:treble/treble.dart';

/// The image sizes that Pixabay makes from the `webformatURL`.
///
/// The docs of Pixabay say: replace `_640` in the URL with `_180`, `_340`,
/// or `_960` for a different size.
enum ThumbnailSize {
  /// 180 pixels high.
  small('_180'),

  /// 340 pixels high. The grid uses this size.
  medium('_340'),

  /// A maximum of 960 x 720 pixels. The detail view uses this size.
  large('_960')
  ;

  const ThumbnailSize(this.suffix);

  /// The text in place of `_640`.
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

  /// The address of the image in [size].
  Uri thumbnail(ThumbnailSize size) => Uri.parse(webformatUrl.toString().replaceFirst('_640', size.suffix));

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
