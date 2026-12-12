import 'data_repository.dart';
import 'local_cache.dart';
import 'sync_service.dart';

enum SubmitStatus {
  /// اتنفّذت على السيرفر
  synced,

  /// اتحفظت على الجهاز وهتتبعت لما الاتصال يرجع
  queued,

  /// السيرفر (أو القواعد المحلية) رفضها
  rejected,
}

class SubmitResult {
  final SubmitStatus status;
  final String? message;

  const SubmitResult(this.status, [this.message]);

  bool get isRejected => status == SubmitStatus.rejected;
}

class _Enqueued {
  final int? opId;
  final String? rejection;
  final bool localOnly;

  const _Enqueued.queued(int id)
      : opId = id,
        rejection = null,
        localOnly = false;

  const _Enqueued.rejected(String message)
      : opId = null,
        rejection = message,
        localOnly = false;

  const _Enqueued.local()
      : opId = null,
        rejection = null,
        localOnly = true;
}

/// الشاشات بتكتب (إضافة/تعديل/حذف) من هنا.
/// كل عملية بتتسجّل في الطابور المحلي وبتتبعت للسيرفر فورًا لو فيه اتصال،
/// ولو مفيش بتفضل في الطابور وبتتبعت بعدين.
class DataStore {
  // ------------------------------------------------------------ العملاء
  static Future<SubmitResult> createClient(Map<String, dynamic> payload) {
    return _submit(entity: 'clients', action: 'create', payload: payload);
  }

  static Future<SubmitResult> updateClient(
    int id,
    Map<String, dynamic> payload,
  ) {
    return _submit(
      entity: 'clients',
      action: 'update',
      targetId: id,
      payload: payload,
    );
  }

  static Future<SubmitResult> deleteClient(int id) {
    return _submit(entity: 'clients', action: 'delete', targetId: id);
  }

  // ------------------------------------------------------------ القضايا
  static Future<SubmitResult> createCase(
    Map<String, dynamic> payload, {
    required int clientId,
    required int lawyerId,
  }) {
    return _submit(
      entity: 'cases',
      action: 'create',
      payload: payload,
      params: {'clientId': clientId, 'lawyerId': lawyerId},
    );
  }

  static Future<SubmitResult> updateCase(
    int id,
    Map<String, dynamic> payload, {
    required int clientId,
    required int lawyerId,
  }) {
    return _submit(
      entity: 'cases',
      action: 'update',
      targetId: id,
      payload: payload,
      params: {'clientId': clientId, 'lawyerId': lawyerId},
    );
  }

  static Future<SubmitResult> deleteCase(int id) {
    return _submit(entity: 'cases', action: 'delete', targetId: id);
  }

  // ------------------------------------------------------------ المواعيد
  static Future<SubmitResult> createAppointment(
    Map<String, dynamic> payload, {
    required int caseId,
  }) {
    return _submit(
      entity: 'appointments',
      action: 'create',
      payload: payload,
      params: {'caseId': caseId},
    );
  }

  static Future<SubmitResult> updateAppointment(
    int id,
    Map<String, dynamic> payload, {
    required int caseId,
  }) {
    return _submit(
      entity: 'appointments',
      action: 'update',
      targetId: id,
      payload: payload,
      params: {'caseId': caseId},
    );
  }

  static Future<SubmitResult> deleteAppointment(int id) {
    return _submit(entity: 'appointments', action: 'delete', targetId: id);
  }

  // ------------------------------------------------------------ الداخلي

  static Future<SubmitResult> _submit({
    required String entity,
    required String action,
    int? targetId,
    Map<String, dynamic> payload = const {},
    Map<String, dynamic> params = const {},
  }) async {
    // 1) تسجيل العملية في الطابور (بقفل عشان ما تتداخلش مع مزامنة شغالة)
    final enqueued = await SyncService.mutex.run(
      () => _enqueue(
        entity: entity,
        action: action,
        targetId: targetId,
        payload: payload,
        params: params,
      ),
    );

    final rejection = enqueued.rejection;

    if (rejection != null) {
      return SubmitResult(SubmitStatus.rejected, rejection);
    }

    // حذف سجل لسه ما اترفعش: اتعالج محليًا بالكامل
    if (enqueued.localOnly) {
      await SyncService.refreshStatus();
      SyncService.notifyDataChanged();
      return const SubmitResult(SubmitStatus.synced);
    }

    // 2) محاولة الرفع فورًا
    await SyncService.refreshStatus();
    await SyncService.sync();

    // 3) نعرف النتيجة من حالة العملية بعد المزامنة
    final ops = await LocalCache.listOps();

    PendingOp? mine;
    for (final op in ops) {
      if (op.id == enqueued.opId) {
        mine = op;
        break;
      }
    }

    SubmitResult result;

    if (mine == null) {
      result = const SubmitResult(SubmitStatus.synced);
    } else if (mine.isFailed) {
      // الرفض الفوري بنعرضه للمستخدم وبنشيل العملية (مش بنسيبها في الطابور)
      await LocalCache.deleteOp(mine.id!);
      result = SubmitResult(
        SubmitStatus.rejected,
        mine.error ?? 'رفض الخادم العملية',
      );
    } else {
      result = const SubmitResult(SubmitStatus.queued);
    }

    await SyncService.refreshStatus();
    SyncService.notifyDataChanged();

    return result;
  }

  static int _lastTempId = 0;

  // معرّف مؤقت سالب للسجل الجديد لحد ما يترفع
  static int _newTempId() {
    var id = -DateTime.now().microsecondsSinceEpoch;

    if (_lastTempId != 0 && id >= _lastTempId) {
      id = _lastTempId - 1;
    }

    _lastTempId = id;
    return id;
  }

  static PendingOp? _findOp(
    List<PendingOp> ops,
    String entity,
    String action,
    int targetId,
  ) {
    for (final op in ops) {
      if (op.isPending &&
          op.entity == entity &&
          op.action == action &&
          op.targetId == targetId) {
        return op;
      }
    }
    return null;
  }

  static Future<_Enqueued> _enqueue({
    required String entity,
    required String action,
    required int? targetId,
    required Map<String, dynamic> payload,
    required Map<String, dynamic> params,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;

    if (action == 'delete') {
      final rejection = await _checkDeleteAllowed(entity, targetId!);
      if (rejection != null) return _Enqueued.rejected(rejection);
    }

    final ops = await LocalCache.listOps();

    if (action == 'create') {
      final id = await LocalCache.insertOp(
        PendingOp(
          entity: entity,
          action: 'create',
          targetId: _newTempId(),
          payload: payload,
          params: params,
          createdAt: now,
        ),
      );

      return _Enqueued.queued(id);
    }

    final target = targetId!;

    if (action == 'update') {
      // تعديل سجل لسه ما اترفعش: بندمجه في عملية الإنشاء
      if (target < 0) {
        final create = _findOp(ops, entity, 'create', target);

        if (create == null) {
          return const _Enqueued.rejected('تعذر التعديل. حدّث الصفحة وحاول مرة أخرى.');
        }

        await LocalCache.updateOp(
          create.copyWith(
            payload: {...create.payload, ...payload},
            params: {...create.params, ...params},
          ),
        );

        return _Enqueued.queued(create.id!);
      }

      if (_findOp(ops, entity, 'delete', target) != null) {
        return const _Enqueued.rejected('السجل ده اتحذف بالفعل.');
      }

      final existing = _findOp(ops, entity, 'update', target);

      if (existing != null) {
        await LocalCache.updateOp(
          existing.copyWith(
            payload: {...existing.payload, ...payload},
            params: {...existing.params, ...params},
          ),
        );

        return _Enqueued.queued(existing.id!);
      }

      final id = await LocalCache.insertOp(
        PendingOp(
          entity: entity,
          action: 'update',
          targetId: target,
          payload: payload,
          params: params,
          createdAt: now,
        ),
      );

      return _Enqueued.queued(id);
    }

    // delete
    if (target < 0) {
      // سجل اتعمل أوفلاين وما اترفعش: نشيل عملية إنشائه ونخلص
      final create = _findOp(ops, entity, 'create', target);

      if (create != null) {
        await LocalCache.deleteOp(create.id!);
      }

      return const _Enqueued.local();
    }

    // أي تعديلات معلّقة على السجل ده ملهاش لازمة بعد الحذف
    for (final op in ops) {
      if (op.isPending &&
          op.entity == entity &&
          op.action == 'update' &&
          op.targetId == target &&
          op.id != null) {
        await LocalCache.deleteOp(op.id!);
      }
    }

    final existingDelete = _findOp(ops, entity, 'delete', target);

    if (existingDelete != null) {
      return const _Enqueued.local();
    }

    final id = await LocalCache.insertOp(
      PendingOp(
        entity: entity,
        action: 'delete',
        targetId: target,
        createdAt: now,
      ),
    );

    return _Enqueued.queued(id);
  }

  // نفس قواعد السيرفر (Foreign Key) لكن محليًا، عشان الرفض يبقى فوري وهو أوفلاين
  static Future<String?> _checkDeleteAllowed(String entity, int id) async {
    if (entity == 'clients') {
      final cases = await DataRepository.localView('cases');

      final used = cases.any((item) {
        final client = item['client'];
        return client is Map && (client['id'] as num?)?.toInt() == id;
      });

      if (used) {
        return 'لا يمكن حذف العميل لأن لديه قضايا مرتبطة. احذف قضاياه أولًا.';
      }
    }

    if (entity == 'cases') {
      final appointments = await DataRepository.localView('appointments');

      final used = appointments.any((item) {
        final legalCase = item['legalCase'];
        return legalCase is Map && (legalCase['id'] as num?)?.toInt() == id;
      });

      if (used) {
        return 'لا يمكن حذف القضية لأن لها مواعيد مرتبطة. احذف مواعيدها أولًا.';
      }
    }

    return null;
  }
}
