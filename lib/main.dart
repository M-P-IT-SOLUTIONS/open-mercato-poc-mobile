import 'package:flutter/widgets.dart';

import 'app/app_config.dart';
import 'app/app_root.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // AppRoot shows the "Connect" screen first when OM mode has no session
  // (QR login, contract §5.1), then builds the services for that server.
  runApp(AppRoot(config: AppConfig.fromEnvironment()));
}
