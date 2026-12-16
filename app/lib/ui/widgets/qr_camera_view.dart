import 'dart:async';
import 'dart:isolate';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../scan/qr_decoder.dart';

/// Live camera preview that reports QR codes (DECISIONS #82).
///
/// Uses the official `camera` plugin (CameraX on Android, AVFoundation on
/// iOS) and decodes frames in pure Dart in a background isolate: no Google
/// ML Kit, no network. One frame is decoded at a time; frames that arrive
/// meanwhile are skipped.
class QrCameraView extends StatefulWidget {
  const QrCameraView({super.key, required this.onCode, required this.error});

  /// Called with each decoded text (may repeat while the code stays in view).
  final void Function(String code) onCode;

  /// Shown when there is no camera or camera access was refused.
  final Widget error;

  @override
  State<QrCameraView> createState() => _QrCameraViewState();
}

class _QrCameraViewState extends State<QrCameraView>
    with WidgetsBindingObserver {
  CameraController? _controller;
  bool _failed = false;
  bool _busy = false;
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Release the camera in the background; take it again on return.
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _stop();
    } else if (state == AppLifecycleState.resumed && _controller == null) {
      _start();
    }
  }

  Future<void> _start() async {
    if (_starting) return;
    _starting = true;
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) throw CameraException('none', 'No camera');
      final back = cams.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cams.first,
      );
      final c = CameraController(
        back,
        ResolutionPreset.medium, // ~720x480: plenty for a QR on a screen
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420, // plane 0 = luminance
      );
      await c.initialize();
      if (!mounted) {
        await c.dispose();
        return;
      }
      await c.startImageStream(_onFrame);
      setState(() {
        _controller = c;
        _failed = false;
      });
    } catch (e) {
      debugPrint('QrCameraView: camera did not start: $e');
      if (mounted) setState(() => _failed = true);
    } finally {
      _starting = false;
    }
  }

  void _onFrame(CameraImage img) {
    if (_busy || img.planes.isEmpty) return;
    _busy = true;
    final y = img.planes.first;
    final frame = QrFrame(
      Uint8List.fromList(y.bytes), // the camera reuses its buffer
      img.width,
      img.height,
      y.bytesPerRow,
    );
    Isolate.run(() => decodeQrFrame(frame))
        .then((code) {
          if (code != null && mounted) widget.onCode(code);
        })
        .catchError((Object e) {
          debugPrint('QrCameraView: decode failed: $e');
        })
        .whenComplete(() => _busy = false);
  }

  Future<void> _stop() async {
    final c = _controller;
    _controller = null;
    if (mounted) setState(() {});
    if (c == null) return;
    try {
      if (c.value.isStreamingImages) await c.stopImageStream();
    } catch (_) {}
    await c.dispose().catchError((Object e) {
      debugPrint('QrCameraView: dispose: $e');
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.error;
    final c = _controller;
    if (c == null || !c.value.isInitialized) return const SizedBox.expand();
    final size = c.value.previewSize; // landscape: width > height
    if (size == null) return CameraPreview(c);
    // Fill the square box, cropping the edges (portrait phone).
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: size.height,
          height: size.width,
          child: CameraPreview(c),
        ),
      ),
    );
  }
}
