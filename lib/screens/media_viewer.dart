import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../app_services.dart';
import '../services/media_server.dart';

import '../widgets/dialogs.dart';
import '../l10n/tr.dart';

/// Eén foto of video in de viewer. [load] levert een leesbaar bestand
/// (eventueel een tijdelijk ontsleutelde kopie).
class MediaItem {
  MediaItem(
      {required this.name,
      required this.isVideo,
      required this.load,
      this.share,
      this.delete,
      this.stream,
      this.isFavorite,
      this.toggleFavorite,
      this.edit,
      this.encrypted = false});

  final String name;
  final bool isVideo;
  final bool encrypted;
  final Future<File> Function() load;
  final Future<void> Function()? share;

  /// Verwijdert het item (na bevestiging in de viewer); false = niet
  /// verwijderd (bijv. geannuleerd in de Android-dialoog).
  final Future<bool> Function()? delete;

  /// Video afspelen via een stream (versleutelde video zonder kopie op
  /// schijf); als dit er is, wordt [load] voor video niet gebruikt.
  final Future<Uri> Function()? stream;

  /// Favoriet (alleen voor items in een kluis).
  final bool Function()? isFavorite;
  final Future<bool> Function()? toggleFavorite;

  /// Opent de foto-editor; true = opgeslagen.
  final Future<bool> Function(BuildContext context)? edit;
}

class MediaViewer extends StatefulWidget {
  const MediaViewer({super.key, required this.items, this.initialIndex = 0});

  final List<MediaItem> items;
  final int initialIndex;

  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer> {
  late final PageController _pages =
      PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;
  late final List<MediaItem> _items = List.of(widget.items);
  bool _chrome = true;
  bool _deleted = false;

  /// Versie per item: na bewerken opnieuw laden.
  final _versions = <MediaItem, int>{};

  Timer? _slides;

  @override
  void dispose() {
    _stopSlides();
    _hideTimer?.cancel();
    // Statusbalk en navigatie weer tonen.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _pages.dispose();
    super.dispose();
  }

  // --- Diavoorstelling ------------------------------------------------------

  void _startSlides() {
    _slides?.cancel();
    WakelockPlus.enable().catchError((_) {});
    _slides = Timer.periodic(
        Duration(seconds: services.settings.slideSeconds), (_) {
      if (!mounted || _items.isEmpty) return;
      final next = (_index + 1) % _items.length;
      _pages.animateToPage(next,
          duration: const Duration(milliseconds: 600), curve: Curves.easeInOut);
    });
    _setChrome(false);
  }

  void _stopSlides() {
    if (_slides == null) return;
    _slides?.cancel();
    _slides = null;
    WakelockPlus.disable().catchError((_) {});
  }

  Future<void> _chooseInterval() async {
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr('Diavoorstelling')),
        children: [
          for (final s in const [2, 3, 4, 6, 10, 20])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, s),
              child: Text(tr('{0} seconden per foto', [s]),
                  style: TextStyle(
                      fontWeight: s == services.settings.slideSeconds
                          ? FontWeight.bold
                          : null)),
            ),
        ],
      ),
    );
    if (v == null) return;
    await services.settings.setSlideSeconds(v);
    if (_slides != null) _startSlides();
  }

  Future<void> _edit(MediaItem item) async {
    _stopSlides();
    if (await item.edit!(context) && mounted) {
      setState(() => _versions[item] = (_versions[item] ?? 0) + 1);
      _deleted = true; // lijst laten verversen (miniatuur is veranderd)
    }
  }

  Future<void> _delete(MediaItem item) async {
    final ok = await confirmDialog(context,
        title: tr('Verwijderen'),
        message: tr('"{0}" verwijderen?', [item.name]),
        confirm: tr('Verwijderen'),
        destructive: true);
    if (!ok || !mounted) return;
    try {
      if (!await item.delete!()) return;
    } catch (e) {
      if (mounted) showError(context, e);
      return;
    }
    if (!mounted) return;
    _deleted = true;
    if (_items.length == 1) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _items.removeAt(_index);
      if (_index >= _items.length) _index = _items.length - 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = _items[_index];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        // Teruggeven of er iets is verwijderd, zodat de lijst ververst.
        if (!didPop) Navigator.pop(context, _deleted);
      },
      child: _scaffold(item),
    );
  }

  Widget _scaffold(MediaItem item) {
    return Scaffold(
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: _chrome
          ? AppBar(
              backgroundColor: Colors.black54,
              foregroundColor: Colors.white,
              title: Row(children: [
                if (item.encrypted)
                  const Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: Icon(Icons.lock, size: 18)),
                Expanded(
                    child: Text(item.name, overflow: TextOverflow.ellipsis)),
              ]),
              actions: [
                if (item.share != null)
                  IconButton(
                    tooltip: tr('Delen'),
                    icon: const Icon(Icons.share),
                    onPressed: () async {
                      try {
                        await item.share!();
                      } catch (e) {
                        if (mounted) showError(context, e);
                      }
                    },
                  ),
                if (item.toggleFavorite != null)
                  IconButton(
                    tooltip: tr('Favoriet'),
                    icon: Icon(item.isFavorite?.call() == true
                        ? Icons.star
                        : Icons.star_border),
                    onPressed: () async {
                      try {
                        await item.toggleFavorite!();
                        if (mounted) setState(() {});
                      } catch (e) {
                        if (mounted) showError(context, e);
                      }
                    },
                  ),
                if (item.delete != null)
                  IconButton(
                    tooltip: tr('Verwijderen'),
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _delete(item),
                  ),
                PopupMenuButton<String>(
                  onSelected: (a) {
                    switch (a) {
                      case 'dia':
                        _startSlides();
                      case 'interval':
                        _chooseInterval();
                      case 'edit':
                        _edit(item);
                    }
                  },
                  itemBuilder: (_) => [
                    if (_items.length > 1)
                      PopupMenuItem(
                          value: 'dia', child: Text(tr('Diavoorstelling'))),
                    PopupMenuItem(
                        value: 'interval', child: Text(tr('Snelheid diavoorstelling'))),
                    if (item.edit != null && !item.isVideo)
                      PopupMenuItem(
                          value: 'edit', child: Text(tr('Bewerken (draaien/bijsnijden)'))),
                  ],
                ),
              ],
            )
          : null,
      body: PageView.builder(
        controller: _pages,
        // Ingezoomd: niet wisselen van foto, zodat je kunt rondschuiven.
        physics: _zoomed
            ? const NeverScrollableScrollPhysics()
            : const PageScrollPhysics(),
        itemCount: _items.length,
        onPageChanged: (i) => setState(() {
          _index = i;
          _zoomed = false;
          _playing = false;
          _hideTimer?.cancel();
          if (_slides == null) _setChrome(true);
        }),
        itemBuilder: (context, i) => _MediaPage(
            key: ValueKey((_items[i], _versions[_items[i]] ?? 0)),
            item: _items[i],
            active: i == _index,
            controls: _chrome,
            onTap: _onTap,
            onZoomChanged: (z) {
              if (i == _index && z != _zoomed) setState(() => _zoomed = z);
            },
            onPlayingChanged: (playing) {
              if (i == _index) _onPlaying(playing);
            }),
      ),
    );
  }

  // --- Bediening tonen/verbergen ----------------------------------------------

  bool _zoomed = false;
  bool _playing = false;
  Timer? _hideTimer;

  void _setChrome(bool show) {
    if (show != _chrome) setState(() => _chrome = show);
    // Statusbalk en navigatiebalk van Android mee verbergen.
    SystemChrome.setEnabledSystemUIMode(
        show ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky);
  }

  /// Bij een spelende video verdwijnt de bediening na 3 seconden.
  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_playing) return;
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _playing) _setChrome(false);
    });
  }

  void _onTap() {
    if (_slides != null) {
      _stopSlides();
      _setChrome(true);
      return;
    }
    _setChrome(!_chrome);
    if (_chrome) _scheduleHide();
  }

  void _onPlaying(bool playing) {
    if (playing == _playing) return;
    _playing = playing;
    if (playing) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
      _setChrome(true);
    }
  }
}

/// Inzoomen met twee vingers of dubbeltikken (op de plek waar je tikt).
/// Ingezoomd kun je rondschuiven; uitgezoomd veeg je naar de volgende foto.
class _ZoomView extends StatefulWidget {
  const _ZoomView(
      {required this.child, required this.onTap, required this.onZoomChanged});
  final Widget child;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomView> createState() => _ZoomViewState();
}

class _ZoomViewState extends State<_ZoomView>
    with SingleTickerProviderStateMixin {
  final _t = TransformationController();
  late final AnimationController _anim = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 220));
  Animation<Matrix4>? _tween;
  Offset _tapAt = Offset.zero;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _anim.addListener(() {
      final t = _tween;
      if (t != null) _t.value = t.value;
    });
    _t.addListener(_check);
  }

  @override
  void dispose() {
    _t.removeListener(_check);
    _anim.dispose();
    _t.dispose();
    super.dispose();
  }

  void _check() {
    final z = _t.value.getMaxScaleOnAxis() > 1.01;
    if (z != _zoomed) {
      setState(() => _zoomed = z);
      widget.onZoomChanged(z);
    }
  }

  void _animateTo(Matrix4 target) {
    _tween = Matrix4Tween(begin: _t.value, end: target)
        .animate(CurvedAnimation(parent: _anim, curve: Curves.easeOut));
    _anim.forward(from: 0);
  }

  void _doubleTap() {
    if (_zoomed) {
      _animateTo(Matrix4.identity());
    } else {
      const s = 2.5;
      final p = _tapAt;
      _animateTo(Matrix4.identity()
        ..translateByDouble(-p.dx * (s - 1), -p.dy * (s - 1), 0, 1)
        ..scaleByDouble(s, s, 1, 1));
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onDoubleTapDown: (d) => _tapAt = d.localPosition,
      onDoubleTap: _doubleTap,
      child: InteractiveViewer(
        transformationController: _t,
        minScale: 1,
        maxScale: 8,
        // Uitgezoomd geen schuiven, zodat vegen naar de volgende foto werkt.
        panEnabled: _zoomed,
        child: SizedBox.expand(child: widget.child),
      ),
    );
  }
}

class _MediaPage extends StatefulWidget {
  const _MediaPage({
    super.key,
    required this.item,
    required this.active,
    required this.controls,
    required this.onTap,
    required this.onZoomChanged,
    required this.onPlayingChanged,
  });
  final MediaItem item;
  final bool active;

  /// Videobediening tonen.
  final bool controls;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoomChanged;
  final ValueChanged<bool> onPlayingChanged;

  @override
  State<_MediaPage> createState() => _MediaPageState();
}

class _MediaPageState extends State<_MediaPage> {
  late final Future<File> _file = widget.item.load();
  Future<Uri>? _url;

  @override
  void dispose() {
    // Stream-token intrekken: de video is daarna niet meer op te vragen.
    _url?.then(MediaServer.instance.revoke).catchError((_) {});
    super.dispose();
  }

  Widget _videoView({File? file, Uri? url}) => _VideoView(
        file: file,
        url: url,
        active: widget.active,
        controls: widget.controls,
        onTap: widget.onTap,
        onZoomChanged: widget.onZoomChanged,
        onPlayingChanged: widget.onPlayingChanged,
      );

  @override
  Widget build(BuildContext context) {
    final stream = widget.item.stream;
    if (widget.item.isVideo && stream != null) {
      return FutureBuilder<Uri>(
        future: _url ??= stream(),
        builder: (context, snap) => snap.hasData
            ? _videoView(url: snap.data)
            : snap.hasError
                ? Center(
                    child: Text(tr('Kan niet openen: {0}', [snap.error]),
                        style: const TextStyle(color: Colors.white70)))
                : const Center(child: CircularProgressIndicator()),
      );
    }
    return FutureBuilder<File>(
      future: _file,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(
              child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(tr('Kan niet openen: {0}', [snap.error]),
                style: const TextStyle(color: Colors.white70),
                textAlign: TextAlign.center),
          ));
        }
        if (!snap.hasData) {
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(),
              if (widget.item.encrypted)
                Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Text(tr('Ontsleutelen…'),
                      style: TextStyle(color: Colors.white70)),
                ),
            ]),
          );
        }
        if (widget.item.isVideo) {
          return _videoView(file: snap.data!);
        }
        return _ZoomView(
          onTap: widget.onTap,
          onZoomChanged: widget.onZoomChanged,
          child: Center(
            child: Image.file(snap.data!,
                errorBuilder: (_, e, _) => const Icon(Icons.broken_image,
                    color: Colors.white54, size: 64)),
          ),
        );
      },
    );
  }
}

class _VideoView extends StatefulWidget {
  const _VideoView({
    this.file,
    this.url,
    required this.active,
    required this.controls,
    required this.onTap,
    required this.onZoomChanged,
    required this.onPlayingChanged,
  });
  final File? file;
  final Uri? url;
  final bool active;

  /// Bediening tonen (verdwijnt tijdens afspelen na een paar seconden).
  final bool controls;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoomChanged;
  final ValueChanged<bool> onPlayingChanged;

  @override
  State<_VideoView> createState() => _VideoViewState();
}

class _VideoViewState extends State<_VideoView> {
  late final VideoPlayerController _c = widget.url != null
      ? VideoPlayerController.networkUrl(widget.url!)
      : VideoPlayerController.file(widget.file!);
  String? _error;
  bool _wasPlaying = false;

  @override
  void initState() {
    super.initState();
    _c.initialize().then((_) {
      if (!mounted) return;
      setState(() {});
      // Gedempt of niet: zoals de laatste keer.
      _c.setVolume(services.settings.videoMuted ? 0 : 1);
      if (widget.active) _c.play();
    }).catchError((Object e) {
      if (mounted) setState(() => _error = '$e');
    });
    _c.addListener(_tick);
  }

  void _tick() {
    if (!mounted) return;
    final playing = _c.value.isPlaying;
    if (playing != _wasPlaying) {
      _wasPlaying = playing;
      widget.onPlayingChanged(playing);
    }
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant _VideoView old) {
    super.didUpdateWidget(old);
    if (!widget.active && _c.value.isPlaying) _c.pause();
  }

  @override
  void dispose() {
    _c.removeListener(_tick);
    _c.dispose();
    super.dispose();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  void _toggle() => _c.value.isPlaying ? _c.pause() : _c.play();

  Future<void> _toggleMute() async {
    final muted = !services.settings.videoMuted;
    await _c.setVolume(muted ? 0 : 1);
    await services.settings.setVideoMuted(muted);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(
          child: Text(tr('Video kan niet worden afgespeeld\n{0}', [_error]),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70)));
    }
    final v = _c.value;
    if (!v.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }
    final pos = v.position;
    final dur = v.duration;
    final show = widget.controls || !v.isPlaying;
    return Stack(fit: StackFit.expand, children: [
      _ZoomView(
        onTap: widget.onTap,
        onZoomChanged: widget.onZoomChanged,
        child: Center(
            child: AspectRatio(
                aspectRatio: v.aspectRatio, child: VideoPlayer(_c))),
      ),
      // Grote afspeelknop in het midden.
      IgnorePointer(
        ignoring: !show,
        child: AnimatedOpacity(
          opacity: show ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: Center(
            child: IconButton(
              iconSize: 64,
              color: Colors.white,
              style: IconButton.styleFrom(backgroundColor: Colors.black38),
              icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
              onPressed: _toggle,
            ),
          ),
        ),
      ),
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: IgnorePointer(
          ignoring: !show,
          child: AnimatedOpacity(
            opacity: show ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: SafeArea(
              child: Container(
                color: Colors.black45,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(children: [
                  IconButton(
                    color: Colors.white,
                    icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
                    onPressed: _toggle,
                  ),
                  Text(_fmt(pos), style: const TextStyle(color: Colors.white)),
                  Expanded(
                    child: Slider(
                      value: pos.inMilliseconds
                          .clamp(0, dur.inMilliseconds)
                          .toDouble(),
                      max: dur.inMilliseconds
                          .toDouble()
                          .clamp(1, double.infinity),
                      onChanged: (x) =>
                          _c.seekTo(Duration(milliseconds: x.round())),
                    ),
                  ),
                  Text(_fmt(dur), style: const TextStyle(color: Colors.white)),
                  IconButton(
                    color: Colors.white,
                    tooltip: services.settings.videoMuted ? tr('Geluid aan') : tr('Dempen'),
                    icon: Icon(services.settings.videoMuted
                        ? Icons.volume_off
                        : Icons.volume_up),
                    onPressed: _toggleMute,
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}
