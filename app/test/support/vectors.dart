// Typed access to the shared golden vectors (protocol/vectors.json).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef Json = Map<String, dynamic>;

/// `flutter test` runs with the app/ folder as the working directory.
Json loadVectors() =>
    jsonDecode(File('../protocol/vectors.json').readAsStringSync()) as Json;

extension JsonFields on Json {
  /// The value of [key], as the type the caller needs.
  T at<T>(String key) => this[key] as T;

  Json obj(String key) => at(key);

  List<Json> objs(String key) => at<List<dynamic>>(key).cast();
}

Uint8List unhex(String s) => Uint8List.fromList([
  for (var i = 0; i + 1 < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
