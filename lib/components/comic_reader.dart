import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:collection';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:xlist/helper/comic_order.dart';
import 'package:xlist/helper/comic_page_layout.dart';
import 'package:xlist/helper/comic_folder_scales.dart';
import 'package:xlist/services/diagnostic_log.dart';
import 'package:xlist/services/reader_display.dart';

class ComicPicture {
  const ComicPicture(
      {required this.id,
      required this.name,
      required this.load,
      this.retry,
      this.onLongPress,
      this.onLoaded});
  final String id, name;
  final Future<ImageProvider> Function(int pixels) load;
  final Future<void> Function()? retry;
  final VoidCallback? onLongPress;
  final VoidCallback? onLoaded;
}

/// One vertical strip of individual lazy images, rather than a giant bitmap.
class ComicReader extends StatefulWidget {
  const ComicReader(
      {super.key,
      required this.pictures,
      required this.initialId,
      required this.continuous,
      required this.onModeChanged,
      required this.onBack,
      this.onPictureChanged,
      this.folderKey});
  final String? folderKey;
  final List<ComicPicture> pictures;
  final String initialId;
  final bool continuous;
  final ValueChanged<bool> onModeChanged;
  final VoidCallback onBack;
  final ValueChanged<String>? onPictureChanged;
  @override
  State<ComicReader> createState() => _ComicReaderState();
}

class _ComicReaderState extends State<ComicReader> with WidgetsBindingObserver {
  final _display = ReaderDisplaySession();
  final _vertical = ScrollController();
  final _horizontal = ScrollController();
  final _viewport = GlobalKey();
  final _center = GlobalKey();
  final _visible = <String, GlobalKey>{};
  final _aspects = <String, double>{};
  final _queue = _ComicQueue();
  final _pages = _ComicPageCache();
  late String _active;
  late List<ComicPicture> _pictures;
  late int _anchor;
  bool _chrome = true, _scheduled = false, _scalePanel = false;
  double _zoom = 1, _startZoom = 1;
  int _zoomRequest = 0;
  ComicPageFit? _singleFit = ComicPageFit.width;
  Size? _viewportSize;
  bool _resizing = false;
  int _resizeGeneration = 0;
  Timer? _scaleSave;
  bool _scaleDirty = false;
  void _restoreScale() {
    final saved = ComicFolderScales.read(widget.folderKey, widget.continuous);
    _zoom = saved?.zoom ?? 1;
    _singleFit = saved == null ? ComicPageFit.width : saved.fit;
  }

  void _persistScale() {
    if (widget.folderKey == null) return;
    _scaleDirty = true;
    _scaleSave?.cancel();
    _scaleSave = Timer(const Duration(milliseconds: 250), _flushScale);
  }

  void _flushScale() {
    if (!_scaleDirty) return;
    _scaleDirty = false;
    ComicFolderScales.write(
        widget.folderKey, widget.continuous, _zoom, _singleFit);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _display.open();
    _active = widget.initialId;
    _restoreScale();
    _arrange();
    _vertical.addListener(_scheduleCurrent);
    DiagnosticLog.instance.record('comic.open',
        {'continuous': widget.continuous, 'count': _pictures.length});
  }

  void _arrange() {
    _pictures = widget.continuous
        ? ComicOrder.sort(widget.pictures, (p) => p.name)
        : List.of(widget.pictures);
    _anchor = _pictures.indexWhere((p) => p.id == _active);
    if (_anchor < 0) {
      _anchor = 0;
      if (_pictures.isNotEmpty) _active = _pictures.first.id;
    }
  }

  @override
  void didUpdateWidget(ComicReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.continuous != widget.continuous ||
        oldWidget.folderKey != widget.folderKey) {
      if (_scaleDirty)
        ComicFolderScales.write(
            oldWidget.folderKey, oldWidget.continuous, _zoom, _singleFit);
      if (oldWidget.folderKey != widget.folderKey) {
        _active = widget.initialId;
        _aspects.clear();
        _pages.clear();
      }
      _arrange();
      _scaleSave?.cancel();
      _scaleDirty = false;
      _restoreScale();
      _zoomRequest++;
      _visible.clear();
      DiagnosticLog.instance
          .record('comic.mode', {'continuous': widget.continuous});
    }
  }

  @override
  void dispose() {
    _scaleSave?.cancel();
    _flushScale();
    WidgetsBinding.instance.removeObserver(this);
    _display.close();
    _queue.close();
    _pages.clear();
    _vertical.dispose();
    _horizontal.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _display.refresh();
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _scaleSave?.cancel();
      _flushScale();
    }
  }

  void _resizeViewport(Size size) {
    final previous = _viewportSize;
    _viewportSize = size;
    if (previous == null || previous.width == size.width) return;
    if (!widget.continuous) return;
    final generation = ++_resizeGeneration;
    final ratio = size.width / previous.width;
    final offset = _vertical.hasClients ? _vertical.offset * ratio : 0.0;
    _resizing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _resizeGeneration) return;
      if (_vertical.hasClients) {
        _vertical.jumpTo(offset.clamp(_vertical.position.minScrollExtent,
            _vertical.position.maxScrollExtent));
      }
      if (_horizontal.hasClients) _horizontal.jumpTo(0);
      _resizing = false;
      _scheduleCurrent();
      DiagnosticLog.instance
          .record('comic.viewport', {'landscape': size.width > size.height});
    });
  }

  void _scheduleCurrent() {
    if (_scheduled || !mounted || _resizing) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !widget.continuous || _resizing) return;
      final viewport = _viewport.currentContext?.findRenderObject();
      if (viewport is! RenderBox || !viewport.hasSize) return;
      final marker =
          viewport.localToGlobal(Offset(0, viewport.size.height * .25)).dy;
      String? next;
      double distance = double.infinity;
      for (final item in _visible.entries) {
        final box = item.value.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.hasSize) continue;
        final top = box.localToGlobal(Offset.zero).dy;
        final bottom = top + box.size.height;
        final d = marker < top
            ? top - marker
            : marker > bottom
                ? marker - bottom
                : 0.0;
        if (d < distance) {
          next = item.key;
          distance = d;
        }
      }
      if (next != null) _setCurrent(next);
    });
  }

  void _setCurrent(String id) {
    if (_active == id || !mounted) return;
    setState(() => _active = id);
    widget.onPictureChanged?.call(id);
  }

  void _changeZoom(double value, Offset focal) {
    final next = value.clamp(.01, 3.0);
    if ((next - _zoom).abs() < .01) return;
    final ratio = next / _zoom;
    final oldY = _vertical.hasClients ? _vertical.offset : 0.0;
    final oldX = _horizontal.hasClients ? _horizontal.offset : 0.0;
    setState(() => _zoom = next);
    _persistScale();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_vertical.hasClients) {
        _vertical.jumpTo((oldY * ratio + focal.dy * (ratio - 1)).clamp(
            _vertical.position.minScrollExtent,
            _vertical.position.maxScrollExtent));
      }
      if (_horizontal.hasClients) {
        _horizontal.jumpTo(((oldX + focal.dx) * ratio - focal.dx)
            .clamp(0.0, _horizontal.position.maxScrollExtent));
      }
    });
  }

  Widget _tile(ComicPicture picture, double width,
          {bool track = true, double decodeScale = 1}) =>
      _ComicTile(
          key: ValueKey('${picture.id}:${widget.continuous}'),
          picture: picture,
          width: width,
          decodeScale: decodeScale,
          active: picture.id == _active,
          queue: _queue,
          pages: _pages,
          initialAspect: _aspects[picture.id] ?? .7,
          onMount: (key) {
            if (track) _visible[picture.id] = key;
          },
          onUnmount: (key) {
            if (_visible[picture.id] == key) _visible.remove(picture.id);
          },
          onLayout: _scheduleCurrent,
          onAspect: (aspect) {
            if (mounted && _aspects[picture.id] != aspect) {
              setState(() => _aspects[picture.id] = aspect);
            }
          },
          onTap: track ? () => setState(() => _chrome = !_chrome) : null);

  Widget _stripTile(ComicPicture picture, double width) => Align(
      alignment: Alignment.topCenter,
      heightFactor: 1,
      child: SizedBox(width: width, child: _tile(picture, width)));

  void _setScale(double scale) {
    final size = _viewportSize;
    if (size == null) return;
    if (widget.continuous) {
      _changeZoom(scale, Offset(size.width / 2, size.height * .25));
    } else {
      final layout = ComicPageLayout(size, _aspects[_active] ?? .7);
      setState(() {
        _singleFit = null;
        _zoom = layout.clampScale(scale);
        _zoomRequest++;
      });
      _persistScale();
    }
  }

  void _fitSingle(ComicPageFit fit) {
    final size = _viewportSize;
    if (size == null) return;
    setState(() {
      _singleFit = fit;
      _zoom = ComicPageLayout(size, _aspects[_active] ?? .7).fit(fit);
      _zoomRequest++;
    });
    _persistScale();
  }

  Widget _scaleControls() {
    final layout = ComicPageLayout(
        _viewportSize ?? const Size(1, 1), _aspects[_active] ?? .7);
    final min = widget.continuous ? .01 : layout.minimum;
    final max = widget.continuous ? 3.0 : layout.maximum;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        Expanded(
            child:
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
          TextButton(
              onPressed: () => widget.continuous
                  ? _setScale(1)
                  : _fitSingle(ComicPageFit.width),
              child: const Text('原图比例（适宽）',
                  style: TextStyle(color: Colors.white))),
          TextButton(
              onPressed: _aspects[_active] == null
                  ? null
                  : () {
                      if (!widget.continuous) {
                        _fitSingle(ComicPageFit.screen);
                        return;
                      }
                      final size = _viewportSize!;
                      _setScale(math.min(
                          1, size.height * _aspects[_active]! / size.width));
                    },
              child: const Text('适屏', style: TextStyle(color: Colors.white))),
          if (!widget.continuous)
            Tooltip(
                message: '填满屏幕，拖动可查看边缘',
                child: TextButton(
                    onPressed: _aspects[_active] == null
                        ? null
                        : () => _fitSingle(ComicPageFit.fill),
                    child: const Text('铺满',
                        style: TextStyle(color: Colors.white)))),
        ])),
        Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Text('${(_zoom * 100).round()}%',
                key: const ValueKey('reader-scale-value'),
                style: const TextStyle(color: Colors.white))),
      ]),
      SizedBox(
          height: 44,
          child: Slider(
              key: const ValueKey('reader-scale-slider'),
              min: min,
              max: max,
              value: _zoom.clamp(min, max),
              onChanged: _setScale,
              label: '${(_zoom * 100).round()}%',
              semanticFormatterCallback: (value) =>
                  '${(value * 100).round()}%')),
    ]);
  }

  Widget _strip(double width, double height) => GestureDetector(
      onScaleStart: (_) => _startZoom = _zoom,
      onScaleUpdate: (details) {
        if (details.pointerCount >= 2) {
          _changeZoom(_startZoom * details.scale, details.localFocalPoint);
        }
      },
      onDoubleTap: () =>
          _changeZoom(_zoom > 1 ? 1 : 2, Offset(width / 2, height / 2)),
      child: SingleChildScrollView(
          controller: _horizontal,
          scrollDirection: Axis.horizontal,
          physics: _zoom > 1
              ? const ClampingScrollPhysics()
              : const NeverScrollableScrollPhysics(),
          child: SizedBox(
              width: math.max(width, width * _zoom),
              height: height,
              child: CustomScrollView(
                  key: ValueKey('comic-strip:$_anchor'),
                  controller: _vertical,
                  center: _center,
                  cacheExtent: height * .8,
                  slivers: [
                    if (_anchor > 0)
                      SliverList(
                          delegate: SliverChildBuilderDelegate(
                              (_, i) => _stripTile(
                                  _pictures[_anchor - 1 - i], width * _zoom),
                              childCount: _anchor)),
                    SliverList(
                        key: _center,
                        delegate: SliverChildBuilderDelegate(
                            (_, i) => _stripTile(
                                _pictures[_anchor + i], width * _zoom),
                            childCount: _pictures.length - _anchor)),
                  ]))));

  @override
  Widget build(BuildContext context) {
    if (_pictures.isEmpty) return const Center(child: Text('此文件夹没有图片'));
    final index = _pictures.indexWhere((p) => p.id == _active);
    return Material(
        color: Colors.black,
        child: Stack(children: [
          Positioned.fill(child: LayoutBuilder(builder: (context, constraints) {
            _resizeViewport(constraints.biggest);
            return SizedBox(
                key: _viewport,
                child: widget.continuous
                    ? _strip(constraints.maxWidth, constraints.maxHeight)
                    : _ComicGallery(
                        key: ValueKey('gallery:${widget.folderKey}:$_anchor'),
                        pictures: _pictures,
                        initialIndex: _anchor,
                        zoom: _zoom,
                        inheritZoom: widget.folderKey != null,
                        zoomRequest: _zoomRequest,
                        fit: _singleFit,
                        viewport: constraints.biggest,
                        aspects: Map.of(_aspects),
                        onTap: () => setState(() => _chrome = !_chrome),
                        onManualZoom: () => setState(() => _singleFit = null),
                        onZoomChanged: (zoom) {
                          if (mounted && (_zoom - zoom).abs() > .001) {
                            setState(() => _zoom = zoom);
                            _persistScale();
                          }
                        },
                        tile: (p, scale) => _tile(p, constraints.maxWidth,
                            track: false, decodeScale: scale),
                        onChanged: (i) => _setCurrent(_pictures[i].id)));
          })),
          if (_chrome)
            Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                    bottom: false,
                    child: ColoredBox(
                        color: Colors.black.withOpacity(.75),
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          Row(children: [
                            IconButton(
                                tooltip: '返回',
                                onPressed: widget.onBack,
                                color: Colors.white,
                                icon: const Icon(Icons.arrow_back)),
                            Expanded(
                                child: Text(
                                    _pictures[index < 0 ? 0 : index].name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        const TextStyle(color: Colors.white))),
                            const Text('连读',
                                style: TextStyle(
                                    color: Colors.white, fontSize: 12)),
                            Switch(
                                value: widget.continuous,
                                onChanged: widget.onModeChanged,
                                activeColor: Theme.of(context).primaryColor),
                            IconButton(
                                tooltip: '显示比例',
                                color: Colors.white,
                                onPressed: () =>
                                    setState(() => _scalePanel = !_scalePanel),
                                icon: const Icon(Icons.aspect_ratio)),
                          ]),
                          if (_scalePanel) _scaleControls(),
                        ])))),
          if (_chrome)
            Positioned(
                right: 12,
                bottom: 12,
                child: SafeArea(
                    top: false,
                    left: false,
                    child: DecoratedBox(
                        decoration: BoxDecoration(
                            color: Colors.black.withOpacity(.7),
                            borderRadius: BorderRadius.circular(14)),
                        child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 7),
                            child: Text('${index + 1} / ${_pictures.length}',
                                style:
                                    const TextStyle(color: Colors.white)))))),
        ]));
  }
}

class _ComicGallery extends StatefulWidget {
  const _ComicGallery(
      {super.key,
      required this.pictures,
      required this.initialIndex,
      required this.zoom,
      required this.inheritZoom,
      required this.zoomRequest,
      required this.fit,
      required this.viewport,
      required this.aspects,
      required this.onTap,
      required this.onManualZoom,
      required this.onZoomChanged,
      required this.tile,
      required this.onChanged});
  final List<ComicPicture> pictures;
  final int initialIndex, zoomRequest;
  final double zoom;
  final bool inheritZoom;
  final ComicPageFit? fit;
  final Size viewport;
  final Map<String, double> aspects;
  final VoidCallback onTap, onManualZoom;
  final ValueChanged<double> onZoomChanged;
  final Widget Function(ComicPicture, double) tile;
  final ValueChanged<int> onChanged;
  @override
  State<_ComicGallery> createState() => _ComicGalleryState();
}

class _ComicGalleryState extends State<_ComicGallery>
    with SingleTickerProviderStateMixin {
  final _photos = <int, PhotoViewController>{};
  final _fitRequests = <int, int>{};
  final _doubleTapRestore = <int, double>{};
  final _tapPoints = <int, Offset>{};
  final _layoutVersions = <int, int>{};
  final _visited = <int>{};
  final _subscriptions = <StreamSubscription<PhotoViewControllerValue>>[];
  late int _current = widget.initialIndex;
  bool _reportScheduled = false;
  late final AnimationController _zoomAnimation;
  int? _animationIndex;
  double _animationFrom = 1, _animationTo = 1;
  Offset _animationPosition = Offset.zero, _animationPoint = Offset.zero;

  @override
  void initState() {
    super.initState();
    _visited.add(_current);
    _zoomAnimation = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 180))
      ..addListener(_animateZoom);
  }

  void _animateZoom() {
    final index = _animationIndex;
    if (!mounted || index == null || index != _current) return;
    final scale = _animationFrom +
        (_animationTo - _animationFrom) *
            Curves.easeOutCubic.transform(_zoomAnimation.value);
    final photo = _photos[index];
    if (photo != null)
      photo.updateMultiple(
          scale: scale,
          position: _layout(index).zoomAt(
              _animationPosition, _animationFrom, scale, _animationPoint));
  }

  late final PageController controller =
      PageController(initialPage: widget.initialIndex);

  ComicPageLayout _layout(int index, [_ComicGallery? value]) {
    final data = value ?? widget;
    return ComicPageLayout(
        data.viewport, data.aspects[data.pictures[index].id] ?? .7);
  }

  void _report() {
    if (_reportScheduled || !mounted) return;
    _reportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      if (!mounted) return;
      final photo = _photos[_current];
      if (photo?.scale != null)
        widget.onZoomChanged(_layout(_current).clampScale(photo!.scale!));
    });
  }

  @override
  void dispose() {
    _zoomAnimation.dispose();
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    for (final photo in _photos.values) {
      photo.dispose();
    }
    controller.dispose();
    super.dispose();
  }

  PhotoViewController _photo(int index) => _photos.putIfAbsent(index, () {
        final layout = _layout(index);
        final scale = widget.fit == null && widget.inheritZoom
            ? layout.clampScale(widget.zoom)
            : layout.fit(widget.fit ?? ComicPageFit.width);
        final photo = PhotoViewController(
            initialScale: scale,
            initialPosition:
                layout.initial(scale, top: widget.fit != ComicPageFit.fill));
        _fitRequests[index] = widget.zoomRequest;
        _subscriptions.add(photo.outputStateStream.listen((_) {
          if (index == _current) _report();
        }));
        if (index == _current) _report();
        return photo;
      });

  void _apply(int index) {
    _zoomAnimation.stop();
    final photo = _photos[index];
    if (photo == null) return;
    final layout = _layout(index);
    final previous = photo.scale ?? 1;
    final next = layout
        .clampScale(widget.fit == null ? widget.zoom : layout.fit(widget.fit!));
    final position = widget.fit == null
        ? layout.clampPosition(photo.position * (next / previous), next)
        : layout.initial(next, top: widget.fit != ComicPageFit.fill);
    photo.updateMultiple(scale: next, position: position);
    _fitRequests[index] = widget.zoomRequest;
    _doubleTapRestore.remove(index);
    _report();
  }

  @override
  void didUpdateWidget(_ComicGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    for (final entry in _photos.entries) {
      final index = entry.key, photo = entry.value;
      final old = _layout(index, oldWidget), next = _layout(index);
      if (old.content != next.content || old.viewport != next.viewport) {
        _zoomAnimation.stop();
        final previousScale = photo.scale ?? 1;
        final firstSize =
            !oldWidget.aspects.containsKey(widget.pictures[index].id);
        final scale = next.clampScale(widget.fit != null
            ? next.fit(widget.fit!)
            : firstSize && widget.inheritZoom
                ? widget.zoom
                : previousScale);
        final position = firstSize
            ? next.initial(scale, top: widget.fit != ComicPageFit.fill)
            : next.resizeFrom(old, photo.position, previousScale, scale);
        final version = (_layoutVersions[index] ?? 0) + 1;
        _layoutVersions[index] = version;
        // Apply after PhotoView has the new image bounds; its old bounds would
        // clamp a long page's top offset back to the middle during this build.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _layoutVersions[index] != version) return;
          photo.updateMultiple(scale: scale, position: position);
          _report();
        });
      }
    }
    if (oldWidget.zoomRequest != widget.zoomRequest) _apply(_current);
  }

  void _doubleTap(int index, Offset point) {
    final photo = _photo(index), layout = _layout(index);
    final previous = photo.scale ?? 1;
    final base = _doubleTapRestore.remove(index) ??
        layout.fit(widget.fit ?? ComicPageFit.width);
    final zoomOut = previous > base * 1.05;
    final next = (zoomOut ? base : math.max(base * 2, layout.covering))
        .clamp(layout.minimum, layout.maximum);
    if (!zoomOut) _doubleTapRestore[index] = base;
    _zoomAnimation.stop();
    _animationIndex = index;
    _animationFrom = previous;
    _animationTo = next;
    _animationPosition = photo.position;
    _animationPoint = point;
    widget.onManualZoom();
    _zoomAnimation.forward(from: 0);
    _report();
  }

  @override
  Widget build(BuildContext context) => Listener(
      onPointerDown: (_) => _zoomAnimation.stop(),
      child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPress: () {
            if (_current >= 0 && _current < widget.pictures.length) {
              widget.pictures[_current].onLongPress?.call();
            }
          },
          child: PhotoViewGallery.builder(
              pageController: controller,
              itemCount: widget.pictures.length,
              onPageChanged: (index) {
                _zoomAnimation.stop();
                _current = index;
                widget.onChanged(index);
                final firstVisit = _visited.add(index);
                if ((widget.fit != null &&
                        _fitRequests[index] != widget.zoomRequest) ||
                    (firstVisit && widget.inheritZoom && widget.fit == null))
                  _apply(index);
                _report();
              },
              builder: (_, index) {
                final layout = _layout(index), photo = _photo(index);

                return PhotoViewGalleryPageOptions.customChild(
                  controller: photo,
                  childSize: layout.content,
                  initialScale: photo.scale ?? 1,
                  minScale: layout.minimum,
                  maxScale: layout.maximum,
                  basePosition: Alignment.center,
                  onTapUp: (_, __, ___) => widget.onTap(),
                  onScaleEnd: (_, __, value) {
                    final fit = widget.fit;
                    if (fit != null &&
                        ((value.scale ?? 1) - layout.fit(fit)).abs() > .01) {
                      widget.onManualZoom();
                    }
                  },
                  child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTapDown: (details) =>
                          _tapPoints[index] = details.localPosition,
                      onDoubleTap: () => _doubleTap(
                          index,
                          _tapPoints[index] ??
                              layout.content.center(Offset.zero)),
                      child: SizedBox(
                          width: layout.content.width,
                          height: layout.content.height,
                          child: widget.tile(widget.pictures[index],
                              index == _current ? photo.scale ?? 1 : 1))),
                );
              },
              backgroundDecoration: const BoxDecoration(color: Colors.black))));
}

class _ComicCancelled implements Exception {}

class _ComicPage {
  const _ComicPage(this.provider, this.pixels, this.aspect, this.bytes);
  final ImageProvider provider;
  final int pixels, bytes;
  final double aspect;
}

/// Retain nearby providers (including local bytes), without retaining every page.
/// Flutter's ImageCache separately bounds decoded images in memory.
class _ComicPageCache {
  final _items = LinkedHashMap<String, _ComicPage>();
  int _bytes = 0;
  int get _maxBytes => defaultTargetPlatform == TargetPlatform.iOS
      ? 24 * 1024 * 1024
      : 48 * 1024 * 1024;

  _ComicPage? get(String id, int pixels) {
    final page = _items[id];
    if (page == null || pixels > page.pixels * 1.2) return null;
    _items.remove(id);
    _items[id] = page;
    return page;
  }

  void put(String id, _ComicPage page) {
    remove(id);
    if (page.bytes > _maxBytes) return;
    _items[id] = page;
    _bytes += page.bytes;
    while (
        _items.length > (defaultTargetPlatform == TargetPlatform.iOS ? 6 : 8) ||
            _bytes > _maxBytes) {
      remove(_items.keys.first);
    }
  }

  void remove(String id) {
    final old = _items.remove(id);
    if (old != null) _bytes -= old.bytes;
  }

  void clear() {
    _items.clear();
    _bytes = 0;
  }
}

class _ComicJob {
  _ComicJob(this.load, this.active);
  final Future<void> Function() load;
  final bool Function() active;
  final done = Completer<void>();
}

class _ComicQueue {
  final _pending = Queue<_ComicJob>();
  int _running = 0;
  bool _closed = false;
  Future<void> run(Future<void> Function() load, bool Function() active) {
    final job = _ComicJob(load, active);
    if (_closed) return Future.error(_ComicCancelled());
    _pending.add(job);
    _drain();
    return job.done.future;
  }

  void _drain() {
    while (!_closed &&
        _running < (defaultTargetPlatform == TargetPlatform.iOS ? 2 : 3) &&
        _pending.isNotEmpty) {
      final job = _pending.removeFirst();
      if (!job.active()) {
        job.done.completeError(_ComicCancelled());
        continue;
      }
      _running++;
      Future<void>.sync(job.load)
          .then(job.done.complete, onError: job.done.completeError)
          .whenComplete(() {
        _running--;
        _drain();
      });
    }
  }

  void close() {
    _closed = true;
    while (_pending.isNotEmpty) {
      _pending.removeFirst().done.completeError(_ComicCancelled());
    }
  }
}

class _ComicTile extends StatefulWidget {
  const _ComicTile(
      {super.key,
      required this.picture,
      required this.width,
      this.decodeScale = 1,
      required this.active,
      required this.queue,
      required this.pages,
      required this.initialAspect,
      required this.onMount,
      required this.onUnmount,
      required this.onLayout,
      required this.onAspect,
      required this.onTap});
  final ComicPicture picture;
  final double width, decodeScale;
  final bool active;
  final _ComicQueue queue;
  final _ComicPageCache pages;
  final double initialAspect;
  final ValueChanged<GlobalKey> onMount, onUnmount;
  final VoidCallback onLayout;
  final VoidCallback? onTap;
  final ValueChanged<double> onAspect;
  @override
  State<_ComicTile> createState() => _ComicTileState();
}

class _ComicTileState extends State<_ComicTile> {
  final _key = GlobalKey();
  ImageProvider? _provider;
  late double _aspect;
  bool _error = false;
  bool _ready = false;
  bool _reportedLoaded = false;
  void _notifyLoaded() {
    if (!_ready || !widget.active || _reportedLoaded) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_ready || !widget.active || _reportedLoaded) return;
      _reportedLoaded = true;
      widget.picture.onLoaded?.call();
    });
  }

  int _generation = 0;
  int _decodePixels = 0;
  VoidCallback? _cancel;
  @override
  void initState() {
    super.initState();
    _aspect = widget.initialAspect;
    widget.onMount(_key);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_generation == 0 || (_ready && _wantedPixels > _decodePixels * 1.2))
      _load();
  }

  int get _wantedPixels => (widget.width *
          widget.decodeScale *
          MediaQuery.devicePixelRatioOf(context))
      .round()
      .clamp(64, defaultTargetPlatform == TargetPlatform.iOS ? 1024 : 1536);

  @override
  void didUpdateWidget(_ComicTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_ready && _wantedPixels > _decodePixels * 1.2) _load();
    _notifyLoaded();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    _cancel?.call();
    final pixels = _wantedPixels;
    _decodePixels = pixels;
    final cached = widget.pages.get(widget.picture.id, pixels);
    if (cached != null) {
      setState(() {
        _provider = cached.provider;
        _decodePixels = cached.pixels;
        _aspect = cached.aspect;
        _error = false;
        _ready = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _generation) widget.onAspect(_aspect);
      });
      widget.onLayout();
      _notifyLoaded();
      return;
    }
    setState(() {
      _error = false;
      _ready = false;
    });
    try {
      // A reverse sliver layout can briefly construct many intervening pages.
      // Wait for garbage collection before letting those pages claim load slots.
      final laidOut = Completer<void>();
      WidgetsBinding.instance.addPostFrameCallback((_) => laidOut.complete());
      await laidOut.future;
      if (!mounted || generation != _generation) return;
      await widget.queue.run(() async {
        final raw = await widget.picture.load(pixels);
        final provider = ResizeImage(raw,
            width: pixels,
            height: defaultTargetPlatform == TargetPlatform.iOS ? 6144 : 8192,
            policy: ResizeImagePolicy.fit,
            allowUpscaling: false);
        if (!mounted || generation != _generation) return;
        final stream = provider.resolve(createLocalImageConfiguration(context));
        final ready = Completer<void>();
        late final ImageStreamListener listener;
        listener = ImageStreamListener((info, _) {
          _provider = provider;
          _aspect = info.image.width / info.image.height;
          widget.pages.put(
              widget.picture.id,
              _ComicPage(provider, pixels, _aspect,
                  info.image.width * info.image.height * 4));
          info.dispose();
          if (!ready.isCompleted) ready.complete();
        }, onError: (Object error, StackTrace? stack) {
          if (!ready.isCompleted) ready.completeError(error, stack);
        });
        _cancel = () {
          stream.removeListener(listener);
          if (!ready.isCompleted) ready.completeError(_ComicCancelled());
        };
        stream.addListener(listener);
        try {
          await ready.future;
        } finally {
          stream.removeListener(listener);
          _cancel = null;
        }
      }, () => mounted && generation == _generation);
      if (!mounted || generation != _generation) return;
      if (_wantedPixels > pixels * 1.2) {
        await _load();
        return;
      }
      setState(() => _ready = true);
      _notifyLoaded();
      widget.onAspect(_aspect);
      widget.onLayout();
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _error = _provider == null;
          _ready = _provider != null;
        });
        DiagnosticLog.instance.record(
            'comic.page_failed', {'kind': error.runtimeType.toString()});
      }
    }
  }

  Future<void> _retry() async {
    widget.pages.remove(widget.picture.id);
    await _provider?.evict();
    try {
      await widget.picture.retry?.call();
    } catch (_) {}
    if (mounted) await _load();
  }

  @override
  void dispose() {
    _generation++;
    _cancel?.call();
    widget.onUnmount(_key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
      key: _key,
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPress: widget.onTap == null ? null : widget.picture.onLongPress,
      child: AspectRatio(
          aspectRatio: _aspect,
          child: _error
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.broken_image_outlined,
                      color: Colors.white70),
                  Text(widget.picture.name,
                      style: const TextStyle(color: Colors.white70)),
                  TextButton(onPressed: _retry, child: const Text('重新加载此页')),
                ]))
              : _provider == null
                  ? const Center(
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Image(
                      image: _provider!,
                      width: widget.width,
                      fit: BoxFit.fill,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => Center(
                          child: TextButton(
                              onPressed: _retry, child: const Text('重新加载此页'))),
                      filterQuality: FilterQuality.medium)));
}
