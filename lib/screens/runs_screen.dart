import 'package:flutter/material.dart';
import '../engine/models.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/flow_popup.dart';
import '../widgets/mindsync_widgets.dart';
import 'command_flow_screens.dart';
import 'teach_screen.dart';

class RunsScreen extends StatefulWidget {
  const RunsScreen({super.key, required this.store});

  final MindSyncStore store;

  @override
  State<RunsScreen> createState() => _RunsScreenState();
}

class _RunsScreenState extends State<RunsScreen> {
  int _filterIdx = 0;
  String? _selectedRunId;

  static const _filters = ['All', 'Needs you', 'Done', 'Failed'];

  List<RunRecord> _filtered(List<RunRecord> all) {
    switch (_filterIdx) {
      case 1:
        return all.where((r) => r.status == RunBadgeStatus.needsYou).toList();
      case 2:
        return all
            .where((r) =>
                r.status == RunBadgeStatus.done ||
                r.status == RunBadgeStatus.answer)
            .toList();
      case 3:
        return all
            .where((r) =>
                r.status == RunBadgeStatus.failed ||
                r.status == RunBadgeStatus.denied)
            .toList();
      default:
        return all;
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
    final list = _filtered(widget.store.runs);
    final today = list.where((r) => r.groupDay == 'TODAY').toList();
    final yesterday = list.where((r) => r.groupDay == 'YESTERDAY').toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Runs',
            style: TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w700,
              color: c.label,
              letterSpacing: -0.6,
            ),
          ),
          const SizedBox(height: 14),
          SegmentedPillBar(
            items: _filters,
            selectedIndex: _filterIdx,
            onChanged: (i) => setState(() => _filterIdx = i),
          ),
          const SizedBox(height: 16),
          if (today.isNotEmpty) ...[
            const SectionLabel('TODAY', uppercase: true),
            MindSyncCard(
              child: Column(
                children: List.generate(today.length, (i) {
                  final r = today[i];
                  return Column(
                    children: [
                      if (i > 0) Divider(height: 1, color: c.divider),
                      _RunListTile(
                        run: r,
                        selected: false,
                        onTap: () => _onTapPhoneRun(r),
                      ),
                    ],
                  );
                }),
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (yesterday.isNotEmpty) ...[
            const SectionLabel('YESTERDAY', uppercase: true),
            MindSyncCard(
              child: Column(
                children: List.generate(yesterday.length, (i) {
                  final r = yesterday[i];
                  return Column(
                    children: [
                      if (i > 0) Divider(height: 1, color: c.divider),
                      _RunListTile(
                        run: r,
                        selected: false,
                        onTap: () => _onTapPhoneRun(r),
                      ),
                    ],
                  );
                }),
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _onTapPhoneRun(RunRecord r) {
    if (r.status == RunBadgeStatus.answer && r.answer != null) {
      openFlow<void>(context, (_) => AnswerScreen( store: widget.store, payload: r.answer!, runId: r.runId, ));
      return;
    }
    openFlow<void>(context, (_) => RunDetailScreen(store: widget.store, runId: r.runId));
  }

  Widget _buildDesktop(BuildContext context) {
    final c = context.msColors;
    final list = _filtered(widget.store.runs);
    final selected = list.isEmpty
        ? null
        : list.firstWhere(
            (r) => r.runId == _selectedRunId,
            orElse: () => list.first,
          );

    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Runs',
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  color: c.label,
                  letterSpacing: -0.6,
                ),
              ),
              SizedBox(
                width: 340,
                child: SegmentedPillBar(
                  items: _filters,
                  selectedIndex: _filterIdx,
                  onChanged: (i) => setState(() => _filterIdx = i),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 10,
                  child: MindSyncCard(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: list.length,
                      separatorBuilder: (_, __) =>
                          Divider(height: 1, color: c.divider),
                      itemBuilder: (context, i) {
                        final r = list[i];
                        return _RunListTile(
                          run: r,
                          selected: selected?.runId == r.runId,
                          onTap: () => setState(() => _selectedRunId = r.runId),
                        );
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(
                  flex: 10,
                  child: selected == null
                      ? const Center(child: Text('No runs in this filter.'))
                      : SingleChildScrollView(
                          child: MindSyncCard(
                            padding: const EdgeInsets.all(20),
                            child: RunDetailContent(
                              store: widget.store,
                              run: selected,
                            ),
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

class _RunListTile extends StatelessWidget {
  const _RunListTile({
    required this.run,
    required this.selected,
    required this.onTap,
  });

  final RunRecord run;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    Widget icon;
    StatusPill pill;
    switch (run.status) {
      case RunBadgeStatus.needsYou:
        icon = CircleAvatar(
          radius: 14,
          backgroundColor: c.orangeSoft,
          child: Icon(Icons.access_time_rounded, size: 15, color: c.orange),
        );
        pill = const StatusPill(text: 'Needs you', tone: StatusTone.orange, compact: true);
        break;
      case RunBadgeStatus.running:
        icon = CircleAvatar(
          radius: 14,
          backgroundColor: c.blueSoft,
          child: Icon(Icons.arrow_upward_rounded, size: 15, color: c.blue),
        );
        pill = const StatusPill(text: 'Running', tone: StatusTone.blue, compact: true);
        break;
      case RunBadgeStatus.done:
        icon = CircleAvatar(
          radius: 14,
          backgroundColor: c.greenSoft,
          child: Icon(Icons.check_rounded, size: 16, color: c.green),
        );
        pill = const StatusPill(text: 'Done', tone: StatusTone.green, compact: true);
        break;
      case RunBadgeStatus.failed:
        icon = CircleAvatar(
          radius: 14,
          backgroundColor: c.redSoft,
          child: Icon(Icons.close_rounded, size: 15, color: c.red),
        );
        pill = const StatusPill(text: 'Failed', tone: StatusTone.red, compact: true);
        break;
      case RunBadgeStatus.answer:
        icon = CircleAvatar(
          radius: 14,
          backgroundColor: c.fill,
          child: Icon(Icons.search_rounded, size: 15, color: c.secondaryLabel),
        );
        pill = const StatusPill(text: 'Answer', tone: StatusTone.neutral, compact: true);
        break;
      case RunBadgeStatus.denied:
        icon = CircleAvatar(
          radius: 14,
          backgroundColor: c.fill,
          child: Icon(Icons.close_rounded, size: 15, color: c.secondaryLabel),
        );
        pill = const StatusPill(text: 'Denied', tone: StatusTone.neutral, compact: true);
        break;
    }

    return InkWell(
      onTap: onTap,
      child: Container(
        color: selected ? c.blueSelected : Colors.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            icon,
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

/// Screen 17: Phone Run Detail
class RunDetailScreen extends StatelessWidget {
  const RunDetailScreen({
    super.key,
    required this.store,
    required this.runId,
  });

  final MindSyncStore store;
  final String runId;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final matches = store.runs.where((r) => r.runId == runId).toList();
        if (matches.isEmpty) {
          return Scaffold(
            backgroundColor: c.scaffoldBg,
            body: const Center(
              child: EmptyStateText('This run is no longer available.'),
            ),
          );
        }
        final run = matches.first;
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
                        backLabel: 'Runs',
                        onBack: () => closeFlow(context),
                      ),
                      const SizedBox(height: 8),
                      RunDetailContent(store: store, run: run),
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

class RunDetailContent extends StatelessWidget {
  const RunDetailContent({
    super.key,
    required this.store,
    required this.run,
  });

  final MindSyncStore store;
  final RunRecord run;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    StatusPill statusPill;
    switch (run.status) {
      case RunBadgeStatus.failed:
        statusPill = const StatusPill(text: 'Failed', tone: StatusTone.red, icon: Icons.close_rounded);
        break;
      case RunBadgeStatus.done:
        statusPill = const StatusPill(text: 'Done', tone: StatusTone.green, icon: Icons.check_rounded);
        break;
      case RunBadgeStatus.needsYou:
        statusPill = const StatusPill(text: 'Needs you', tone: StatusTone.orange, icon: Icons.access_time_rounded);
        break;
      case RunBadgeStatus.running:
        statusPill = const StatusPill(text: 'Running', tone: StatusTone.blue);
        break;
      case RunBadgeStatus.answer:
        statusPill = const StatusPill(text: 'Answer', tone: StatusTone.neutral);
        break;
      case RunBadgeStatus.denied:
        statusPill = const StatusPill(text: 'Denied', tone: StatusTone.neutral);
        break;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          run.commandText,
          style: TextStyle(
            fontSize: 25,
            fontWeight: FontWeight.w700,
            color: c.label,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            statusPill,
            const SizedBox(width: 8),
            StatusPill(
              text: run.deviceName,
              tone: StatusTone.neutral,
              icon: Icons.computer_rounded,
            ),
          ],
        ),
        const SizedBox(height: 16),
        MindSyncCard(
          color: c.isDark ? c.surfaceSecondary : c.surface,
          padding: const EdgeInsets.all(16),
          child: StepTimelineList(
            steps: run.steps,
            onReviewStep: run.approval != null
                ? () {
                    openFlow<void>(context, (_) => ApprovalScreen( store: store, approval: run.approval!, ));
                  }
                : null,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: c.isDark ? c.surfaceSecondary : c.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.divider, width: 0.8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Understood as',
                style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
              ),
              const SizedBox(height: 4),
              Text(
                run.understoodAs ?? '${run.commandText} · on ${run.deviceName}',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: c.label,
                ),
              ),
              const SizedBox(height: 8),
              GestureDetector(
                onTap: () {
                  openFlow<void>(context, (_) => FixMistakeScreen( store: store, commandText: run.commandText, ranOn: run.deviceName, ));
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.chevron_right_rounded, size: 17, color: c.blue),
                    Text(
                      'Not right? Fix it',
                      style: TextStyle(
                        fontSize: 13.5,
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
        const SizedBox(height: 12),
        MindSyncCard(
          color: c.isDark ? c.surfaceSecondary : c.surface,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Column(
            children: [
              KeyValueRow(label: 'Sent from', value: run.sentFrom),
              Divider(height: 1, color: c.divider),
              KeyValueRow(label: 'Started', value: run.startedLabel),
              Divider(height: 1, color: c.divider),
              KeyValueRow(label: 'Run', value: run.runId),
            ],
          ),
        ),
        const SizedBox(height: 18),
        if (run.status == RunBadgeStatus.needsYou && run.approval != null) ...[
          PrimaryButton(
            icon: Icons.lock_outline_rounded,
            label: 'Review & approve',
            onPressed: () {
              openFlow<void>(context, (_) => ApprovalScreen( store: store, approval: run.approval!, ));
            },
          ),
        ] else ...[
          Row(
            children: [
              Expanded(
                child: PrimaryButton(
                  label: 'Try again',
                  onPressed: () {
                    handleMindSyncCommand(
                      context,
                      store,
                      run.commandText,
                      forcedDeviceId: run.deviceId == 'backend' ? null : run.deviceId,
                    );
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SecondaryButton(
                  label: 'Run on another device',
                  textColor: c.blue,
                  onPressed: () {
                    openFlow<void>(context, (_) => WhichDeviceScreen( store: store, commandText: run.commandText, candidates: store.devices.where((d) => !d.isPhone).toList(), ));
                  },
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
