import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';

import '../crypto/vault_crypto.dart';
import '../l10n/tr.dart';

/// Veilig delen zonder server: één zelfstandig HTML-bestand met het bestand
/// erin, versleuteld met AES-256-GCM en een sleutel uit een wachtwoord
/// (PBKDF2-SHA256). De ontvanger opent het HTML-bestand in een browser,
/// typt het wachtwoord en de browser ontsleutelt het lokaal (Web Crypto).
/// Wie het bestand onderschept, heeft zonder wachtwoord niets.
class SecureShare {
  SecureShare._();

  static const iterations = 310000;

  /// Grootste totale omvang (een browser moet het in het geheugen laden).
  static const maxBytes = 50 * 1024 * 1024;

  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  /// Willekeurig wachtwoord van 16 tekens (± 80 bits), in groepjes van 4.
  static String newPassword() {
    final r = VaultCrypto.randomBytes(16);
    final s = r.map((b) => _alphabet[b % _alphabet.length]).join();
    return [for (var i = 0; i < 16; i += 4) s.substring(i, i + 4)].join('-');
  }

  /// Meerdere bestanden samen als één zip.
  static List<int> zip(Map<String, List<int>> files) {
    final a = Archive();
    files.forEach((name, bytes) => a.addFile(ArchiveFile.bytes(name, bytes)));
    return ZipEncoder().encode(a);
  }

  static Future<({List<int> salt, List<int> iv, List<int> data})> _encrypt(
      List<int> plain, String password, int iterations) async {
    final salt = VaultCrypto.randomBytes(16);
    final iv = VaultCrypto.randomBytes(12);
    final key = await VaultCrypto.deriveKey(password, salt, iterations);
    final box = await AesGcm.with256bits()
        .encrypt(plain, secretKey: key, nonce: iv);
    // Web Crypto verwacht versleutelde tekst gevolgd door de tag.
    return (salt: salt, iv: iv, data: [...box.cipherText, ...box.mac.bytes]);
  }

  /// Het HTML-bestand voor [data] met bestandsnaam [fileName].
  static Future<String> buildHtml({
    required List<int> data,
    required String fileName,
    required String password,
    int iterations = iterations,
    String language = 'en',
  }) async {
    if (data.length > maxBytes) {
      throw StateError(tr('Te groot voor deze manier van delen (max. 50 MB)'));
    }
    final e = await _encrypt(data, password, iterations);
    final meta = jsonEncode({
      'v': 1,
      'name': fileName,
      'it': iterations,
      'salt': base64.encode(e.salt),
      'iv': base64.encode(e.iv),
      'lang': language,
    });
    return _page
        .replaceFirst('%%META%%', meta.replaceAll('</', r'<\/'))
        .replaceFirst('%%DATA%%', base64.encode(e.data));
  }

  /// Ontsleutelt een HTML-bestand (voor tests en om in de app te openen).
  static Future<({String name, List<int> data})> open(
      String html, String password) async {
    final metaRaw = RegExp(r'<script id="meta" type="application/json">(.*?)</script>',
            dotAll: true)
        .firstMatch(html)
        ?.group(1);
    final dataRaw = RegExp(r'<script id="data" type="application/octet-stream">(.*?)</script>',
            dotAll: true)
        .firstMatch(html)
        ?.group(1);
    if (metaRaw == null || dataRaw == null) {
      throw FormatException(tr('Geen Bestandskluis-bestand'));
    }
    final meta = jsonDecode(metaRaw) as Map<String, dynamic>;
    final key = await VaultCrypto.deriveKey(
        password, base64.decode(meta['salt'] as String), meta['it'] as int);
    final all = base64.decode(dataRaw.trim());
    final clear = await AesGcm.with256bits().decrypt(
        SecretBox(all.sublist(0, all.length - 16),
            nonce: base64.decode(meta['iv'] as String),
            mac: Mac(all.sublist(all.length - 16))),
        secretKey: key);
    return (name: meta['name'] as String, data: clear);
  }

  static const _page = r'''<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Bestandskluis</title>
<style>
:root{color-scheme:light dark;--a:#2E6B5E}
body{font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif;margin:0;padding:24px 16px;display:flex;justify-content:center}
main{max-width:420px;width:100%}
h1{font-size:1.3rem;margin:0 0 4px}
p{opacity:.8;line-height:1.4}
input,button{font:inherit;width:100%;box-sizing:border-box;padding:12px;border-radius:12px}
input{border:1px solid #8888;margin:8px 0;letter-spacing:.08em}
button{border:0;background:var(--a);color:#fff;font-weight:600;cursor:pointer}
#out{margin-top:16px}#out img,#out video{max-width:100%;border-radius:8px}
.err{color:#c62828}
a.dl{display:block;text-align:center;margin-top:12px;padding:12px;border-radius:12px;background:var(--a);color:#fff;text-decoration:none;font-weight:600}
</style></head><body><main>
<h1 id="t">Encrypted file</h1>
<p id="i">Enter the password you received separately to open this file. Decryption happens on this device; nothing is sent anywhere.</p>
<p><b id="n"></b></p>
<input id="pw" type="password" autocomplete="off" autocapitalize="characters" placeholder="XXXX-XXXX-XXXX-XXXX">
<button id="go">Open</button>
<div id="out"></div>
</main>
<script id="meta" type="application/json">%%META%%</script>
<script id="data" type="application/octet-stream">%%DATA%%</script>
<script>
const M=JSON.parse(document.getElementById('meta').textContent);
const NL=(M.lang==='nl')||(navigator.language||'').toLowerCase().startsWith('nl');
const T=NL?{t:'Versleuteld bestand',i:'Vul het wachtwoord in dat je apart hebt gekregen om dit bestand te openen. Het ontsleutelen gebeurt op dit apparaat; er wordt niets verstuurd.',go:'Openen',bad:'Onjuist wachtwoord',busy:'Bezig…',dl:'Opslaan',nosup:'Deze browser kan dit niet ontsleutelen.'}
:{t:'Encrypted file',i:'Enter the password you received separately to open this file. Decryption happens on this device; nothing is sent anywhere.',go:'Open',bad:'Wrong password',busy:'Working…',dl:'Save',nosup:'This browser cannot decrypt this file.'};
const $=id=>document.getElementById(id);
$('t').textContent=T.t;$('i').textContent=T.i;$('go').textContent=T.go;$('n').textContent=M.name;
const b64=s=>Uint8Array.from(atob(s),c=>c.charCodeAt(0));
const types={jpg:'image/jpeg',jpeg:'image/jpeg',png:'image/png',gif:'image/gif',webp:'image/webp',mp4:'video/mp4',webm:'video/webm',pdf:'application/pdf',txt:'text/plain',zip:'application/zip'};
async function open(){
  const out=$('out');out.textContent=T.busy;
  try{
    if(!crypto.subtle) throw new Error(T.nosup);
    const pw=$('pw').value.trim().toUpperCase();
    const base=await crypto.subtle.importKey('raw',new TextEncoder().encode(pw),'PBKDF2',false,['deriveKey']);
    const key=await crypto.subtle.deriveKey({name:'PBKDF2',salt:b64(M.salt),iterations:M.it,hash:'SHA-256'},base,{name:'AES-GCM',length:256},false,['decrypt']);
    let plain;
    try{plain=await crypto.subtle.decrypt({name:'AES-GCM',iv:b64(M.iv)},key,b64($('data').textContent.trim()));}
    catch(e){out.innerHTML='<p class="err">'+T.bad+'</p>';return;}
    const ext=(M.name.split('.').pop()||'').toLowerCase();
    const url=URL.createObjectURL(new Blob([plain],{type:types[ext]||'application/octet-stream'}));
    out.textContent='';
    if(/^(jpg|jpeg|png|gif|webp)$/.test(ext)){const im=document.createElement('img');im.src=url;out.append(im);}
    else if(/^(mp4|webm)$/.test(ext)){const v=document.createElement('video');v.src=url;v.controls=true;out.append(v);}
    const a=document.createElement('a');a.href=url;a.download=M.name;a.className='dl';a.textContent=T.dl+' '+M.name;out.append(a);
  }catch(e){out.innerHTML='<p class="err">'+(e.message||e)+'</p>';}
}
$('go').onclick=open;$('pw').onkeydown=e=>{if(e.key==='Enter')open();};
</script></body></html>''';
}
