import 'package:flutter/material.dart';

import '../services/mindsync_api.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/flow_popup.dart';
import '../widgets/mindsync_widgets.dart';

/// Browses the drives and shared folders of one of this account's computers.
/// Only folders the user shared on that computer appear.
class RemoteFilesScreen extends StatefulWidget {
  const RemoteFilesScreen({super.key, required this.store, required this.deviceId});

  final MindSyncStore store;
  final String deviceId;

  @override
  State<RemoteFilesScreen> createState() => _RemoteFilesScreenState();
}

class _RemoteFilesScreenState extends State<RemoteFilesScreen> {
  /// Empty means the list of drives. Otherwise a Windows path such as C:\Users\me\Documents.
  String _path = '';
  bool _loading = true;
  String? _error;
  bool _truncated = false;
  List<Map<String, dynamic>> _drives = const [];
  List<Map<String, dynamic>> _entries = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  String get _computerName {
    for (final d in widget.store.devices) {
      if (d.id == widget.deviceId) return d.name;
    }
    return 'Computer';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (_path.isEmpty) {
        final reply = await widget.store.remoteFiles(deviceId: widget.deviceId, op: 'drives');
        _drives = _maps(reply['drives']);
        _entries = const [];
        _truncated = false;
      } else {
        final reply = await widget.store.remoteFiles(
          deviceId: widget.deviceId,
          op: 'list',
          path: _path,
        );
        _entries = _maps(reply['entries']);
        _truncated = reply['truncated'] == true;
        _drives = const [];
      }
    } on ApiException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = 'Could not reach the MindSync server. Check your internet connection.';
    }
    if (!mounted) return;
    setState(() => _loading = false);
  }

  static List<Map<String, dynamic>> _maps(Object? value) =>
      value is List ? value.whereType<Map<String, dynamic>>().toList() : const [];

  void _open(String path) {
    setState(() => _path = path);
    _load();
  }

  /// One level up: C:\Users\me -> C:\Users -> C:\ -> the drives list.
  static String parentOf(String path) {
    if (path.length <= 3) return '';
    final trimmed = path.endsWith(r'\') ? path.substring(0, path.length - 1) : path;
    final cut = trimmed.lastIndexOf(r'\');
    if (cut < 0) return '';
    final parent = trimmed.substring(0, cut);
    if (parent.length == 2 && parent.endsWith(':')) return '$parent\\';
    return parent;
  }

  void _back() {
    if (_path.isEmpty) {
      closeFlow(context);
    } else {
      _open(parentOf(_path));
    }
  }

  static String formatBytes(int? bytes) {
    if (bytes == null) return '-';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final text = unit == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
    return '$text ${units[unit]}';
  }

  static String formatDate(String iso) {
    final when = DateTime.tryParse(iso)?.toLocal();
    if (when == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${when.year}-${two(when.month)}-${two(when.day)} ${two(when.hour)}:${two(when.minute)}';
  }

  void _showFile(Map<String, dynamic> entry) {
    final path = _path.endsWith(r'\') ? '$_path${entry['name']}' : '$_path\\${entry['name']}';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(entry['name'] as String),
        content: SelectableText(
          'Location: $path\n'
          'Size: ${formatBytes(entry['size'] as int?)}\n'
          'Modified: ${formatDate(entry['modified'] as String? ?? '')}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  void _explainNotShared(Map<String, dynamic> drive) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(
      content: Text(
        'Nothing on this drive is shared yet. Share a folder on it from MindSync on the computer.',
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: BackHeader(
                    backLabel: 'Back',
                    title: _computerName,
                    subtitle: _path.isEmpty ? 'Drives' : _path,
                    onBack: _back,
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: _loading ? null : _load,
                  icon: Icon(Icons.refresh_rounded, color: c.blue),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(child: _buildBody(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final c = context.msColors;
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return ListView(
        children: [
          MindSyncCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const StatusPill(
                  text: 'Not available',
                  tone: StatusTone.orange,
                  icon: Icons.info_outline_rounded,
                ),
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(fontSize: 14, color: c.label, height: 1.35),
                ),
                const SizedBox(height: 14),
                PrimaryButton(label: 'Try again', onPressed: _load),
              ],
            ),
          ),
        ],
      );
    }
    if (_path.isEmpty) {
      if (_drives.isEmpty) {
        return Center(
          child: Text('No drives were found on this computer.',
              style: TextStyle(color: c.secondaryLabel)),
        );
      }
      return ListView(
        children: [
          for (final drive in _drives) ...[
            _DriveCard(
              drive: drive,
              onOpen: drive['browsable'] == true
                  ? () => _open(drive['letter'] as String)
                  : () => _explainNotShared(drive),
            ),
            const SizedBox(height: 10),
          ],
        ],
      );
    }
    if (_entries.isEmpty) {
      return Center(
        child: Text('Nothing shared in this folder.',
            style: TextStyle(color: c.secondaryLabel)),
      );
    }
    return ListView(
      children: [
        MindSyncCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < _entries.length; i++) ...[
                _entryRow(context, _entries[i]),
                if (i < _entries.length - 1) Divider(height: 1, color: c.divider),
              ],
            ],
          ),
        ),
        if (_truncated)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              'Only the first 1000 items are shown.',
              style: TextStyle(fontSize: 12, color: c.secondaryLabel),
            ),
          ),
      ],
    );
  }

  Widget _entryRow(BuildContext context, Map<String, dynamic> entry) {
    final c = context.msColors;
    final isDir = entry['is_dir'] == true;
    final name = entry['name'] as String? ?? '';
    final subtitle = isDir
        ? 'Folder · ${formatDate(entry['modified'] as String? ?? '')}'
        : '${formatBytes(entry['size'] as int?)} · ${formatDate(entry['modified'] as String? ?? '')}';
    return ListTile(
      leading: Icon(
        isDir ? Icons.folder_rounded : Icons.insert_drive_file_outlined,
        color: isDir ? c.blue : c.secondaryLabel,
      ),
      title: Text(name, style: TextStyle(color: c.label)),
      subtitle: Text(subtitle, style: TextStyle(color: c.secondaryLabel, fontSize: 12)),
      trailing: isDir ? Icon(Icons.chevron_right_rounded, color: c.secondaryLabel) : null,
      onTap: isDir
          ? () => _open(_path.endsWith(r'\') ? '$_path$name' : '$_path\\$name')
          : () => _showFile(entry),
    );
  }
}

class _DriveCard extends StatelessWidget {
  const _DriveCard({required this.drive, required this.onOpen});

  final Map<String, dynamic> drive;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final letter = drive['letter'] as String? ?? '';
    final label = (drive['label'] as String?) ?? '';
    final total = drive['total'] is num ? (drive['total'] as num).toInt() : null;
    final free = drive['free'] is num ? (drive['free'] as num).toInt() : null;
    final browsable = drive['browsable'] == true;
    final used = (total != null && free != null && total > 0) ? (total - free) / total : null;
    return MindSyncCard(
      onTap: onOpen,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.storage_rounded, color: c.blue),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label.isEmpty ? 'Drive $letter' : '$label ($letter)',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.label),
                ),
              ),
              if (!browsable)
                const StatusPill(text: 'Not shared', tone: StatusTone.neutral, compact: true),
            ],
          ),
          if (total != null) ...[
            const SizedBox(height: 10),
            if (used != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(value: used.clamp(0.0, 1.0), minHeight: 6),
              ),
            const SizedBox(height: 6),
            Text(
              free == null
                  ? 'Total ${_RemoteFilesScreenState.formatBytes(total)}'
                  : '${_RemoteFilesScreenState.formatBytes(free)} free of '
                      '${_RemoteFilesScreenState.formatBytes(total)}',
              style: TextStyle(fontSize: 12, color: c.secondaryLabel),
            ),
          ],
        ],
      ),
    );
  }
}
