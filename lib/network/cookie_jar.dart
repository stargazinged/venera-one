import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/sqlite.dart';

class CookieJarSql {
  late Database _db;

  @visibleForTesting
  Database get database => _db;

  void checkpoint() => checkpointSqliteDatabase(_db);

  final String path;

  CookieJarSql(this.path){
    init();
  }

  void init() {
    _db = sqlite3.open(path);
    configureSqliteDatabase(_db);
    _db.execute('''
      CREATE TABLE IF NOT EXISTS cookies (
        name TEXT NOT NULL,
        value TEXT NOT NULL,
        domain TEXT NOT NULL,
        path TEXT,
        expires INTEGER,
        secure INTEGER,
        httpOnly INTEGER,
        PRIMARY KEY (name, domain, path)
      );
    ''');
    _db.execute('''
      CREATE INDEX IF NOT EXISTS idx_cookies_domain ON cookies (domain);
    ''');
  }

  void saveFromResponse(Uri uri, List<Cookie> cookies) {
    if (cookies.isEmpty) {
      return;
    }
    var current = loadForRequest(uri);
    runInSqliteTransaction(_db, () {
      for (var cookie in cookies) {
        var currentCookie = current.firstWhereOrNull((element) =>
            element.name == cookie.name &&
            (cookie.path == null || cookie.path!.startsWith(element.path!)));
        if (currentCookie != null) {
          cookie.domain = currentCookie.domain;
        }
        _db.execute('''
          INSERT OR REPLACE INTO cookies (name, value, domain, path, expires, secure, httpOnly)
          VALUES (?, ?, ?, ?, ?, ?, ?);
        ''', [
          cookie.name,
          cookie.value,
          cookie.domain ?? uri.host,
          cookie.path ?? "/",
          cookie.expires?.millisecondsSinceEpoch,
          cookie.secure ? 1 : 0,
          cookie.httpOnly ? 1 : 0
        ]);
      }
    });
  }

  List<Cookie> _loadWithDomains(List<String> domains) {
    if (domains.isEmpty) {
      return [];
    }
    final placeholders = List.filled(domains.length, '?').join(', ');
    var rows = _db.select('''
      SELECT name, value, domain, path, expires, secure, httpOnly
      FROM cookies
      WHERE domain IN ($placeholders);
    ''', domains);

    return rows
        .map((row) => Cookie(
              row["name"] as String,
              row["value"] as String,
            )
              ..domain = row["domain"] as String
              ..path = row["path"] as String
              ..expires = row["expires"] == null
                  ? null
                  : DateTime.fromMillisecondsSinceEpoch(row["expires"] as int)
              ..secure = row["secure"] == 1
              ..httpOnly = row["httpOnly"] == 1)
        .toList();
  }

  List<String> _getAcceptedDomains(String host) {
    var acceptedDomains = <String>[host];
    var hostParts = host.split(".");
    for (var i = 0; i < hostParts.length - 1; i++) {
      acceptedDomains.add(".${hostParts.sublist(i).join(".")}");
    }
    return acceptedDomains;
  }

  List<Cookie> loadForRequest(Uri uri) {
    // if uri.host is example.example.com, acceptedDomains will be [".example.example.com", ".example.com", "example.com"]
    var acceptedDomains = _getAcceptedDomains(uri.host);
    var cookies = _loadWithDomains(acceptedDomains);

    // check expires
    final now = DateTime.now();
    final expired = <Cookie>[];
    final valid = <Cookie>[];
    for (var cookie in cookies) {
      if (cookie.expires != null && cookie.expires!.isBefore(now)) {
        expired.add(cookie);
      } else if (_checkPathMatch(uri, cookie.path)) {
        valid.add(cookie);
      }
    }
    if (expired.isNotEmpty) {
      runInSqliteTransaction(_db, () {
        for (var cookie in expired) {
          _db.execute('''
            DELETE FROM cookies
            WHERE name = ? AND domain = ? AND path = ?;
          ''', [cookie.name, cookie.domain, cookie.path]);
        }
      });
    }

    return valid;
  }

  bool _checkPathMatch(Uri uri, String? cookiePath) {
    if (cookiePath == null) {
      return true;
    }

    if (cookiePath == uri.path) {
      return true;
    }

    if (cookiePath == "/") {
      return true;
    }

    if (cookiePath.endsWith("/")) {
      return uri.path.startsWith(cookiePath);
    }

    return uri.path.startsWith(cookiePath);
  }

  void saveFromResponseCookieHeader(Uri uri, List<String> cookieHeader) {
    if (cookieHeader.isEmpty) {
      return;
    }
    var cookies = <Cookie>[];
    for (var header in cookieHeader) {
      try{
        var cookie = Cookie.fromSetCookieValue(header);
        cookies.add(cookie);
      }
      catch(_) {
        Log.warning("Network", "Invalid cookie header: $header");
        continue;
      }
    }
    saveFromResponse(uri, cookies);
  }

  String loadForRequestCookieHeader(Uri uri) {
    var cookies = loadForRequest(uri);
    var map = <String, Cookie>{};
    for (var cookie in cookies) {
      if(map.containsKey(cookie.name)) {
        if(cookie.domain![0] != '.' && map[cookie.name]!.domain![0] == '.') {
          map[cookie.name] = cookie;
        } else if(cookie.domain!.length > map[cookie.name]!.domain!.length) {
          map[cookie.name] = cookie;
        }
      } else {
        map[cookie.name] = cookie;
      }
    }
    return map.entries.map((cookie) => "${cookie.value.name}=${cookie.value.value}").join("; ");
  }

  void delete(Uri uri, String name) {
    var acceptedDomains = _getAcceptedDomains(uri.host);
    if (acceptedDomains.isEmpty) {
      return;
    }
    final placeholders = List.filled(acceptedDomains.length, '?').join(', ');
    _db.execute('''
      DELETE FROM cookies
      WHERE name = ? AND domain IN ($placeholders) AND path = ?;
    ''', [name, ...acceptedDomains, uri.path]);
  }

  void deleteUri(Uri uri) {
    var acceptedDomains = _getAcceptedDomains(uri.host);
    if (acceptedDomains.isEmpty) {
      return;
    }
    final placeholders = List.filled(acceptedDomains.length, '?').join(', ');
    _db.execute('''
      DELETE FROM cookies
      WHERE domain IN ($placeholders);
    ''', acceptedDomains);
  }

  void deleteAll() {
    _db.execute('''
      DELETE FROM cookies;
    ''');
  }

  void dispose() {
    _db.dispose();
  }
}

class SingleInstanceCookieJar extends CookieJarSql {
  factory SingleInstanceCookieJar(String path) =>
      instance ??= SingleInstanceCookieJar._create(path);

  SingleInstanceCookieJar._create(super.path);

  static SingleInstanceCookieJar? instance;

  static Future<SingleInstanceCookieJar> createInstance() async {
    if (instance != null) {
      return instance!;
    }
    var dataPath = (await getApplicationSupportDirectory()).path;
    instance = SingleInstanceCookieJar("$dataPath/cookie.db");
    return instance!;
  }
}

class CookieManagerSql extends Interceptor {
  final CookieJarSql cookieJar;

  CookieManagerSql(this.cookieJar);

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    var cookies = cookieJar.loadForRequestCookieHeader(options.uri);
    if (cookies.isNotEmpty) {
      if(options.headers["cookie"] != null) {
        cookies = "${options.headers["cookie"]}; $cookies";
      }
      options.headers["cookie"] = cookies;
    }
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    cookieJar.saveFromResponseCookieHeader(
        response.requestOptions.uri, response.headers["set-cookie"] ?? []);
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    handler.next(err);
  }
}
