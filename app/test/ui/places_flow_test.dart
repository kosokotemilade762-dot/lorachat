// Marking places on the map, through the real screens (docs/design/places.md).
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/models.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/main.dart';
import 'package:lorachat/notify/notification_sink.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/storage/chat_repository.dart';
import 'package:lorachat/storage/secret_store.dart';
import 'package:lorachat/ui/widgets/radar_view.dart';

import '../chat/inbox_tools_test.dart' show peer;
import '../chat/location_test.dart' show FakePositions, fixAt, here;
import '../chat/places_test.dart' show place;
import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show stopApp;
import 'rooms_flow_test.dart' show usePhone;

const _crew = 'room:#crew';

/// The Map tab with a GPS position, no board, and the given rooms.
Future<AppServices> openMap(
  WidgetTester tester, {
  bool radar = false,
  bool gps = true,
  List<String> rooms = const ['#crew'],
}) async {
  usePhone(tester);
  final repo = MemoryChatRepository();
  await repo.setSetting('nickname', 'Zoë');
  // Answered, so the notice isn't in the way.
  await repo.setSetting('internet', 'false');
  await repo.setSetting('map_radar', '$radar');
  final positions = FakePositions();
  late AppServices s;
  await tester.runAsync(() async {
    s = await createServices(
      notifications: NoNotifications(),
      repo: repo,
      secrets: MemorySecretStore(),
      positions: positions,
    );
  });
  s.store.upsertPeer(peer(2, 'Ada'));
  for (final (i, r) in rooms.indexed) {
    s.store.ensureRoom('room:$r', r, 7 + i, joined: true);
  }
  await tester.pumpWidget(buildApp(s));
  await tester.pump();
  await s.location.start();
  if (gps) positions.emit(fixAt(here));
  await tester.pump();
  await tester.tap(find.text('Map'));
  await settle(tester);
  return s;
}

int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

void main() {
  testWidgets('hold the map, pick Bathroom; tap it, remove it, undo', (
    tester,
  ) async {
    final s = await openMap(tester);
    final map = tester.getRect(find.byType(FlutterMap));
    await tester.longPressAt(map.center + const Offset(60, 60));
    await settle(tester);
    expect(find.text('Mark this spot'), findsOneWidget);
    final mark = find.widgetWithText(FilledButton, 'Mark it');
    expect(tester.widget<FilledButton>(mark).onPressed, isNull);

    await tester.tap(find.text('Something else'));
    await tester.pump();
    expect(tester.widget<FilledButton>(mark).onPressed, isNull);
    await tester.tap(find.text('Bathroom'));
    await tester.pump();
    await tester.tap(mark);
    await settle(tester);
    expect(find.textContaining('Saved on your phone'), findsOneWidget);

    final p = s.store.places.single;
    expect(p.place.kind, PlaceType.bathroom);
    // Down and to the right of the middle.
    expect(p.place.point.lat, lessThan(here.lat));
    expect(p.place.point.lon, greaterThan(here.lon));
    expect(Geo.distanceM(here, p.place.point), inInclusiveRange(20, 1000));

    await tester.tap(find.bySemanticsLabel('Place: Bathroom'));
    await settle(tester);
    expect(find.textContaining('#crew · '), findsOneWidget);
    expect(find.textContaining('Marked by you'), findsOneWidget);
    await tester.tap(find.text('Remove for everyone'));
    await settle(tester);
    expect(s.store.places, isEmpty);
    expect(find.bySemanticsLabel('Place: Bathroom'), findsNothing);
    await settle(tester); // the message before it goes first
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(s.store.places.single.place.id, p.place.id);
    expect(find.bySemanticsLabel('Place: Bathroom'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('Places: mark where I am, for the group I pick', (tester) async {
    final s = await openMap(tester, radar: true, rooms: ['#crew', '#family']);
    await tester.tap(find.byTooltip('Places'));
    await settle(tester);
    expect(find.textContaining('No places yet'), findsOneWidget);
    await tester.tap(find.text('Mark where I am'));
    await settle(tester);
    await tester.tap(find.text('#family'));
    await tester.tap(find.text('Parking'));
    await tester.enterText(find.byType(TextField).last, 'Row 12');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Mark it'));
    await settle(tester);
    final p = s.store.places.single;
    expect([p.groupName, p.place.name], ['#family', 'Row 12']);
    expect(Geo.distanceM(here, p.place.point), lessThan(1));
    await stopApp(tester, s);
  });

  testWidgets('the list: what is there, and what somebody removed', (
    tester,
  ) async {
    final s = await openMap(tester, radar: true);
    s.store
      ..applyPlace(_crew, place(1, by: 2, at: _now(), type: 2))
      ..applyPlace(_crew, place(2, by: 2, at: _now(), type: 3, there: false));
    await tester.pump();
    await tester.tap(find.byTooltip('Places'));
    await settle(tester);
    expect(find.text('Water'), findsOneWidget);
    expect(find.text('Removed lately'), findsOneWidget);
    expect(find.textContaining('Removed by Ada'), findsOneWidget);
    await tester.tap(find.text('Put back'));
    await settle(tester);
    expect(
      s.store.places.map((p) => p.place.label),
      unorderedEquals(['Water', 'Food']),
    );
    expect(find.text('Removed lately'), findsNothing);

    // Open one while somebody removes it.
    await tester.tap(find.text('Water'));
    await settle(tester);
    expect(find.textContaining('Marked by Ada'), findsOneWidget);
    s.store.applyPlace(
      _crew,
      s.store.place(_crew, 1)!.place.changed(here: false, by: 2, now: _now()),
    );
    await tester.pump();
    expect(find.textContaining('Removed by Ada'), findsOneWidget);
    expect(find.text('Put back'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('a full group: putting one back says why not', (tester) async {
    final s = await openMap(tester, radar: true);
    for (var i = 1; i <= maxPlaces; i++) {
      s.store.applyPlace(_crew, place(i, by: 2, at: _now()));
    }
    s.store.applyPlace(_crew, place(99, by: 2, at: _now(), there: false));
    await tester.pump();
    await tester.tap(find.byTooltip('Places'));
    await settle(tester);
    await tester.scrollUntilVisible(
      find.text('Put back'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Put back'));
    await settle(tester);
    expect(find.text('Removed lately'), findsNothing, reason: 'sheet closed');
    expect(find.textContaining('already has 30 places'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('no GPS and no places left: Places is still there', (
    tester,
  ) async {
    final s = await openMap(tester, gps: false);
    s.store.applyPlace(_crew, place(1, by: 2, at: _now(), there: false));
    await tester.pump();
    await tester.tap(find.byTooltip('Places'));
    await settle(tester);
    expect(find.text('Put back'), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('on the radar; Find leads there, also if it goes meanwhile', (
    tester,
  ) async {
    final s = await openMap(tester, radar: true);
    s.store.applyPlace(
      _crew,
      PlaceBody(
        id: 1,
        by: 2,
        at: _now(),
        latE7: here.latE7 + 9000, // about 100 m north
        lonE7: here.lonE7,
        type: PlaceType.firstAid.code,
        here: true,
        name: 'Red tent',
      ),
    );
    await tester.pump();
    final marker = find.bySemanticsLabel('Place: Red tent');
    final middle = tester.getCenter(find.byType(RadarView));
    expect(tester.getCenter(marker).dy, lessThan(middle.dy));
    expect(tester.getCenter(marker).dx, closeTo(middle.dx, 1));
    await tester.tap(marker);
    await settle(tester);
    expect(find.text('First aid · #crew · 100 m N'), findsOneWidget);
    await tester.tap(find.text('Find'));
    await settle(tester);
    expect(find.text('Find Red tent'), findsOneWidget);
    expect(find.text('100 m'), findsOneWidget);
    expect(find.text('First aid · #crew'), findsOneWidget);
    expect(find.textContaining('Updated'), findsNothing);

    s.store.applyPlace(
      _crew,
      s.store.place(_crew, 1)!.place.changed(here: false, by: 2, now: _now()),
    );
    await tester.pump();
    expect(find.textContaining('Removed by Ada'), findsOneWidget);
    expect(find.text('100 m'), findsOneWidget);
    expect(find.byTooltip('Message'), findsOneWidget);
    s.store.removeConversation(_crew);
    await tester.pump();
    expect(find.textContaining('You left the group'), findsOneWidget);
    expect(find.byTooltip('Message'), findsNothing);
    await stopApp(tester, s);
  });

  testWidgets('a meet-up: pick a time, see it on the map', (tester) async {
    final s = await openMap(tester, radar: true);
    await tester.tap(find.byTooltip('Places'));
    await settle(tester);
    await tester.tap(find.text('Mark where I am'));
    await settle(tester);
    await tester.tap(find.text('Meet-up'));
    await tester.pump();
    await tester.tap(find.text('Meet now'));
    await settle(tester);
    await tester.tap(find.text('OK')); // the next full hour
    await settle(tester);
    expect(find.textContaining('Meet at '), findsOneWidget);
    await tester.ensureVisible(find.text('Mark it'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Mark it'));
    await settle(tester);
    final p = s.store.places.single.place;
    final now = DateTime.now();
    expect(p.meetTime!.minute, 0);
    expect(
      p.meetTime!.difference(now),
      allOf(greaterThan(Duration.zero), lessThan(const Duration(hours: 2))),
    );
    // "Saved on your phone" covers the button for a moment.
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    await tester.tap(find.byTooltip('Places'));
    await settle(tester);
    expect(find.textContaining(p.meetText(now)!), findsWidgets);
    await stopApp(tester, s);
  });

  testWidgets('in no room yet: says what to do', (tester) async {
    final s = await openMap(tester, radar: true, rooms: []);
    await tester.tap(find.byTooltip('Places'));
    await settle(tester);
    await tester.tap(find.text('Mark where I am'));
    await settle(tester);
    expect(find.textContaining('Join or create a room first'), findsOneWidget);
    expect(find.text('Mark this spot'), findsNothing);
    await stopApp(tester, s);
  });
}
