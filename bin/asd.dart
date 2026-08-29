import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// ===================== Configuration =====================

class AsdConfig {
  final String sdkRoot;
  final String csvFile;
  final String csvUrl;
  AsdConfig({required this.sdkRoot, required this.csvFile, required this.csvUrl});
}

class AsdException implements Exception {
  final String message;
  AsdException(this.message);
  @override
  String toString() => message;
}

// ===================== Entry Point =====================

Future<void> main(List<String> arguments) async {
  try {
    await runAsd(arguments);
  } on FileSystemException catch (e) {
    final handled = await _maybeRetryWithSudo(e, arguments);
    if (handled) return;
    if (Platform.isWindows && _isPermissionError(e)) {
      stderr.writeln('Error: Permission denied: ${e.path ?? ''}');
      stderr.writeln('Try running this command from an Administrator terminal.');
    } else {
      stderr.writeln('Error: ${e.message}${e.path != null ? ': ${e.path}' : ''}');
    }
    exitCode = 1;
  } on AsdException catch (e) {
    stderr.writeln('Error: ${e.message}');
    exitCode = 1;
  } catch (e) {
    stderr.writeln('Error: $e');
    exitCode = 1;
  }
}

bool _isPermissionError(FileSystemException e) {
  final code = e.osError?.errorCode;
  return code == 13 || code == 1 || code == 5;
}

Future<bool> _maybeRetryWithSudo(FileSystemException e, List<String> args) async {
  if (!_isPermissionError(e)) return false;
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

Future<void> runAsd(List<String> args) async {
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
  final sdkRoot = Platform.environment['ANDROID_HOME'] ?? joinPath([home, 'dev', 'Android', 'Sdk']);
  final csvFile = Platform.environment['ASD_CSV'] ?? joinPath([home, '.cache', 'asd', 'myket.csv']);
  final config = AsdConfig(
    sdkRoot: sdkRoot,
    csvFile: csvFile,
    csvUrl: 'https://maven.myket.ir/sdk-archives.csv',
  );

  if (args.isEmpty) {
    printUsage();
    return;
  }

  final cmd = args[0];
  switch (cmd) {
    case '--list':
    case '-l':
      await doList(config, args.length > 1 ? args[1] : '');
      break;
    case '--installed':
    case '-i':
      await doInstalled(config, args.length > 1 ? args[1] : '');
      break;
    case '--remove':
    case '-rm':
      if (args.length < 2) throw AsdException('--remove requires a package name.');
      await doRemove(config, args[1]);
      break;
    case '--fix':
    case '-f':
      await doFix(config, args.length > 1 ? args[1] : '');
      break;
    case '--update':
    case '-up':
      await doUpdate(config);
      break;
    case '--verify':
    case '-v':
      if (args.length < 2) throw AsdException('--verify requires a package name.');
      await doVerify(config, args[1], args.length > 2 ? args[2] : '');
      break;
    case '--help':
    case '-h':
      printUsage();
      break;
    default:
      if (cmd.startsWith('-')) {
        throw AsdException("Unknown option '$cmd'");
      }
      await doInstall(config, cmd, args.length > 1 ? args[1] : '');
  }
}

void printUsage() {
  print('''
Usage: asd <command> [args]

Commands:
  asd <name> [version]          Download and install an SDK component
  asd --list, -l [name]         List available packages (optionally filter by name)
  asd --installed, -i [name]    List installed SDK components (optionally filter by name)
  asd --remove, -rm <name>      Remove an installed SDK component
  asd --fix, -f [name]          Repair broken or missing packages (optionally fix by name)
  asd --update, -up             Update the package registry from remote
  asd --verify, -v <name>       Verify checksum of an installed component (if available)
  asd --help, -h                Show this help message

Environment:
  ANDROID_HOME       Android SDK root directory (default: ~/dev/Android/Sdk)
  ASD_CSV            Path to the CSV package registry (default: ~/.cache/asd/myket.csv)
  ASD_CONNECTIONS    Parallel download connections (default: 8)
  ASD_SKIP_CHECKSUM  Set to 1 to always skip checksum verification

Bypassing sudo:
  Set ASD_CSV and ANDROID_HOME to writable paths to avoid sudo entirely:
    export ASD_CSV=~/.local/share/asd/myket.csv
    export ANDROID_HOME=~/.local/share/android-sdk
    asd --update

Examples:
  asd ndk                         Install latest NDK
  asd ndk 27.0.12077973           Install specific NDK version
  asd build-tools 37.0.0-rc2      Install specific build-tools
  asd -l ndk                      List all NDK versions
  asd -l                          List all packages
  asd -i                          List all installed components
  asd -i ndk                      List installed NDK components
  asd -rm ndk                     Remove installed NDK
  asd -f ndk                      Fix broken NDK installation
  asd -up                         Update package registry
  asd -v ndk 27.0.12077973        Verify checksum of installed NDK
''');
}

// ===================== Path Utilities =====================

String joinPath(List<String> parts) {
  return parts.where((p) => p.isNotEmpty).join(Platform.pathSeparator);
}

String pathDirname(String path) {
  final normalized = path.replaceAll('\\', '/');
  final idx = normalized.lastIndexOf('/');
  if (idx <= 0) return normalized.startsWith('/') ? '/' : '.';
  return normalized.substring(0, idx);
}

String pathBasename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final trimmed = normalized.endsWith('/') ? normalized.substring(0, normalized.length - 1) : normalized;
  final idx = trimmed.lastIndexOf('/');
  return idx == -1 ? trimmed : trimmed.substring(idx + 1);
}

String formatRow(String a, String b, String c) => '${a.padRight(40)} ${b.padRight(45)} $c';

// ===================== CSV Handling =====================

class PkgEntry {
  final String path;
  final String name;
  final String rev;
  final String url;
  final String checksum;
  PkgEntry(this.path, this.name, this.rev, this.url, this.checksum);
}

Future<List<List<String>>> readCsvRows(String csvFile) async {
  final file = File(csvFile);
  if (!await file.exists()) {
    throw AsdException("CSV file not found at $csvFile. Run 'asd --update' first.");
  }
  try {
    final lines = await file.readAsLines();
    if (lines.isEmpty) return [];
    return lines.skip(1).where((l) => l.trim().isNotEmpty).map((l) => l.split(',')).toList();
  } catch (e) {
    throw AsdException('Failed to read CSV file: $e');
  }
}

PkgEntry? findMatch(List<List<String>> rows, String name, String version) {
  for (final row in rows) {
    if (row.length < 4) continue;
    final path = row[0];
    final matched = version.isNotEmpty
        ? (path == '$name;$version' || (path == name && row.length > 2 && row[2] == version))
        : (path == name || path.startsWith('$name;'));
    if (matched) {
      return PkgEntry(
        path,
        row.length > 1 ? row[1] : '',
        row.length > 2 ? row[2] : '',
        row.length > 3 ? row[3] : '',
        row.length > 5 ? row[5] : '',
      );
    }
  }
  return null;
}

Future<void> ensureCsvAvailable(AsdConfig cfg) async {
  if (await File(cfg.csvFile).exists()) return;
  print('Registry not found locally, fetching ...');
  await doUpdate(cfg);
}

// ===================== HTTP =====================

Future<String> httpGetString(String url) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse(url));
    final response = await request.close();
    if (response.statusCode != 200) {
      throw AsdException('HTTP ${response.statusCode} for $url');
    }
    return await response.transform(utf8.decoder).join();
  } finally {
    client.close(force: true);
  }
}

Future<void> downloadFile(String url, String destPath) async {
  final connections = int.tryParse(Platform.environment['ASD_CONNECTIONS'] ?? '') ?? 8;
  final uri = Uri.parse(url);
  final client = HttpClient();
  try {
    int? totalSize;
    var acceptsRanges = false;
    try {
      final headReq = await client.headUrl(uri);
      final headRes = await headReq.close();
      totalSize = headRes.contentLength > 0 ? headRes.contentLength : null;
      acceptsRanges = headRes.headers.value('accept-ranges')?.toLowerCase() == 'bytes';
      await headRes.drain();
    } catch (_) {
      totalSize = null;
      acceptsRanges = false;
    }

    if (totalSize != null && acceptsRanges && totalSize > 1024 * 1024 && connections > 1) {
      await _downloadRanged(client, uri, destPath, totalSize, connections);
    } else {
      await _downloadSingle(client, uri, destPath, totalSize);
    }
  } catch (e) {
    throw AsdException('Download failed: $e');
  } finally {
    client.close(force: true);
  }
}

Future<void> _downloadSingle(HttpClient client, Uri uri, String destPath, int? totalSize) async {
  final request = await client.getUrl(uri);
  final response = await request.close();
  if (response.statusCode != 200) {
    throw AsdException('HTTP ${response.statusCode} for $uri');
  }
  final sink = File(destPath).openWrite();
  var received = 0;
  try {
    await for (final chunk in response) {
      sink.add(chunk);
      received += chunk.length;
      _printProgress(received, totalSize);
    }
  } finally {
    await sink.close();
  }
  stdout.writeln();
}

Future<void> _downloadRanged(HttpClient client, Uri uri, String destPath, int totalSize, int connections) async {
  final chunkSize = (totalSize / connections).ceil();
  final received = List<int>.filled(connections, 0);
  var lastPrint = DateTime.now();

  void reportProgress() {
    final now = DateTime.now();
    if (now.difference(lastPrint).inMilliseconds < 200) return;
    lastPrint = now;
    final sum = received.fold<int>(0, (a, b) => a + b);
    _printProgress(sum, totalSize);
  }

  final partPaths = <String>[];
  final futures = <Future<void>>[];
  for (var i = 0; i < connections; i++) {
    final start = i * chunkSize;
    if (start >= totalSize) break;
    final rawEnd = start + chunkSize - 1;
    final end = rawEnd < totalSize - 1 ? rawEnd : totalSize - 1;
    final partPath = '$destPath.part$i';
    partPaths.add(partPath);
    futures.add(_downloadChunkToFile(client, uri, partPath, start, end, i, received, reportProgress));
  }
  await Future.wait(futures);
  stdout.writeln();

  final sink = File(destPath).openWrite();
  try {
    for (final partPath in partPaths) {
      await sink.addStream(File(partPath).openRead());
    }
  } finally {
    await sink.close();
  }
  for (final partPath in partPaths) {
    try {
      await File(partPath).delete();
    } catch (_) {}
  }
}

Future<void> _downloadChunkToFile(HttpClient client, Uri uri, String partPath, int start, int end, int index,
    List<int> received, void Function() onProgress) async {
  final request = await client.getUrl(uri);
  request.headers.set('range', 'bytes=$start-$end');
  final response = await request.close();
  if (response.statusCode != 206 && response.statusCode != 200) {
    throw AsdException('HTTP ${response.statusCode} for chunk $index of $uri');
  }
  final sink = File(partPath).openWrite();
  try {
    await for (final chunk in response) {
      sink.add(chunk);
      received[index] += chunk.length;
      onProgress();
    }
  } finally {
    await sink.close();
  }
}

void _printProgress(int received, int? total) {
  if (total != null && total > 0) {
    final pct = (received / total * 100).clamp(0, 100).toStringAsFixed(1);
    stdout.write('\rDownloading... $pct% (${_humanSize(received)} / ${_humanSize(total)})');
  } else {
    stdout.write('\rDownloading... ${_humanSize(received)}');
  }
}

String _humanSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB'];
  double size = bytes.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  return '${size.toStringAsFixed(1)}${units[unit]}';
}

// ===================== SHA-1 =====================

Future<String> sha1OfFile(String path) async {
  try {
    final sha1 = _Sha1();
    final stream = File(path).openRead();
    await for (final chunk in stream) {
      sha1.add(chunk);
    }
    return sha1.digestHex();
  } catch (e) {
    throw AsdException('Failed to compute checksum: $e');
  }
}

class _Sha1 {
  final Uint8List _blockBuf = Uint8List(64);
  int _blockLen = 0;
  int _length = 0;
  int _h0 = 0x67452301, _h1 = 0xEFCDAB89, _h2 = 0x98BADCFE, _h3 = 0x10325476, _h4 = 0xC3D2E1F0;

  void add(List<int> data) {
    _length += data.length;
    _addRaw(data);
  }

  String digestHex() {
    final bitLength = _length * 8;
    final padding = <int>[0x80];
    final totalLenSoFar = _blockLen + 1;
    final zerosNeeded = ((56 - totalLenSoFar) % 64 + 64) % 64;
    padding.addAll(List.filled(zerosNeeded, 0));
    for (var shift = 56; shift >= 0; shift -= 8) {
      padding.add((bitLength >> shift) & 0xFF);
    }
    _addRaw(padding);
    final result = StringBuffer();
    for (final h in [_h0, _h1, _h2, _h3, _h4]) {
      result.write(h.toRadixString(16).padLeft(8, '0'));
    }
    return result.toString();
  }

  void _addRaw(List<int> data) {
    var offset = 0;
    if (_blockLen > 0) {
      final needed = 64 - _blockLen;
      final take = data.length < needed ? data.length : needed;
      _blockBuf.setRange(_blockLen, _blockLen + take, data, 0);
      _blockLen += take;
      offset += take;
      if (_blockLen == 64) {
        _processBlock(_blockBuf);
        _blockLen = 0;
      }
    }
    while (offset + 64 <= data.length) {
      _processBlock(data.sublist(offset, offset + 64));
      offset += 64;
    }
    if (offset < data.length) {
      final remaining = data.length - offset;
      _blockBuf.setRange(0, remaining, data, offset);
      _blockLen = remaining;
    }
  }

  void _processBlock(List<int> block) {
    final w = List<int>.filled(80, 0);
    for (var i = 0; i < 16; i++) {
      w[i] = (block[i * 4] << 24) | (block[i * 4 + 1] << 16) | (block[i * 4 + 2] << 8) | block[i * 4 + 3];
    }
    for (var i = 16; i < 80; i++) {
      final v = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];
      w[i] = _rotl(v, 1);
    }
    var a = _h0, b = _h1, c = _h2, d = _h3, e = _h4;
    for (var i = 0; i < 80; i++) {
      int f, k;
      if (i < 20) {
        f = (b & c) | ((~b & 0xFFFFFFFF) & d);
        k = 0x5A827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ED9EBA1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8F1BBCDC;
      } else {
        f = b ^ c ^ d;
        k = 0xCA62C1D6;
      }
      final temp = (_rotl(a, 5) + f + e + k + w[i]) & 0xFFFFFFFF;
      e = d;
      d = c;
      c = _rotl(b, 30);
      b = a;
      a = temp;
    }
    _h0 = (_h0 + a) & 0xFFFFFFFF;
    _h1 = (_h1 + b) & 0xFFFFFFFF;
    _h2 = (_h2 + c) & 0xFFFFFFFF;
    _h3 = (_h3 + d) & 0xFFFFFFFF;
    _h4 = (_h4 + e) & 0xFFFFFFFF;
  }

  int _rotl(int x, int n) => ((x << n) | (x >> (32 - n))) & 0xFFFFFFFF;
}

// ===================== ZIP Extraction =====================

const int _eocdSig = 0x06054b50;
const int _cdSig = 0x02014b50;
const int _lfhSig = 0x04034b50;
const int _zip64LocatorSig = 0x07064b50;

class _ZipEntry {
  final String name;
  final int compressionMethod;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  _ZipEntry(this.name, this.compressionMethod, this.compressedSize, this.uncompressedSize, this.localHeaderOffset);
}

int _readU16(Uint8List bytes, int offset) => ByteData.sublistView(bytes, offset, offset + 2).getUint16(0, Endian.little);
int _readU32(Uint8List bytes, int offset) => ByteData.sublistView(bytes, offset, offset + 4).getUint32(0, Endian.little);
int _readU64(Uint8List bytes, int offset) => ByteData.sublistView(bytes, offset, offset + 8).getUint64(0, Endian.little);

Future<void> extractZip(String zipPath, String destDir) async {
  final file = await File(zipPath).open();
  try {
    final fileLength = await file.length();
    final searchLen = fileLength < (22 + 65536) ? fileLength : (22 + 65536);
    await file.setPosition(fileLength - searchLen);
    final tail = await file.read(searchLen);

    var eocdOffset = -1;
    for (var i = tail.length - 22; i >= 0; i--) {
      if (_readU32(tail, i) == _eocdSig) {
        eocdOffset = i;
        break;
      }
    }
    if (eocdOffset == -1) {
      throw AsdException('Invalid archive: end-of-central-directory record not found.');
    }

    var totalEntries = _readU16(tail, eocdOffset + 10);
    var cdSize = _readU32(tail, eocdOffset + 12);
    var cdOffset = _readU32(tail, eocdOffset + 16);

    if (totalEntries == 0xFFFF || cdOffset == 0xFFFFFFFF) {
      final locatorOffset = eocdOffset - 20;
      if (locatorOffset >= 0 && _readU32(tail, locatorOffset) == _zip64LocatorSig) {
        final zip64EocdOffset = _readU64(tail, locatorOffset + 8);
        await file.setPosition(zip64EocdOffset);
        final zip64Header = await file.read(56);
        totalEntries = _readU64(zip64Header, 32);
        cdSize = _readU64(zip64Header, 40);
        cdOffset = _readU64(zip64Header, 48);
      }
    }

    await file.setPosition(cdOffset);
    final cdBytes = await file.read(cdSize);

    final entries = <_ZipEntry>[];
    var pos = 0;
    while (pos + 46 <= cdBytes.length) {
      if (_readU32(cdBytes, pos) != _cdSig) break;
      final compressionMethod = _readU16(cdBytes, pos + 10);
      var compressedSize = _readU32(cdBytes, pos + 20);
      var uncompressedSize = _readU32(cdBytes, pos + 24);
      final nameLen = _readU16(cdBytes, pos + 28);
      final extraLen = _readU16(cdBytes, pos + 30);
      final commentLen = _readU16(cdBytes, pos + 32);
      var localHeaderOffset = _readU32(cdBytes, pos + 42);
      final nameBytes = cdBytes.sublist(pos + 46, pos + 46 + nameLen);
      final name = utf8.decode(nameBytes, allowMalformed: true);

      if (compressedSize == 0xFFFFFFFF || uncompressedSize == 0xFFFFFFFF || localHeaderOffset == 0xFFFFFFFF) {
        final extraBytes = cdBytes.sublist(pos + 46 + nameLen, pos + 46 + nameLen + extraLen);
        var extraPos = 0;
        while (extraPos + 4 <= extraBytes.length) {
          final headerId = _readU16(extraBytes, extraPos);
          final dataSize = _readU16(extraBytes, extraPos + 2);
          if (headerId == 0x0001) {
            var fieldPos = extraPos + 4;
            if (uncompressedSize == 0xFFFFFFFF && fieldPos + 8 <= extraBytes.length) {
              uncompressedSize = _readU64(extraBytes, fieldPos);
              fieldPos += 8;
            }
            if (compressedSize == 0xFFFFFFFF && fieldPos + 8 <= extraBytes.length) {
              compressedSize = _readU64(extraBytes, fieldPos);
              fieldPos += 8;
            }
            if (localHeaderOffset == 0xFFFFFFFF && fieldPos + 8 <= extraBytes.length) {
              localHeaderOffset = _readU64(extraBytes, fieldPos);
              fieldPos += 8;
            }
          }
          extraPos += 4 + dataSize;
        }
      }

      entries.add(_ZipEntry(name, compressionMethod, compressedSize, uncompressedSize, localHeaderOffset));
      pos += 46 + nameLen + extraLen + commentLen;
    }

    for (final entry in entries) {
      await _extractEntry(file, entry, destDir);
    }
  } catch (e) {
    throw AsdException('Extraction failed: $e');
  } finally {
    await file.close();
  }
}

Future<void> _extractEntry(RandomAccessFile file, _ZipEntry entry, String destDir) async {
  final normalizedName = entry.name.replaceAll('\\', '/');
  if (normalizedName.isEmpty || normalizedName.startsWith('/') || normalizedName.contains('..')) {
    return;
  }
  final outPath = joinPath([destDir, normalizedName]);

  if (normalizedName.endsWith('/')) {
    await Directory(outPath).create(recursive: true);
    return;
  }

  await file.setPosition(entry.localHeaderOffset);
  final localHeader = await file.read(30);
  if (_readU32(localHeader, 0) != _lfhSig) {
    throw AsdException('Invalid local file header for $normalizedName');
  }
  final nameLen = _readU16(localHeader, 26);
  final extraLen = _readU16(localHeader, 28);
  final dataOffset = entry.localHeaderOffset + 30 + nameLen + extraLen;
  await file.setPosition(dataOffset);
  final compressedBytes = await file.read(entry.compressedSize);

  List<int> outBytes;
  if (entry.compressionMethod == 0) {
    outBytes = compressedBytes;
  } else if (entry.compressionMethod == 8) {
    outBytes = const ZLibDecoder(raw: true).convert(compressedBytes);
  } else {
    throw AsdException('Unsupported compression method ${entry.compressionMethod} for $normalizedName');
  }

  await Directory(pathDirname(outPath)).create(recursive: true);
  await File(outPath).writeAsBytes(outBytes);
}

Future<void> flattenSingleSubdir(String destDir) async {
  final dir = Directory(destDir);
  final entries = await dir.list(followLinks: false).toList();
  if (entries.length == 1 && entries.first is Directory) {
    final sub = entries.first as Directory;
    final subEntries = await sub.list(followLinks: false).toList();
    for (final e in subEntries) {
      final newPath = joinPath([destDir, pathBasename(e.path)]);
      if (e is File) {
        await e.rename(newPath);
      } else if (e is Directory) {
        await e.rename(newPath);
      } else if (e is Link) {
        await e.rename(newPath);
      }
    }
    await sub.delete();
  }
}

// ===================== package.xml Handling =====================

class PkgXmlInfo {
  final String path;
  final String name;
  final String version;
  PkgXmlInfo(this.path, this.name, this.version);
}

Future<PkgXmlInfo?> parsePackageXml(File file) async {
  try {
    final content = await file.readAsString();
    final pathMatch = RegExp(r'<localPackage[^>]*\spath="([^"]*)"').firstMatch(content);
    if (pathMatch == null) return null;
    final nameMatch = RegExp(r'<display-name>([^<]*)</display-name>').firstMatch(content);
    final major = RegExp(r'<major>([^<]*)</major>').firstMatch(content)?.group(1) ?? '0';
    final minor = RegExp(r'<minor>([^<]*)</minor>').firstMatch(content)?.group(1) ?? '0';
    final micro = RegExp(r'<micro>([^<]*)</micro>').firstMatch(content)?.group(1) ?? '0';
    return PkgXmlInfo(pathMatch.group(1)!, nameMatch?.group(1) ?? '', '$major.$minor.$micro');
  } catch (_) {
    return null;
  }
}

Future<void> writePackageXml(String destDir, String path, String name, String rev) async {
  final parts = rev.split('.');
  final major = parts.isNotEmpty ? parts[0] : '0';
  final minor = parts.length > 1 ? parts[1] : '0';
  final micro = parts.length > 2 ? parts[2] : '0';
  final xml = '''<?xml version="1.0" encoding="UTF-8"?>
<ns2:repository xmlns:ns2="http://schemas.android.com/repository/android/common/02">
    <localPackage path="$path">
        <revision>
            <major>$major</major>
            <minor>$minor</minor>
            <micro>$micro</micro>
        </revision>
        <display-name>$name</display-name>
    </localPackage>
</ns2:repository>
''';
  try {
    await File(joinPath([destDir, 'package.xml'])).writeAsString(xml);
  } catch (e) {
    throw AsdException('Failed to write package.xml: $e');
  }
}

Future<int> countNonXmlFiles(Directory dir) async {
  var count = 0;
  try {
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File && !entity.path.endsWith('package.xml')) count++;
    }
  } catch (_) {}
  return count;
}

// ===================== Commands =====================

Future<void> doList(AsdConfig cfg, String filter) async {
  final rows = await readCsvRows(cfg.csvFile);
  final lines = <String>{};
  for (final row in rows) {
    if (row.length < 3) continue;
    final path = row[0], name = row[1], ver = row[2];
    if (filter.isEmpty || path == filter || path.startsWith('$filter;') || name.contains(filter)) {
      lines.add(formatRow(path, name, ver));
    }
  }
  print(formatRow('PACKAGE', 'NAME', 'VERSION'));
  final sorted = lines.toList()..sort();
  for (final l in sorted) {
    print(l);
  }
}

Future<void> doInstalled(AsdConfig cfg, String filter) async {
  final rootDir = Directory(cfg.sdkRoot);
  if (!await rootDir.exists()) {
    print('SDK root not found at ${cfg.sdkRoot}');
    return;
  }
  final lines = <String>{};
  try {
    await for (final entity in rootDir.list(recursive: true, followLinks: false)) {
      if (entity is File && entity.path.endsWith('package.xml')) {
        final info = await parsePackageXml(entity);
        if (info == null) continue;
        if (filter.isEmpty || info.path == filter || info.path.startsWith('$filter;')) {
          lines.add(formatRow(info.path, info.name, info.version));
        }
      }
    }
  } catch (e) {
    throw AsdException('Failed to scan SDK root: $e');
  }
  if (lines.isEmpty) return;
  print(formatRow('PACKAGE', 'NAME', 'VERSION'));
  final sorted = lines.toList()..sort();
  for (final l in sorted) {
    print(l);
  }
}

Future<void> doUpdate(AsdConfig cfg) async {
  final dir = Directory(pathDirname(cfg.csvFile));
  if (!await dir.exists()) {
    print('Creating ${dir.path} ...');
    await dir.create(recursive: true);
  }
  print('Fetching registry from ${cfg.csvUrl} ...');
  String body;
  try {
    body = await httpGetString(cfg.csvUrl);
  } catch (e) {
    throw AsdException('Failed to download registry: $e');
  }
  final lines = const LineSplitter().convert(body);
  if (lines.isEmpty) {
    throw AsdException('Registry response was empty.');
  }
  print('Filtering for Linux packages ...');
  final filtered = <String>[lines.first];
  for (final line in lines.skip(1)) {
    if (line.trim().isEmpty) continue;
    final lower = line.toLowerCase();
    if (!lower.contains('windows') && !lower.contains('macos') && !lower.contains('darwin')) {
      filtered.add(line);
    }
  }
  try {
    await File(cfg.csvFile).writeAsString('${filtered.join('\n')}\n');
  } catch (e) {
    throw AsdException('Failed to write CSV file: $e');
  }
  print('Registry installed. ${filtered.length - 1} Linux packages available.');
}

Future<void> doInstall(AsdConfig cfg, String name, String version) async {
  await ensureCsvAvailable(cfg);
  final rows = await readCsvRows(cfg.csvFile);
  final match = findMatch(rows, name, version);
  if (match == null) {
    throw AsdException("Package '$name' (Version: ${version.isEmpty ? 'latest' : version}) not found.");
  }

  final destDir = joinPath([cfg.sdkRoot, ...match.path.split(';')]);
  print('Downloading: ${match.name} (${match.rev})');
  print('Path: $destDir');

  final tempDir = await Directory.systemTemp.createTemp('asd_');
  final tempZip = joinPath([tempDir.path, 'package.zip']);
  try {
    await downloadFile(match.url, tempZip);

    final skipChecksum = Platform.environment['ASD_SKIP_CHECKSUM'] == '1';
    if (match.checksum.isNotEmpty && !skipChecksum) {
      print('Verifying checksum ...');
      final actual = await sha1OfFile(tempZip);
      if (actual.toLowerCase() != match.checksum.toLowerCase()) {
        throw AsdException('Checksum mismatch! Expected ${match.checksum}, got $actual');
      }
      print('Checksum OK.');
    }

    print('Extracting ...');
    await Directory(destDir).create(recursive: true);
    await extractZip(tempZip, destDir);
    await flattenSingleSubdir(destDir);

    print('Generating package.xml ...');
    await writePackageXml(destDir, match.path, match.name, match.rev);

    print('Done! ${match.name} installed successfully.');
  } finally {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  }
}

Future<void> doRemove(AsdConfig cfg, String name) async {
  await ensureCsvAvailable(cfg);
  final rows = await readCsvRows(cfg.csvFile);
  final paths = <String>{};
  for (final row in rows) {
    if (row.isEmpty) continue;
    if (row[0] == name || row[0].startsWith('$name;')) paths.add(row[0]);
  }
  if (paths.isEmpty) {
    throw AsdException("No packages matching '$name' found in registry.");
  }
  var found = false;
  for (final path in paths) {
    final target = Directory(joinPath([cfg.sdkRoot, ...path.split(';')]));
    if (await target.exists()) {
      print('Removing ${target.path} ...');
      try {
        await target.delete(recursive: true);
      } catch (e) {
        throw AsdException('Failed to remove ${target.path}: $e');
      }
      found = true;
    }
  }
  if (!found) {
    throw AsdException("No installed components found for '$name'.");
  }
  print("Done! '$name' removed.");
}

Future<void> doFix(AsdConfig cfg, String name) async {
  await ensureCsvAvailable(cfg);
  final rootDir = Directory(cfg.sdkRoot);
  if (!await rootDir.exists()) {
    print('SDK root not found at ${cfg.sdkRoot}');
    return;
  }

  if (name.isEmpty) {
    print('Checking all installed packages for issues ...');
    var fixed = 0, failed = 0, allOk = true;
    final xmlFiles = <File>[];
    await for (final entity in rootDir.list(recursive: true, followLinks: false)) {
      if (entity is File && entity.path.endsWith('package.xml')) xmlFiles.add(entity);
    }
    for (final xmlFile in xmlFiles) {
      final info = await parsePackageXml(xmlFile);
      if (info == null) continue;
      final dir = Directory(pathDirname(xmlFile.path));
      final contentCount = await countNonXmlFiles(dir);
      if (contentCount == 0) {
        allOk = false;
        print('Fixing: ${info.name} (${info.version}) ...');
        try {
          await dir.delete(recursive: true);
          await doInstall(cfg, info.path, info.version);
          fixed++;
        } catch (e) {
          print('Error: Failed to fix ${info.name} (${info.version}): $e');
          failed++;
        }
      }
    }
    if (allOk) {
      print('All packages OK.');
    } else {
      print('Fixed $fixed package(s).${failed > 0 ? ' Failed: $failed.' : ''}');
    }
  } else {
    File? found;
    await for (final entity in rootDir.list(recursive: true, followLinks: false)) {
      if (entity is File && entity.path.endsWith('package.xml') && entity.path.contains(name)) {
        found = entity;
        break;
      }
    }
    if (found == null) {
      throw AsdException("No installed package matching '$name'.");
    }
    final info = await parsePackageXml(found);
    if (info == null) {
      throw AsdException('Failed to parse package metadata for $name.');
    }
    final dir = Directory(pathDirname(found.path));
    final contentCount = await countNonXmlFiles(dir);
    if (contentCount == 0) {
      print('Issue: No content files found in ${dir.path}');
      print('Reinstalling: ${info.name} (${info.version}) ...');
      try {
        await dir.delete(recursive: true);
        await doInstall(cfg, info.path, info.version);
        print('Done! ${info.name} (${info.version}) repaired.');
      } catch (e) {
        throw AsdException('Failed to repair ${info.name} (${info.version}): $e');
      }
    } else {
      print('${info.name} (${info.version}) is OK.');
    }
  }
}

Future<void> doVerify(AsdConfig cfg, String name, String version) async {
  await ensureCsvAvailable(cfg);
  final rows = await readCsvRows(cfg.csvFile);
  final match = findMatch(rows, name, version);
  if (match == null) {
    throw AsdException("Package '$name' (Version: ${version.isEmpty ? 'latest' : version}) not found in registry.");
  }
  final destDir = joinPath([cfg.sdkRoot, ...match.path.split(';')]);
  if (!await Directory(destDir).exists()) {
    throw AsdException('${match.name} is not installed at $destDir');
  }
  if (match.checksum.isEmpty) {
    print('No checksum available in registry for ${match.name}.');
    return;
  }
  print('Downloading archive to verify checksum ...');
  final tempDir = await Directory.systemTemp.createTemp('asd_verify_');
  final tempFile = joinPath([tempDir.path, 'verify.zip']);
  try {
    await downloadFile(match.url, tempFile);
    final actual = await sha1OfFile(tempFile);
    print('Registry checksum:   ${match.checksum}');
    print('Downloaded checksum: $actual');
    if (actual.toLowerCase() == match.checksum.toLowerCase()) {
      print('Checksum OK. Archive is authentic.');
    } else {
      throw AsdException('Checksum mismatch! Archive may be corrupted or tampered with.');
    }
  } finally {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  }
}
