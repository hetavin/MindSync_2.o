import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../services/google_api.dart';
import '../theme/mindsync_theme.dart';
import '../widgets/mindsync_widgets.dart';

/// Opens Google's sign-in page. Returns false when nothing could open it.
typedef OpenGooglePage = Future<bool> Function(Uri url);

/// From this window width the page shows the account and the sections side by side.
const double _wideLayoutWidth = 900;

/// Width of the account and navigation column in the wide layout.
const double _sidebarWidth = 300;

const _sectionNames = ['Gmail', 'Contacts', 'Calendar'];

const _sectionIcons = [
  Icons.mail_outline_rounded,
  Icons.people_outline_rounded,
  Icons.calendar_today_rounded,
];

/// Gmail, Contacts and Calendar on the signed-in account. Connects Google in the browser, then lists,
/// reads, sends and creates. Reached from Settings.
class GoogleScreen extends StatefulWidget {
  const GoogleScreen({
    super.key,
    required this.baseUrl,
    required this.token,
    this.client,
    this.openPage,
    this.pollEvery = const Duration(seconds: 3),
  });

  final String baseUrl;

  /// The session token of the signed-in account.
  final String token;

  /// The network client. Tests pass a fake here.
  final http.Client? client;

  /// Opens the Google sign-in page. Defaults to the browser.
  final OpenGooglePage? openPage;

  /// How often the connection is checked while Google's page is open.
  final Duration pollEvery;

  @override
  State<GoogleScreen> createState() => _GoogleScreenState();
}

class _GoogleScreenState extends State<GoogleScreen> {
  late final GoogleApi _api;
  GoogleStatus? _status;
  String? _statusError;
  bool _connecting = false;
  String? _connectError;
  String? _pageLink;

  /// Changes on each connect attempt and on cancel, so an older check stops.
  int _connectRun = 0;

  /// 0 Gmail, 1 Contacts, 2 Calendar.
  int _section = 0;

  @override
  void initState() {
    super.initState();
    _api = GoogleApi(baseUrl: widget.baseUrl, token: widget.token, client: widget.client);
    _loadStatus();
  }

  @override
  void dispose() {
    _connectRun++;
    _api.close();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    GoogleStatus? status;
    String? error;
    try {
      status = await _api.status();
    } on GoogleApiException catch (e) {
      error = e.message;
    }
    if (!mounted) return;
    setState(() {
      _status = status;
      _statusError = error;
    });
  }

  void _retryStatus() {
    setState(() => _statusError = null);
    _loadStatus();
  }

  String _newConnectId() {
    final random = Random.secure();
    // 24 random bytes give the 32 characters the server asks for.
    return base64Url.encode(List<int>.generate(24, (_) => random.nextInt(256)));
  }

  Future<void> _connect() async {
    if (_connecting) return;
    final run = ++_connectRun;
    final connectId = _newConnectId();
    setState(() {
      _connecting = true;
      _connectError = null;
      _pageLink = null;
    });
    try {
      final start = await _api.startConnect(connectId: connectId);
      if (!mounted || run != _connectRun) return;
      final opened = await _openPage(Uri.parse(start.authUrl));
      if (!mounted || run != _connectRun) return;
      if (!opened) setState(() => _pageLink = start.authUrl);

      final deadline = DateTime.now().add(Duration(seconds: start.expiresIn));
      while (true) {
        await Future<void>.delayed(widget.pollEvery);
        if (!mounted || run != _connectRun) return;
        final status = await _api.pollConnect(connectId);
        if (!mounted || run != _connectRun) return;
        if (status != null && status.connected) {
          setState(() => _status = status);
          return;
        }
        if (DateTime.now().isAfter(deadline)) {
          throw GoogleApiException(0, 'Google sign-in was not finished in time. Try again.');
        }
      }
    } on GoogleApiException catch (e) {
      if (mounted && run == _connectRun) setState(() => _connectError = e.message);
    } finally {
      if (mounted && run == _connectRun) {
        setState(() {
          _connecting = false;
          _pageLink = null;
        });
      }
    }
  }

  void _cancelConnect() {
    _connectRun++;
    setState(() {
      _connecting = false;
      _pageLink = null;
    });
  }

  Future<bool> _openPage(Uri url) async {
    try {
      final open = widget.openPage;
      if (open != null) return await open(url);
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  Future<void> _confirmDisconnect() async {
    final c = context.msColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Disconnect Google?'),
        content: const Text('MindSync stops using Gmail, Contacts and Calendar until you connect Google again.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('Disconnect', style: TextStyle(color: c.red, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final status = await _api.disconnect();
      if (mounted) setState(() => _status = status);
    } on GoogleApiException catch (e) {
      _snack(e.message);
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final status = _status;
    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= _wideLayoutWidth;
            final side = wide ? 28.0 : 16.0;
            return Padding(
              padding: EdgeInsets.fromLTRB(side, 16, side, wide ? 24 : 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BackHeader(
                    backLabel: 'Settings',
                    title: 'Google',
                    subtitle: 'Gmail, Contacts and Calendar on your Google account.',
                  ),
                  const SizedBox(height: 16),
                  Expanded(child: _body(c, status, wide)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _body(MindSyncColors c, GoogleStatus? status, bool wide) {
    if (status == null) return _statusPage(c);
    if (!status.connected) return _connectPage(c, status);
    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            key: const ValueKey('google-sidebar'),
            width: _sidebarWidth,
            child: ListView(
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                _accountCard(c, status),
                const SizedBox(height: 18),
                const SectionLabel('Sections', uppercase: true),
                for (var i = 0; i < _sectionNames.length; i++) _navTile(c, i),
              ],
            ),
          ),
          const SizedBox(width: 28),
          Expanded(key: const ValueKey('google-section'), child: _sectionFor(status, wide)),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _accountCard(c, status),
        const SizedBox(height: 12),
        SegmentedPillBar(
          items: _sectionNames,
          selectedIndex: _section,
          onChanged: (i) => setState(() => _section = i),
        ),
        const SizedBox(height: 12),
        Expanded(key: const ValueKey('google-section'), child: _sectionFor(status, wide)),
      ],
    );
  }

  Widget _accountCard(MindSyncColors c, GoogleStatus status) {
    final email = status.googleEmail;
    return MindSyncCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            email == null ? 'Connected' : 'Connected as $email',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.label),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              StatusPill(
                text: 'Gmail',
                tone: status.gmail ? StatusTone.green : StatusTone.neutral,
                icon: status.gmail ? Icons.check_rounded : null,
                compact: true,
              ),
              StatusPill(
                text: 'Contacts',
                tone: status.contacts ? StatusTone.green : StatusTone.neutral,
                icon: status.contacts ? Icons.check_rounded : null,
                compact: true,
              ),
              StatusPill(
                text: 'Calendar',
                tone: status.calendar ? StatusTone.green : StatusTone.neutral,
                icon: status.calendar ? Icons.check_rounded : null,
                compact: true,
              ),
            ],
          ),
          const SizedBox(height: 14),
          DestructiveSoftButton(label: 'Disconnect Google', height: 44, onPressed: _confirmDisconnect),
        ],
      ),
    );
  }

  /// One entry of the section navigation in the wide layout.
  Widget _navTile(MindSyncColors c, int index) {
    final active = _section == index;
    final label = _sectionNames[index];
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: InkWell(
        key: ValueKey('google-nav-$label'),
        borderRadius: BorderRadius.circular(999),
        onTap: () => setState(() => _section = index),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: active ? c.blueSelected : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            children: [
              Icon(_sectionIcons[index], size: 18, color: active ? c.blue : c.secondaryLabel),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? c.blue : c.label,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionFor(GoogleStatus status, bool wide) => switch (_section) {
        1 => _ContactsSection(key: const ValueKey('contacts'), api: _api, granted: status.contacts),
        2 => _CalendarSection(key: const ValueKey('calendar'), api: _api, granted: status.calendar),
        _ => _GmailSection(key: const ValueKey('gmail'), api: _api, granted: status.gmail, wide: wide),
      };

  /// A full page with its content centred, for the states before the account is connected.
  Widget _centeredPage(List<Widget> children) => LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: max(0, constraints.maxHeight - 48)),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(mainAxisSize: MainAxisSize.min, children: children),
              ),
            ),
          ),
        ),
      );

  Widget _statusPage(MindSyncColors c) {
    final error = _statusError;
    if (error == null) {
      return _centeredPage([
        Text(
          'Checking your Google connection…',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 15, color: c.secondaryLabel),
        ),
      ]);
    }
    return _centeredPage([
      Text(
        'Google could not be checked',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c.label),
      ),
      const SizedBox(height: 10),
      Text(error, textAlign: TextAlign.center, style: TextStyle(fontSize: 14, height: 1.35, color: c.red)),
      const SizedBox(height: 18),
      SecondaryButton(label: 'Try again', expanded: false, onPressed: _retryStatus),
    ]);
  }

  Widget _connectPage(MindSyncColors c, GoogleStatus status) => _centeredPage([
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(color: c.blueSoft, borderRadius: BorderRadius.circular(20)),
          child: Icon(Icons.cloud_outlined, size: 30, color: c.blue),
        ),
        const SizedBox(height: 18),
        Text(
          'Not connected',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: c.label, letterSpacing: -0.4),
        ),
        const SizedBox(height: 8),
        Text(
          'Connect Google to read and send Gmail, manage Contacts and see Calendar events. '
          'MindSync opens Google in your browser to sign in.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14.5, height: 1.4, color: c.secondaryLabel),
        ),
        if (!status.configured) ...[
          const SizedBox(height: 10),
          Text(
            'Google is not set up on the server yet.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, color: c.red),
          ),
        ],
        if (_connecting) ...[
          const SizedBox(height: 14),
          Text(
            'Finish signing in to Google in your browser. MindSync checks again every few seconds.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, height: 1.4, color: c.secondaryLabel),
          ),
          if (_pageLink != null) ...[
            const SizedBox(height: 10),
            Text(
              'Your browser did not open. Copy this link into it:',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: c.secondaryLabel),
            ),
            const SizedBox(height: 6),
            SelectableText(
              _pageLink!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: c.blue),
            ),
          ],
        ],
        if (_connectError != null) ...[
          const SizedBox(height: 14),
          Text(
            _connectError!,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, height: 1.35, color: c.red),
          ),
        ],
        const SizedBox(height: 22),
        if (_connecting)
          SecondaryButton(label: 'Cancel', expanded: false, onPressed: _cancelConnect)
        else
          PrimaryButton(
            label: 'Connect Google',
            expanded: false,
            onPressed: status.configured ? _connect : null,
          ),
      ]);
}

/// Shown in place of a section whose Google service was not allowed on the consent page.
Widget _grantNotice(MindSyncColors c, String service) => ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        MindSyncCard(
          padding: const EdgeInsets.all(14),
          child: Text(
            '$service was not allowed on Google. Disconnect Google, then connect it again and allow $service.',
            style: TextStyle(fontSize: 13.5, height: 1.35, color: c.secondaryLabel),
          ),
        ),
      ],
    );

/// A labelled text field for the forms in the sections.
Widget _input(
  TextEditingController controller,
  String label, {
  Key? key,
  TextInputType? keyboard,
  int maxLines = 1,
}) =>
    Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        key: key,
        controller: controller,
        keyboardType: keyboard,
        maxLines: maxLines,
        decoration: InputDecoration(labelText: label),
      ),
    );

/// The title at the top of a form card.
Widget _formTitle(MindSyncColors c, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(text, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.label)),
    );

/// A section's error with a Try again button under it.
Widget _errorBlock(MindSyncColors c, String message, VoidCallback onRetry) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message, style: TextStyle(fontSize: 13.5, height: 1.35, color: c.red)),
          const SizedBox(height: 8),
          SecondaryButton(label: 'Try again', expanded: false, height: 40, onPressed: onRetry),
        ],
      ),
    );

/// Splits "a@x.com, b@y.com" into the non-empty parts.
List<String> _splitList(String raw) => [
      for (final part in raw.split(',')) if (part.trim().isNotEmpty) part.trim(),
    ];

final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

// ---- Gmail ----

class _GmailSection extends StatefulWidget {
  const _GmailSection({super.key, required this.api, required this.granted, required this.wide});

  final GoogleApi api;
  final bool granted;

  /// True in the side-by-side layout, where a message opens beside the list. On a phone it opens on its own page.
  final bool wide;

  @override
  State<_GmailSection> createState() => _GmailSectionState();
}

class _GmailSectionState extends State<_GmailSection> {
  final _search = TextEditingController();
  final _to = TextEditingController();
  final _cc = TextEditingController();
  final _subject = TextEditingController();
  final _body = TextEditingController();

  List<GmailMessage> _messages = const [];
  String? _error;

  /// The search text the list was loaded with.
  String _query = '';
  bool _loading = true;
  bool _composing = false;
  bool _sending = false;
  String? _openingId;

  /// The message open in the reading pane (wide layout only).
  GmailMessage? _opened;

  @override
  void initState() {
    super.initState();
    if (widget.granted) _load();
  }

  @override
  void dispose() {
    for (final controller in [_search, _to, _cc, _subject, _body]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void _reload() {
    setState(() {
      _loading = true;
      _error = null;
    });
    _load();
  }

  Future<void> _load() async {
    _query = _search.text;
    List<GmailMessage>? list;
    String? error;
    try {
      list = await widget.api.gmailMessages(query: _query);
    } on GoogleApiException catch (e) {
      error = e.message;
    }
    if (!mounted) return;
    setState(() {
      _messages = list ?? _messages;
      _error = error;
      _loading = false;
    });
  }

  Future<void> _open(GmailMessage summary) async {
    setState(() => _openingId = summary.id);
    try {
      final full = await widget.api.gmailMessage(summary.id);
      if (!mounted) return;
      if (widget.wide) {
        setState(() {
          _opened = full;
          _composing = false;
        });
      } else {
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(builder: (_) => _MessagePage(message: full)),
        );
      }
    } on GoogleApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _openingId = null);
    }
  }

  /// Checks the draft and asks for confirmation. Nothing is sent here: only the confirm dialog's
  /// "Send email" button reaches [_send].
  Future<void> _review() async {
    final to = _to.text.trim();
    final subject = _subject.text.trim();
    final body = _body.text;
    if (!_emailPattern.hasMatch(to)) {
      _snack('Enter one valid email address in To.');
      return;
    }
    if (subject.isEmpty || body.trim().isEmpty) {
      _snack('Add a subject and a message.');
      return;
    }
    final cc = _splitList(_cc.text);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Send this email?'),
        content: SingleChildScrollView(
          child: Text(
            'To: $to\n'
            '${cc.isEmpty ? '' : 'Cc: ${cc.join(', ')}\n'}'
            'Subject: $subject\n\n$body',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Send email'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _send(to: to, cc: cc, subject: subject, body: body);
  }

  Future<void> _send({
    required String to,
    required List<String> cc,
    required String subject,
    required String body,
  }) async {
    setState(() => _sending = true);
    try {
      await widget.api.sendGmail(to: to, cc: cc, subject: subject, body: body);
      if (!mounted) return;
      for (final controller in [_to, _cc, _subject, _body]) {
        controller.clear();
      }
      setState(() => _composing = false);
      _snack('Email sent to $to.');
    } on GoogleApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _startCompose() => setState(() {
        _composing = true;
        _opened = null;
      });

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    if (!widget.granted) return _grantNotice(c, 'Gmail');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _toolbar(),
        const SizedBox(height: 12),
        Expanded(
          child: ListView(
            key: const ValueKey('gmail-list'),
            padding: const EdgeInsets.only(bottom: 24),
            children: [_pane(c)],
          ),
        ),
      ],
    );
  }

  Widget _toolbar() => MindSyncCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _search,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _reload(),
                    decoration: const InputDecoration(hintText: 'Search mail, e.g. is:unread'),
                  ),
                ),
                const SizedBox(width: 8),
                SecondaryButton(label: 'Search', expanded: false, height: 44, onPressed: _reload),
              ],
            ),
            if (!_composing) ...[
              const SizedBox(height: 12),
              SecondaryButton(label: 'Write email', expanded: false, height: 44, onPressed: _startCompose),
            ],
          ],
        ),
      );

  /// What the section shows below the toolbar: the compose panel, the open message, or the list.
  Widget _pane(MindSyncColors c) {
    if (_composing) return _composeForm(c);
    final opened = _opened;
    if (opened != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SecondaryButton(
            label: 'Back to messages',
            expanded: false,
            height: 40,
            onPressed: () => setState(() => _opened = null),
          ),
          const SizedBox(height: 12),
          _MessageView(message: opened),
        ],
      );
    }
    return _messageList(c);
  }

  Widget _composeForm(MindSyncColors c) => MindSyncCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _formTitle(c, 'New email'),
            _input(_to, 'To', key: const ValueKey('gmail-to'), keyboard: TextInputType.emailAddress),
            _input(_cc, 'Cc (optional, separate with commas)', keyboard: TextInputType.emailAddress),
            _input(_subject, 'Subject', key: const ValueKey('gmail-subject')),
            _input(_body, 'Message', key: const ValueKey('gmail-body'), maxLines: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                PrimaryButton(
                  label: 'Review email',
                  expanded: false,
                  height: 44,
                  onPressed: _sending ? null : _review,
                ),
                SecondaryButton(
                  label: 'Cancel',
                  expanded: false,
                  height: 44,
                  onPressed: () => setState(() => _composing = false),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _messageList(MindSyncColors c) {
    if (_loading) return const EmptyStateText('Loading mail…');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_error != null) _errorBlock(c, _error!, _reload),
        if (_messages.isNotEmpty)
          MindSyncCard(
            child: Column(
              children: [
                for (var i = 0; i < _messages.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: c.divider),
                  _messageRow(c, _messages[i]),
                ],
              ],
            ),
          )
        else if (_error == null)
          EmptyStateText(_query.trim().isEmpty ? 'No emails to show.' : 'No emails match your search.'),
      ],
    );
  }

  Widget _messageRow(MindSyncColors c, GmailMessage m) => ListTile(
        onTap: _openingId == null ? () => _open(m) : null,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Text(
                    m.from.isEmpty ? 'Unknown sender' : m.from,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: m.unread ? FontWeight.w700 : FontWeight.w500,
                      color: c.secondaryLabel,
                    ),
                  ),
                ),
                if (m.date.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 2,
                    child: Text(
                      m.date,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(fontSize: 12, color: c.secondaryLabel),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 3),
            Text(
              m.subject,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: m.unread ? FontWeight.w700 : FontWeight.w600,
                color: c.label,
              ),
            ),
          ],
        ),
        subtitle: m.snippet.isEmpty
            ? null
            : Text(
                m.snippet,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, height: 1.35, color: c.secondaryLabel),
              ),
        trailing: _openingId == m.id
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : null,
      );
}

/// The sender, subject, date and full body of one message.
class _MessageView extends StatelessWidget {
  const _MessageView({required this.message});

  final GmailMessage message;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final m = message;
    return MindSyncCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(
            m.subject,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, height: 1.25, color: c.label),
          ),
          const SizedBox(height: 12),
          _metaLine(c, 'From', m.from),
          if (m.to.isNotEmpty) _metaLine(c, 'To', m.to),
          _metaLine(c, 'Date', m.date),
          Divider(height: 24, color: c.divider),
          SelectableText(
            m.body.isEmpty ? m.snippet : m.body,
            style: TextStyle(fontSize: 14.5, height: 1.5, color: c.label),
          ),
        ],
      ),
    );
  }

  Widget _metaLine(MindSyncColors c, String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text.rich(
          TextSpan(
            style: TextStyle(fontSize: 13, height: 1.35, color: c.secondaryLabel),
            children: [
              TextSpan(text: '$label: ', style: const TextStyle(fontWeight: FontWeight.w600)),
              TextSpan(text: value),
            ],
          ),
        ),
      );
}

/// A message on its own page, used on a phone.
class _MessagePage extends StatelessWidget {
  const _MessagePage({required this.message});

  final GmailMessage message;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Scaffold(
      backgroundColor: c.scaffoldBg,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            BackHeader(backLabel: 'Messages', onBack: () => Navigator.of(context).pop()),
            const SizedBox(height: 16),
            _MessageView(message: message),
          ],
        ),
      ),
    );
  }
}

// ---- Contacts ----

class _ContactsSection extends StatefulWidget {
  const _ContactsSection({super.key, required this.api, required this.granted});

  final GoogleApi api;
  final bool granted;

  @override
  State<_ContactsSection> createState() => _ContactsSectionState();
}

class _ContactsSectionState extends State<_ContactsSection> {
  final _search = TextEditingController();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _phone = TextEditingController();
  final _organization = TextEditingController();

  List<GoogleContact> _contacts = const [];
  String? _error;
  bool _loading = true;
  bool _composing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.granted) _load();
  }

  @override
  void dispose() {
    for (final controller in [_search, _name, _email, _phone, _organization]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void _reload() {
    setState(() {
      _loading = true;
      _error = null;
    });
    _load();
  }

  Future<void> _load() async {
    List<GoogleContact>? list;
    String? error;
    try {
      list = await widget.api.contacts(query: _search.text);
    } on GoogleApiException catch (e) {
      error = e.message;
    }
    if (!mounted) return;
    setState(() {
      _contacts = list ?? _contacts;
      _error = error;
      _loading = false;
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      _snack('Enter a name for the contact.');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.api.createContact(
        name: name,
        email: _email.text,
        phone: _phone.text,
        organization: _organization.text,
      );
      if (!mounted) return;
      for (final controller in [_name, _email, _phone, _organization]) {
        controller.clear();
      }
      setState(() => _composing = false);
      _snack('Saved $name to Google Contacts.');
      _reload();
    } on GoogleApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    if (!widget.granted) return _grantNotice(c, 'Contacts');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _toolbar(),
        const SizedBox(height: 12),
        Expanded(
          child: ListView(
            key: const ValueKey('contacts-list'),
            padding: const EdgeInsets.only(bottom: 24),
            children: [_composing ? _composeForm(c) : _contactList(c)],
          ),
        ),
      ],
    );
  }

  Widget _toolbar() => MindSyncCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _search,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _reload(),
                    decoration: const InputDecoration(hintText: 'Search contacts'),
                  ),
                ),
                const SizedBox(width: 8),
                SecondaryButton(label: 'Search', expanded: false, height: 44, onPressed: _reload),
              ],
            ),
            if (!_composing) ...[
              const SizedBox(height: 12),
              SecondaryButton(
                label: 'Add contact',
                expanded: false,
                height: 44,
                onPressed: () => setState(() => _composing = true),
              ),
            ],
          ],
        ),
      );

  Widget _composeForm(MindSyncColors c) => MindSyncCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _formTitle(c, 'New contact'),
            _input(_name, 'Name', key: const ValueKey('contact-name')),
            _input(_email, 'Email (optional)', keyboard: TextInputType.emailAddress),
            _input(_phone, 'Phone (optional)', keyboard: TextInputType.phone),
            _input(_organization, 'Organization (optional)'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                PrimaryButton(
                  label: 'Save contact',
                  expanded: false,
                  height: 44,
                  onPressed: _saving ? null : _save,
                ),
                SecondaryButton(
                  label: 'Cancel',
                  expanded: false,
                  height: 44,
                  onPressed: () => setState(() => _composing = false),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _contactList(MindSyncColors c) {
    if (_loading) return const EmptyStateText('Loading contacts…');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_error != null) _errorBlock(c, _error!, _reload),
        if (_contacts.isNotEmpty)
          MindSyncCard(
            child: Column(
              children: [
                for (var i = 0; i < _contacts.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: c.divider),
                  _contactRow(c, _contacts[i]),
                ],
              ],
            ),
          )
        else if (_error == null)
          const EmptyStateText('No contacts found.'),
      ],
    );
  }

  Widget _contactRow(MindSyncColors c, GoogleContact contact) {
    final detail = TextStyle(fontSize: 12.5, height: 1.35, color: c.secondaryLabel);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      title: Text(
        contact.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: c.label),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (contact.emails.isNotEmpty)
            Text(contact.emails.join(', '), maxLines: 2, overflow: TextOverflow.ellipsis, style: detail),
          if (contact.phones.isNotEmpty)
            Text(contact.phones.join(', '), maxLines: 2, overflow: TextOverflow.ellipsis, style: detail),
          if (contact.organization.isNotEmpty)
            Text(contact.organization, maxLines: 1, overflow: TextOverflow.ellipsis, style: detail),
        ],
      ),
    );
  }
}

// ---- Calendar ----

const _weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
final _datePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// The day part of an event time: "2026-12-22" from "2026-12-22T15:00:00+05:30". Other text is kept as it is.
String _dayKey(String value) {
  final day = value.length >= 10 ? value.substring(0, 10) : value;
  return _datePattern.hasMatch(day) ? day : value;
}

/// "Tue 22 Dec 2026" for a day key. Anything that is not a date is shown as it is.
String _dayLabel(String key) {
  if (!_datePattern.hasMatch(key)) return key;
  final year = int.parse(key.substring(0, 4));
  final month = int.parse(key.substring(5, 7));
  final day = int.parse(key.substring(8, 10));
  if (month < 1 || month > 12 || day < 1 || day > 31) return key;
  final date = DateTime(year, month, day);
  return '${_weekdayNames[date.weekday - 1]} $day ${_monthNames[month - 1]} $year';
}

/// "15:00" from "2026-12-22T15:00:00+05:30". Empty when there is no time part.
String _clock(String value) {
  final t = value.indexOf('T');
  if (t < 0) return '';
  return value.substring(t + 1, min(t + 6, value.length));
}

/// "15:00 to 16:00", "All day", or "15:00 to Wed 23 Dec 2026 09:00" when the event ends on another day.
String _timeRange(GoogleEvent e) {
  if (e.allDay) return 'All day';
  final from = _clock(e.start);
  if (from.isEmpty) return e.start;
  final to = _clock(e.end);
  if (to.isEmpty) return from;
  final endDay = _dayKey(e.end);
  if (endDay == _dayKey(e.start)) return '$from to $to';
  return '$from to ${_dayLabel(endDay)} $to';
}

Widget _iconLine(MindSyncColors c, IconData icon, String text) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 15, color: c.secondaryLabel),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, height: 1.3, color: c.secondaryLabel),
          ),
        ),
      ],
    );

class _CalendarSection extends StatefulWidget {
  const _CalendarSection({super.key, required this.api, required this.granted});

  final GoogleApi api;
  final bool granted;

  @override
  State<_CalendarSection> createState() => _CalendarSectionState();
}

class _CalendarSectionState extends State<_CalendarSection> {
  final _title = TextEditingController();
  final _start = TextEditingController();
  final _end = TextEditingController();
  final _location = TextEditingController();
  final _attendees = TextEditingController();

  List<GoogleEvent> _events = const [];
  String? _error;
  bool _loading = true;
  bool _composing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.granted) _load();
  }

  @override
  void dispose() {
    for (final controller in [_title, _start, _end, _location, _attendees]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void _reload() {
    setState(() {
      _loading = true;
      _error = null;
    });
    _load();
  }

  Future<void> _load() async {
    List<GoogleEvent>? list;
    String? error;
    try {
      list = await widget.api.calendarEvents();
    } on GoogleApiException catch (e) {
      error = e.message;
    }
    if (!mounted) return;
    setState(() {
      _events = list ?? _events;
      _error = error;
      _loading = false;
    });
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    final start = _start.text.trim();
    if (title.isEmpty || start.isEmpty) {
      _snack('Enter a title and a start.');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.api.createEvent(
        summary: title,
        start: start,
        end: _end.text,
        location: _location.text,
        attendees: _splitList(_attendees.text),
      );
      if (!mounted) return;
      for (final controller in [_title, _start, _end, _location, _attendees]) {
        controller.clear();
      }
      setState(() => _composing = false);
      _snack('Event created: $title.');
      _reload();
    } on GoogleApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    if (!widget.granted) return _grantNotice(c, 'Calendar');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _toolbar(),
        const SizedBox(height: 12),
        Expanded(
          child: ListView(
            key: const ValueKey('calendar-list'),
            padding: const EdgeInsets.only(bottom: 24),
            children: [_composing ? _composeForm(c) : _eventList(c)],
          ),
        ),
      ],
    );
  }

  Widget _toolbar() => MindSyncCard(
        padding: const EdgeInsets.all(14),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            SecondaryButton(label: 'Refresh', expanded: false, height: 44, onPressed: _reload),
            SecondaryButton(
              label: _composing ? 'Cancel' : 'New event',
              expanded: false,
              height: 44,
              onPressed: () => setState(() => _composing = !_composing),
            ),
          ],
        ),
      );

  Widget _composeForm(MindSyncColors c) => MindSyncCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _formTitle(c, 'New event'),
            _input(_title, 'Title', key: const ValueKey('event-title')),
            _input(_start, 'Start, e.g. 2026-12-22 or 2026-12-22T15:00:00+05:30', key: const ValueKey('event-start')),
            _input(_end, 'End (optional, same format)'),
            _input(_location, 'Location (optional)'),
            _input(_attendees, 'Guests (optional, emails separated by commas)', keyboard: TextInputType.emailAddress),
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                'Use a date alone for an all-day event.',
                style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
              ),
            ),
            PrimaryButton(
              label: 'Create event',
              expanded: false,
              height: 44,
              onPressed: _saving ? null : _save,
            ),
          ],
        ),
      );

  Widget _eventList(MindSyncColors c) {
    if (_loading) return const EmptyStateText('Loading events…');
    final days = <String, List<GoogleEvent>>{};
    for (final event in _events) {
      days.putIfAbsent(_dayKey(event.start), () => []).add(event);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_error != null) _errorBlock(c, _error!, _reload),
        if (_events.isEmpty && _error == null) const EmptyStateText('No upcoming events.'),
        if (_events.isNotEmpty) const SectionLabel('Upcoming', uppercase: true),
        for (final day in days.entries) ...[
          SectionLabel(_dayLabel(day.key)),
          for (final event in day.value) _eventCard(c, event),
        ],
      ],
    );
  }

  Widget _eventCard(MindSyncColors c, GoogleEvent event) => MindSyncCard(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              event.summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: c.label),
            ),
            const SizedBox(height: 6),
            _iconLine(c, Icons.schedule_rounded, _timeRange(event)),
            if (event.location.isNotEmpty) ...[
              const SizedBox(height: 4),
              _iconLine(c, Icons.place_outlined, event.location),
            ],
          ],
        ),
      );
}
