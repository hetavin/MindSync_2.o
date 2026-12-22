import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// A failure the user can read. [statusCode] is 0 when no usable answer came back: a timeout,
/// a dropped connection, or a reply that could not be read.
class GoogleApiException implements Exception {
  GoogleApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

/// Which Google services the account has connected, from GET /v1/integrations/google/status.
class GoogleStatus {
  const GoogleStatus({
    required this.configured,
    required this.connected,
    this.googleEmail,
    this.calendar = false,
    this.gmail = false,
    this.contacts = false,
  });

  /// False when the server has no Google Workspace keys set up.
  final bool configured;
  final bool connected;
  final String? googleEmail;
  final bool calendar;
  final bool gmail;
  final bool contacts;
}

/// The Google sign-in link to open in the browser, and how long the server keeps it open.
class GoogleConnectStart {
  const GoogleConnectStart({required this.authUrl, required this.expiresIn});

  final String authUrl;
  final int expiresIn;
}

/// A calendar event. [start] and [end] are ISO date-times, or plain dates for all-day events.
class GoogleEvent {
  const GoogleEvent({
    required this.id,
    required this.summary,
    required this.start,
    required this.end,
    required this.allDay,
    required this.location,
    required this.attendees,
  });

  final String id;
  final String summary;
  final String start;
  final String end;
  final bool allDay;
  final String location;

  /// Email addresses of the guests.
  final List<String> attendees;
}

/// A Gmail message. The list fills the summary fields; [GoogleApi.gmailMessage] also fills [body].
class GmailMessage {
  const GmailMessage({
    required this.id,
    required this.from,
    required this.to,
    required this.subject,
    required this.date,
    required this.snippet,
    required this.unread,
    this.body = '',
  });

  final String id;
  final String from;
  final String to;
  final String subject;
  final String date;
  final String snippet;
  final bool unread;
  final String body;
}

/// A Google contact.
class GoogleContact {
  const GoogleContact({
    required this.resourceName,
    required this.name,
    required this.emails,
    required this.phones,
    required this.organization,
  });

  final String resourceName;
  final String name;
  final List<String> emails;
  final List<String> phones;
  final String organization;
}

// ---- Plain parsing: takes the decoded JSON, so it can be tested without a network ----

GoogleStatus parseGoogleStatus(Map<String, dynamic> json) {
  final services = _map(json['services']);
  return GoogleStatus(
    configured: json['configured'] == true,
    connected: json['connected'] == true,
    googleEmail: _text(json['google_email']).isEmpty ? null : _text(json['google_email']),
    calendar: services['calendar'] == true,
    gmail: services['gmail'] == true,
    contacts: services['contacts'] == true,
  );
}

GoogleConnectStart parseConnectStart(Map<String, dynamic> json) {
  final url = _text(json['auth_url']);
  final uri = Uri.tryParse(url);
  // The app opens this link, so it must be the https page Google gave.
  if (uri == null || uri.scheme != 'https') {
    throw GoogleApiException(0, 'The server did not return a Google sign-in link. Try again.');
  }
  final expires = json['expires_in'];
  return GoogleConnectStart(
    authUrl: url,
    expiresIn: expires is num && expires > 0 ? expires.toInt() : 300,
  );
}

List<GoogleEvent> parseCalendarEvents(Map<String, dynamic> json) =>
    [for (final item in _maps(json['events'])) parseCalendarEvent(item)];

GoogleEvent parseCalendarEventReply(Map<String, dynamic> json) => parseCalendarEvent(_map(json['event']));

GoogleEvent parseCalendarEvent(Map<String, dynamic> json) => GoogleEvent(
      id: _text(json['id']),
      summary: _text(json['summary'], fallback: '(No title)'),
      start: _text(json['start']),
      end: _text(json['end']),
      allDay: json['all_day'] == true,
      location: _text(json['location']),
      attendees: [
        for (final guest in _maps(json['attendees']))
          if (_text(guest['email']).isNotEmpty) _text(guest['email']),
      ],
    );

List<GmailMessage> parseGmailMessages(Map<String, dynamic> json) =>
    [for (final item in _maps(json['messages'])) parseGmailMessage(item)];

/// The full message from GET /gmail/messages/{id}.
GmailMessage parseGmailDetail(Map<String, dynamic> json) => parseGmailMessage(_map(json['message']));

GmailMessage parseGmailMessage(Map<String, dynamic> json) => GmailMessage(
      id: _text(json['id']),
      from: _text(json['from']),
      to: _text(json['to']),
      subject: _text(json['subject'], fallback: '(No subject)'),
      date: _text(json['date']),
      snippet: _text(json['snippet']),
      unread: json['unread'] == true,
      body: _text(json['body']),
    );

/// The id of the sent message. Throws when the server did not confirm the send.
String parseSendReply(Map<String, dynamic> json) {
  if (json['ok'] != true) {
    throw GoogleApiException(0, 'Google did not confirm that the email was sent.');
  }
  return _text(json['id']);
}

List<GoogleContact> parseContacts(Map<String, dynamic> json) =>
    [for (final item in _maps(json['contacts'])) parseContact(item)];

GoogleContact parseContactReply(Map<String, dynamic> json) => parseContact(_map(json['contact']));

GoogleContact parseContact(Map<String, dynamic> json) => GoogleContact(
      resourceName: _text(json['resource_name']),
      name: _text(json['name'], fallback: 'Unnamed contact'),
      emails: _strings(json['emails']),
      phones: _strings(json['phones']),
      organization: _text(json['organization']),
    );

/// The message to show for a failed answer. The server words its own errors for the user, so its
/// "detail" text is used when it has one. [body] is the raw response text.
String googleErrorMessage(int statusCode, String body) {
  final detail = _serverDetail(body);
  if (detail != null) return detail;
  if (statusCode == 503) return 'Google is not set up on the server yet.';
  if (statusCode >= 500) return 'Google or the MindSync server had a problem (error $statusCode). Try again.';
  return switch (statusCode) {
    401 => 'Your MindSync session ended. Sign in again.',
    403 => 'Google did not allow that. Reconnect Google and allow this service.',
    404 => 'Google could not find that item.',
    409 => 'That was already started. Try again.',
    410 => 'The Google connection expired. Try again.',
    422 => 'Check the details you entered.',
    429 => 'Too many attempts. Wait a few minutes and try again.',
    _ => 'Something went wrong (error $statusCode).',
  };
}

String? _serverDetail(String body) {
  Object? data;
  try {
    data = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (data is! Map) return null;
  final detail = data['detail'];
  if (detail is String && detail.trim().isNotEmpty) return detail;
  // A request the server could not read lists its problems. Name the first one.
  final Object? problems = detail is List ? detail : (detail is Map ? detail['errors'] : null);
  if (problems is List) {
    for (final problem in problems) {
      final msg = problem is Map ? problem['msg'] : null;
      if (msg is String && msg.trim().isNotEmpty) {
        return 'Check the details you entered: ${msg.replaceFirst('Value error, ', '')}.';
      }
    }
  }
  return null;
}

String _text(Object? value, {String fallback = ''}) {
  if (value is String && value.trim().isNotEmpty) return value;
  if (value is num || value is bool) return '$value';
  return fallback;
}

Map<String, dynamic> _map(Object? value) => value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

List<Map<String, dynamic>> _maps(Object? value) => value is List
    ? [for (final item in value) if (item is Map) Map<String, dynamic>.from(item)]
    : const <Map<String, dynamic>>[];

List<String> _strings(Object? value) => value is List
    ? <String>[for (final item in value) if (item is String && item.trim().isNotEmpty) item]
    : const <String>[];

/// {key: value} with the value trimmed, or nothing when it is blank. Keeps empty optional fields out of a request.
Map<String, String> _optional(String key, String? value) {
  final trimmed = value?.trim() ?? '';
  return trimmed.isEmpty ? const <String, String>{} : {key: trimmed};
}

// ---- The client ----

/// Calls the Google endpoints of the MindSync server with the account's session token.
class GoogleApi {
  GoogleApi({required this.baseUrl, required this.token, http.Client? client})
      : _client = client ?? http.Client(),
        _ownsClient = client == null;

  final String baseUrl;
  final String token;
  final http.Client _client;
  final bool _ownsClient;

  /// A sleeping free server can take about a minute to wake.
  static const Duration timeout = Duration(seconds: 60);

  static const _root = '/v1/integrations/google';
  static final _trailingSlashes = RegExp(r'/+$');

  Future<GoogleStatus> status() async => parseGoogleStatus(await _getMap('$_root/status'));

  Future<GoogleConnectStart> startConnect({
    required String connectId,
    List<String> services = const ['calendar', 'gmail', 'contacts'],
  }) async =>
      parseConnectStart(await _postMap('$_root/connect/start', {'connect_id': connectId, 'services': services}));

  /// One check of the browser step. Null while Google's page is still open; the status once connected.
  Future<GoogleStatus?> pollConnect(String connectId) async {
    final response = await _send('POST', '$_root/connect/poll', body: {'connect_id': connectId});
    if (response.statusCode == 202) return null;
    return parseGoogleStatus(_checkedMap(response));
  }

  Future<GoogleStatus> disconnect() async => parseGoogleStatus(await _postMap('$_root/disconnect', const {}));

  Future<List<GoogleEvent>> calendarEvents({String? query, int maxResults = 15}) async => parseCalendarEvents(
        await _getMap('$_root/calendar/events', query: {'max_results': '$maxResults', ..._optional('q', query)}),
      );

  Future<GoogleEvent> createEvent({
    required String summary,
    required String start,
    String? end,
    String? location,
    List<String> attendees = const [],
  }) async {
    final guests = [for (final guest in attendees) if (guest.trim().isNotEmpty) guest.trim()];
    return parseCalendarEventReply(await _postMap('$_root/calendar/events', {
      'summary': summary.trim(),
      'start': start.trim(),
      ..._optional('end', end),
      ..._optional('location', location),
      if (guests.isNotEmpty) 'attendees': guests,
    }));
  }

  Future<List<GmailMessage>> gmailMessages({String? query, int maxResults = 12}) async => parseGmailMessages(
        await _getMap('$_root/gmail/messages', query: {'max_results': '$maxResults', ..._optional('q', query)}),
      );

  Future<GmailMessage> gmailMessage(String id) async =>
      parseGmailDetail(await _getMap('$_root/gmail/messages/${Uri.encodeComponent(id)}'));

  /// Sends one email and returns the sent message's id. Call this only after the user has confirmed the send.
  Future<String> sendGmail({
    required String to,
    required String subject,
    required String body,
    List<String> cc = const [],
  }) async {
    final copies = [for (final address in cc) if (address.trim().isNotEmpty) address.trim()];
    return parseSendReply(await _postMap('$_root/gmail/send', {
      'to': to.trim(),
      'subject': subject.trim(),
      'body': body,
      if (copies.isNotEmpty) 'cc': copies,
    }));
  }

  Future<List<GoogleContact>> contacts({String? query, int pageSize = 20}) async => parseContacts(
        await _getMap('$_root/contacts', query: {'page_size': '$pageSize', ..._optional('q', query)}),
      );

  Future<GoogleContact> createContact({
    required String name,
    String? email,
    String? phone,
    String? organization,
  }) async =>
      parseContactReply(await _postMap('$_root/contacts', {
        'name': name.trim(),
        ..._optional('email', email),
        ..._optional('phone', phone),
        ..._optional('organization', organization),
      }));

  /// Closes the network client when this object created it.
  void close() {
    if (_ownsClient) _client.close();
  }

  Future<Map<String, dynamic>> _getMap(String path, {Map<String, String> query = const {}}) async =>
      _checkedMap(await _send('GET', path, query: query));

  Future<Map<String, dynamic>> _postMap(String path, Map<String, dynamic> body) async =>
      _checkedMap(await _send('POST', path, body: body));

  Map<String, dynamic> _checkedMap(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GoogleApiException(response.statusCode, googleErrorMessage(response.statusCode, response.body));
    }
    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw GoogleApiException(0, 'The server sent an answer that could not be read.');
    }
    if (decoded is! Map) {
      throw GoogleApiException(0, 'The server sent an answer that could not be read.');
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, String> query = const {},
    Map<String, dynamic>? body,
  }) async {
    var uri = Uri.parse('${baseUrl.replaceFirst(_trailingSlashes, '')}$path');
    if (query.isNotEmpty) uri = uri.replace(queryParameters: query);
    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
    };
    Future<http.Response> request() => method == 'GET'
        ? _client.get(uri, headers: headers)
        : _client.post(uri, headers: headers, body: jsonEncode(body ?? const <String, dynamic>{}));
    try {
      return await request().timeout(timeout);
    } on TimeoutException {
      throw GoogleApiException(0, 'The MindSync server is waking up. Wait a minute and try again.');
    } on http.ClientException {
      throw GoogleApiException(0, 'Could not reach the MindSync server. Check your internet connection.');
    }
  }
}
