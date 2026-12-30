import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Haalt locatie (GPS) en andere EXIF-/XMP-gegevens uit foto's.
///
/// JPEG: de metadatasegmenten (APP1 = EXIF/XMP, APP13 = IPTC, commentaar)
/// worden weggelaten zonder de foto opnieuw te comprimeren. Alleen als de
/// foto via EXIF gedraaid is, wordt hij opnieuw opgeslagen met de draaiing
/// erin verwerkt (anders zou hij na het strippen scheef staan).
/// PNG: tekst-, tijd- en EXIF-chunks worden weggelaten.
class MetadataStrip {
  MetadataStrip._();

  static bool supports(String name) {
    final n = name.toLowerCase();
    return n.endsWith('.jpg') ||
        n.endsWith('.jpeg') ||
        n.endsWith('.png');
  }

  static bool _isJpeg(Uint8List b) =>
      b.length > 3 && b[0] == 0xFF && b[1] == 0xD8;

  static bool _isPng(Uint8List b) =>
      b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;

  /// EXIF-oriëntatie (1 = normaal), of 1 als die er niet is.
  static int jpegOrientation(Uint8List b) {
    if (!_isJpeg(b)) return 1;
    var i = 2;
    while (i + 4 <= b.length && b[i] == 0xFF) {
      final marker = b[i + 1];
      if (marker == 0xDA || marker == 0xD9) break;
      final len = (b[i + 2] << 8) | b[i + 3];
      if (marker == 0xE1 &&
          i + 10 <= b.length &&
          String.fromCharCodes(b.sublist(i + 4, i + 8)) == 'Exif') {
        final o = _orientationFromTiff(b, i + 10, i + 2 + len);
        if (o != null) return o;
      }
      i += 2 + len;
    }
    return 1;
  }

  static int? _orientationFromTiff(Uint8List b, int start, int end) {
    if (start + 8 > end || end > b.length) return null;
    final le = b[start] == 0x49; // "II"
    int u16(int o) => le ? b[o] | (b[o + 1] << 8) : (b[o] << 8) | b[o + 1];
    int u32(int o) => le
        ? b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)
        : (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
    final ifd = start + u32(start + 4);
    if (ifd + 2 > end) return null;
    final count = u16(ifd);
    for (var n = 0; n < count; n++) {
      final e = ifd + 2 + n * 12;
      if (e + 12 > end) return null;
      if (u16(e) == 0x0112) return u16(e + 8);
    }
    return null;
  }

  // --- Alleen de GPS-locatie ----------------------------------------------------

  /// Plek van het EXIF-blok (TIFF-kop) in een JPEG, of null.
  static ({int tiff, int end})? _exif(Uint8List b) {
    if (!_isJpeg(b)) return null;
    var i = 2;
    while (i + 4 <= b.length && b[i] == 0xFF) {
      final marker = b[i + 1];
      if (marker == 0xDA || marker == 0xD9) break;
      final len = (b[i + 2] << 8) | b[i + 3];
      if (marker == 0xE1 &&
          i + 10 <= b.length &&
          String.fromCharCodes(b.sublist(i + 4, i + 8)) == 'Exif') {
        return (tiff: i + 10, end: (i + 2 + len).clamp(0, b.length));
      }
      i += 2 + len;
    }
    return null;
  }

  static const _typeSize = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8};

  /// Plek van de GPS-gegevens (GPS-IFD) in een JPEG, of null.
  static ({int tiff, int end, bool le, int gps})? _gpsIfd(Uint8List b) {
    final ex = _exif(b);
    if (ex == null) return null;
    final t = ex.tiff, end = ex.end;
    if (t + 8 > end) return null;
    final le = b[t] == 0x49;
    int u16(int o) => le ? b[o] | (b[o + 1] << 8) : (b[o] << 8) | b[o + 1];
    int u32(int o) => le
        ? b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)
        : (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
    final ifd0 = t + u32(t + 4);
    if (ifd0 + 2 > end) return null;
    final n = u16(ifd0);
    for (var k = 0; k < n; k++) {
      final e = ifd0 + 2 + k * 12;
      if (e + 12 > end) return null;
      if (u16(e) == 0x8825) {
        final gps = t + u32(e + 8);
        if (gps + 2 > end) return null;
        return (tiff: t, end: end, le: le, gps: gps);
      }
    }
    return null;
  }

  /// GPS-positie in een JPEG (graden), of null als er geen locatie in staat.
  static ({double lat, double lng})? readGps(Uint8List b) {
    final g = _gpsIfd(b);
    if (g == null) return null;
    final le = g.le, t = g.tiff, end = g.end;
    int u16(int o) => le ? b[o] | (b[o + 1] << 8) : (b[o] << 8) | b[o + 1];
    int u32(int o) => le
        ? b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)
        : (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
    final n = u16(g.gps);
    String? latRef, lngRef;
    double? lat, lng;
    double rationals(int off) {
      double r(int o) {
        final d = u32(o + 4);
        return d == 0 ? 0 : u32(o) / d;
      }
      return r(off) + r(off + 8) / 60 + r(off + 16) / 3600;
    }

    for (var k = 0; k < n; k++) {
      final e = g.gps + 2 + k * 12;
      if (e + 12 > end) break;
      final tag = u16(e);
      if (tag == 1 || tag == 3) {
        final ref = String.fromCharCode(b[e + 8]);
        if (tag == 1) {
          latRef = ref;
        } else {
          lngRef = ref;
        }
      } else if ((tag == 2 || tag == 4) && u16(e + 2) == 5) {
        final off = t + u32(e + 8);
        if (off + 24 > end) continue;
        if (tag == 2) {
          lat = rationals(off);
        } else {
          lng = rationals(off);
        }
      }
    }
    if (lat == null || lng == null || (lat == 0 && lng == 0)) return null;
    return (
      lat: latRef == 'S' ? -lat : lat,
      lng: lngRef == 'W' ? -lng : lng,
    );
  }

  /// JPEG zonder GPS-locatie; al het andere (datum, camera, draaiing) blijft
  /// staan en de foto wordt niet opnieuw opgeslagen. De GPS-gegevens worden
  /// met nullen overschreven en de GPS-lijst leeg gemaakt. Ook een
  /// XMP-blok met locatie wordt weggelaten. Null als er niets te doen was.
  static Uint8List? removeGps(Uint8List input) {
    var b = Uint8List.fromList(input);
    var changed = false;
    final g = _gpsIfd(b);
    if (g != null) {
      final le = g.le, t = g.tiff, end = g.end;
      int u16(int o) => le ? b[o] | (b[o + 1] << 8) : (b[o] << 8) | b[o + 1];
      int u32(int o) => le
          ? b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)
          : (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
      final n = u16(g.gps);
      if (n > 0) {
        for (var k = 0; k < n; k++) {
          final e = g.gps + 2 + k * 12;
          if (e + 12 > end) break;
          final size = (_typeSize[u16(e + 2)] ?? 1) * u32(e + 4);
          if (size > 4) {
            final off = t + u32(e + 8);
            if (off >= 0 && off + size <= end) b.fillRange(off, off + size, 0);
          }
        }
        final last = (g.gps + 2 + n * 12 + 4).clamp(0, end);
        b.fillRange(g.gps, last, 0); // aantal = 0: lege GPS-lijst
        changed = true;
      }
    }
    // XMP met locatie (bijv. exif:GPSLatitude) weglaten.
    final out = BytesBuilder(copy: false)..add([0xFF, 0xD8]);
    var i = 2;
    while (i + 4 <= b.length && b[i] == 0xFF) {
      final marker = b[i + 1];
      if (marker == 0xDA) break;
      final len = (b[i + 2] << 8) | b[i + 3];
      final next = i + 2 + len;
      if (next > b.length) break;
      final seg = Uint8List.sublistView(b, i, next);
      final isXmpGps = marker == 0xE1 &&
          String.fromCharCodes(seg.sublist(4, seg.length.clamp(4, 40)))
              .startsWith('http://ns.adobe.com/xap') &&
          String.fromCharCodes(seg).contains('GPSLatitude');
      if (isXmpGps) {
        changed = true;
      } else {
        out.add(seg);
      }
      i = next;
    }
    out.add(Uint8List.sublistView(b, i));
    if (!changed) return null;
    b = out.takeBytes();
    return b;
  }

  /// JPEG zonder metadatasegmenten (ICC-kleurprofiel blijft).
  static Uint8List stripJpeg(Uint8List b) {
    if (!_isJpeg(b)) return b;
    final out = BytesBuilder(copy: false)..add([0xFF, 0xD8]);
    var i = 2;
    while (i + 4 <= b.length && b[i] == 0xFF) {
      final marker = b[i + 1];
      if (marker == 0xDA) break; // begin beelddata: rest ongewijzigd
      final len = (b[i + 2] << 8) | b[i + 3];
      final next = i + 2 + len;
      if (next > b.length) break;
      final drop = marker == 0xE1 || // EXIF / XMP
          marker == 0xED || // IPTC / Photoshop
          marker == 0xFE; // commentaar
      if (!drop) out.add(Uint8List.sublistView(b, i, next));
      i = next;
    }
    out.add(Uint8List.sublistView(b, i));
    return out.takeBytes();
  }

  static const _pngDrop = {'eXIf', 'tEXt', 'zTXt', 'iTXt', 'tIME'};

  static Uint8List stripPng(Uint8List b) {
    if (!_isPng(b)) return b;
    final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(b, 0, 8));
    var i = 8;
    while (i + 12 <= b.length) {
      final len =
          (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
      final type = String.fromCharCodes(b.sublist(i + 4, i + 8));
      final next = i + 12 + len;
      if (next > b.length) break;
      if (!_pngDrop.contains(type)) {
        out.add(Uint8List.sublistView(b, i, next));
      }
      i = next;
      if (type == 'IEND') break;
    }
    return out.takeBytes();
  }

  /// Bytes zonder metadata (JPEG met draaiing wordt opnieuw opgeslagen).
  static Future<Uint8List> strip(Uint8List bytes) async {
    if (_isPng(bytes)) return stripPng(bytes);
    if (!_isJpeg(bytes)) return bytes;
    if (jpegOrientation(bytes) == 1) return stripJpeg(bytes);
    return Isolate.run(() {
      final image = img.decodeJpg(bytes);
      if (image == null) return stripJpeg(bytes);
      final upright = img.bakeOrientation(image)..exif.clear();
      return stripJpeg(img.encodeJpg(upright, quality: 92));
    });
  }

  /// Schrijft een kopie van [src] zonder metadata naar [dst].
  static Future<void> stripFile(File src, File dst) async {
    final bytes = await src.readAsBytes();
    await dst.writeAsBytes(await strip(bytes), flush: true);
  }
}
