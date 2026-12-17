import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import 'classic_enhance.dart';
import 'sr_tiling.dart';
import 'super_resolver.dart';

/// Phones: load the bundled ESRGAN model. Null if it isn't bundled or the
/// model's shape isn't the expected 50×50×3 → 200×200×3 float model.
Future<SuperResolver?> loadSuperResolver(String assetKey) async {
  final ByteData data;
  try {
    data = await rootBundle.load(assetKey);
  } catch (_) {
    return null; // Not bundled in this build.
  }
  try {
    final interpreter = Interpreter.fromBuffer(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      options: InterpreterOptions()..threads = 4,
    );
    interpreter.allocateTensors();
    final input = interpreter.getInputTensor(0);
    final output = interpreter.getOutputTensor(0);
    final ok = input.type == TensorType.float32 &&
        output.type == TensorType.float32 &&
        listEquals(input.shape, const [1, srTileIn, srTileIn, 3]) &&
        listEquals(output.shape, const [1, srTileOut, srTileOut, 3]);
    if (!ok) {
      debugPrint('ImageEnhancer: unexpected model shape '
          '${input.shape} → ${output.shape}; using classic enhancer');
      interpreter.close();
      return null;
    }
    return _TfliteSuperResolver(interpreter);
  } catch (e) {
    debugPrint('ImageEnhancer: could not load model ($e); using classic enhancer');
    return null;
  }
}

class _TfliteSuperResolver implements SuperResolver {
  _TfliteSuperResolver(this._interpreter);

  final Interpreter _interpreter;
  // One interpreter = one set of tensors, so jobs run one at a time.
  Future<void> _queue = Future.value();
  bool _closed = false;

  @override
  Future<Uint8List?> enhance(Uint8List encoded, {required int maxSide}) {
    final result = _queue.then((_) {
      if (_closed) throw StateError('SuperResolver disposed');
      final address = _interpreter.address;
      // Decode, tiling, inference and PNG encoding all happen off the UI
      // thread. Only the interpreter's address crosses the isolate boundary.
      return Isolate.run(() => _runJob(address, encoded, maxSide));
    });
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    _queue.then((_) => _interpreter.close());
  }
}

Uint8List? _runJob(int address, Uint8List encoded, int maxSide) {
  final interpreter = Interpreter.fromAddress(address, allocated: true);
  final input = interpreter.getInputTensor(0);
  final output = interpreter.getOutputTensor(0);
  return superResolveToPng(encoded, maxSide, (tileIn, tileOut) {
    input.data = tileIn.buffer.asUint8List(tileIn.offsetInBytes, tileIn.lengthInBytes);
    interpreter.invoke();
    // Copy out of native memory (and into aligned Dart memory).
    final bytes = Uint8List.fromList(output.data);
    tileOut.setAll(0, bytes.buffer.asFloat32List());
  });
}
