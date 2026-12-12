import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import 'local_cache.dart';
import 'offline_overlay.dart';
import 'sync_service.dart';

/// نتيجة تحميل قائمة: البيانات + هل جت من النسخة المحفوظة ولا من السيرفر.
class ListResult {
  final List<Map<String, dynamic>> items;
  final bool fromCache;
  final DateTime? savedAt;

  const ListResult({
    required this.items,
    required this.fromCache,
    this.savedAt,
  });
}

/// الشاشات بتجيب البيانات من هنا بدل ما تكلم السيرفر مباشرة:
/// - لو السيرفر رد: بنعرض البيانات ونحفظ نسخة منها على الجهاز.
/// - لو السيرفر مش متاح: بنعرض آخر نسخة محفوظة (لو موجودة).
/// - في الحالتين: التغييرات المعلّقة (اللي لسه ما اترفعتش) بتتطبّق فوق البيانات.
class DataRepository {
  static const Duration _timeout = Duration(seconds: 8);

  /// endpoint: clients | cases | appointments
  static Future<ListResult> getList(String endpoint) async {
    // لو فيه تغييرات معلّقة، نحاول نرفعها الأول عشان اللي بنعرضه يبقى محدّث
    await SyncService.syncIfNeeded();

    List<Map<String, dynamic>> snapshot;
    var fromCache = false;
    DateTime? savedAt;

    try {
      final response = await http
          .get(Uri.parse('${AppConfig.baseUrl}/$endpoint'))
          .timeout(_timeout);

      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }

      final body = utf8.decode(response.bodyBytes);
      snapshot = _parse(body);

      await LocalCache.put(endpoint, body);
      SyncService.markOnline();
    } catch (_) {
      SyncService.markOffline();

      final cached = await LocalCache.get(endpoint);

      if (cached == null) rethrow;

      final items = _tryParse(cached.body);

      if (items == null) rethrow;

      snapshot = items;
      fromCache = true;
      savedAt = cached.savedAt;
    }

    final pending = await _pendingOps();
    final view = await _applyFor(endpoint, snapshot, pending);

    // السيرفر رد وفيه تغييرات لسه معلّقة: نرفعها في الخلفية
    if (!fromCache && pending.isNotEmpty) {
      unawaited(SyncService.sync(force: true));
    }

    return ListResult(items: view, fromCache: fromCache, savedAt: savedAt);
  }

  /// نفس الـ view من النسخة المحفوظة + العمليات المعلّقة، من غير اتصال بالسيرفر.
  static Future<List<Map<String, dynamic>>> localView(String endpoint) async {
    final pending = await _pendingOps();
    return _localList(endpoint, pending);
  }

  static Future<List<PendingOp>> _pendingOps() async {
    final ops = await LocalCache.listOps();
    return ops.where((op) => op.isPending).toList();
  }

  static Future<List<Map<String, dynamic>>> _localList(
    String endpoint,
    List<PendingOp> pending,
  ) async {
    final cached = await LocalCache.get(endpoint);

    final snapshot = cached == null
        ? <Map<String, dynamic>>[]
        : (_tryParse(cached.body) ?? <Map<String, dynamic>>[]);

    return _applyFor(endpoint, snapshot, pending);
  }

  static Future<List<Map<String, dynamic>>> _applyFor(
    String endpoint,
    List<Map<String, dynamic>> snapshot,
    List<PendingOp> pending,
  ) async {
    final ops = pending.where((op) => op.entity == endpoint).toList();

    if (ops.isEmpty) return snapshot;

    var clients = <Map<String, dynamic>>[];
    var cases = <Map<String, dynamic>>[];

    if (endpoint == 'cases') {
      clients = await _localList('clients', pending);
    }

    if (endpoint == 'appointments') {
      cases = await _localList('cases', pending);
    }

    return OfflineOverlay.apply(
      entity: endpoint,
      snapshot: snapshot,
      ops: ops,
      clients: clients,
      cases: cases,
    );
  }

  static List<Map<String, dynamic>> _parse(String body) {
    final data = jsonDecode(body) as List;

    return data
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
  }

  static List<Map<String, dynamic>>? _tryParse(String body) {
    try {
      return _parse(body);
    } catch (_) {
      return null;
    }
  }

  /// أقدم وقت من اتنين (للبانر لما أكتر من قائمة تتحمل مع بعض)
  static DateTime? oldest(DateTime? a, DateTime? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a.isBefore(b) ? a : b;
  }
}
