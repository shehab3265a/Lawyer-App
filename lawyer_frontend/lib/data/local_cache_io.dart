import 'dart:io' show Platform;

import 'package:sqflite/sqflite.dart';

import 'cache_entry.dart';
import 'pending_op.dart';

/// تخزين محلي (SQLite):
/// - cache_entries: آخر نسخة من السيرفر لكل نوع بيانات.
/// - pending_ops: التغييرات اللي اتعملت وهي أوفلاين وبتستنى الرفع.
class LocalCache {
  static Database? _db;

  // SQLite شغال هنا على الأندرويد والآيفون بس
  static bool get _supported => Platform.isAndroid || Platform.isIOS;

  static Future<void> _createCacheTable(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS cache_entries ('
      'cache_key TEXT PRIMARY KEY, '
      'body TEXT NOT NULL, '
      'saved_at INTEGER NOT NULL)',
    );
  }

  static Future<void> _createOpsTable(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS pending_ops ('
      'op_id INTEGER PRIMARY KEY AUTOINCREMENT, '
      'entity TEXT NOT NULL, '
      'action TEXT NOT NULL, '
      'target_id INTEGER NOT NULL, '
      'payload TEXT NOT NULL, '
      'params TEXT NOT NULL, '
      'status TEXT NOT NULL, '
      'error TEXT, '
      'created_at INTEGER NOT NULL)',
    );
  }

  static Future<Database> _open() async {
    final existing = _db;
    if (existing != null) return existing;

    final dir = await getDatabasesPath();

    final db = await openDatabase(
      '$dir/lawyer_cache.db',
      version: 2,
      onCreate: (db, version) async {
        await _createCacheTable(db);
        await _createOpsTable(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _createOpsTable(db);
        }
      },
    );

    _db = db;
    return db;
  }

  // ------------------------------------------------------------------ نسخ السيرفر

  static Future<void> put(String key, String body) async {
    if (!_supported) return;

    try {
      final db = await _open();

      await db.insert(
        'cache_entries',
        {
          'cache_key': key,
          'body': body,
          'saved_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {
      // فشل الحفظ المحلي مش لازم يوقف التطبيق
    }
  }

  static Future<CacheEntry?> get(String key) async {
    if (!_supported) return null;

    try {
      final db = await _open();

      final rows = await db.query(
        'cache_entries',
        where: 'cache_key = ?',
        whereArgs: [key],
        limit: 1,
      );

      if (rows.isEmpty) return null;

      return CacheEntry(
        body: rows.first['body'] as String,
        savedAt: DateTime.fromMillisecondsSinceEpoch(
          rows.first['saved_at'] as int,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  /// بيمسح نسخ السيرفر بس (العمليات المعلّقة بتفضل)
  static Future<void> clear() async {
    if (!_supported) return;

    try {
      final db = await _open();
      await db.delete('cache_entries');
    } catch (_) {}
  }

  // ------------------------------------------------------------------ طابور العمليات

  static Future<int> insertOp(PendingOp op) async {
    final db = await _open();
    return db.insert('pending_ops', op.toRow());
  }

  static Future<List<PendingOp>> listOps() async {
    if (!_supported) return [];

    final db = await _open();
    final rows = await db.query('pending_ops', orderBy: 'op_id ASC');

    return rows.map(PendingOp.fromRow).toList();
  }

  static Future<void> updateOp(PendingOp op) async {
    final db = await _open();

    await db.update(
      'pending_ops',
      op.toRow(),
      where: 'op_id = ?',
      whereArgs: [op.id],
    );
  }

  static Future<void> deleteOp(int id) async {
    final db = await _open();
    await db.delete('pending_ops', where: 'op_id = ?', whereArgs: [id]);
  }

  /// بيمسح كل حاجة (النسخ والعمليات المعلّقة)
  static Future<void> clearAll() async {
    if (!_supported) return;

    try {
      final db = await _open();
      await db.delete('cache_entries');
      await db.delete('pending_ops');
    } catch (_) {}
  }
}
