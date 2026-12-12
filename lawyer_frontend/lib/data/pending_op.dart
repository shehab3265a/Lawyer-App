import 'dart:convert';

/// عملية (إضافة / تعديل / حذف) اتعملت محليًا وبتستنى الرفع للسيرفر.
class PendingOp {
  /// رقم العملية في الطابور المحلي
  final int? id;

  /// clients | cases | appointments
  final String entity;

  /// create | update | delete
  final String action;

  /// create: معرّف مؤقت (سالب) للسجل الجديد.
  /// update/delete: رقم السجل.
  final int targetId;

  /// بيانات الطلب (body)
  final Map<String, dynamic> payload;

  /// متغيرات الـ URL (زي clientId و lawyerId و caseId)
  final Map<String, dynamic> params;

  /// pending | failed
  final String status;
  final String? error;
  final int createdAt;

  const PendingOp({
    this.id,
    required this.entity,
    required this.action,
    required this.targetId,
    this.payload = const {},
    this.params = const {},
    this.status = 'pending',
    this.error,
    required this.createdAt,
  });

  bool get isPending => status == 'pending';
  bool get isFailed => status == 'failed';

  PendingOp copyWith({
    int? id,
    int? targetId,
    Map<String, dynamic>? payload,
    Map<String, dynamic>? params,
    String? status,
    String? error,
    bool clearError = false,
  }) {
    return PendingOp(
      id: id ?? this.id,
      entity: entity,
      action: action,
      targetId: targetId ?? this.targetId,
      payload: payload ?? this.payload,
      params: params ?? this.params,
      status: status ?? this.status,
      error: clearError ? null : (error ?? this.error),
      createdAt: createdAt,
    );
  }

  Map<String, Object?> toRow() {
    return {
      if (id != null) 'op_id': id,
      'entity': entity,
      'action': action,
      'target_id': targetId,
      'payload': jsonEncode(payload),
      'params': jsonEncode(params),
      'status': status,
      'error': error,
      'created_at': createdAt,
    };
  }

  factory PendingOp.fromRow(Map<String, Object?> row) {
    return PendingOp(
      id: row['op_id'] as int?,
      entity: row['entity'] as String,
      action: row['action'] as String,
      targetId: row['target_id'] as int,
      payload: Map<String, dynamic>.from(
        jsonDecode(row['payload'] as String) as Map,
      ),
      params: Map<String, dynamic>.from(
        jsonDecode(row['params'] as String) as Map,
      ),
      status: row['status'] as String,
      error: row['error'] as String?,
      createdAt: row['created_at'] as int,
    );
  }
}
