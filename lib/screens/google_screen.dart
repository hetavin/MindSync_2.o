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
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const BackHeader(
                backLabel: 'Settings',
                title: 'Google',
                subtitle: 'Gmail, Contacts and Calendar on your Google account.',
              ),
              const SizedBox(height: 16),
              ..._body(c, status),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _body(MindSyncColors c, GoogleStatus? status) {
    if (status == null) return [_statusCard(c)];
    if (!status.connected) return [_connectCard(c, status)];
    return [
      MindSyncCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              status.googleEmail == null ? 'Connected' : 'Connected as ${status.googleEmail}',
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
      ),
      const SizedBox(height: 16),
      SegmentedPillBar(
        items: const ['Gmail', 'Contacts', 'Calendar'],
        selectedIndex: _section,
        onChanged: (i) => setState(() => _section = i),
      ),
      const SizedBox(height: 16),
      _sectionFor(status),
    ];
  }

  Widget _sectionFor(GoogleStatus status) => switch (_section) {
        1 => _ContactsSection(key: const ValueKey('contacts'), api: _api, granted: status.contacts),
        2 => _CalendarSection(key: const ValueKey('calendar'), api: _api, granted: status.calendar),
        _ => _GmailSection(key: const ValueKey('gmail'), api: _api, granted: status.gmail),
      };

  Widget _statusCard(MindSyncColors c) {
    final error = _statusError;
    if (error == null) {
      return MindSyncCard(
        padding: const EdgeInsets.all(16),
        child: Text('Checking your Google connection…', style: TextStyle(fontSize: 14, color: c.secondaryLabel)),
      );
    }
    return MindSyncCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(error, style: TextStyle(fontSize: 14, color: c.red)),
          const SizedBox(height: 12),
          SecondaryButton(label: 'Try again', expanded: false, onPressed: _retryStatus),
        ],
      ),
    );
  }

  Widget _connectCard(MindSyncColors c, GoogleStatus status) {
    return MindSyncCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Not connected',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.label),
          ),
          const SizedBox(height: 6),
          Text(
            'Connect Google to read and send Gmail, manage Contacts and see Calendar events. '
            'MindSync opens Google in your browser to sign in.',
            style: TextStyle(fontSize: 13.5, height: 1.35, color: c.secondaryLabel),
          ),
          if (!status.configured) ...[
            const SizedBox(height: 8),
            Text('Google is not set up on the server yet.', style: TextStyle(fontSize: 13, color: c.red)),
          ],
          if (_connecting) ...[
            const SizedBox(height: 10),
            Text(
              'Finish signing in to Google in your browser. MindSync checks again every few seconds.',
              style: TextStyle(fontSize: 13, height: 1.35, color: c.secondaryLabel),
            ),
            if (_pageLink != null) ...[
              const SizedBox(height: 8),
              Text(
                'Your browser did not open. Copy this link into it:',
                style: TextStyle(fontSize: 13, color: c.secondaryLabel),
              ),
              const SizedBox(height: 4),
              SelectableText(_pageLink!, style: TextStyle(fontSize: 12.5, color: c.blue)),
            ],
          ],
          if (_connectError != null) ...[
            const SizedBox(height: 10),
            Text(_connectError!, style: TextStyle(fontSize: 13, color: c.red)),
          ],
          const SizedBox(height: 14),
          if (_connecting)
            SecondaryButton(label: 'Cancel', onPressed: _cancelConnect)
          else
            PrimaryButton(
              label: 'Connect Google',
              onPressed: status.configured ? _connect : null,
            ),
        ],
      ),
    );
  }
}

/// Shown in place of a section whose Google service was not allowed on the consent page.
Widget _grantNotice(MindSyncColors c, String service) => MindSyncCard(
      padding: const EdgeInsets.all(14),
      child: Text(
        '$service was not allowed on Google. Disconnect Google, then connect it again and allow $service.',
        style: TextStyle(fontSize: 13.5, height: 1.35, color: c.secondaryLabel),
      ),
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

/// The error line above a section's list.
Widget _errorLine(MindSyncColors c, String message) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(message, style: TextStyle(fontSize: 13, color: c.red)),
    );

/// Splits "a@x.com, b@y.com" into the non-empty parts.
List<String> _splitList(String raw) => [
      for (final part in raw.split(',')) if (part.trim().isNotEmpty) part.trim(),
    ];

final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

// ---- Gmail ----

class _GmailSection extends StatefulWidget {
  const _GmailSection({super.key, required this.api, required this.granted});

  final GoogleApi api;
  final bool granted;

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
  bool _loading = true;
  bool _composing = false;
  bool _sending = false;
  String? _openingId;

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
    List<GmailMessage>? list;
    String? error;
    try {
      list = await widget.api.gmailMessages(query: _search.text);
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
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(full.subject),
          content: SingleChildScrollView(
            child: SelectableText(
              'From: ${full.from}\nDate: ${full.date}\n\n${full.body.isEmpty ? full.snippet : full.body}',
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Close')),
          ],
        ),
      );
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

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    if (!widget.granted) return _grantNotice(c, 'Gmail');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MindSyncCard(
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
              const SizedBox(height: 12),
              if (_composing)
                _composeForm()
              else
                SecondaryButton(
                  label: 'Write email',
                  expanded: false,
                  height: 44,
                  onPressed: () => setState(() => _composing = true),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _messageList(c),
      ],
    );
  }

  Widget _composeForm() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _input(_to, 'To', key: const ValueKey('gmail-to'), keyboard: TextInputType.emailAddress),
          _input(_cc, 'Cc (optional, separate with commas)', keyboard: TextInputType.emailAddress),
          _input(_subject, 'Subject', key: const ValueKey('gmail-subject')),
          _input(_body, 'Message', key: const ValueKey('gmail-body'), maxLines: 6),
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
      );

  Widget _messageList(MindSyncColors c) {
    if (_loading) return const EmptyStateText('Loading mail…');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_error != null) _errorLine(c, _error!),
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
          const EmptyStateText('No emails match.'),
      ],
    );
  }

  Widget _messageRow(MindSyncColors c, GmailMessage m) => ListTile(
        onTap: _openingId == null ? () => _open(m) : null,
        title: Text(
          m.subject,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14.5,
            fontWeight: m.unread ? FontWeight.w700 : FontWeight.w500,
            color: c.label,
          ),
        ),
        subtitle: Text(
          '${m.from}\n${m.snippet}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
        ),
        trailing: _openingId == m.id
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : null,
      );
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
        MindSyncCard(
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
              const SizedBox(height: 12),
              if (_composing)
                _composeForm()
              else
                SecondaryButton(
                  label: 'Add contact',
                  expanded: false,
                  height: 44,
                  onPressed: () => setState(() => _composing = true),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _contactList(c),
      ],
    );
  }

  Widget _composeForm() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
      );

  Widget _contactList(MindSyncColors c) {
    if (_loading) return const EmptyStateText('Loading contacts…');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_error != null) _errorLine(c, _error!),
        if (_contacts.isNotEmpty)
          MindSyncCard(
            child: Column(
              children: [
                for (var i = 0; i < _contacts.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: c.divider),
                  ListTile(
                    title: Text(
                      _contacts[i].name,
                      style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: c.label),
                    ),
                    subtitle: Text(
                      [
                        _contacts[i].organization,
                        ..._contacts[i].emails,
                        ..._contacts[i].phones,
                      ].where((part) => part.isNotEmpty).join(' · '),
                      style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                    ),
                  ),
                ],
              ],
            ),
          )
        else if (_error == null)
          const EmptyStateText('No contacts found.'),
      ],
    );
  }
}

// ---- Calendar ----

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

  /// "2026-12-22T15:00:00+05:30" shows as "2026-12-22  15:00". A plain date stays as it is.
  static String _when(GoogleEvent e) {
    if (e.allDay) return e.start;
    final t = e.start.indexOf('T');
    if (t < 0) return e.start;
    return '${e.start.substring(0, t)}  ${e.start.substring(t + 1, min(t + 6, e.start.length))}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    if (!widget.granted) return _grantNotice(c, 'Calendar');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MindSyncCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  SecondaryButton(label: 'Refresh', expanded: false, height: 44, onPressed: _reload),
                  if (_composing)
                    SecondaryButton(
                      label: 'Cancel',
                      expanded: false,
                      height: 44,
                      onPressed: () => setState(() => _composing = false),
                    )
                  else
                    SecondaryButton(
                      label: 'New event',
                      expanded: false,
                      height: 44,
                      onPressed: () => setState(() => _composing = true),
                    ),
                ],
              ),
              if (_composing) ...[
                const SizedBox(height: 12),
                _composeForm(),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        _eventList(c),
      ],
    );
  }

  Widget _composeForm() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _input(_title, 'Title', key: const ValueKey('event-title')),
          _input(_start, 'Start, e.g. 2026-12-22 or 2026-12-22T15:00:00+05:30', key: const ValueKey('event-start')),
          _input(_end, 'End (optional, same format)'),
          _input(_location, 'Location (optional)'),
          _input(_attendees, 'Guests (optional, emails separated by commas)', keyboard: TextInputType.emailAddress),
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              'Use a date alone for an all-day event.',
              style: TextStyle(fontSize: 12.5, color: context.msColors.secondaryLabel),
            ),
          ),
          PrimaryButton(
            label: 'Create event',
            expanded: false,
            height: 44,
            onPressed: _saving ? null : _save,
          ),
        ],
      );

  Widget _eventList(MindSyncColors c) {
    if (_loading) return const EmptyStateText('Loading events…');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_error != null) _errorLine(c, _error!),
        const SectionLabel('Upcoming', uppercase: true),
        if (_events.isNotEmpty)
          MindSyncCard(
            child: Column(
              children: [
                for (var i = 0; i < _events.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: c.divider),
                  ListTile(
                    title: Text(
                      _events[i].summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: c.label),
                    ),
                    subtitle: Text(
                      [
                        _when(_events[i]),
                        if (_events[i].location.isNotEmpty) _events[i].location,
                      ].join('\n'),
                      style: TextStyle(fontSize: 12.5, color: c.secondaryLabel),
                    ),
                  ),
                ],
              ],
            ),
          )
        else if (_error == null)
          const EmptyStateText('No upcoming events.'),
      ],
    );
  }
}
