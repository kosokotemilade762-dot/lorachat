import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../geo/geo.dart';

/// Whether the app may read the phone's position.
enum LocationAccess { granted, denied, deniedForever, serviceOff, unsupported }

/// Where the phone is. The real one wraps `geolocator`; tests use a fake.
abstract class PositionSource {
  Future<LocationAccess> requestAccess();
  Stream<GeoFix> watch();

  /// Opens the OS settings (after "don't ask again", or GPS switched off).
  Future<void> openSettings(LocationAccess why) async {}
}

/// The web preview draws live map tiles, so whoever serves them could see
/// where you look: it always uses the demo position instead of yours.
class NoPositionSource extends PositionSource {
  @override
  Future<LocationAccess> requestAccess() async => LocationAccess.unsupported;
  @override
  Stream<GeoFix> watch() => const Stream.empty();
}

class GeolocatorPositionSource extends PositionSource {
  @override
  Future<LocationAccess> requestAccess() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return LocationAccess.serviceOff;
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await Geolocator.requestPermission();
      }
      return switch (p) {
        LocationPermission.always ||
        LocationPermission.whileInUse => LocationAccess.granted,
        LocationPermission.deniedForever => LocationAccess.deniedForever,
        LocationPermission.unableToDetermine => LocationAccess.unsupported,
        LocationPermission.denied => LocationAccess.denied,
      };
    } catch (_) {
      return LocationAccess.unsupported;
    }
  }

  @override
  Stream<GeoFix> watch() =>
      Geolocator.getPositionStream(
        // Walking speed: a new fix every few metres is plenty, and saves battery.
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 2,
        ),
      ).map(
        (p) => GeoFix(
          GeoPoint(p.latitude, p.longitude),
          accuracyM: p.accuracy,
          at: p.timestamp,
        ),
      );

  @override
  Future<void> openSettings(LocationAccess why) async {
    try {
      if (why == LocationAccess.serviceOff) {
        await Geolocator.openLocationSettings();
      } else {
        await Geolocator.openAppSettings();
      }
    } catch (_) {}
  }
}

/// Compass heading in degrees clockwise from north (true north when the
/// phone knows it). Null stream = no compass (web preview, some phones).
abstract class HeadingSource {
  Stream<double>? watch({GeoPoint? near});
}

/// Our own tiny platform channel (DECISIONS #58): Android's rotation-vector
/// sensor + declination, iOS CLHeading. See MainActivity.kt / AppDelegate.swift.
class PlatformHeadingSource extends HeadingSource {
  static const _channel = EventChannel('lorachat/heading');

  @override
  Stream<double>? watch({GeoPoint? near}) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return null;
    }
    return _channel
        .receiveBroadcastStream(
          near == null ? null : {'lat': near.lat, 'lon': near.lon},
        )
        .map((e) => (e as num).toDouble());
  }
}

class NoHeadingSource extends HeadingSource {
  @override
  Stream<double>? watch({GeoPoint? near}) => null;
}
