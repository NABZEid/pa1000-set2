import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:path_provider/path_provider.dart';
import 'set_parser.dart';

const kW = 1000.0, kH = 380.0;
const kScr = Rect.fromLTWH(380, 24, 240, 135);
const kOrange = Color(0xFFFF8A1F);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const MaterialApp(debugShowCheckedModeBanner: false, home: Home()));
}

/// Pemutar sampel: tiap nada memilih zona dengan nada dasar terdekat,
/// lalu dipitch-shift lewat kecepatan putar (2^(selisih/12)).
class Engine {
  final so = SoLoud.instance;
  Voice? voice;
  final src = <int, AudioSource>{};
  final hd = <int, Future<SoundHandle>>{};
  Future<void> init() => so.init();
  Future<void> select(Voice v, String path, void Function(String) st) async {
    for (final s in src.values) { await so.disposeSource(s); }
    src.clear();
    voice = v;
    for (var i = 0; i < v.zones.length; i++) {
      st('Memuat ${v.name} ${i + 1}/${v.zones.length}');
      final z = v.zones[i];
      src[z.off] = await so.loadMem('z${z.off}.wav', wavFor(path, z));
    }
    st('Siap: ${v.name}');
  }
  void on(int note) {
    final v = voice;
    if (v == null || src.isEmpty) return;
    final z = v.zones.reduce((a, b) => (a.root - note).abs() <= (b.root - note).abs() ? a : b);
    final sp = pow(2, (note - z.root) / 12).toDouble().clamp(0.1, 8.0);
    hd[note] = () async {
      final h = await so.play(src[z.off]!, paused: true);
      so.setRelativePlaySpeed(h, sp);
      so.setPause(h, false);
      return h;
    }();
  }
  void off(int note, int relMs) async {
    final f = hd.remove(note);
    if (f == null) return;
    final h = await f;
    final d = Duration(milliseconds: relMs);
    so.fadeVolume(h, 0, d);
    so.scheduleStop(h, d);
  }
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final eng = Engine();
  List<Voice> voices = [];
  int sel = -1, tab = 0, tr = 0, rel = 250;
  double vol = .8;
  bool zoomed = false;
  String status = 'Memulai…', setPath = '';
  final pressed = ValueNotifier<Set<int>>({});
  final ptr = <int, int>{};
  final whites = <int>[];
  final blacks = <MapEntry<int, double>>[];

  @override
  void initState() {
    super.initState();
    var wi = 0;
    for (var m = 36; m <= 96; m++) {
      if ([1, 3, 6, 8, 10].contains(m % 12)) { blacks.add(MapEntry(m, 60 + wi * 25 - 7.0)); } else { whites.add(m); wi++; }
    }
    _boot();
  }

  Future<void> _boot() async {
    await eng.init();
    final d = await getApplicationDocumentsDirectory();
    setPath = '${d.path}/default.Set';
    if (File(setPath).existsSync()) { await _load(); } else { setState(() => status = 'Belum ada set. Buka layar → Set → Import.'); }
  }

  Future<void> _load() async {
    final idx = File('$setPath.idx.json');
    List raw;
    if (idx.existsSync()) {
      raw = jsonDecode(await idx.readAsString());
    } else {
      setState(() => status = 'Membaca set (sekali saja)…');
      raw = await compute(parseSet, setPath);
      await idx.writeAsString(jsonEncode(raw));
    }
    voices = raw.map((e) => Voice.fromJson(e)).toList();
    setState(() => status = '${voices.length} voice dari set');
    if (voices.isNotEmpty) await _pick(0);
  }

  Future<void> _pick(int i) async {
    setState(() => sel = i);
    await eng.select(voices[i], setPath, (s) => setState(() => status = s));
  }

  Future<void> _import() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.any);
    final p = r?.files.single.path;
    if (p == null) return;
    setState(() => status = 'Menyalin set sebagai default…');
    await File(p).copy(setPath);
    final idx = File('$setPath.idx.json');
    if (idx.existsSync()) await idx.delete();
    await _load();
  }

  int? noteAt(Offset p) {
    if (p.dy < 196 || p.dy > 364) return null;
    if (p.dy < 300) { for (final b in blacks) { if (Rect.fromLTWH(b.value, 196, 15, 104).contains(p)) return b.key; } }
    final i = ((p.dx - 60) / 25).floor();
    return (i < 0 || i >= whites.length) ? null : whites[i];
  }

  void press(int n) { eng.on(n + tr); pressed.value = {...pressed.value, n}; }
  void release(int n) { eng.off(n + tr, rel); pressed.value = {...pressed.value}..remove(n); }

  @override
  Widget build(BuildContext c) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(builder: (c, bc) {
        final vw = bc.maxWidth, vh = bc.maxHeight;
        final sF = min(vw / kW, vh / kH);
        final sZ = min(vw / kScr.width, vh / kScr.height) * .97;
        return Stack(children: [
          TweenAnimationBuilder<double>(
            tween: Tween(end: zoomed ? 1 : 0),
            duration: const Duration(milliseconds: 700),
            curve: Curves.easeInOutCubic,
            builder: (c, t, _) {
              final s = sF + (sZ - sF) * t;
              final tx0 = (vw - kW * sF) / 2, ty0 = (vh - kH * sF) / 2;
              final tx1 = vw / 2 - kScr.center.dx * sZ, ty1 = vh / 2 - kScr.center.dy * sZ;
              return Stack(children: [
                Positioned(left: 0, top: 0, width: kW, height: kH,
                  child: Transform(alignment: Alignment.topLeft,
                    transform: Matrix4.identity()..translate(tx0 + (tx1 - tx0) * t, ty0 + (ty1 - ty0) * t)..scale(s),
                    child: _stage()))
              ]);
            }),
          Positioned(right: 10, top: 10, child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: kOrange, foregroundColor: Colors.black),
            onPressed: () => setState(() => zoomed = !zoomed),
            icon: Icon(zoomed ? Icons.piano : Icons.zoom_in),
            label: Text(zoomed ? 'Zoom Out · Main' : 'Zoom Layar'))),
        ]);
      }),
    );
  }

  Widget _stage() {
    Widget box(double l, double t, double w, double h, {Color? col, Gradient? g, double r = 4}) => Positioned(
        left: l, top: t, width: w, height: h,
        child: DecoratedBox(decoration: BoxDecoration(color: col, gradient: g, borderRadius: BorderRadius.circular(r))));
    const grill = LinearGradient(colors: [Color(0xFF1A1A1A), Color(0xFF3A3A3A)], stops: [.5, .5], tileMode: TileMode.repeated, end: Alignment(-.98, 0));
    return SizedBox(width: kW, height: kH, child: Stack(children: [
      box(0, 0, kW, kH, g: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF8E1A30), Color(0xFF5E0F1F)]), r: 16),
      box(14, 14, 165, 150, col: const Color(0xFF222222), r: 8), box(821, 14, 165, 150, col: const Color(0xFF222222), r: 8),
      box(196, 10, 608, 172, col: const Color(0xFF101010), r: 8),
      const Positioned(left: 212, top: 16, child: Text('KORG', style: TextStyle(color: Colors.white70, fontSize: 22, fontWeight: FontWeight.w900))),
      const Positioned(left: 214, top: 48, child: Text('Pa1000', style: TextStyle(color: kOrange, fontSize: 17, fontWeight: FontWeight.w800))),
      for (var r = 0; r < 3; r++) for (var k = 0; k < 7; k++) ...[
        box(204 + k * 24.0, 70 + r * 22.0, 19, 11, col: (r + k) % 5 == 0 ? const Color(0xFFCC4433) : const Color(0xFF2B2B2B), r: 2),
        box(626 + k * 24.0, 70 + r * 22.0, 19, 11, col: const Color(0xFF2B2B2B), r: 2)],
      for (var k = 0; k < 4; k++) ...[
        box(206 + k * 38.0, 24, 22, 22, col: const Color(0xFF555555), r: 11), box(636 + k * 38.0, 24, 22, 22, col: const Color(0xFF555555), r: 11)],
      box(14, 215, 38, 38, col: const Color(0xFF333333), r: 19),
      Positioned.fromRect(rect: kScr, child: ClipRRect(borderRadius: BorderRadius.circular(4),
        child: GestureDetector(onTap: () => setState(() => zoomed = true),
          child: AbsorbPointer(absorbing: !zoomed,
            child: FittedBox(fit: BoxFit.fill, child: SizedBox(width: 640, height: 360, child: _lcd())))))),
      Positioned(left: 0, top: 0, width: kW, height: kH, child: IgnorePointer(ignoring: zoomed, child: Listener(
        onPointerDown: (e) { final n = noteAt(e.localPosition); if (n != null) { ptr[e.pointer] = n; press(n); } },
        onPointerMove: (e) {
          final o = ptr[e.pointer]; if (o == null) return;
          final n = noteAt(e.localPosition);
          if (n != null && n != o) { release(o); ptr[e.pointer] = n; press(n); }
        },
        onPointerUp: (e) { final o = ptr.remove(e.pointer); if (o != null) release(o); },
        onPointerCancel: (e) { final o = ptr.remove(e.pointer); if (o != null) release(o); },
        child: ValueListenableBuilder<Set<int>>(valueListenable: pressed, builder: (c, p, _) => Stack(children: [
          for (var i = 0; i < whites.length; i++) Positioned(left: 60 + i * 25.0, top: 196, width: 25, height: 168,
            child: DecoratedBox(decoration: BoxDecoration(color: p.contains(whites[i]) ? kOrange : Colors.white,
              border: Border.all(color: Colors.grey), borderRadius: const BorderRadius.vertical(bottom: Radius.circular(4))))),
          for (final b in blacks) Positioned(left: b.value, top: 196, width: 15, height: 104,
            child: DecoratedBox(decoration: BoxDecoration(color: p.contains(b.key) ? kOrange : Colors.black,
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(3))))),
        ]))))),
    ]));
  }

  Widget _lcd() {
    final v = sel >= 0 && sel < voices.length ? voices[sel] : null;
    Widget tabBtn(int i, String t) => Expanded(child: InkWell(onTap: () => setState(() => tab = i),
        child: Container(padding: const EdgeInsets.all(9), alignment: Alignment.center,
          decoration: BoxDecoration(color: tab == i ? const Color(0xFF2A3A58) : const Color(0xFF1B2538),
            border: Border(bottom: BorderSide(color: tab == i ? kOrange : Colors.transparent, width: 3))),
          child: Text(t, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 15)))));
    Widget sl(String l, double val, double mn, double mx, ValueChanged<double> f) => Row(children: [
      SizedBox(width: 110, child: Text(l)), Expanded(child: Slider(value: val, min: mn, max: mx, onChanged: f)), SizedBox(width: 44, child: Text(val.round().toString()))]);
    final body = switch (tab) {
      0 => voices.isEmpty ? Center(child: Text(status)) : GridView.builder(
          padding: const EdgeInsets.all(8), itemCount: voices.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 6, crossAxisSpacing: 6, childAspectRatio: 3.4),
          itemBuilder: (c, i) => InkWell(onTap: () => _pick(i), child: Container(alignment: Alignment.center, padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: i == sel ? Colors.white : const Color(0xFF8A1626), borderRadius: BorderRadius.circular(6)),
            child: Text('${voices[i].name}\n${voices[i].zones.length} zona', textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: i == sel ? const Color(0xFF8A1626) : Colors.white, fontWeight: FontWeight.w700))))),
      1 => ListView(padding: const EdgeInsets.all(12), children: [
          const Text('Set default: PARGOY DANCE X SEKOP (.Set ORG24)', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6), Text('${voices.length} voice · ${voices.fold<int>(0, (a, b) => a + b.zones.length)} zona sampel'),
          const SizedBox(height: 10), FilledButton(onPressed: _import, child: const Text('Import / ganti file .Set'))]),
      _ => ListView(padding: const EdgeInsets.all(12), children: [
          sl('Volume', vol * 100, 0, 100, (x) { setState(() => vol = x / 100); SoLoud.instance.setGlobalVolume(vol * 2); }),
          sl('Transpose', tr.toDouble(), -12, 12, (x) => setState(() => tr = x.round())),
          sl('Release (ms)', rel.toDouble(), 20, 2000, (x) => setState(() => rel = x.round()))]),
    };
    return Theme(data: ThemeData.dark(useMaterial3: true), child: Material(color: const Color(0xFF0B1220), child: Column(children: [
      Container(color: kOrange, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), child: DefaultTextStyle(
        style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w800, fontSize: 15),
        child: Row(children: [const Text('Pa1000'), const Spacer(), Text(v?.name ?? '-')]))),
      Row(children: [tabBtn(0, 'Voice'), tabBtn(1, 'Set'), tabBtn(2, 'Setting')]),
      Expanded(child: body),
      Container(width: double.infinity, color: const Color(0xFF101826), padding: const EdgeInsets.all(5),
        child: Text(status, style: const TextStyle(fontSize: 12, color: Color(0xFF9FB0D0)))),
    ])));
  }
}
