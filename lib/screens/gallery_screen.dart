import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:photo_manager/photo_manager.dart';

import '../app_services.dart';
import '../crypto/vault_crypto.dart';
import '../crypto/vault_manager.dart';
import '../services/temp_files.dart';
import '../services/trash.dart';
import '../util/format.dart';
import '../widgets/dialogs.dart';
import '../widgets/encrypted_thumb.dart';
import '../widgets/media_items.dart';
import 'location_scan_screen.dart';
import 'media_viewer.dart';
import '../l10n/tr.dart';

class GalleryScreen extends StatefulWidget {
  const GalleryScreen({super.key});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  static const _pageSize = 120;

  bool? _access;
  List<AssetPathEntity> _albums = [];
  AssetPathEntity? _album;

  /// null = apparaatalbum, true = media uit ontgrendelde kluizen.
  bool _vaultMode = false;

  /// Filter in de kluizen: null = alles, '' = favorieten, anders een album.
  String? _vaultFilter;
  List<String> _albums2 = [];
  final List<AssetEntity> _assets = [];
  List<File> _vaultFiles = [];
  int _page = 0;
  bool _hasMore = true;
  bool _loading = false;
  final Set<String> _selected = {};

  @override
  void initState() {
    super.initState();
    services.vaults.addListener(_onVaults);
    _init();
  }

  @override
  void dispose() {
    services.vaults.removeListener(_onVaults);
    super.dispose();
  }

  void _onVaults() {
    if (_vaultMode) _loadVaultMedia();
    if (mounted) setState(() {});
  }

  Future<void> _init() async {
    final state = await PhotoManager.requestPermissionExtend();
    if (!mounted) return;
    setState(() => _access = state.hasAccess);
    if (!state.hasAccess) return;
    final albums = await PhotoManager.getAssetPathList(
        type: RequestType.common, hasAll: true);
    if (!mounted) return;
    setState(() {
      _albums = albums;
      _album = albums.isEmpty ? null : albums.first;
    });
    await _reset();
  }

  Future<void> _reset() async {
    _assets.clear();
    _selected.clear();
    _page = 0;
    _hasMore = true;
    await _loadMore();
  }

  Future<void> _loadMore() async {
    final album = _album;
    if (_loading || !_hasMore || album == null) return;
    _loading = true;
    final page = await album.getAssetListPaged(page: _page, size: _pageSize);
    _loading = false;
    if (!mounted) return;
    setState(() {
      _assets.addAll(page);
      _page++;
      _hasMore = page.length == _pageSize;
    });
  }

  /// Alle media van het album selecteren (laadt eerst de overige pagina's).
  Future<void> _selectAll() async {
    while (_hasMore && mounted) {
      if (_loading) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        continue;
      }
      await _loadMore();
    }
    if (mounted) setState(() => _selected.addAll(_assets.map((a) => a.id)));
  }

  void _selectAllVault() =>
      setState(() => _selected.addAll(_vaultFiles.map((f) => f.path)));

  Future<void> _loadVaultMedia() async {
    final files = <File>[];
    for (final root in services.vaults.unlockedVaults) {
      try {
        await for (final e
            in Directory(root).list(recursive: true, followLinks: false)) {
          final name = p.basename(e.path);
          if (Trash.isTrashPath(e.path)) continue;
          if (e is File &&
              VaultCrypto.isEncryptedName(name) &&
              isMedia(VaultCrypto.plainName(
                  name, services.vaults.keyFor(root)))) {
            files.add(e);
          }
        }
      } on FileSystemException {
        continue;
      }
    }
    files.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    // Filter: favorieten of een album.
    final filter = _vaultFilter;
    if (filter != null) {
      final keep = <File>[];
      for (final f in files) {
        if (await services.meta.contains(f, filter.isEmpty ? null : filter)) {
          keep.add(f);
        }
      }
      files
        ..clear()
        ..addAll(keep);
    }
    _albums2 = await services.meta.albumNames().catchError((_) => <String>[]);
    if (!mounted) return;
    setState(() {
      _vaultFiles = files;
      if (_vaultMode) {
        final paths = files.map((f) => f.path).toSet();
        _selected.removeWhere((id) => !paths.contains(id));
      }
    });
  }

  // --- Openen ---------------------------------------------------------------

  Future<void> _openAsset(int index) async {
    final items = _assets
        .map((a) => MediaItem(
              name: a.title ?? tr('Media'),
              isVideo: a.type == AssetType.video,
              load: () async {
                final f = await a.file;
                if (f == null) throw StateError(tr('Bestand niet beschikbaar'));
                return f;
              },
              share: () async {
                final f = await a.file;
                if (f != null) await TempFiles.share([f], services.vaults);
              },
              delete: () async =>
                  (await PhotoManager.editor.deleteWithIds([a.id])).isNotEmpty,
            ))
        .toList();
    final deleted = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
            builder: (_) => MediaViewer(items: items, initialIndex: index)));
    if (deleted == true && mounted) await _reset();
  }

  Future<void> _openVaultFile(int index) async {
    final items = _vaultFiles
        .map((f) => mediaItemForFile(
            f,
            VaultCrypto.plainName(p.basename(f.path), services.ops.keyForFile(f)),
            encrypted: true))
        .toList();
    final deleted = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
            builder: (_) => MediaViewer(items: items, initialIndex: index)));
    if (deleted == true && mounted) await _loadVaultMedia();
  }

  // --- Verwijderen ----------------------------------------------------------

  Future<void> _deleteSelected() async {
    final n = _selected.length;
    final ok = await confirmDialog(context,
        title: tr('Verwijderen'),
        message: _vaultMode
            ? tr('{0} item(s) naar de prullenbak van de kluis verplaatsen?', [n])
            : tr('{0} item(s) van het toestel verwijderen?', [n]),
        confirm: tr('Verwijderen'),
        destructive: true);
    if (!ok || !mounted) return;
    if (_vaultMode) {
      final files =
          _vaultFiles.where((f) => _selected.contains(f.path)).toList();
      await runWithProgress(
          context, tr('Verwijderen…'), (_) => services.ops.delete(files));
      setState(_selected.clear);
      await _loadVaultMedia();
    } else {
      // Android 11+ vraagt hier zelf nog om bevestiging.
      await PhotoManager.editor.deleteWithIds(_selected.toList());
      await _reset();
    }
  }

  Future<void> _shareSelected() async {
    if (_vaultMode) {
      final files =
          _vaultFiles.where((f) => _selected.contains(f.path)).toList();
      await TempFiles.share(files, services.vaults);
      if (mounted) {
        showMessage(context,
            tr('Ontsleutelde kopie wordt over {0} minuten verwijderd', [TempFiles.shareDelay.inMinutes]));
      }
      return;
    }
    final files = <File>[];
    for (final a in _assets.where((a) => _selected.contains(a.id))) {
      final f = await a.file;
      if (f != null) files.add(f);
    }
    if (files.isNotEmpty) await TempFiles.share(files, services.vaults);
  }

  // --- Albums en favorieten (kluizen) ---------------------------------------

  List<File> get _selectedVaultFiles =>
      _vaultFiles.where((f) => _selected.contains(f.path)).toList();

  Future<void> _addToAlbum() async {
    final names = await services.meta.albumNames();
    if (!mounted) return;
    final album = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr('Aan album toevoegen')),
        children: [
          for (final n in names)
            SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, n), child: Text(n)),
          SimpleDialogOption(
            onPressed: () async {
              final n = await askText(ctx,
                  title: tr('Nieuw album'), initial: '', label: tr('Naam'), confirm: tr('Maken'));
              if (ctx.mounted) Navigator.pop(ctx, n);
            },
            child: Row(children: [
              Icon(Icons.add, size: 18),
              SizedBox(width: 8),
              Text(tr('Nieuw album…')),
            ]),
          ),
        ],
      ),
    );
    if (album == null || album.trim().isEmpty || !mounted) return;
    final files = _selectedVaultFiles;
    await runWithProgress(context, tr('Toevoegen…'),
        (_) => services.meta.addToAlbum(album.trim(), files));
    if (!mounted) return;
    showMessage(context, tr('{0} item(s) toegevoegd aan "{1}"', [files.length, album.trim()]));
    setState(_selected.clear);
    await _loadVaultMedia();
  }

  Future<void> _favoriteSelected() async {
    final files = _selectedVaultFiles;
    await runWithProgress(context, tr('Favorieten…'), (_) async {
      for (final f in files) {
        if (!await services.meta.contains(f, null)) {
          await services.meta.toggleFavorite(f);
        }
      }
    });
    if (!mounted) return;
    showMessage(context, tr('{0} item(s) bij favorieten', [files.length]));
    setState(_selected.clear);
    await _loadVaultMedia();
  }

  Future<void> _removeFromAlbum() async {
    final album = _vaultFilter;
    if (album == null) return;
    final files = _selectedVaultFiles;
    if (album.isEmpty) {
      for (final f in files) {
        if (await services.meta.contains(f, null)) {
          await services.meta.toggleFavorite(f);
        }
      }
    } else {
      await services.meta.removeFromAlbum(album, files);
    }
    if (!mounted) return;
    setState(_selected.clear);
    await _loadVaultMedia();
  }

  Widget _vaultFilterBar() {
    Widget chip(String label, String? value, {IconData? icon}) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ChoiceChip(
            avatar: icon == null ? null : Icon(icon, size: 16),
            label: Text(label),
            selected: _vaultFilter == value,
            onSelected: (_) {
              setState(() {
                _vaultFilter = value;
                _selected.clear();
              });
              _loadVaultMedia();
            },
          ),
        );
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        children: [
          chip(tr('Alles'), null),
          chip(tr('Favorieten'), '', icon: Icons.star),
          for (final a in _albums2)
            GestureDetector(
              onLongPress: () async {
                final ok = await confirmDialog(context,
                    title: tr('Album "{0}" verwijderen?', [a]),
                    message: tr('De foto\'s zelf blijven in de kluis.'),
                    confirm: tr('Album verwijderen'),
                    destructive: true);
                if (!ok) return;
                await services.meta.deleteAlbum(a);
                if (_vaultFilter == a) _vaultFilter = null;
                await _loadVaultMedia();
              },
              child: chip(a, a, icon: Icons.photo_album_outlined),
            ),
        ],
      ),
    );
  }

  void _toggle(String id) => setState(() {
        if (!_selected.remove(id)) _selected.add(id);
      });

  // --- Naar kluis verplaatsen -----------------------------------------------

  Future<void> _moveToVault() async {
    final vaults = services.vaults.unlockedVaults.toList();
    if (vaults.isEmpty) {
      showMessage(context,
          tr('Ontgrendel eerst een kluis (of versleutel een map) in Bestanden'));
      return;
    }
    final target = vaults.length == 1
        ? vaults.first
        : await showDialog<String>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: Text(tr('Naar welke kluis?')),
              children: [
                for (final v in vaults)
                  SimpleDialogOption(
                      onPressed: () => Navigator.pop(ctx, v),
                      child: Text(p.basename(v))),
              ],
            ),
          );
    if (target == null || !mounted) return;
    final selected = _assets.where((a) => _selected.contains(a.id)).toList();
    final ok = await confirmDialog(context,
        title: tr('Naar kluis verplaatsen'),
        message: tr('{0} item(s) versleutelen in "{1}" en uit de galerij verwijderen?', [selected.length, p.basename(target)]),
        confirm: tr('Verplaatsen'));
    if (!ok || !mounted) return;
    final key = services.vaults.keyFor(target)!;
    final done = <String>[];
    await runWithProgress(context, tr('Versleutelen…'), (update) async {
      for (var i = 0; i < selected.length; i++) {
        update('${i + 1} / ${selected.length}');
        final f = await selected[i].originFile;
        if (f == null) continue;
        await VaultManager.encryptInto(f, target, key);
        done.add(selected[i].id);
      }
    });
    if (done.isNotEmpty) {
      // Android vraagt hier zelf om bevestiging.
      await PhotoManager.editor.deleteWithIds(done);
    }
    await _reset();
  }

  // --- Opbouw ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final selecting = _selected.isNotEmpty;
    final allSelected = _vaultMode
        ? _selected.length >= _vaultFiles.length
        : !_hasMore && _selected.length >= _assets.length;
    return Scaffold(
      appBar: selecting
          ? AppBar(
              leading: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(_selected.clear)),
              title: Text('${_selected.length} geselecteerd'),
              actions: [
                if (!allSelected)
                  IconButton(
                      tooltip: tr('Alles selecteren'),
                      icon: const Icon(Icons.select_all),
                      onPressed: _vaultMode ? _selectAllVault : _selectAll)
                else
                  IconButton(
                      tooltip: tr('Niets selecteren'),
                      icon: const Icon(Icons.deselect),
                      onPressed: () => setState(_selected.clear)),
                IconButton(
                  tooltip: tr('Delen'),
                  icon: const Icon(Icons.share),
                  onPressed: () async {
                    try {
                      await _shareSelected();
                    } catch (e) {
                      if (mounted) showError(this.context, e);
                    }
                  },
                ),
                if (!_vaultMode)
                  IconButton(
                    tooltip: tr('Naar kluis verplaatsen'),
                    icon: const Icon(Icons.enhanced_encryption),
                    onPressed: _moveToVault,
                  ),
                if (_vaultMode)
                  IconButton(
                    tooltip: tr('Aan album toevoegen'),
                    icon: const Icon(Icons.photo_album_outlined),
                    onPressed: _addToAlbum,
                  ),
                if (_vaultMode)
                  IconButton(
                    tooltip: tr('Favoriet maken'),
                    icon: const Icon(Icons.star_border),
                    onPressed: _favoriteSelected,
                  ),
                if (_vaultMode && _vaultFilter != null)
                  IconButton(
                    tooltip: _vaultFilter!.isEmpty
                        ? tr('Uit favorieten halen')
                        : tr('Uit album halen'),
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: _removeFromAlbum,
                  ),
                IconButton(
                  tooltip: tr('Verwijderen'),
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _deleteSelected,
                ),
              ],
            )
          : AppBar(title: Text(tr('Galerij')), actions: [
              IconButton(
                  tooltip: tr('Locatie in foto\'s'),
                  icon: const Icon(Icons.travel_explore),
                  onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const LocationScanScreen()))),
              if (_vaultMode ? _vaultFiles.isNotEmpty : _assets.isNotEmpty)
                IconButton(
                    tooltip: tr('Alles selecteren'),
                    icon: const Icon(Icons.select_all),
                    onPressed: _vaultMode ? _selectAllVault : _selectAll),
            ]),
      body: Column(children: [
        if (!selecting) _albumBar(),
        if (!selecting && _vaultMode && services.vaults.unlockedVaults.isNotEmpty)
          _vaultFilterBar(),
        Expanded(child: _vaultMode ? _vaultGrid() : _deviceGrid()),
      ]),
    );
  }

  Widget _albumBar() {
    return SizedBox(
      height: 56,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: FilterChip(
              avatar: const Icon(Icons.lock, size: 16),
              label: Text(tr('Kluizen')),
              selected: _vaultMode,
              onSelected: (_) {
                setState(() {
                  _vaultMode = true;
                  _selected.clear();
                });
                _loadVaultMedia();
              },
            ),
          ),
          for (final a in _albums)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(a.isAll ? tr('Alles') : a.name),
                selected: !_vaultMode && _album?.id == a.id,
                onSelected: (_) {
                  setState(() {
                    _vaultMode = false;
                    _album = a;
                  });
                  _reset();
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _deviceGrid() {
    if (_access == null) return const Center(child: CircularProgressIndicator());
    if (_access == false) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Geen toegang tot foto\'s en video\'s')),
          const SizedBox(height: 12),
          FilledButton(
              onPressed: () async {
                await PhotoManager.openSetting();
              },
              child: Text(tr('Instellingen openen'))),
          TextButton(onPressed: _init, child: Text(tr('Opnieuw proberen'))),
        ]),
      );
    }
    if (_assets.isEmpty) {
      return Center(
          child: _loading || _hasMore && _album != null
              ? const CircularProgressIndicator()
              : Text(tr('Geen media gevonden')));
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.pixels > n.metrics.maxScrollExtent - 600) _loadMore();
        return false;
      },
      child: RefreshIndicator(
        onRefresh: _reset,
        child: GridView.builder(
          padding: const EdgeInsets.all(2),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 120, mainAxisSpacing: 2, crossAxisSpacing: 2),
          itemCount: _assets.length,
          itemBuilder: (context, i) {
            final a = _assets[i];
            final selected = _selected.contains(a.id);
            return GestureDetector(
              onTap: () =>
                  _selected.isNotEmpty ? _toggle(a.id) : _openAsset(i),
              onLongPress: () => _toggle(a.id),
              child: Stack(fit: StackFit.expand, children: [
                _AssetThumb(asset: a),
                if (a.type == AssetType.video)
                  Positioned(
                    right: 4,
                    bottom: 4,
                    child: Text(_duration(a.videoDuration),
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            shadows: [Shadow(blurRadius: 3)])),
                  ),
                if (selected) ...[
                  Container(color: Colors.black38),
                  const Center(
                      child: Icon(Icons.check_circle, color: Colors.white)),
                ],
              ]),
            );
          },
        ),
      ),
    );
  }

  String _duration(Duration d) =>
      '${d.inMinutes}:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}';

  Widget _vaultGrid() {
    if (services.vaults.unlockedVaults.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
              tr('Geen ontgrendelde kluizen. Open een kluis in Bestanden om de foto\'s en video\'s erin hier te zien.'),
              textAlign: TextAlign.center),
        ),
      );
    }
    if (_vaultFiles.isEmpty) {
      return Center(child: Text(tr('Geen foto\'s of video\'s in de kluizen')));
    }
    return GridView.builder(
      padding: const EdgeInsets.all(2),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 120, mainAxisSpacing: 2, crossAxisSpacing: 2),
      itemCount: _vaultFiles.length,
      itemBuilder: (context, i) {
        final f = _vaultFiles[i];
        final video = kindOf(VaultCrypto.plainName(
                p.basename(f.path), services.ops.keyForFile(f))) ==
            FileKind.video;
        final selected = _selected.contains(f.path);
        return GestureDetector(
          onTap: () =>
              _selected.isNotEmpty ? _toggle(f.path) : _openVaultFile(i),
          onLongPress: () => _toggle(f.path),
          child: Container(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Stack(fit: StackFit.expand, children: [
              EncryptedThumb(key: ValueKey(f.path), file: f, video: video),
              if (selected) ...[
                Container(color: Colors.black38),
                const Center(
                    child: Icon(Icons.check_circle, color: Colors.white)),
              ],
            ]),
          ),
        );
      },
    );
  }
}

class _AssetThumb extends StatelessWidget {
  const _AssetThumb({required this.asset});
  final AssetEntity asset;

  static final Map<String, Uint8List> _cache = {};

  @override
  Widget build(BuildContext context) {
    final cached = _cache[asset.id];
    if (cached != null) return Image.memory(cached, fit: BoxFit.cover);
    return FutureBuilder<Uint8List?>(
      future: asset.thumbnailDataWithSize(const ThumbnailSize.square(240)),
      builder: (_, s) {
        final data = s.data;
        if (data == null) {
          return Container(
              color: Theme.of(context).colorScheme.surfaceContainerHighest);
        }
        if (_cache.length > 600) _cache.remove(_cache.keys.first);
        _cache[asset.id] = data;
        return Image.memory(data, fit: BoxFit.cover, gaplessPlayback: true);
      },
    );
  }
}

