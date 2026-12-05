/// Vydra AI — the built-in provider's configuration (M5 P6).
///
/// Vydra AI is the DEFAULT door for the AI chat: built in, no
/// key, nothing for the user to set up. Requests go to OUR
/// small server (the proxy in the repo's `server/` folder),
/// which holds the Gemini key as a server secret — the key
/// must never ship inside the app, where patchers would steal
/// it. The server enforces a per-device daily quota: small on
/// the free tier, generous with Vydra Pass.
///
/// AT M6: deploy `server/` (see its README), then set
/// [kVydraAiEndpoint] to the deployed base URL, e.g.
/// 'https://vydra-ai.<account>.workers.dev'. Until then the
/// endpoint is EMPTY and the Connect AI panel shows the honest
/// state — "Vydra AI — launching with Vydra Pass" — and the
/// provider cannot be connected. No fake chat, ever.
const String kVydraAiEndpoint = '';

/// The entitlement token the app sends the server when a Pass
/// is live. STUB until M6: the server accepts this documented
/// stub form so the quota tiers can be exercised end to end;
/// M6 replaces it with a store-signed token verified properly
/// server-side. It grants nothing by itself today — there is
/// no deployed server for it to fool.
const String kVydraPassTokenStub = 'stub-pass-v1';
