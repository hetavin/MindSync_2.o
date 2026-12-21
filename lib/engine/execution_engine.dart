import 'dart:async';
import 'dart:convert';
import 'models.dart';

class PermanentError implements Exception {
  PermanentError(this.message);
  final String message;

  @override
  String toString() => 'PermanentError: $message';
}

class PlanError implements Exception {
  PlanError(this.errors);
  final List<String> errors;

  @override
  String toString() => errors.join('; ');
}

/// Deterministic Policy Gate (no LLM anywhere in this path).
class PolicyGate {
  PolicyDecision decide({
    required PlanStep step,
    required ToolDef tool,
    required Map<String, dynamic> resolvedArgs,
    required bool remoteCommandsAllowed,
    required bool allowAlwaysOpenApps,
    required List<String> allowedFolders,
  }) {
    // Deleting files and transfers always require explicit approval.
    if (tool.effect == ToolEffect.destructive ||
        step.tool == 'fs.delete' ||
        step.tool == 'fs.trash') {
      return const PolicyDecision(
        decision: PolicyDecisionType.requireApproval,
        ruleId: 'delete-needs-approval',
        reason: 'Deleting files always asks for your approval.',
      );
    }

    if (tool.effect == ToolEffect.transfer ||
        step.tool == 'fs.send' ||
        step.tool == 'fs.fetch') {
      return const PolicyDecision(
        decision: PolicyDecisionType.requireApproval,
        ruleId: 'transfer-needs-approval',
        reason: 'File transfers always require biometric confirmation.',
      );
    }

    if (step.tool == 'script.run') {
      return const PolicyDecision(
        decision: PolicyDecisionType.deny,
        ruleId: 'scripts-blocked',
        reason: 'Running arbitrary scripts is blocked on remote commands.',
      );
    }

    if (!remoteCommandsAllowed) {
      return const PolicyDecision(
        decision: PolicyDecisionType.deny,
        ruleId: 'remote-disabled',
        reason: 'Remote commands are turned off on the target device.',
      );
    }

    if (step.requiresApprovalOverride) {
      return const PolicyDecision(
        decision: PolicyDecisionType.requireApproval,
        ruleId: 'plan-requires-approval',
        reason: 'Plan requested confirmation before executing.',
      );
    }

    if (step.tool == 'fs.list' || step.tool == 'fs.find') {
      final folder = resolvedArgs['folder']?.toString() ?? '';
      if (folder.contains('..') ||
          folder.toLowerCase().contains('.ssh') ||
          folder.toLowerCase().contains('system32')) {
        return const PolicyDecision(
          decision: PolicyDecisionType.deny,
          ruleId: 'protected-folder-deny',
          reason: 'Protected folders cannot be accessed remotely.',
        );
      }
      if (allowedFolders.isEmpty ||
          allowedFolders.any(
            (f) => folder.toLowerCase().startsWith(f.toLowerCase()),
          ) ||
          folder.isEmpty) {
        return const PolicyDecision(
          decision: PolicyDecisionType.allow,
          ruleId: 'allowed-folder-read',
          reason: 'Folder is in the device allowed folders list.',
        );
      }
    }

    if (tool.effect == ToolEffect.read ||
        step.tool == 'app.open' && allowAlwaysOpenApps ||
        step.tool == 'system.lock' ||
        step.tool == 'phone.call' ||
        step.tool == 'web.search' ||
        step.tool == 'answer.extract' ||
        step.tool == 'respond') {
      return const PolicyDecision(
        decision: PolicyDecisionType.allow,
        ruleId: 'allow-safe-or-rule',
        reason: 'Permitted by deterministic device policy.',
      );
    }

    if (tool.effect == ToolEffect.write) {
      return const PolicyDecision(
        decision: PolicyDecisionType.allow,
        ruleId: 'workspace-write',
        reason: 'Reversible write within allowed scope.',
      );
    }

    return const PolicyDecision(
      decision: PolicyDecisionType.deny,
      ruleId: 'default-deny',
      reason: 'Denied by default policy.',
    );
  }
}

/// Reference Execution Engine ported to Dart from execution_engine.py.
class ExecutionEngine {
  ExecutionEngine({
    required this.registry,
    PolicyGate? policyGate,
    this.maxParallel = 4,
  }) : policyGate = policyGate ?? PolicyGate();

  final Map<String, ToolDef> registry;
  final PolicyGate policyGate;
  final int maxParallel;

  final List<Map<String, dynamic>> eventLog = [];
  final Map<String, Completer<bool>> _pendingApprovals = {};

  static final RegExp _refPattern = RegExp(
    r'\{\{\s*steps\.([\w-]+)\.output((?:\.[\w-]+)*)\s*\}\}',
  );

  /// Step ids referenced by {{steps.<id>.output...}} templates.
  Set<String> refsIn(dynamic value) {
    if (value is String) {
      return _refPattern.allMatches(value).map((m) => m.group(1)!).toSet();
    }
    if (value is Map) {
      return refsIn(value.values.toList());
    }
    if (value is List) {
      final out = <String>{};
      for (final v in value) {
        out.addAll(refsIn(v));
      }
      return out;
    }
    return {};
  }

  Set<String> stepDeps(PlanStep step) {
    return {...step.dependsOn, ...refsIn(step.args)};
  }

  /// Static validation before anything runs (matches execution_engine.py).
  List<String> validate(ExecutionPlan plan) {
    if (plan.steps.isEmpty) {
      return ['plan.steps must be a non-empty list'];
    }
    final errors = <String>[];
    final ids = plan.steps.map((s) => s.id).toList();
    final counts = <String, int>{};
    for (final id in ids) {
      counts[id] = (counts[id] ?? 0) + 1;
    }
    for (final entry in counts.entries) {
      if (entry.value > 1) {
        errors.add('duplicate step id: ${entry.key}');
      }
    }

    final known = ids.where((i) => i.isNotEmpty).toSet();
    for (final s in plan.steps) {
      if (s.id.isEmpty) {
        errors.add('step without id');
        continue;
      }
      final tool = registry[s.tool];
      if (tool == null) {
        errors.add("${s.id}: unknown tool '${s.tool}'");
      } else {
        for (final req in tool.requiredArgs) {
          if (!s.args.containsKey(req)) {
            errors.add("${s.id}: missing arg '$req' for ${tool.name}");
          }
        }
        if (tool.allowedArgs != null) {
          for (final argKey in s.args.keys) {
            if (!tool.allowedArgs!.contains(argKey) &&
                !tool.requiredArgs.contains(argKey)) {
              errors.add("${s.id}: unexpected arg '$argKey' for ${tool.name}");
            }
          }
        }
      }
      for (final dep in stepDeps(s)) {
        if (!known.contains(dep)) {
          errors.add("${s.id}: depends on unknown step '$dep'");
        }
      }
    }

    // Cycle check (Kahn's algorithm)
    final waiting = <String, Set<String>>{
      for (final s in plan.steps)
        if (s.id.isNotEmpty) s.id: stepDeps(s).intersection(known),
    };
    final queue = waiting.entries
        .where((e) => e.value.isEmpty)
        .map((e) => e.key)
        .toList();
    var done = 0;
    while (queue.isNotEmpty) {
      final n = queue.removeLast();
      done++;
      for (final entry in waiting.entries) {
        if (entry.value.remove(n) && entry.value.isEmpty) {
          queue.add(entry.key);
        }
      }
    }
    if (done < waiting.length) {
      errors.add('dependency cycle detected');
    }
    return errors;
  }

  dynamic _lookup(Map<String, Map<String, dynamic>> outputs, Match m) {
    dynamic cur = outputs[m.group(1)!];
    final path = m.group(2) ?? '';
    for (final key in path.split('.').where((e) => e.isNotEmpty)) {
      if (cur is List) {
        cur = cur[int.parse(key)];
      } else if (cur is Map) {
        cur = cur[key];
      } else {
        throw StateError('Cannot index $key on $cur');
      }
    }
    return cur;
  }

  /// Resolve {{steps.<id>.output...}} templates safely without eval.
  dynamic resolve(dynamic value, Map<String, Map<String, dynamic>> outputs) {
    if (value is String) {
      final whole = _refPattern.firstMatch(value.trim());
      if (whole != null && whole.group(0) == value.trim()) {
        return _lookup(outputs, whole);
      }
      return value.replaceAllMapped(_refPattern, (m) => '${_lookup(outputs, m)}');
    }
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), resolve(v, outputs)));
    }
    if (value is List) {
      return value.map((v) => resolve(v, outputs)).toList();
    }
    return value;
  }

  void resolveApproval(String runId, String stepId, bool approved) {
    final key = '$runId:$stepId';
    final c = _pendingApprovals.remove(key);
    if (c != null && !c.isCompleted) {
      c.complete(approved);
    }
  }

  void _recordEvent(String runId, String stepId, String status, [String? detail]) {
    eventLog.add({
      'run_id': runId,
      'step': stepId,
      'status': status,
      if (detail != null) 'detail': detail,
      'ts': DateTime.now().toIso8601String(),
    });
  }

  /// Execute a validated plan DAG, emitting state updates via [onStepUpdate].
  Future<bool> runPlan({
    required String runId,
    required ExecutionPlan plan,
    required List<EngineStepState> stepStates,
    required void Function() onStepUpdate,
    bool remoteCommandsAllowed = true,
    bool allowAlwaysOpenApps = true,
    List<String> allowedFolders = const ['Documents', 'Downloads'],
    bool Function()? isCancelled,
  }) async {
    final errors = validate(plan);
    if (errors.isNotEmpty) {
      throw PlanError(errors);
    }

    final stateById = {for (final st in stepStates) st.id: st};
    final deps = {for (final s in plan.steps) s.id: stepDeps(s)};
    final running = <String, Future<void>>{};
    var aborted = false;

    Future<void> runStep(PlanStep step) async {
      final st = stateById[step.id]!;
      final tool = registry[step.tool]!;
      final outputs = <String, Map<String, dynamic>>{
        for (final entry in stateById.entries)
          if (entry.value.status == StepStatus.succeeded &&
              entry.value.output != null)
            entry.key: entry.value.output!,
      };

      Map<String, dynamic> resolvedArgs;
      try {
        final raw = resolve(step.args, outputs);
        resolvedArgs = Map<String, dynamic>.from(raw as Map);
      } catch (e) {
        st.status = StepStatus.failed;
        st.error = 'bad reference: $e';
        _recordEvent(runId, step.id, 'failed', st.error);
        onStepUpdate();
        return;
      }

      // Policy gate on resolved arguments
      final decision = policyGate.decide(
        step: step,
        tool: tool,
        resolvedArgs: resolvedArgs,
        remoteCommandsAllowed: remoteCommandsAllowed,
        allowAlwaysOpenApps: allowAlwaysOpenApps,
        allowedFolders: allowedFolders,
      );

      if (decision.decision == PolicyDecisionType.deny) {
        st.status = StepStatus.skipped;
        st.subtitle = decision.reason;
        st.error = decision.reason;
        _recordEvent(runId, step.id, 'skipped', decision.ruleId);
        onStepUpdate();
        return;
      }

      if (decision.decision == PolicyDecisionType.requireApproval) {
        st.status = StepStatus.waitingApproval;
        st.subtitle = 'Waiting for your approval';
        _recordEvent(runId, step.id, 'waiting_approval', decision.ruleId);
        onStepUpdate();

        final completer = Completer<bool>();
        _pendingApprovals['$runId:${step.id}'] = completer;
        final approved = await completer.future;
        if (!approved) {
          st.status = StepStatus.skipped;
          st.subtitle = 'Approval denied';
          st.error = 'approval denied';
          _recordEvent(runId, step.id, 'skipped', 'approval denied');
          onStepUpdate();
          return;
        }
      }

      if (isCancelled != null && isCancelled()) {
        st.status = StepStatus.cancelled;
        onStepUpdate();
        return;
      }

      st.status = StepStatus.running;
      st.subtitle = 'Running...';
      _recordEvent(runId, step.id, 'running');
      onStepUpdate();

      final maxAttempts =
          (tool.effect == ToolEffect.read || step.retry.idempotent)
              ? step.retry.maxAttempts
              : 1;
      var attempt = 0;
      var lastError = '';
      final sw = Stopwatch()..start();

      for (attempt = 1; attempt <= maxAttempts; attempt++) {
        try {
          final timeout = Duration(
            milliseconds:
                ((step.timeoutSeconds ?? tool.timeoutSeconds) * 1000).round(),
          );
          final out = await tool.fn(resolvedArgs).timeout(timeout);
          sw.stop();
          st.status = StepStatus.succeeded;
          st.output = out;
          st.attempts = attempt;
          st.durationSeconds = sw.elapsedMilliseconds / 1000.0;
          st.subtitle = 'Done in ${st.durationSeconds!.toStringAsFixed(1)} s';
          _recordEvent(runId, step.id, 'succeeded');
          onStepUpdate();
          return;
        } on PermanentError catch (e) {
          lastError = e.message;
          break;
        } catch (e) {
          lastError = e.toString();
          if (attempt < maxAttempts) {
            final delayMs =
                (step.retry.backoffSeconds * 1000 * (1 << (attempt - 1))).round();
            await Future<void>.delayed(Duration(milliseconds: delayMs));
          }
        }
      }

      sw.stop();
      st.status = StepStatus.failed;
      st.error = lastError;
      st.subtitle = lastError;
      st.attempts = attempt;
      _recordEvent(runId, step.id, 'failed', lastError);
      onStepUpdate();
    }

    while (true) {
      if (isCancelled != null && isCancelled()) {
        aborted = true;
      }
      var progressed = false;
      for (final step in plan.steps) {
        final st = stateById[step.id]!;
        if (st.status != StepStatus.pending || running.containsKey(step.id)) {
          continue;
        }
        final depStatuses = deps[step.id]!.map((d) => stateById[d]!.status);
        if (depStatuses.any(
          (s) => s == StepStatus.failed || s == StepStatus.skipped,
        )) {
          st.status = StepStatus.skipped;
          st.subtitle = 'Skipped because the step before failed';
          _recordEvent(runId, step.id, 'skipped', 'upstream failed');
          progressed = true;
          onStepUpdate();
        } else if (!aborted &&
            depStatuses.every((s) => s == StepStatus.succeeded)) {
          if (running.length < maxParallel) {
            final f = runStep(step);
            running[step.id] = f;
            unawaited(
              f.whenComplete(() {
                running.remove(step.id);
                if (st.status == StepStatus.failed &&
                    step.onFailure == OnFailure.abort) {
                  aborted = true;
                }
              }),
            );
            progressed = true;
          }
        }
      }

      if (running.isEmpty) {
        if (progressed) continue;
        break;
      }
      await Future.any(running.values);
    }

    for (final step in plan.steps) {
      final st = stateById[step.id]!;
      if (st.status == StepStatus.pending) {
        st.status = StepStatus.cancelled;
        st.subtitle = 'Cancelled';
      }
    }
    onStepUpdate();
    return stateById.values.every((s) => s.status == StepStatus.succeeded);
  }

  static String computeArgsHash(Map<String, dynamic> args) {
    final encoded = jsonEncode(args);
    var hash = 0x811c9dc5;
    for (final code in encoded.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return 'fnv1a_${hash.toRadixString(16).padLeft(8, '0')}';
  }
}
