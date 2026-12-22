/// Rule-based file search: turns "find my resume pdf from last week" into keywords, file
/// types and a time window, and ranks the entries that the computers return.
///
/// Everything here is plain rules; nothing calls a language model.
library;

class FileQuery {
  const FileQuery({
    required this.raw,
    required this.terms,
    this.extensions = const [],
    this.typeLabel,
    this.timeHint,
    this.deviceHint,
    this.wantsFolder = false,
  });

  final String raw;

  /// Lowercase keywords that should appear in the file name.
  final List<String> terms;

  /// Lowercase extensions without the dot (empty: any type).
  final List<String> extensions;
  final String? typeLabel;

  /// today | yesterday | this_week | last_week | this_month | last_month | recent
  final String? timeHint;

  /// A device name (or part of one) the user asked to search on.
  final String? deviceHint;
  final bool wantsFolder;

  String get joinedTerms => terms.join(' ');
}

class RankedFile {
  RankedFile(this.entry, this.score, this.coverage);
  final Map<String, dynamic> entry;
  final double score;

  /// The share of the query's keywords that the file name contains (0 to 1).
  final double coverage;
}

class RankOutcome {
  const RankOutcome({
    required this.ranked,
    this.best,
    this.ambiguous = const [],
    this.notFound = false,
    this.suggestions = const [],
  });
  final List<RankedFile> ranked;
  final RankedFile? best;

  /// Two or more equally good full matches: the user should pick one.
  final List<RankedFile> ambiguous;
  final bool notFound;
  final List<RankedFile> suggestions;
}

const _types = <String, ({String label, List<String> exts})>{
  'pdf': (label: 'PDF', exts: ['pdf']),
  'word': (label: 'Word document', exts: ['doc', 'docx']),
  'doc': (label: 'Word document', exts: ['doc', 'docx']),
  'docx': (label: 'Word document', exts: ['doc', 'docx']),
  'excel': (label: 'spreadsheet', exts: ['xls', 'xlsx', 'csv']),
  'sheet': (label: 'spreadsheet', exts: ['xls', 'xlsx', 'csv']),
  'spreadsheet': (label: 'spreadsheet', exts: ['xls', 'xlsx', 'csv']),
  'xls': (label: 'spreadsheet', exts: ['xls', 'xlsx', 'csv']),
  'xlsx': (label: 'spreadsheet', exts: ['xls', 'xlsx', 'csv']),
  'csv': (label: 'spreadsheet', exts: ['xls', 'xlsx', 'csv']),
  'ppt': (label: 'presentation', exts: ['ppt', 'pptx']),
  'pptx': (label: 'presentation', exts: ['ppt', 'pptx']),
  'powerpoint': (label: 'presentation', exts: ['ppt', 'pptx']),
  'presentation': (label: 'presentation', exts: ['ppt', 'pptx']),
  'slides': (label: 'presentation', exts: ['ppt', 'pptx']),
  'image': (label: 'image', exts: _imageExts),
  'images': (label: 'image', exts: _imageExts),
  'photo': (label: 'image', exts: _imageExts),
  'photos': (label: 'image', exts: _imageExts),
  'picture': (label: 'image', exts: _imageExts),
  'pictures': (label: 'image', exts: _imageExts),
  'pic': (label: 'image', exts: _imageExts),
  'pics': (label: 'image', exts: _imageExts),
  'screenshot': (label: 'image', exts: _imageExts),
  'screenshots': (label: 'image', exts: _imageExts),
  'jpg': (label: 'image', exts: _imageExts),
  'jpeg': (label: 'image', exts: _imageExts),
  'png': (label: 'image', exts: _imageExts),
  'video': (label: 'video', exts: ['mp4', 'mkv', 'mov', 'avi', 'webm']),
  'videos': (label: 'video', exts: ['mp4', 'mkv', 'mov', 'avi', 'webm']),
  'movie': (label: 'video', exts: ['mp4', 'mkv', 'mov', 'avi', 'webm']),
  'mp4': (label: 'video', exts: ['mp4', 'mkv', 'mov', 'avi', 'webm']),
  'audio': (label: 'audio', exts: ['mp3', 'wav', 'm4a', 'flac', 'aac']),
  'music': (label: 'audio', exts: ['mp3', 'wav', 'm4a', 'flac', 'aac']),
  'song': (label: 'audio', exts: ['mp3', 'wav', 'm4a', 'flac', 'aac']),
  'mp3': (label: 'audio', exts: ['mp3', 'wav', 'm4a', 'flac', 'aac']),
  'zip': (label: 'archive', exts: ['zip', 'rar', '7z']),
  'archive': (label: 'archive', exts: ['zip', 'rar', '7z']),
  'code': (label: 'code', exts: ['js', 'ts', 'py', 'java', 'dart', 'rs', 'cpp', 'c', 'cs', 'go']),
  'text': (label: 'text', exts: ['txt', 'md']),
  'notes': (label: 'text', exts: ['txt', 'md']),
  'txt': (label: 'text', exts: ['txt', 'md']),
};

const _imageExts = ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic'];

const _stopwords = {
  'find', 'search', 'look', 'for', 'locate', 'where', 'is', "where's", 'wheres', 'my', 'the', 'a', 'an', 'file', 'files',
  'document', 'documents', 'please', 'show', 'me', 'get', 'on', 'in', 'from', 'of', 'that', 'called', 'named', 'with',
  'and', 'to', 'open', 'fetch', 'folder', 'folders', 'pc', 'computer', 'laptop', 'device',
};

const _timeWords = {'today', 'yesterday', 'this', 'last', 'week', 'month', 'recent', 'latest', 'newest'};

final _triggers = RegExp(r"^(?:please\s+)?(find|search|look\s+for|locate|where\s+is|where's|show\s+me|get\s+me|open\s+my|fetch)\b", caseSensitive: false);

/// Null when [text] isn't a request to find a file.
FileQuery? parseFileQuery(String text, List<String> deviceNames) {
  final raw = text.trim();
  if (raw.isEmpty) return null;
  final lower = raw.toLowerCase();
  final triggered = _triggers.hasMatch(lower);

  String? timeHint;
  if (RegExp(r'\btoday\b').hasMatch(lower)) {
    timeHint = 'today';
  } else if (RegExp(r'\byesterday\b').hasMatch(lower)) {
    timeHint = 'yesterday';
  } else if (RegExp(r'\bthis\s+week\b').hasMatch(lower)) {
    timeHint = 'this_week';
  } else if (RegExp(r'\blast\s+week\b').hasMatch(lower)) {
    timeHint = 'last_week';
  } else if (RegExp(r'\bthis\s+month\b').hasMatch(lower)) {
    timeHint = 'this_month';
  } else if (RegExp(r'\blast\s+month\b').hasMatch(lower)) {
    timeHint = 'last_month';
  } else if (RegExp(r'\b(recent|latest|newest)\b').hasMatch(lower)) {
    timeHint = 'recent';
  }

  // Device hint: "on <device>" / "from <device>" naming a known device.
  String? deviceHint;
  final deviceWords = <String>{};
  for (final m in RegExp(r'\b(?:on|from)\s+(?:my\s+)?([a-z0-9][\w\-]*(?:\s+[a-z0-9][\w\-]*){0,3})').allMatches(lower)) {
    final phrase = m.group(1)!;
    for (final name in deviceNames) {
      final n = name.toLowerCase();
      final words = phrase.split(RegExp(r'\s+'));
      final hit = n.contains(phrase) || words.any((w) => w.length >= 3 && n.split(RegExp(r'[^a-z0-9]+')).contains(w));
      if (hit) {
        deviceHint = name;
        deviceWords.addAll(words.where((w) => w.length >= 3 && n.contains(w)));
        break;
      }
    }
    if (deviceHint != null) break;
  }

  final tokens = lower
      .replaceAll(RegExp(r"[^\w\s\.\-']"), ' ')
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .toList();

  final exts = <String>[];
  String? typeLabel;
  final wantsFolder = RegExp(r'\b(folder|folders|directory)\b').hasMatch(lower);
  final terms = <String>[];
  for (var t in tokens) {
    t = t.replaceAll(RegExp(r"^[\.']+|[\.']+$"), '');
    if (t.isEmpty) continue;
    // "report.pdf" → term "report" + type pdf
    final dot = t.lastIndexOf('.');
    if (dot > 0 && dot < t.length - 1) {
      final ext = t.substring(dot + 1);
      final type = _types[ext];
      if (type != null) {
        for (final e in [ext, ...type.exts]) {
          if (!exts.contains(e)) exts.add(e);
        }
        typeLabel ??= type.label;
      } else if (RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext)) {
        if (!exts.contains(ext)) exts.add(ext);
      }
      t = t.substring(0, dot);
      // The name before an extension is always a keyword ("notes.txt").
      if (t.isNotEmpty && !terms.contains(t)) terms.add(t);
      continue;
    }
    final type = _types[t];
    if (type != null) {
      for (final e in type.exts) {
        if (!exts.contains(e)) exts.add(e);
      }
      typeLabel ??= type.label;
      continue;
    }
    if (_stopwords.contains(t) || _timeWords.contains(t) || deviceWords.contains(t) || t == 'directory') continue;
    if (!terms.contains(t)) terms.add(t);
  }

  // Without a trigger word, only treat it as a file search when it names a
  // file type together with a name ("budget xlsx", "resume.pdf").
  if (!triggered && (exts.isEmpty || terms.isEmpty)) return null;
  if (terms.isEmpty && exts.isEmpty) return null;

  return FileQuery(
    raw: raw,
    terms: terms,
    extensions: exts,
    typeLabel: typeLabel,
    timeHint: timeHint,
    deviceHint: deviceHint,
    wantsFolder: wantsFolder,
  );
}

String _stem(String name) {
  final dot = name.lastIndexOf('.');
  return (dot > 0 ? name.substring(0, dot) : name).toLowerCase();
}

/// The extension of an entry, lowercase and without the dot.
String entryExt(Map<String, dynamic> e) {
  final x = (e['extension'] as String?)?.toLowerCase();
  if (x != null && x.isNotEmpty) return x.replaceFirst('.', '');
  final name = (e['name'] as String?) ?? '';
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
}

bool _timeOk(String hint, DateTime m, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final weekStart = today.subtract(Duration(days: today.weekday - 1));
  switch (hint) {
    case 'today':
      return !m.isBefore(today);
    case 'yesterday':
      return !m.isBefore(today.subtract(const Duration(days: 1))) && m.isBefore(today);
    case 'this_week':
      return !m.isBefore(weekStart);
    case 'last_week':
      return !m.isBefore(weekStart.subtract(const Duration(days: 7))) && m.isBefore(weekStart);
    case 'this_month':
      return !m.isBefore(DateTime(now.year, now.month));
    case 'last_month':
      return !m.isBefore(DateTime(now.year, now.month - 1)) && m.isBefore(DateTime(now.year, now.month));
    case 'recent':
      return now.difference(m).inDays <= 14;
  }
  return true;
}

final _userProfile = RegExp(r'\\users\\[^\\]+\\', caseSensitive: false);
final _systemPath = RegExp(r'\\(windows|program files|program files \(x86\)|programdata|appdata|\$recycle\.bin)\\|\\\.', caseSensitive: false);

/// Scores one entry against [q]. Higher is a better match.
RankedFile scoreEntry(Map<String, dynamic> e, FileQuery q, DateTime now) {
  final name = ((e['name'] as String?) ?? '').toLowerCase();
  final path = (e['path'] as String?) ?? '';
  final isDir = e['is_dir'] == true;
  final stem = _stem(name);

  final hits = q.terms.where((t) => name.contains(t)).length;
  final coverage = q.terms.isEmpty ? 1.0 : hits / q.terms.length;
  var score = coverage * 60;
  final normalized = stem.replaceAll(RegExp(r'[_\-\.\s]+'), ' ').trim();
  if (q.terms.isNotEmpty && normalized == q.joinedTerms) score += 25;
  if (q.terms.isNotEmpty && stem.startsWith(q.terms.first)) score += 10;

  if (q.extensions.isNotEmpty && !isDir) {
    score += q.extensions.contains(entryExt(e)) ? 20 : -30;
  }

  final modified = DateTime.tryParse((e['modified_at'] as String?) ?? '')?.toLocal();
  if (q.timeHint != null && modified != null) {
    score += _timeOk(q.timeHint!, modified, now) ? 15 : -10;
  }
  if (modified != null) {
    final days = now.difference(modified).inDays.clamp(0, 365);
    score += 5 * (1 - days / 365);
  }
  if (_userProfile.hasMatch(path)) score += 5;
  if (_systemPath.hasMatch(path) || name.startsWith('.')) score -= 15;
  if (isDir && !q.wantsFolder) score -= 5;

  return RankedFile(e, score, coverage);
}

/// Ranks [entries] for [q]: duplicates (same device and path) are dropped, the best
/// full match is picked, and ties between full matches are reported as ambiguous.
RankOutcome rankResults(List<Map<String, dynamic>> entries, FileQuery q, DateTime now) {
  final seen = <String>{};
  final ranked = <RankedFile>[];
  for (final e in entries) {
    final key = '${e['device_session_id'] ?? ''}|${e['path'] ?? e['name']}';
    if (!seen.add(key)) continue;
    ranked.add(scoreEntry(e, q, now));
  }
  ranked.sort((a, b) => b.score.compareTo(a.score));

  final full = ranked.where((r) => r.coverage >= 1).toList();
  if (full.isEmpty) {
    return RankOutcome(ranked: ranked, notFound: true, suggestions: ranked.take(5).toList());
  }
  final best = full.first;
  if (full.length >= 2 && (full[0].score - full[1].score).abs() < 3 && full[0].entry['path'] != full[1].entry['path']) {
    final tied = full.where((r) => (best.score - r.score).abs() < 3).take(5).toList();
    return RankOutcome(ranked: ranked, best: best, ambiguous: tied);
  }
  return RankOutcome(ranked: ranked, best: best);
}
