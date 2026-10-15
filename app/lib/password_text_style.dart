import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// Native fixed-width faces keep password characters aligned on every platform.
TextStyle get passwordTextStyle => TextStyle(
  fontSize: 18,
  fontFamily: switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => 'Menlo',
    TargetPlatform.windows => 'Consolas',
    _ => 'monospace',
  },
  fontFamilyFallback: const ['monospace', 'Courier New', 'Courier'],
);
