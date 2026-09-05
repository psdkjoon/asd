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
  ASD_CONNECTIONS    Max parallel download connections (default: 16)
  ASD_SKIP_CHECKSUM  Set to 1 to always skip checksum verification

Downloads are cached next to the CSV registry (in a "downloads" subfolder) and
resumed automatically after an interrupted or failed download.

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

const int _maxChunkRetries = 5;
const int _minChunkSize = 4 * 1024 * 1024;

class _Progress {
  final int? total;
  int received;
  final DateTime start = DateTime.now();
  DateTime lastSample = DateTime.now();
  int lastSampleReceived = 0;
  double speedBps = 0;
  DateTime lastPrint = DateTime.fromMillisecondsSinceEpoch(0);

  _Progress(this.total, this.received);

  void add(int n) {
    received += n;
    _maybePrint();
  }

  void _maybePrint() {
    final now = DateTime.now();
    if (now.difference(lastPrint).inMilliseconds < 150) return;
    final elapsed = now.difference(lastSample).inMilliseconds;
    if (elapsed >= 400) {
      final delta = received - lastSampleReceived;
      speedBps = delta / (elapsed / 1000);
      lastSample = now;
      lastSampleReceived = received;
    }
    lastPrint = now;
    _render();
  }

  void _render() {
    final speed = '${_humanSize(speedBps.round())}/s';
    if (total != null && total! > 0) {
      final pct = (received / total! * 100).clamp(0, 100).toStringAsFixed(1);
      final remaining = total! - received;
      final eta = speedBps > 1 ? _humanDuration(remaining / speedBps) : '--:--';
      stdout.write(
          '\r\x1b[KDownloading... $pct% (${_humanSize(received)} / ${_humanSize(total!)}) $speed ETA $eta');
    } else {
      stdout.write('\r\x1b[KDownloading... ${_humanSize(received)} $speed');
    }
  }

  void finish() {
    _render();
    stdout.writeln();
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

String _humanDuration(double seconds) {
  if (!seconds.isFinite || seconds < 0) return '--:--';
  final total = seconds.round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  if (h > 0) return '${h}h${m.toString().padLeft(2, '0')}m';
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

Future<void> downloadFile(String url, String destPath) async {
  final connections = int.tryParse(Platform.environment['ASD_CONNECTIONS'] ?? '') ?? 16;
  final uri = Uri.parse(url);
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 20);
  client.idleTimeout = const Duration(seconds: 30);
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

    final effectiveConnections = totalSize != null ? (totalSize / _minChunkSize).ceil().clamp(1, connections) : 1;

    if (totalSize != null && acceptsRanges && totalSize > _minChunkSize && effectiveConnections > 1) {
      await _downloadRanged(client, uri, destPath, totalSize, effectiveConnections);
    } else {
      await _downloadSingleResumable(client, uri, destPath, totalSize, acceptsRanges);
    }
  } on AsdException {
    rethrow;
  } catch (e) {
    throw AsdException('Download failed: $e');
  } finally {
    client.close(force: true);
  }
}

Future<void> _downloadSingleResumable(
    HttpClient client, Uri uri, String destPath, int? totalSize, bool acceptsRanges) async {
  final file = File(destPath);
  var alreadyHave = 0;
  if (acceptsRanges && await file.exists()) {
    alreadyHave = await file.length();
    if (totalSize != null && alreadyHave >= totalSize) return;
  } else if (await file.exists()) {
    await file.delete();
  }

  final progress = _Progress(totalSize, alreadyHave);
  var attempt = 0;
  while (true) {
    try {
      final request = await client.getUrl(uri);
      if (alreadyHave > 0) {
        request.headers.set('range', 'bytes=$alreadyHave-');
      }
      final response = await request.close();
      if (alreadyHave > 0 && response.statusCode == 200) {
        alreadyHave = 0;
        progress.received = 0;
      } else if (response.statusCode != 200 && response.statusCode != 206) {
        throw AsdException('HTTP ${response.statusCode} for $uri');
      }
      final sink = file.openWrite(mode: alreadyHave > 0 ? FileMode.append : FileMode.write);
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          progress.add(chunk.length);
        }
      } finally {
        await sink.close();
      }
      progress.finish();
      return;
    } catch (e) {
      attempt++;
      if (attempt > _maxChunkRetries) {
        throw AsdException('Download failed after $_maxChunkRetries retries: $e');
      }
      alreadyHave = await file.exists() ? await file.length() : 0;
      progress.received = alreadyHave;
      stdout.write('\r\x1b[K');
      stderr.writeln('Connection error, retrying ($attempt/$_maxChunkRetries) ...');
      await Future.delayed(Duration(milliseconds: 500 * attempt));
    }
  }
}

Future<void> _downloadRanged(HttpClient client, Uri uri, String destPath, int totalSize, int connections) async {
  final chunkSize = (totalSize / connections).ceil();
  final chunks = <_ChunkSpec>[];
  for (var i = 0; i < connections; i++) {
    final start = i * chunkSize;
    if (start >= totalSize) break;
    final rawEnd = start + chunkSize - 1;
    final end = rawEnd < totalSize - 1 ? rawEnd : totalSize - 1;
    chunks.add(_ChunkSpec(i, start, end, '$destPath.part$i'));
  }

  var initialReceived = 0;
  for (final c in chunks) {
    final partFile = File(c.partPath);
    if (await partFile.exists()) {
      final size = await partFile.length();
      final expected = c.end - c.start + 1;
      c.done = size.clamp(0, expected);
      initialReceived += c.done;
    }
  }

  final progress = _Progress(totalSize, initialReceived);
  final futures = <Future<void>>[];
  for (final c in chunks) {
    futures.add(_downloadChunkToFile(client, uri, c, progress));
  }
  await Future.wait(futures);
  progress.finish();

  final sink = File(destPath).openWrite();
  try {
    for (final c in chunks) {
      await sink.addStream(File(c.partPath).openRead());
    }
  } finally {
    await sink.close();
  }
  for (final c in chunks) {
    try {
      await File(c.partPath).delete();
    } catch (_) {}
  }
}

class _ChunkSpec {
  final int index;
  final int start;
  final int end;
  final String partPath;
  int done = 0;
  _ChunkSpec(this.index, this.start, this.end, this.partPath);
}

Future<void> _downloadChunkToFile(HttpClient client, Uri uri, _ChunkSpec chunk, _Progress progress) async {
  final expected = chunk.end - chunk.start + 1;
  var attempt = 0;
  while (chunk.done < expected) {
    try {
      final rangeStart = chunk.start + chunk.done;
      final request = await client.getUrl(uri);
      request.headers.set('range', 'bytes=$rangeStart-${chunk.end}');
      final response = await request.close();
      if (response.statusCode != 206 && response.statusCode != 200) {
        throw AsdException('HTTP ${response.statusCode} for chunk ${chunk.index} of $uri');
      }
      final sink = File(chunk.partPath).openWrite(mode: chunk.done > 0 ? FileMode.append : FileMode.write);
      try {
        await for (final part in response) {
          sink.add(part);
          chunk.done += part.length;
          progress.add(part.length);
        }
      } finally {
        await sink.close();
      }
    } catch (e) {
      attempt++;
      if (attempt > _maxChunkRetries) {
        throw AsdException('Chunk ${chunk.index} failed after $_maxChunkRetries retries: $e');
      }
      final partFile = File(chunk.partPath);
      chunk.done = await partFile.exists() ? await partFile.length() : 0;
      await Future.delayed(Duration(milliseconds: 500 * attempt));
    }
  }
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
  final int externalAttributes;
  final int versionMadeBy;
  _ZipEntry(this.name, this.compressionMethod, this.compressedSize, this.uncompressedSize, this.localHeaderOffset,
      this.externalAttributes, this.versionMadeBy);

  int? get unixMode {
    final hostOs = (versionMadeBy >> 8) & 0xFF;
    if (hostOs != 3) return null;
    final mode = (externalAttributes >> 16) & 0xFFFF;
    return mode == 0 ? null : mode;
  }

  bool get isSymlink => (unixMode ?? 0) & 0xF000 == 0xA000;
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
      final versionMadeBy = _readU16(cdBytes, pos + 4);
      final compressionMethod = _readU16(cdBytes, pos + 10);
      var compressedSize = _readU32(cdBytes, pos + 20);
      var uncompressedSize = _readU32(cdBytes, pos + 24);
      final nameLen = _readU16(cdBytes, pos + 28);
      final extraLen = _readU16(cdBytes, pos + 30);
      final commentLen = _readU16(cdBytes, pos + 32);
      final externalAttributes = _readU32(cdBytes, pos + 38);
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

      entries.add(_ZipEntry(
          name, compressionMethod, compressedSize, uncompressedSize, localHeaderOffset, externalAttributes, versionMadeBy));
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
    outBytes = ZLibDecoder(raw: true).convert(compressedBytes);
  } else {
    throw AsdException('Unsupported compression method ${entry.compressionMethod} for $normalizedName');
  }

  await Directory(pathDirname(outPath)).create(recursive: true);

  if (entry.isSymlink && !Platform.isWindows) {
    final target = utf8.decode(outBytes, allowMalformed: true);
    final link = Link(outPath);
    final isExistingLink = await FileSystemEntity.isLink(outPath);
    if (isExistingLink) {
      try {
        await link.delete();
      } catch (_) {}
    } else if (await File(outPath).exists()) {
      try {
        await File(outPath).delete();
      } catch (_) {}
    }
    await link.create(target, recursive: true);
    return;
  }

  await File(outPath).writeAsBytes(outBytes);

  final mode = entry.unixMode;
  if (mode != null && !Platform.isWindows) {
    final perms = (mode & 0x1FF).toRadixString(8).padLeft(3, '0');
    try {
      await Process.run('chmod', [perms, outPath]);
    } catch (_) {}
  }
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

  final cacheDir = joinPath([pathDirname(cfg.csvFile), 'downloads']);
  await Directory(cacheDir).create(recursive: true);
  final safeName = match.path.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final tempZip = joinPath([cacheDir, '$safeName.zip']);

  await downloadFile(match.url, tempZip);

  final skipChecksum = Platform.environment['ASD_SKIP_CHECKSUM'] == '1';
  if (match.checksum.isNotEmpty && !skipChecksum) {
    print('Verifying checksum ...');
    final actual = await sha1OfFile(tempZip);
    if (actual.toLowerCase() != match.checksum.toLowerCase()) {
      try {
        await File(tempZip).delete();
      } catch (_) {}
      throw AsdException('Checksum mismatch! Expected ${match.checksum}, got $actual. Partial file removed, retry the install.');
    }
    print('Checksum OK.');
  }

  print('Extracting ...');
  await Directory(destDir).create(recursive: true);
  await extractZip(tempZip, destDir);
  await flattenSingleSubdir(destDir);

  print('Generating package.xml ...');
  await writePackageXml(destDir, match.path, match.name, match.rev);

  try {
    await File(tempZip).delete();
  } catch (_) {}

  print('Done! ${match.name} installed successfully.');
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

enum _PkgIssue { none, empty, missingXml, notInRegistry, checksumMismatch }

Future<_PkgIssue> _diagnosePackage(AsdConfig cfg, Directory dir, PkgXmlInfo? info, List<List<String>> rows) async {
  if (info == null) return _PkgIssue.missingXml;
  final contentCount = await countNonXmlFiles(dir);
  if (contentCount == 0) return _PkgIssue.empty;
  final match = findMatch(rows, info.path, info.version);
  if (match == null) return _PkgIssue.notInRegistry;
  final skipChecksum = Platform.environment['ASD_SKIP_CHECKSUM'] == '1';
  if (match.checksum.isNotEmpty && !skipChecksum) {
    final safeName = match.path.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final cachedZip = joinPath([pathDirname(cfg.csvFile), 'downloads', '$safeName.zip']);
    if (await File(cachedZip).exists()) {
      final actual = await sha1OfFile(cachedZip);
      if (actual.toLowerCase() != match.checksum.toLowerCase()) return _PkgIssue.checksumMismatch;
    }
  }
  return _PkgIssue.none;
}

String _issueLabel(_PkgIssue issue) {
  switch (issue) {
    case _PkgIssue.empty:
      return 'no content files';
    case _PkgIssue.missingXml:
      return 'unreadable package.xml';
    case _PkgIssue.notInRegistry:
      return 'no longer in registry, skipping';
    case _PkgIssue.checksumMismatch:
      return 'cached archive checksum mismatch';
    case _PkgIssue.none:
      return 'OK';
  }
}

Future<bool> _repairPackage(AsdConfig cfg, Directory dir, PkgXmlInfo info) async {
  try {
    if (await dir.exists()) await dir.delete(recursive: true);
    await doInstall(cfg, info.path, info.version);
    return true;
  } catch (e) {
    print('Error: Failed to fix ${info.name} (${info.version}): $e');
    return false;
  }
}

Future<void> doFix(AsdConfig cfg, String name) async {
  await ensureCsvAvailable(cfg);
  final rootDir = Directory(cfg.sdkRoot);
  if (!await rootDir.exists()) {
    print('SDK root not found at ${cfg.sdkRoot}');
    return;
  }
  final rows = await readCsvRows(cfg.csvFile);

  if (name.isEmpty) {
    print('Checking all installed packages for issues ...');
    var fixed = 0, failed = 0, skipped = 0, allOk = true;
    final xmlFiles = <File>[];
    await for (final entity in rootDir.list(recursive: true, followLinks: false)) {
      if (entity is File && entity.path.endsWith('package.xml')) xmlFiles.add(entity);
    }
    for (final xmlFile in xmlFiles) {
      final info = await parsePackageXml(xmlFile);
      final dir = Directory(pathDirname(xmlFile.path));
      final issue = await _diagnosePackage(cfg, dir, info, rows);
      if (issue == _PkgIssue.none) continue;
      allOk = false;
      final label = info != null ? '${info.name} (${info.version})' : dir.path;
      if (issue == _PkgIssue.notInRegistry || issue == _PkgIssue.missingXml) {
        print('Skipping $label: ${_issueLabel(issue)}');
        skipped++;
        continue;
      }
      print('Fixing $label: ${_issueLabel(issue)} ...');
      if (await _repairPackage(cfg, dir, info!)) {
        fixed++;
      } else {
        failed++;
      }
    }
    if (allOk) {
      print('All packages OK.');
    } else {
      final parts = <String>['Fixed $fixed package(s)'];
      if (failed > 0) parts.add('failed: $failed');
      if (skipped > 0) parts.add('skipped: $skipped');
      print('${parts.join(', ')}.');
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
    final dir = Directory(pathDirname(found.path));
    final issue = await _diagnosePackage(cfg, dir, info, rows);
    if (issue == _PkgIssue.none) {
      print('${info!.name} (${info.version}) is OK.');
      return;
    }
    if (issue == _PkgIssue.notInRegistry || issue == _PkgIssue.missingXml) {
      throw AsdException('Cannot fix ${info?.name ?? name}: ${_issueLabel(issue)}.');
    }
    print('Issue: ${_issueLabel(issue)} in ${dir.path}');
    print('Reinstalling: ${info!.name} (${info.version}) ...');
    if (await _repairPackage(cfg, dir, info)) {
      print('Done! ${info.name} (${info.version}) repaired.');
    } else {
      throw AsdException('Failed to repair ${info.name} (${info.version}).');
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
  final cacheDir = joinPath([pathDirname(cfg.csvFile), 'downloads']);
  await Directory(cacheDir).create(recursive: true);
  final safeName = match.path.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final tempFile = joinPath([cacheDir, '$safeName.zip']);
  await downloadFile(match.url, tempFile);
  final actual = await sha1OfFile(tempFile);
  print('Registry checksum:   ${match.checksum}');
  print('Downloaded checksum: $actual');
  if (actual.toLowerCase() == match.checksum.toLowerCase()) {
    print('Checksum OK. Archive is authentic.');
  } else {
    try {
      await File(tempFile).delete();
    } catch (_) {}
    throw AsdException('Checksum mismatch! Archive may be corrupted or tampered with.');
  }
}
