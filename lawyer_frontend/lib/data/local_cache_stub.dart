import 'cache_entry.dart';
import 'pending_op.dart';

/// نسخة الويب: تخزين في الذاكرة بس (مفيش حفظ دائم).
/// مفيدة لتجربة منطق الأوفلاين على Chrome (وقّف الباك اند وجرّب).
class LocalCache {
  static final Map<String, CacheEntry> _memory = {};
  static final List<PendingOp> _ops = [];
  static int _nextOpId = 1;

  // ---- نسخ السيرفر
  static Future<void> put(String key, String body) async {
    _memory[key] = CacheEntry(body: body, savedAt: DateTime.now());
  }

  static Future<CacheEntry?> get(String key) async => _memory[key];

  /// بيمسح نسخ السيرفر بس (العمليات المعلّقة بتفضل)
  static Future<void> clear() async {
    _memory.clear();
  }

  // ---- طابور العمليات
  static Future<int> insertOp(PendingOp op) async {
    final id = _nextOpId++;
    _ops.add(op.copyWith(id: id));
    return id;
  }

  static Future<List<PendingOp>> listOps() async => List.of(_ops);

  static Future<void> updateOp(PendingOp op) async {
    final index = _ops.indexWhere((item) => item.id == op.id);
    if (index != -1) _ops[index] = op;
  }

  static Future<void> deleteOp(int id) async {
    _ops.removeWhere((item) => item.id == id);
  }

  /// بيمسح كل حاجة (النسخ والعمليات المعلّقة)
  static Future<void> clearAll() async {
    _memory.clear();
    _ops.clear();
  }
}
