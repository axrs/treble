import '../core/response.dart';
import 'json_response.dart';
import 'rest_response.dart';
import 'web_linking_response.dart';
import 'xml_response.dart';

/// The views of a [Response].
///
/// Each getter returns a view that checks or decodes the response.
extension ResponseViews on Response {
  /// A view that checks the status, the headers, and the body.
  RestResponse get rest => RestResponse(this);

  /// A view that decodes the body as JSON.
  JsonResponse get json => JsonResponse(this);

  /// A view that decodes the body as XML.
  XmlResponse get xml => XmlResponse(this);

  /// A view that reads the links in the `Link` headers.
  WebLinkingResponse get webLinking => WebLinkingResponse(this);
}
