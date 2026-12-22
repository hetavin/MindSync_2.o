import 'package:flutter/material.dart';
import '../widgets/flow_popup.dart';
import '../engine/models.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/mindsync_widgets.dart';
import '../widgets/storage_widgets.dart';
import 'files_screen.dart';
import 'remote_files_screen.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({
    super.key,
    required this.store,
    this.initialSubTab = 0,
    this.initialSelectThisComputer = false,
  });

  final MindSyncStore store;
  final int initialSubTab;
  final bool initialSelectThisComputer;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  late int _phoneSubTab;
  String? _selectedDesktopDeviceId;

  @override
  void initState() {
    super.initState();
    _phoneSubTab = widget.initialSubTab;
    if (widget.initialSelectThisComputer) {
      _selectedDesktopDeviceId = null;
    }
    // Load the account's devices from the server each time this screen opens.
    widget.store.syncDevices();
  }

  @override
  void didUpdateWidget(covariant DevicesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSelectThisComputer &&
        !oldWidget.initialSelectThisComputer) {
      _selectedDesktopDeviceId = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.of(context).size.width >= 760;
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        return isDesktop ? _buildDesktop(context) : _buildPhone(context);
      },
    );
  }

  Widget _buildPhone(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Devices',
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  color: c.label,
                  letterSpacing: -0.6,
                ),
              ),
              GestureDetector(
                onTap: () {
                  openFlow<void>(context, (_) => AddDeviceScreen(store: store));
                },
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: c.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: c.divider, width: 0.8),
                  ),
                  child: Icon(Icons.add_rounded, color: c.label, size: 20),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SegmentedPillBar(
            items: const ['Devices', 'Files'],
            selectedIndex: _phoneSubTab,
            onChanged: (i) => setState(() => _phoneSubTab = i),
          ),
          _PendingDevicesPanel(store: store),
          const SizedBox(height: 12),
          if (_phoneSubTab == 0) ...[
            Text(
              'Only devices signed in to ${store.userEmail} appear here.',
              style: TextStyle(fontSize: 13, color: c.secondaryLabel),
            ),
            const SizedBox(height: 12),
            if (store.devices.isEmpty)
              const EmptyStateText('No devices yet.')
            else
              ...store.devices.map((d) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _PhoneDeviceCard(
                        device: d,
                        onTap: () {
                          if (d.isThisDevice && d.kind == DeviceKind.windows) {
                            openFlow<void>(context, (_) => Scaffold( backgroundColor: c.scaffoldBg, body: SafeArea( child: SingleChildScrollView( padding: const EdgeInsets.all(20), child: Column( crossAxisAlignment: CrossAxisAlignment.start, children: [ BackHeader( backLabel: 'Devices', onBack: () => closeFlow(context), ), const SizedBox(height: 8), RemoteCommandsComputerPanel(store: store), ], ), ), ), ));
                          } else {
                            openFlow<void>(context, (_) => DeviceDetailScreen( store: store, deviceId: d.id, ));
                          }
                        },
                      ),
                      if (!d.isPhone)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: ComputerStorageSection(
                            key: ValueKey('storage-${d.id}-${d.online}'),
                            store: store,
                            device: d,
                          ),
                        ),
                    ],
                  ),
                )),
          ] else ...[
            Text(
              'See which files are on a device, or move them between devices. Only devices that are online can be checked.',
              style: TextStyle(fontSize: 13, color: c.secondaryLabel, height: 1.35),
            ),
            const SizedBox(height: 12),
            if (store.devices.isEmpty)
              const EmptyStateText('No devices yet.')
            else
              ..._orderedDevicesForFiles(store.devices).map((d) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _PhoneFilesDeviceCard(
                    device: d,
                    onBrowse: () {
                      if (!d.online) {
                        openFlow<void>(context, (_) => FilesOfflineScreen( store: store, device: d, ));
                      } else {
                        openFlow<void>(context, (_) => RemoteFilesScreen(store: store, deviceId: d.id));
                      }
                    },
                  ),
                )),
          ],
        ],
      ),
    );
  }

  List<DeviceInfo> _orderedDevicesForFiles(List<DeviceInfo> all) {
    return List<DeviceInfo>.of(all);
  }

  /// The chosen device, else this computer (when asked for), else the first device.
  /// Null when no devices are signed in.
  DeviceInfo? _selectedDesktop(List<DeviceInfo> all) {
    final wanted = _selectedDesktopDeviceId;
    if (wanted != null) {
      for (final d in all) {
        if (d.id == wanted) return d;
      }
    }
    if (widget.initialSelectThisComputer) {
      for (final d in all) {
        if (d.isThisDevice) return d;
      }
    }
    return all.isEmpty ? null : all.first;
  }

  Widget _buildDesktop(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;
    final selected = _selectedDesktop(store.devices);
    if (selected == null) {
      return const Padding(
        padding: EdgeInsets.all(28),
        child: EmptyStateText('No devices yet.'),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                selected.isThisDevice
                    ? 'Remote commands on this computer'
                    : 'Devices',
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  color: c.label,
                  letterSpacing: -0.6,
                ),
              ),
              if (selected.isThisDevice)
                GestureDetector(
                  onTap: () {
                    store.shareWholeComputer = !store.shareWholeComputer;
                    store.refresh();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      color: c.fill,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      store.shareWholeComputer
                          ? 'Whole computer shared'
                          : 'Only shared folders',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: c.blue,
                      ),
                    ),
                  ),
                ),
              if (selected.isThisDevice)
                GestureDetector(
                  onTap: () {
                    store.pauseAllRemote = !store.pauseAllRemote;
                    store.refresh();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: store.pauseAllRemote ? c.orangeSoft : c.fill,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          store.pauseAllRemote
                              ? Icons.play_arrow_rounded
                              : Icons.pause_rounded,
                          size: 16,
                          color: store.pauseAllRemote ? c.orange : c.blue,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          store.pauseAllRemote
                              ? 'Resume remote commands'
                              : 'Pause all remote commands',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: store.pauseAllRemote ? c.orange : c.blue,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                GestureDetector(
                  onTap: () {
                    openFlow<void>(context, (_) => AddDeviceScreen(store: store));
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: c.fill,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.add_rounded, size: 17, color: c.blue),
                        const SizedBox(width: 6),
                        Text(
                          'Add a device',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: c.blue,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          if (selected.isThisDevice)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${selected.name} · ${selected.platformLabel} · signed in as ${store.userEmail}',
                style: TextStyle(fontSize: 13.5, color: c.secondaryLabel),
              ),
            ),
          const SizedBox(height: 18),
          _PendingDevicesPanel(store: store),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 245,
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: store.devices.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      final d = store.devices[i];
                      final isSel = d.id == selected.id;
                      return MindSyncCard(
                        onTap: () =>
                            setState(() => _selectedDesktopDeviceId = d.id),
                        color: isSel ? c.blueSelected : c.surface,
                        borderColor: isSel ? c.blue : null,
                        borderWidth: isSel ? 1.5 : 0.8,
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            DeviceGlyph(
                              isPhone: d.isPhone,
                              online: d.online,
                              size: 36,
                              highlighted: isSel,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          d.name == 'This phone'
                                              ? 'Phone'
                                              : d.name,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                            color: c.label,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      if (d.isThisDevice)
                                        const StatusPill(
                                          text: 'This device',
                                          tone: StatusTone.neutral,
                                          compact: true,
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      Container(
                                        width: 6.5,
                                        height: 6.5,
                                        decoration: BoxDecoration(
                                          color: d.online
                                              ? c.green
                                              : c.tertiaryLabel,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Expanded(
                                        child: Text(
                                          d.online
                                              ? (d.isThisDevice
                                                  ? 'This computer · online'
                                                  : 'Online')
                                              : 'Offline · ${d.lastSeen}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: c.secondaryLabel,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 22),
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!selected.isPhone) ...[
                          ComputerStorageSection(
                            key: ValueKey('storage-${selected.id}-${selected.online}'),
                            store: store,
                            device: selected,
                          ),
                          const SizedBox(height: 18),
                        ],
                        selected.isThisDevice
                            ? RemoteCommandsComputerPanel(store: store)
                            : DeviceDetailBody(
                                store: store,
                                device: selected,
                                onRemoved: () {
                                  setState(() => _selectedDesktopDeviceId = null);
                                },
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
  }
}

class _PhoneDeviceCard extends StatelessWidget {
  const _PhoneDeviceCard({required this.device, required this.onTap});

  final DeviceInfo device;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final isThisPhone = device.id == 'dev_this_phone';

    Color bannerBg;
    Color bannerFg;
    String bannerText;
    IconData? bannerIcon;
    if (isThisPhone) {
      bannerBg = c.blueSoft;
      bannerFg = c.blue;
      bannerText = 'Sends to your computers';
      bannerIcon = Icons.arrow_upward_rounded;
    } else if (device.acceptsRemoteCommands) {
      bannerBg = c.greenSoft;
      bannerFg = c.isDark ? c.green : const Color(0xFF1A8F3C);
      bannerText = 'Accepts commands from this phone';
      bannerIcon = Icons.check_rounded;
    } else {
      bannerBg = c.surfaceSecondary;
      bannerFg = c.secondaryLabel;
      bannerText = 'Remote commands are off';
      bannerIcon = null;
    }

    return MindSyncCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Row(
            children: [
              DeviceGlyph(isPhone: device.isPhone, online: device.online),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      device.name,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        color: c.label,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isThisPhone
                          ? 'Sends commands and approves steps'
                          : '${device.platformLabel} · ${device.lastSeen}',
                      style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              StatusPill(
                text: isThisPhone
                    ? 'This device'
                    : (device.online ? 'Online' : 'Offline'),
                tone: isThisPhone
                    ? StatusTone.neutral
                    : (device.online ? StatusTone.green : StatusTone.neutral),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: bannerBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                if (bannerIcon != null) ...[
                  Icon(bannerIcon, size: 15, color: bannerFg),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    bannerText,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: bannerFg,
                    ),
                  ),
                ),
                Icon(Icons.chevron_right_rounded, size: 18, color: bannerFg),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PhoneFilesDeviceCard extends StatelessWidget {
  const _PhoneFilesDeviceCard({required this.device, required this.onBrowse});

  final DeviceInfo device;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final isThisPhone = device.id == 'dev_this_phone';
    return MindSyncCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Row(
            children: [
              DeviceGlyph(isPhone: device.isPhone, online: device.online),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      device.name,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        color: c.label,
                      ),
                    ),
                    Text(
                      device.online
                          ? device.allowedFolders.join(', ')
                          : device.lastSeen,
                      style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                    ),
                  ],
                ),
              ),
              StatusPill(
                text: isThisPhone
                    ? 'This device'
                    : (device.online ? 'Online' : 'Offline'),
                tone: isThisPhone
                    ? StatusTone.neutral
                    : (device.online ? StatusTone.green : StatusTone.neutral),
              ),
            ],
          ),
          const SizedBox(height: 12),
          device.online
              ? PrimaryButton(
                  icon: Icons.folder_outlined,
                  label: 'Browse files',
                  height: 40,
                  onPressed: onBrowse,
                )
              : SecondaryButton(
                  label: "Can't check while offline",
                  textColor: c.secondaryLabel,
                  height: 40,
                  onPressed: onBrowse,
                ),
        ],
      ),
    );
  }
}

/// Screen 19: Phone Device Detail
class DeviceDetailScreen extends StatelessWidget {
  const DeviceDetailScreen({
    super.key,
    required this.store,
    required this.deviceId,
  });

  final MindSyncStore store;
  final String deviceId;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final idx = store.devices.indexWhere((d) => d.id == deviceId);
        if (idx == -1) return const SizedBox.shrink();
        final device = store.devices[idx];
        return Scaffold(
          backgroundColor: c.scaffoldBg,
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BackHeader(
                        backLabel: 'Devices',
                        onBack: () => closeFlow(context),
                      ),
                      const SizedBox(height: 8),
                      DeviceDetailBody(
                        store: store,
                        device: device,
                        onRemoved: () => closeFlow(context),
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

class DeviceDetailBody extends StatelessWidget {
  const DeviceDetailBody({
    super.key,
    required this.store,
    required this.device,
    required this.onRemoved,
  });

  final MindSyncStore store;
  final DeviceInfo device;
  final VoidCallback onRemoved;

  void _promptAddAlias(BuildContext context) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add a name'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. work PC'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              store.addAliasToDevice(device.id, ctrl.text);
              Navigator.pop(ctx);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                device.name,
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  color: c.label,
                  letterSpacing: -0.6,
                ),
              ),
            ),
            StatusPill(
              text: device.online ? 'Online' : 'Offline',
              tone: device.online ? StatusTone.green : StatusTone.neutral,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${device.platformLabel} · ${device.lastSeen}',
          style: TextStyle(fontSize: 13.5, color: c.secondaryLabel),
        ),
        const SizedBox(height: 16),
        MindSyncCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.shield_outlined, size: 18, color: c.blue),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Accepts commands from this device',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: c.label,
                      ),
                    ),
                  ),
                  StatusPill(
                    text: device.acceptsRemoteCommands ? 'On' : 'Off',
                    tone: device.acceptsRemoteCommands
                        ? StatusTone.green
                        : StatusTone.neutral,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              PrivacyNoteRow(
                text:
                    'Set on ${device.name}. To change it, open the app on that computer.',
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        MindSyncCard(
          padding: const EdgeInsets.all(14),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Names',
                  style: TextStyle(fontSize: 13, color: c.secondaryLabel),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ...device.aliases.map((a) => Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: c.fill,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            a,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: c.label,
                            ),
                          ),
                        )),
                    GestureDetector(
                      onTap: () => _promptAddAlias(context),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: c.greenSoft,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '+ Add a name',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: c.isDark ? c.green : const Color(0xFF1A8F3C),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        MindSyncCard(
          child: Column(
            children: [
              ListTile(
                leading: Icon(Icons.folder_outlined, color: c.blue),
                title: const Text('Browse files',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(device.allowedFolders.join(', ')),
                trailing: Icon(Icons.chevron_right_rounded, color: c.secondaryLabel),
                onTap: () {
                  openFlow<void>(context, (_) => device.online ? RemoteFilesScreen(store: store, deviceId: device.id) : FilesOfflineScreen(store: store, device: device));
                },
              ),
              Divider(height: 1, color: c.divider),
              ListTile(
                title: const Text('Open apps and files',
                    style: TextStyle(fontWeight: FontWeight.w500)),
                trailing: Text(device.openAppsPolicy,
                    style: TextStyle(color: c.secondaryLabel)),
              ),
              Divider(height: 1, color: c.divider),
              ListTile(
                title: const Text('Delete files',
                    style: TextStyle(fontWeight: FontWeight.w500)),
                trailing: Text(device.deleteFilesPolicy,
                    style: TextStyle(color: c.secondaryLabel)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        DestructiveSoftButton(
          icon: Icons.delete_outline_rounded,
          label: 'Remove this device',
          onPressed: () {
            store.removeDevice(device.id);
            onRemoved();
          },
        ),
      ],
    );
  }
}

/// Screen 42: Remote commands on this computer
class RemoteCommandsComputerPanel extends StatelessWidget {
  const RemoteCommandsComputerPanel({super.key, required this.store});

  final MindSyncStore store;

  void _promptAddFolder(BuildContext context) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add allowed folder'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. Desktop'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              store.addAllowedFolder(ctrl.text);
              Navigator.pop(ctx);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MindSyncCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: c.blueSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.shield_outlined, color: c.blue, size: 19),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Allow remote commands',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: c.label,
                      ),
                    ),
                    Text(
                      'Your other devices can send commands to this computer. They run as you, never as an administrator.',
                      style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              MindSyncSwitch(
                value: store.allowRemoteCommands,
                onChanged: (v) {
                  store.allowRemoteCommands = v;
                  store.refresh();
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, constraints) {
            final twoCol = constraints.maxWidth >= 560;
            final left = _buildWhoCanCommand(context);
            final right = _buildWhatTheyMayDo(context);
            if (!twoCol) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [left, const SizedBox(height: 18), right],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: left),
                const SizedBox(width: 18),
                Expanded(child: right),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildWhoCanCommand(BuildContext context) {
    final c = context.msColors;
    final others = store.devices.where((d) => !d.isThisDevice).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionLabel('Who can command this computer'),
        MindSyncCard(
          child: Column(
            children: [
              if (others.isEmpty)
                const EmptyStateText('No other devices yet.')
              else
                for (final d in others) ...[
                  if (d != others.first) Divider(height: 1, color: c.divider),
                  _ControllerRow(
                    icon: d.isPhone
                        ? Icons.smartphone_rounded
                        : Icons.laptop_mac_rounded,
                    name: d.name,
                    subtitle: d.lastSeen,
                    value: store.controllerAllowSwitches[d.id] ?? false,
                    onChanged: (v) {
                      store.controllerAllowSwitches[d.id] = v;
                      store.refresh();
                    },
                  ),
                ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        const SectionLabel('Recent remote commands'),
        MindSyncCard(
          child: Column(
            children: store.recentRemoteCommands.isEmpty
                ? const <Widget>[EmptyStateText('No remote commands yet.')]
                : List<Widget>.generate(store.recentRemoteCommands.length, (i) {
              final row = store.recentRemoteCommands[i];
              final denied = row['status']!.contains('Denied');
              return Column(
                children: [
                  if (i > 0) Divider(height: 1, color: c.divider),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    child: Row(
                      children: [
                        Text(
                          row['time']!,
                          style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          row['from']!,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: c.label,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            row['cmd']!,
                            style: TextStyle(fontSize: 13, color: c.label),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        StatusPill(
                          text: row['status']!,
                          tone: denied ? StatusTone.red : StatusTone.green,
                          compact: true,
                        ),
                      ],
                    ),
                  ),
                ],
              );
            }),
          ),
        ),
      ],
    );
  }

  Widget _buildWhatTheyMayDo(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionLabel('What they may do'),
        MindSyncCard(
          child: Column(
            children: [
              if (store.allowedComputerFolders.isEmpty)
                const EmptyStateText('No folders allowed yet.')
              else
                ...store.allowedComputerFolders.map((folder) => Column(
                    children: [
                      ListTile(
                        dense: true,
                        leading: Icon(Icons.folder_outlined, color: c.secondaryLabel),
                        title: Text(folder, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text('Read and write'),
                        trailing: const StatusPill(
                          text: 'Allowed',
                          tone: StatusTone.green,
                          compact: true,
                        ),
                      ),
                      Divider(height: 1, color: c.divider),
                    ],
                  )),
              ListTile(
                dense: true,
                leading: Icon(Icons.delete_outline_rounded, color: c.secondaryLabel),
                title: const Text('Delete files', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('Asks you on your phone each time'),
                trailing: const StatusPill(
                  text: 'Ask me',
                  tone: StatusTone.orange,
                  compact: true,
                ),
              ),
              Divider(height: 1, color: c.divider),
              ListTile(
                dense: true,
                leading: Icon(Icons.description_outlined, color: c.secondaryLabel),
                title: const Text('Run scripts', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('Not available to remote commands'),
                trailing: const StatusPill(
                  text: 'Blocked',
                  tone: StatusTone.red,
                  compact: true,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        const PrivacyNoteRow(
          text:
              'These switches only work here. No other device, and not the server, can turn them on for you.',
        ),
        const SizedBox(height: 10),
        SecondaryButton(
          expanded: false,
          icon: Icons.add_rounded,
          label: 'Add a folder',
          height: 38,
          onPressed: () => _promptAddFolder(context),
        ),
        const SizedBox(height: 16),
        const SectionLabel('Files'),
        MindSyncCard(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Let my other devices see file names',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: c.label,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Only in the folders above. Hidden and system files stay hidden.',
                            style: TextStyle(fontSize: 12, color: c.secondaryLabel),
                          ),
                        ],
                      ),
                    ),
                    MindSyncSwitch(
                      value: store.allowFilesSeeNames,
                      onChanged: (v) {
                        store.allowFilesSeeNames = v;
                        store.refresh();
                      },
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: c.divider),
              Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Let my other devices take files from them',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: c.label,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Each transfer still needs approval on the device that sends it.',
                            style: TextStyle(fontSize: 12, color: c.secondaryLabel),
                          ),
                        ],
                      ),
                    ),
                    MindSyncSwitch(
                      value: store.allowFilesTake,
                      onChanged: (v) {
                        store.allowFilesTake = v;
                        store.refresh();
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ControllerRow extends StatelessWidget {
  const _ControllerRow({
    required this.icon,
    required this.name,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String name;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Icon(icon, size: 19, color: c.secondaryLabel),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: c.label,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 12, color: c.secondaryLabel),
                ),
              ],
            ),
          ),
          MindSyncSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

/// Screen 20: Add a device
class AddDeviceScreen extends StatelessWidget {
  const AddDeviceScreen({super.key, required this.store});

  final MindSyncStore store;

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
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BackHeader(
                    backLabel: 'Back',
                    title: 'Add a device',
                    subtitle: 'Use the same account on the new device.',
                    onBack: () => closeFlow(context),
                  ),
                  const SizedBox(height: 18),
                  MindSyncCard(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _NumBadge(n: '1', bg: c.blueSoft, fg: c.blue),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Install the app on the new device.',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                      color: c.label,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: const [
                                      'Windows',
                                      'macOS',
                                      'Linux',
                                      'Android',
                                      'iOS',
                                    ]
                                        .map((p) => StatusPill(
                                              text: p,
                                              tone: StatusTone.neutral,
                                              compact: true,
                                            ))
                                        .toList(),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _NumBadge(n: '2', bg: c.blueSoft, fg: c.blue),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Sign in with this account.',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                      color: c.label,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 9,
                                    ),
                                    decoration: BoxDecoration(
                                      color: c.fill,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.person_outline_rounded,
                                            size: 16, color: c.secondaryLabel),
                                        const SizedBox(width: 8),
                                        Text(
                                          store.userEmail,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                            color: c.label,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        Row(
                          children: [
                            _NumBadge(n: '3', bg: c.blueSoft, fg: c.blue),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Approve it here when it asks.',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  GestureDetector(
                    onTap: () {
                      Navigator.of(context).pushReplacement(
                        MaterialPageRoute(
                          builder: (_) => ApproveNewDeviceScreen(store: store),
                        ),
                      );
                    },
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: c.orangeSoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.access_time_rounded,
                            size: 16,
                            color: c.isDark ? c.orange : const Color(0xFFB25E00),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Waiting for the new device to sign in',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: c.isDark ? c.orange : const Color(0xFFB25E00),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const PrivacyNoteRow(
                    icon: Icons.shield_outlined,
                    text:
                        'Signing in adds the device to your account only. A computer still needs you to switch on remote commands, on that computer.',
                  ),
                  const Spacer(),
                  SecondaryButton(
                    label: 'Cancel',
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

class _NumBadge extends StatelessWidget {
  const _NumBadge({required this.n, required this.bg, required this.fg});
  final String n;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Center(
        child: Text(
          n,
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: fg),
        ),
      ),
    );
  }
}

/// Screen 21: Approve the new device
class ApproveNewDeviceScreen extends StatelessWidget {
  const ApproveNewDeviceScreen({super.key, required this.store});

  final MindSyncStore store;

  static String _platformName(String platform) => switch (platform) {
        'windows' => 'Windows',
        'macos' => 'macOS',
        'linux' => 'Linux',
        'android' => 'Android',
        'ios' => 'iPhone',
        _ => 'Unknown',
      };

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final waiting = store.pendingDevices.isEmpty ? null : store.pendingDevices.first;
    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const StatusPill(
                    text: 'New device',
                    tone: StatusTone.orange,
                    icon: Icons.warning_amber_rounded,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Is this you signing in\non a new device?',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      color: c.label,
                      letterSpacing: -0.6,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 18),
                  MindSyncCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    child: Column(
                      children: [
                        KeyValueRow(label: 'Name', value: waiting?.name ?? 'Nothing waiting'),
                        Divider(height: 1, color: c.divider),
                        KeyValueRow(
                          label: 'Platform',
                          value: waiting == null ? '-' : _platformName(waiting.platform),
                        ),
                        Divider(height: 1, color: c.divider),
                        const KeyValueRow(label: 'Signed in', value: 'Waiting for approval'),
                        Divider(height: 1, color: c.divider),
                        KeyValueRow(label: 'Account', value: store.userEmail),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  const PrivacyNoteRow(
                    icon: Icons.shield_outlined,
                    text:
                        'Approving lets it join your account. It cannot control a computer until you allow it on that computer.',
                  ),
                  const SizedBox(height: 10),
                  const PrivacyNoteRow(
                    text:
                        'Your phone signs the approval with your face or fingerprint.',
                  ),
                  const Spacer(),
                  PrimaryButton(
                    icon: Icons.lock_outline_rounded,
                    label: waiting == null ? 'Nothing to approve' : 'Approve this device',
                    onPressed: waiting == null
                        ? null
                        : () async {
                            final messenger = ScaffoldMessenger.of(context);
                            final error = await store.approvePendingDevice(waiting.id);
                            if (!context.mounted) return;
                            if (error != null) {
                              messenger.showSnackBar(SnackBar(content: Text(error)));
                              return;
                            }
                            closeFlow(context);
                          },
                  ),
                  const SizedBox(height: 10),
                  DestructiveSoftButton(
                    label: 'Not me, sign out everywhere',
                    onPressed: () {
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
  }
}

/// Devices waiting for approval, and a note when the list could not be loaded.
/// A waiting device is not in the device list, so commands cannot reach it until it is approved.
class _PendingDevicesPanel extends StatefulWidget {
  const _PendingDevicesPanel({required this.store});

  final MindSyncStore store;

  @override
  State<_PendingDevicesPanel> createState() => _PendingDevicesPanelState();
}

class _PendingDevicesPanelState extends State<_PendingDevicesPanel> {
  String? _busyId;

  Future<void> _approve(String id) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busyId = id);
    final error = await widget.store.approvePendingDevice(id);
    if (!mounted) return;
    setState(() => _busyId = null);
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;
    final notice = store.devicesNotice;
    final pending = store.pendingDevices;
    if (notice == null && pending.isEmpty) return const SizedBox.shrink();
    // Only an active device can approve another one.
    final canApprove = store.devices.any((d) => d.isThisDevice);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (notice != null) ...[
            MindSyncCard(
              padding: const EdgeInsets.all(12),
              child: Text(
                notice,
                style: TextStyle(fontSize: 13, color: c.label, height: 1.35),
              ),
            ),
            const SizedBox(height: 10),
          ],
          for (final d in pending) ...[
            MindSyncCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        (d.platform == 'android' || d.platform == 'ios')
                            ? Icons.smartphone_rounded
                            : Icons.laptop_mac_rounded,
                        color: c.blue,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          d.id == store.thisDeviceId ? '${d.name} (this device)' : d.name,
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.label),
                        ),
                      ),
                      const StatusPill(
                        text: 'Waiting',
                        tone: StatusTone.orange,
                        compact: true,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (canApprove && d.id != store.thisDeviceId)
                    PrimaryButton(
                      icon: Icons.check_circle_outline_rounded,
                      label: _busyId == d.id ? 'Approving...' : 'Approve ${d.name}',
                      onPressed: _busyId != null ? null : () => _approve(d.id),
                    )
                  else
                    Text(
                      d.id == store.thisDeviceId
                          ? 'Ask a computer that is signed in to this account to approve this device.'
                          : 'Approve it from this computer once it is connected.',
                      style: TextStyle(fontSize: 13, color: c.secondaryLabel, height: 1.35),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }
}
