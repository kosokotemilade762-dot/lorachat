import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/geo/geo.dart';

void main() {
  String line(String note) => SharedLocation(
    kind: LocationKind.sos,
    point: const GeoPoint(43.65, -79.38),
    updatedAt: DateTime(2026),
    note: note,
  ).sosLine;

  test('an SOS line shows the type, the note, or both', () {
    expect(line('[Medical] twisted ankle'), 'Medical: "twisted ankle"');
    expect(line('[Lost]'), 'Lost');
    expect(line('by the river'), '"by the river"');
  });
}
