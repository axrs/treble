import 'package:xml/xml.dart';
import 'package:xml/xpath.dart';

import '../core/http_failure.dart';
import '../core/response.dart';
import '../core/result.dart';
import 'response_view.dart';

/// A view of a response that decodes the body as XML.
final class XmlResponse extends ResponseView {
  /// Creates a view of the `origin` response.
  const XmlResponse(super.origin);

  /// Decodes the body as an XML document.
  ///
  /// The charset of the `Content-Type` header selects the decoder. If the
  /// header has no charset, the `encoding` of the XML declaration selects
  /// it, for example `<?xml version="1.0" encoding="ISO-8859-1"?>`. The
  /// default is UTF-8.
  ///
  /// A body in UTF-16 or UTF-32 is not supported, also with a byte order
  /// mark. This method returns a [DecodeFailure] for it.
  ///
  /// Returns a [DecodeFailure] if the body is not valid text or not valid
  /// XML.
  Result<XmlDocument> xml() =>
      switch (charsetOf(headers) == null ? decodeText(bytes, charset: _declared(bytes)) : text) {
        Ok(:final value) => _parse(value),
        Err(:final failure) => Err(failure),
      };

  /// Finds the nodes that the XPath [query] selects, and returns their text.
  ///
  /// Returns an [InvalidRequestFailure] if the [query] is not valid.
  Result<List<String>> xpath(String query) => switch (xml()) {
    Ok(:final value) => _select(value, query),
    Err(:final failure) => Err(failure),
  };

  /// Checks that the XPath [query] selects one node or more.
  ///
  /// Returns an [AssertionFailure] if the [query] selects no nodes.
  Result<XmlResponse> assertXPath(String query) => switch (xpath(query)) {
    Ok(:final value) =>
      value.isNotEmpty
          ? Ok(this)
          : Err(
              AssertionFailure(
                'The XML body has no node for the XPath "$query".',
                response: this,
              ),
            ),
    Err(:final failure) => Err(failure),
  };

  /// The XML declaration at the start of a body, in ASCII.
  static final RegExp _declaration = RegExp(
    r'''^(?:\xEF\xBB\xBF)?<\?xml\s[^>]*?\bencoding\s*=\s*["']([A-Za-z][A-Za-z0-9._-]*)["']''',
  );

  /// Returns the `encoding` of the XML declaration of [bytes], or `null`.
  static String? _declared(List<int> bytes) {
    // The declaration is short and in ASCII. Read the bytes as Latin-1, so
    // that each byte is one character.
    final head = String.fromCharCodes(bytes.take(200).map((byte) => byte & 0xff));
    return _declaration.firstMatch(head)?.group(1);
  }

  static Result<XmlDocument> _parse(String text) {
    try {
      return Ok(XmlDocument.parse(text));
    } on XmlException catch (error) {
      return Err(DecodeFailure('The body is not valid XML.', cause: error));
    }
  }

  static Result<List<String>> _select(XmlDocument document, String query) {
    try {
      return Ok([
        // ignore: experimental_member_use
        for (final node in document.xpath(query)) node.value ?? node.innerText,
      ]);
    } on Object catch (error) {
      return Err(
        InvalidRequestFailure('The XPath "$query" is not valid.', cause: error),
      );
    }
  }
}
