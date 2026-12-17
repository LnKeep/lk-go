/// Test double: an in-process legacy Allen-Bradley processor speaking
/// Execute PCCC over EtherNet/IP. Import in tests only — uses dart:io
/// server sockets.
library;

export 'src/pccc/fake_pccc.dart' show FakePcccServer;
export 'src/pccc/file_directory.dart' show Sys0Layout, sys0LayoutFor;
