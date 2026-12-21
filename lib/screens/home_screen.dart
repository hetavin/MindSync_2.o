import 'package:flutter/material.dart';
import '../engine/models.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/flow_popup.dart';
import '../widgets/mindsync_widgets.dart';
import 'command_flow_screens.dart';
import 'devices_screen.dart';
import 'runs_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.store,
    required this.onNavigateTab,
    required this.onOpenRemoteSettings,
  });

  final MindSyncStore store;
  final ValueChanged<int> onNavigateTab;
  final VoidCallback onOpenRemoteSettings;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _cmdCtrl = TextEditingController();

  @override
  void dispose() {
    _cmdCtrl.dispose();
    super.dispose();
  }

  void _submitCommand([String? overrideText]) {
    final text = (overrideText ?? _cmdCtrl.text).trim();
    if (text.isEmpty) return;
    _cmdCtrl.clear();
    handleMindSyncCommand(context, widget.store, text);
  }

  void _openRunTap(RunRecord run) {
    if (run.status == RunBadgeStatus.needsYou && run.approval != null) {
      openFlow<void>(
        context,
        (_) => ApprovalScreen(store: widget.store, approval: run.approval!),
      );
      return;
    }
    if (run.status == RunBadgeStatus.answer && run.answer != null) {
      openFlow<void>(
        context,
        (_) => AnswerScreen(
          store: widget.store,
          payload: run.answer!,
          runId: run.runId,
        ),
      );
      return;
    }
    openFlow<void>(
      context,
      (_) => RunDetailScreen(store: widget.store, runId: run.runId),
    );
  }

  void _showDevicePicker() {
    final c = context.msColors;
    showModalBottomSheet(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Run commands on',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: c.label,
                ),
              ),
              const SizedBox(height: 12),
              ...widget.store.devices.map((d) {
                final selected = d.id == widget.store.selectedTargetDeviceId;
                return ListTile(
                  leading: DeviceGlyph(isPhone: d.isPhone, online: d.online),
                  title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${d.platformLabel} · ${d.online ? "online" : "offline"}'),
                  trailing: selected
                      ? Icon(Icons.check_circle_rounded, color: c.blue)
                      : null,
                  onTap: () {
                    widget.store.setSelectedTargetDevice(d.id);
                    Navigator.pop(ctx);
                  },
                );
              }),
            ],
          ),
        );
      },
    );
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
    final target = store.selectedTargetDevice;
    final recent = store.runs.take(3).toList();

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const MindSyncLogoBadge(size: 26, fontSize: 17),
                    GestureDetector(
                      onTap: () => widget.onNavigateTab(2),
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: c.surface,
                          shape: BoxShape.circle,
                          border: Border.all(color: c.divider, width: 0.8),
                        ),
                        child: Icon(Icons.computer_rounded, size: 17, color: c.label),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'What should I do?',
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                    color: c.label,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Commands run on the device you pick.',
                  style: TextStyle(fontSize: 13.5, color: c.secondaryLabel),
                ),
                const SizedBox(height: 14),
                const SectionLabel('Run on'),
                if (target == null)
                  const EmptyStateText('No devices yet.')
                else
                MindSyncCard(
                  onTap: _showDevicePicker,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                  child: Row(
                    children: [
                      DeviceGlyph(isPhone: target.isPhone, online: target.online, size: 36),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              target.name,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: c.label,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: target.online ? c.green : c.tertiaryLabel,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '${target.platformLabel} · ${target.online ? "online" : "offline"}',
                                  style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.keyboard_arrow_down_rounded, color: c.secondaryLabel),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                const SectionLabel('Recent'),
                MindSyncCard(
                  child: Column(
                    children: recent.isEmpty
                        ? const <Widget>[EmptyStateText('No runs yet.')]
                        : List<Widget>.generate(recent.length, (i) {
                      final r = recent[i];
                      return Column(
                        children: [
                          if (i > 0) Divider(height: 1, color: c.divider),
                          _RecentRunRow(run: r, onTap: () => _openRunTap(r)),
                        ],
                      );
                    }),
                  ),
                ),
                const SizedBox(height: 16),
                const SectionLabel('Your devices'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: store.devices
                      .where((d) => !d.isPhone)
                      .map((d) => _DeviceChip(
                            device: d,
                            onTap: () => store.setSelectedTargetDevice(d.id),
                          ))
                      .toList(),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _QuickSuggestionChip(
                      label: 'Lock the screen',
                      onTap: () => _submitCommand('Lock the screen'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Container(
                      height: 46,
                      padding: const EdgeInsets.only(left: 16, right: 6),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: c.divider, width: 0.8),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _cmdCtrl,
                              onSubmitted: (_) => _submitCommand(),
                              decoration: InputDecoration(
                                hintText: 'Type or speak a command',
                                hintStyle: TextStyle(color: c.tertiaryLabel, fontSize: 14),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                filled: false,
                                contentPadding: EdgeInsets.zero,
                                isDense: true,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () {
                              openFlow<void>(
                                context,
                                (_) => ListeningScreen(store: store),
                              );
                            },
                            icon: Icon(Icons.mic_none_rounded, color: c.label, size: 21),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: _submitCommand,
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: c.blue,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 21),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDesktop(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;
    final target = store.selectedTargetDevice;
    final runningNow = store.runs
        .where((r) =>
            r.status == RunBadgeStatus.running ||
            r.status == RunBadgeStatus.needsYou)
        .take(3)
        .toList();
    final recent = store.runs
        .where((r) =>
            r.status != RunBadgeStatus.running &&
            r.status != RunBadgeStatus.needsYou)
        .take(4)
        .toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'What should I do?',
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  color: c.label,
                  letterSpacing: -0.6,
                ),
              ),
              GestureDetector(
                onTap: widget.onOpenRemoteSettings,
                child: StatusPill(
                  text: store.pauseAllRemote
                      ? 'Remote commands paused'
                      : (store.allowRemoteCommands
                          ? 'Remote commands on'
                          : 'Remote commands off'),
                  tone: store.allowRemoteCommands && !store.pauseAllRemote
                      ? StatusTone.green
                      : StatusTone.orange,
                  icon: Icons.shield_outlined,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Container(
            height: 54,
            padding: const EdgeInsets.only(left: 18, right: 8),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: c.divider, width: 0.9),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _cmdCtrl,
                    onSubmitted: (_) => _submitCommand(),
                    style: TextStyle(fontSize: 15, color: c.label),
                    decoration: InputDecoration(
                      hintText: 'Type or speak a command',
                      hintStyle: TextStyle(color: c.tertiaryLabel, fontSize: 15),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: _showDevicePicker,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: c.blueSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.computer_rounded, size: 15, color: c.blue),
                        const SizedBox(width: 6),
                        Text(
                          target == null
                              ? 'No device yet'
                              : 'Run on: ${target.name}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: c.blue,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: c.blue),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: () {
                    openFlow<void>(
                      context,
                      (_) => ListeningScreen(store: store),
                    );
                  },
                  icon: Icon(Icons.mic_none_rounded, color: c.secondaryLabel),
                ),
                const SizedBox(width: 4),
                GestureDetector(
                  onTap: _submitCommand,
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(color: c.blue, shape: BoxShape.circle),
                    child: const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 19),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 13,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (runningNow.isNotEmpty) ...[
                      const SectionLabel('Running now'),
                      MindSyncCard(
                        child: Column(
                          children: List.generate(runningNow.length, (i) {
                            final r = runningNow[i];
                            return Column(
                              children: [
                                if (i > 0) Divider(height: 1, color: c.divider),
                                _DesktopRunningRow(
                                  run: r,
                                  onTap: () => _openRunTap(r),
                                  onStop: () => store.stopRun(r.runId),
                                ),
                              ],
                            );
                          }),
                        ),
                      ),
                      const SizedBox(height: 20),
                    ],
                    const SectionLabel('Recent'),
                    MindSyncCard(
                      child: Column(
                        children: List.generate(recent.length, (i) {
                          final r = recent[i];
                          return Column(
                            children: [
                              if (i > 0) Divider(height: 1, color: c.divider),
                              _RecentRunRow(
                                run: r,
                                onTap: () => _openRunTap(r),
                              ),
                            ],
                          );
                        }),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                flex: 7,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SectionLabel('Your devices'),
                    MindSyncCard(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          if (store.devices.every((d) => d.isThisDevice))
                            const EmptyStateText('No other devices yet.')
                          else
                          ...store.devices
                              .where((d) => !d.isThisDevice)
                              .map((d) => Column(
                                    children: [
                                      ListTile(
                                        contentPadding: EdgeInsets.zero,
                                        dense: true,
                                        leading: DeviceGlyph(
                                          isPhone: d.isPhone,
                                          online: d.online,
                                          size: 36,
                                        ),
                                        title: Text(
                                          d.name == 'This phone' ? 'Phone' : d.name,
                                          style: TextStyle(
                                            fontWeight: FontWeight.w600,
                                            color: c.label,
                                          ),
                                        ),
                                        subtitle: Row(
                                          children: [
                                            Container(
                                              width: 7,
                                              height: 7,
                                              decoration: BoxDecoration(
                                                color: d.online ? c.green : c.tertiaryLabel,
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                            const SizedBox(width: 5),
                                            Text(
                                              d.online ? 'Online' : 'Offline',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: c.secondaryLabel,
                                              ),
                                            ),
                                          ],
                                        ),
                                        onTap: () => widget.onNavigateTab(2),
                                      ),
                                      Divider(height: 1, color: c.divider),
                                    ],
                                  )),
                          const SizedBox(height: 12),
                          SecondaryButton(
                            icon: Icons.add_rounded,
                            label: 'Add a device',
                            height: 40,
                            onPressed: () {
                              openFlow<void>(context, (_) => AddDeviceScreen(store: store));
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RecentRunRow extends StatelessWidget {
  const _RecentRunRow({required this.run, required this.onTap});

  final RunRecord run;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    Widget leadingIcon;
    StatusPill pill;
    switch (run.status) {
      case RunBadgeStatus.done:
        leadingIcon = CircleAvatar(
          radius: 14,
          backgroundColor: c.greenSoft,
          child: Icon(Icons.check_rounded, size: 16, color: c.green),
        );
        pill = const StatusPill(text: 'Done', tone: StatusTone.green, compact: true);
        break;
      case RunBadgeStatus.needsYou:
        leadingIcon = CircleAvatar(
          radius: 14,
          backgroundColor: c.orangeSoft,
          child: Icon(Icons.access_time_rounded, size: 16, color: c.orange),
        );
        pill = const StatusPill(text: 'Needs you', tone: StatusTone.orange, compact: true);
        break;
      case RunBadgeStatus.running:
        leadingIcon = CircleAvatar(
          radius: 14,
          backgroundColor: c.blueSoft,
          child: Icon(Icons.arrow_upward_rounded, size: 16, color: c.blue),
        );
        pill = const StatusPill(text: 'Running', tone: StatusTone.blue, compact: true);
        break;
      case RunBadgeStatus.failed:
        leadingIcon = CircleAvatar(
          radius: 14,
          backgroundColor: c.redSoft,
          child: Icon(Icons.close_rounded, size: 16, color: c.red),
        );
        pill = const StatusPill(text: 'Failed', tone: StatusTone.red, compact: true);
        break;
      case RunBadgeStatus.answer:
        leadingIcon = CircleAvatar(
          radius: 14,
          backgroundColor: c.fill,
          child: Icon(Icons.search_rounded, size: 15, color: c.secondaryLabel),
        );
        pill = const StatusPill(text: 'Answer', tone: StatusTone.neutral, compact: true);
        break;
      case RunBadgeStatus.denied:
        leadingIcon = CircleAvatar(
          radius: 14,
          backgroundColor: c.fill,
          child: Icon(Icons.close_rounded, size: 15, color: c.secondaryLabel),
        );
        pill = const StatusPill(text: 'Denied', tone: StatusTone.neutral, compact: true);
        break;
    }

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            leadingIcon,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    run.commandText,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: c.label,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          '${run.deviceName} · ${run.timeAgo}',
                          style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      pill,
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DesktopRunningRow extends StatelessWidget {
  const _DesktopRunningRow({
    required this.run,
    required this.onTap,
    required this.onStop,
  });

  final RunRecord run;
  final VoidCallback onTap;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final needsYou = run.status == RunBadgeStatus.needsYou;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            CircleAvatar(
              radius: 16,
              backgroundColor: needsYou ? c.orangeSoft : c.blueSoft,
              child: Icon(
                needsYou ? Icons.access_time_rounded : Icons.arrow_upward_rounded,
                size: 17,
                color: needsYou ? c.orange : c.blue,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    run.commandText,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: c.label,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          '${run.deviceName} · ${needsYou ? "step 2 of ${run.steps.length}" : "step 1 of ${run.steps.length}"}',
                          style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (needsYou)
                        const StatusPill(
                          text: 'Needs you on your phone',
                          tone: StatusTone.orange,
                          compact: true,
                        )
                      else
                        const StatusPill(
                          text: 'Running',
                          tone: StatusTone.blue,
                          compact: true,
                        ),
                    ],
                  ),
                  if (!needsYou) ...[
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: run.progress,
                        minHeight: 4,
                        backgroundColor: c.fill,
                        color: c.blue,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            GestureDetector(
              onTap: onStop,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(
                  color: c.redButtonBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'Stop',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.red,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeviceChip extends StatelessWidget {
  const _DeviceChip({required this.device, required this.onTap});

  final DeviceInfo device;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.divider, width: 0.8),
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
              device.online ? device.name : '${device.name} · offline',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: device.online ? c.label : c.secondaryLabel,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickSuggestionChip extends StatelessWidget {
  const _QuickSuggestionChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
        decoration: BoxDecoration(
          color: c.blueSelected,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: c.blue,
          ),
        ),
      ),
    );
  }
}
