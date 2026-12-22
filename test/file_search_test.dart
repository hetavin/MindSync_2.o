import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/services/file_search.dart';

Map<String, dynamic> f(String name, {String dir = r'C:\Users\viper\Documents', DateTime? modified, bool isDir = false, String sid = 's1'}) => {
      'name': name,
      'path': '$dir\\$name',
      'is_dir': isDir,
      'size': 1000,
      'modified_at': (modified ?? DateTime(2026, 11, 1)).toUtc().toIso8601String(),
      'device_session_id': sid,
      'device_name': 'Viper',
    };

void main() {
  final now = DateTime(2026, 12, 3, 12);

  test('plain chat and planner commands are not file searches', () {
    expect(parseFileQuery('list folder Projects', const []), isNull);
    expect(parseFileQuery('run workflow daily-standup-notes', const []), isNull);
    expect(parseFileQuery('hello there', const []), isNull);
  });

  test('stopwords are removed and keywords kept', () {
    final q = parseFileQuery('find my resume file please', const [])!;
    expect(q.terms, ['resume']);
    expect(q.extensions, isEmpty);
  });

  test('type words map to extensions and are not keywords', () {
    final q = parseFileQuery('where is my budget spreadsheet', const [])!;
    expect(q.terms, ['budget']);
    expect(q.extensions, containsAll(['xls', 'xlsx', 'csv']));
    expect(q.typeLabel, 'spreadsheet');

    final img = parseFileQuery('show me the goa trip photos', const [])!;
    expect(img.terms, ['goa', 'trip']);
    expect(img.extensions, contains('jpg'));
  });

  test('a name with an extension triggers search without a verb', () {
    final q = parseFileQuery('resume.pdf', const [])!;
    expect(q.terms, ['resume']);
    expect(q.extensions, contains('pdf'));
    expect(parseFileQuery('invoice pdf', const [])!.terms, ['invoice']);
  });

  test('time hints are recognised and not used as keywords', () {
    expect(parseFileQuery('find report from last week', const [])!.timeHint, 'last_week');
    expect(parseFileQuery('find report from yesterday', const [])!.timeHint, 'yesterday');
    expect(parseFileQuery('find the latest invoice', const [])!.timeHint, 'recent');
    expect(parseFileQuery('find report from last week', const [])!.terms, ['report']);
  });

  test('device hint picks a known device and drops its words', () {
    final q = parseFileQuery('find notes.txt on my Viper laptop', const ['Viper · HP EliteBook 850 G8'])!;
    expect(q.deviceHint, 'Viper · HP EliteBook 850 G8');
    expect(q.terms, ['notes']);
  });

  test('requested type wins over a same-named file of another type', () {
    final q = parseFileQuery('find resume pdf', const [])!;
    final out = rankResults([f('resume.docx'), f('resume.pdf')], q, now);
    expect(out.best!.entry['name'], 'resume.pdf');
    expect(out.ambiguous, isEmpty);
  });

  test('time hint ranks the matching file first', () {
    final q = parseFileQuery('find report from yesterday', const [])!;
    final out = rankResults([
      f('report.txt', modified: DateTime(2026, 10, 1)),
      f('report.md', modified: DateTime(2026, 12, 2, 9)),
    ], q, now);
    expect(out.best!.entry['name'], 'report.md');
  });

  test('equally good matches on two devices are ambiguous', () {
    final q = parseFileQuery('find budget.xlsx', const [])!;
    final out = rankResults([
      f('budget.xlsx', sid: 's1'),
      f('budget.xlsx', dir: r'D:\Users\viper\Work', sid: 's2'),
    ], q, now);
    expect(out.ambiguous.length, 2);
  });

  test('no full match gives suggestions', () {
    final q = parseFileQuery('find tax return 2025', const [])!;
    final out = rankResults([f('tax notes.txt'), f('return policy.pdf'), f('holiday.jpg')], q, now);
    expect(out.notFound, isTrue);
    expect(out.best, isNull);
    expect(out.suggestions.first.coverage, greaterThan(0));
    expect(out.suggestions.length, 3);
  });

  test('system folders and folders rank below user files', () {
    final q = parseFileQuery('find config', const [])!;
    final out = rankResults([
      f('config.json', dir: r'C:\Windows\System32'),
      f('config', isDir: true),
      f('config.json'),
    ], q, now);
    expect(out.ranked.first.entry['path'], r'C:\Users\viper\Documents\config.json');
  });

  test('the same file reported twice by one device is listed once', () {
    final q = parseFileQuery('find resume pdf', const [])!;
    final out = rankResults([f('resume.pdf'), f('resume.pdf')], q, now);
    expect(out.ranked.length, 1);
  });

  test('entryExt reads the extension from the field or from the name', () {
    expect(entryExt({'name': 'Report.PDF'}), 'pdf');
    expect(entryExt({'name': 'notes', 'extension': '.TXT'}), 'txt');
    expect(entryExt({'name': 'folder'}), '');
  });
}
