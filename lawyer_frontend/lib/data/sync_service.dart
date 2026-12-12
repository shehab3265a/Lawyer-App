import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import 'local_cache.dart';

/// حالة المزامنة (بيعرضها الشريط في الشاشات).
class SyncStatus {
  final int pending;
  final int failed;
  final bool syncing;

  const SyncStatus({this.pending = 0, this.failed = 0, this.syncing = false});
}

/// قفل بسيط: بيمنع تداخل المزامنة مع إضافة عمليات جديدة للطابور.
class SyncMutex {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _tail;

    _tail = completer.future.then((_) {}, onError: (_) {});

    previous.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });

    return completer.future;
  }
}

class _SendResult {
  final bool ok;
  final bool network;
  final String? error;
  final int? createdId;

  const _SendResult.ok({this.createdId})
      : ok = true,
        network = false,
        error = null;

  const _SendResult.network()
      : ok = false,
        network = true,
        error = null,
        createdId = null;

  const _SendResult.failed(String message)
      : ok = false,
        network = false,
        error = message,
        createdId = null;
}

/// بيرفع العمليات المعلّقة للسيرفر بالترتيب.
class SyncService {
  static final ValueNotifier<SyncStatus> status =
      ValueNotifier(const SyncStatus());

  /// بيزيد كل ما البيانات تتغير (محليًا أو بعد مزامنة)، والشاشات بتسمعه وتحدّث نفسها.
  static final ValueNotifier<int> dataVersion = ValueNotifier(0);

  static final SyncMutex mutex = SyncMutex();

  static bool _syncing = false;
  static DateTime? _lastNetworkFailure;

  static const Duration _requestTimeout = Duration(seconds: 6);
  static const Duration _offlineShortcut = Duration(seconds: 20);

  // لو الاتصال فشل من أقل من 20 ثانية، بنفترض إننا لسه أوفلاين وما نستناش timeout.
  static bool get _recentlyOffline {
    final failure = _lastNetworkFailure;
    if (failure == null) return false;
    return DateTime.now().difference(failure) < _offlineShortcut;
  }

  static void markOffline() {
    _lastNetworkFailure = DateTime.now();
  }

  static void markOnline() {
    _lastNetworkFailure = null;
  }

  static void notifyDataChanged() {
    dataVersion.value++;
  }

  static Future<void> refreshStatus() async {
    final ops = await LocalCache.listOps();

    status.value = SyncStatus(
      pending: ops.where((op) => op.isPending).length,
      failed: ops.where((op) => op.isFailed).length,
      syncing: _syncing,
    );
  }

  static Future<bool> hasPending() async {
    final ops = await LocalCache.listOps();
    return ops.any((op) => op.isPending);
  }

  /// بيرفع لو فيه عمليات معلّقة بس.
  static Future<void> syncIfNeeded({bool force = false}) async {
    if (!await hasPending()) return;
    await sync(force: force);
  }

  /// force: يحاول حتى لو الاتصال فشل من شوية.
  static Future<void> sync({bool force = false}) {
    return mutex.run(() => _syncLocked(force));
  }

  static Future<void> _syncLocked(bool force) async {
    if (!force && _recentlyOffline) return;

    _syncing = true;
    await refreshStatus();

    var changed = false;

    try {
      final attempted = <int>{};

      while (true) {
        final ops = await LocalCache.listOps();

        PendingOp? next;
        for (final op in ops) {
          if (op.isPending && !attempted.contains(op.id)) {
            next = op;
            break;
          }
        }

        if (next == null) break;

        attempted.add(next.id!);

        final result = await _send(next);

        if (result.network) {
          markOffline();
          break;
        }

        markOnline();
        changed = true;

        if (result.ok) {
          final createdId = result.createdId;

          if (next.action == 'create' && createdId != null) {
            await _replaceTempId(next.targetId, createdId);
          }

          await LocalCache.deleteOp(next.id!);
        } else {
          await LocalCache.updateOp(
            next.copyWith(status: 'failed', error: result.error),
          );
        }
      }
    } finally {
      _syncing = false;
      await refreshStatus();
    }

    if (changed) notifyDataChanged();
  }

  // بعد ما سجل اتعمل على السيرفر، بنبدّل معرّفه المؤقت بالحقيقي في العمليات اللي بعده
  static Future<void> _replaceTempId(int tempId, int realId) async {
    final ops = await LocalCache.listOps();

    for (final op in ops) {
      var changed = false;
      var targetId = op.targetId;

      if (op.action != 'create' && targetId == tempId) {
        targetId = realId;
        changed = true;
      }

      final params = Map<String, dynamic>.from(op.params);

      params.updateAll((key, value) {
        if (value is num && value.toInt() == tempId) {
          changed = true;
          return realId;
        }
        return value;
      });

      if (changed) {
        await LocalCache.updateOp(op.copyWith(targetId: targetId, params: params));
      }
    }
  }

  static Future<_SendResult> _send(PendingOp op) async {
    // عملية مرتبطة بسجل لسه ما اترفعش (غالبًا رفعه فشل)
    final hasUnsyncedReference =
        op.params.values.any((value) => value is num && value < 0) ||
            (op.action != 'create' && op.targetId < 0);

    if (hasUnsyncedReference) {
      return const _SendResult.failed(
        'مرتبطة بسجل لم يُرفع للخادم (ربما فشل رفعه). راجع التغييرات الأخرى.',
      );
    }

    final base = AppConfig.baseUrl;

    final query = {
      for (final entry in op.params.entries) entry.key: entry.value.toString(),
    };

    final path = op.action == 'create'
        ? '$base/${op.entity}'
        : '$base/${op.entity}/${op.targetId}';

    final uri = Uri.parse(path).replace(
      queryParameters: query.isEmpty ? null : query,
    );

    final headers = {'Content-Type': 'application/json'};

    http.Response response;

    try {
      if (op.action == 'create') {
        response = await http
            .post(uri, headers: headers, body: jsonEncode(op.payload))
            .timeout(_requestTimeout);
      } else if (op.action == 'update') {
        response = await http
            .put(uri, headers: headers, body: jsonEncode(op.payload))
            .timeout(_requestTimeout);
      } else {
        response = await http.delete(uri).timeout(_requestTimeout);
      }
    } catch (_) {
      return const _SendResult.network();
    }

    final code = response.statusCode;

    // السيرفر/البوابة مش متاحة دلوقتي: نعتبره مفيش اتصال ونحاول بعدين
    if (code == 502 || code == 503 || code == 504) {
      return const _SendResult.network();
    }

    if (op.action == 'create' && (code == 200 || code == 201)) {
      int? createdId;

      try {
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        createdId = (data['id'] as num?)?.toInt();
      } catch (_) {}

      return _SendResult.ok(createdId: createdId);
    }

    if (op.action == 'update' && (code == 200 || code == 204)) {
      return const _SendResult.ok();
    }

    // 404 في الحذف يعني السجل اتحذف قبل كده، وده المطلوب
    if (op.action == 'delete' && (code == 200 || code == 204 || code == 404)) {
      return const _SendResult.ok();
    }

    return _SendResult.failed(
      _errorMessage(code, utf8.decode(response.bodyBytes, allowMalformed: true)),
    );
  }

  static String _errorMessage(int code, String body) {
    var message = '';

    try {
      final data = jsonDecode(body);

      if (data is Map && data['message'] != null) {
        message = data['message'].toString();
      } else if (data is Map && data.isNotEmpty) {
        return 'بيانات غير صالحة';
      }
    } catch (_) {}

    switch (message) {
      case 'Case number already exists':
        return 'رقم القضية مسجل بالفعل';
      case 'Operation not allowed: the record is linked to other data':
        return 'لا يمكن الحذف لأن السجل مرتبط ببيانات أخرى. احذف السجلات المرتبطة أولًا.';
      case 'Client not found':
        return 'العميل غير موجود';
      case 'Case not found':
        return 'القضية غير موجودة';
      case 'Lawyer not found':
        return 'المحامي غير موجود';
      case 'Appointment not found':
        return 'الموعد غير موجود';
    }

    if (message.isNotEmpty) return message;

    return 'رفض الخادم العملية ($code)';
  }

  // ------------------------------------------------------------ مراجعة الأخطاء

  static Future<List<PendingOp>> failedOps() async {
    final ops = await LocalCache.listOps();
    return ops.where((op) => op.isFailed).toList();
  }

  /// إعادة محاولة عملية فشلت
  static Future<void> retry(int id) async {
    await mutex.run(() async {
      final ops = await LocalCache.listOps();

      for (final op in ops) {
        if (op.id == id && op.isFailed) {
          await LocalCache.updateOp(op.copyWith(status: 'pending', clearError: true));
        }
      }
    });

    await refreshStatus();
    await sync(force: true);
  }

  static Future<void> retryAllFailed() async {
    await mutex.run(() async {
      final ops = await LocalCache.listOps();

      for (final op in ops) {
        if (op.isFailed) {
          await LocalCache.updateOp(op.copyWith(status: 'pending', clearError: true));
        }
      }
    });

    await refreshStatus();
    await sync(force: true);
  }

  /// تجاهل عملية فشلت (بتتمسح من الطابور)
  static Future<void> discard(int id) async {
    await mutex.run(() async {
      await LocalCache.deleteOp(id);
    });

    await refreshStatus();
    notifyDataChanged();
  }
}
