/// Central app identity used by the About dialog and the update checker.
class AppInfo {
  AppInfo._();

  // Gene - Dec, 5, 2026: rename app identity from MagicSoftSQL to QueryBridge
  // static const String appName = 'MagicSoftSQL';
  static const String appName = 'QueryBridge';

  /// Must mirror pubspec.yaml's `version:` (without the `+build` suffix).
  /// The update checker compares this against GitHub release tags, so bump
  /// it in lockstep with pubspec.yaml on every release.
  // Gene - Dec, 5, 2026: bump to 1.0.5 and support STORE_BUILD flag for Microsoft Store
  // static const String appVersion = '1.0.4';
  static const String appVersion = '1.0.5';

  // Gene - Dec, 5, 2026: disable GitHub self-updater in Microsoft Store builds
  static const bool isStoreBuild = bool.fromEnvironment(
    'STORE_BUILD',
    defaultValue: false,
  );
}
