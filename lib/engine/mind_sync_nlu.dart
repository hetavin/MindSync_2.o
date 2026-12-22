import '../services/command_routing.dart';
import 'models.dart';
import 'pc_commands.dart';

enum NluOutcomeKind {
  readyPlan,
  needsDeviceChoice,
  needsReviewBeforeSending,
  targetOffline,
  notUnderstood,
  informationLookup,
}

class NluResult {
  const NluResult({
    required this.kind,
    required this.commandText,
    this.plan,
    this.targetDevice,
    this.candidateDevices = const [],
    this.understoodAs,
    this.answerPayload,
    this.fromOverlay = false,
  });

  final NluOutcomeKind kind;
  final String commandText;
  final ExecutionPlan? plan;
  final DeviceInfo? targetDevice;
  final List<DeviceInfo> candidateDevices;
  final String? understoodAs;
  final AnswerPayload? answerPayload;
  final bool fromOverlay;
}

/// Overlay-first planner + deterministic target matcher + Google lookup router.
/// Mirrors "Teach once", "Choosing the target", and "Information lookup" in design doc.
class MindSyncNlu {
  NluResult understand({
    required String text,
    required String defaultDeviceId,
    required List<DeviceInfo> devices,
    required List<TaughtPhrase> phrases,
    required List<TaughtAlias> aliases,
    required List<TaughtRoutine> routines,
    required List<DeviceDefault> defaults,
    required bool webLookupsEnabled,
    required String searchScopeLabel,
    String? forcedDeviceId,
  }) {
    final trimmed = text.trim();
    final lower = trimmed.toLowerCase();

    // 1. Check taught routines (exact match)
    for (final r in routines) {
      if (lower == r.name.toLowerCase()) {
        final target = _resolveDeviceByName(r.runsOn, devices) ??
            _defaultDevice(devices, defaultDeviceId);
        // The device this routine ran on no longer exists: fall through.
        if (target == null) continue;
        final steps = <PlanStep>[];
        for (var i = 0; i < r.steps.length; i++) {
          steps.add(PlanStep(
            id: 's${i + 1}',
            tool: 'app.open',
            title: r.steps[i],
            args: {'name': r.steps[i]},
            dependsOn: i == 0 ? [] : ['s$i'],
          ));
        }
        return NluResult(
          kind: NluOutcomeKind.readyPlan,
          commandText: trimmed,
          plan: ExecutionPlan(goal: r.name, steps: steps, targetDeviceId: target.id),
          targetDevice: target,
          understoodAs: 'Routine · ${r.name} · ${r.steps.length} steps',
          fromOverlay: true,
        );
      }
    }

    // 2. Check taught phrases (exact or slot pattern match, e.g. "ping <name>" -> "ping {contact}")
    for (final p in phrases) {
      final pLower = p.phrase.toLowerCase();
      if (lower == pLower) {
        final target = _thisDeviceOrFirst(devices);
        if (target == null) continue;
        return NluResult(
          kind: NluOutcomeKind.readyPlan,
          commandText: trimmed,
          plan: ExecutionPlan(
            goal: p.actionSummary,
            steps: [
              PlanStep(
                id: 's1',
                tool: p.actionId == 'call_contact' ? 'phone.call' : 'app.open',
                title: p.actionSummary,
                args: {'name': p.entityValue},
              ),
            ],
            targetDeviceId: target.id,
          ),
          targetDevice: target,
          understoodAs: '${p.actionSummary} · taught phrase',
          fromOverlay: true,
        );
      }
      // Simple slot pattern: verb + entity slot (e.g. "ping <name>" -> "ping <other name>")
      final tokens = pLower.split(' ');
      final inputTokens = lower.split(' ');
      if (p.actionId == 'call_contact' &&
          tokens.length == 2 &&
          inputTokens.length >= 2 &&
          tokens.first == inputTokens.first &&
          p.entityValue.isNotEmpty) {
        final slotVal = trimmed.substring(tokens.first.length).trim();
        final resolvedSlot = _resolveAlias(slotVal, aliases);
        final target = _thisDeviceOrFirst(devices);
        if (target == null) continue;
        return NluResult(
          kind: NluOutcomeKind.readyPlan,
          commandText: trimmed,
          plan: ExecutionPlan(
            goal: '${p.actionSummary.split(' ').first} $resolvedSlot',
            steps: [
              PlanStep(
                id: 's1',
                tool: p.actionId == 'call_contact' ? 'phone.call' : 'app.open',
                title: 'Call $resolvedSlot',
                args: {'name': resolvedSlot},
              ),
            ],
            targetDeviceId: target.id,
          ),
          targetDevice: target,
          understoodAs: 'Call $resolvedSlot · from pattern "${p.phrase}"',
          fromOverlay: true,
        );
      }
    }

    // 3. Explicit unknown / coffee demo case
    if (lower.contains('coffee') || lower.contains('order my usual')) {
      return NluResult(
        kind: NluOutcomeKind.notUnderstood,
        commandText: trimmed,
      );
    }

    // 4. Question / information lookup (deterministic question rule)
    final isQuestion = lower.endsWith('?') ||
        lower.startsWith('what ') ||
        lower.startsWith('who ') ||
        lower.startsWith('when ') ||
        lower.startsWith('where ') ||
        lower.startsWith('how ') ||
        lower.contains('tell me about') ||
        lower.contains('search google') ||
        lower.contains('search the web');

    if (isQuestion) {
      if (!webLookupsEnabled) {
        return NluResult(
          kind: NluOutcomeKind.notUnderstood,
          commandText: trimmed,
        );
      }
      final payload = _buildLookupAnswer(trimmed, searchScopeLabel);
      return NluResult(
        kind: NluOutcomeKind.informationLookup,
        commandText: trimmed,
        answerPayload: payload,
        understoodAs: 'Web search · ${payload.question}',
      );
    }

    // No devices signed in (or the forced device is gone): nothing can run.
    if (devices.isEmpty) {
      return NluResult(kind: NluOutcomeKind.notUnderstood, commandText: trimmed);
    }

    // 5. Determine target device (forced > named in command > default > active)
    DeviceInfo? namedTarget;
    if (forcedDeviceId != null) {
      namedTarget = _findDevice(devices, forcedDeviceId);
      if (namedTarget == null) {
        return NluResult(kind: NluOutcomeKind.notUnderstood, commandText: trimmed);
      }
    } else {
      namedTarget = _matchNamedDevice(lower, devices);
    }

    // Ambiguous app open command like "Open Excel" without device specified
    if (namedTarget == null && (lower == 'open excel' || lower.startsWith('open excel'))) {
      final hasDefault = defaults.any((d) => d.actionType.toLowerCase().contains('excel'));
      final candidates = devices.where((d) => !d.isPhone).toList();
      if (!hasDefault && candidates.isNotEmpty) {
        return NluResult(
          kind: NluOutcomeKind.needsDeviceChoice,
          commandText: trimmed,
          candidateDevices: candidates,
        );
      }
    }

    final DeviceInfo target =
        namedTarget ?? _findDevice(devices, defaultDeviceId) ?? devices.first;

    // Check if target is offline
    if (!target.online) {
      return NluResult(
        kind: NluOutcomeKind.targetOffline,
        commandText: trimmed,
        targetDevice: target,
      );
    }

    // 6. Destructive file cleanup plan (matches Screen 11, 12, 13)
    if (lower.contains('delete') || lower.contains('trash') || lower.contains('old downloads')) {
      final plan = ExecutionPlan(
        goal: 'Delete old files in Downloads on ${target.name}',
        targetDeviceId: target.id,
        steps: const [
          PlanStep(
            id: 's1',
            tool: 'fs.find',
            title: 'Find old files',
            args: {'folder': 'Downloads', 'older_than_days': 90},
          ),
          PlanStep(
            id: 's2',
            tool: 'fs.trash',
            title: 'Move files to the Trash',
            args: {
              'folder': 'Downloads/Old',
              'files': '{{steps.s1.output.files}}',
            },
            dependsOn: ['s1'],
          ),
          PlanStep(
            id: 's3',
            tool: 'respond',
            title: 'Show a summary',
            args: {'summary': 'Moved {{steps.s2.output.count}} files to Trash'},
            dependsOn: ['s2'],
          ),
        ],
      );
      return NluResult(
        kind: NluOutcomeKind.needsReviewBeforeSending,
        commandText: trimmed,
        plan: plan,
        targetDevice: target,
        understoodAs: 'Delete files older than 90 days · Downloads · on ${target.name}',
      );
    }

    // What the computer is asked to do, if it is a clear PC request ("lock my pc", "open chrome").
    final pc = parsePcCommand(trimmed);

    // 7. Lock screen. Only a clear lock request, never a word that merely contains "lock" ("block ads").
    if (pc != null && pc.action == 'lock') {
      return NluResult(
        kind: NluOutcomeKind.readyPlan,
        commandText: trimmed,
        targetDevice: target,
        understoodAs: 'Lock the screen · on ${target.name}',
        plan: ExecutionPlan(
          goal: 'Lock the screen',
          targetDeviceId: target.id,
          steps: const [
            PlanStep(
              id: 's1',
              tool: 'system.lock',
              title: 'Lock the screen',
              args: {'confirm': true},
            ),
          ],
        ),
      );
    }

    // 8. Open an app the desktop can open ("open chrome on my pc"): one app.open step, nothing else.
    if (pc != null && desktopAppIds.contains(pc.action)) {
      return NluResult(
        kind: NluOutcomeKind.readyPlan,
        commandText: trimmed,
        targetDevice: target,
        understoodAs: 'Open ${pc.label} · on ${target.name}',
        plan: ExecutionPlan(
          goal: 'Open ${pc.label}',
          targetDeviceId: target.id,
          steps: [
            PlanStep(
              id: 's1',
              tool: 'app.open',
              title: 'Open ${pc.label}',
              args: {'name': pc.action},
            ),
          ],
        ),
      );
    }

    // Demo phrases only (sales, excel, notes). These keep their canned plan. Any other "open ..." request
    // is not understood, rather than sent with a made-up file search.
    final demoOpen = lower.contains('sales') ||
        lower.contains('excel') ||
        (lower.contains('open') && lower.contains('notes'));
    if (demoOpen) {
      final appName = lower.contains('notes')
          ? 'Notes'
          : (lower.contains('excel') || lower.contains('sales') ? 'Excel' : trimmed);
      return NluResult(
        kind: NluOutcomeKind.readyPlan,
        commandText: trimmed,
        targetDevice: target,
        understoodAs: 'Open $appName · on ${target.name}',
        plan: ExecutionPlan(
          goal: trimmed,
          targetDeviceId: target.id,
          steps: [
            const PlanStep(
              id: 's1',
              tool: 'fs.find',
              title: 'Find the file',
              args: {'folder': 'Documents'},
            ),
            PlanStep(
              id: 's2',
              tool: 'app.open',
              title: 'Open $appName',
              args: {'name': appName},
              dependsOn: const ['s1'],
            ),
          ],
        ),
      );
    }

    // Fallback: not understood -> Show me once / Search the web
    return NluResult(
      kind: NluOutcomeKind.notUnderstood,
      commandText: trimmed,
    );
  }

  String _resolveAlias(String value, List<TaughtAlias> aliases) {
    final lower = value.toLowerCase();
    for (final a in aliases) {
      if (a.word.toLowerCase() == lower) {
        return a.mapsTo;
      }
    }
    if (value.isEmpty) return value;
    return value[0].toUpperCase() + value.substring(1);
  }

  DeviceInfo? _matchNamedDevice(String lower, List<DeviceInfo> devices) {
    DeviceInfo? best;
    var bestLen = 0;
    for (final d in devices) {
      final candidates = [d.name, ...d.aliases];
      for (final alias in candidates) {
        final aLower = alias.toLowerCase();
        if (aLower.isNotEmpty && lower.contains(aLower) && aLower.length > bestLen) {
          best = d;
          bestLen = aLower.length;
        }
      }
      if ((lower.contains('macbook') || lower.contains('mac book')) &&
          d.kind == DeviceKind.macos) {
        return d;
      }
    }
    return best;
  }

  DeviceInfo? _resolveDeviceByName(String name, List<DeviceInfo> devices) {
    final lower = name.toLowerCase();
    for (final d in devices) {
      if (d.name.toLowerCase() == lower ||
          (lower.contains('phone') && d.isThisDevice)) {
        return d;
      }
    }
    return null;
  }

  AnswerPayload _buildLookupAnswer(String question, String scope) {
    // No search backend results are invented here; the list stays empty.
    return AnswerPayload(
      question: question,
      answer: '',
      summary: 'No results to show yet.',
      sourceNote: '',
      searchedScope: scope,
      results: const [],
    );
  }

  DeviceInfo? _findDevice(List<DeviceInfo> devices, String id) {
    for (final d in devices) {
      if (d.id == id) return d;
    }
    return null;
  }

  DeviceInfo? _defaultDevice(List<DeviceInfo> devices, String defaultDeviceId) {
    if (devices.isEmpty) return null;
    return _findDevice(devices, defaultDeviceId) ?? devices.first;
  }

  DeviceInfo? _thisDeviceOrFirst(List<DeviceInfo> devices) {
    for (final d in devices) {
      if (d.isThisDevice) return d;
    }
    return devices.isEmpty ? null : devices.first;
  }
}
