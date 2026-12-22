import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'remote_files.dart';

/// Keeps this computer connected to the MindSync server, so phones on the same account
/// can browse its shared folders from anywhere. It only answers requests; it never starts one.
class RemoteAgent {
  RemoteAgent({required this.baseUrl, required this.files, this.onDevices, this.onRefused});

  final String baseUrl;
  final RemoteFiles files;

  /// Called with the account's device list each time the server pushes one.
  final void Function(List<dynamic> devices)? onDevices;

  /// Called when a connection attempt fails. The server refuses it once this device's login or device was removed.
  final Future<void> Function()? onRefused;

  WebSocket? _socket;
  Timer? _retry;
  bool _running = false;
  int _failures = 0;
  String? _token;
  String? _deviceId;

  bool get connected => _socket != null;

  /// Connects as [deviceId] and stays connected, reconnecting after drops, until [stop].
  void start(String token, String deviceId) {
    if (_running && _token == token && _deviceId == deviceId) return;
    stop();
    _running = true;
    _token = token;
    _deviceId = deviceId;
    _failures = 0;
    unawaited(_connect());
  }

  void stop() {
    _running = false;
    _retry?.cancel();
    _retry = null;
    final socket = _socket;
    _socket = null;
    socket?.close();
  }

  Uri get _uri {
    final secure = baseUrl.startsWith('https');
    final host = baseUrl.replaceFirst(RegExp(r'^https?://'), '');
    return Uri.parse('${secure ? 'wss' : 'ws'}://$host/v1/relay?device_id=$_deviceId');
  }

  Future<void> _connect() async {
    if (!_running) return;
    try {
      final socket = await WebSocket.connect(
        _uri.toString(),
        headers: {'Authorization': 'Bearer $_token'},
      ).timeout(const Duration(seconds: 30));
      if (!_running) {
        await socket.close();
        return;
      }
      _socket = socket;
      _failures = 0;
      socket.listen(
        (data) => unawaited(_answer(socket, data)),
        onDone: _lost,
        onError: (_) => _lost(),
        cancelOnError: true,
      );
    } catch (_) {
      _lost();
      unawaited(onRefused?.call());
    }
  }

  void _lost() {
    _socket = null;
    if (!_running) return;
    _failures++;
    final seconds = (5 * _failures).clamp(5, 60);
    _retry?.cancel();
    _retry = Timer(Duration(seconds: seconds), () => unawaited(_connect()));
  }

  Future<void> _answer(WebSocket socket, dynamic data) async {
    if (data is! String) return;
    final Map<String, dynamic> request;
    try {
      request = jsonDecode(data) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    // A push from the server carries the device list; a request carries an op.
    if (request['type'] == 'devices') {
      final devices = request['devices'];
      if (devices is List) onDevices?.call(devices);
      return;
    }
    final id = request['id'];
    final op = request['op'] is String ? request['op'] as String : '';
    final args = request['args'] is Map
        ? Map<String, dynamic>.from(request['args'] as Map)
        : <String, dynamic>{};
    Map<String, dynamic> reply;
    try {
      final result = await files.handle(op, args);
      reply = {'id': id, 'ok': true, 'result': result};
    } on RemoteFileError catch (e) {
      reply = {'id': id, 'ok': false, 'error': e.message};
    } catch (_) {
      reply = {'id': id, 'ok': false, 'error': 'This computer could not read that folder.'};
    }
    if (identical(socket, _socket) && socket.readyState == WebSocket.open) {
      socket.add(jsonEncode(reply));
    }
  }
}
