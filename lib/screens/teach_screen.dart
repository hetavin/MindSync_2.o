import 'package:flutter/material.dart';
import '../widgets/app_toast.dart';
import '../widgets/flow_popup.dart';
import '../engine/models.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/mindsync_widgets.dart';
import 'command_flow_screens.dart';

class TeachScreen extends StatefulWidget {
  const TeachScreen({super.key, required this.store});

  final MindSyncStore store;

  @override
  State<TeachScreen> createState() => _TeachScreenState();
}

class _TeachScreenState extends State<TeachScreen> {
  int _tabIdx = 0;
  String? _selectedPhraseId;
  late TextEditingController _phraseCtrl;
  late TextEditingController _entityCtrl;
  String _actionId = 'call_contact';

  static const _tabs = ['Phrases', 'Names', 'Routines', 'Defaults'];

  @override
  void initState() {
    super.initState();
    final first = widget.store.phrases.firstOrNull;
    _selectedPhraseId = first?.id;
    _phraseCtrl = TextEditingController(text: first?.phrase ?? '');
    _entityCtrl = TextEditingController(text: first?.entityValue ?? '');
    _actionId = first?.actionId ?? 'call_contact';
  }

  @override
  void dispose() {
    _phraseCtrl.dispose();
    _entityCtrl.dispose();
    super.dispose();
  }

  void _selectPhrase(TaughtPhrase p) {
    setState(() {
      _selectedPhraseId = p.id;
      _phraseCtrl.text = p.phrase;
      _entityCtrl.text = p.entityValue;
      _actionId = p.actionId == 'routine' ? 'call_contact' : p.actionId;
    });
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
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Teach',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    color: c.label,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'What you taught it is used first, every time.',
                  style: TextStyle(fontSize: 13.5, color: c.secondaryLabel),
                ),
                const SizedBox(height: 14),
                SegmentedPillBar(
                  items: _tabs,
                  selectedIndex: _tabIdx,
                  onChanged: (i) => setState(() => _tabIdx = i),
                ),
                const SizedBox(height: 14),
                _buildTabList(context, isDesktop: false),
                const SizedBox(height: 12),
                const PrivacyNoteRow(
                  text:
                      'Understanding is not permission. Sending, deleting and paying still ask you.',
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
          child: SecondaryButton(
            icon: Icons.add_rounded,
            label: 'Teach something new',
            onPressed: () {
              openFlow<void>(context, (_) => TeachPhraseScreen(store: store));
            },
          ),
        ),
      ],
    );
  }

  Widget _buildDesktop(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;

    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Teach',
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  color: c.label,
                  letterSpacing: -0.6,
                ),
              ),
              GestureDetector(
                onTap: () {
                  openFlow<void>(context, (_) => TeachPhraseScreen(store: store));
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: c.blueSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.add_rounded, size: 17, color: c.blue),
                      const SizedBox(width: 6),
                      Text(
                        'Teach something new',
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
          const SizedBox(height: 16),
          SizedBox(
            width: 390,
            child: SegmentedPillBar(
              items: _tabs,
              selectedIndex: _tabIdx,
              onChanged: (i) => setState(() => _tabIdx = i),
            ),
          ),
          const SizedBox(height: 18),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 12,
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildTabList(context, isDesktop: true),
                        const SizedBox(height: 12),
                        const PrivacyNoteRow(
                          text:
                              'Understanding is not permission. Sending, deleting and paying still ask you.',
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 22),
                Expanded(
                  flex: 8,
                  child: SingleChildScrollView(
                    child: _buildDesktopEditor(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabList(BuildContext context, {required bool isDesktop}) {
    final c = context.msColors;
    final store = widget.store;

    if (_tabIdx == 1) {
      return MindSyncCard(
        child: Column(
          children: store.aliases.isEmpty
              ? const <Widget>[EmptyStateText('No names yet.')]
              : List<Widget>.generate(store.aliases.length, (i) {
            final a = store.aliases[i];
            return Column(
              children: [
                if (i > 0) Divider(height: 1, color: c.divider),
                ListTile(
                  title: Text('"${a.word}"',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${a.category} · ${a.mapsTo}'),
                  trailing: Icon(Icons.chevron_right_rounded,
                      color: c.secondaryLabel),
                ),
              ],
            );
          }),
        ),
      );
    }
    if (_tabIdx == 2) {
      return MindSyncCard(
        child: Column(
          children: store.routines.isEmpty
              ? const <Widget>[EmptyStateText('No routines yet.')]
              : List<Widget>.generate(store.routines.length, (i) {
            final r = store.routines[i];
            return Column(
              children: [
                if (i > 0) Divider(height: 1, color: c.divider),
                ListTile(
                  title: Text('"${r.name}"',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${r.steps.length} steps · Runs on ${r.runsOn}'),
                  trailing: Icon(Icons.chevron_right_rounded,
                      color: c.secondaryLabel),
                  onTap: () {
                    openFlow<void>(context, (_) => EditRoutineScreen(store: store, routine: r));
                  },
                ),
              ],
            );
          }),
        ),
      );
    }
    if (_tabIdx == 3) {
      return MindSyncCard(
        child: Column(
          children: store.defaults.isEmpty
              ? const <Widget>[EmptyStateText('No defaults yet.')]
              : List<Widget>.generate(store.defaults.length, (i) {
            final d = store.defaults[i];
            return Column(
              children: [
                if (i > 0) Divider(height: 1, color: c.divider),
                ListTile(
                  title: Text(d.actionType,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('Default device: ${d.deviceName}'),
                  trailing: const StatusPill(text: 'Default', tone: StatusTone.blue),
                ),
              ],
            );
          }),
        ),
      );
    }

    // Phrases tab
    if (isDesktop) {
      return MindSyncCard(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    flex: 5,
                    child: Text('When I say',
                        style: TextStyle(fontSize: 12, color: c.secondaryLabel)),
                  ),
                  Expanded(
                    flex: 5,
                    child: Text('It does',
                        style: TextStyle(fontSize: 12, color: c.secondaryLabel)),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text('Added',
                        style: TextStyle(fontSize: 12, color: c.secondaryLabel)),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: c.divider),
            if (store.phrases.isEmpty)
              const EmptyStateText('No taught phrases yet.')
            else
              ...List.generate(store.phrases.length, (i) {
              final p = store.phrases[i];
              final sel = p.id == _selectedPhraseId;
              return Column(
                children: [
                  if (i > 0) Divider(height: 1, color: c.divider),
                  InkWell(
                    onTap: () => _selectPhrase(p),
                    child: Container(
                      color: sel ? c.blueSelected : Colors.transparent,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 13),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 5,
                            child: Text(
                              '"${p.phrase}"',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: c.label,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 5,
                            child: Text(
                              p.actionSummary,
                              style: TextStyle(
                                fontSize: 13.5,
                                color: c.label,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text(
                              p.addedLabel,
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
      );
    }

    return MindSyncCard(
      child: Column(
        children: store.phrases.isEmpty
            ? const <Widget>[EmptyStateText('No taught phrases yet.')]
            : List<Widget>.generate(store.phrases.length, (i) {
          final p = store.phrases[i];
          return Column(
            children: [
              if (i > 0) Divider(height: 1, color: c.divider),
              ListTile(
                title: Text(
                  '"${p.phrase}"',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: c.label,
                  ),
                ),
                subtitle: Text(
                  p.actionSummary,
                  style: TextStyle(fontSize: 13, color: c.secondaryLabel),
                ),
                trailing: Icon(Icons.chevron_right_rounded,
                    color: c.secondaryLabel),
                onTap: () {
                  if (p.isRoutine) {
                    final matches =
                        store.routines.where((r) => r.name == p.phrase).toList();
                    if (matches.isNotEmpty) {
                      openFlow<void>(context, (_) => EditRoutineScreen( store: store, routine: matches.first, ));
                    }
                  } else {
                    openFlow<void>(context, (_) => TeachPhraseScreen( store: store, existing: p, ));
                  }
                },
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildDesktopEditor(BuildContext context) {
    final c = context.msColors;
    final store = widget.store;
    final firstWord = _phraseCtrl.text.trim().split(' ').firstOrNull ?? 'ping';
    final who = _entityCtrl.text.trim().isEmpty ? 'a contact' : _entityCtrl.text.trim();
    final tryPreview = '$firstWord $who';
    final actionVerb = _actionId == 'call_contact'
        ? 'call $who'
        : (_actionId == 'send_message' ? 'message $who' : 'open ${_entityCtrl.text}');

    return MindSyncCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Edit',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: c.label,
            ),
          ),
          const SizedBox(height: 12),
          const SectionLabel('When I say'),
          TextField(
            controller: _phraseCtrl,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          const SectionLabel('It should'),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.divider, width: 0.8),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _actionId,
                isExpanded: true,
                items: const [
                  DropdownMenuItem(
                    value: 'call_contact',
                    child: Text('Call a contact'),
                  ),
                  DropdownMenuItem(
                    value: 'send_message',
                    child: Text('Send a message'),
                  ),
                  DropdownMenuItem(
                    value: 'open_app',
                    child: Text('Open an app'),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _actionId = v);
                },
              ),
            ),
          ),
          const SizedBox(height: 12),
          SectionLabel(
            _actionId == 'open_app' ? 'App' : 'Contact',
          ),
          TextField(controller: _entityCtrl),
          const SizedBox(height: 14),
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
                  'Try "$tryPreview"',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: c.label,
                  ),
                ),
                const SizedBox(height: 6),
                StatusPill(
                  text: 'Would $actionVerb',
                  tone: StatusTone.green,
                  icon: Icons.check_rounded,
                  compact: true,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: PrimaryButton(
                  label: 'Save',
                  height: 42,
                  onPressed: () {
                    store.saveTaughtPhrase(
                      existingId: _selectedPhraseId,
                      phrase: _phraseCtrl.text.trim(),
                      actionId: _actionId,
                      actionLabel: _actionId,
                      entityLabel: 'Contact',
                      entityValue: _entityCtrl.text.trim(),
                    );
                    showAppToast(
                      context,
                      'Saved to your personal overlay',
                      icon: Icons.check_circle_rounded,
                    );
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DestructiveSoftButton(
                  label: 'Forget it',
                  height: 42,
                  onPressed: _selectedPhraseId == null
                      ? null
                      : () {
                          store.forgetPhrase(_selectedPhraseId!);
                          setState(() {
                            _selectedPhraseId = store.phrases.firstOrNull?.id;
                          });
                        },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Screen 28: Teach a phrase
class TeachPhraseScreen extends StatefulWidget {
  const TeachPhraseScreen({
    super.key,
    required this.store,
    this.existing,
    this.initialPhrase,
  });

  final MindSyncStore store;
  final TaughtPhrase? existing;
  final String? initialPhrase;

  @override
  State<TeachPhraseScreen> createState() => _TeachPhraseScreenState();
}

class _TeachPhraseScreenState extends State<TeachPhraseScreen> {
  late TextEditingController _phraseCtrl;
  late TextEditingController _contactCtrl;
  String _actionId = 'call_contact';

  @override
  void initState() {
    super.initState();
    _phraseCtrl = TextEditingController(
      text: widget.existing?.phrase ?? widget.initialPhrase ?? '',
    );
    _contactCtrl = TextEditingController(
      text: widget.existing?.entityValue ?? '',
    );
    _actionId = widget.existing?.actionId ?? 'call_contact';
  }

  @override
  void dispose() {
    _phraseCtrl.dispose();
    _contactCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final firstWord = _phraseCtrl.text.trim().split(' ').firstOrNull ?? 'ping';
    final who = _contactCtrl.text.trim().isEmpty ? 'a contact' : _contactCtrl.text.trim();
    final tryText = '$firstWord $who';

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
                    backLabel: 'Teach',
                    title: 'Teach a phrase',
                    onBack: () => closeFlow(context),
                  ),
                  const SizedBox(height: 18),
                  const SectionLabel('When I say'),
                  TextField(
                    controller: _phraseCtrl,
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 14),
                  const SectionLabel('It should'),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.divider, width: 0.8),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _actionId,
                        isExpanded: true,
                        items: const [
                          DropdownMenuItem(
                            value: 'call_contact',
                            child: Text('Call a contact'),
                          ),
                          DropdownMenuItem(
                            value: 'send_message',
                            child: Text('Send a message'),
                          ),
                          DropdownMenuItem(
                            value: 'open_app',
                            child: Text('Open an app'),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _actionId = v);
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  SectionLabel(_actionId == 'open_app' ? 'App' : 'Contact'),
                  TextField(controller: _contactCtrl),
                  const SizedBox(height: 14),
                  MindSyncCard(
                    padding: const EdgeInsets.all(14),
                    child: SizedBox(
                      width: double.infinity,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Try it',
                            style: TextStyle(fontSize: 12, color: c.secondaryLabel),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '"$tryText"',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: c.label,
                            ),
                          ),
                          const SizedBox(height: 8),
                          StatusPill(
                            text: 'Would call $who',
                            tone: StatusTone.green,
                            icon: Icons.check_rounded,
                            compact: true,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  const PrivacyNoteRow(
                    icon: Icons.shield_outlined,
                    text:
                        'Understanding is not permission. Sending, deleting and paying still ask you.',
                  ),
                  const Spacer(),
                  PrimaryButton(
                    label: 'Save',
                    onPressed: () {
                      widget.store.saveTaughtPhrase(
                        existingId: widget.existing?.id,
                        phrase: _phraseCtrl.text.trim(),
                        actionId: _actionId,
                        actionLabel: _actionId,
                        entityLabel: 'Contact',
                        entityValue: _contactCtrl.text.trim(),
                      );
                      closeFlow(context);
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

/// Screen 29: Edit routine
class EditRoutineScreen extends StatefulWidget {
  const EditRoutineScreen({
    super.key,
    required this.store,
    required this.routine,
  });

  final MindSyncStore store;
  final TaughtRoutine routine;

  @override
  State<EditRoutineScreen> createState() => _EditRoutineScreenState();
}

class _EditRoutineScreenState extends State<EditRoutineScreen> {
  late TextEditingController _nameCtrl;
  late List<String> _steps;
  late String _runsOn;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.routine.name);
    _steps = List.from(widget.routine.steps);
    _runsOn = widget.routine.runsOn;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  void _addStep() {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add a step'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. Lock the screen'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              if (ctrl.text.trim().isNotEmpty) {
                setState(() => _steps.add(ctrl.text.trim()));
              }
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
                    backLabel: 'Teach',
                    title: 'Edit routine',
                    onBack: () => closeFlow(context),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('Name'),
                  TextField(controller: _nameCtrl),
                  const SizedBox(height: 16),
                  const SectionLabel('STEPS', uppercase: true),
                  MindSyncCard(
                    child: Column(
                      children: [
                        ...List.generate(_steps.length, (i) {
                          return Column(
                            children: [
                              if (i > 0) Divider(height: 1, color: c.divider),
                              ListTile(
                                dense: true,
                                leading: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.drag_indicator_rounded,
                                        size: 16, color: c.tertiaryLabel),
                                    const SizedBox(width: 6),
                                    Text(
                                      '${i + 1}',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: c.blue,
                                      ),
                                    ),
                                  ],
                                ),
                                title: Text(
                                  _steps[i],
                                  style: const TextStyle(fontWeight: FontWeight.w500),
                                ),
                                trailing: IconButton(
                                  icon: Icon(Icons.close_rounded,
                                      size: 18, color: c.secondaryLabel),
                                  onPressed: () =>
                                      setState(() => _steps.removeAt(i)),
                                ),
                              ),
                            ],
                          );
                        }),
                        Divider(height: 1, color: c.divider),
                        ListTile(
                          dense: true,
                          title: Text(
                            '+ Add a step',
                            style: TextStyle(
                              color: c.blue,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onTap: _addStep,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SectionLabel('Runs on'),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.divider, width: 0.8),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: (_runsOn == 'This phone' ||
                                widget.store.devices.any((d) => d.name == _runsOn))
                            ? _runsOn
                            : 'This phone',
                        isExpanded: true,
                        items: [
                          const DropdownMenuItem(
                              value: 'This phone', child: Text('This phone')),
                          for (final d in widget.store.devices)
                            if (d.name != 'This phone')
                              DropdownMenuItem(value: d.name, child: Text(d.name)),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _runsOn = v);
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const PrivacyNoteRow(
                    icon: Icons.shield_outlined,
                    text: 'Steps that delete, send or spend still ask you each time.',
                  ),
                  const Spacer(),
                  PrimaryButton(
                    label: 'Save routine',
                    onPressed: () {
                      widget.store.saveRoutine(
                        existingId: widget.routine.id,
                        name: _nameCtrl.text.trim(),
                        steps: _steps,
                        runsOn: _runsOn,
                      );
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

/// Screen 30: Fix a mistake ("What went wrong?")
class FixMistakeScreen extends StatefulWidget {
  const FixMistakeScreen({
    super.key,
    required this.store,
    required this.commandText,
    required this.ranOn,
  });

  final MindSyncStore store;
  final String commandText;
  final String ranOn;

  @override
  State<FixMistakeScreen> createState() => _FixMistakeScreenState();
}

class _FixMistakeScreenState extends State<FixMistakeScreen> {
  bool _wrongDevice = true;
  String? _selectedDevice;
  bool _useForThisKind = true;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final deviceNames = widget.store.devices
        .where((d) => !d.isPhone)
        .map((d) => d.name)
        .toList();
    final selectedDevice = deviceNames.contains(_selectedDevice)
        ? _selectedDevice
        : (deviceNames.isEmpty ? null : deviceNames.first);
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
                    backLabel: 'Close',
                    title: 'What went wrong?',
                    onBack: () => closeFlow(context),
                  ),
                  const SizedBox(height: 16),
                  MindSyncCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    child: Column(
                      children: [
                        KeyValueRow(label: 'You said', value: widget.commandText),
                        Divider(height: 1, color: c.divider),
                        KeyValueRow(label: 'It ran on', value: widget.ranOn),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  MindSyncCard(
                    onTap: () => setState(() => _wrongDevice = true),
                    padding: const EdgeInsets.all(14),
                    borderColor: _wrongDevice ? c.blue : null,
                    borderWidth: _wrongDevice ? 1.5 : 0.8,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              _wrongDevice
                                  ? Icons.check_circle_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              color: _wrongDevice ? c.blue : c.tertiaryLabel,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Wrong device',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: c.label,
                                    ),
                                  ),
                                  Text(
                                    'It should have run on another computer.',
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
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: c.surfaceSecondary,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.divider),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: selectedDevice,
                              isExpanded: true,
                              items: widget.store.devices
                                  .where((d) => !d.isPhone)
                                  .map((d) => DropdownMenuItem(
                                        value: d.name,
                                        child: Text(d.name),
                                      ))
                                  .toList(),
                              onChanged: (v) {
                                if (v != null) {
                                  setState(() => _selectedDevice = v);
                                }
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  MindSyncCard(
                    onTap: () => setState(() => _wrongDevice = false),
                    padding: const EdgeInsets.all(14),
                    borderColor: !_wrongDevice ? c.blue : null,
                    borderWidth: !_wrongDevice ? 1.5 : 0.8,
                    child: Row(
                      children: [
                        Icon(
                          !_wrongDevice
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          color: !_wrongDevice ? c.blue : c.tertiaryLabel,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'I meant something else',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              ),
                              Text(
                                'Tell it what you wanted. It will remember.',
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
                  const SizedBox(height: 10),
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
                                'Use ${selectedDevice ?? 'a device'} for this kind of command',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: c.label,
                                ),
                              ),
                              Text(
                                'You can change this later in Teach.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.secondaryLabel,
                                ),
                              ),
                            ],
                          ),
                        ),
                        MindSyncSwitch(
                          value: _useForThisKind,
                          onChanged: (v) => setState(() => _useForThisKind = v),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  PrimaryButton(
                    label: _wrongDevice
                        ? 'Run again on ${selectedDevice ?? 'a device'}'
                        : 'Teach what I meant',
                    onPressed: () {
                      if (_wrongDevice) {
                        final chosen = selectedDevice;
                        if (chosen != null && _useForThisKind) {
                          widget.store.setDeviceDefault(
                            widget.commandText,
                            chosen,
                          );
                        }
                        // If the chosen device is gone, fall through to normal routing.
                        final matches = chosen == null
                            ? const <DeviceInfo>[]
                            : widget.store.devices
                                .where((d) => d.name == chosen)
                                .toList();
                        closeFlow(context);
                        handleMindSyncCommand(
                          context,
                          widget.store,
                          widget.commandText,
                          forcedDeviceId: matches.isEmpty ? null : matches.first.id,
                        );
                      } else {
                        Navigator.of(context).pushReplacement(
                          MaterialPageRoute(
                            builder: (_) => TeachPhraseScreen(
                              store: widget.store,
                              initialPhrase: widget.commandText,
                            ),
                          ),
                        );
                      }
                    },
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: () => closeFlow(context),
                      child: Text('Not now', style: TextStyle(color: c.blue)),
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
