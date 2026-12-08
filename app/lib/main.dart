import 'package:flutter/material.dart';

void main() {
  runApp(const MintMancerApp());
}

/// Root widget of the MintMancer App.
///
/// This is a placeholder until real screens are added: localization arrives
/// with task 13 and the design tokens with task 14.
class MintMancerApp extends StatelessWidget {
  const MintMancerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      title: 'MintMancer',
      home: Scaffold(
        body: Center(child: Text('MintMancer')),
      ),
    );
  }
}
