import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_sql_converter/app_info.dart';

void main() {
  test('app name matches the product name', () {
    // Gene - Dec, 5, 2026: expect QueryBridge after rebrand
    // expect(AppInfo.appName, 'MagicSoftSQL');
    expect(AppInfo.appName, 'QueryBridge');
  });

  test('appVersion mirrors pubspec.yaml version stripped of build metadata',
      () {
    // The update checker compares AppInfo.appVersion against release tags.
    // If this constant lags behind pubspec.yaml, a fresh install re-offers
    // the version it already runs — so the two must move in lockstep.
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match =
        RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml must declare a version');
    final pubspecVersion = match!.group(1)!.split('+').first;
    expect(AppInfo.appVersion, pubspecVersion);
  });

  // Gene - Dec, 5, 2026: enforce msix_version lockstep and default STORE_BUILD flag
  test('msix_version in pubspec.yaml mirrors appVersion with trailing .0', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^\s*msix_version:\s*"?([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)"?',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml must declare msix_version');
    expect(match!.group(1), '${AppInfo.appVersion}.0');
  });

  test('isStoreBuild defaults to false for direct GitHub releases', () {
    expect(AppInfo.isStoreBuild, isFalse);
  });
}
