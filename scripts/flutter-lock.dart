// Run from the repository root after Flutter has resolved pubspec.lock.
// Nix can evaluate this JSON in pure mode, including "flake check --no-build".
import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

void main() {
  final lock = loadYaml(File('apps/flutter/pubspec.lock').readAsStringSync());
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(lock));
}
