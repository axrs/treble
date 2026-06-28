import 'response_view.dart';

/// One link from a `Link` header, as RFC 5988 specifies.
final class WebLink {
  /// Creates a link to [uri] with [params].
  const WebLink({required this.uri, this.params = const {}});

  /// The target of the link. It can be relative. See [resolve].
  final Uri uri;

  /// The parameters of the link. The names are in lower case.
  final Map<String, String> params;

  /// Returns a copy with the full URI. This method resolves [uri] against
  /// [base].
  ///
  /// A server can send a relative URI, for example `</users?page=2>`. Give
  /// the URI of the request as [base] to get the full URI.
  ///
  /// ```dart
  /// final next = response.webLinking.links['next']?.resolve(request.uri);
  /// ```
  WebLink resolve(Uri base) => WebLink(uri: base.resolveUri(uri), params: params);

  /// The relation type of the link, or `null`.
  String? get rel => params['rel'];

  @override
  String toString() => '<$uri>';
}

/// A view of a response that reads the links in the `Link` headers.
final class WebLinkingResponse extends ResponseView {
  /// Creates a view of the `origin` response.
  const WebLinkingResponse(super.origin);

  /// The links of the `Link` headers, by relation type.
  ///
  /// A link with more than one relation type, for example `rel="next last"`,
  /// is in the map one time for each type. A comma or a semicolon in a URI
  /// or in a quoted value does not divide the link. The URI of a link can be
  /// relative. Resolve it against the address of the request.
  Map<String, WebLink> get links {
    final links = <String, WebLink>{};
    for (final header in headers.values('Link')) {
      for (final link in _parseAll(header)) {
        for (final rel in (link.rel ?? '').split(RegExp(r'\s+'))) {
          if (rel.isNotEmpty) links[rel.toLowerCase()] = link;
        }
      }
    }
    return links;
  }

  /// Parses each link in one `Link` header value. A link that is not valid
  /// is not in the result.
  static List<WebLink> _parseAll(String text) {
    final links = <WebLink>[];
    var i = 0;
    while (i < text.length) {
      final open = text.indexOf('<', i);
      if (open < 0) break;
      final close = text.indexOf('>', open + 1);
      if (close < 0) break;
      final uri = Uri.tryParse(text.substring(open + 1, close).trim());
      final params = <String, String>{};
      var valid = true;
      i = close + 1;
      while (i < text.length) {
        while (i < text.length && _isSpace(text[i])) {
          i++;
        }
        if (i >= text.length || text[i] == ',') {
          i++;
          break;
        }
        if (text[i] != ';') {
          i++;
          continue;
        }
        i++;
        final nameStart = i;
        while (i < text.length && !'=;,'.contains(text[i])) {
          i++;
        }
        final name = text.substring(nameStart, i).trim().toLowerCase();
        var value = '';
        if (i < text.length && text[i] == '=') {
          i++;
          while (i < text.length && _isSpace(text[i])) {
            i++;
          }
          if (i < text.length && text[i] == '"') {
            final quote = i;
            final buffer = StringBuffer();
            i++;
            while (i < text.length && text[i] != '"') {
              if (text[i] == r'\' && i + 1 < text.length) i++;
              buffer.write(text[i]);
              i++;
            }
            if (i >= text.length) {
              // The quoted value does not end. This link is not valid.
              // Continue after the next comma, so that the later links
              // stay in the result.
              valid = false;
              final comma = text.indexOf(',', quote + 1);
              i = comma < 0 ? text.length : comma;
              continue;
            }
            i++;
            value = buffer.toString();
          } else {
            final valueStart = i;
            while (i < text.length && !';,'.contains(text[i])) {
              i++;
            }
            value = text.substring(valueStart, i).trim();
          }
        }
        if (name.isNotEmpty && !params.containsKey(name)) params[name] = value;
      }
      if (uri != null && valid) links.add(WebLink(uri: uri, params: Map.unmodifiable(params)));
    }
    return links;
  }

  /// Whether [char] is optional white space of HTTP: a space or a tab.
  static bool _isSpace(String char) => char == ' ' || char == '\t';
}
