import 'dart:typed_data';

import 'package:bestandskluis/services/metadata_strip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  gpsTests();
  Uint8List jpegWithExif({int orientation = 1}) {
    final image = img.Image(width: 40, height: 20);
    img.fill(image, color: img.ColorRgb8(200, 30, 30));
    image.exif.imageIfd['Make'] = img.IfdValueAscii('Telefoonmerk');
    image.exif.imageIfd.orientation = orientation;
    image.exif.gpsIfd['GPSLatitudeRef'] = img.IfdValueAscii('N');
    return img.encodeJpg(image);
  }

  test('EXIF (met GPS) verdwijnt uit een JPEG zonder herschrijven', () async {
    final bytes = jpegWithExif();
    expect(img.decodeJpgExif(bytes)?.isEmpty ?? true, isFalse);
    final out = await MetadataStrip.strip(bytes);
    expect(img.decodeJpgExif(out)?.isEmpty ?? true, isTrue);
    // Zelfde beeld, kleiner bestand.
    expect(out.length, lessThan(bytes.length));
    final a = img.decodeJpg(bytes)!;
    final b = img.decodeJpg(out)!;
    expect([b.width, b.height], [a.width, a.height]);
  });

  test('gedraaide foto wordt rechtop gezet', () async {
    final bytes = jpegWithExif(orientation: 6); // 90° gedraaid
    expect(MetadataStrip.jpegOrientation(bytes), 6);
    final out = await MetadataStrip.strip(bytes);
    expect(img.decodeJpgExif(out)?.isEmpty ?? true, isTrue);
    final b = img.decodeJpg(out)!;
    expect([b.width, b.height], [20, 40]);
  });

  test('PNG-tekst wordt verwijderd, beeld blijft', () async {
    final image = img.Image(width: 8, height: 8)
      ..textData = {'Comment': 'geheime locatie'};
    final bytes = img.encodePng(image);
    expect(String.fromCharCodes(bytes).contains('geheime locatie'), isTrue);
    final out = await MetadataStrip.strip(bytes);
    expect(String.fromCharCodes(out).contains('geheime locatie'), isFalse);
    expect(img.decodePng(out)!.width, 8);
  });
}

Uint8List _jpegWithGps() {
  final image = img.Image(width: 40, height: 20);
  img.fill(image, color: img.ColorRgb8(10, 200, 30));
  image.exif.imageIfd['Make'] = img.IfdValueAscii('Telefoonmerk');
  image.exif.imageIfd.orientation = 6;
  final g = image.exif.gpsIfd;
  g['GPSLatitudeRef'] = img.IfdValueAscii('N');
  g[0x0002] = img.IfdValueRational.list(
      [img.Rational(52, 1), img.Rational(22, 1), img.Rational(1800, 100)]);
  g['GPSLongitudeRef'] = img.IfdValueAscii('E');
  g[0x0004] = img.IfdValueRational.list(
      [img.Rational(4, 1), img.Rational(53, 1), img.Rational(3000, 100)]);
  return img.encodeJpg(image);
}

void gpsTests() {
  test('alleen de GPS-locatie verwijderen, de rest blijft', () {
    final bytes = _jpegWithGps();
    final pos = MetadataStrip.readGps(bytes)!;
    expect(pos.lat, closeTo(52.3717, 0.001));
    expect(pos.lng, closeTo(4.8917, 0.001));

    final clean = MetadataStrip.removeGps(bytes)!;
    expect(MetadataStrip.readGps(clean), isNull);
    // Zelfde grootte (niets opnieuw opgeslagen), draaiing en merk bewaard.
    expect(clean.length, bytes.length);
    expect(MetadataStrip.jpegOrientation(clean), 6);
    final exif = img.decodeJpgExif(clean)!;
    expect(exif.imageIfd['Make'].toString(), contains('Telefoonmerk'));
    // Beeld ongewijzigd.
    expect(clean.sublist(clean.length - 200), bytes.sublist(bytes.length - 200));
    // Nog een keer: niets te doen.
    expect(MetadataStrip.removeGps(clean), isNull);
  });
}
