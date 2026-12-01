import 'dart:convert';

import '../core/headers.dart';
import '../core/request.dart';
import '../core/request_body.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/wire.dart';

/// A [Wire] that writes each request and each result to a log function.
///
/// The log does not show secrets. The wire writes `<hidden>` in place of
/// the value of each header in [hidden]. It also writes `<hidden>` in place
/// of the user information in the URI, the user name and the password. A
/// user name is often a token, for example in
/// `https://<token>:x-oauth-basic@github.com`. The log shows a maximum of
/// [maxBody] characters of each body.
///
/// The wire also writes `<hidden>` in place of the value of each field in
/// [hiddenFields]. A field is a query parameter or a field in the fragment
/// of the URI. A field of a [FormBody] and a key of a JSON object are also
/// fields. The wire finds the fields in these bodies:
///
/// - a [JsonBody]
/// - a [FormBody]
/// - a response body with a JSON or form `Content-Type`
///
/// A header value can also contain a URI, for example the `Location` of a
/// redirect or a `Link`. The wire hides the fields in the query and in the
/// fragment of such a URI, and its user information.
///
/// If [log] throws, or the wire cannot make a log message, the wire ignores
/// the error. The result of the request
/// does not change.
///
/// The log of a different body shows the body as it is. Thus do not log a
/// body that contains a secret in a different format.
final class VerboseWire implements StreamWire {
  /// Creates a wire that sends through [origin] and writes to [log].
  const VerboseWire(
    this.origin, {
    this.log = print,
    this.hidden = defaultHidden,
    this.hiddenFields = defaultHiddenFields,
    this.maxBody = 2000,
  });

  /// Returns a [WireDecorator] that makes a [VerboseWire] with these options.
  ///
  /// ```dart
  /// request.through(VerboseWire.decorator(log: logger.info));
  /// ```
  static WireDecorator decorator({
    void Function(Object? message) log = print,
    Set<String> hidden = defaultHidden,
    Set<String> hiddenFields = defaultHiddenFields,
    int maxBody = 2000,
  }) =>
      (origin) => VerboseWire(origin, log: log, hidden: hidden, hiddenFields: hiddenFields, maxBody: maxBody);

  /// The fields whose values the log does not show, by default.
  static const Set<String> defaultHiddenFields = {
    'password',
    'passwd',
    'secret',
    'client_secret',
    'token',
    'access_token',
    'refresh_token',
    'id_token',
    'api_key',
    'private_key',
    'secret_key',
    'auth_token',
    'session_token',
    'session_id',
    'client_assertion',
    'code_verifier',
    'credential',
    'credentials',
    'otp',
  };

  /// The headers whose values the log does not show, by default.
  static const Set<String> defaultHidden = {
    'authorization',
    'proxy-authorization',
    'cookie',
    'set-cookie',
    'x-api-key',
    'x-auth-token',
    'x-access-token',
    'x-csrf-token',
    'x-xsrf-token',
    'api-key',
    'x-goog-api-key',
    'x-amz-security-token',
    'private-token',
    'x-vault-token',
    'x-session-token',
    'x-refresh-token',
    'ocp-apim-subscription-key',
    'x-functions-key',
  };

  /// The wire that receives the request.
  final Wire origin;

  /// The function that receives each log message.
  final void Function(Object? message) log;

  /// The names of the headers whose values the log does not show.
  ///
  /// The comparison of names ignores letter case and each character that
  /// is not a letter or a digit. Thus `x-api-key` also hides `X_Api_Key`.
  final Set<String> hidden;

  /// The names of the fields whose values the log does not show.
  ///
  /// The comparison of names ignores letter case and each character that
  /// is not a letter or a digit. Thus `access_token` also hides
  /// `accessToken` and `access-token`.
  final Set<String> hiddenFields;

  /// The maximum number of characters of a body in the log.
  ///
  /// A negative value is the same as `0`.
  final int maxBody;

  @override
  Future<Result<StreamedResponse>> stream(Request request) async {
    _logRequest(request);
    final result = await origin.streamOrSend(request);
    _write(
      () => result.fold<String>(
        ok: (reply) => '${reply.status} ${reply.reason}\n${_headers(reply.headers)}\n\n<stream>',
        err: (failure) => '$failure',
      ),
    );
    return result;
  }

  @override
  Future<Result<Response>> send(Request request) async {
    _logRequest(request);
    final result = await origin.send(request);
    _write(
      () => result.fold<String>(
        ok: (response) =>
            '${response.status} ${response.reason}\n${_headers(response.headers)}\n\n'
            '${_cut(_responseBody(response))}',
        err: (failure) => '$failure',
      ),
    );
    return result;
  }

  void _logRequest(Request request) => _write(() => _describe(request));

  String _describe(Request request) {
    final uri = request.uri;
    final info = uri.userInfo;
    var shown = '$uri';
    if (uri.hasQuery) shown = shown.replaceFirst('?${uri.query}', '?${_form(uri.query)}');
    // A fragment can also have fields, for example `#access_token=...`.
    if (uri.hasFragment) shown = shown.replaceFirst('#${uri.fragment}', '#${_form(uri.fragment)}');
    // A user name can be a token, also with a password after it.
    if (info.isNotEmpty) shown = shown.replaceFirst('$info@', '<hidden>@');
    return '${request.method.value} $shown\n${_headers(request.headers)}\n\n${_cut(_requestBody(request.body))}';
  }

  /// Makes the log message with [message] and gives it to [log]. An error
  /// of either function does not change the result of the request.
  void _write(String Function() message) {
    try {
      log(message());
    } on Object {
      // The log failed. The request does not depend on the log.
    }
  }

  String _headers(Headers headers) => headers.entries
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
