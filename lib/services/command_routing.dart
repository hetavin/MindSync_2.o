import 'remote_files.dart';

/// One request the desktop understands: the op and the payload for RemoteFiles (or the file-request API).
class DesktopCall {
  DesktopCall(this.op, this.payload);

  final String op;
  final Map<String, dynamic> payload;
}

/// The apps the desktop may open, by id. Must match `_appLocations` in desktop_ops.dart.
const Set<String> desktopAppIds = {'notepad', 'calculator', 'explorer', 'chrome', 'edge', 'firefox', 'brave'};

/// Names the command bar accepts, after trimming and lower-casing, mapped to an id in [desktopAppIds].
const Map<String, String> _appAliases = {
  'notepad': 'notepad',
  'calculator': 'calculator',
  'calc': 'calculator',
  'explorer': 'explorer',
  'file explorer': 'explorer',
  'files': 'explorer',
  'this pc': 'explorer',
  'chrome': 'chrome',
  'google chrome': 'chrome',
  'edge': 'edge',
  'microsoft edge': 'edge',
  'firefox': 'firefox',
  'mozilla firefox': 'firefox',
  'brave': 'brave',
  'brave browser': 'brave',
};

const String _cannotDo = "This computer can't do that from the command bar yet.";

/// The desktop request for a plan tool, or null when [tool] is not a desktop tool (the caller keeps its
/// own behaviour). Throws [RemoteFileError] with the reason when the desktop cannot do it.
/// Pure: nothing here starts a process or touches a file.
DesktopCall? desktopCallFor(String tool, Map<String, dynamic> args) {
  switch (tool) {
    case 'system.lock':
      return DesktopCall('launch', {'action': 'lock'});
    case 'app.open':
      final name = (args['name'] ?? '').toString().trim().toLowerCase();
      if (name.isEmpty) {
        throw RemoteFileError('Name the app to open.');
      }
      final id = _appAliases[name];
      if (id == null) {
        throw RemoteFileError("'$name' is not on the list of apps this computer can open.");
      }
      return DesktopCall('launch', {'action': 'open_app', 'app': id});
    case 'app.close':
    case 'fs.find':
    case 'fs.trash':
    case 'fs.delete':
      throw RemoteFileError(_cannotDo);
    default:
      return null;
  }
}
