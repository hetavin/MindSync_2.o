import 'package:flutter/material.dart';
import '../widgets/flow_popup.dart';
import '../engine/models.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/mindsync_widgets.dart';
import 'command_flow_screens.dart';

/// Screen 53: Quick command floating spotlight bar
class QuickCommandOverlay extends StatefulWidget {
  const QuickCommandOverlay({super.key, required this.store});

  final MindSyncStore store;

  @override
  State<QuickCommandOverlay> createState() => _QuickCommandOverlayState();
}

class _QuickCommandOverlayState extends State<QuickCommandOverlay> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _send([String? text]) {
    final val = (text ?? _ctrl.text).trim();
    if (val.isEmpty) return;
    widget.store.toggleQuickCommand(false);
    handleMindSyncCommand(context, widget.store, val);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final target = widget.store.selectedTargetDevice;
    return Material(
      color: Colors.black.withOpacity(0.35),
      child: GestureDetector(
        onTap: () => widget.store.toggleQuickCommand(false),
        behavior: HitTestBehavior.opaque,
        child: Center(
          child: GestureDetector(
            onTap: () {},
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 500),
              child: MindSyncCard(
                borderRadius: 22,
                padding: const EdgeInsets.all(18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      height: 50,
                      padding: const EdgeInsets.only(left: 16, right: 10),
                      decoration: BoxDecoration(
                        color: c.surfaceSecondary,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: c.divider, width: 0.9),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _ctrl,
                              autofocus: true,
                              onSubmitted: (_) => _send(),
                              decoration: InputDecoration(
                                hintText: 'Tell MindSync what to do',
                                hintStyle: TextStyle(color: c.tertiaryLabel),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                filled: false,
                                contentPadding: EdgeInsets.zero,
                              ),
                            ),
                          ),
                          StatusPill(
                            text: target?.name ?? 'No device yet',
                            tone: StatusTone.green,
                            icon: Icons.computer_rounded,
                            compact: true,
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            onPressed: () {
                              widget.store.toggleQuickCommand(false);
                              openFlow<void>(context, (_) => ListeningScreen(store: widget.store));
                            },
                            icon: Icon(Icons.mic_none_rounded, color: c.label),
                            constraints: const BoxConstraints(
                                minWidth: 32, minHeight: 32),
                            padding: EdgeInsets.zero,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        GestureDetector(
                          onTap: () => _send('Lock the screen'),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: c.blueSelected,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              'Lock the screen',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: c.blue,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Enter to send · Esc to close',
                      style: TextStyle(fontSize: 12, color: c.secondaryLabel),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Screen 54: Tray while a remote command runs
class TrayRemotePopover extends StatelessWidget {
  const TrayRemotePopover({
    super.key,
    required this.store,
    required this.onOpenMain,
  });

  final MindSyncStore store;
  final VoidCallback onOpenMain;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final activeRuns = store.runs
        .where((r) =>
            r.status == RunBadgeStatus.running ||
            r.status == RunBadgeStatus.needsYou)
        .toList();
    if (activeRuns.isEmpty) return const SizedBox.shrink();
    final active = activeRuns.first;

    return Positioned(
      right: 20,
      bottom: 20,
      child: Material(
        color: Colors.transparent,
        child: SizedBox(
          width: 310,
          child: MindSyncCard(
            borderRadius: 18,
            padding: const EdgeInsets.all(16),
            borderColor: c.border,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: c.blueSoft,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child:
                          Icon(Icons.shield_outlined, color: c.blue, size: 17),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Remote command running',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: c.label,
                            ),
                          ),
                          Text(
                            'From ${active.sentFrom}',
                            style: TextStyle(
                                fontSize: 12, color: c.secondaryLabel),
                          ),
                        ],
                      ),
                    ),
                    const StatusPill(
                      text: 'Live',
                      tone: StatusTone.green,
                      compact: true,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.surfaceSecondary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        active.commandText,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: c.label,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        active.steps.first.subtitle ?? 'Step 1 of ${active.steps.length}',
                        style:
                            TextStyle(fontSize: 12, color: c.secondaryLabel),
                      ),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: active.progress,
                          minHeight: 4,
                          backgroundColor: c.fill,
                          color: c.blue,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: DestructiveSoftButton(
                        icon: Icons.stop_rounded,
                        label: 'Stop',
                        height: 38,
                        onPressed: () {
                          store.stopRun(active.runId);
                          store.toggleTrayPopover(false);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SecondaryButton(
                        icon: Icons.pause_rounded,
                        label: 'Pause remote',
                        height: 38,
                        onPressed: () {
                          store.pauseAllRemote = !store.pauseAllRemote;
                          store.toggleTrayPopover(false);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: () {
                    store.toggleTrayPopover(false);
                    onOpenMain();
                  },
                  child: Row(
                    children: [
                      Icon(Icons.chevron_right_rounded, size: 17, color: c.blue),
                      Text(
                        'Open MindSync',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.blue,
                        ),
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

/// Screen 52: Approval on this computer dialog
class ComputerApprovalOverlay extends StatelessWidget {
  const ComputerApprovalOverlay({
    super.key,
    required this.store,
    required this.approval,
  });

  final MindSyncStore store;
  final ApprovalRequest approval;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Material(
      color: Colors.black.withOpacity(0.35),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: MindSyncCard(
            borderRadius: 20,
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const MindSyncLogoBadge(size: 22, fontSize: 14),
                const SizedBox(height: 10),
                const StatusPill(
                  text: 'Approval needed',
                  tone: StatusTone.orange,
                  icon: Icons.warning_amber_rounded,
                  compact: true,
                ),
                const SizedBox(height: 10),
                Text(
                  'Move these files to the Trash?',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: c.label,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 12),
                MindSyncCard(
                  color: c.surfaceSecondary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  child: Column(
                    children: [
                      const KeyValueRow(label: 'From', value: 'Phone'),
                      Divider(height: 1, color: c.divider),
                      KeyValueRow(label: 'Folder', value: approval.folder),
                      Divider(height: 1, color: c.divider),
                      KeyValueRow(label: 'Size', value: approval.sizeSummary),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: PrimaryButton(
                        icon: Icons.check_rounded,
                        label: 'Approve',
                        height: 42,
                        onPressed: () =>
                            store.approveRunStep(approval.runId, approval.stepId),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SecondaryButton(
                        label: 'Deny',
                        textColor: c.label,
                        height: 42,
                        onPressed: () =>
                            store.denyRunStep(approval.runId, approval.stepId),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.access_time_rounded,
                        size: 14, color: c.secondaryLabel),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'You can also answer on your phone. The first answer counts. It expires in 4:32.',
                        style: TextStyle(
                          fontSize: 12,
                          color: c.secondaryLabel,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
