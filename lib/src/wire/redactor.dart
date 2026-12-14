import 'dart:convert';

import '../core/headers.dart';
import '../core/request.dart';
import '../core/request_body.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';

/// Makes the log text of a request and a result without secrets.
///
/// `VerboseWire`, `LogWire`, and `LogEntry` use it. See `VerboseWire` for
/// the rules.
final class Redactor {
  /// Creates a redactor that hides [hidden] headers and [hiddenFields],
  /// and shows a maximum of [maxBody] characters of each body.
  const Redactor({required this.hidden, required this.hiddenFields, required this.maxBody});

  /// The names of the headers whose values the log does not show.
  final Set<String> hidden;

  /// The names of the fields whose values the log does not show.
  final Set<String> hiddenFields;

  /// The maximum number of characters of a body in the log.
  final int maxBody;

  /// Returns the method and the URI of [request], for example
  /// `GET https://example.com/users`.
  String line(Request request) => '${request.method.value} ${uri(request.uri)}';

  /// Returns the method, the URI, the headers, and the body of [request].
  String request(Request request) =>
      '${line(request)}\n${headers(request.headers)}\n\n${_cut(_requestBody(request.body))}';

  /// Returns the status line of [result], or its failure.
  String status(Result<Object?> result) => switch (result) {
    Ok(value: Response(:final status, :final reason)) => '$status $reason',
    Ok(value: StreamedResponse(:final status, :final reason)) => '$status $reason',
    Ok(:final value) => '$value',
    Err(:final failure) => '$failure',
  };

  /// Returns the status, the headers, and the body of [result], or its
  /// failure.
  String result(Result<Object?> result) => switch (result) {
    Ok(value: final Response response) =>
      '${response.status} ${response.reason}\n${headers(response.headers)}\n\n'
          '${_cut(_responseBody(response))}',
    Ok(value: final StreamedResponse reply) => '${reply.status} ${reply.reason}\n${headers(reply.headers)}\n\n<stream>',
    Ok(:final value) => '$value',
    Err(:final failure) => '$failure',
  };

  /// Returns [uri] with `<hidden>` in place of its user information and
  /// the values of its hidden fields.
  String uri(Uri uri) {
    final info = uri.userInfo;
    var shown = '$uri';
    if (uri.hasQuery) shown = shown.replaceFirst('?${uri.query}', '?${_form(uri.query)}');
    // A fragment can also have fields, for example `#access_token=...`.
    if (uri.hasFragment) shown = shown.replaceFirst('#${uri.fragment}', '#${_form(uri.fragment)}');
    // A user name can be a token, also with a password after it.
    if (info.isNotEmpty) shown = shown.replaceFirst('$info@', '<hidden>@');
    return shown;
  }

  /// Returns one line for each header, with `<hidden>` in place of each
  /// hidden value.
  String headers(Headers headers) => headers.entries
      .map((entry) => '${entry.key}: ${_hides(entry.key) ? '<hidden>' : _headerValue(entry.value)}')
      .join('\n');

  /// Returns [value] with `<hidden>` in place of the hidden fields and the
  /// user information of each URI in it.
  ///
  /// A query or a fragment starts at `?` or `#`, and ends at a space, a
  /// quote, `<`, `>`, `#`, or the end of [value].
  String _headerValue(String value) => value
      .replaceAllMapped(_userInfo, (_) => '//<hidden>@')
      .replaceAllMapped(_fields, (match) => '${match[1]}${_form(match[2]!)}');

  static final RegExp _userInfo = RegExp(r'//[^/\s?#@<>"]+@');
  static final RegExp _fields = RegExp(r'''([?#])([^\s<>"'#]*)''');

  String _requestBody(RequestBody body) => switch (body) {
    FormBody(:final fields) =>
      '${{
        for (final MapEntry(:key, :value) in fields.entries) key: _hidesField(key) ? '<hidden>' : value,
      }}',
    JsonBody(:final json) => '${_json(json)}',
    GzipBody(:final body) => '<gzip> ${_requestBody(body)}',
    _ => '$body',
  };

  String _responseBody(Response response) {
    final text = response.text.valueOrNull;
    if (text == null) return '<${response.bytes.length} bytes>';
    final type = response.headers.first('content-type')?.toLowerCase() ?? '';
    if (type.contains('json')) {
      try {
        return jsonEncode(_json(jsonDecode(text)));
      } on Object {
        return text;
      }
    }
    if (type.contains('x-www-form-urlencoded')) return _form(text);
    return text;
  }

  /// Returns [value] with `<hidden>` in place of the value of each hidden
  /// key of a JSON object.
  Object? _json(Object? value) => switch (value) {
    Map() => {
      for (final MapEntry(:key, value: item) in value.entries) '$key': _hidesField('$key') ? '<hidden>' : _json(item),
    },
    List() => [for (final item in value) _json(item)],
    _ => value,
  };

  /// Returns the form or query [text] with `<hidden>` in place of the value
  /// of each hidden field.
  String _form(String text) => text
      .split('&')
      .map((pair) {
        final index = pair.indexOf('=');
        if (index < 0) return pair;
        final String name;
        try {
          name = Uri.decodeQueryComponent(pair.substring(0, index));
        } on Object {
          return pair;
        }
        return _hidesField(name) ? '${pair.substring(0, index)}=<hidden>' : pair;
      })
      .join('&');

  bool _hidesField(String name) {
    final key = _normal(name);
    return hiddenFields.any((item) => _normal(item) == key);
  }

  bool _hides(String name) {
    final key = _normal(name);
    return hidden.any((item) => _normal(item) == key);
  }

  /// Returns [name] in lower case with only its letters and digits.
  ///
  /// Thus `access_token`, `accessToken`, `access-token`, and `ACCESS.TOKEN`
  /// are one name. APIs write one name in these different styles.
  static String _normal(String name) => name.toLowerCase().replaceAll(_separators, '');

  static final RegExp _separators = RegExp('[^a-z0-9]');

  String _cut(String text) {
    // A negative limit shows no characters.
    final limit = maxBody < 0 ? 0 : maxBody;
    return text.length <= limit ? text : '${text.substring(0, limit)}... <${text.length - limit} more characters>';
  }
}
