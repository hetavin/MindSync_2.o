import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../widgets/app_toast.dart';
import '../engine/mind_sync_nlu.dart';
import '../engine/models.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/flow_popup.dart';
import '../widgets/mindsync_widgets.dart';
import 'teach_screen.dart';

/// Dispatches a command string through NLU -> Policy/UI flow.
void handleMindSyncCommand(
  BuildContext context,
  MindSyncStore store,
  String text, {
  String? forcedDeviceId,
}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return;

  final res = store.evaluateCommand(trimmed, forcedDeviceId: forcedDeviceId);
  switch (res.kind) {
    case NluOutcomeKind.readyPlan:
      final run = store.startPlanRun(res);
      openFlow<void>(
        context,
        (_) => ProgressScreen(store: store, runId: run.runId),
      );
      break;
    case NluOutcomeKind.needsDeviceChoice:
      openFlow<void>(
        context,
        (_) => WhichDeviceScreen(
          store: store,
          commandText: res.commandText,
          candidates: res.candidateDevices,
        ),
      );
      break;
    case NluOutcomeKind.needsReviewBeforeSending:
      openFlow<void>(
        context,
        (_) => ReviewCommandScreen(store: store, nluResult: res),
      );
      break;
    case NluOutcomeKind.targetOffline:
      openFlow<void>(
        context,
        (_) => DeviceOfflineScreen(
          store: store,
          commandText: res.commandText,
          offlineDevice: res.targetDevice!,
        ),
      );
      break;
    case NluOutcomeKind.notUnderstood:
      openFlow<void>(
        context,
        (_) => NotUnderstoodScreen(
          store: store,
          commandText: res.commandText,
        ),
      );
      break;
    case NluOutcomeKind.informationLookup:
      final run = store.recordAnswerRun(res);
      openFlow<void>(
        context,
        (_) => AnswerScreen(
          store: store,
          payload: res.answerPayload!,
          runId: run.runId,
        ),
      );
      break;
  }
}

/// Screen 8: Listening
class ListeningScreen extends StatefulWidget {
  const ListeningScreen({super.key, required this.store});

  final MindSyncStore store;

  @override
  State<ListeningScreen> createState() => _ListeningScreenState();
}

class _ListeningScreenState extends State<ListeningScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  // Filled in by speech recognition once the backend provides it.
  final String _transcript = '';

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final target = widget.store.selectedTargetDevice;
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
                    backLabel: 'Cancel',
                    onBack: () => closeFlow(context),
                  ),
                  const Spacer(),
                  AnimatedBuilder(
                    animation: _anim,
                    builder: (context, _) {
                      final pulse = math.sin(_anim.value * math.pi * 2) * 0.5 + 0.5;
                      return Stack(
                        alignment: Alignment.center,
                        children: [
                          Container(
                            width: 170 + pulse * 14,
                            height: 170 + pulse * 14,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: c.blue.withOpacity(0.06),
                            ),
                          ),
                          Container(
                            width: 128 + pulse * 8,
                            height: 128 + pulse * 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: c.blue.withOpacity(0.14),
                            ),
                          ),
                          Container(
                            width: 82,
                            height: 82,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: c.blue,
                            ),
                            child: const Icon(
                              Icons.mic_rounded,
                              color: Colors.white,
                              size: 36,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 28),
                  AnimatedBuilder(
                    animation: _anim,
                    builder: (context, _) {
                      const heights = [
                        14.0, 26.0, 18.0, 36.0, 24.0, 44.0, 32.0, 46.0,
                        28.0, 38.0, 20.0, 30.0, 16.0, 22.0, 12.0,
                      ];
                      return Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: List.generate(heights.length, (i) {
                          final wave = 0.72 +
                              0.28 *
                                  math.sin(_anim.value * math.pi * 2 + i * 0.5);
                          return Container(
                            width: 4,
                            height: heights[i] * wave,
                            margin: const EdgeInsets.symmetric(horizontal: 2.5),
                            decoration: BoxDecoration(
                              color: c.blue,
                              borderRadius: BorderRadius.circular(999),
                            ),
                          );
                        }),
                      );
                    },
                  ),
                  const SizedBox(height: 28),
                  Text(
                    'Listening',
                    style: TextStyle(fontSize: 13.5, color: c.secondaryLabel),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _transcript.isEmpty ? 'Listening...' : _transcript,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: c.label,
                      letterSpacing: -0.4,
                    ),
                  ),
                  const SizedBox(height: 14),
                  StatusPill(
                    text: target == null
                        ? 'No device signed in'
                        : 'Run on: ${target.name}',
                    tone: StatusTone.green,
                    icon: Icons.computer_rounded,
                  ),
                  const Spacer(),
                  PrimaryButton(
                    label: 'Done',
                    onPressed: () {
                      closeFlow(context);
                      if (_transcript.isNotEmpty) {
                        handleMindSyncCommand(context, widget.store, _transcript);
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  TextButton(
                    onPressed: () => closeFlow(context),
                    child: Text(
                      'Type instead',
                      style: TextStyle(
                        color: c.blue,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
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

/// Screen 9: Which device?
class WhichDeviceScreen extends StatefulWidget {
  const WhichDeviceScreen({
    super.key,
    required this.store,
    required this.commandText,
    required this.candidates,
  });

  final MindSyncStore store;
  final String commandText;
  final List<DeviceInfo> candidates;

  @override
  State<WhichDeviceScreen> createState() => _WhichDeviceScreenState();
}

class _WhichDeviceScreenState extends State<WhichDeviceScreen> {
  late String _selectedId;
  bool _rememberDefault = true;

  @override
  void initState() {
    super.initState();
    _selectedId = widget.candidates.first.id;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final selected = widget.candidates.firstWhere((d) => d.id == _selectedId);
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
                    backLabel: 'Cancel',
                    title: 'Which device?',
                    subtitle:
                        '"${widget.commandText}" can run on more than one of your devices.',
                    onBack: () => closeFlow(context),
                  ),
                  const SizedBox(height: 20),
                  ...widget.candidates.map((d) {
                    final active = d.id == _selectedId;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: MindSyncCard(
                        onTap: () => setState(() => _selectedId = d.id),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 14,
                        ),
                        borderColor: active ? c.blue : null,
                        borderWidth: active ? 1.5 : 0.8,
                        child: Row(
                          children: [
                            Icon(
                              active
                                  ? Icons.check_circle_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              color: active ? c.blue : c.tertiaryLabel,
                              size: 24,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    d.name,
                                    style: TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w600,
                                      color: c.label,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${d.platformLabel} · ${d.online ? "online" : "offline"}',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: c.secondaryLabel,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 4),
                  MindSyncCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Use this for apps like this',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'You can change it later in Teach.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: c.secondaryLabel,
                                ),
                              ),
                            ],
                          ),
                        ),
                        MindSyncSwitch(
                          value: _rememberDefault,
                          onChanged: (v) =>
                              setState(() => _rememberDefault = v),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  PrimaryButton(
                    label: 'Run on ${selected.name}',
                    onPressed: () {
                      if (_rememberDefault) {
                        widget.store.setDeviceDefault(
                          widget.commandText,
                          selected.name,
                        );
                      }
                      closeFlow(context);
                      handleMindSyncCommand(
                        context,
                        widget.store,
                        widget.commandText,
                        forcedDeviceId: selected.id,
                      );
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

/// Screen 10: Not understood
class NotUnderstoodScreen extends StatelessWidget {
  const NotUnderstoodScreen({
    super.key,
    required this.store,
    required this.commandText,
  });

  final MindSyncStore store;
  final String commandText;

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
                    backLabel: 'Close',
                    title: "I don't know how to\ndo that yet",
                    onBack: () => closeFlow(context),
                  ),
                  const SizedBox(height: 18),
                  MindSyncCard(
                    padding: const EdgeInsets.all(14),
                    child: SizedBox(
                      width: double.infinity,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'You said',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: c.secondaryLabel,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            commandText,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: c.label,
                            ),
                          ),
                          const SizedBox(height: 8),
                          const StatusPill(
                            text: 'Nothing ran',
                            tone: StatusTone.neutral,
                            compact: true,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  MindSyncCard(
                    onTap: () {
                      Navigator.of(context).pushReplacement(
                        MaterialPageRoute(
                          builder: (_) => TeachPhraseScreen(
                            store: store,
                            initialPhrase: commandText,
                          ),
                        ),
                      );
                    },
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: c.blueSoft,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(Icons.menu_book_rounded, color: c.blue, size: 19),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Show me once',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'Pick the steps. It will remember them, and next time it just works.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: c.secondaryLabel,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  MindSyncCard(
                    onTap: () {
                      final searchRes = store.evaluateCommand('$commandText?');
                      if (searchRes.answerPayload != null) {
                        final run = store.recordAnswerRun(searchRes);
                        Navigator.of(context).pushReplacement(
                          MaterialPageRoute(
                            builder: (_) => AnswerScreen(
                              store: store,
                              payload: searchRes.answerPayload!,
                              runId: run.runId,
                            ),
                          ),
                        );
                      }
                    },
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: c.fill,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(Icons.search_rounded, color: c.secondaryLabel, size: 19),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Search the web instead',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'Looks it up with Google and shows where the answer came from.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: c.secondaryLabel,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  PrimaryButton(
                    label: 'Show me once',
                    onPressed: () {
                      Navigator.of(context).pushReplacement(
                        MaterialPageRoute(
                          builder: (_) => TeachPhraseScreen(
                            store: store,
                            initialPhrase: commandText,
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: () => closeFlow(context),
                      child: Text(
                        'Not now',
                        style: TextStyle(
                          color: c.blue,
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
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

/// Screen 11: Review before sending
class ReviewCommandScreen extends StatelessWidget {
  const ReviewCommandScreen({
    super.key,
    required this.store,
    required this.nluResult,
  });

  final MindSyncStore store;
  final NluResult nluResult;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final target = nluResult.targetDevice ?? store.selectedTargetDevice;
    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BackHeader(
                    backLabel: 'Cancel',
                    title: 'Check before\nsending',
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
                          Text('You said',
                              style: TextStyle(fontSize: 12.5, color: c.secondaryLabel)),
                          const SizedBox(height: 4),
                          Text(
                            nluResult.commandText,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: c.label,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (target != null) ...[
                  MindSyncCard(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        DeviceGlyph(isPhone: target.isPhone, online: target.online),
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
                              Text(
                                '${target.platformLabel} · remote commands allowed',
                                style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                              ),
                            ],
                          ),
                        ),
                        const StatusPill(text: 'Online', tone: StatusTone.green),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  ],
                  MindSyncCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'What it will do',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: c.label,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _StepNumberCircle(number: '1', bg: c.fill, fg: c.label),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Find files in Downloads older than 90 days',
                                    style: TextStyle(fontSize: 14, color: c.label),
                                  ),
                                  const SizedBox(height: 5),
                                  const StatusPill(
                                    text: 'Read',
                                    tone: StatusTone.neutral,
                                    compact: true,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: c.redSoft,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _StepNumberCircle(
                                number: '2',
                                bg: c.red.withOpacity(0.18),
                                fg: c.red,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Move those files to the Trash',
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w600,
                                        color: c.label,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    const StatusPill(
                                      text: 'Delete',
                                      tone: StatusTone.red,
                                      icon: Icons.delete_outline_rounded,
                                      compact: true,
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      'Nothing is deleted until you approve this step on your phone.',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: c.red,
                                        height: 1.3,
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
                  ),
                  const SizedBox(height: 20),
                  PrimaryButton(
                    icon: Icons.lock_outline_rounded,
                    label: 'Unlock to send',
                    onPressed: () {
                      final run = store.startPlanRun(nluResult);
                      Navigator.of(context).pushReplacement(
                        MaterialPageRoute(
                          builder: (_) =>
                              ProgressScreen(store: store, runId: run.runId),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: () => closeFlow(context),
                      child: Text(
                        'Change device',
                        style: TextStyle(color: c.blue, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                  Center(
                    child: Text(
                      'Signed on this phone. Expires in 5 minutes.',
                      style: TextStyle(fontSize: 12, color: c.secondaryLabel),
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

class _StepNumberCircle extends StatelessWidget {
  const _StepNumberCircle({
    required this.number,
    required this.bg,
    required this.fg,
  });

  final String number;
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
          number,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg),
        ),
      ),
    );
  }
}

/// Screen 12: Approval
class ApprovalScreen extends StatelessWidget {
  const ApprovalScreen({
    super.key,
    required this.store,
    required this.approval,
  });

  final MindSyncStore store;
  final ApprovalRequest approval;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const StatusPill(
                        text: 'Approval needed',
                        tone: StatusTone.orange,
                        icon: Icons.warning_amber_rounded,
                      ),
                      Row(
                        children: [
                          Icon(Icons.access_time_rounded,
                              size: 14, color: c.secondaryLabel),
                          const SizedBox(width: 4),
                          Text(
                            'Expires in 4:32',
                            style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    approval.headline,
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      color: c.label,
                      letterSpacing: -0.5,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 16),
                  MindSyncCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    child: Column(
                      children: [
                        KeyValueRow(label: 'Device', value: approval.deviceName),
                        Divider(height: 1, color: c.divider),
                        KeyValueRow(label: 'Folder', value: approval.folder),
                        Divider(height: 1, color: c.divider),
                        KeyValueRow(label: 'Size', value: approval.sizeSummary),
                        Divider(height: 1, color: c.divider),
                        KeyValueRow(label: 'From', value: approval.fromSummary),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  MindSyncCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SectionLabel('Includes', uppercase: true),
                        ...approval.includes.map(
                          (f) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Icon(Icons.description_outlined,
                                    size: 16, color: c.secondaryLabel),
                                const SizedBox(width: 8),
                                Text(f,
                                    style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w500,
                                        color: c.label)),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'and ${approval.extraCount} more',
                          style: TextStyle(fontSize: 13, color: c.secondaryLabel),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const PrivacyNoteRow(
                    icon: Icons.shield_outlined,
                    text: 'Only this step. Later steps ask again.',
                  ),
                  const SizedBox(height: 20),
                  PrimaryButton(
                    icon: Icons.lock_outline_rounded,
                    label: 'Unlock to approve',
                    onPressed: () {
                      store.approveRunStep(approval.runId, approval.stepId);
                      closeFlow(context);
                    },
                  ),
                  const SizedBox(height: 10),
                  SecondaryButton(
                    label: 'Deny',
                    textColor: c.label,
                    onPressed: () {
                      store.denyRunStep(approval.runId, approval.stepId);
                      closeFlow(context);
                    },
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: () {
                        store.pendingComputerApproval = approval;
                        store.refresh();
                        closeFlow(context);
                      },
                      child: Text(
                        'Approve on the ${approval.deviceName.split(' ').first} instead',
                        style: TextStyle(
                          color: c.blue,
                          fontWeight: FontWeight.w600,
                          fontSize: 13.5,
                        ),
                      ),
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

/// Screen 13: Progress
class ProgressScreen extends StatelessWidget {
  const ProgressScreen({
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
                constraints: const BoxConstraints(maxWidth: 440),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BackHeader(
                        backLabel: 'Hide',
                        title: 'Running on\n${run.deviceName}',
                        subtitle: run.signedNote ?? 'Started just now. Signed by this device.',
                        onBack: () => closeFlow(context),
                      ),
                      const SizedBox(height: 18),
                      MindSyncCard(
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
                      MindSyncCard(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.shield_outlined, size: 18, color: c.blue),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'The ${run.deviceName} checked the signature and its own rules before it started.',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: c.label,
                                      height: 1.35,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    run.expiresNote ?? 'Run ${run.runId}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: c.secondaryLabel,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      DestructiveSoftButton(
                        icon: Icons.stop_rounded,
                        label: 'Stop run',
                        onPressed: () {
                          store.stopRun(run.runId);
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

/// Reusable step timeline matching Screens 13, 17, 40.
class StepTimelineList extends StatelessWidget {
  const StepTimelineList({
    super.key,
    required this.steps,
    this.onReviewStep,
  });

  final List<EngineStepState> steps;
  final VoidCallback? onReviewStep;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Column(
      children: List.generate(steps.length, (i) {
        final s = steps[i];
        final isLast = i == steps.length - 1;
        Widget circle;
        Color subtitleColor = c.secondaryLabel;

        switch (s.status) {
          case StepStatus.succeeded:
            circle = CircleAvatar(
              radius: 13,
              backgroundColor: c.greenSoft,
              child: Icon(Icons.check_rounded, size: 16, color: c.green),
            );
          case StepStatus.waitingApproval:
            circle = CircleAvatar(
              radius: 13,
              backgroundColor: c.orangeSoft,
              child: Icon(Icons.access_time_rounded, size: 15, color: c.orange),
            );
          case StepStatus.running:
            circle = CircleAvatar(
              radius: 13,
              backgroundColor: c.blueSoft,
              child: SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 2, color: c.blue),
              ),
            );
          case StepStatus.failed:
            circle = CircleAvatar(
              radius: 13,
              backgroundColor: c.redSoft,
              child: Icon(Icons.close_rounded, size: 15, color: c.red),
            );
            subtitleColor = c.red;
          case StepStatus.pending:
          case StepStatus.skipped:
          case StepStatus.cancelled:
            circle = Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: c.border, width: 1.5),
              ),
            );
        }

        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                children: [
                  circle,
                  if (!isLast)
                    Expanded(
                      child: Container(
                        width: 1.5,
                        margin: const EdgeInsets.symmetric(vertical: 3),
                        color: c.divider,
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(bottom: isLast ? 0 : 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.title,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: c.label,
                        ),
                      ),
                      if (s.subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          s.subtitle!,
                          style: TextStyle(fontSize: 13, color: subtitleColor),
                        ),
                      ],
                      if (s.status == StepStatus.waitingApproval &&
                          onReviewStep != null) ...[
                        const SizedBox(height: 8),
                        GestureDetector(
                          onTap: onReviewStep,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: c.fill,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              'Review step',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: c.blue,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      }),
    );
  }
}

/// Screen 14: Answer
class AnswerScreen extends StatefulWidget {
  const AnswerScreen({
    super.key,
    required this.store,
    required this.payload,
    this.runId,
  });

  final MindSyncStore store;
  final AnswerPayload payload;
  final String? runId;

  @override
  State<AnswerScreen> createState() => _AnswerScreenState();
}

class _AnswerScreenState extends State<AnswerScreen> {
  String? _feedbackGiven;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final p = widget.payload;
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
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Answer',
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w700,
                          color: c.label,
                          letterSpacing: -0.6,
                        ),
                      ),
                      TextButton(
                        onPressed: () => closeFlow(context),
                        child: Text('Close', style: TextStyle(color: c.blue)),
                      ),
                    ],
                  ),
                  Text(
                    p.question,
                    style: TextStyle(fontSize: 14, color: c.secondaryLabel),
                  ),
                  const SizedBox(height: 16),
                  MindSyncCard(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const StatusPill(
                          text: 'From a search',
                          tone: StatusTone.blue,
                          icon: Icons.search_rounded,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          p.answer,
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w700,
                            color: c.label,
                            letterSpacing: -0.5,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          p.summary,
                          style: TextStyle(
                            fontSize: 14.5,
                            color: c.label,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          p.sourceNote,
                          style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  const SectionLabel('Also found'),
                  MindSyncCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      children: List.generate(p.results.length, (i) {
                        final item = p.results[i];
                        return Padding(
                          padding: EdgeInsets.only(
                            bottom: i == p.results.length - 1 ? 0 : 14,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.title,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.blue,
                                ),
                              ),
                              Text(
                                item.domain,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.secondaryLabel,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                item.snippet,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: c.label,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text('Searched: ',
                          style: TextStyle(fontSize: 12.5, color: c.secondaryLabel)),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: c.fill,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          p.searchedScope,
                          style: TextStyle(fontSize: 12, color: c.label),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Center(
                    child: Text(
                      _feedbackGiven ?? 'Was this what you wanted?',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: c.label,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: SecondaryButton(
                          label: 'Yes',
                          textColor: c.label,
                          onPressed: () {
                            setState(() => _feedbackGiven = 'Thanks for your feedback!');
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SecondaryButton(
                          label: 'No, fix it',
                          textColor: c.blue,
                          onPressed: () {
                            openFlow<void>(context, (_) => FixMistakeScreen( store: widget.store, commandText: p.question, ranOn: 'Web search', ));
                          },
                        ),
                      ),
                    ],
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

/// Screen 15: Device offline
class DeviceOfflineScreen extends StatefulWidget {
  const DeviceOfflineScreen({
    super.key,
    required this.store,
    required this.commandText,
    required this.offlineDevice,
  });

  final MindSyncStore store;
  final String commandText;
  final DeviceInfo offlineDevice;

  @override
  State<DeviceOfflineScreen> createState() => _DeviceOfflineScreenState();
}

class _DeviceOfflineScreenState extends State<DeviceOfflineScreen> {
  bool _waitOption = true;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final onlineAlt = widget.store.devices.firstWhere(
      (d) => d.online && !d.isPhone,
      orElse: () => widget.store.devices.first,
    );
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
                    backLabel: 'Close',
                    title: '${widget.offlineDevice.name} is\noffline',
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
                          Text('You said',
                              style: TextStyle(fontSize: 12.5, color: c.secondaryLabel)),
                          const SizedBox(height: 4),
                          Text(
                            widget.commandText,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: c.label,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  MindSyncCard(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        const DeviceGlyph(isPhone: false, online: false),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.offlineDevice.name,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              ),
                              Text(
                                '${widget.offlineDevice.platformLabel} · ${widget.offlineDevice.lastSeen}',
                                style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                              ),
                            ],
                          ),
                        ),
                        const StatusPill(text: 'Offline', tone: StatusTone.neutral),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  MindSyncCard(
                    onTap: () => setState(() => _waitOption = true),
                    padding: const EdgeInsets.all(14),
                    borderColor: _waitOption ? c.blue : null,
                    borderWidth: _waitOption ? 1.5 : 0.8,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          _waitOption
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          color: _waitOption ? c.blue : c.tertiaryLabel,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Wait up to 5 minutes',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'It runs when the laptop comes back online. After that it is cancelled.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: c.secondaryLabel,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  MindSyncCard(
                    onTap: () => setState(() => _waitOption = false),
                    padding: const EdgeInsets.all(14),
                    borderColor: !_waitOption ? c.blue : null,
                    borderWidth: !_waitOption ? 1.5 : 0.8,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          !_waitOption
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          color: !_waitOption ? c.blue : c.tertiaryLabel,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Run on ${onlineAlt.name} instead',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${onlineAlt.name} is online.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: c.secondaryLabel,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  PrimaryButton(
                    label: _waitOption
                        ? 'Wait 5 minutes'
                        : 'Run on ${onlineAlt.name}',
                    onPressed: () {
                      closeFlow(context);
                      if (!_waitOption) {
                        handleMindSyncCommand(
                          context,
                          widget.store,
                          widget.commandText,
                          forcedDeviceId: onlineAlt.id,
                        );
                      } else {
                        showAppToast(
                          context,
                          'Queued for ${widget.offlineDevice.name} (expires in 5 min)',
                          icon: Icons.schedule_rounded,
                        );
                      }
                    },
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: () => closeFlow(context),
                      child: Text(
                        'Cancel command',
                        style: TextStyle(color: c.blue, fontWeight: FontWeight.w600),
                      ),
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
