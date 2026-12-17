/// Web build: import links never arrive (they open the app, not the web
/// demo), so the codec only needs to satisfy the compiler.
String? profileJsonFromLink(String url) => null;

String linkFragmentForProfileJson(String json) =>
    throw UnsupportedError('Import links are not supported on this platform.');
