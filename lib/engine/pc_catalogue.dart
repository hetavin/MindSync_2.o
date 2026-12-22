/// The actions a computer may be asked to do, with the risk of each and the folder
/// permission it needs. An action that is not listed here is refused.
library;

/// How risky an action is. A blocked action is never run.
enum ActionRisk {
  low,
  medium,
  high,
  blocked;

  String get label => switch (this) {
        ActionRisk.low => 'LOW',
        ActionRisk.medium => 'MEDIUM',
        ActionRisk.high => 'HIGH',
        ActionRisk.blocked => 'BLOCKED',
      };
}

class ActionSpec {
  const ActionSpec(this.risk, this.needs, this.verb);

  final ActionRisk risk;

  /// The folder permission the action needs: read, create, edit or delete. Null: none.
  final String? needs;

  /// The short name shown for the action.
  final String verb;
}

const actionCatalogue = <String, ActionSpec>{
  'list_folder': ActionSpec(ActionRisk.low, 'read', 'List folder'),
  'read_file': ActionSpec(ActionRisk.low, 'read', 'Read file'),
  'scan_project': ActionSpec(ActionRisk.low, 'read', 'Scan project'),
  'run_workflow': ActionSpec(ActionRisk.low, null, 'Run workflow'),
  'create_folder': ActionSpec(ActionRisk.medium, 'create', 'Create folder'),
  'create_files': ActionSpec(ActionRisk.medium, 'create', 'Create files'),
  'apply_code_changes': ActionSpec(ActionRisk.high, 'edit', 'Apply code changes'),
  'delete_files': ActionSpec(ActionRisk.high, 'delete', 'Delete files'),
  'run_tests': ActionSpec(ActionRisk.high, 'read', 'Run tests'),
  'run_shell': ActionSpec(ActionRisk.blocked, null, 'Run shell command'),
};

/// The spec for an action id, or null when the catalogue does not list it.
ActionSpec? actionSpec(String id) => actionCatalogue[id];

/// True only for a listed action whose risk is not blocked.
bool isAllowedAction(String id) {
  final spec = actionCatalogue[id];
  return spec != null && spec.risk != ActionRisk.blocked;
}
