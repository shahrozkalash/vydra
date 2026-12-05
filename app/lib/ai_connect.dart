import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
/// whole contract, so an OpenAI or DeepSeek provider can slot
/// in later without touching the chat UI. Only Gemini is
/// built in v1.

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
      final String text = await resp.transform(utf8.decoder).join();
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
