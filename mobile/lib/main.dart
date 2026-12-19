import 'package:flutter/material.dart';

import 'ble/dongle_controller.dart';
import 'ui/home_page.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = DongleController();
  await controller.init();
  runApp(InvisibleHandApp(controller: controller));
}

class InvisibleHandApp extends StatelessWidget {
  const InvisibleHandApp({super.key, required this.controller});

  final DongleController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Invisible Hand',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2563EB),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF3B82F6),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      themeMode: ThemeMode.system,
      home: HomePage(controller: controller),
    );
  }
}
