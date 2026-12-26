// Folders, polls, blocked people, thumbnails, map download and start-up error.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:lorachat/demo/demo_image.dart';
import 'package:lorachat/geo/geo.dart';
import 'package:lorachat/map/tile_store.dart';
import 'package:lorachat/media/image_shrink.dart';
import 'package:lorachat/ui/screens/map_screen.dart';
import 'package:lorachat/ui/screens/poll_sheet.dart';
import 'package:lorachat/ui/screens/startup_error.dart';
import 'package:lorachat/ui/screens/thread_screen.dart';
import 'package:lorachat/ui/screens/thumbnail_sheet.dart';
import 'package:provider/provider.dart';

import 'app_flow_test.dart' show settle;
import 'inbox_flow_test.dart' show startApp, stopApp;
import 'rooms_flow_test.dart' show usePhone;

/// A tile store whose downloads the test drives.
class FakeTiles extends Fake implements TileStore {
  final runs = <StreamController<TileProgress>>[];
  GeoPoint? center;

  @override
  Stream<TileProgress> download(GeoPoint center, {Object? client}) {
    this.center = center;
    runs.add(StreamController<TileProgress>());
    return runs.last.stream;
  }
}

/// Scrolls the settings list until [label] is in the middle of the screen,
/// clear of the floating tab bar.
Future<void> scrollTo(WidgetTester tester, String label) async {
  await tester.scrollUntilVisible(
    find.text(label),
    100,
    scrollable: find.byType(Scrollable).last,
  );
  await Scrollable.ensureVisible(
    tester.element(find.text(label)),
    alignment: 0.5,
  );
  await tester.pump();
}

FilledButton button(WidgetTester tester, String label) =>
    tester.widget(find.widgetWithText(FilledButton, label));

void main() {
  testWidgets('folders: add, tick a chat, rename, reorder, delete', (
    tester,
  ) async {
    usePhone(tester);
    final s = await startApp(tester);
    List<String> names() => [for (final f in s.store.folders) f.name];

    Future<void> add(String name) async {
      await tester.tap(find.text('New folder'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, name);
      await tester.tap(find.text('Add'));
      await settle(tester);
    }

    await tester.longPress(find.text('#crew'));
    await settle(tester);
    await tester.tap(find.text('Folders'));
    await settle(tester);
    expect(find.text('Folders for #crew'), findsOneWidget);
    await add('Friends');
    await add('Work');
    expect(names(), ['Friends', 'Work']);
    expect(s.store.folders.first.chats, ['room:#crew']);

    await tester.tap(find.widgetWithText(ListTile, 'Friends'));
    await tester.pump();
    expect(s.store.folders.first.chats, isEmpty);

    await tester.tap(find.byTooltip('Move Work up'));
    await tester.pump();
    expect(names(), ['Work', 'Friends']);

    await tester.tap(find.byTooltip('Rename Work'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, 'Crew');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(names(), ['Crew', 'Friends']);

    await tester.tap(find.byTooltip('Delete Crew'));
    await settle(tester);
    expect(find.textContaining('Your chats stay'), findsOneWidget);
    await tester.tap(find.text('Delete folder'));
    await settle(tester);
    expect(names(), ['Friends']);
    expect(s.store.conversation('room:#crew'), isNotNull);
    await stopApp(tester, s);
  });

  testWidgets('poll: needs a question and two different choices', (
    tester,
  ) async {
    usePhone(tester);
    final s = await startApp(tester);
    await tester.tap(find.text('#crew'));
    await settle(tester);
    // The composer only offers polls with a board, so open it directly.
    unawaited(
      showPollSheet(tester.element(find.byType(ThreadScreen)), 'room:#crew'),
    );
    await settle(tester);
    expect(button(tester, 'Send poll').onPressed, isNull);

    Finder field(String label) => find.widgetWithText(TextField, label);
    await tester.enterText(field('Question'), 'Where next?');
    await tester.enterText(field('Choice 1'), 'Gate A');
    await tester.pump();
    expect(button(tester, 'Send poll').onPressed, isNull);

    await tester.enterText(field('Choice 2'), 'Gate A');
    await tester.pump();
    await tester.tap(find.text('Send poll'));
    await tester.pump();
    expect(find.text('Two choices are the same'), findsOneWidget);

    await tester.tap(find.text('Add a choice'));
    await tester.pump();
    await tester.tap(find.text('Add a choice'));
    await tester.pump();
    expect(field('Choice 4'), findsOneWidget);
    expect(find.text('Add a choice'), findsNothing, reason: '4 at most');

    // No board: the poll stays open and says why it wasn't sent.
    await tester.enterText(field('Choice 2'), 'Gate B');
    await tester.pump();
    await tester.ensureVisible(find.text('Send poll'));
    await tester.tap(find.text('Send poll'));
    await settle(tester);
    expect(find.text('New poll'), findsOneWidget);
    expect(find.text('Connect a board to send'), findsWidgets);
    await stopApp(tester, s);
  });

  testWidgets('blocked people: unblock from Settings', (tester) async {
    usePhone(tester);
    final s = await startApp(tester);
    s.store.setBlocked(2, true);
    await tester.tap(find.text('Settings'));
    await settle(tester);
    await scrollTo(tester, 'Blocked people');
    expect(find.text('1 person'), findsOneWidget);
    await tester.tap(find.text('Blocked people'));
    await settle(tester);
    expect(find.text('Ada'), findsOneWidget);
    await tester.tap(find.text('Unblock'));
    await tester.pump();
    expect(s.store.isBlocked(2), isFalse);
    expect(find.text("You haven't blocked anyone"), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('thumbnail: shows what it costs before sending', (tester) async {
    usePhone(tester);
    final s = await startApp(tester);
    await tester.tap(find.text('Ada'));
    await settle(tester);
    final photo = Completer<Thumbnail?>();
    unawaited(
      Navigator.of(tester.element(find.byType(ThreadScreen))).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: ThumbnailSheet(conversationId: 'dm:2', make: photo.future),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('Making a thumbnail…'), findsOneWidget);
    photo.complete(
      Thumbnail(
        bytes: demoThumbnail,
        width: demoThumbnailWidth,
        height: demoThumbnailHeight,
      ),
    );
    await settle(tester);
    expect(find.textContaining('packets'), findsOneWidget);
    expect(find.text('Send thumbnail'), findsOneWidget);

    // No board: back in the chat, with the reason.
    await tester.tap(find.text('Send thumbnail'));
    await settle(tester);
    expect(find.byType(ThumbnailSheet), findsNothing);
    expect(find.byType(SnackBar), findsOneWidget);
    await stopApp(tester, s);
  });

  testWidgets('thumbnail: a photo that stays too big is explained', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ThumbnailSheet(conversationId: 'dm:2', make: Future.value()),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining("can't be made small enough"), findsOneWidget);
    expect(find.text('Send thumbnail'), findsNothing);
  });

  testWidgets('map download: progress, gaps, retry, done', (tester) async {
    final tiles = FakeTiles();
    await tester.pumpWidget(
      Provider<TileStore>.value(
        value: tiles,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showDownloadAreaSheet(context, const LatLng(33.8, -117.9)),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    expect(tiles.runs, isEmpty, reason: 'nothing before the tap');

    Future<void> report(TileProgress p) async {
      tiles.runs.last.add(p);
      await tester.pump();
      await tester.pump();
    }

    await tester.tap(find.text('Download'));
    await tester.pump();
    expect(tiles.center!.lat, 33.8);
    await report(const TileProgress(4, 10));
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Saving 4 of 10…'), findsOneWidget);
    await report(const TileProgress(10, 10, failed: 3));
    expect(find.textContaining('Saved 7 of 10 tiles'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(tiles.runs, hasLength(2));
    await report(const TileProgress(10, 10));
    expect(find.text('Saved. This area now works offline.'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    await tester.tap(find.text('Close'));
    await settle(tester);
    expect(find.text('Save this area for offline use'), findsNothing);
  });

  testWidgets('start-up error: retries once per tap and shows the error', (
    tester,
  ) async {
    var tries = 0;
    final done = Completer<void>();
    await tester.pumpWidget(
      StartupErrorApp(
        error: 'keystore locked',
        onRetry: () {
          tries++;
          return done.future;
        },
      ),
    );
    expect(find.text('keystore locked'), findsOneWidget);
    expect(find.textContaining('Nothing was deleted'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.tap(find.text('Trying…'));
    expect(tries, 1);
    done.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Try again'), findsOneWidget);
  });
}
