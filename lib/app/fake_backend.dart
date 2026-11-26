import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:om_offline_sync/om_offline_sync.dart';
import 'package:path_provider/path_provider.dart';

/// OM user ids (`author_user_id`) used in demo data.
const officeUserId = '7d0c5f4e-0000-4000-8000-00000000b001';
const deviceBUserId = '7d0c5f4e-0000-4000-8000-00000000b002';

/// Demo data for the fake backend.
void seedDemoData(FakeOpenMercatoServer server) {
  const customers = {
    'c0a1f7e2-0000-4000-8000-000000000001': ('ACME Sp. z o.o.', 'company'),
    'c0a1f7e2-0000-4000-8000-000000000002': ('Jan Kowalski', 'person'),
    'c0a1f7e2-0000-4000-8000-000000000003': ('Hurtownia Nowak', 'company'),
    'c0a1f7e2-0000-4000-8000-000000000004': ('Anna Wiśniewska', 'person'),
  };
  customers.forEach((id, c) {
    server.upsertExternal(customerEntityType, id, {
      'displayName': c.$1,
      'kind': c.$2,
    });
  });
  final ids = customers.keys.toList();
  final comments = [
    (ids[0], 'Klient zainteresowany rozszerzeniem umowy serwisowej.'),
    (ids[0], 'Wizyta w magazynie — do sprawdzenia stan regałów.'),
    (ids[1], 'Prosi o kontakt telefoniczny po 15:00.'),
    (ids[2], 'Zamówienie próbne zrealizowane, czekamy na feedback.'),
  ];
  for (var i = 0; i < comments.length; i++) {
    server.upsertExternal(
      customerCommentEntityType,
      'b7e3d5c1-0000-4000-8000-00000000000${i + 1}',
      {
        'customerId': comments[i].$1,
        'body': comments[i].$2,
        CustomerCommentFields.authorUserId: officeUserId,
      },
    );
  }
}

/// Keeps the fake server state in a JSON file, so that "close and reopen the
/// app" in the demo does not reset the server.
class FakeBackendPersistence {
  FakeBackendPersistence(this.server, this._file);

  final FakeOpenMercatoServer server;
  final File _file;
  Timer? _debounce;

  static Future<FakeBackendPersistence> open() async {
    final dir = await getApplicationSupportDirectory();
    final file = File(
      '${dir.path}${Platform.pathSeparator}fake_open_mercato_v2.json',
    );
    final server = FakeOpenMercatoServer();
    if (await file.exists()) {
      server.restore(
        (jsonDecode(await file.readAsString()) as Map).cast<String, dynamic>(),
      );
    } else {
      seedDemoData(server);
    }
    final persistence = FakeBackendPersistence(server, file);
    server.onChanged = persistence._scheduleSave;
    await persistence.save();
    return persistence;
  }

  void _scheduleSave() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), save);
  }

  Future<void> save() =>
      _file.writeAsString(jsonEncode(server.toJson()), flush: true);

  Future<void> reset() async {
    server.restore(const {});
    seedDemoData(server);
    await save();
  }
}
