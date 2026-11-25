import 'package:flutter/widgets.dart';

import 'app/app.dart';
import 'app/app_config.dart';
import 'app/app_services.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final services = await AppServices.create(AppConfig.fromEnvironment());
  runApp(OmMobileApp(services: services));
}
