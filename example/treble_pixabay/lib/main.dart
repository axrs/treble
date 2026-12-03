import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'src/pixabay/faults.dart';
import 'src/pixabay/pixabay_client.dart';
import 'src/ui/gallery_screen.dart';

void main() {
  final key = PixabayClient.keyFromEnvironment();
  runApp(
    PixabayApp(
      client: key == null
          ? null
          : PixabayClient.pooled(
              apiKey: key,
              // Do these steps in a debug build only. Log each request and
              // result with `VerboseWire`, which hides the API key. Add the
              // menu that causes failures on purpose. A release build has
              // neither.
              log: kDebugMode ? (message) => debugPrint('[treble] $message') : null,
              faults: kDebugMode ? FaultInjector() : null,
            ),
    ),
  );
}

/// The app. With no [client], it shows how to set the API key.
class PixabayApp extends StatefulWidget {
  const PixabayApp({super.key, required this.client});

  final PixabayClient? client;

  @override
  State<PixabayApp> createState() => _PixabayAppState();
}

class _PixabayAppState extends State<PixabayApp> {
  // Close the pool and its connections when the app stops.
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(onDetach: () => widget.client?.close());

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final client = widget.client;
    return MaterialApp(
      title: 'Treble × Pixabay',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2EC66D), useMaterial3: true),
      darkTheme: ThemeData(colorSchemeSeed: const Color(0xFF2EC66D), brightness: Brightness.dark, useMaterial3: true),
      home: client == null ? const _MissingKey() : GalleryScreen(client: client),
    );
  }
}

class _MissingKey extends StatelessWidget {
  const _MissingKey();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Treble × Pixabay')),
      body: const Padding(
        padding: EdgeInsets.all(24),
        child: SelectableText(
          'This app needs a Pixabay API key.\n\n'
          '1. Sign up at https://pixabay.com and open https://pixabay.com/api/docs/ to see your key.\n'
          '2. Copy pixabay.example.json to pixabay.json and add your key.\n'
          '3. Run: flutter run --dart-define-from-file=pixabay.json',
        ),
      ),
    );
  }
}
