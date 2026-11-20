import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

class SearchImageCrop extends StatefulWidget {
  const SearchImageCrop({super.key, required this.file});

  final XFile file;

  @override
  State<SearchImageCrop> createState() => _SearchImageCropState();
}

typedef SearchImageSelection = ({Uint8List? png});

class _SearchImageCropState extends State<SearchImageCrop> {
  static const _initial = Rect.fromLTRB(0.08, 0.08, 0.92, 0.92);
  static const _minimum = 0.04;
  static const _outputEdge = 2048;
  Rect _selection = _initial;
  ui.Image? _image;
  bool _loadFailed = false;
  bool _saving = false;
  bool _saveFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final codec = await ui.instantiateImageCodecWithSize(
        await ui.ImmutableBuffer.fromUint8List(await widget.file.readAsBytes()),
        getTargetSize: (width, height) {
          if (math.max(width, height) <= 4096)
            return const ui.TargetImageSize();
          return width >= height
              ? const ui.TargetImageSize(width: 4096)
              : const ui.TargetImageSize(height: 4096);
        },
      );
      try {
        final frame = await codec.getNextFrame();
        if (mounted) {
          setState(() => _image = frame.image);
        } else {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  void _move(Offset delta) {
    setState(() {
      _selection = _selection.shift(
        Offset(
          delta.dx.clamp(-_selection.left, 1 - _selection.right).toDouble(),
          delta.dy.clamp(-_selection.top, 1 - _selection.bottom).toDouble(),
        ),
      );
    });
  }

  void _resize(Offset delta, {required bool left, required bool top}) {
    final r = _selection;
    setState(() {
      _selection = Rect.fromLTRB(
        left
            ? (r.left + delta.dx).clamp(0, r.right - _minimum).toDouble()
            : r.left,
        top
            ? (r.top + delta.dy).clamp(0, r.bottom - _minimum).toDouble()
            : r.top,
        left
            ? r.right
            : (r.right + delta.dx).clamp(r.left + _minimum, 1).toDouble(),
        top
            ? r.bottom
            : (r.bottom + delta.dy).clamp(r.top + _minimum, 1).toDouble(),
      );
    });
  }

  Future<void> _confirm({required bool cropped}) async {
    final image = _image;
    if (image == null || _saving) return;
    if (!cropped &&
        math.max(image.width, image.height) <= _outputEdge &&
        const {
          'jpg',
          'jpeg',
          'png',
          'webp',
          'gif',
          'bmp',
        }.contains(widget.file.path.split('.').last.toLowerCase())) {
      Navigator.pop<SearchImageSelection>(context, (png: null));
      return;
    }
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      final source = cropped
          ? Rect.fromLTRB(
              (_selection.left * image.width).floorToDouble(),
              (_selection.top * image.height).floorToDouble(),
              (_selection.right * image.width).ceilToDouble(),
              (_selection.bottom * image.height).ceilToDouble(),
            )
          : Rect.fromLTWH(
              0,
              0,
              image.width.toDouble(),
              image.height.toDouble(),
            );
      final scale = math.min(
        1.0,
        _outputEdge / math.max(source.width, source.height),
      );
      final width = math.max(1, (source.width * scale).round());
      final height = math.max(1, (source.height * scale).round());
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(
        image,
        source,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..filterQuality = FilterQuality.medium,
      );
      final picture = recorder.endRecording();
      try {
        final crop = await picture.toImage(width, height);
        try {
          final data = await crop.toByteData(format: ui.ImageByteFormat.png);
          if (data == null) throw StateError('PNG encoding failed');
          if (mounted) {
            Navigator.pop<SearchImageSelection>(context, (
              png: data.buffer.asUint8List(
                data.offsetInBytes,
                data.lengthInBytes,
              ),
            ));
          }
        } finally {
          crop.dispose();
        }
      } finally {
        picture.dispose();
      }
    } catch (_) {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _preview(ui.Image image) => LayoutBuilder(
    builder: (context, constraints) {
      final size = applyBoxFit(
        BoxFit.contain,
        Size(image.width.toDouble(), image.height.toDouble()),
        constraints.biggest,
      ).destination;
      if (size.isEmpty) return const SizedBox.shrink();
      final selection = Rect.fromLTRB(
        _selection.left * size.width,
        _selection.top * size.height,
        _selection.right * size.width,
        _selection.bottom * size.height,
      );
      Offset normalized(Offset delta) =>
          Offset(delta.dx / size.width, delta.dy / size.height);
      Widget handle(Offset corner, {required bool left, required bool top}) =>
          Positioned(
            left: corner.dx - 22,
            top: corner.dy - 22,
            width: 44,
            height: 44,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: _saving
                  ? null
                  : (event) =>
                        _resize(normalized(event.delta), left: left, top: top),
              child: const Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                  child: SizedBox(width: 12, height: 12),
                ),
              ),
            ),
          );
      return Center(
        child: SizedBox.fromSize(
          size: size,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: RawImage(image: image, fit: BoxFit.fill),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(painter: _CropOverlay(selection)),
                ),
              ),
              Positioned.fromRect(
                rect: selection,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: _saving
                      ? null
                      : (event) => _move(normalized(event.delta)),
                ),
              ),
              handle(selection.topLeft, left: true, top: true),
              handle(selection.topRight, left: false, top: true),
              handle(selection.bottomLeft, left: true, top: false),
              handle(selection.bottomRight, left: false, top: false),
            ],
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final image = _image;
    return Scaffold(
      appBar: AppBar(title: const Text('裁剪搜索图片')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
          child: Column(
            children: [
              Expanded(
                child: image != null
                    ? _preview(image)
                    : Center(
                        child: _loadFailed
                            ? const Text('无法读取图片，请返回后重新选择')
                            : const CircularProgressIndicator(),
                      ),
              ),
              if (_saveFailed) const Text('无法保存裁剪结果，请重试'),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: image == null || _saving
                        ? null
                        : () => setState(() => _selection = _initial),
                    child: const Text('重置'),
                  ),
                  OutlinedButton(
                    onPressed: image == null || _saving
                        ? null
                        : () => _confirm(cropped: false),
                    child: const Text('使用原图'),
                  ),
                  FilledButton(
                    onPressed: image == null || _saving
                        ? null
                        : () => _confirm(cropped: true),
                    child: Text(_saving ? '处理中…' : '使用裁剪图'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CropOverlay extends CustomPainter {
  const _CropOverlay(this.selection);
  final Rect selection;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(selection),
      Paint()..color = Colors.black54,
    );
    canvas.drawRect(
      selection,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_CropOverlay oldDelegate) =>
      oldDelegate.selection != selection;
}
