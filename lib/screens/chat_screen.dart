import 'package:flutter/material.dart';
import '../engine/chat_turn.dart';
import '../state/mind_sync_store.dart';
import '../theme/mindsync_theme.dart';

/// A chat page in the style of ChatGPT or Claude: a transcript and a message box.
/// Replies are fixed sentences, SerpAPI search results, or one desktop action that the app runs through its gate.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.store});

  final MindSyncStore store;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  static const _suggestions = [
    'Search for tallest mountain',
    'Weather in Pune',
    'Open Chrome',
    'Lock my PC',
    'What time is it',
  ];

  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _send([String? preset]) {
    final text = (preset ?? _input.text).trim();
    if (text.isEmpty || widget.store.chatBusy) return;
    _input.clear();
    widget.store.sendChat(text);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final store = widget.store;
        final messages = store.chatMessages;
        final busy = store.chatBusy;
        final newest = messages.reversed.toList();

        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Chat',
                          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c.label),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: messages.isEmpty || busy ? null : store.clearChat,
                        icon: const Icon(Icons.add_comment_outlined, size: 18),
                        label: const Text('New chat'),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: messages.isEmpty
                      ? _emptyState(c, busy)
                      : ListView.builder(
                          reverse: true,
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                          itemCount: newest.length + (busy ? 1 : 0),
                          itemBuilder: (context, i) {
                            if (busy && i == 0) return _working(c);
                            return _bubble(context, newest[busy ? i - 1 : i]);
                          },
                        ),
                ),
                _composer(c, busy),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _emptyState(MindSyncColors c, bool busy) => Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'What should I do?',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c.label),
              ),
              const SizedBox(height: 8),
              Text(
                'Ask me to search the web, check the weather, open an app on this computer or lock it.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: c.secondaryLabel),
              ),
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final s in _suggestions)
                    ActionChip(
                      label: Text(s),
                      onPressed: busy ? null : () => _send(s),
                    ),
                ],
              ),
            ],
          ),
        ),
      );

  Widget _working(MindSyncColors c) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: c.secondaryLabel),
            ),
            const SizedBox(width: 10),
            Text('Working on it', style: TextStyle(fontSize: 13, color: c.secondaryLabel)),
          ],
        ),
      );

  /// The plan JSON exactly as it runs: monospace, scrollable sideways, and selectable so it can be copied.
  Widget _planBlock(MindSyncColors c, String json) => Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 5),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            decoration: BoxDecoration(
              color: c.fill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.divider, width: 0.8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'PLAN',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: c.secondaryLabel,
                  ),
                ),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SelectableText(
                    json,
                    style: TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.4, color: c.label),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _bubble(BuildContext context, ChatMessage m) {
    final c = context.msColors;
    if (m.planJson != null) return _planBlock(c, m.planJson!);
    final mine = m.role == ChatRole.user;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: mine ? c.blue : c.surface,
            borderRadius: BorderRadius.circular(16),
            border: mine ? null : Border.all(color: c.divider, width: 0.8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SelectableText(
                m.text,
                style: TextStyle(fontSize: 14.5, height: 1.35, color: mine ? Colors.white : c.label),
              ),
              for (final r in m.results) _resultCard(context, r),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resultCard(BuildContext context, ChatResult r) {
    final c = context.msColors;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            r.title.isEmpty ? r.url : r.title,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.blue),
          ),
          SelectableText(r.url, style: TextStyle(fontSize: 12, color: c.secondaryLabel)),
          if (r.snippet.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(r.snippet, style: TextStyle(fontSize: 13, height: 1.35, color: c.label)),
            ),
        ],
      ),
    );
  }

  Widget _composer(MindSyncColors c, bool busy) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _input,
                enabled: !busy,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                decoration: InputDecoration(
                  hintText: 'Search, weather, open an app or lock this PC',
                  filled: true,
                  fillColor: c.fill,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              tooltip: 'Send',
              onPressed: busy ? null : _send,
              icon: const Icon(Icons.arrow_upward_rounded),
            ),
          ],
        ),
      );
}
