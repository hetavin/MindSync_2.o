/// "open wifi settings on my PC" / "lock my pc": the safe list of things the chat may open,
/// close or lock on a connected Windows PC. Rule-based; nothing here calls a language model.
class PcCommand {
  const PcCommand(this.action, this.label, [this.deviceHint = '', this.app]);

  final String action;
  final String label;

  /// A device the user named ("on Viper"); empty when none was named.
  final String deviceHint;

  /// For "close": the app to close. For "open_app": the installed app's name.
  final String? app;

  /// Locking the screen is the sensitive one: it happens at once.
  bool get sensitive => action == 'lock';

  /// What the PC is sent.
  Map<String, dynamic> get payload => switch (action) {
        'close' || 'open_app' => {'action': action, 'app': app},
        _ => {'action': action},
      };
}

// Apps "close X" may close (the PC has the same list; never File Explorer).
const _settingsPages = {'settings', 'wifi', 'bluetooth', 'display', 'sound', 'battery', 'update', 'apps'};
const _closable = {'settings', 'notepad', 'calculator', 'task_manager', 'chrome', 'edge', 'brave', 'vscode', 'terminal', 'docker_desktop', 'firefox', 'safari'};

/// (id, label, pattern) — checked in order, most specific first.
final _actions = <(String, String, RegExp)>[
  ('task_manager', 'Task Manager', RegExp(r'\btask\s*manager\b|\bactivity\s*monitor\b')),
  ('control_panel', 'Control Panel', RegExp(r'\bcontrol\s*panel\b')),
  ('wifi', 'Wi-Fi settings', RegExp(r'\bwi-?\s?fi\b|\bwireless\b|\bnetwork\b|\binternet settings?\b')),
  ('bluetooth', 'Bluetooth settings', RegExp(r'\bbluetooth\b')),
  ('sound', 'Sound settings', RegExp(r'\bsound\b|\baudio\b|\bvolume\b|\bspeakers?\b')),
  ('battery', 'Power & battery settings', RegExp(r'\bbattery\b|\bpower\b')),
  ('update', 'System updates', RegExp(r'\bupdates?\b')),
  ('apps', 'Installed apps', RegExp(r'\binstalled apps\b|\bapps (?:and|&) features\b|\bapps? settings?\b|\bprograms\b')),
  ('display', 'Display settings', RegExp(r'\bdisplay\b|\bbrightness\b|\bmonitor\b|\bscreen settings?\b')),
  ('notepad', 'Notepad', RegExp(r'\bnotepad\b|\btext\s*edit\b')),
  ('calculator', 'Calculator', RegExp(r'\bcalc(?:ulator)?\b')),
  ('explorer', 'File Explorer', RegExp(r'\b(?:file\s*)?explorer\b|\bthis pc\b|\bmy computer\b|\bfinder\b|^files$')),
  ('vscode', 'VS Code', RegExp(r'\bvs\s*code\b|\bvisual studio code\b|\bvscode\b')),
  ('docker_desktop', 'Docker Desktop', RegExp(r'\bdocker\b')),
  ('brave', 'Brave', RegExp(r'\bbrave\b')),
  ('firefox', 'Firefox', RegExp(r'\b(?:mozilla\s+)?firefox\b')),
  ('safari', 'Safari', RegExp(r'\bsafari\b')),
  ('terminal', 'Terminal', RegExp(r'\bterminal\b|\bpowershell\b')),
  ('chrome', 'Google Chrome', RegExp(r'\bchrome\b')),
  ('edge', 'Microsoft Edge', RegExp(r'\bedge\b')),
  ('browser', 'Web browser', RegExp(r'\bbrowser\b|\bgoogle\b|\binternet\b')),
  ('settings', 'Settings', RegExp(r'\bsettings?\b')),
];

final _command = RegExp(
  r'^(?:(?:please|hey|ok|can you|could you|pls)[\s,]+)*(open|launch|start|show|run|bring up|lock|close|quit|exit|shut down|shut)\s+(?:me\s+|up\s+)?(?:the\s+|my\s+)?(.+?)(?:\s+(?:on|in|at)\s+(?:my\s+|the\s+)?(.+?))?(?:\s+please)?\s*[.!?]*$',
  caseSensitive: false,
);
final _pcWords = RegExp(r'^(?:windows\s+)?(?:pc|computer|laptop|desktop|system|machine)$', caseSensitive: false);
final _lockTarget = RegExp(r'^(?:it|screen|(?:windows\s+)?(?:pc|computer|laptop|desktop|system))$');

/// The request to open, close or lock something on a PC, or null when [text] is not one.
PcCommand? parsePcCommand(String text) {
  final m = _command.firstMatch(text.trim());
  if (m == null) return null;
  final verb = m.group(1)!.toLowerCase();
  final what = m.group(2)!.toLowerCase().trim();
  final where = (m.group(3) ?? '').trim();
  final hint = where.isNotEmpty && !_pcWords.hasMatch(where) ? where : '';
  if (verb == 'lock') {
    return _lockTarget.hasMatch(what) ? PcCommand('lock', 'Lock screen', hint) : null;
  }
  if (const {'close', 'quit', 'exit', 'shut', 'shut down'}.contains(verb)) {
    for (final (id, label, re) in _actions) {
      if (!re.hasMatch(what)) continue;
      final app = _settingsPages.contains(id) ? 'settings' : id;
      if (!_closable.contains(app)) return null;
      final appLabel = app == 'settings' ? 'Settings' : label;
      return PcCommand('close', appLabel, hint, app);
    }
    return null;
  }
  if (RegExp(r'^lock\s*screen$').hasMatch(what)) return const PcCommand('lock', 'Lock screen');
  for (final (id, label, re) in _actions) {
    if (re.hasMatch(what)) return PcCommand(id, label, hint);
  }
  return null;
}
