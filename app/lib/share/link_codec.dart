/// Machine-profile import links: `https://linekeeper.net/i#1.<payload>` or
/// `linekeeper://i#1.<payload>`, payload = base64url(gzip(profile JSON)).
/// The site converter produces the same encoding in the browser, so the
/// document never touches a server — it travels inside the URL fragment.
library;

export 'link_codec_stub.dart' if (dart.library.io) 'link_codec_io.dart';
