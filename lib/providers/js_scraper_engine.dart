import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:js_interpreter/js_interpreter.dart';
import '../models/anime.dart';
import 'scraper_manifest.dart';

/// Response returned to JS scrapers from `host.httpGet` / `host.httpPost`.
class ScraperHttpResponse {
  final int status;
  final String body;
  final Map<String, String> headers;
  final String url;

  const ScraperHttpResponse({
    required this.status,
    required this.body,
    required this.headers,
    required this.url,
  });

  Map<String, dynamic> toMap() => {
    'status': status,
    'body': body,
    'headers': headers,
    'url': url,
  };
}

typedef ScraperHttpHandler =
    Future<ScraperHttpResponse> Function(
      String method,
      String url,
      Map<String, String> headers,
      String? body,
    );

/// Executes a remote JavaScript scraper bundle inside an isolated pure-Dart JS
/// interpreter with a minimal host bridge (`host.*`).
///
/// Every scraper script defines `globalThis.scraper` (or `module.exports`)
/// with three async functions:
/// - `search(query)` -> `[{ title, url, thumbnail?, japaneseTitle?, episodes?, type? }]`
/// - `getEpisodes(animeId)` -> `[{ number, url }]`
/// - `getStreamLink(animeId, episodeNumber, episodeId)` -> `{ url, referer?, userAgent?, subtitle?, subtitles?, malId? } | null`
class JsScraperEngine {
  final ScraperBundle bundle;
  final ScraperHttpHandler _httpHandler;

  JsScraperEngine(this.bundle, {ScraperHttpHandler? httpHandler})
    : _httpHandler = httpHandler ?? _defaultHttpHandler;

  bool isSupportedId(String animeId) => bundle.entry.isSupportedId(animeId);

  /// Evaluates [scriptSource] in a fresh sandbox and checks that it exports
  /// the required scraper interface (`search`, `getEpisodes`, `getStreamLink`).
  /// Throws a [FormatException] if invalid.
  static void validateScript(String scriptSource) {
    final interpreter = JSInterpreter();
    try {
      _installBridge(interpreter, _defaultHttpHandler);
      interpreter.eval(_hostPrelude);
      interpreter.eval(scriptSource);
      final ok = interpreter.eval('''
        (() => {
          const s = globalThis.scraper || (typeof module !== 'undefined' ? module.exports : null);
          return !!(
            s &&
            typeof s.search === 'function' &&
            typeof s.getEpisodes === 'function' &&
            typeof s.getStreamLink === 'function'
          );
        })()
      ''');
      if (!DartValueConverter.toDartBool(ok)) {
        throw const FormatException(
          'Scraper script must export search, getEpisodes, and getStreamLink',
        );
      }
    } catch (e) {
      if (e is FormatException) rethrow;
      throw FormatException('Invalid scraper script: ${_formatJsError(e)}');
    } finally {
      _disposeInterpreter(interpreter);
    }
  }

  Future<List<Anime>> search(String query) async {
    final decoded = await _invoke('search', [query]);
    if (decoded is! List) return const [];
    final results = <Anime>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final title = (item['title'] as String?)?.trim() ?? '';
      final url = (item['url'] as String?)?.trim() ?? '';
      if (title.isEmpty || url.isEmpty) continue;
      final thumbnail = (item['thumbnail'] as String?)?.trim();
      final japaneseTitle = (item['japaneseTitle'] as String?)?.trim();
      final type = (item['type'] as String?)?.trim();
      final rawEpisodes = item['episodes'];
      final episodes = rawEpisodes is num
          ? rawEpisodes.toInt()
          : rawEpisodes is String
          ? int.tryParse(rawEpisodes)
          : null;
      results.add(
        Anime(
          title: title,
          url: url,
          thumbnail: thumbnail == null || thumbnail.isEmpty ? null : thumbnail,
          japaneseTitle: japaneseTitle == null || japaneseTitle.isEmpty
              ? null
              : japaneseTitle,
          episodes: episodes,
          type: type == null || type.isEmpty ? null : type,
        ),
      );
    }
    return results;
  }

  Future<List<Episode>> getEpisodes(String animeId) async {
    final decoded = await _invoke('getEpisodes', [animeId]);
    if (decoded is! List) return const [];
    final episodes = <Episode>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final number = item['number']?.toString().trim() ?? '';
      final url = item['url']?.toString().trim() ?? '';
      if (number.isEmpty || url.isEmpty) continue;
      episodes.add(Episode(number: number, url: url));
    }
    return episodes;
  }

  Future<Map<String, String>?> getStreamLink(
    String animeId,
    String episodeNumber, {
    String? episodeId,
  }) async {
    final decoded = await _invoke('getStreamLink', [
      animeId,
      episodeNumber,
      episodeId,
    ]);
    if (decoded == null) return null;
    if (decoded is! Map) return null;

    final result = <String, String>{};
    for (final entry in decoded.entries) {
      final key = entry.key.toString();
      final value = entry.value;
      if (value == null) continue;
      if (key == 'subtitles' && value is List) {
        result[key] = jsonEncode(value);
      } else {
        result[key] = value.toString();
      }
    }
    if (result['url'] == null || result['url']!.isEmpty) return null;
    return result;
  }

  /// Runs one scraper method inside a fresh, isolated [JSInterpreter] so
  /// concurrent requests never share mutable VM state.
  Future<dynamic> _invoke(String method, List<dynamic> args) async {
    final interpreter = JSInterpreter();
    try {
      _installBridge(interpreter, _httpHandler);
      interpreter.eval(_hostPrelude);
      interpreter.eval(bundle.scriptSource);
      interpreter.setGlobal('__anigenMethod', method);
      interpreter.setGlobal('__anigenArgsJson', jsonEncode(args));

      final raw = await interpreter.evalAsync('''
        (async () => {
          const s = globalThis.scraper || (typeof module !== 'undefined' ? module.exports : null);
          if (!s || typeof s[__anigenMethod] !== 'function') {
            throw new Error('Scraper does not implement ' + __anigenMethod);
          }
          const args = JSON.parse(__anigenArgsJson);
          const result = await s[__anigenMethod](...args);
          return result === undefined ? 'null' : JSON.stringify(result);
        })()
      ''');

      final jsonStr = DartValueConverter.toDartValue(raw);
      if (jsonStr is! String || jsonStr.isEmpty) return null;
      return jsonDecode(jsonStr);
    } catch (e) {
      throw Exception(_formatJsError(e));
    } finally {
      _disposeInterpreter(interpreter);
    }
  }

  static void _disposeInterpreter(JSInterpreter interpreter) {
    interpreter.clearMessageSystem();
    JSInterpreter.channelFunctionsRegistered.remove(
      interpreter.getInterpreterInstanceId(),
    );
  }

  static String _formatJsError(Object error) {
    if (error is JSObject) {
      final message = error.getProperty('message');
      if (!message.isUndefined && message.toString().isNotEmpty) {
        return message.toString();
      }
      return error.toString();
    }
    if (error is JSValue) {
      return error.toString();
    }
    if (error is JSError) {
      return error.message;
    }
    return error.toString().replaceFirst('Exception: ', '');
  }

  static void _installBridge(
    JSInterpreter interpreter,
    ScraperHttpHandler httpHandler,
  ) {
    interpreter.onMessage('http', (dynamic rawArgs) async {
      final args = rawArgs is List ? rawArgs : [rawArgs];
      final req = args.first as Map;
      final method = (req['method'] as String? ?? 'GET').toUpperCase();
      final url = req['url'] as String;
      final rawHeaders = req['headers'];
      final headers = <String, String>{};
      if (rawHeaders is Map) {
        for (final entry in rawHeaders.entries) {
          if (entry.value != null) {
            headers[entry.key.toString()] = entry.value.toString();
          }
        }
      }
      final body = req['body'] as String?;
      final response = await httpHandler(method, url, headers, body);
      return response.toMap();
    });

    interpreter.onMessage('htmlSelect', (dynamic rawArgs) {
      final args = rawArgs as List;
      final markup = args[0]?.toString() ?? '';
      final selector = args[1]?.toString() ?? '';
      final doc = html_parser.parse(markup);
      return [
        for (final el in doc.querySelectorAll(selector)) _elementToMap(el),
      ];
    });

    interpreter.onMessage('htmlSelectOne', (dynamic rawArgs) {
      final args = rawArgs as List;
      final markup = args[0]?.toString() ?? '';
      final selector = args[1]?.toString() ?? '';
      final doc = html_parser.parse(markup);
      final el = doc.querySelector(selector);
      return el == null ? null : _elementToMap(el);
    });

    interpreter.onMessage('base64Decode', (dynamic rawArgs) {
      final input = (rawArgs as List).first?.toString() ?? '';
      return utf8.decode(base64.decode(base64.normalize(input.trim())));
    });

    interpreter.onMessage('base64Encode', (dynamic rawArgs) {
      final input = (rawArgs as List).first?.toString() ?? '';
      return base64.encode(utf8.encode(input));
    });

    interpreter.onMessage('base64DecodeBytes', (dynamic rawArgs) {
      final input = (rawArgs as List).first?.toString() ?? '';
      return base64.decode(base64.normalize(input.trim())).toList();
    });

    interpreter.onMessage('base64EncodeBytes', (dynamic rawArgs) {
      final rawBytes = (rawArgs as List).first as List;
      final bytes = [for (final b in rawBytes) (b as num).toInt() & 0xff];
      return base64.encode(bytes);
    });

    interpreter.onMessage('utf8Encode', (dynamic rawArgs) {
      final input = (rawArgs as List).first?.toString() ?? '';
      return utf8.encode(input).toList();
    });

    interpreter.onMessage('utf8Decode', (dynamic rawArgs) {
      final rawBytes = (rawArgs as List).first as List;
      final bytes = [for (final b in rawBytes) (b as num).toInt() & 0xff];
      return utf8.decode(bytes);
    });

    interpreter.onMessage('md5', (dynamic rawArgs) {
      final input = (rawArgs as List).first?.toString() ?? '';
      return crypto.md5.convert(utf8.encode(input)).toString();
    });

    interpreter.onMessage('sha256', (dynamic rawArgs) {
      final input = (rawArgs as List).first?.toString() ?? '';
      return crypto.sha256.convert(utf8.encode(input)).toString();
    });

    interpreter.onMessage('hmacSha256', (dynamic rawArgs) {
      final args = rawArgs as List;
      final key = args[0]?.toString() ?? '';
      final data = args[1]?.toString() ?? '';
      final hmac = crypto.Hmac(crypto.sha256, utf8.encode(key));
      return hmac.convert(utf8.encode(data)).toString();
    });

    interpreter.onMessage('urlEncode', (dynamic rawArgs) {
      final input = (rawArgs as List).first?.toString() ?? '';
      return Uri.encodeQueryComponent(input);
    });

    interpreter.onMessage('parseUrl', (dynamic rawArgs) {
      final input = (rawArgs as List).first?.toString() ?? '';
      final uri = Uri.parse(input);
      return {
        'scheme': uri.scheme,
        'host': uri.host,
        'port': uri.hasPort ? uri.port : null,
        'path': uri.path,
        'pathSegments': uri.pathSegments,
        'query': uri.query,
        'queryParameters': uri.queryParameters,
        'origin': uri.hasScheme && uri.host.isNotEmpty
            ? '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}'
            : '',
      };
    });
  }

  static Map<String, dynamic> _elementToMap(dom.Element el) => {
    'text': el.text,
    'html': el.innerHtml,
    'attrs': {
      for (final entry in el.attributes.entries)
        entry.key.toString(): entry.value,
    },
  };

  static Future<ScraperHttpResponse> _defaultHttpHandler(
    String method,
    String url,
    Map<String, String> headers,
    String? body,
  ) async {
    final uri = Uri.parse(url);
    final http.Response response;
    if (method == 'POST') {
      response = await http
          .post(uri, headers: headers, body: body)
          .timeout(const Duration(seconds: 15));
    } else {
      response = await http
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 15));
    }
    return ScraperHttpResponse(
      status: response.statusCode,
      body: response.body,
      headers: response.headers,
      url: response.request?.url.toString() ?? url,
    );
  }

  static const String _hostPrelude = '''
const host = {
  httpGet(url, headers) {
    return sendMessageAsync('http', {
      method: 'GET',
      url: String(url),
      headers: headers || {},
    });
  },
  httpPost(url, body, headers) {
    return sendMessageAsync('http', {
      method: 'POST',
      url: String(url),
      body: body == null ? null : String(body),
      headers: headers || {},
    });
  },
  htmlSelect(markup, selector) {
    return sendMessage('htmlSelect', String(markup || ''), String(selector));
  },
  htmlSelectOne(markup, selector) {
    return sendMessage('htmlSelectOne', String(markup || ''), String(selector));
  },
  base64Decode(value) {
    return sendMessage('base64Decode', String(value || ''));
  },
  base64Encode(value) {
    return sendMessage('base64Encode', String(value || ''));
  },
  base64DecodeBytes(value) {
    return sendMessage('base64DecodeBytes', String(value || ''));
  },
  base64EncodeBytes(bytes) {
    return sendMessage('base64EncodeBytes', bytes || []);
  },
  utf8Encode(value) {
    return sendMessage('utf8Encode', String(value || ''));
  },
  utf8Decode(bytes) {
    return sendMessage('utf8Decode', bytes || []);
  },
  md5(value) {
    return sendMessage('md5', String(value || ''));
  },
  sha256(value) {
    return sendMessage('sha256', String(value || ''));
  },
  hmacSha256(key, data) {
    return sendMessage('hmacSha256', String(key || ''), String(data || ''));
  },
  urlEncode(value) {
    return sendMessage('urlEncode', String(value || ''));
  },
  parseUrl(value) {
    return sendMessage('parseUrl', String(value || ''));
  },
};
globalThis.host = host;
''';
}
