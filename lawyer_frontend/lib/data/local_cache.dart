// على الموبايل (Android/iOS) بيستخدم SQLite، وعلى الويب (Chrome) بيستخدم ذاكرة مؤقتة
// (بتتمسح لما التطبيق يتقفل).
export 'local_cache_stub.dart' if (dart.library.io) 'local_cache_io.dart';
export 'cache_entry.dart';
export 'pending_op.dart';
