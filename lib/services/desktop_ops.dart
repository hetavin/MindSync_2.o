import 'dart:collection';
import 'dart:io';

import 'remote_files.dart';

/// Starts a program on this computer. The desktop ops only ever ask for a fixed program with a fixed
/// argument list; tests pass a fake that records the calls.
abstract class ProcessRunner {
  Future<void> start(String executable, List<String> arguments);
}

/// Starts the program detached, so it keeps running after the request is answered.
class IoProcessRunner implements ProcessRunner {
  const IoProcessRunner();

  @override
  Future<void> start(String executable, List<String> arguments) async {
    await Process.start(executable, arguments, mode: ProcessStartMode.detached);
  }
}

const int _maxSearchResults = 200;
const int _maxSearchFolders = 5000;
const int _maxSearchQuery = 120;

final RegExp _controlChars = RegExp(r'[\x00-\x1f]');
final RegExp _badNameChars = RegExp(r'[<>:"/\\|?*\x00-\x1f]');
final RegExp _deviceName = RegExp(r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\..*)?$', caseSensitive: false);

/// The places a listed app may be installed, tried in order. Null for a name that is not on the list.
List<String>? _appLocations(String name, Map<String, String> env) {
  final system = env['SystemRoot'] ?? r'C:\Windows';
  final programs = env['ProgramFiles'] ?? r'C:\Program Files';
  final programs86 = env['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)';
  final local = env['LOCALAPPDATA'];
  switch (name) {
    case 'notepad':
      return ['$system\\System32\\notepad.exe'];
    case 'calculator':
      return ['$system\\System32\\calc.exe'];
    case 'explorer':
      return ['$system\\explorer.exe'];
    case 'chrome':
      return [
        '$programs\\Google\\Chrome\\Application\\chrome.exe',
        '$programs86\\Google\\Chrome\\Application\\chrome.exe',
        if (local != null) '$local\\Google\\Chrome\\Application\\chrome.exe',
      ];
    case 'edge':
      return [
        '$programs86\\Microsoft\\Edge\\Application\\msedge.exe',
        '$programs\\Microsoft\\Edge\\Application\\msedge.exe',
      ];
    case 'firefox':
      return [
        '$programs\\Mozilla Firefox\\firefox.exe',
        '$programs86\\Mozilla Firefox\\firefox.exe',
      ];
    case 'brave':
      return [
        '$programs\\BraveSoftware\\Brave-Browser\\Application\\brave.exe',
        '$programs86\\BraveSoftware\\Brave-Browser\\Application\\brave.exe',
        if (local != null) '$local\\BraveSoftware\\Brave-Browser\\Application\\brave.exe',
      ];
    default:
      return null;
  }
}

/// The desktop side of the phone's requests: open a listed app, lock the screen, sleep, and create a folder,
/// rename, copy, move or search inside the shared folders. Nothing here runs a shell, closes a process,
/// deletes, overwrites or writes text.
class DesktopOps {
  DesktopOps({
    required this.runner,
    required this.paused,
    bool Function(String path)? exists,
    Map<String, String>? env,
  })  : _exists = exists ?? _fileExists,
        _env = env ?? Platform.environment;

  final ProcessRunner runner;

  /// True while the user has paused remote access on this computer.
  final bool Function() paused;

  final bool Function(String path) _exists;
  final Map<String, String> _env;

  static bool _fileExists(String path) => File(path).existsSync();

  String get _rundll32 => '${_env['SystemRoot'] ?? r'C:\Windows'}\\System32\\rundll32.exe';

  /// Answers one desktop op. [roots] are the shared folders, the same ones RemoteFiles lists from.
  Future<Map<String, dynamic>> handle(String op, Map<String, dynamic> args, SharedRoots roots) async {
    if (paused()) {
      throw RemoteFileError('Remote access is paused on this computer.');
    }
    switch (op) {
      case 'launch':
        return _launch(args);
      case 'system':
        return _system(args);
      case 'mkdir':
        return _mkdir(roots, _text(args['path']));
      case 'rename':
        return _rename(roots, _text(args['path']), _text(args['new_name']));
      case 'copy':
        return _copy(roots, _text(args['src_path']), _text(args['dest_dir']));
      case 'move':
        return _move(roots, _text(args['src_path']), _text(args['dest_dir']));
      case 'search':
        return _search(roots, _text(args['query']), _text(args['root_path']));
      default:
        throw RemoteFileError('This computer does not understand that request.');
    }
  }

  Future<Map<String, dynamic>> _launch(Map<String, dynamic> args) async {
    switch (_text(args['action'])) {
      case 'open_app':
        return _openApp(_text(args['app']));
      case 'lock':
        await _start(_rundll32, const ['user32.dll,LockWorkStation']);
        return {'action': 'lock'};
      default:
        throw _cannotDo();
    }
  }

  Future<Map<String, dynamic>> _system(Map<String, dynamic> args) async {
    if (_text(args['action']) != 'sleep') throw _cannotDo();
    await _start(_rundll32, const ['powrprof.dll,SetSuspendState', '0,1,0']);
    return {'action': 'sleep'};
  }

  Future<Map<String, dynamic>> _openApp(String requested) async {
    final name = requested.trim().toLowerCase();
    final locations = _appLocations(name, _env);
    if (locations == null) {
      throw RemoteFileError('That app is not on the list of apps this computer can open.');
    }
    String? found;
    for (final path in locations) {
      if (_exists(path)) {
        found = path;
        break;
      }
    }
    if (found == null) {
      throw RemoteFileError("'$name' is not installed on this computer.");
    }
    await _start(found, const []);
    return {'action': 'open_app', 'app': name};
  }

  Future<Map<String, dynamic>> _mkdir(SharedRoots roots, String raw) async {
    final path = _checkedPath(roots, raw);
    final name = _name(_nameOf(path));
    final target = _fresh(roots, _joined(_existingFolder(roots, _parentOf(path)), name));
    await _io(() => Directory(target).create(), 'Windows would not create that folder.');
    return {'path': target, 'name': name};
  }

  Future<Map<String, dynamic>> _rename(SharedRoots roots, String raw, String newName) async {
    final from = _existing(roots, raw);
    if (roots.folders.contains(normalizePath(from))) {
      throw RemoteFileError('A shared folder itself cannot be renamed from here.');
    }
    final name = _name(newName);
    final to = _joined(_parentOf(from), name);
    if (to.toLowerCase() == from.toLowerCase()) {
      // Only the letter case changes: the entry already exists, so only its folder is checked.
      _existingFolder(roots, _parentOf(from));
    } else {
      _fresh(roots, to);
    }
    await _moveEntry(from, to, 'Windows would not rename that.');
    return {'path': to, 'name': name};
  }

  Future<Map<String, dynamic>> _copy(SharedRoots roots, String rawFrom, String rawFolder) async {
    final from = _existing(roots, rawFrom);
    if (FileSystemEntity.isLinkSync(from)) {
      throw RemoteFileError('Links cannot be copied from here.');
    }
    final folder = _existingFolder(roots, rawFolder);
    final name = _nameOf(from);
    final to = _fresh(roots, _joined(folder, name));
    final realFrom = _realInside(roots, from);
    final realFolder = _realInside(roots, folder);
    if (FileSystemEntity.isDirectorySync(from) && _within(realFolder, realFrom)) {
      throw RemoteFileError('A folder cannot be copied into itself.');
    }
    await _copyTree(roots, from, to);
    return {'path': to, 'name': name};
  }

  Future<Map<String, dynamic>> _move(SharedRoots roots, String rawFrom, String rawFolder) async {
    final from = _existing(roots, rawFrom);
    if (roots.folders.contains(normalizePath(from))) {
      throw RemoteFileError('A shared folder itself cannot be moved from here.');
    }
    final folder = _existingFolder(roots, rawFolder);
    final name = _nameOf(from);
    final to = _fresh(roots, _joined(folder, name));
    final realFrom = _realInside(roots, from);
    final realFolder = _realInside(roots, folder);
    if (FileSystemEntity.isDirectorySync(from) && _within(realFolder, realFrom)) {
      throw RemoteFileError('A folder cannot be moved into itself.');
    }
    await _moveEntry(from, to, 'Windows could not move that. Moves between drives are not supported.');
    return {'path': to, 'name': name};
  }

  /// Names files and folders under the shared folders whose name contains [rawQuery] (not case sensitive).
  /// Searches every shared folder, or only [rawRoot] when given. Links are not followed.
  Future<Map<String, dynamic>> _search(SharedRoots roots, String rawQuery, String rawRoot) async {
    final query = rawQuery.trim();
    if (query.isEmpty || query.length > _maxSearchQuery || _controlChars.hasMatch(query)) {
      throw RemoteFileError('Type a name to search for.');
    }
    final needle = query.toLowerCase();

    final starts = <String>[];
    if (rawRoot.trim().isEmpty) {
      for (final folder in roots.folders) {
        if (!FileSystemEntity.isDirectorySync(folder)) continue;
        final real = _realLocation(folder);
        if (real != null && roots.contains(real)) starts.add(real);
      }
    } else {
      starts.add(_realInside(roots, _existingFolder(roots, rawRoot)));
    }

    final matches = <Map<String, dynamic>>[];
    final queue = Queue<String>.of(starts);
    final visited = <String>{};
    var truncated = false;
    while (queue.isNotEmpty && !truncated) {
      final folder = queue.removeFirst();
      if (!visited.add(folder.toLowerCase())) continue;
      if (visited.length > _maxSearchFolders) {
        truncated = true;
        break;
      }
      try {
        await for (final entity in Directory(folder).list(followLinks: false)) {
          if (entity is Link) continue;
          final path = entity.path;
          final name = _nameOf(path);
          final isDir = entity is Directory;
          if (isDir) {
            // A folder that leads out of the shares (a junction, for example) is not searched.
            final real = _realLocation(path);
            if (real == null || !roots.contains(real)) continue;
            queue.add(path);
          }
          if (name.toLowerCase().contains(needle)) {
            if (matches.length >= _maxSearchResults) {
              truncated = true;
              break;
            }
            matches.add({'path': path, 'name': name, 'is_dir': isDir});
          }
        }
      } on FileSystemException {
        // A folder that Windows will not list is skipped.
      }
    }
    return {'matches': matches, 'truncated': truncated};
  }

  Future<void> _start(String executable, List<String> arguments) async {
    try {
      await runner.start(executable, arguments);
    } on Exception {
      throw RemoteFileError('Windows would not start that.');
    }
  }

  /// Copies a file, or a folder with everything in it. Links are not copied, and nothing that leads out of a
  /// shared folder is copied.
  Future<void> _copyTree(SharedRoots roots, String from, String to) async {
    if (FileSystemEntity.isDirectorySync(from)) {
      await _io(() => Directory(to).create(), 'Windows would not copy that.');
      final children = <String>[];
      await _io(() async {
        await for (final child in Directory(from).list(followLinks: false)) {
          if (child is! Link) children.add(child.path);
        }
      }, 'Windows would not copy that.');
      for (final child in children) {
        final real = _realLocation(child);
        if (real == null || !roots.contains(real)) continue;
        await _copyTree(roots, child, _joined(to, _nameOf(child)));
      }
    } else {
      await _io(() => File(from).copy(to), 'Windows would not copy that.');
    }
  }

  /// Renames or moves one entry. A move between drives is refused by Windows and is not retried as a copy,
  /// so nothing is deleted here.
  Future<void> _moveEntry(String from, String to, String failure) async {
    final entity = _entityAt(from, FileSystemEntity.typeSync(from, followLinks: false));
    await _io(() => entity.rename(to), failure);
  }

  /// The path as the phone sent it, checked against the shared folders before anything else looks at it.
  /// It must be inside a shared folder by its text, with no "." or ".." part, no device name and no ":"
  /// after the drive letter.
  String _checkedPath(SharedRoots roots, String raw) {
    var path = raw.trim().replaceAll('/', r'\');
    if (path.isEmpty) {
      throw RemoteFileError('Choose a file or folder first.');
    }
    if (_controlChars.hasMatch(path) || path.indexOf(':', 2) != -1) {
      throw _notShared();
    }
    if (path.split(r'\').any((p) => p == '.' || p == '..' || _deviceName.hasMatch(p))) {
      throw _notShared();
    }
    while (path.length > 3 && path.endsWith(r'\')) {
      path = path.substring(0, path.length - 1);
    }
    if (!roots.contains(path)) {
      throw _notShared();
    }
    return path;
  }

  /// An existing file or folder inside a shared folder. A link to somewhere outside is refused.
  String _existing(SharedRoots roots, String raw) {
    final path = _checkedPath(roots, raw);
    if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) {
      throw RemoteFileError('That file or folder was not found.');
    }
    _realInside(roots, path);
    return path;
  }

  /// An existing folder inside a shared folder.
  String _existingFolder(SharedRoots roots, String raw) {
    final path = _checkedPath(roots, raw);
    if (!FileSystemEntity.isDirectorySync(path)) {
      throw RemoteFileError('That folder was not found.');
    }
    _realInside(roots, path);
    return path;
  }

  /// A path that does not exist yet, in an existing folder that is inside a shared folder.
  String _fresh(SharedRoots roots, String path) {
    _existingFolder(roots, _parentOf(path));
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound) {
      throw RemoteFileError('A file or folder with that name already exists.');
    }
    return path;
  }

  /// The real location of [path], which must be inside a shared folder once links are followed.
  String _realInside(SharedRoots roots, String path) {
    final real = _realLocation(path);
    if (real == null || !roots.contains(real)) {
      throw _notShared();
    }
    return real;
  }

  /// A single file or folder name typed on the phone, with nothing Windows does not allow in a name.
  String _name(String raw) {
    final name = raw.trim();
    if (name.isEmpty ||
        name.length > 200 ||
        name == '.' ||
        name == '..' ||
        _badNameChars.hasMatch(name) ||
        name.endsWith('.') ||
        name.endsWith(' ') ||
        _deviceName.hasMatch(name)) {
      throw RemoteFileError('That name cannot be used.');
    }
    return name;
  }

  static RemoteFileError _notShared() => RemoteFileError('This path is not shared from this computer.');

  static RemoteFileError _cannotDo() => RemoteFileError("This computer can't do that from here.");

  static String _text(Object? value) => value is String ? value : '';

  /// The location of [path] with every link followed, or null when Windows cannot resolve it.
  static String? _realLocation(String path) {
    try {
      if (FileSystemEntity.isLinkSync(path)) return Link(path).resolveSymbolicLinksSync();
      if (FileSystemEntity.isDirectorySync(path)) return Directory(path).resolveSymbolicLinksSync();
      return File(path).resolveSymbolicLinksSync();
    } on FileSystemException {
      return null;
    }
  }

  static FileSystemEntity _entityAt(String path, FileSystemEntityType type) {
    if (type == FileSystemEntityType.directory) return Directory(path);
    if (type == FileSystemEntityType.link) return Link(path);
    return File(path);
  }

  static String _parentOf(String path) {
    final cut = path.lastIndexOf(r'\');
    final parent = path.substring(0, cut);
    return parent.endsWith(':') ? '$parent\\' : parent;
  }

  static String _nameOf(String path) => path.substring(path.lastIndexOf(r'\') + 1);

  static String _joined(String folder, String name) => folder.endsWith(r'\') ? '$folder$name' : '$folder\\$name';

  /// True when [child] is [folder] or inside it (not case sensitive).
  static bool _within(String child, String folder) {
    final c = child.toLowerCase();
    final f = folder.toLowerCase();
    return c == f || c.startsWith(f.endsWith(r'\') ? f : '$f\\');
  }
}

/// Runs [action], turning a file system failure into [failure] as the reason shown to the phone.
Future<T> _io<T>(Future<T> Function() action, String failure) async {
  try {
    return await action();
  } on FileSystemException {
    throw RemoteFileError(failure);
  }
}
