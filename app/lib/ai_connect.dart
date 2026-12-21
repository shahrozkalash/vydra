import 'dart:async';
import 'dart:convert';
import 'io_shim.dart';

import 'ai_config.dart';

/// Connect AI (Phase 8 revised): the provider layer behind the
/// AI Studio chat box.
///
/// The user connects THEIR OWN AI with THEIR OWN API key
/// (BYOK). The key is stored by the plugin's Keystore-backed
/// store (see AiKeyStore), read into memory only to make a
/// request, and sent only to that provider over HTTPS. There
/// is no Vydra server in this path and nothing is logged.
///
/// The layer is abstracted on purpose: [AiProvider] is the
/// whole contract, so a new provider can slot in without
/// touching the chat UI. Gemini shipped first (Phase 8R);
/// OpenRouter followed (Phase 8T) — one key there opens
/// many providers' models, including OpenAI's GPT family.

/// One chat message, in the order it was sent.
class AiChatMessage {
  const AiChatMessage({required this.fromUser, required this.text});

  final bool fromUser;
  final String text;
}

/// A failure whose [message] is already plain words the chat
/// UI can show as-is.
class AiChatException implements Exception {
  const AiChatException(this.message,
      {this.keyProblem = false, this.modelMissing = false});

  final String message;

  /// The provider rejected the key (the panel should point at
  /// reconnecting).
  final bool keyProblem;

  /// Internal: the named model does not exist for this key —
  /// the provider falls through to the next model name and
  /// this message is never shown.
  final bool modelMissing;

  @override
  String toString() => message;
}

/// Reads an AI provider's response body with a hard ceiling
/// (audit 2026-12-21): replies are capped at 1200 output
/// tokens, so a body past 1M chars is not a reply — it is a
/// broken or hostile endpoint trying to exhaust phone memory.
/// The unbounded join() this replaces trusted the external
/// API completely.
Future<String> _readAiResponseCapped(Stream<List<int>> body) async {
  final StringBuffer out = StringBuffer();
  await for (final String chunk in body.transform(utf8.decoder)) {
    out.write(chunk);
    if (out.length > 1048576) {
      throw const AiChatException(
          'Your AI sent a reply that was too large to read — '
          'try again in a moment.');
    }
  }
  return out.toString();
}

/// The whole contract a connectable AI provider fulfils.
abstract class AiProvider {
  /// Stable storage id ('gemini').
  String get id;

  /// Plain-words name for the panel ('Gemini').
  String get displayName;

  /// One chat turn: [systemInstruction] carries the door's
  /// plan format plus a compact summary of the open project;
  /// [history] is the conversation so far (oldest first, the
  /// user's new message last). Returns the reply text.
  Future<String> chat({
    required String systemInstruction,
    required List<AiChatMessage> history,
  });

  /// One tiny real request proving the key works — used by
  /// the Connect screen's Test connection button. Throws
  /// [AiChatException] with a plain-words reason on failure.
  Future<void> testConnection();
}

/// Google Gemini over the public Gemini API (v1beta,
/// generateContent), called with plain dart:io HTTPS — no
/// SDK. The key travels in the `x-goog-api-key` header, never
/// in the URL.
class GeminiProvider implements AiProvider {
  GeminiProvider(this.apiKey);

  final String apiKey;

  @override
  String get id => 'gemini';

  @override
  String get displayName => 'Gemini';

  /// Newest first; a key whose account predates a model falls
  /// through to the next name on a 404 instead of failing.
  static const List<String> _models = <String>[
    'gemini-2.5-flash',
    'gemini-2.0-flash',
  ];

  @override
  Future<String> chat({
    required String systemInstruction,
    required List<AiChatMessage> history,
  }) {
    // Gemini contents must alternate roles and start with the
    // user: merge consecutive same-role messages and drop any
    // leading model message (can happen after history trim).
    final List<Map<String, dynamic>> contents =
        <Map<String, dynamic>>[];
    for (final AiChatMessage m in history) {
      final String role = m.fromUser ? 'user' : 'model';
      if (contents.isNotEmpty && contents.last['role'] == role) {
        (contents.last['parts'] as List<dynamic>)
            .add(<String, dynamic>{'text': m.text});
      } else {
        contents.add(<String, dynamic>{
          'role': role,
          'parts': <Map<String, dynamic>>[
            <String, dynamic>{'text': m.text},
          ],
        });
      }
    }
    while (contents.isNotEmpty && contents.first['role'] != 'user') {
      contents.removeAt(0);
    }
    if (contents.isEmpty) {
      throw const AiChatException(
          'Say something first, then send.');
    }
    return _generate(
      system: systemInstruction,
      contents: contents,
      maxTokens: 1200,
      allowEmpty: false,
    );
  }

  @override
  Future<void> testConnection() async {
    await _generate(
      system: null,
      contents: <Map<String, dynamic>>[
        <String, dynamic>{
          'role': 'user',
          'parts': <Map<String, dynamic>>[
            <String, dynamic>{'text': 'Reply with the single word: ready'},
          ],
        },
      ],
      maxTokens: 32,
      allowEmpty: true,
    );
  }

  Future<String> _generate({
    required String? system,
    required List<Map<String, dynamic>> contents,
    required int maxTokens,
    required bool allowEmpty,
  }) async {
    AiChatException? last;
    for (final String model in _models) {
      try {
        return await _generateWithModel(
          model,
          system: system,
          contents: contents,
          maxTokens: maxTokens,
          allowEmpty: allowEmpty,
        );
      } on AiChatException catch (e) {
        if (!e.modelMissing) rethrow;
        last = e;
      }
    }
    throw last ??
        const AiChatException(
            'Your AI could not be reached — check the '
            'connection and try again.');
  }

  Future<String> _generateWithModel(
    String model, {
    required String? system,
    required List<Map<String, dynamic>> contents,
    required int maxTokens,
    required bool allowEmpty,
  }) async {
    final Uri uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/'
        '$model:generateContent');
    final Map<String, dynamic> body = <String, dynamic>{
      if (system != null)
        'system_instruction': <String, dynamic>{
          'parts': <Map<String, dynamic>>[
            <String, dynamic>{'text': system},
          ],
        },
      'contents': contents,
      'generationConfig': <String, dynamic>{
        'temperature': 0.4,
        'maxOutputTokens': maxTokens,
        // Thinking off: replies stay quick and the free quota
        // goes to the answer, not to hidden reasoning.
        'thinkingConfig': <String, dynamic>{'thinkingBudget': 0},
      },
    };
    final HttpClient client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    try {
      final HttpClientRequest req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.headers.set('x-goog-api-key', apiKey);
      req.write(jsonEncode(body));
      final HttpClientResponse resp =
          await req.close().timeout(const Duration(seconds: 60));
      final String text = await _readAiResponseCapped(resp);
      if (resp.statusCode == 404) {
        throw const AiChatException('model missing',
            modelMissing: true);
      }
      if (resp.statusCode == 429) {
        throw const AiChatException(
            'Your AI hit its free daily limit — try again '
            'later.');
      }
      if (resp.statusCode == 401 ||
          resp.statusCode == 403 ||
          text.contains('API_KEY_INVALID')) {
        throw const AiChatException(
            'Your AI key didn\'t work — check the key and '
            'try again.',
            keyProblem: true);
      }
      if (resp.statusCode != 200) {
        throw const AiChatException(
            'Your AI couldn\'t answer just then — try again '
            'in a moment.');
      }
      final dynamic decoded = jsonDecode(text);
      final StringBuffer out = StringBuffer();
      if (decoded is Map) {
        final dynamic candidates = decoded['candidates'];
        if (candidates is List && candidates.isNotEmpty) {
          final dynamic content = candidates.first['content'];
          if (content is Map && content['parts'] is List) {
            for (final dynamic part in content['parts'] as List) {
              if (part is Map && part['text'] is String) {
                out.write(part['text']);
              }
            }
          }
        }
      }
      final String reply = out.toString().trim();
      if (reply.isEmpty && !allowEmpty) {
        throw const AiChatException(
            'Your AI couldn\'t answer that — try different '
            'words.');
      }
      return reply;
    } on SocketException {
      throw const AiChatException(
          'Your AI couldn\'t be reached — check the '
          'connection and try again.');
    } on TimeoutException {
      throw const AiChatException(
          'Your AI couldn\'t be reached — check the '
          'connection and try again.');
    } on HandshakeException {
      throw const AiChatException(
          'Your AI couldn\'t be reached — check the '
          'connection and try again.');
    } finally {
      client.close(force: true);
    }
  }
}

/// One model in the OpenRouter picker: the OpenRouter id,
/// a short plain name, and an honest one-line label (cost /
/// limits) shown under the name.
class OpenRouterModel {
  const OpenRouterModel(this.id, this.name, this.label);

  final String id;
  final String name;
  final String label;
}

/// OpenRouter (Phase 8T): one user key opens many providers'
/// models over OpenRouter's OpenAI-compatible chat
/// completions endpoint — including OpenAI's GPT models,
/// which is how a user reaches "ChatGPT" models here. This
/// is API access: a ChatGPT Plus subscription does NOT
/// transfer, paid models spend the user's OpenRouter credit,
/// and requests pass through OpenRouter's servers. Plain
/// dart:io HTTPS, no SDK; the key travels in the
/// Authorization Bearer header.
class OpenRouterProvider implements AiProvider {
  OpenRouterProvider(this.apiKey, this.model);

  final String apiKey;

  /// The chosen OpenRouter model id (one of [models]).
  final String model;

  /// The curated picker list — ids verified against
  /// OpenRouter's live catalogue when shipped. A retired id
  /// degrades to a plain "model unavailable" message, never
  /// a crash.
  static const List<OpenRouterModel> models = <OpenRouterModel>[
    OpenRouterModel(
      'google/gemma-4-31b-it:free',
      'Gemma 4',
      'Free — daily limits, can be busy',
    ),
    OpenRouterModel(
      'openai/gpt-4o-mini',
      'GPT-4o mini',
      'OpenAI\'s ChatGPT family — cheap, uses your '
          'OpenRouter credit',
    ),
    OpenRouterModel(
      'google/gemini-3.5-flash',
      'Gemini 3.5 Flash',
      'Google Gemini — fast and cheap, uses your credit',
    ),
    OpenRouterModel(
      'deepseek/deepseek-chat',
      'DeepSeek Chat',
      'DeepSeek — very cheap, uses your credit',
    ),
  ];

  /// The picker entry for [id]; an unknown (retired or
  /// hand-edited) id falls back to the first entry for
  /// display, while requests still use the stored id itself.
  static OpenRouterModel modelById(String id) =>
      models.firstWhere((OpenRouterModel m) => m.id == id,
          orElse: () => models.first);

  @override
  String get id => 'openrouter';

  @override
  String get displayName => 'OpenRouter';

  /// Short plain name of the chosen model, for the
  /// connected panel ('GPT-4o mini').
  String get modelName => modelById(model).name;

  /// Set by [testConnection] when the key proved valid but
  /// the chosen model was rate-limited (429): the key works,
  /// the model is busy. The connect screen reads this after
  /// a passing test so its success note stays honest.
  String? testWarning;

  @override
  Future<String> chat({
    required String systemInstruction,
    required List<AiChatMessage> history,
  }) {
    if (history.isEmpty) {
      throw const AiChatException('Say something first, then send.');
    }
    return _complete(
      messages: <Map<String, String>>[
        <String, String>{
          'role': 'system',
          'content': systemInstruction,
        },
        for (final AiChatMessage m in history)
          <String, String>{
            'role': m.fromUser ? 'user' : 'assistant',
            'content': m.text,
          },
      ],
      maxTokens: 1200,
      allowEmpty: false,
      forTest: false,
    );
  }

  @override
  Future<void> testConnection() async {
    testWarning = null;
    await _complete(
      messages: const <Map<String, String>>[
        <String, String>{
          'role': 'user',
          'content': 'Reply with the single word: ready',
        },
      ],
      maxTokens: 32,
      allowEmpty: true,
      forTest: true,
    );
  }

  Future<String> _complete({
    required List<Map<String, String>> messages,
    required int maxTokens,
    required bool allowEmpty,
    required bool forTest,
  }) async {
    final Uri uri =
        Uri.parse('https://openrouter.ai/api/v1/chat/completions');
    final Map<String, dynamic> body = <String, dynamic>{
      'model': model,
      'messages': messages,
      'temperature': 0.4,
      'max_tokens': maxTokens,
    };
    final HttpClient client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    try {
      final HttpClientRequest req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.headers.set('Authorization', 'Bearer $apiKey');
      req.headers.set('X-Title', 'Vydra');
      req.write(jsonEncode(body));
      final HttpClientResponse resp =
          await req.close().timeout(const Duration(seconds: 60));
      final String text = await _readAiResponseCapped(resp);
      // OpenRouter error detail, when the body is JSON:
      // {"error": {"message": "...", "code": ...}}.
      String detail = '';
      try {
        final dynamic d = jsonDecode(text);
        if (d is Map && d['error'] is Map) {
          final dynamic msg = (d['error'] as Map)['message'];
          if (msg is String) detail = msg;
        }
      } catch (_) {
        // Not JSON — the status code alone decides below.
      }
      if (resp.statusCode == 401) {
        throw const AiChatException(
            'Your OpenRouter key didn\'t work — check the '
            'key and try again.',
            keyProblem: true);
      }
      if (resp.statusCode == 402) {
        throw const AiChatException(
            'Your OpenRouter account is out of credit — add '
            'a little credit at openrouter.ai, or pick the '
            'free model.');
      }
      if (resp.statusCode == 404 ||
          detail.contains('No endpoints found') ||
          detail.contains('not a valid model')) {
        throw AiChatException(forTest
            ? 'That model isn\'t available on OpenRouter '
                'right now — pick a different model and test '
                'again.'
            : 'That model isn\'t available on OpenRouter '
                'anymore — disconnect and connect again with '
                'a different model.');
      }
      if (resp.statusCode == 429) {
        if (forTest) {
          // A 429 here means the KEY passed (a bad key gets
          // a 401) but the model is rate-limited — common on
          // the free model. The key works; connect anyway
          // and say so plainly.
          testWarning = 'Connected — but that model is busy '
              'right now (it hit its limit). Chatting may '
              'need a short wait.';
          return '';
        }
        throw const AiChatException(
            'That model is busy or at its limit right now — '
            'try again in a little while.');
      }
      if (resp.statusCode != 200) {
        throw const AiChatException(
            'Your AI couldn\'t answer just then — try again '
            'in a moment.');
      }
      final dynamic decoded = jsonDecode(text);
      String reply = '';
      if (decoded is Map) {
        final dynamic choices = decoded['choices'];
        if (choices is List && choices.isNotEmpty) {
          final dynamic first = choices.first;
          if (first is Map && first['message'] is Map) {
            final dynamic content =
                (first['message'] as Map)['content'];
            if (content is String) {
              reply = content;
            } else if (content is List) {
              final StringBuffer b = StringBuffer();
              for (final dynamic part in content) {
                if (part is Map && part['text'] is String) {
                  b.write(part['text']);
                }
              }
              reply = b.toString();
            }
          }
        }
      }
      reply = reply.trim();
      if (reply.isEmpty && !allowEmpty) {
        throw const AiChatException(
            'Your AI couldn\'t answer that — try different '
            'words.');
      }
      return reply;
    } on SocketException {
      throw const AiChatException(
          'Your AI couldn\'t be reached — check the '
          'connection and try again.');
    } on TimeoutException {
      throw const AiChatException(
          'Your AI couldn\'t be reached — check the '
          'connection and try again.');
    } on HandshakeException {
      throw const AiChatException(
          'Your AI couldn\'t be reached — check the '
          'connection and try again.');
    } finally {
      client.close(force: true);
    }
  }
}

/// Vydra AI (M5 P6): the built-in provider — no key, no setup.
/// It talks to Vydra's own small server (the proxy in the
/// repo's `server/` folder), which holds the Gemini key as a
/// server secret and enforces a per-device daily quota (small
/// free, generous with Vydra Pass). The app sends its device
/// fingerprint as the quota identity and — while a Pass is
/// live — the entitlement token (a stub the server fails
/// closed on since 2026-12-18, until M6 replaces it with a
/// store-signed token; see ai_config.dart).
///
/// The provider is only ever constructed when
/// kVydraAiEndpoint is configured (M6, after the server is
/// deployed); before that the Connect panel shows the honest
/// "launching with Vydra Pass" state and no chat is possible.
class VydraAiProvider implements AiProvider {
  VydraAiProvider({
    required this.endpoint,
    required this.deviceId,
    required this.passLive,
  });

  /// The deployed server's base URL (ai_config.dart).
  final String endpoint;

  /// The device fingerprint — the server's quota identity.
  final String deviceId;

  /// Whether a Vydra Pass entitlement is live right now
  /// (PremiumController route B), read per request.
  final bool Function() passLive;

  @override
  String get id => 'vydra';

  @override
  String get displayName => 'Vydra AI';

  @override
  Future<String> chat({
    required String systemInstruction,
    required List<AiChatMessage> history,
  }) async {
    final Map<String, dynamic> body = <String, dynamic>{
      'deviceId': deviceId,
      if (passLive()) 'entitlementToken': kVydraPassTokenStub,
      'system': systemInstruction,
      'messages': <Map<String, dynamic>>[
        for (final AiChatMessage m in history)
          <String, dynamic>{
            'role': m.fromUser ? 'user' : 'model',
            'text': m.text,
          },
      ],
    };
    final dynamic decoded = await _post(body);
    final String reply =
        decoded is Map ? (decoded['reply'] as String? ?? '') : '';
    if (reply.trim().isEmpty) {
      throw const AiChatException(
          'Vydra AI couldn\'t answer that — try different words.');
    }
    return reply;
  }

  @override
  Future<void> testConnection() async {
    // The server's ping costs no quota and calls no model.
    final dynamic decoded =
        await _post(<String, dynamic>{'ping': true});
    if (decoded is! Map || decoded['reply'] != 'ready') {
      throw const AiChatException(
          'Vydra AI couldn\'t be reached — try again in a moment.');
    }
  }

  Future<dynamic> _post(Map<String, dynamic> body) async {
    // The device fingerprint and entitlement token must never
    // travel in cleartext (audit 2026-12-21): a misconfigured
    // http:// endpoint at M6 fails closed instead of leaking.
    if (!endpoint.startsWith('https://')) {
      throw const AiChatException(
          'Vydra AI couldn\'t be reached — try again in a moment.');
    }
    final Uri uri = Uri.parse('$endpoint/chat');
    final HttpClient client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    try {
      final HttpClientRequest req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
      final HttpClientResponse resp =
          await req.close().timeout(const Duration(seconds: 60));
      final String text = await _readAiResponseCapped(resp);
      dynamic decoded;
      try {
        decoded = jsonDecode(text);
      } catch (_) {
        decoded = null;
      }
      if (resp.statusCode == 429) {
        final String serverWords = decoded is Map
            ? (decoded['error'] as String? ?? '')
            : '';
        throw AiChatException(serverWords.isNotEmpty
            ? serverWords
            : 'Vydra AI\'s daily free chats are used up — '
                'Vydra Pass raises the limit, or connect your '
                'own AI below.');
      }
      if (resp.statusCode != 200) {
        throw const AiChatException(
            'Vydra AI couldn\'t answer just then — try again '
            'in a moment.');
      }
      return decoded;
    } on AiChatException {
      rethrow;
    } on SocketException {
      throw const AiChatException(
          'Vydra AI couldn\'t be reached — check the '
          'connection and try again.');
    } on TimeoutException {
      throw const AiChatException(
          'Vydra AI couldn\'t be reached — check the '
          'connection and try again.');
    } on HandshakeException {
      throw const AiChatException(
          'Vydra AI couldn\'t be reached — check the '
          'connection and try again.');
    } finally {
      client.close(force: true);
    }
  }
}
