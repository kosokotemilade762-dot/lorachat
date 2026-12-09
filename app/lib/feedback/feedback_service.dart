import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../storage/chat_repository.dart';

/// What the note is about.
enum FeedbackKind { like, dislike, idea, bug }

/// One note for the owner. Only what the user typed plus version numbers;
/// never the nickname, location, messages or keys (DECISIONS #76).
class FeedbackNote {
  const FeedbackNote({
    required this.id,
    required this.kind,
    required this.text,
    required this.contact,
    required this.app,
    required this.firmware,
    required this.platform,
    required this.created,
  });

  final String id;
  final FeedbackKind kind;
  final String text;
  final String contact;
  final String app;
  final String firmware;
  final String platform;
  final DateTime created;

  Map<String, Object> toJson() => {
    'id': id,
    'kind': kind.name,
    'text': text,
    'contact': contact,
    'app': app,
    'firmware': firmware,
    'platform': platform,
    'created': created.toUtc().toIso8601String(),
  };

  static FeedbackNote fromJson(Map<String, dynamic> j) => FeedbackNote(
    id: j['id'] as String,
    kind: FeedbackKind.values.firstWhere(
      (k) => k.name == j['kind'],
      orElse: () => FeedbackKind.idea,
    ),
    text: j['text'] as String,
    contact: (j['contact'] as String?) ?? '',
    app: (j['app'] as String?) ?? '',
    firmware: (j['firmware'] as String?) ?? '',
    platform: (j['platform'] as String?) ?? '',
    created: DateTime.parse(j['created'] as String),
  );
}

/// Sends one note's JSON body; returns the HTTP status (throws when offline).
typedef FeedbackPost = Future<int> Function(Uri url, String body);

/// Keeps feedback on the phone until it reaches the owner's Google Sheet.
///
/// At a concert there is usually no internet, so a note is saved first and
/// sent when a try succeeds: right away, when the app comes back to the
/// foreground, and every [retryEvery] while it runs.
class FeedbackService extends ChangeNotifier {
  FeedbackService({
    required this.repo,
    Map<String, String> saved = const {},
    String? endpoint,
    String? token,
    FeedbackPost? post,
    DateTime Function()? now,
    Random? random,
  }) : endpoint = endpoint ?? const String.fromEnvironment('FEEDBACK_URL'),
       token = token ?? const String.fromEnvironment('FEEDBACK_TOKEN'),
       _post = post ?? _httpPost,
       _now = now ?? DateTime.now,
       _random = random ?? Random.secure() {
    final raw = saved[settingKey];
    if (raw != null && raw.isNotEmpty) {
      try {
        _pending.addAll(
          (jsonDecode(raw) as List).map(
            (e) => FeedbackNote.fromJson(e as Map<String, dynamic>),
          ),
        );
      } on FormatException {
        // A broken queue is dropped rather than stopping the app.
      }
    }
  }

  static const settingKey = 'feedback_queue';
  static const maxText = 1000;
  static const maxContact = 100;

  /// Notes kept while offline; the oldest go first past this.
  static const maxPending = 20;
  static const retryEvery = Duration(minutes: 10);
  static const sendTimeout = Duration(seconds: 20);

  final ChatRepository repo;

  /// Google Apps Script web-app URL, from the build (`--dart-define`).
  final String endpoint;

  /// Shared word the script checks, so random posts are ignored.
  final String token;

  final FeedbackPost _post;
  final DateTime Function() _now;
  final Random _random;
  final List<FeedbackNote> _pending = [];
  bool _sending = false;
  Timer? _timer;

  /// False in builds made without `FEEDBACK_URL`: notes are only saved.
  bool get configured => endpoint.isNotEmpty;
  int get pendingCount => _pending.length;

  /// Saves the note and tries to send everything waiting. Returns true when
  /// this note reached the sheet.
  Future<bool> submit({
    required FeedbackKind kind,
    required String text,
    String contact = '',
    required String app,
    String firmware = '',
    required String platform,
  }) async {
    final note = FeedbackNote(
      id: _newId(),
      kind: kind,
      text: _cut(text.trim(), maxText),
      contact: _cut(contact.trim(), maxContact),
      app: app,
      firmware: firmware,
      platform: platform,
      created: _now(),
    );
    _pending.add(note);
    while (_pending.length > maxPending) {
      _pending.removeAt(0);
    }
    await _save();
    notifyListeners();
    await flush();
    return !_pending.contains(note);
  }

  /// Sends waiting notes in order; stops at the first failure.
  Future<void> flush() async {
    if (!configured || _sending || _pending.isEmpty) return;
    _sending = true;
    try {
      final url = Uri.parse(endpoint);
      while (_pending.isNotEmpty) {
        final note = _pending.first;
        final body = jsonEncode({...note.toJson(), 'token': token});
        int status;
        try {
          status = await _post(url, body).timeout(sendTimeout);
        } catch (_) {
          break; // offline or slow: try again later
        }
        // Apps Script answers a POST with a redirect (302) once it has run.
        if (status >= 400) break;
        _pending.removeAt(0);
        await _save();
        notifyListeners();
      }
    } finally {
      _sending = false;
    }
  }

  /// Retries on a timer while the app runs.
  void start() {
    _timer ??= Timer.periodic(retryEvery, (_) => flush());
    unawaited(flush());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _save() => repo.setSetting(
    settingKey,
    jsonEncode(_pending.map((n) => n.toJson()).toList()),
  );

  String _newId() => List.generate(
    12,
    (_) => _random.nextInt(16).toRadixString(16),
  ).join();

  static String _cut(String s, int max) =>
      s.runes.length <= max ? s : String.fromCharCodes(s.runes.take(max));

  static Future<int> _httpPost(Uri url, String body) async {
    // text/plain keeps the web preview's request "simple" (no CORS preflight).
    final r = await http.post(
      url,
      headers: {'Content-Type': 'text/plain; charset=utf-8'},
      body: body,
    );
    return r.statusCode;
  }
}
