import 'dart:async';
import 'dart:convert';

import 'package:treble/mock.dart';
import 'package:treble/treble.dart';

/// A search body of Pixabay with one hit for each id.
///
/// [totalHits] is the number of hits that the search has in all pages.
Map<String, Object?> hitsJson(List<int> ids, {int? totalHits}) => {
  'total': totalHits ?? ids.length,
  'totalHits': totalHits ?? ids.length,
  'hits': [for (final id in ids) hit(id)],
};

/// One hit of Pixabay.
Map<String, Object?> hit(int id) => {
  'id': id,
  'pageURL': 'https://pixabay.com/photos/photo-$id/',
  'type': 'photo',
  'tags': 'tag$id, nature',
  'previewURL': 'https://cdn.pixabay.com/photo/p${id}_150.jpg',
  'webformatURL': 'https://pixabay.com/get/g${id}_640.jpg',
  'largeImageURL': 'https://pixabay.com/get/l${id}_1280.jpg',
  'user': 'user$id',
};

/// The ids [from] to [from] + [count] - 1.
List<int> ids(int count, {int from = 1}) => [for (var i = 0; i < count; i++) from + i];

/// A 1x1 PNG, the smallest image that Flutter can decode.
final List<int> tinyPng = base64.decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

/// One request that a [HeldWire] holds.
final class HeldRequest {
  HeldRequest(this.request);

  final Request request;
  final Completer<Result<Response>> _reply = Completer();

  /// Whether the caller cancelled the request.
  bool get cancelled => request.cancelToken?.isCancelled ?? false;

  /// Whether the request has its reply, or a cancel.
  bool get done => _reply.isCompleted;

  /// Replies with [status] and the JSON [body].
  void json(Object? body, {int status = 200}) => reply(
    Ok(
      DefaultResponse.text(
        status: status,
        body: jsonEncode(body),
        headers: Headers.of({'Content-Type': 'application/json'}),
      ),
    ),
  );

  /// Replies with [result], if the request is not done.
  void reply(Result<Response> result) {
    if (!_reply.isCompleted) _reply.complete(result);
  }
}

/// A transport that holds each request until the test replies.
///
/// It stops a request when its token is cancelled, as `HttpWire` does. Thus
/// a test controls the order of the replies, and sees each cancel.
///
/// It is made from Treble's `FakeWire.handler`.
final class HeldWire {
  /// All requests, in the order that they arrived.
  final List<HeldRequest> requests = [];

  /// The requests that wait for a reply.
  List<HeldRequest> get pending => [
    for (final r in requests)
      if (!r.done) r,
  ];

  /// The wire to give to the client.
  late final Wire wire = FakeWire.handler((request) {
    final held = HeldRequest(request);
    requests.add(held);
    final stop = request.cancelToken?.onCancel(() => held.reply(const Err(CancelledFailure())));
    return held._reply.future.whenComplete(() => stop?.call());
  });
}
