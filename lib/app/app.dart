import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../features/comments/comments_controller.dart';
import '../features/comments/comments_list_screen.dart';
import '../features/sync/sync_controller.dart';
import 'app_services.dart';

/// Shared by the app and the "Connect" screen.
ThemeData omTheme() => ThemeData(
  colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2F5BEA)),
  useMaterial3: true,
);

class OmMobileApp extends StatefulWidget {
  const OmMobileApp({super.key, required this.services});

  final AppServices services;

  @override
  State<OmMobileApp> createState() => _OmMobileAppState();
}

class _OmMobileAppState extends State<OmMobileApp> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    widget.services.start();
    // Back to foreground -> sync (no background work in the PoC).
    _lifecycle = AppLifecycleListener(
      onResume: widget.services.scheduler.requestSync,
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final services = widget.services;
    return MultiProvider(
      providers: [
        Provider.value(value: services),
        ChangeNotifierProvider(create: (_) => SyncController(services)),
        ChangeNotifierProvider(
          create: (_) => CommentsController(
            comments: services.comments,
            customers: services.customers,
          ),
        ),
      ],
      child: MaterialApp(
        title: 'Open Mercato Mobile PoC',
        debugShowCheckedModeBanner: false,
        theme: omTheme(),
        home: const CommentsListScreen(),
      ),
    );
  }
}
