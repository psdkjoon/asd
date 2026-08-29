import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  if (args.length != 3) {
    stderr.writeln('Usage: dart run tool/embed_installer.dart <asd-binary> <installer-source> <output-source>');
    exit(1);
  }

  final binaryPath = args[0];
  final installerSourcePath = args[1];
  final outputSourcePath = args[2];

  const placeholder = '__ASD_BASE64_PLACEHOLDER__';

  try {
    final bytes = File(binaryPath).readAsBytesSync();
    final base64Payload = base64.encode(bytes);
    final source = File(installerSourcePath).readAsStringSync();

    if (!source.contains(placeholder)) {
      stderr.writeln('Error: placeholder "$placeholder" not found in $installerSourcePath');
      exit(1);
    }

    final replaced = source.replaceFirst(placeholder, base64Payload);
    File(outputSourcePath).writeAsStringSync(replaced);
    stderr.writeln('Embedded ${bytes.length} bytes from $binaryPath into $outputSourcePath');
  } catch (e) {
    stderr.writeln('Error: $e');
    exit(1);
  }
}
