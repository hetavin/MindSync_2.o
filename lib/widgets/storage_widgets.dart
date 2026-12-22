import 'package:flutter/material.dart';

import '../engine/models.dart';
import '../services/mindsync_api.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import 'mindsync_widgets.dart';

/// "512 B", "25.0 GB". A null or negative size reads "unknown".
String formatByteSize(int? bytes) {
  if (bytes == null || bytes < 0) return 'unknown';
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(1)} ${units[unit]}';
}

/// One drive of a computer, as the "drives" op reports it. A size is null when Windows did not give it.
class DriveStorage {
  const DriveStorage({
    required this.letter,
    this.label = '',
    this.totalBytes,
    this.freeBytes,
  });

  /// Reads one entry of the "drives" reply. A missing or non-numeric size becomes null.
  factory DriveStorage.fromJson(Map<dynamic, dynamic> json) => DriveStorage(
        letter: '${json['letter'] ?? ''}',
        label: '${json['label'] ?? ''}',
        totalBytes: _sizeOf(json['total']),
        freeBytes: _sizeOf(json['free']),
      );

  final String letter;
  final String label;
  final int? totalBytes;
  final int? freeBytes;

  static int? _sizeOf(Object? value) => value is num ? value.toInt() : null;

  /// True when the total and the free space are both known and the drive has a size.
  bool get sizeKnown => (totalBytes ?? 0) > 0 && freeBytes != null;

  /// The share of the drive in use, from 0 to 1. Null when the size is not known.
  double? get usedFraction {
    if (!sizeKnown) return null;
    final used = (totalBytes! - freeBytes!) / totalBytes!;
    return used.clamp(0.0, 1.0).toDouble();
  }

  /// "Local Disk (C:)", or "Drive C:" when the drive has no label.
  String get title {
    final short = letter.replaceAll(RegExp(r'[\\/]+$'), '');
    return label.isEmpty ? 'Drive $short' : '$label ($short)';
  }
}

/// One drive: its name, a usage bar and "X GB free of Y GB". A drive whose size is unknown has no bar.
class DriveStorageRow extends StatelessWidget {
  const DriveStorageRow({super.key, required this.drive});

  final DriveStorage drive;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final used = drive.usedFraction;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.storage_rounded, size: 18, color: c.blue),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                drive.title,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.label),
              ),
            ),
            if (used != null)
              Text(
                '${(used * 100).round()}% used',
                style: TextStyle(fontSize: 12, color: c.secondaryLabel),
              ),
          ],
        ),
        if (used != null) ...[
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: used,
              minHeight: 6,
              backgroundColor: c.fill,
              color: used >= 0.9 ? c.orange : c.blue,
            ),
          ),
        ],
        const SizedBox(height: 5),
        Text(
          _sizeLine(drive),
          style: TextStyle(fontSize: 12, color: c.secondaryLabel),
        ),
      ],
    );
  }

  static String _sizeLine(DriveStorage drive) {
    final total = drive.totalBytes;
    if (total == null || total <= 0) return 'Size unknown';
    final free = drive.freeBytes;
    if (free == null) return 'Total ${formatByteSize(total)} · free space unknown';
    return '${formatByteSize(free)} free of ${formatByteSize(total)}';
  }
}

/// The drives of one computer, shown as a section under its card on the devices screen.
/// The drives are asked for when the section is first shown, and again on Refresh.
/// An offline computer is not asked; the section says it is offline.
/// Give the section a key that changes with [DeviceInfo.online], so it asks once when the computer comes online.
class ComputerStorageSection extends StatefulWidget {
  const ComputerStorageSection({super.key, required this.store, required this.device});

  final MindSyncStore store;
  final DeviceInfo device;

  @override
  State<ComputerStorageSection> createState() => _ComputerStorageSectionState();
}

class _ComputerStorageSectionState extends State<ComputerStorageSection> {
  List<DriveStorage>? _drives;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.device.online) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final reply = await widget.store.remoteFiles(deviceId: widget.device.id, op: 'drives');
      final raw = reply['drives'];
      _drives = [
        for (final item in raw is List ? raw : const <Object?>[])
          if (item is Map) DriveStorage.fromJson(item),
      ];
    } on ApiException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = 'Could not read the drives. Check your internet connection.';
    }
    if (!mounted) return;
    setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final online = widget.device.online;
    return MindSyncCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Storage',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.secondaryLabel),
                ),
              ),
              if (online)
                IconButton(
                  tooltip: 'Refresh drives',
                  visualDensity: VisualDensity.compact,
                  onPressed: _loading ? null : _load,
                  icon: _loading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(Icons.refresh_rounded, size: 18, color: c.blue),
                ),
            ],
          ),
          const SizedBox(height: 6),
          ..._body(c),
        ],
      ),
    );
  }

  List<Widget> _body(MindSyncColors c) {
    if (!widget.device.online) {
      return [
        Text(
          '${widget.device.name} is offline. Its drives show when it is back online.',
          style: TextStyle(fontSize: 13, color: c.secondaryLabel, height: 1.35),
        ),
      ];
    }
    if (_error != null) {
      return [
        Text(_error!, style: TextStyle(fontSize: 13, color: c.red, height: 1.35)),
      ];
    }
    final drives = _drives;
    if (drives == null) {
      return [Text('Reading drives...', style: TextStyle(fontSize: 13, color: c.secondaryLabel))];
    }
    if (drives.isEmpty) {
      return [
        Text('No drives were found on this computer.',
            style: TextStyle(fontSize: 13, color: c.secondaryLabel)),
      ];
    }
    return [
      for (var i = 0; i < drives.length; i++) ...[
        if (i > 0) Divider(height: 18, color: c.divider),
        DriveStorageRow(drive: drives[i]),
      ],
    ];
  }
}
