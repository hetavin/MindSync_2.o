import 'dart:io' show Platform;

/// A newer build the server knows about.
class AppUpdate {
  const AppUpdate({required this.version, this.downloadUrl});

  final String version;
  final String? downloadUrl;
}

/// True when [latest] is a higher version than [current]. Compares number by number,
/// so 1.0.10 is newer than 1.0.9. Anything unreadable is treated as not newer.
bool isNewerVersion(String latest, String current) {
  final a = _numbers(latest);
  final b = _numbers(current);
  if (a == null || b == null) return false;
  final length = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < length; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// Reads "1.0.2" or "1.0.2+3" as [1, 0, 2]. Returns null when a part is not a number.
List<int>? _numbers(String version) {
  final core = version.trim().split('+').first;
  if (core.isEmpty) return null;
  final parts = <int>[];
  for (final part in core.split('.')) {
    final n = int.tryParse(part);
    if (n == null) return null;
    parts.add(n);
  }
  return parts;
}

/// The name the server uses for this platform in its update settings.
String updatePlatformName() {
  if (Platform.isWindows) return 'windows';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isAndroid) return 'android';
  if (Platform.isIOS) return 'ios';
  return 'linux';
}
