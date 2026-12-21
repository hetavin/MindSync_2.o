import 'dart:convert';
import 'dart:io';

/// A request that is refused, with the reason shown to the phone.
class RemoteFileError implements Exception {
  RemoteFileError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Windows-style path in one form for comparing: slashes fixed, no trailing slash
/// (except a drive root such as C:\), lower-case so that C:\Users and c:\users match.
String normalizePath(String path) {
  var p = path.trim().replaceAll('/', r'\');
  while (p.length > 3 && p.endsWith(r'\')) {
    p = p.substring(0, p.length - 1);
  }
  return p.toLowerCase();
}

String _withSeparator(String normalized) =>
    normalized.endsWith(r'\') ? normalized : '$normalized\\';

/// The folders this computer shares. Nothing outside them can be listed.
class SharedRoots {
  SharedRoots(Iterable<String> absoluteRoots)
      : _roots = absoluteRoots
            .map(normalizePath)
            .where((r) => r.isNotEmpty)
            .toSet()
            .toList();

  final List<String> _roots;

  bool get isEmpty => _roots.isEmpty;

  /// True when [path] is a shared folder or inside one.
  bool contains(String path) {
    final p = normalizePath(path);
    return _roots.any((r) => p == r || p.startsWith(_withSeparator(r)));
  }

  /// True when [path] is above a shared folder, so the way down to it can be browsed.
  bool leadsToShared(String path) {
    final p = _withSeparator(normalizePath(path));
    return _roots.any((r) => r.startsWith(p));
  }
}

final RegExp _absolutePath = RegExp(r'^[A-Za-z]:[\\/]');

/// Turns the folder names from the app's settings into full paths. A plain name such as
/// "Documents" means that folder in the user's profile; a full path is used as it is.
List<String> sharedRootsFrom(Iterable<String> entries, String profileDir) {
  return [
    for (final entry in entries)
      if (entry.trim().isNotEmpty)
        _absolutePath.hasMatch(entry.trim())
            ? entry.trim()
            : '${profileDir.replaceAll(RegExp(r'[\\/]+$'), '')}\\${entry.trim()}',
  ];
}

/// Answers the phone's requests for this computer's drives and folders.
/// Only the folders in [sharedFolders] are ever listed; everything else is refused.
class RemoteFiles {
  RemoteFiles({
    required this.sharedFolders,
    required this.paused,
    this.wholeComputer = _never,
    String? profileDir,
    this.driveDetails,
  }) : profileDir = profileDir ?? Platform.environment['USERPROFILE'] ?? r'C:\Users\Public';

  static bool _never() => false;

  /// The folder names or full paths the user shared on this computer.
  final List<String> Function() sharedFolders;

  /// True while the user has paused remote access on this computer.
  final bool Function() paused;

  /// True when the whole computer is shared: every drive and folder can be browsed.
  final bool Function() wholeComputer;

  final String profileDir;

  /// Replaces the PowerShell drive query in tests. Each entry has DeviceID, VolumeName, Size, FreeSpace.
  final Future<List<Map<String, dynamic>>> Function()? driveDetails;

  SharedRoots get _roots => SharedRoots([
        ...sharedRootsFrom(sharedFolders(), profileDir),
        if (wholeComputer())
          for (var code = 'A'.codeUnitAt(0); code <= 'Z'.codeUnitAt(0); code++)
            if (Directory('${String.fromCharCode(code)}:\\').existsSync())
              '${String.fromCharCode(code)}:\\',
      ]);

  Future<Map<String, dynamic>> handle(String op, Map<String, dynamic> args) async {
    if (paused()) {
      throw RemoteFileError('Remote access is paused on this computer.');
    }
    switch (op) {
      case 'drives':
        return drives();
      case 'list':
        return list((args['path'] as String?) ?? '');
      default:
        throw RemoteFileError('This computer does not understand that request.');
    }
  }

  /// Every drive on this computer, with its size and free space where Windows reports them.
  /// A drive is browsable when a shared folder is on it.
  Future<Map<String, dynamic>> drives() async {
    final roots = _roots;
    final details = await _detailsByLetter();
    final drives = <Map<String, dynamic>>[];
    for (var code = 'A'.codeUnitAt(0); code <= 'Z'.codeUnitAt(0); code++) {
      final letter = String.fromCharCode(code);
      final root = '$letter:\\';
      if (!Directory(root).existsSync()) continue;
      final info = details[letter];
      drives.add({
        'letter': root,
        'label': info?['label'] ?? '',
        'total': info?['total'],
        'free': info?['free'],
        'browsable': roots.contains(root) || roots.leadsToShared(root),
      });
    }
    return {'drives': drives};
  }

  /// The contents of one folder that is shared or leads to a shared folder.
  /// Folders are listed only when they lead to a share; files only inside a share.
  Map<String, dynamic> list(String path) {
    final roots = _roots;
    final folder = path.trim().replaceAll('/', r'\');
    if (folder.isEmpty) {
      throw RemoteFileError('Choose a drive first.');
    }
    if (!roots.contains(folder) && !roots.leadsToShared(folder)) {
      throw RemoteFileError('This folder is not shared from this computer.');
    }
    final dir = Directory(folder);
    if (!dir.existsSync()) {
      throw RemoteFileError('That folder was not found.');
    }
    final String real;
    try {
      real = dir.resolveSymbolicLinksSync();
    } on FileSystemException {
      throw RemoteFileError('Windows would not open this folder.');
    }
    // A link inside a shared folder must not lead out of it.
    if (!roots.contains(real) && !roots.leadsToShared(real)) {
      throw RemoteFileError('This folder is not shared from this computer.');
    }

    final prefix = folder.endsWith(r'\') ? folder : '$folder\\';
    final entries = <Map<String, dynamic>>[];
    var truncated = false;
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        final name = entity.path.split(RegExp(r'[\\/]')).last;
        if (name.isEmpty) continue;
        final child = '$prefix$name';
        final FileStat stat;
        try {
          stat = entity.statSync();
        } on FileSystemException {
          continue;
        }
        final isDir = stat.type == FileSystemEntityType.directory;
        if (isDir) {
          if (!roots.contains(child) && !roots.leadsToShared(child)) continue;
        } else {
          if (!roots.contains(child)) continue;
        }
        if (entries.length >= 1000) {
          truncated = true;
          break;
        }
        entries.add({
          'name': name,
          'is_dir': isDir,
          'size': isDir ? null : stat.size,
          'modified': stat.modified.toUtc().toIso8601String(),
        });
      }
    } on FileSystemException {
      throw RemoteFileError('Windows would not open this folder.');
    }
    entries.sort((a, b) {
      final dirs = ((b['is_dir'] as bool) ? 1 : 0) - ((a['is_dir'] as bool) ? 1 : 0);
      if (dirs != 0) return dirs;
      return (a['name'] as String).toLowerCase().compareTo((b['name'] as String).toLowerCase());
    });
    return {'path': folder, 'entries': entries, 'truncated': truncated};
  }

  Future<Map<String, Map<String, dynamic>>> _detailsByLetter() async {
    final rows = await _rawDriveDetails();
    final byLetter = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final id = (row['DeviceID'] as String?) ?? '';
      if (id.length < 2) continue;
      byLetter[id.substring(0, 1).toUpperCase()] = {
        'label': (row['VolumeName'] as String?) ?? '',
        'total': _asInt(row['Size']),
        'free': _asInt(row['FreeSpace']),
      };
    }
    return byLetter;
  }

  Future<List<Map<String, dynamic>>> _rawDriveDetails() async {
    final override = driveDetails;
    if (override != null) return override();
    if (!Platform.isWindows) return const [];
    try {
      final result = await Process.run(
        'powershell',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          'Get-CimInstance Win32_LogicalDisk | Select-Object DeviceID,VolumeName,Size,FreeSpace | ConvertTo-Json -Compress',
        ],
      ).timeout(const Duration(seconds: 10));
      if (result.exitCode != 0) return const [];
      final text = (result.stdout as String).trim();
      if (text.isEmpty) return const [];
      final decoded = jsonDecode(text);
      final items = decoded is List ? decoded : [decoded];
      return items.whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      // Without the query the drives are still listed, just without sizes.
      return const [];
    }
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return null;
  }
}
