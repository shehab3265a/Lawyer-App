import 'package:flutter/material.dart';

import '../data/local_cache.dart';
import '../data/sync_service.dart';
import '../theme/app_theme.dart';

/// شريط الحالة اللي بيظهر في أول الشاشات:
/// - غير متصل (بيانات محفوظة)
/// - تغييرات في انتظار الرفع
/// - تغييرات رفضها الخادم (للمراجعة)
class OfflineBanner extends StatelessWidget {
  /// الشاشة بتعرض بيانات محفوظة (السيرفر مش متاح)
  final bool isOffline;
  final DateTime? savedAt;

  /// الشاشة دي بتسمح بالتعديل بدون نت (بنفعّلها شاشة شاشة)
  final bool canEditOffline;

  const OfflineBanner({
    super.key,
    this.isOffline = true,
    this.savedAt,
    this.canEditOffline = false,
  });

  String _when() {
    final date = savedAt;
    if (date == null) return '';

    String two(int n) => n.toString().padLeft(2, '0');

    return ' (آخر تحديث ${two(date.day)}/${two(date.month)} '
        '${two(date.hour)}:${two(date.minute)})';
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: SyncService.status,
      builder: (context, sync, _) {
        final boxes = <Widget>[];

        if (isOffline || sync.pending > 0 || sync.syncing) {
          boxes.add(_buildInfoBox(sync));
        }

        if (sync.failed > 0) {
          boxes.add(_buildFailedBox(context, sync));
        }

        if (boxes.isEmpty) return const SizedBox.shrink();

        return Column(children: boxes);
      },
    );
  }

  Widget _buildInfoBox(SyncStatus sync) {
    String text;

    if (sync.syncing) {
      text = 'جاري رفع التغييرات للخادم...';
    } else if (isOffline) {
      text = 'غير متصل بالخادم. تعرض آخر بيانات محفوظة${_when()}.';

      if (sync.pending > 0) {
        text += ' فيه ${sync.pending} تغيير في انتظار الرفع لما الاتصال يرجع.';
      } else if (canEditOffline) {
        text += ' أي تغيير هتعمله هيتحفظ على الجهاز وهيتبعت لما الاتصال يرجع.';
      } else {
        text += ' الإضافة والتعديل والحذف تحتاج اتصالًا.';
      }
    } else {
      text = '${sync.pending} تغيير في انتظار الرفع للخادم.';
    }

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          sync.syncing
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  isOffline ? Icons.cloud_off_outlined : Icons.cloud_upload_outlined,
                  color: AppColors.primary,
                ),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
          if (sync.pending > 0 && !sync.syncing)
            TextButton(
              onPressed: () {
                SyncService.sync(force: true);
              },
              child: const Text('ارفع الآن'),
            ),
        ],
      ),
    );
  }

  Widget _buildFailedBox(BuildContext context, SyncStatus sync) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: AppColors.danger),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${sync.failed} تغيير رفضه الخادم ولم يتم رفعه.',
              style: const TextStyle(fontSize: 13),
            ),
          ),
          TextButton(
            onPressed: () => showSyncIssuesDialog(context),
            child: const Text('مراجعة'),
          ),
        ],
      ),
    );
  }
}

/// نافذة بتعرض التغييرات اللي الخادم رفضها، مع إعادة المحاولة أو التجاهل.
Future<void> showSyncIssuesDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const _SyncIssuesDialog(),
  );
}

class _SyncIssuesDialog extends StatefulWidget {
  const _SyncIssuesDialog();

  @override
  State<_SyncIssuesDialog> createState() => _SyncIssuesDialogState();
}

class _SyncIssuesDialogState extends State<_SyncIssuesDialog> {
  List<PendingOp> _ops = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ops = await SyncService.failedOps();

    if (!mounted) return;

    setState(() {
      _ops = ops;
      _loading = false;
    });
  }

  String _entityLabel(String entity) {
    switch (entity) {
      case 'clients':
        return 'عميل';
      case 'cases':
        return 'قضية';
      default:
        return 'موعد';
    }
  }

  String _actionLabel(String action) {
    switch (action) {
      case 'create':
        return 'إضافة';
      case 'update':
        return 'تعديل';
      default:
        return 'حذف';
    }
  }

  String _title(PendingOp op) {
    final name = op.payload['fullName'] ??
        op.payload['title'] ??
        op.payload['description'] ??
        '';

    final label = '${_actionLabel(op.action)} ${_entityLabel(op.entity)}';

    return name.toString().isEmpty ? label : '$label: $name';
  }

  Future<void> _retry(PendingOp op) async {
    await SyncService.retry(op.id!);
    await _load();
  }

  Future<void> _discard(PendingOp op) async {
    await SyncService.discard(op.id!);
    await _load();
  }

  Future<void> _retryAll() async {
    await SyncService.retryAllFailed();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('تغييرات لم تُرفع'),
        content: SizedBox(
          width: double.maxFinite,
          child: _loading
              ? const SizedBox(
                  height: 80,
                  child: Center(child: CircularProgressIndicator()),
                )
              : _ops.isEmpty
                  ? const Text('لا توجد تغييرات مرفوضة.')
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: _ops.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final op = _ops[index];

                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(_title(op)),
                          subtitle: Text(
                            op.error ?? 'رفض الخادم العملية',
                            style: const TextStyle(color: AppColors.danger),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                onPressed: () => _retry(op),
                                icon: const Icon(Icons.refresh),
                                tooltip: 'إعادة المحاولة',
                              ),
                              IconButton(
                                onPressed: () => _discard(op),
                                icon: const Icon(Icons.delete_outline),
                                tooltip: 'تجاهل',
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
        actions: [
          if (_ops.length > 1)
            TextButton(
              onPressed: _retryAll,
              child: const Text('إعادة المحاولة للكل'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }
}
