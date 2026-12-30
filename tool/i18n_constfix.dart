// Haalt 'const' weg waar tr(...) dat ongeldig maakt (herhaalt tot schoon).
//   dart run tool/i18n_constfix.dart
import 'dart:io';

const _codes = {
  'CONST_EVAL_METHOD_INVOCATION',
  'CONST_WITH_NON_CONST',
  'CONST_WITH_NON_CONSTANT_ARGUMENT',
  'NON_CONSTANT_LIST_ELEMENT',
  'NON_CONSTANT_MAP_ELEMENT',
  'NON_CONSTANT_MAP_VALUE',
  'NON_CONSTANT_SET_ELEMENT',
  'INVALID_CONSTANT',
  'CONST_INITIALIZED_WITH_NON_CONSTANT_VALUE',
  'CONST_EVAL_TYPE_BOOL_NUM_STRING',
};

int offsetOf(String src, int line, int col) {
  var l = 1, i = 0;
  while (l < line && i < src.length) {
    if (src[i] == '\n') l++;
    i++;
  }
  return i + col - 1;
}

void main() {
  for (var round = 1; round <= 40; round++) {
    final r = Process.runSync('dart', ['analyze', '--format=machine', 'lib'],
        runInShell: true);
    final lines = '${r.stdout}\n${r.stderr}'
        .split('\n')
        .where((l) => l.split('|').length >= 8)
        .toList();
    final errs = <String, List<int>>{};
    for (final l in lines) {
      final f = l.split('|');
      if (f[0] != 'ERROR' || !_codes.contains(f[2])) continue;
      final file = f[3];
      final src = File(file).readAsStringSync();
      errs.putIfAbsent(file, () => []).add(
          offsetOf(src, int.parse(f[4]), int.parse(f[5])));
    }
    if (errs.isEmpty) {
      stdout.writeln('schoon na $round ronde(s)');
      return;
    }
    var fixed = 0;
    errs.forEach((file, offsets) {
      var src = File(file).readAsStringSync();
      final targets = <int>{};
      for (final off in offsets) {
        final before = src.substring(0, off);
        final m = RegExp(r'\bconst\b').allMatches(before).lastOrNull;
        if (m != null) targets.add(m.start);
      }
      for (final t in targets.toList()..sort((a, b) => b.compareTo(a))) {
        // Declaratie ('static const x =' / 'const x =') wordt 'final'.
        final after = src.substring(t + 5);
        final decl = RegExp(r'^\s+[A-Za-z_][\w<>?, ]*\s*=|^\s+[A-Za-z_]\w*\s+[A-Za-z_]\w*\s*=')
            .hasMatch(after);
        src = decl
            ? src.replaceRange(t, t + 5, 'final')
            : src.replaceRange(t, t + 6 > src.length ? t + 5 : t + 6, '');
        fixed++;
      }
      File(file).writeAsStringSync(src);
    });
    stdout.writeln('ronde $round: $fixed const weggehaald');
  }
}
