import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'screens/main_shell.dart';
import 'state/mind_sync_store.dart';
import 'theme/mindsync_theme.dart';

void main() {
  runApp(const MindSyncApp());
}

class MindSyncApp extends StatefulWidget {
  const MindSyncApp({super.key, this.store});

  final MindSyncStore? store;

  @override
  State<MindSyncApp> createState() => _MindSyncAppState();
}

class _MindSyncAppState extends State<MindSyncApp> {
  late final MindSyncStore _store;

  @override
  void initState() {
    super.initState();
    if (widget.store != null) {
      _store = widget.store!;
    } else {
      // Restores a saved session in the background; the welcome screen shows until it finishes.
      _store = MindSyncStore(runRemoteAgent: Platform.isWindows)
        ..restoreSession()
        ..checkForUpdate();
    }
  }

  @override
  void dispose() {
    if (widget.store == null) {
      _store.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        return MaterialApp(
          title: 'MindSync',
          debugShowCheckedModeBanner: false,
          theme: MindSyncTheme.build(MindSyncColors.light),
          darkTheme: MindSyncTheme.build(MindSyncColors.dark),
          themeMode: _store.themeMode,
          home: MainShell(store: _store),
        );
      },
    );
  }
}
