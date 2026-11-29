import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Satu zona sampel di dalam file .Set ORG24 (PCM 16-bit mono LE).
class Zone {
  final int off, len, rate, root; // off = posisi header zona di file
  Zone(this.off, this.len, this.rate, this.root);
  Map<String, dynamic> toJson() => {'o': off, 'l': len, 'r': rate, 'k': root};
  factory Zone.fromJson(Map j) => Zone(j['o'], j['l'], j['r'], j['k']);
}

class Voice {
  final String name;
  final List<Zone> zones;
  Voice(this.name, this.zones);
  Map<String, dynamic> toJson() => {'n': name, 'z': zones.map((z) => z.toJson()).toList()};
  factory Voice.fromJson(Map j) =>
      Voice(j['n'], (j['z'] as List).map((e) => Zone.fromJson(e)).toList());
}

const _hdr = 64; // PCM mulai 64 byte setelah awal header zona
const _rates = {44100, 48000, 32000};

/// Dijalankan lewat compute(): memindai seluruh file, mengelompokkan zona
/// menjadi voice, dan menaksir nada dasar tiap zona (autokorelasi).
List<Map<String, dynamic>> parseSet(String path) {
  final f = File(path).openSync();
  final n = f.lengthSync();
  const chunk = 16 << 20;
  final zs = <List<int>>[];
  for (var o = 0; o < n; o += chunk) {
    f.setPositionSync(o);
    final b = f.readSync(min(chunk + 96, n - o));
    final lim = min(chunk, b.length - 70);
    for (var i = 0; i < lim; i++) {
      if (b[i + 2] != 0x10 || b[i + 3] != 1 || b[i + 4] != b[i] || b[i + 5] != b[i + 1]) continue;
      final rate = b[i] | (b[i + 1] << 8);
      if (!_rates.contains(rate) || b[i + 20] != 100) continue;
      final len = b[i + 12] | (b[i + 13] << 8) | (b[i + 14] << 16);
      final h = o + i;
      if (len < 2000 || len > 3000000 || h + _hdr + len * 2 > n) continue;
      zs.add([h, len, rate]);
    }
  }
  final groups = <List<List<int>>>[];
  for (final z in zs) {
    if (groups.isNotEmpty) {
      final p = groups.last.last;
      final gap = z[0] - (p[0] + _hdr + p[1] * 2);
      if (gap <= 400 && gap >= -8) { groups.last.add(z); continue; }
    }
    groups.add([z]);
  }
  final out = <Map<String, dynamic>>[];
  var vi = 0;
  for (final g in groups) {
    vi++;
    final zones = g.map((z) => Zone(z[0], z[1], z[2], _root(f, z))).toList()
      ..sort((a, b) => a.root.compareTo(b.root));
    out.add(Voice(_name(f, g.first[0]) ?? 'Voice $vi', zones).toJson());
  }
  f.closeSync();
  return out;
}

String? _name(RandomAccessFile f, int h) {
  final s = max(0, h - 300);
  f.setPositionSync(s);
  final b = f.readSync(h - s);
  for (var p = b.length - 5; p >= 0; p--) {
    final l = b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24);
    if (l >= 4 && l <= 40 && p + 4 + l <= b.length) {
      final s2 = b.sublist(p + 4, p + 4 + l);
      if (s2.every((c) => c >= 32 && c < 127) && s2.where((c) => (c | 32) >= 97 && (c | 32) <= 122).length >= 3) {
        return String.fromCharCodes(s2).trim();
      }
    }
  }
  return null;
}

int _root(RandomAccessFile f, List<int> z) {
  const w = 3800;
  f.setPositionSync(z[0] + _hdr + (z[1] ~/ 4) * 2);
  final raw = f.readSync(w * 2);
  if (raw.length < w * 2) return 60;
  final bd = ByteData.sublistView(raw);
  final s = List<double>.generate(w, (i) => bd.getInt16(i * 2, Endian.little).toDouble());
  final m = s.reduce((a, b) => a + b) / w;
  for (var i = 0; i < w; i++) { s[i] -= m; }
  final lo = max(20, z[2] ~/ 2000), hi = min(760, z[2] ~/ 60);
  final ac = List<double>.filled(hi + 1, 0);
  var best = 0.0;
  for (var l = lo; l <= hi; l++) {
    var sum = 0.0;
    for (var i = 0; i < 3000; i++) { sum += s[i] * s[i + l]; }
    ac[l] = sum;
    if (sum > best) best = sum;
  }
  if (best <= 0) return 60;
  var lag = lo;
  for (var l = lo; l <= hi; l++) { if (ac[l] >= best * 0.9) { lag = l; break; } }
  final midi = 69 + 12 * (log(z[2] / lag / 440) / ln2);
  return midi.round().clamp(24, 108);
}

/// Bungkus PCM zona menjadi WAV agar bisa dimuat ke SoLoud.
Uint8List wavFor(String path, Zone z) {
  final f = File(path).openSync();
  f.setPositionSync(z.off + _hdr);
  final pcm = f.readSync(z.len * 2);
  f.closeSync();
  final h = ByteData(44);
  void s(int o, String t) { for (var i = 0; i < 4; i++) { h.setUint8(o + i, t.codeUnitAt(i)); } }
  s(0, 'RIFF'); h.setUint32(4, 36 + pcm.length, Endian.little); s(8, 'WAVE'); s(12, 'fmt ');
  h.setUint32(16, 16, Endian.little); h.setUint16(20, 1, Endian.little); h.setUint16(22, 1, Endian.little);
  h.setUint32(24, z.rate, Endian.little); h.setUint32(28, z.rate * 2, Endian.little);
  h.setUint16(32, 2, Endian.little); h.setUint16(34, 16, Endian.little); s(36, 'data');
  h.setUint32(40, pcm.length, Endian.little);
  return (BytesBuilder()..add(h.buffer.asUint8List())..add(pcm)).toBytes();
}
