import 'en.dart';

/// Taal van de app: 'en' (standaard) of 'nl'.
String appLanguage = 'en';

/// Vertaalt een Nederlandse brontekst. `{0}`, `{1}`, … worden vervangen door
/// [args]. In het Nederlands blijft de brontekst staan; in het Engels komt de
/// vertaling uit [en] (of de brontekst als die ontbreekt).
String tr(String nl, [List<Object?> args = const []]) {
  var s = appLanguage == 'nl' ? nl : (en[nl] ?? nl);
  for (var i = 0; i < args.length; i++) {
    s = s.replaceAll('{$i}', '${args[i]}');
  }
  return s;
}
