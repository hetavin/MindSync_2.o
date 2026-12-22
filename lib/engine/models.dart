import 'dart:async';

/// Effect class of a registered tool.
/// Matches execution-engine-design.md ("read", "write", "destructive", "transfer").
enum ToolEffect { read, write, destructive, transfer }

/// Retry policy for a step (applies only to read or idempotent steps).
class RetryPolicy {
  const RetryPolicy({
    this.maxAttempts = 1,
    this.backoffSeconds = 0.5,
    this.idempotent = false,
  });

  final int maxAttempts;
  final double backoffSeconds;
  final bool idempotent;
}

/// Failure handling strategy per step.
enum OnFailure { abort, continueBranch }

/// Registered tool definition. Effect class lives strictly in the registry, never in plans.
class ToolDef {
  ToolDef({
    required this.name,
    required this.fn,
    this.requiredArgs = const [],
    this.allowedArgs,
    this.effect = ToolEffect.read,
    this.timeoutSeconds = 30.0,
  });

  final String name;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> args) fn;
  final List<String> requiredArgs;
  final Set<String>? allowedArgs;
  final ToolEffect effect;
  final double timeoutSeconds;
}

/// Single step in an ExecutionPlan.
class PlanStep {
  const PlanStep({
    required this.id,
    required this.tool,
    required this.title,
    this.args = const {},
    this.dependsOn = const [],
    this.retry = const RetryPolicy(),
    this.timeoutSeconds,
    this.onFailure = OnFailure.abort,
    this.requiresApprovalOverride = false,
  });

  final String id;
  final String tool;
  final String title;
  final Map<String, dynamic> args;
  final List<String> dependsOn;
  final RetryPolicy retry;
  final double? timeoutSeconds;
  final OnFailure onFailure;
  final bool requiresApprovalOverride;
}

/// Plan JSON v1 equivalent.
class ExecutionPlan {
  const ExecutionPlan({
    this.planVersion = '1',
    required this.goal,
    required this.steps,
    this.targetDeviceId,
  });

  final String planVersion;
  final String goal;
  final List<PlanStep> steps;
  final String? targetDeviceId;
}

enum StepStatus {
  pending,
  waitingApproval,
  running,
  succeeded,
  failed,
  skipped,
  cancelled,
}

class EngineStepState {
  EngineStepState({
    required this.id,
    required this.title,
    required this.tool,
    this.status = StepStatus.pending,
    this.subtitle,
    this.error,
    this.output,
    this.attempts = 0,
    this.durationSeconds,
  });

  final String id;
  final String title;
  final String tool;
  StepStatus status;
  String? subtitle;
  String? error;
  Map<String, dynamic>? output;
  int attempts;
  double? durationSeconds;
}

enum PolicyDecisionType { allow, requireApproval, deny }

class PolicyDecision {
  const PolicyDecision({
    required this.decision,
    required this.ruleId,
    required this.reason,
  });

  final PolicyDecisionType decision;
  final String ruleId;
  final String reason;
}

class ApprovalRequest {
  ApprovalRequest({
    required this.approvalId,
    required this.runId,
    required this.stepId,
    required this.tool,
    required this.deviceName,
    required this.headline,
    required this.folder,
    required this.sizeSummary,
    required this.fromSummary,
    required this.includes,
    required this.extraCount,
    required this.expiresAt,
    required this.argsHash,
    this.allowAlwaysOption = false,
  });

  final String approvalId;
  final String runId;
  final String stepId;
  final String tool;
  final String deviceName;
  final String headline;
  final String folder;
  final String sizeSummary;
  final String fromSummary;
  final List<String> includes;
  final int extraCount;
  final DateTime expiresAt;
  final String argsHash;
  final bool allowAlwaysOption;
}

enum RunBadgeStatus { needsYou, running, done, failed, answer, denied }

class SearchSourceResult {
  const SearchSourceResult({
    required this.title,
    required this.domain,
    required this.snippet,
  });

  final String title;
  final String domain;
  final String snippet;
}

class AnswerPayload {
  const AnswerPayload({
    required this.question,
    required this.answer,
    required this.summary,
    required this.sourceNote,
    required this.results,
    required this.searchedScope,
  });

  final String question;
  final String answer;
  final String summary;
  final String sourceNote;
  final List<SearchSourceResult> results;
  final String searchedScope;
}

class RunRecord {
  RunRecord({
    required this.runId,
    required this.commandText,
    required this.deviceId,
    required this.deviceName,
    required this.sentFrom,
    required this.startedLabel,
    required this.timeAgo,
    required this.groupDay,
    required this.status,
    required this.steps,
    this.understoodAs,
    this.progress = 1.0,
    this.isRemote = false,
    this.approval,
    this.answer,
    this.expiresNote,
    this.signedNote,
  });

  final String runId;
  final String commandText;
  String deviceId;
  String deviceName;
  final String sentFrom;
  final String startedLabel;
  String timeAgo;
  final String groupDay; // 'TODAY' or 'YESTERDAY'
  RunBadgeStatus status;
  List<EngineStepState> steps;
  String? understoodAs;
  double progress;
  bool isRemote;
  ApprovalRequest? approval;
  AnswerPayload? answer;
  String? expiresNote;
  String? signedNote;
}

enum DeviceKind { phone, windows, macos, linux }

class DeviceInfo {
  DeviceInfo({
    required this.id,
    required this.name,
    required this.platformLabel,
    required this.kind,
    required this.online,
    required this.lastSeen,
    this.isThisDevice = false,
    this.acceptsRemoteCommands = false,
    this.aliases = const [],
    this.allowedFolders = const ['Documents'],
    this.openAppsPolicy = 'Allowed',
    this.deleteFilesPolicy = 'Asks you',
    this.canSeeFileNames = true,
    this.canTakeFiles = false,
    this.canReceiveFiles = true,
  });

  final String id;
  final String name;
  final String platformLabel;
  final DeviceKind kind;
  bool online;
  String lastSeen;
  final bool isThisDevice;
  bool acceptsRemoteCommands;
  List<String> aliases;
  List<String> allowedFolders;
  String openAppsPolicy;
  String deleteFilesPolicy;
  bool canSeeFileNames;
  bool canTakeFiles;
  bool canReceiveFiles;

  bool get isPhone => kind == DeviceKind.phone;
}

class FileEntry {
  const FileEntry({
    required this.id,
    required this.name,
    required this.isFolder,
    required this.metaText,
    required this.dateLabel,
    this.sizeBytes = 0,
    this.folderItemsCount = 0,
  });

  final String id;
  final String name;
  final bool isFolder;
  final String metaText;
  final String dateLabel;
  final int sizeBytes;
  final int folderItemsCount;
}

class FileTransferJob {
  FileTransferJob({
    required this.id,
    required this.fileName,
    required this.sourceDeviceName,
    required this.destDeviceName,
    required this.totalLabel,
    required this.transferredLabel,
    required this.progress,
    this.completed = false,
    this.cancelled = false,
  });

  final String id;
  final String fileName;
  final String sourceDeviceName;
  final String destDeviceName;
  final String totalLabel;
  String transferredLabel;
  double progress;
  bool completed;
  bool cancelled;

  /// Set when a real download fails; the reason to show.
  String? error;

  /// Where a real download was saved once it finished.
  String? savedPath;
}

class TaughtPhrase {
  TaughtPhrase({
    required this.id,
    required this.phrase,
    required this.actionId,
    required this.actionSummary,
    required this.entityLabel,
    required this.entityValue,
    required this.addedLabel,
    this.isRoutine = false,
    this.stepsCount = 0,
  });

  final String id;
  String phrase;
  String actionId;
  String actionSummary;
  String entityLabel;
  String entityValue;
  String addedLabel;
  bool isRoutine;
  int stepsCount;
}

class TaughtAlias {
  TaughtAlias({
    required this.id,
    required this.word,
    required this.mapsTo,
    required this.category,
  });

  final String id;
  String word;
  String mapsTo;
  String category;
}

class TaughtRoutine {
  TaughtRoutine({
    required this.id,
    required this.name,
    required this.steps,
    required this.runsOn,
  });

  final String id;
  String name;
  List<String> steps;
  String runsOn;
}

class DeviceDefault {
  DeviceDefault({
    required this.id,
    required this.actionType,
    required this.deviceName,
  });

  final String id;
  String actionType;
  String deviceName;
}

class AlwaysAllowRule {
  AlwaysAllowRule({
    required this.id,
    required this.title,
    required this.expiryLabel,
  });

  final String id;
  final String title;
  final String expiryLabel;
}
