// Gene - Dec, 4, 2026: Build native/xml_scanner_rs during Dart/Flutter builds and register the CodeAsset.
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

const String _assetName = 'src/native/xml_scanner.g.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) {
      return;
    }

    final targetOS = input.config.code.targetOS;
    final targetArch = input.config.code.targetArchitecture;
    final targetSpec = _rustTarget(targetOS, targetArch);
    if (targetSpec == null) {
      stderr.writeln(
        'xml_scanner_rs: unsupported target ${targetOS.name}/${targetArch.name}; using Dart fallback.',
      );
      return;
    }

    final packageRoot = Directory.fromUri(input.packageRoot);
    final crateDir = Directory('${packageRoot.path}/native/xml_scanner_rs');
    final manifestFile = File('${crateDir.path}/Cargo.toml');
    final headerFile = File('${packageRoot.path}/src/xml_scanner.h');

    _registerDependencies(output, manifestFile, crateDir, headerFile);

    final cargoPath = _findCargo();
    if (cargoPath == null) {
      if (Platform.environment['REQUIRE_RUST_SCANNER'] == '1') {
        throw StateError(
          'cargo not found and REQUIRE_RUST_SCANNER=1 is set.',
        );
      }
      stderr.writeln(
        'xml_scanner_rs: cargo not found; skipping native build (Dart fallback active).',
      );
      return;
    }

    final (rustTriple, libFileName) = targetSpec;
    final cargoTargetDir = Directory.fromUri(
      input.outputDirectoryShared.resolve('cargo_target/$rustTriple/'),
    );
    await cargoTargetDir.create(recursive: true);

    final env = Map<String, String>.from(Platform.environment);
    final cargoBinDir = File(cargoPath).parent.path;
    final pathSep = Platform.isWindows ? ';' : ':';
    final pathKey = _existingPathKey(env);
    final currentPath = env[pathKey] ?? '';
    env[pathKey] =
        currentPath.isEmpty ? cargoBinDir : '$cargoBinDir$pathSep$currentPath';
    env['CARGO_TARGET_DIR'] = cargoTargetDir.path;
    if (targetOS == OS.macOS) {
      env['MACOSX_DEPLOYMENT_TARGET'] ??= '12.0';
    }

    final result = await Process.run(
      cargoPath,
      [
        'build',
        '--release',
        '--manifest-path',
        manifestFile.path,
        '--target',
        rustTriple,
      ],
      workingDirectory: crateDir.path,
      environment: env,
    );

    if (result.exitCode != 0) {
      throw ProcessException(
        cargoPath,
        ['build', '--release', '--target', rustTriple],
        'Rust build failed (exit ${result.exitCode}):\n${result.stdout}\n${result.stderr}',
        result.exitCode,
      );
    }

    final builtLib = File(
      '${cargoTargetDir.path}/$rustTriple/release/$libFileName',
    );
    if (!builtLib.existsSync()) {
      throw FileSystemException(
        'Expected compiled library not found',
        builtLib.path,
      );
    }

    final outLibUri = input.outputDirectory.resolve(libFileName);
    await builtLib.copy(outLibUri.toFilePath());

    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: _assetName,
        linkMode: DynamicLoadingBundled(),
        file: outLibUri,
      ),
    );
  });
}

(String, String)? _rustTarget(OS os, Architecture arch) {
  if (os == OS.macOS) {
    if (arch == Architecture.arm64) {
      return ('aarch64-apple-darwin', 'libxml_scanner_rs.dylib');
    }
    if (arch == Architecture.x64) {
      return ('x86_64-apple-darwin', 'libxml_scanner_rs.dylib');
    }
  } else if (os == OS.windows) {
    if (arch == Architecture.x64) {
      return ('x86_64-pc-windows-msvc', 'xml_scanner_rs.dll');
    }
    if (arch == Architecture.arm64) {
      return ('aarch64-pc-windows-msvc', 'xml_scanner_rs.dll');
    }
  } else if (os == OS.linux) {
    if (arch == Architecture.x64) {
      return ('x86_64-unknown-linux-gnu', 'libxml_scanner_rs.so');
    }
    if (arch == Architecture.arm64) {
      return ('aarch64-unknown-linux-gnu', 'libxml_scanner_rs.so');
    }
  }
  return null;
}

String _existingPathKey(Map<String, String> env) {
  for (final k in env.keys) {
    if (k.toUpperCase() == 'PATH') return k;
  }
  return 'PATH';
}

String? _findCargo() {
  final envCargo = Platform.environment['CARGO'];
  if (envCargo != null && envCargo.isNotEmpty && File(envCargo).existsSync()) {
    return envCargo;
  }

  final candidates = <String>[];
  if (Platform.isWindows) {
    final userProfile = Platform.environment['USERPROFILE'];
    if (userProfile != null && userProfile.isNotEmpty) {
      candidates.add('$userProfile\\.cargo\\bin\\cargo.exe');
    }
  } else {
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      candidates.add('$home/.cargo/bin/cargo');
    }
    candidates.add('/opt/homebrew/bin/cargo');
    candidates.add('/usr/local/bin/cargo');
  }

  for (final path in candidates) {
    if (File(path).existsSync()) return path;
  }

  try {
    final res = Process.runSync(
      Platform.isWindows ? 'where' : 'which',
      ['cargo'],
    );
    if (res.exitCode == 0) {
      final first = res.stdout.toString().trim().split(RegExp(r'\r?\n')).first;
      if (first.isNotEmpty && File(first).existsSync()) {
        return first;
      }
    }
  } catch (_) {}

  return null;
}

void _registerDependencies(
  BuildOutputBuilder output,
  File manifestFile,
  Directory crateDir,
  File headerFile,
) {
  if (manifestFile.existsSync()) {
    output.dependencies.add(manifestFile.uri);
  }
  final lockFile = File('${crateDir.path}/Cargo.lock');
  if (lockFile.existsSync()) {
    output.dependencies.add(lockFile.uri);
  }
  if (headerFile.existsSync()) {
    output.dependencies.add(headerFile.uri);
  }
  final srcDir = Directory('${crateDir.path}/src');
  if (srcDir.existsSync()) {
    for (final entity in srcDir.listSync(recursive: true)) {
      if (entity is File && entity.path.endsWith('.rs')) {
        output.dependencies.add(entity.uri);
      }
    }
  }
}
