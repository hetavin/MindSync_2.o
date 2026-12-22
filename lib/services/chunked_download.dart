import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Where a large download is written while its pieces arrive, and how the
/// finished file is handed to the user.
abstract class DownloadSink {
  /// A fresh, empty temp file to write pieces into.
  Future<String> tempPath();

  /// Move the finished temp file to its final place; returns where it went.
  Future<String> save(String name, String tempPath);

  /// Throw away a failed or cancelled download.
  Future<void> discard(String tempPath);

  /// Keep the device awake while a download runs (a locked phone pauses the app).
  Future<void> keepAwake(bool on) async {}
}

/// One piece of a remote file: the computer's "read" op called with an offset.
typedef ChunkFetcher = Future<Map<String, dynamic>> Function(int offset);

/// The largest piece a computer sends in one reply.
const int chunkBytes = 2 * 1024 * 1024;

/// Thrown when the download is cancelled part way. Nothing is kept.
class DownloadCancelled implements Exception {
  const DownloadCancelled();

  @override
  String toString() => 'The download was cancelled.';
}

/// Download a remote file of any size in pieces (at most [chunkBytes] per request),
/// [parallel] pieces at a time, writing each piece to disk as it arrives so the whole
/// file is never held in memory.
///
/// Fails, and keeps nothing, if the file changes on the computer mid-download or if
/// [isCancelled] turns true before the file is complete.
Future<String> downloadInChunks({
  required String name,
  required ChunkFetcher fetchChunk,
  required DownloadSink sink,
  void Function(int doneBytes, int totalBytes)? onProgress,
  bool Function()? isCancelled,
  int parallel = 4,
}) async {
  await sink.keepAwake(true);
  try {
    return await _download(
      name: name,
      fetchChunk: fetchChunk,
      sink: sink,
      onProgress: onProgress,
      isCancelled: isCancelled,
      parallel: parallel,
    );
  } finally {
    await sink.keepAwake(false);
  }
}

Future<String> _download({
  required String name,
  required ChunkFetcher fetchChunk,
  required DownloadSink sink,
  void Function(int doneBytes, int totalBytes)? onProgress,
  bool Function()? isCancelled,
  int parallel = 4,
}) async {
  void checkCancelled() {
    if (isCancelled?.call() ?? false) throw const DownloadCancelled();
  }

  final tmp = await sink.tempPath();
  final raf = await File(tmp).open(mode: FileMode.write);
  var saved = false;
  try {
    // Writes are serialized: setPosition + writeFrom must not interleave.
    var writes = Future<void>.value();
    Future<void> write(int offset, List<int> bytes) => writes = writes.then((_) async {
          await raf.setPosition(offset);
          await raf.writeFrom(bytes);
        });

    checkCancelled();
    final first = await fetchChunk(0);
    final total = (first['size'] as num?)?.toInt() ?? 0;
    final version = first['modified_at'];
    final firstBytes = base64Decode((first['content_b64'] as String?) ?? '');
    var done = firstBytes.length;
    await write(0, firstBytes);
    onProgress?.call(done, total);

    if (first['eof'] != true && total > firstBytes.length) {
      final step = firstBytes.isEmpty ? chunkBytes : firstBytes.length;
      final offsets = [for (var o = step; o < total; o += step) o];
      var next = 0;
      var aborted = false;
      Future<void> worker() async {
        try {
          while (!aborted && next < offsets.length) {
            checkCancelled();
            final offset = offsets[next++];
            final c = await fetchChunk(offset);
            if (c['modified_at'] != version || (c['size'] as num?)?.toInt() != total) {
              throw const FileSystemException('The file changed on the computer during the download. Try again.');
            }
            final bytes = base64Decode((c['content_b64'] as String?) ?? '');
            if (bytes.isEmpty) throw const FileSystemException('The computer sent an empty piece of the file.');
            await write(offset, bytes);
            done += bytes.length;
            onProgress?.call(done, total);
          }
        } catch (_) {
          // Stop the other workers at their next piece; the error is raised below.
          aborted = true;
          rethrow;
        }
      }

      await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
    }
    await writes;
    if (done != total) throw FileSystemException('Download incomplete ($done of $total bytes).');
    checkCancelled();
    await raf.close();
    final where = await sink.save(name, tmp);
    saved = true;
    return where;
  } finally {
    if (!saved) {
      try {
        await raf.close();
      } catch (_) {}
      await sink.discard(tmp);
    }
  }
}

/// Makes a name from a computer safe to use as a file name on this device.
String safeFileName(String name) {
  final clean = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  if (clean.isEmpty || RegExp(r'^\.+$').hasMatch(clean)) return 'download';
  return clean;
}

/// A desktop sink: pieces go to a temp file in the system temp folder, and the finished
/// file is moved into [saveDir] (default: Downloads\MindSync in the user's profile).
class IoDownloadSink extends DownloadSink {
  IoDownloadSink({String? saveDir, Directory? tempDir})
      : saveDir = saveDir ?? defaultSaveDir(),
        tempDir = tempDir ?? Directory.systemTemp;

  final String saveDir;
  final Directory tempDir;

  static String defaultSaveDir() {
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? Directory.current.path;
    return '$home${Platform.pathSeparator}Downloads${Platform.pathSeparator}MindSync';
  }

  @override
  Future<String> tempPath() async {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    return '${tempDir.path}${Platform.pathSeparator}mindsync-$stamp.part';
  }

  @override
  Future<String> save(String name, String tempPath) async {
    final dir = Directory(saveDir);
    await dir.create(recursive: true);
    final target = _freeTarget(dir.path, safeFileName(name));
    try {
      await File(tempPath).rename(target);
    } on FileSystemException {
      // A rename fails across drives: copy the file and remove the temp copy.
      await File(tempPath).copy(target);
      await File(tempPath).delete();
    }
    return target;
  }

  @override
  Future<void> discard(String tempPath) async {
    final f = File(tempPath);
    if (f.existsSync()) await f.delete();
  }

  /// "report.pdf" in [dir], or "report (2).pdf", "report (3).pdf", ... when names are taken.
  static String _freeTarget(String dir, String name) {
    final sep = Platform.pathSeparator;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    var candidate = '$dir$sep$name';
    for (var n = 2; File(candidate).existsSync() && n < 1000; n++) {
      candidate = '$dir$sep$stem ($n)$ext';
    }
    return candidate;
  }
}
