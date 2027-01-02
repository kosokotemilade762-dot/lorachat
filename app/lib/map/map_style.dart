import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;

/// How the map looks (DECISIONS #96). The saved tiles hold shapes and names,
/// not pictures, so the app draws them itself: one file works in dark and
/// light mode and stays sharp at every zoom.
///
/// The layer names (`water`, `transportation`, …) are the OpenMapTiles
/// schema that OpenFreeMap serves. No icons or fonts are downloaded.
abstract final class MapStyle {
  static const source = 'openmaptiles';

  static final vt.Theme dark = _read(_darkColors);
  static final vt.Theme light = _read(_lightColors);

  static vt.Theme of({required bool isDark}) => isDark ? dark : light;

  static vt.Theme _read(_MapColors c) =>
      const vt.ThemeReader().read(_styleJson(c));

  /// The style documents, for the tests.
  static Map<String, Object?> get darkJson => _styleJson(_darkColors);
  static Map<String, Object?> get lightJson => _styleJson(_lightColors);

  static const _darkColors = _MapColors(
    name: 'lorachat-dark',
    land: '#0D1116',
    built: '#12181F',
    green: '#14261E',
    sand: '#242219',
    water: '#15324A',
    building: '#1E2731',
    buildingEdge: '#2B3743',
    roadEdge: '#0D1116',
    path: '#4A5866',
    minor: '#34414E',
    major: '#465665',
    motorway: '#5D6B70',
    rail: '#3A444F',
    border: '#5B6875',
    text: '#B4C0CB',
    waterText: '#6FA6CC',
    halo: '#0D1116',
  );

  static const _lightColors = _MapColors(
    name: 'lorachat-light',
    land: '#F1F4F1',
    built: '#EAEDEB',
    green: '#CFE6CB',
    sand: '#F0E8CC',
    water: '#A8D2E8',
    building: '#DADFDF',
    buildingEdge: '#C3CACB',
    roadEdge: '#C2CACC',
    path: '#A39B8C',
    minor: '#FFFFFF',
    major: '#FFF1C4',
    motorway: '#FFD98F',
    rail: '#A9B0B4',
    border: '#8E979C',
    text: '#333D45',
    waterText: '#34708F',
    halo: '#FFFFFF',
  );

  static Map<String, Object?> _styleJson(_MapColors c) {
    Object among(List<String> classes) => [
      'match',
      ['get', 'class'],
      classes,
      true,
      false,
    ];
    // Widths grow with the zoom: [zoom, width, zoom, width].
    Object grow(double z0, double w0, double z1, double w1) => [
      'interpolate',
      ['exponential', 1.5],
      ['zoom'],
      z0,
      w0,
      z1,
      w1,
    ];
    const name = [
      'coalesce',
      ['get', 'name:latin'],
      ['get', 'name'],
    ];

    Map<String, Object?> fill(
      String id,
      String layer,
      String color, {
      Object? filter,
      double? minZoom,
      String? edge,
    }) => {
      'id': id,
      'type': 'fill',
      'source': source,
      'source-layer': layer,
      'minzoom': ?minZoom,
      'filter': ?filter,
      'paint': {'fill-color': color, 'fill-outline-color': ?edge},
    };

    Map<String, Object?> line(
      String id,
      String layer,
      String color,
      Object width, {
      Object? filter,
      double? minZoom,
      List<double>? dash,
    }) => {
      'id': id,
      'type': 'line',
      'source': source,
      'source-layer': layer,
      'minzoom': ?minZoom,
      'filter': ?filter,
      'layout': {'line-cap': dash == null ? 'round' : 'butt', 'line-join': 'round'},
      'paint': {
        'line-color': color,
        'line-width': width,
        'line-dasharray': ?dash,
      },
    };

    Map<String, Object?> label(
      String id,
      String layer,
      Object size, {
      Object? filter,
      double? minZoom,
      double? maxZoom,
      bool alongLine = false,
      String? color,
    }) => {
      'id': id,
      'type': 'symbol',
      'source': source,
      'source-layer': layer,
      'minzoom': ?minZoom,
      'maxzoom': ?maxZoom,
      'filter': ?filter,
      'layout': {
        'text-field': name,
        'text-size': size,
        'text-max-width': 8,
        if (alongLine) 'symbol-placement': 'line',
      },
      'paint': {
        'text-color': color ?? c.text,
        'text-halo-color': c.halo,
        'text-halo-width': 1.4,
      },
    };

    const minorRoads = ['minor', 'raceway', 'busway'];
    const majorRoads = ['trunk', 'primary', 'secondary', 'tertiary'];
    return {
      'version': 8,
      'name': c.name,
      'sources': {
        source: {'type': 'vector'},
      },
      'layers': [
        {
          'id': 'background',
          'type': 'background',
          'paint': {'background-color': c.land},
        },
        fill(
          'built',
          'landuse',
          c.built,
          filter: among([
            'residential',
            'suburb',
            'neighbourhood',
            'commercial',
            'industrial',
            'retail',
          ]),
        ),
        fill('green', 'landcover', c.green, filter: among(['wood', 'grass'])),
        fill('sand', 'landcover', c.sand, filter: among(['sand'])),
        fill('park', 'park', c.green),
        fill(
          'pitch',
          'landuse',
          c.green,
          filter: among(['pitch', 'playground', 'stadium', 'cemetery']),
        ),
        fill('water', 'water', c.water),
        line('stream', 'waterway', c.water, grow(10, 0.8, 18, 8)),
        fill('runway', 'aeroway', c.building, minZoom: 11),
        fill(
          'building',
          'building',
          c.building,
          minZoom: 13,
          edge: c.buildingEdge,
        ),
        fill('plaza', 'transportation', c.minor, filter: among(['pier', 'path'])),
        line(
          'rail',
          'transportation',
          c.rail,
          grow(12, 0.8, 18, 3),
          minZoom: 11,
          filter: among(['rail', 'transit']),
        ),
        line(
          'path',
          'transportation',
          c.path,
          grow(14, 1, 18, 3),
          minZoom: 13,
          dash: const [2, 1.5],
          filter: among(['path', 'pedestrian']),
        ),
        // Driveways and parking lanes: thin, or a car park hides the rest.
        line(
          'service',
          'transportation',
          c.path,
          grow(14, 0.4, 18, 4),
          minZoom: 13,
          filter: among(['service', 'track']),
        ),
        line(
          'minor-edge',
          'transportation',
          c.roadEdge,
          grow(13, 1.4, 18, 17),
          minZoom: 13,
          filter: among(minorRoads),
        ),
        line(
          'major-edge',
          'transportation',
          c.roadEdge,
          grow(9, 1.4, 18, 25),
          minZoom: 9,
          filter: among(majorRoads),
        ),
        line(
          'motorway-edge',
          'transportation',
          c.roadEdge,
          grow(6, 1.4, 18, 30),
          minZoom: 6,
          filter: among(['motorway']),
        ),
        line(
          'minor',
          'transportation',
          c.minor,
          grow(12, 0.6, 18, 14),
          minZoom: 12,
          filter: among(minorRoads),
        ),
        line(
          'major',
          'transportation',
          c.major,
          grow(8, 0.6, 18, 21),
          minZoom: 7,
          filter: among(majorRoads),
        ),
        line(
          'motorway',
          'transportation',
          c.motorway,
          grow(5, 0.6, 18, 25),
          minZoom: 5,
          filter: among(['motorway']),
        ),
        line(
          'border',
          'boundary',
          c.border,
          grow(3, 0.6, 12, 2),
          dash: const [3, 2],
          filter: const [
            '<=',
            ['get', 'admin_level'],
            4,
          ],
        ),
        label(
          'water-name',
          'water_name',
          12,
          color: c.waterText,
          filter: const [
            '==',
            ['geometry-type'],
            'Point',
          ],
        ),
        // Places to meet: gates, stages, food, toilets, stations.
        label(
          'poi-main',
          'poi',
          11,
          minZoom: 14,
          filter: const [
            '<=',
            ['get', 'rank'],
            7,
          ],
        ),
        label(
          'poi',
          'poi',
          11,
          minZoom: 16,
          filter: const [
            '>',
            ['get', 'rank'],
            7,
          ],
        ),
        label(
          'road-name',
          'transportation_name',
          12,
          minZoom: 13,
          alongLine: true,
        ),
        label(
          'place-small',
          'place',
          12,
          minZoom: 10,
          filter: among(['village', 'suburb', 'neighbourhood', 'quarter']),
        ),
        label(
          'place',
          'place',
          const [
            'interpolate',
            ['linear'],
            ['zoom'],
            5,
            12,
            13,
            17,
          ],
          maxZoom: 15,
          filter: among(['city', 'town']),
        ),
        label(
          'country',
          'place',
          13,
          maxZoom: 6,
          filter: among(['country']),
        ),
      ],
    };
  }
}

class _MapColors {
  const _MapColors({
    required this.name,
    required this.land,
    required this.built,
    required this.green,
    required this.sand,
    required this.water,
    required this.building,
    required this.buildingEdge,
    required this.roadEdge,
    required this.path,
    required this.minor,
    required this.major,
    required this.motorway,
    required this.rail,
    required this.border,
    required this.text,
    required this.waterText,
    required this.halo,
  });
  final String name;
  final String land;
  final String built;
  final String green;
  final String sand;
  final String water;
  final String building;
  final String buildingEdge;
  final String roadEdge;
  final String path;
  final String minor;
  final String major;
  final String motorway;
  final String rail;
  final String border;
  final String text;
  final String waterText;
  final String halo;
}
