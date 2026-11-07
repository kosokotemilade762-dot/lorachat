import 'package:flutter/material.dart';

const String appVersion = '0.1.0';

void main() {
  runApp(const LoRaChatApp());
}

class LoRaChatApp extends StatelessWidget {
  const LoRaChatApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LoRaChat',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
      ),
      home: const PlaceholderHome(),
    );
  }
}

/// Phase 1 placeholder. Replaced by the connect screen in Phase 4.
class PlaceholderHome extends StatelessWidget {
  const PlaceholderHome({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('LoRaChat')),
      body: const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cell_tower, size: 64),
            SizedBox(height: 16),
            Text('LoRaChat v$appVersion'),
            Text('Phase 1 placeholder build'),
          ],
        ),
      ),
    );
  }
}
