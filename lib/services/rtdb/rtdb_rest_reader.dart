import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

import '../../firebase_options.dart';

/// Windows native GetValue creates temporary listeners that can trigger the
/// Firebase C++ "Listen() called twice for same QuerySpec" assertion during
/// polling, and native writes go to a local copy that syncs on its own
/// schedule. REST reads and writes go straight to the server with the same
/// signed-in user and database security rules the phones use.
class RtdbRestReader {
  RtdbRestReader({
    this.databaseUrl,
    Future<String?> Function(bool forceRefresh)? tokenProvider,
    http.Client Function()? clientFactory,
    this.timeout = const Duration(seconds: 30),
  }) : _tokenProvider = tokenProvider ?? _currentToken,
       _clientFactory = clientFactory ?? http.Client.new;

  final String? databaseUrl;
  final Future<String?> Function(bool) _tokenProvider;
  final http.Client Function() _clientFactory;
  final Duration timeout;

  static Future<String?> _currentToken(bool forceRefresh) async =>
      FirebaseAuth.instance.currentUser?.getIdToken(forceRefresh);

  /// Error code for a query on a child without an `.indexOn` rule.
  static const indexNotDefined = 'index-not-defined';

  Future<Object?> get(String path, {Map<String, String>? query}) =>
      _send('GET', path, query: query);

  /// `PUT` replaces [path] with [body], `PATCH` writes each key of [body]
  /// (which may be a child path) under it, and `DELETE` removes it.
  Future<void> write(String method, String path, [Object? body]) async {
    assert(const {'PUT', 'PATCH', 'DELETE'}.contains(method));
    await _send(method, path, body: body, query: const {'print': 'silent'});
  }

  Future<Object?> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
  }) async {
    final base = Uri.parse(
      databaseUrl ?? DefaultFirebaseOptions.currentPlatform.databaseURL!,
    );
    final cleanPath = path
        .split('/')
        .where((part) => part.isNotEmpty)
        .join('/');
    final client = _clientFactory();
    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        final token = await _tokenProvider(attempt > 0).timeout(timeout);
        final uri = base.replace(
          path: '/$cleanPath.json',
          queryParameters: {
            ...base.queryParameters,
            ...?query,
            if (token != null && token.isNotEmpty) 'auth': token,
          },
        );
        final request = http.Request(method, uri);
        if (body != null) {
          request.headers['Content-Type'] = 'application/json';
          request.body = jsonEncode(body);
        }
        final response = await client
            .send(request)
            .then(http.Response.fromStream)
            .timeout(timeout);
        if (response.statusCode == 401 && attempt == 0 && token != null) {
          continue;
        }
        if (response.statusCode == 400 &&
            response.body.contains('Index not defined')) {
          throw FirebaseException(
            plugin: 'firebase_database',
            code: indexNotDefined,
            message: 'Database query needs an .indexOn rule.',
          );
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          final verb = method == 'GET' ? 'read' : 'write';
          throw FirebaseException(
            plugin: 'firebase_database',
            code: response.statusCode == 401 || response.statusCode == 403
                ? 'permission-denied'
                : 'unavailable',
            message: 'Database $verb failed (HTTP ${response.statusCode}).',
          );
        }
        if (response.bodyBytes.isEmpty) return null;
        return jsonDecode(utf8.decode(response.bodyBytes));
      }
      throw StateError('Database authentication retry exhausted.');
    } on http.ClientException {
      // ClientException can contain the URL, including the user's ID token.
      throw FirebaseException(
        plugin: 'firebase_database',
        code: 'network-error',
        message: 'Unable to connect to the database.',
      );
    } finally {
      // Also cancels an outstanding HTTP request after a timeout.
      client.close();
    }
  }
}
