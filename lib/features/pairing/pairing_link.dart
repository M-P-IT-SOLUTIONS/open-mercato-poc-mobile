/// Content of the QR code shown in the Open Mercato backend (contract §5.1):
/// `openmercato-mobile://pair?server=<base URL>&code=<one-time code>`.
class PairingLink {
  const PairingLink({required this.serverUrl, required this.code});

  final String serverUrl;
  final String code;

  static const scheme = 'openmercato-mobile';

  /// Parses a scanned or pasted link. Returns `null` for anything that is not
  /// a valid pairing link, so random QR codes are ignored.
  static PairingLink? tryParse(String? raw) {
    final text = raw?.trim();
    if (text == null || text.isEmpty) return null;
    final uri = Uri.tryParse(text);
    if (uri == null || uri.scheme != scheme || uri.host != 'pair') return null;
    final server = uri.queryParameters['server']?.trim();
    final code = uri.queryParameters['code']?.trim();
    if (server == null || code == null || code.length < 20) return null;
    final serverUri = Uri.tryParse(server);
    if (serverUri == null ||
        !(serverUri.isScheme('http') || serverUri.isScheme('https')) ||
        serverUri.host.isEmpty) {
      return null;
    }
    return PairingLink(
      serverUrl: server.replaceAll(RegExp(r'/+$'), ''),
      code: code,
    );
  }
}
