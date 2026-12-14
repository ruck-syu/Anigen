import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpClient, HttpOverrides;
import 'dart:isolate';

import 'package:crypto/crypto.dart' as crypto;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' show IOClient;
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

typedef _HttpRequest = ({
  String method,
  String url,
  Map<String, String> headers,
  String? body,
  SendPort replyTo,
});

/// Executes a remote JavaScript scraper bundle inside an isolated pure-Dart JS
/// interpreter with a minimal host bridge (`host.*`).
///
/// Every scraper script defines `globalThis.scraper` (or `module.exports`)
/// with three async functions:
/// - `search(query)` -> `[{ title, url, thumbnail?, japaneseTitle?, episodes?, type? }]`
/// - `getEpisodes(animeId)` -> `[{ number, url }]`
/// - `getStreamLink(animeId, episodeNumber, episodeId, audio?)` -> `{ url, referer?, userAgent?, subtitle?, subtitles?, malId?, availableAudio?, defaultAudio?, skips? } | null`
class JsScraperEngine {
  static const _supportsIsolates = bool.fromEnvironment('dart.library.io');
  static const defaultInvokeTimeout = Duration(seconds: 90);
  static final _whitespace = RegExp(r'\s+');
  // Keep idle connections shorter than common 5s server keep-alive timeouts
  // so pooled requests don't race a server-side close.
  static final http.Client _httpClient = _supportsIsolates
      ? IOClient(HttpClient()..idleTimeout = const Duration(seconds: 4))
      : http.Client();

  final ScraperBundle bundle;
  final ScraperHttpHandler _httpHandler;
  final Duration _invokeTimeout;

  JsScraperEngine(
    this.bundle, {
    ScraperHttpHandler? httpHandler,
    Duration invokeTimeout = defaultInvokeTimeout,
  }) : _httpHandler = httpHandler ?? _defaultHttpHandler,
       _invokeTimeout = invokeTimeout;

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
    String? audio,
  }) async {
    final decoded = await _invoke('getStreamLink', [
      animeId,
      episodeNumber,
      episodeId,
      if (audio != null) audio,
    ]);
    if (decoded == null) return null;
    if (decoded is! Map) return null;

    final result = <String, String>{};
    for (final entry in decoded.entries) {
      final key = entry.key.toString();
      final value = entry.value;
      if (value == null) continue;
      if (value is List &&
          const {'subtitles', 'availableAudio', 'skips'}.contains(key)) {
        result[key] = jsonEncode(value);
      } else {
        result[key] = value.toString();
      }
    }
    if (result['url'] == null || result['url']!.isEmpty) return null;
    return result;
  }

  /// Runs the interpreter on a worker while HTTP stays in the caller's zone.
  Future<Object?> _invoke(String method, List<dynamic> args) async {
    if (!_supportsIsolates) {
      return _evaluate(bundle.scriptSource, method, args, _httpHandler).timeout(
        _invokeTimeout,
        onTimeout: () => throw Exception('Scraper timed out'),
      );
    }
    final messages = ReceivePort();
    final result = Completer<Object?>();
    StreamSubscription<dynamic>? subscription;
    Timer? timer;
    Isolate? worker;
    try {
      subscription = messages.listen(
        (message) {
          switch (message) {
            case _HttpRequest request:
              if (!result.isCompleted) unawaited(_handleHttpRequest(request));
            case (value: final value):
              if (!result.isCompleted) result.complete(value);
            case (error: final String error):
              if (!result.isCompleted) result.completeError(Exception(error));
            case [final String error, _]:
              if (!result.isCompleted) {
                result.completeError(Exception(_formatJsError(error)));
              }
            default:
              if (!result.isCompleted) {
                result.completeError(
                  Exception('Scraper isolate exited without a result'),
                );
              }
          }
        },
        onDone: () {
          if (!result.isCompleted) {
            result.completeError(
              Exception('Scraper isolate exited without a result'),
            );
          }
        },
      );
      timer = Timer(_invokeTimeout, () {
        if (!result.isCompleted) {
          result.completeError(Exception('Scraper timed out'));
        }
      });
      worker = await Isolate.spawn(
        _invokeInWorker,
        (
          scriptSource: bundle.scriptSource,
          method: method,
          args: args,
          replyTo: messages.sendPort,
        ),
        onError: messages.sendPort,
        onExit: messages.sendPort,
        debugName: 'scraper:$method',
      );
      return await result.future;
    } on IsolateSpawnException catch (e) {
      throw Exception(_formatJsError(e));
    } finally {
      timer?.cancel();
      await subscription?.cancel();
      messages.close();
      worker?.kill(priority: Isolate.immediate);
    }
  }

  Future<void> _handleHttpRequest(_HttpRequest request) async {
    final (:method, :url, :headers, :body, :replyTo) = request;
    try {
      final response = await _httpHandler(method, url, headers, body);
      replyTo.send(
        ScraperHttpResponse(
          status: response.status,
          body: response.body,
          headers: Map.of(response.headers),
          url: response.url,
        ),
      );
    } catch (error, stackTrace) {
      // Match the interpreter's message bridge, including custom JSErrors.
      replyTo.send(
        error is JSError
            ? error.message
            : 'Error in onMessage callback for channel "http": $error\n$stackTrace',
      );
    }
  }

  static Future<void> _invokeInWorker(
    ({String scriptSource, String method, List<dynamic> args, SendPort replyTo})
    invocation,
  ) async {
    final (:scriptSource, :method, :args, :replyTo) = invocation;
    final Object result;
    try {
      final value = await _evaluate(scriptSource, method, args, (
        method,
        url,
        headers,
        body,
      ) async {
        final response = ReceivePort();
        try {
          replyTo.send((
            method: method,
            url: url,
            headers: headers,
            body: body,
            replyTo: response.sendPort,
          ));
          final message = await response.first;
          if (message is ScraperHttpResponse) return message;
          throw JSError(message as String);
        } finally {
          response.close();
        }
      });
      result = (value: value);
    } catch (e) {
      Isolate.exit(replyTo, (error: _formatJsError(e)));
    }
    // Transfer the decoded result and stop any remaining JS timers or requests.
    Isolate.exit(replyTo, result);
  }

  static Future<Object?> _evaluate(
    String scriptSource,
    String method,
    List<dynamic> args,
    ScraperHttpHandler httpHandler,
  ) async {
    final interpreter = JSInterpreter();
    try {
      _installBridge(interpreter, httpHandler);
      interpreter.eval(_hostPrelude);
      interpreter.eval(scriptSource);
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
      // Format while the interpreter is still live in case a JS error has
      // a getter-backed `message` property.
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
    final htmlCache = _ScraperHtmlCache();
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
      return htmlCache.selectAll(markup, selector).map(_elementToMap).toList();
    });

    interpreter.onMessage('htmlSelectOne', (dynamic rawArgs) {
      final args = rawArgs as List;
      final markup = args[0]?.toString() ?? '';
      final selector = args[1]?.toString() ?? '';
      final el = htmlCache.selectOne(markup, selector);
      return el == null ? null : _elementToMap(el);
    });

    interpreter.onMessage('htmlExtract', (dynamic rawArgs) {
      final args = rawArgs as List;
      final markup = args[0]?.toString() ?? '';
      final selector = args[1]?.toString() ?? '';
      final rawFields = args.length > 2 ? args[2] : null;
      final rawOptions = args.length > 3 ? args[3] : null;
      if (rawFields is! Map) return const <Map<String, dynamic>>[];
      return _htmlExtract(
        htmlCache.selectAll(markup, selector),
        rawFields,
        rawOptions is Map ? rawOptions : null,
      );
    });

    interpreter.onMessage('xorBase64Utf8', (dynamic rawArgs) {
      final args = rawArgs as List;
      final blob = (args[0]?.toString() ?? '').replaceAll(_whitespace, '');
      final key = args.length > 1 ? (args[1]?.toString() ?? '') : '';
      final bytes = base64.decode(base64.normalize(blob));
      final keyBytes = utf8.encode(key);
      if (keyBytes.isNotEmpty) {
        final keyLen = keyBytes.length;
        for (var i = 0; i < bytes.length; i++) {
          bytes[i] ^= keyBytes[i % keyLen];
        }
      }
      return utf8.decode(bytes);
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

  static List<Map<String, dynamic>> _htmlExtract(
    List<dom.Element> items,
    Map rawFields,
    Map? options,
  ) {
    final fields = <String, _ExtractField>{};
    for (final entry in rawFields.entries) {
      final spec = entry.value;
      if (spec is Map) {
        fields[entry.key.toString()] = _ExtractField.fromMap(spec);
      }
    }

    final requireNonEmpty = <String>[
      if (options?['requireNonEmpty'] is List)
        for (final f in options!['requireNonEmpty'] as List)
          if (f != null) f.toString(),
    ];
    String? filterField;
    String? filterValue;
    if (options?['filterContains'] is Map) {
      final fc = options!['filterContains'] as Map;
      filterField = fc['field']?.toString();
      filterValue = fc['value']?.toString();
    }
    final sortField = options?['sortNumeric']?.toString();
    final omit = <String>{
      if (options?['omit'] is List)
        for (final f in options!['omit'] as List)
          if (f != null) f.toString(),
    };

    final rows = <Map<String, dynamic>>[];
    final sortKeys = sortField != null && sortField.isNotEmpty
        ? <double?>[]
        : null;
    var needsSort = false;
    double? prevNumeric;

    for (final item in items) {
      final singleCache = <String, dom.Element?>{};
      final row = <String, dynamic>{};
      for (final entry in fields.entries) {
        row[entry.key] = entry.value.extract(item, singleCache);
      }
      var keep = true;
      for (final req in requireNonEmpty) {
        final v = row[req];
        if (v == null || (v is String && v.isEmpty)) {
          keep = false;
          break;
        }
      }
      if (!keep) continue;
      if (filterField != null && filterValue != null) {
        final v = row[filterField]?.toString() ?? '';
        if (!v.contains(filterValue)) continue;
      }
      if (sortKeys != null) {
        final raw = row[sortField];
        final parsed = raw is num
            ? raw.toDouble()
            : raw != null
            ? double.tryParse(raw.toString())
            : null;
        final valid = parsed != null && !parsed.isNaN ? parsed : null;
        if (valid != null) {
          if (prevNumeric != null && valid < prevNumeric) {
            needsSort = true;
          }
          prevNumeric = valid;
        }
        sortKeys.add(valid);
      }
      for (final key in omit) {
        row.remove(key);
      }
      rows.add(row);
    }

    if (needsSort && sortKeys != null) {
      final indexed = [
        for (var i = 0; i < rows.length; i++) (i, sortKeys[i], rows[i]),
      ];
      indexed.sort((a, b) {
        final x = a.$2;
        final y = b.$2;
        if (x != null && y != null) {
          final cmp = x.compareTo(y);
          if (cmp != 0) return cmp;
        }
        return a.$1.compareTo(b.$1);
      });
      return [for (final entry in indexed) entry.$3];
    }
    return rows;
  }

  static Future<ScraperHttpResponse> _defaultHttpHandler(
    String method,
    String url,
    Map<String, String> headers,
    String? body,
  ) async {
    final uri = Uri.parse(url);
    // The default app zone shares connections (note: wrapping main in a custom
    // zone such as runZonedGuarded will opt out of pooling to stay safe with
    // http.runWithClient zone overrides).
    final pooled =
        Zone.current == Zone.root &&
        (!_supportsIsolates || HttpOverrides.current == null);
    final client = pooled ? _httpClient : http.Client();
    final request = Future.sync(
      () => method == 'POST'
          ? client.post(uri, headers: headers, body: body)
          : client.get(uri, headers: headers),
    );
    final response =
        await (pooled ? request : request.whenComplete(client.close)).timeout(
          const Duration(seconds: 15),
        );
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
  htmlExtract(markup, selector, fields, options) {
    return sendMessage(
      'htmlExtract',
      String(markup || ''),
      String(selector),
      fields || {},
      options || null,
    );
  },
  xorBase64Utf8(blob, key) {
    return sendMessage('xorBase64Utf8', String(blob || ''), String(key || ''));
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

class _ScraperHtmlCache {
  static const _maxEntries = 8;
  // Head content and tables can parse differently with HTML's implicit body
  // or quirks mode. Keep the runtime v1 document parser for these inputs.
  static final _documentMarkup = RegExp(
    r'<(?:html|body|!doctype)|</?(?:html|head|body|frameset|base|basefont|bgsound|command|link|meta|title|noframes|noscript|style|script|template|table)\b',
    caseSensitive: false,
  );
  static final _documentSelector = RegExp(
    r'[:*\\]|\b(?:html|head|body)\b',
    caseSensitive: false,
  );

  final _nodes = <String, dom.Node>{};

  dom.Node _node(String markup, String selector) {
    // Selectors such as `body > a`, `*`, and `:root` can depend on implicit
    // document elements even if the source itself is a fragment.
    final needsDocument = _documentSelector.hasMatch(selector);
    final cached = _nodes[markup];
    if (cached != null && (!needsDocument || cached is dom.Document)) {
      return cached;
    }
    if (cached == null && _nodes.length == _maxEntries) {
      _nodes.remove(_nodes.keys.first);
    }
    return _nodes[markup] = needsDocument || _documentMarkup.hasMatch(markup)
        ? html_parser.parse(markup)
        : html_parser.parseFragment(markup);
  }

  List<dom.Element> selectAll(String markup, String selector) =>
      switch (_node(markup, selector)) {
        dom.Document document => document.querySelectorAll(selector),
        dom.DocumentFragment fragment => fragment.querySelectorAll(selector),
        _ => throw StateError('Expected a parsed HTML document or fragment'),
      };

  dom.Element? selectOne(String markup, String selector) =>
      switch (_node(markup, selector)) {
        dom.Document document => document.querySelector(selector),
        dom.DocumentFragment fragment => fragment.querySelector(selector),
        _ => throw StateError('Expected a parsed HTML document or fragment'),
      };
}

class _ExtractField {
  final String? selector;
  final bool all;
  final String? attr;
  final List<String>? firstAttr;
  final bool text;
  final bool html;
  final bool trim;

  const _ExtractField({
    this.selector,
    this.all = false,
    this.attr,
    this.firstAttr,
    this.text = false,
    this.html = false,
    this.trim = false,
  });

  factory _ExtractField.fromMap(Map spec) {
    final rawSelector = spec['selector']?.toString();
    final rawAttr = spec['attr']?.toString();
    final rawFirstAttr = spec['firstAttr'];
    return _ExtractField(
      selector: rawSelector != null && rawSelector.isNotEmpty
          ? rawSelector
          : null,
      all: spec['all'] == true,
      attr: rawAttr != null && rawAttr.isNotEmpty ? rawAttr : null,
      firstAttr: rawFirstAttr is List
          ? [for (final a in rawFirstAttr) ?a?.toString()]
          : null,
      text: spec['text'] == true,
      html: spec['html'] == true,
      trim: spec['trim'] == true,
    );
  }

  Object? extract(dom.Element root, Map<String, dom.Element?> singleCache) {
    if (all) {
      final elements = selector == null
          ? [root]
          : root.querySelectorAll(selector!);
      return [for (final el in elements) _read(el)];
    }
    final target = selector == null
        ? root
        : singleCache.containsKey(selector!)
        ? singleCache[selector!]
        : singleCache[selector!] = root.querySelector(selector!);
    return target == null ? null : _read(target);
  }

  String? _read(dom.Element el) {
    if (attr != null) {
      final value = el.attributes[attr!];
      return value == null ? null : (trim ? value.trim() : value);
    }
    if (firstAttr != null) {
      for (final name in firstAttr!) {
        final raw = el.attributes[name];
        if (raw == null) continue;
        final value = trim ? raw.trim() : raw;
        if (value.isNotEmpty) return value;
      }
      return null;
    }
    if (html) return el.innerHtml;
    final value = el.text;
    return trim ? value.trim() : value;
  }
}
