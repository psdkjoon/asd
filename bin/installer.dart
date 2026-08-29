import 'dart:convert';
import 'dart:io';

// ===================== Entry Point =====================

Future<void> main(List<String> arguments) async {
  try {
    await runInstaller(arguments);
  } on FileSystemException catch (e) {
    final handled = await maybeRetrySudo(e, arguments);
    if (handled) return;
    if (Platform.isWindows && isPermissionError(e)) {
      stderr.writeln('Error: Permission denied: ${e.path ?? ''}');
      stderr.writeln('Try running this from an Administrator (elevated) terminal.');
    } else {
      stderr.writeln('Error: ${e.message}${e.path != null ? ': ${e.path}' : ''}');
    }
    exitCode = 1;
  } on AsdInstallException catch (e) {
    stderr.writeln('Error: ${e.message}');
    exitCode = 1;
  } catch (e) {
    stderr.writeln('Error: $e');
    exitCode = 1;
  }
}

class AsdInstallException implements Exception {
  final String message;
  AsdInstallException(this.message);
  @override
  String toString() => message;
}

bool isPermissionError(FileSystemException e) {
  final code = e.osError?.errorCode;
  return code == 13 || code == 1 || code == 5;
}

Future<bool> maybeRetrySudo(FileSystemException e, List<String> args) async {
  if (!isPermissionError(e)) return false;
  if (!(Platform.isLinux || Platform.isMacOS)) return false;
  if (Platform.environment['ASD_SUDO_REEXEC'] == '1') return false;
  stderr.writeln('Permission denied, retrying with sudo ...');
  final env = Map<String, String>.from(Platform.environment);
  env['ASD_SUDO_REEXEC'] = '1';
  try {
    final process = await Process.start(
      'sudo',
      [Platform.resolvedExecutable, ...args],
      environment: env,
      mode: ProcessStartMode.inheritStdio,
    );
    exitCode = await process.exitCode;
    return true;
  } on ProcessException {
    stderr.writeln('Error: sudo is not available or was denied.');
    exitCode = 1;
    return true;
  }
}

// ===================== Embedded Payload =====================

// Replaced with the base64-encoded asd binary by tool/embed_installer.dart
// as part of the build. Compiling this file directly leaves the payload
// unset and the installer will refuse to run.
const String _embeddedAsdBase64 = '__ASD_BASE64_PLACEHOLDER__';

// ===================== Installer =====================

Future<void> runInstaller(List<String> args) async {
  if (args.isNotEmpty && (args[0] == '--help' || args[0] == '-h')) {
    printUsage();
    return;
  }

  if (_embeddedAsdBase64.startsWith('__ASD_BASE64_PLACEHOLDER')) {
    throw AsdInstallException(
      'This installer was compiled without an embedded asd binary. '
      'Build it via tool/embed_installer.dart (see README) instead of compiling bin/installer.dart directly.',
    );
  }

  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
  final defaultInstallDir = Platform.isWindows
      ? joinPath([Platform.environment['LOCALAPPDATA'] ?? home, 'asd', 'bin'])
      : '/usr/local/bin';
  final installDir = args.isNotEmpty ? args[0] : defaultInstallDir;

  final binaryName = Platform.isWindows ? 'asd.exe' : 'asd';
  final destPath = joinPath([installDir, binaryName]);

  print('Installing asd to $installDir ...');
  await Directory(installDir).create(recursive: true);

  List<int> asdBytes;
  try {
    asdBytes = base64.decode(_embeddedAsdBase64);
  } catch (e) {
    throw AsdInstallException('Embedded asd payload is corrupt: $e');
  }
  await File(destPath).writeAsBytes(asdBytes);

  if (!Platform.isWindows) {
    try {
      await Process.run('chmod', ['755', destPath]);
    } catch (_) {}
  }

  print('Installed: $destPath');
  printHint(installDir);
}

void printHint(String installDir) {
  print('');
  print('Done!');
  final pathEntries = (Platform.environment['PATH'] ?? '').split(Platform.isWindows ? ';' : ':');
  final onPath = pathEntries.contains(installDir);
  if (!onPath) {
    print('Add $installDir to your PATH:');
    if (Platform.isWindows) {
      print('  setx PATH "%PATH%;$installDir"');
      print('  (open a new terminal for this to take effect)');
    } else {
      print('  export PATH="$installDir:\$PATH"');
      print('  Add that line to your ~/.bashrc or ~/.zshrc to make it permanent.');
    }
  }
  print('');
  print('To fetch the package registry (required before first use):');
  print('  asd --update');
}

void printUsage() {
  final defaultDir = Platform.isWindows ? '%LOCALAPPDATA%\\asd\\bin' : '/usr/local/bin';
  print('''
Offline installer for asd (Android SDK Downloader).
The asd binary is embedded inside this executable - nothing is downloaded.

Usage: installer [install_dir]

Arguments:
  install_dir   Directory to install the asd binary into (default: $defaultDir)

Examples:
  ./installer
  sudo ./installer /usr/local/bin
  ./installer ~/.local/bin
''');
}

// ===================== Path Utilities =====================

String joinPath(List<String> parts) => parts.where((p) => p.isNotEmpty).join(Platform.pathSeparator);
