import 'package:flutter/material.dart';
import '../widgets/flow_popup.dart';
import '../engine/models.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/mindsync_widgets.dart';

/// Desktop Files Tab (Screen 43)
class DesktopFilesScreen extends StatefulWidget {
  const DesktopFilesScreen({super.key, required this.store});

  final MindSyncStore store;

  @override
  State<DesktopFilesScreen> createState() => _DesktopFilesScreenState();
}

class _DesktopFilesScreenState extends State<DesktopFilesScreen> {
  String _sourceId = '';
  String _destId = '';
  List<String> _path = ['Documents'];
  final Set<String> _selectedIds = {};

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;

    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        if (store.devices.isEmpty) {
          return Scaffold(
            backgroundColor: c.scaffoldBg,
            body: const Center(child: EmptyStateText('No devices yet.')),
          );
        }
        final source = store.devices.firstWhere(
          (d) => d.id == _sourceId,
          orElse: () => store.devices.first,
        );
        final dest = store.devices.firstWhere(
          (d) => d.id == _destId,
          orElse: () => store.devices.last,
        );
        final entries = store.getFilesForDevice(source.id, _path);
        final selectedFiles =
            entries.where((e) => _selectedIds.contains(e.id)).toList();
        final totalBytes =
            selectedFiles.fold<int>(0, (sum, e) => sum + e.sizeBytes);

        return Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Files',
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  color: c.label,
                  letterSpacing: -0.6,
                ),
              ),
              const SizedBox(height: 16),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Left column: live file browser
                    Expanded(
                      flex: 13,
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                _DeviceDropdownPill(
                                  device: source,
                                  devices: store.devices,
                                  onChanged: (id) {
                                    setState(() {
                                      _sourceId = id;
                                      _selectedIds.clear();
                                    });
                                  },
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: GestureDetector(
                                    onTap: () {
                                      if (_path.length > 1) {
                                        setState(() {
                                          _path = ['Documents'];
                                        });
                                      }
                                    },
                                    child: Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(
                                            text: _path.first,
                                            style: TextStyle(
                                              color: c.blue,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          if (_path.length > 1) ...[
                                            TextSpan(
                                              text: '  >  ${_path[1]}',
                                              style: TextStyle(
                                                color: c.label,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                                StatusPill(
                                  text: source.online ? 'Live' : 'Offline',
                                  tone: source.online
                                      ? StatusTone.green
                                      : StatusTone.neutral,
                                  icon: source.online ? Icons.check_rounded : null,
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            if (!source.online)
                              MindSyncCard(
                                padding: const EdgeInsets.all(28),
                                child: Center(
                                  child: Column(
                                    children: [
                                      Icon(Icons.computer_rounded,
                                          size: 38, color: c.secondaryLabel),
                                      const SizedBox(height: 10),
                                      Text(
                                        '${source.name} is offline',
                                        style: TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w700,
                                          color: c.label,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Nothing is stored on the server, so there is no old list to show.',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: c.secondaryLabel,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              MindSyncCard(
                                child: Column(
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      child: Row(
                                        children: [
                                          const SizedBox(width: 30),
                                          Expanded(
                                            flex: 5,
                                            child: Text('Name',
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: c.secondaryLabel)),
                                          ),
                                          Expanded(
                                            flex: 2,
                                            child: Text('Size',
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: c.secondaryLabel)),
                                          ),
                                          Expanded(
                                            flex: 2,
                                            child: Text('Modified',
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: c.secondaryLabel)),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Divider(height: 1, color: c.divider),
                                    if (entries.isEmpty)
                                      const EmptyStateText('No files yet.')
                                    else
                                      ...List.generate(entries.length, (i) {
                                      final item = entries[i];
                                      final sel = _selectedIds.contains(item.id);
                                      return Column(
                                        children: [
                                          if (i > 0)
                                            Divider(height: 1, color: c.divider),
                                          InkWell(
                                            onTap: () {
                                              if (item.isFolder) {
                                                setState(() {
                                                  _path = ['Documents'];
                                                });
                                              } else {
                                                setState(() {
                                                  if (sel) {
                                                    _selectedIds.remove(item.id);
                                                  } else {
                                                    _selectedIds.add(item.id);
                                                  }
                                                });
                                              }
                                            },
                                            child: Container(
                                              color: sel
                                                  ? c.blueSelected
                                                  : Colors.transparent,
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 14,
                                                vertical: 11,
                                              ),
                                              child: Row(
                                                children: [
                                                  if (item.isFolder)
                                                    Icon(Icons.folder_outlined,
                                                        size: 20, color: c.blue)
                                                  else
                                                    Icon(
                                                      sel
                                                          ? Icons.check_circle_rounded
                                                          : Icons
                                                              .radio_button_unchecked_rounded,
                                                      size: 20,
                                                      color: sel
                                                          ? c.blue
                                                          : c.border,
                                                    ),
                                                  const SizedBox(width: 12),
                                                  Expanded(
                                                    flex: 5,
                                                    child: Text(
                                                      item.name,
                                                      style: TextStyle(
                                                        fontSize: 14,
                                                        fontWeight: sel
                                                            ? FontWeight.w600
                                                            : FontWeight.w500,
                                                        color: c.label,
                                                      ),
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                  Expanded(
                                                    flex: 2,
                                                    child: Text(
                                                      item.metaText
                                                          .split(' · ')
                                                          .first,
                                                      style: TextStyle(
                                                        fontSize: 13,
                                                        color: c.secondaryLabel,
                                                      ),
                                                    ),
                                                  ),
                                                  Expanded(
                                                    flex: 2,
                                                    child: Text(
                                                      item.dateLabel,
                                                      style: TextStyle(
                                                        fontSize: 13,
                                                        color: c.secondaryLabel,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      );
                                    }),
                                  ],
                                ),
                              ),
                            const SizedBox(height: 12),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    '${selectedFiles.length} files selected · ${_formatBytes(totalBytes)}',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      color: c.secondaryLabel,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Flexible(
                                  child: PrimaryButton(
                                    expanded: false,
                                    height: 40,
                                    icon: Icons.arrow_upward_rounded,
                                    label: 'Send to ${dest.name}',
                                    onPressed: selectedFiles.isEmpty || !dest.online
                                        ? null
                                        : () {
                                            store.startFileTransfers(
                                              files: selectedFiles,
                                              sourceDeviceName: source.name,
                                              destDeviceName: dest.name,
                                            );
                                          },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            PrivacyNoteRow(
                              text:
                                  'Listed live from ${source.name}, only in folders allowed there. Nothing is stored on the server.',
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 22),
                    // Right column: destination & transfers
                    Expanded(
                      flex: 8,
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                _DeviceDropdownPill(
                                  device: dest,
                                  devices: store.devices
                                      .where((d) => d.id != source.id)
                                      .toList(),
                                  onChanged: (id) => setState(() => _destId = id),
                                ),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    'Received files',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                      color: c.secondaryLabel,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            GestureDetector(
                              onTap: selectedFiles.isEmpty || !dest.online
                                  ? null
                                  : () {
                                      store.startFileTransfers(
                                        files: selectedFiles,
                                        sourceDeviceName: source.name,
                                        destDeviceName: dest.name,
                                      );
                                    },
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 26,
                                ),
                                decoration: BoxDecoration(
                                  color: c.surface,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: c.border,
                                    width: 1.1,
                                  ),
                                ),
                                child: Column(
                                  children: [
                                    Icon(Icons.arrow_downward_rounded,
                                        color: c.blue, size: 22),
                                    const SizedBox(height: 8),
                                    Text(
                                      'Drop files here to send them to ${dest.name}',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: c.label,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'They go to Received files. Nothing is opened or overwritten.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: c.secondaryLabel,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            MindSyncCard(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Transfers',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: c.secondaryLabel,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  if (store.transfers.isEmpty)
                                    Text(
                                      'No active transfers.',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: c.secondaryLabel,
                                      ),
                                    )
                                  else
                                    ...List.generate(store.transfers.length, (i) {
                                      final t = store.transfers[i];
                                      return Column(
                                        children: [
                                          if (i > 0)
                                            Divider(height: 18, color: c.divider),
                                          _TransferRow(job: t),
                                        ],
                                      );
                                    }),
                                ],
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'If a device goes offline, a transfer waits up to 10 minutes, then stops.',
                              style: TextStyle(
                                fontSize: 12,
                                color: c.secondaryLabel,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DeviceDropdownPill extends StatelessWidget {
  const _DeviceDropdownPill({
    required this.device,
    required this.devices,
    required this.onChanged,
  });

  final DeviceInfo device;
  final List<DeviceInfo> devices;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return PopupMenuButton<String>(
      onSelected: onChanged,
      itemBuilder: (_) => devices
          .map((d) => PopupMenuItem(
                value: d.id,
                child: Text('${d.name} (${d.online ? "online" : "offline"})'),
              ))
          .toList(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.divider),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: device.online ? c.green : c.tertiaryLabel,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              device.name,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: c.label,
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.keyboard_arrow_down_rounded,
                size: 17, color: c.secondaryLabel),
          ],
        ),
      ),
    );
  }
}

class _TransferRow extends StatelessWidget {
  const _TransferRow({required this.job});

  final FileTransferJob job;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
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
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.label,
                    ),
                  ),
                  Text(
                    'To ${job.destDeviceName} · ${job.transferredLabel}',
                    style: TextStyle(fontSize: 12, color: c.secondaryLabel),
                  ),
                ],
              ),
            ),
            if (job.completed)
              CircleAvatar(
                radius: 11,
                backgroundColor: c.greenSoft,
                child: Icon(Icons.check_rounded, size: 14, color: c.green),
              )
            else
              Text(
                '${(job.progress * 100).round()}%',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: c.secondaryLabel,
                ),
              ),
          ],
        ),
        if (!job.completed) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: job.progress,
              minHeight: 4,
              backgroundColor: c.fill,
              color: c.blue,
            ),
          ),
        ],
      ],
    );
  }
}

/// Screen 23: Phone Browse files
class BrowseFilesScreen extends StatefulWidget {
  const BrowseFilesScreen({
    super.key,
    required this.store,
    required this.deviceId,
  });

  final MindSyncStore store;
  final String deviceId;

  @override
  State<BrowseFilesScreen> createState() => _BrowseFilesScreenState();
}

class _BrowseFilesScreenState extends State<BrowseFilesScreen> {
  final Set<String> _selectedIds = {};

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;
    final device = store.devices.firstWhere((d) => d.id == widget.deviceId);
    final entries = store.getFilesForDevice(device.id, ['Documents']);
    final selectedFiles =
        entries.where((e) => _selectedIds.contains(e.id)).toList();

    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        BackHeader(
                          backLabel: 'Files',
                          onBack: () => closeFlow(context),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              device.name,
                              style: TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.w700,
                                color: c.label,
                                letterSpacing: -0.6,
                              ),
                            ),
                            const StatusPill(
                              text: 'Live',
                              tone: StatusTone.green,
                              icon: Icons.check_rounded,
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: 'Documents',
                                style: TextStyle(
                                  color: c.blue,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        MindSyncCard(
                          child: Column(
                            children: entries.isEmpty
                                ? const <Widget>[EmptyStateText('No files yet.')]
                                : List<Widget>.generate(entries.length, (i) {
                              final item = entries[i];
                              final sel = _selectedIds.contains(item.id);
                              return Column(
                                children: [
                                  if (i > 0) Divider(height: 1, color: c.divider),
                                  InkWell(
                                    onTap: item.isFolder
                                        ? null
                                        : () {
                                            setState(() {
                                              if (sel) {
                                                _selectedIds.remove(item.id);
                                              } else {
                                                _selectedIds.add(item.id);
                                              }
                                            });
                                          },
                                    child: Container(
                                      color: sel
                                          ? c.blueSelected
                                          : Colors.transparent,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 12,
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            item.isFolder
                                                ? Icons.folder_outlined
                                                : Icons.description_outlined,
                                            color: item.isFolder
                                                ? c.blue
                                                : c.secondaryLabel,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  item.name,
                                                  style: TextStyle(
                                                    fontSize: 14.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: c.label,
                                                  ),
                                                ),
                                                Text(
                                                  item.metaText,
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color: c.secondaryLabel,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          if (item.isFolder)
                                            Icon(Icons.chevron_right_rounded,
                                                color: c.secondaryLabel)
                                          else
                                            Icon(
                                              sel
                                                  ? Icons.check_circle_rounded
                                                  : Icons
                                                      .radio_button_unchecked_rounded,
                                              color: sel ? c.blue : c.border,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            }),
                          ),
                        ),
                        const SizedBox(height: 12),
                        PrivacyNoteRow(
                          text:
                              'Listed live from ${device.name}, only in folders allowed there. Nothing is stored on the server.',
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: Column(
                    children: [
                      Text(
                        '${selectedFiles.length} files selected',
                        style: TextStyle(fontSize: 13, color: c.secondaryLabel),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: PrimaryButton(
                              icon: Icons.arrow_upward_rounded,
                              label: 'Send to...',
                              height: 44,
                              onPressed: selectedFiles.isEmpty
                                  ? null
                                  : () {
                                      openFlow<void>(context, (_) => SendFilesToScreen( store: store, sourceDevice: device, files: selectedFiles, ));
                                    },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: SecondaryButton(
                              icon: Icons.arrow_downward_rounded,
                              label: 'Download',
                              height: 44,
                              onPressed: selectedFiles.isEmpty
                                  ? null
                                  : () {
                                      store.startFileTransfers(
                                        files: selectedFiles,
                                        sourceDeviceName: device.name,
                                        destDeviceName: 'This phone',
                                      );
                                      openFlow<void>(context, (_) => TransferProgressScreen( store: store, sourceName: device.name, destName: 'This phone', ));
                                    },
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Screen 24: Send files to
class SendFilesToScreen extends StatefulWidget {
  const SendFilesToScreen({
    super.key,
    required this.store,
    required this.sourceDevice,
    required this.files,
  });

  final MindSyncStore store;
  final DeviceInfo sourceDevice;
  final List<FileEntry> files;

  @override
  State<SendFilesToScreen> createState() => _SendFilesToScreenState();
}

class _SendFilesToScreenState extends State<SendFilesToScreen> {
  String _destId = '';

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final candidates = widget.store.devices
        .where((d) => d.id != widget.sourceDevice.id)
        .toList();
    final totalBytes = widget.files.fold<int>(0, (s, f) => s + f.sizeBytes);

    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BackHeader(
                    backLabel: 'Back',
                    title: 'Send ${widget.files.length} files',
                    onBack: () => closeFlow(context),
                  ),
                  const SizedBox(height: 16),
                  MindSyncCard(
                    padding: const EdgeInsets.all(14),
                    child: SizedBox(
                      width: double.infinity,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'From ${widget.sourceDevice.name}',
                            style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                          ),
                          const SizedBox(height: 4),
                          ...widget.files.map((f) => Text(
                                f.name,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              )),
                          const SizedBox(height: 4),
                          Text(
                            '${widget.files.length} files · ${_formatBytes(totalBytes)}',
                            style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('SEND TO', uppercase: true),
                  if (candidates.isEmpty)
                    const EmptyStateText('No other devices to send to.')
                  else
                    ...candidates.map((d) {
                    final active = d.id == _destId;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: MindSyncCard(
                        onTap: d.online
                            ? () => setState(() => _destId = d.id)
                            : null,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        borderColor: active ? c.blue : null,
                        borderWidth: active ? 1.5 : 0.8,
                        child: Opacity(
                          opacity: d.online ? 1 : 0.55,
                          child: Row(
                            children: [
                              Icon(
                                active
                                    ? Icons.check_circle_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                color: active ? c.blue : c.tertiaryLabel,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      d.name,
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        color: c.label,
                                      ),
                                    ),
                                    Text(
                                      d.isPhone
                                          ? 'Goes to Received files'
                                          : (d.online
                                              ? '${d.platformLabel} · online'
                                              : "Offline. It can't receive files now."),
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: c.secondaryLabel,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 8),
                  const PrivacyNoteRow(
                    icon: Icons.shield_outlined,
                    text:
                        'They land in the Received files folder. Nothing is opened, run or overwritten.',
                  ),
                  const SizedBox(height: 8),
                  PrivacyNoteRow(
                    text:
                        'Scrambled on ${widget.sourceDevice.name} and opened only on the other device. The server just passes it along.',
                  ),
                  const Spacer(),
                  PrimaryButton(
                    icon: Icons.lock_outline_rounded,
                    label: 'Unlock to send',
                    onPressed: () {
                      final matches =
                          candidates.where((d) => d.id == _destId).toList();
                      if (matches.isEmpty) return;
                      final dest = matches.first;
                      widget.store.startFileTransfers(
                        files: widget.files,
                        sourceDeviceName: widget.sourceDevice.name,
                        destDeviceName: dest.name,
                      );
                      Navigator.of(context).pushReplacement(
                        MaterialPageRoute(
                          builder: (_) => TransferProgressScreen(
                            store: widget.store,
                            sourceName: widget.sourceDevice.name,
                            destName: dest.name,
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: () => closeFlow(context),
                      child: Text('Cancel', style: TextStyle(color: c.blue)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Screen 25: Transfer progress
class TransferProgressScreen extends StatelessWidget {
  const TransferProgressScreen({
    super.key,
    required this.store,
    required this.sourceName,
    required this.destName,
  });

  final MindSyncStore store;
  final String sourceName;
  final String destName;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: c.scaffoldBg,
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BackHeader(
                        backLabel: 'Hide',
                        title: 'Sending to $destName',
                        subtitle: 'From $sourceName',
                        onBack: () => closeFlow(context),
                      ),
                      const SizedBox(height: 18),
                      MindSyncCard(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          children: List.generate(store.transfers.length, (i) {
                            return Column(
                              children: [
                                if (i > 0) Divider(height: 18, color: c.divider),
                                _TransferRow(job: store.transfers[i]),
                              ],
                            );
                          }),
                        ),
                      ),
                      const SizedBox(height: 12),
                      MindSyncCard(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.access_time_rounded,
                                size: 17, color: c.secondaryLabel),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'If a device goes offline, the transfer waits up to 10 minutes and carries on from where it stopped. After that it stops.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: c.secondaryLabel,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      DestructiveSoftButton(
                        icon: Icons.stop_rounded,
                        label: 'Cancel transfer',
                        onPressed: () {
                          store.cancelActiveTransfers();
                          closeFlow(context);
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Screen 26: Files device offline
class FilesOfflineScreen extends StatelessWidget {
  const FilesOfflineScreen({
    super.key,
    required this.store,
    required this.device,
  });

  final MindSyncStore store;
  final DeviceInfo device;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  BackHeader(
                    backLabel: 'Files',
                    onBack: () => closeFlow(context),
                  ),
                  const Spacer(),
                  CircleAvatar(
                    radius: 34,
                    backgroundColor: c.fill,
                    child: Icon(Icons.computer_rounded,
                        size: 30, color: c.secondaryLabel),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    '${device.name} is offline',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: c.label,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    "Its files can't be checked until it is back online. Nothing is stored on the server, so there is no old list to show.",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: c.secondaryLabel,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 14),
                  StatusPill(
                    text: device.lastSeen,
                    tone: StatusTone.neutral,
                    icon: Icons.access_time_rounded,
                  ),
                  const Spacer(),
                  PrimaryButton(
                    label: 'Try again',
                    onPressed: () {
                      closeFlow(context);
                    },
                  ),
                  const SizedBox(height: 10),
                  SecondaryButton(
                    label: 'Check another device',
                    onPressed: () => closeFlow(context),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).round()} KB';
  }
  return '$bytes B';
}
