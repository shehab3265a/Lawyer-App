import 'pending_op.dart';

/// بيطبّق العمليات المعلّقة فوق آخر نسخة من السيرفر،
/// فالمحامي يشوف تغييراته فورًا حتى لو لسه ما اترفعتش.
class OfflineOverlay {
  static int? _id(Map<String, dynamic> item) => (item['id'] as num?)?.toInt();

  static int? _asInt(dynamic value) => value is num ? value.toInt() : null;

  static Map<String, dynamic>? _find(
    List<Map<String, dynamic>> list,
    int id,
  ) {
    for (final item in list) {
      if (_id(item) == id) return item;
    }
    return null;
  }

  /// ops: العمليات المعلّقة (pending) الخاصة بالنوع ده بس، بالترتيب.
  /// clients / cases: بيانات مساعدة لعرض العميل داخل القضية، والقضية داخل الموعد.
  static List<Map<String, dynamic>> apply({
    required String entity,
    required List<Map<String, dynamic>> snapshot,
    required List<PendingOp> ops,
    List<Map<String, dynamic>> clients = const [],
    List<Map<String, dynamic>> cases = const [],
  }) {
    final items =
        snapshot.map((item) => Map<String, dynamic>.from(item)).toList();

    for (final op in ops) {
      if (op.action == 'create') {
        final item = <String, dynamic>{
          ...op.payload,
          'id': op.targetId,
          '_pending': true,
        };
        _attachRelations(entity, item, op.params, clients, cases);
        items.add(item);
      } else if (op.action == 'update') {
        final index = items.indexWhere((item) => _id(item) == op.targetId);
        if (index == -1) continue;

        final item = items[index];
        item.addAll(op.payload);
        item['_pending'] = true;
        _attachRelations(entity, item, op.params, clients, cases);
      } else if (op.action == 'delete') {
        items.removeWhere((item) => _id(item) == op.targetId);
      }
    }

    return items;
  }

  static void _attachRelations(
    String entity,
    Map<String, dynamic> item,
    Map<String, dynamic> params,
    List<Map<String, dynamic>> clients,
    List<Map<String, dynamic>> cases,
  ) {
    if (entity == 'cases') {
      final clientId = _asInt(params['clientId']);

      if (clientId != null) {
        item['client'] =
            _find(clients, clientId) ?? {'id': clientId, 'fullName': ''};
      }

      final lawyerId = _asInt(params['lawyerId']);

      if (lawyerId != null && item['lawyer'] == null) {
        item['lawyer'] = {'id': lawyerId};
      }
    } else if (entity == 'appointments') {
      final caseId = _asInt(params['caseId']);

      if (caseId != null) {
        final legalCase = _find(cases, caseId);

        item['legalCase'] = {
          'id': caseId,
          'caseNumber': legalCase?['caseNumber'],
          'title': legalCase?['title'],
        };
      }
    }
  }
}
