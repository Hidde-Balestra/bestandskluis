// Zet zichtbare Nederlandse teksten in lib/ om naar tr('…', [args]).
//
//   dart run tool/i18n_codemod.dart --dry   (alleen tonen)
//   dart run tool/i18n_codemod.dart         (bestanden aanpassen)
//
// De verzamelde sleutels komen in tool/i18n_keys.txt.
import 'dart:io';

class Lit {
  Lit(this.start, this.end, this.body, {this.raw = false, this.triple = false});
  final int start, end; // in de bron, inclusief aanhalingstekens
  final String body; // tekst tussen de aanhalingstekens (bron)
  final bool raw, triple;
}

/// Alle string-literals in [src] (met commentaar overgeslagen).
List<Lit> scan(String src) {
  final out = <Lit>[];
  var i = 0;
  int skipInterp(int j) {
    // j staat na '${'; zoek de bijbehorende '}' (met geneste strings).
    var depth = 1;
    while (j < src.length && depth > 0) {
      final c = src[j];
      if (c == '{') depth++;
      if (c == '}') depth--;
      if (c == '\'' || c == '"') {
        final l = readString(j);
        j = l.end;
        continue;
      }
      j++;
    }
    return j;
  }

  Lit readStringImpl(int s) {
    var j = s;
    var raw = false;
    if (src[j] == 'r') {
      raw = true;
      j++;
    }
    final q = src[j];
    final triple = src.startsWith(q * 3, j);
    final open = triple ? 3 : 1;
    j += open;
    final bodyStart = j;
    while (j < src.length) {
      if (!raw && src[j] == '\\') {
        j += 2;
        continue;
      }
      if (!raw && src[j] == '\$' && j + 1 < src.length && src[j + 1] == '{') {
        j = skipInterp(j + 2);
        continue;
      }
      if (triple ? src.startsWith(q * 3, j) : src[j] == q) {
        final body = src.substring(bodyStart, j);
        j += open;
        return Lit(s, j, body, raw: raw, triple: triple);
      }
      if (!triple && src[j] == '\n') break; // ongeldig; stop
      j++;
    }
    return Lit(s, j, src.substring(bodyStart, j), raw: raw, triple: triple);
  }

  readString = readStringImpl;

  while (i < src.length) {
    final c = src[i];
    if (src.startsWith('//', i)) {
      final e = src.indexOf('\n', i);
      i = e < 0 ? src.length : e;
      continue;
    }
    if (src.startsWith('/*', i)) {
      final e = src.indexOf('*/', i + 2);
      i = e < 0 ? src.length : e + 2;
      continue;
    }
    final isRaw = c == 'r' &&
        i + 1 < src.length &&
        (src[i + 1] == '\'' || src[i + 1] == '"') &&
        (i == 0 || !RegExp(r'[A-Za-z0-9_]').hasMatch(src[i - 1]));
    if (c == '\'' || c == '"' || isRaw) {
      final l = readString(i);
      out.add(l);
      i = l.end;
      continue;
    }
    i++;
  }
  return out;
}

late Lit Function(int) readString;

/// Groepen aangrenzende literals ('a' 'b').
List<List<Lit>> groups(String src, List<Lit> lits) {
  final out = <List<Lit>>[];
  for (final l in lits) {
    if (out.isNotEmpty) {
      final prev = out.last.last;
      final between = src.substring(prev.end, l.start);
      if (RegExp(r'^\s*$').hasMatch(between)) {
        out.last.add(l);
        continue;
      }
    }
    out.add([l]);
  }
  return out;
}

/// Splitst een stringbron in tekst en interpolaties.
({String key, List<String> args}) template(String body) {
  final sb = StringBuffer();
  final args = <String>[];
  var j = 0;
  while (j < body.length) {
    final c = body[j];
    if (c == '\\') {
      sb.write(body.substring(j, (j + 2).clamp(0, body.length)));
      j += 2;
      continue;
    }
    if (c == '\$') {
      if (j + 1 < body.length && body[j + 1] == '{') {
        var depth = 1;
        var k = j + 2;
        while (k < body.length && depth > 0) {
          if (body[k] == '{') depth++;
          if (body[k] == '}') depth--;
          k++;
        }
        args.add(body.substring(j + 2, k - 1));
        sb.write('{${args.length - 1}}');
        j = k;
        continue;
      }
      final m = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*').firstMatch(body.substring(j + 1));
      if (m != null) {
        args.add(m.group(0)!);
        sb.write('{${args.length - 1}}');
        j += 1 + m.group(0)!.length;
        continue;
      }
    }
    sb.write(c);
    j++;
  }
  return (key: sb.toString(), args: args);
}


const _exclude = {
  'Bad state: ', 'Invalid argument(s): ', 'Exif', 'Download', 'Documents',
  'Pictures', 'Movies', 'Origin', 'Sec-Fetch-Site', 'X-IG-App-ID',
  'MLST type*;size*;modify*;', 'UNIX Type: L8', 'Instagram', 'Bestandskluis',
};

bool translatable(String text, String before, String file) {
  final t = text.trim();
  if (_exclude.contains(text) || _exclude.contains(t)) return false;
  if (file.endsWith('ftp_format.dart')) return false;
  if (t.contains('Mozilla/')) return false;
  if (t.isEmpty) return false;
  if (!RegExp(r'[A-Za-zÀ-ÿ]{2}').hasMatch(t)) return false;
  // Code-achtig: sleutels, paden, mime-types, kanalen, regex.
  if (!t.contains(' ') &&
      (t.contains('.') || t.contains('/') || t.contains('_') || t.contains(':') ||
          t.contains('=') || t.contains('\\'))) {
    return false;
  }
  if (RegExp(r'^[a-z0-9\-]+$').hasMatch(t)) return false; // kleine sleutels
  if (RegExp(r'^[A-Z0-9 _\-]+$').hasMatch(t)) return false; // FTP-opdrachten
  if (t.contains('Mozilla/') || t.contains('http://') || t.contains('https://')) {
    if (!t.contains(' ')) return false;
    if (t.startsWith('http')) return false;
  }
  final b = before.trimRight();
  for (final ctx in [
    'RegExp(', 'import', 'export', 'part', "Uri.parse(", 'getString(', 'setString(',
    'getBool(', 'setBool(', 'getInt(', 'setInt(', 'invokeMethod(', "_call(",
    'MethodChannel(', 'ContentType(', 'headers.set(', '..set(', 'case', 'DateFormat(',
    'addJavaScriptChannel(', 'Expando<', '@pragma(', 'replaceAll(', 'startsWith(',
    'endsWith(', 'contains(', 'split(', 'join(', 'debugLabel', 'storageNamespace:',
    'heroTag:', 'tooltip: null',
  ]) {
    if (b.endsWith(ctx)) return false;
  }
  // Losse woorden alleen als ze met een hoofdletter beginnen.
  if (!t.contains(' ')) {
    return RegExp(r"^[A-ZÀ-Ý][A-Za-zÀ-ÿ'’()\-]+[.…!?:]?$").hasMatch(t);
  }
  return true;
}

void main(List<String> argv) {
  final dry = argv.contains('--dry');
  final keys = <String>{};
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart') && !f.path.contains('l10n'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  var total = 0;
  for (final f in files) {
    final src = f.readAsStringSync();
    final lits = scan(src);
    final edits = <(int, int, String)>[];
    for (final g in groups(src, lits)) {
      if (g.any((l) => l.raw || l.triple)) continue;
      final quote = src[g.first.start];
      if (g.any((l) => src[l.start] != quote)) continue;
      final body = g.map((l) => l.body).join();
      final tpl = template(body);
      final plain = tpl.key.replaceAll(RegExp(r'\{\d+\}'), '');
      final lineStart = src.lastIndexOf('\n', g.first.start) + 1;
      final before = src.substring(lineStart, g.first.start);
      if (before.trimLeft().startsWith('import ') || before.contains("tr(")) continue;
      final ctxBefore = src.substring((g.first.start - 40).clamp(0, src.length), g.first.start);
      if (!translatable(plain, ctxBefore, f.path)) continue;
      total++;
      final keyLit = '$quote${tpl.key}$quote';
      keys.add(keyLit);
      final repl = tpl.args.isEmpty
          ? 'tr($keyLit)'
          : 'tr($keyLit, [${tpl.args.join(', ')}])';
      if (dry) {
        final line = '\n'.allMatches(src.substring(0, g.first.start)).length + 1;
        stdout.writeln('${f.path}:$line  $keyLit');
      }
      edits.add((g.first.start, g.last.end, repl));
    }
    if (!dry && edits.isNotEmpty) {
      var out = src;
      for (final (s, e, r) in edits.reversed) {
        out = out.replaceRange(s, e, r);
      }
      // Import van tr toevoegen.
      final rel = File('lib/l10n/tr.dart').absolute.path;
      final depth = f.parent.absolute.path
          .substring(Directory('lib').absolute.path.length)
          .split(Platform.pathSeparator)
          .where((s) => s.isNotEmpty)
          .length;
      final imp = "import '${'../' * depth}l10n/tr.dart';";
      if (!out.contains(imp) && rel.isNotEmpty) {
        final lastImport = RegExp(r"^import .*;$", multiLine: true).allMatches(out).lastOrNull;
        final at = lastImport?.end ?? 0;
        out = '${out.substring(0, at)}\n$imp${out.substring(at)}';
      }
      f.writeAsStringSync(out);
    }
  }
  File('tool/i18n_keys.txt').writeAsStringSync('${keys.join('\n')}\n');
  stderr.writeln('$total teksten, ${keys.length} unieke sleutels');
}
