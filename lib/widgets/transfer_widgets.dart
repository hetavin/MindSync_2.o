import 'package:flutter/material.dart';

import '../engine/models.dart';
import '../theme/mindsync_theme.dart';
import 'mindsync_widgets.dart';

/// Where a transfer stands. "Queued" does not exist yet: the store starts every transfer at once.
enum TransferStatus { running, done, failed, cancelled }

/// The status of a job from its flags. A file that was saved is "done" even if a cancel arrived late.
TransferStatus transferStatusOf(FileTransferJob job) {
  if (job.completed) return TransferStatus.done;
  if (job.cancelled) return TransferStatus.cancelled;
  if (job.error != null) return TransferStatus.failed;
  return TransferStatus.running;
}

/// One transfer: its name, status, progress and the actions that fit that status.
/// Cancel shows while running, Retry when failed, and a done job shows where it was saved.
class TransferJobRow extends StatelessWidget {
  const TransferJobRow({super.key, required this.job, this.onCancel, this.onRetry});

  final FileTransferJob job;
  final VoidCallback? onCancel;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final status = transferStatusOf(job);
    final progress = job.progress.clamp(0.0, 1.0).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.description_outlined, size: 19, color: c.secondaryLabel),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    job.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.label),
                  ),
                  Text(
                    'To ${job.destDeviceName} · from ${job.sourceDeviceName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: c.secondaryLabel),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _statusPill(status),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  backgroundColor: c.fill,
                  color: switch (status) {
                    TransferStatus.failed => c.red,
                    TransferStatus.done => c.green,
                    _ => c.blue,
                  },
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              '${(progress * 100).round()}%',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.secondaryLabel),
            ),
          ],
        ),
        ..._footer(c, status),
      ],
    );
  }

  static Widget _statusPill(TransferStatus status) => switch (status) {
        TransferStatus.running => const StatusPill(text: 'Running', tone: StatusTone.blue, compact: true),
        TransferStatus.done => const StatusPill(text: 'Done', tone: StatusTone.green, compact: true),
        TransferStatus.failed => const StatusPill(text: 'Failed', tone: StatusTone.red, compact: true),
        TransferStatus.cancelled => const StatusPill(text: 'Cancelled', tone: StatusTone.neutral, compact: true),
      };

  List<Widget> _footer(MindSyncColors c, TransferStatus status) {
    if (status == TransferStatus.running) {
      return [
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            key: const Key('transfer-cancel'),
            onPressed: onCancel,
            icon: Icon(Icons.stop_rounded, size: 16, color: c.red),
            label: Text('Cancel', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.red)),
          ),
        ),
      ];
    }
    if (status == TransferStatus.failed) {
      return [
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: Text(
                job.error ?? 'The transfer failed.',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: c.red, height: 1.3),
              ),
            ),
            TextButton.icon(
              key: const Key('transfer-retry'),
              onPressed: onRetry,
              icon: Icon(Icons.refresh_rounded, size: 16, color: c.blue),
              label: Text('Retry', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.blue)),
            ),
          ],
        ),
      ];
    }
    if (status == TransferStatus.done && job.savedPath != null) {
      return [
        const SizedBox(height: 4),
        Text(
          'Saved to ${job.savedPath}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, color: c.secondaryLabel, height: 1.3),
        ),
      ];
    }
    if (status == TransferStatus.cancelled) {
      return [
        const SizedBox(height: 4),
        Text('Stopped. Nothing was kept.', style: TextStyle(fontSize: 12, color: c.secondaryLabel)),
      ];
    }
    return const [];
  }
}
