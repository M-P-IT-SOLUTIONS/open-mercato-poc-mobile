import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_mercato_poc_mobile/app/credentials_store.dart';
import 'package:open_mercato_poc_mobile/features/pairing/connect_screen.dart';
import 'package:open_mercato_poc_mobile/features/pairing/pairing_client.dart';
import 'package:open_mercato_poc_mobile/features/pairing/pairing_link.dart';

const _code = 'rYhC0P_pg07H_Kd5ozca1L74eFcfsfLBkoDHg3w7los';
const _link =
    'openmercato-mobile://pair?server=http%3A%2F%2F10.0.2.2%3A3000&code=$_code';

class _FakePairingClient extends PairingClient {
  _FakePairingClient({this.error});

  final PairingException? error;
  PairingLink? lastLink;
  String? lastServer;
  String? lastShortCode;
  String? lastDeviceId;

  @override
  Future<OmSession> pairWithShortCode(
    String serverUrl,
    String shortCode, {
    required String deviceId,
  }) async {
    lastServer = serverUrl;
    lastShortCode = shortCode;
    lastDeviceId = deviceId;
    if (error != null) throw error!;
    return OmSession(
      serverUrl: serverUrl,
      accessToken: 'jwt',
      refreshToken: 'refresh',
    );
  }

  @override
  Future<OmSession> pair(PairingLink link, {required String deviceId}) async {
    lastLink = link;
    lastDeviceId = deviceId;
    if (error != null) throw error!;
    return OmSession(
      serverUrl: link.serverUrl,
      accessToken: 'jwt',
      refreshToken: 'refresh',
    );
  }
}

Future<void> _pump(
  WidgetTester tester, {
  required CredentialsStore credentials,
  required PairingClient client,
  required void Function(OmSession) onConnected,
  Future<String?> Function(BuildContext)? openScanner,
}) => tester.pumpWidget(
  MaterialApp(
    home: ConnectScreen(
      credentials: credentials,
      client: client,
      onConnected: onConnected,
      defaultServerUrl: 'http://10.0.2.2:3000',
      openScanner: openScanner,
    ),
  ),
);

void main() {
  group('PairingLink.tryParse (contract §5.1)', () {
    test('reads server and code', () {
      final link = PairingLink.tryParse(_link)!;
      expect(link.serverUrl, 'http://10.0.2.2:3000');
      expect(link.code, _code);
    });

    test('drops a trailing slash from the server', () {
      final link = PairingLink.tryParse(
        'openmercato-mobile://pair?server=https://crm.example.com/&code=$_code',
      )!;
      expect(link.serverUrl, 'https://crm.example.com');
    });

    test('ignores anything that is not a pairing link', () {
      for (final raw in [
        null,
        '',
        'https://example.com',
        'openmercato-mobile://other?server=http://a&code=$_code',
        'openmercato-mobile://pair?code=$_code',
        'openmercato-mobile://pair?server=http://a&code=short',
        'openmercato-mobile://pair?server=ftp://a&code=$_code',
        'openmercato-mobile://pair?server=notaurl&code=$_code',
      ]) {
        expect(PairingLink.tryParse(raw), isNull, reason: '$raw');
      }
    });
  });

  group('ConnectScreen', () {
    testWidgets('typed 6-digit code logs in and stores the session', (
      tester,
    ) async {
      final credentials = InMemoryCredentialsStore();
      final client = _FakePairingClient();
      OmSession? connected;
      await _pump(
        tester,
        credentials: credentials,
        client: client,
        onConnected: (s) => connected = s,
      );

      await tester.enterText(find.byKey(const Key('shortCodeField')), '482915');
      await tester.tap(find.byKey(const Key('connectWithCodeButton')));
      await tester.pumpAndSettle();

      expect(connected?.serverUrl, 'http://10.0.2.2:3000');
      expect(client.lastShortCode, '482915');
      expect(client.lastServer, 'http://10.0.2.2:3000');
      expect(client.lastDeviceId, await credentials.deviceId());
      expect(await credentials.readToken(), 'jwt');
      expect(await credentials.readRefreshToken(), 'refresh');
      expect(await credentials.readServerUrl(), 'http://10.0.2.2:3000');
    });

    testWidgets('scanned QR code logs in with the server from the code', (
      tester,
    ) async {
      final credentials = InMemoryCredentialsStore();
      final client = _FakePairingClient();
      OmSession? connected;
      await _pump(
        tester,
        credentials: credentials,
        client: client,
        onConnected: (s) => connected = s,
        openScanner: (_) async => _link,
      );

      await tester.tap(find.byKey(const Key('scanQrButton')));
      await tester.pumpAndSettle();

      expect(connected, isNotNull);
      expect(client.lastLink?.code, _code);
      expect(await credentials.readServerUrl(), 'http://10.0.2.2:3000');
    });

    testWidgets('a changed server address is used for the typed code', (
      tester,
    ) async {
      final client = _FakePairingClient();
      await _pump(
        tester,
        credentials: InMemoryCredentialsStore(),
        client: client,
        onConnected: (_) {},
      );

      await tester.tap(find.byKey(const Key('changeServerButton')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('serverUrlField')),
        'crm.firma.pl/',
      );
      await tester.enterText(find.byKey(const Key('shortCodeField')), '000123');
      await tester.tap(find.byKey(const Key('connectWithCodeButton')));
      await tester.pumpAndSettle();

      expect(client.lastServer, 'https://crm.firma.pl');
      expect(client.lastShortCode, '000123');
    });

    test('server address normalisation', () {
      expect(
        ConnectScreen.normalizeServerUrl(' http://10.0.2.2:3000/ '),
        'http://10.0.2.2:3000',
      );
      expect(
        ConnectScreen.normalizeServerUrl('crm.firma.pl'),
        'https://crm.firma.pl',
      );
      expect(ConnectScreen.normalizeServerUrl(''), isNull);
      expect(ConnectScreen.normalizeServerUrl('ftp://a.pl'), isNull);
    });

    testWidgets('an incomplete code shows an error and calls nothing', (
      tester,
    ) async {
      final client = _FakePairingClient();
      var connected = false;
      await _pump(
        tester,
        credentials: InMemoryCredentialsStore(),
        client: client,
        onConnected: (_) => connected = true,
      );

      await tester.enterText(find.byKey(const Key('shortCodeField')), '4829');
      await tester.tap(find.byKey(const Key('connectWithCodeButton')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('pairingError')), findsOneWidget);
      expect(client.lastShortCode, isNull);
      expect(connected, isFalse);
    });

    testWidgets('a server refusal is shown and nothing is stored', (
      tester,
    ) async {
      final credentials = InMemoryCredentialsStore();
      await _pump(
        tester,
        credentials: credentials,
        client: _FakePairingClient(
          error: PairingException('Kod jest nieważny albo wygasł.'),
        ),
        onConnected: (_) {},
      );

      await tester.enterText(find.byKey(const Key('shortCodeField')), '482915');
      await tester.tap(find.byKey(const Key('connectWithCodeButton')));
      await tester.pumpAndSettle();

      expect(find.text('Kod jest nieważny albo wygasł.'), findsOneWidget);
      expect(await credentials.readToken(), isNull);
    });
  });
}
