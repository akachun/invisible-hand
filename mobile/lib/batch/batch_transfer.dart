import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

enum BatchShell {
  windowsPowerShell('Windows PowerShell', 'PS 5.1 / 7 기본 내장'),
  windowsCmd('Windows CMD', 'PowerShell 차단 환경 (certutil + tar)'),
  macosTerminal('macOS / Linux Terminal', 'zsh / bash (base64 + ditto)');

  const BatchShell(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

enum BatchChunkState {
  pending,
  sending,
  done,
  failed,
}

class BatchSpeedProfile {
  const BatchSpeedProfile({
    required this.name,
    required this.pressMs,
    required this.gapMs,
    required this.enterGapMs,
  });

  final String name;
  final int pressMs;
  final int gapMs;
  final int enterGapMs;

  static const turbo = BatchSpeedProfile(
    name: '터보 (순수 ASCII)',
    pressMs: 6,
    gapMs: 8,
    enterGapMs: 45,
  );

  static const balanced = BatchSpeedProfile(
    name: '표준',
    pressMs: 10,
    gapMs: 12,
    enterGapMs: 55,
  );

  static const safe = BatchSpeedProfile(
    name: '안전 (원격/VDI)',
    pressMs: 16,
    gapMs: 22,
    enterGapMs: 80,
  );

  static const List<BatchSpeedProfile> presets = [turbo, balanced, safe];
}

class BatchFileItem {
  BatchFileItem({
    required this.path,
    required this.bytes,
    this.selected = true,
  });

  final String path;
  final Uint8List bytes;
  bool selected;

  int get size => bytes.length;
}

class BatchChunk {
  BatchChunk({
    required this.index,
    required this.fileName,
    required this.base64Slice,
    required this.command,
    this.state = BatchChunkState.pending,
  });

  /// 1-based chunk number (1, 2, 3...)
  final int index;
  final String fileName;
  final String base64Slice;
  final String command;
  BatchChunkState state;
}

class BatchPlan {
  const BatchPlan({
    required this.shell,
    required this.outputDir,
    required this.fileCount,
    required this.originalBytes,
    required this.zipBytes,
    required this.sha256Hex,
    required this.base64Length,
    required this.initCommand,
    required this.chunks,
    required this.finalizeCommand,
  });

  final BatchShell shell;
  final String outputDir;
  final int fileCount;
  final int originalBytes;
  final Uint8List zipBytes;
  final String sha256Hex;
  final int base64Length;
  final String initCommand;
  final List<BatchChunk> chunks;
  final String finalizeCommand;

  int get compressedBytes => zipBytes.length;

  double get compressionRatio =>
      originalBytes > 0 ? (compressedBytes / originalBytes) : 1.0;

  int get totalCommandChars {
    var sum = initCommand.length + finalizeCommand.length;
    for (final c in chunks) {
      sum += c.command.length;
    }
    return sum;
  }
}

class BatchTransferBuilder {
  static const int lineWrapCols = 76;

  /// Default Base64 chars per chunk (40 lines * 76 cols = 3040 chars; ~45s at turbo)
  static const int defaultChunkBase64Chars = 3040;

  /// Normalizes archive entry paths and rejects unsafe path traversal (`..`).
  static String? sanitizePath(String rawPath) {
    var p = rawPath.replaceAll('\\', '/').trim();
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    while (p.startsWith('./')) {
      p = p.substring(2);
    }
    if (p.isEmpty || p.endsWith('/')) return null;

    final segments = p.split('/');
    for (final seg in segments) {
      if (seg.isEmpty || seg == '.' || seg == '..') return null;
    }

    // Strip macOS / Windows metadata junk automatically
    final first = segments.first;
    final last = segments.last;
    if (first == '__MACOSX' ||
        last == '.DS_Store' ||
        last == 'Thumbs.db' ||
        last.startsWith('._')) {
      return null;
    }

    return segments.join('/');
  }

  /// Sanitizes target output directory name so it is 100% pure ASCII shell-safe.
  static String sanitizeOutputDir(String raw) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return defaultOutputDirName();
    }
    return cleaned;
  }

  static String defaultOutputDirName([DateTime? now]) {
    final t = now ?? DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'ih_${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}';
  }

  /// Inspects a `.zip` file's contents and extracts clean selectable entries.
  static List<BatchFileItem> inspectZipBytes(Uint8List zipData) {
    final archive = ZipDecoder().decodeBytes(zipData);
    final items = <BatchFileItem>[];
    final seen = <String>{};

    for (final entry in archive) {
      if (!entry.isFile) continue;
      final cleanPath = sanitizePath(entry.name);
      if (cleanPath == null || !seen.add(cleanPath)) continue;
      final content = entry.content;
      final bytes = content is Uint8List
          ? content
          : Uint8List.fromList(content as List<int>);
      items.add(BatchFileItem(path: cleanPath, bytes: bytes));
    }

    items.sort((a, b) => a.path.compareTo(b.path));
    return items;
  }

  /// Re-compresses selected files at Deflate Level 9, computes SHA-256,
  /// splits Base64 into resumable chunks, and generates OS-specific commands.
  static BatchPlan buildPlan({
    required List<BatchFileItem> files,
    required BatchShell shell,
    required String outputDir,
    int chunkBase64Chars = defaultChunkBase64Chars,
  }) {
    final selected = files.where((f) => f.selected).toList();
    if (selected.isEmpty) {
      throw ArgumentError('전송할 파일을 1개 이상 선택해 주세요.');
    }

    final safeDir = sanitizeOutputDir(outputDir);
    final archive = Archive();
    var originalTotal = 0;

    for (final f in selected) {
      originalTotal += f.bytes.length;
      archive.addFile(ArchiveFile(f.path, f.bytes.length, f.bytes));
    }

    final encodedZip = ZipEncoder().encode(
      archive,
      level: DeflateLevel.bestCompression,
    );
    final zipBytes = Uint8List.fromList(encodedZip);
    final sha256Hex = sha256.convert(zipBytes).toString().toLowerCase();
    final b64 = base64Encode(zipBytes);

    // Ensure chunk size is a clean multiple of 4 (valid Base64 quantum)
    final safeChunkSize = ((chunkBase64Chars.clamp(760, 12160)) ~/ 4) * 4;
    final chunks = <BatchChunk>[];
    var chunkIndex = 1;

    for (var offset = 0; offset < b64.length; offset += safeChunkSize) {
      final end = (offset + safeChunkSize > b64.length)
          ? b64.length
          : offset + safeChunkSize;
      final slice = b64.substring(offset, end);
      final fileName = '_ih_${chunkIndex.toString().padLeft(3, '0')}.b64';
      final cmd = _buildChunkCommand(shell, fileName, slice);
      chunks.add(
        BatchChunk(
          index: chunkIndex,
          fileName: fileName,
          base64Slice: slice,
          command: cmd,
        ),
      );
      chunkIndex++;
    }

    return BatchPlan(
      shell: shell,
      outputDir: safeDir,
      fileCount: selected.length,
      originalBytes: originalTotal,
      zipBytes: zipBytes,
      sha256Hex: sha256Hex,
      base64Length: b64.length,
      initCommand: _buildInitCommand(shell),
      chunks: chunks,
      finalizeCommand: _buildFinalizeCommand(shell, safeDir, sha256Hex),
    );
  }

  static List<String> _wrapLines(String text) {
    final lines = <String>[];
    for (var i = 0; i < text.length; i += lineWrapCols) {
      final end =
          (i + lineWrapCols > text.length) ? text.length : i + lineWrapCols;
      lines.add(text.substring(i, end));
    }
    return lines;
  }

  static String _buildInitCommand(BatchShell shell) {
    return switch (shell) {
      BatchShell.windowsPowerShell =>
        'Remove-Item -ErrorAction SilentlyContinue _ih_*.b64,_ih_out.zip\n',
      BatchShell.windowsCmd => 'del /q _ih_*.b64 _ih_out.zip 2>nul\n',
      BatchShell.macosTerminal => 'rm -f _ih_*.b64 _ih_out.zip\n',
    };
  }

  static String _buildChunkCommand(
    BatchShell shell,
    String fileName,
    String b64Slice,
  ) {
    final lines = _wrapLines(b64Slice);
    final sb = StringBuffer();

    switch (shell) {
      case BatchShell.windowsPowerShell:
        sb.writeln("@'");
        for (final line in lines) {
          sb.writeln(line);
        }
        sb.writeln("'@ | Set-Content -Encoding Ascii $fileName");

      case BatchShell.windowsCmd:
        sb.writeln('(');
        for (final line in lines) {
          sb.writeln('echo $line');
        }
        sb.writeln(')>$fileName');

      case BatchShell.macosTerminal:
        sb.writeln("cat << 'EOF' > $fileName");
        for (final line in lines) {
          sb.writeln(line);
        }
        sb.writeln('EOF');
    }

    return sb.toString();
  }

  static String _buildFinalizeCommand(
    BatchShell shell,
    String outputDir,
    String sha256Hex,
  ) {
    return switch (shell) {
      // Compatible with BOTH Windows PowerShell 5.1 (.NET 4.8) AND PowerShell 7+
      // Uses UTF-8 entryNameEncoding so Korean filenames never get CP949-corrupted!
      BatchShell.windowsPowerShell =>
        "\$b=(Get-ChildItem _ih_*.b64|Sort-Object Name|ForEach-Object{Get-Content -Raw \$_})-join '';"
            "[IO.File]::WriteAllBytes('_ih_out.zip',[Convert]::FromBase64String(\$b));"
            "\$h=(Get-FileHash _ih_out.zip -Algorithm SHA256).Hash.ToLower();"
            "if(\$h -eq '$sha256Hex'){"
            "Add-Type -A System.IO.Compression.FileSystem;"
            "\$d=(New-Item -Force -ItemType Directory '$outputDir').FullName;"
            "\$z=[IO.Compression.ZipFile]::Open((Resolve-Path _ih_out.zip).Path,'Read',[Text.Encoding]::UTF8);"
            "foreach(\$e in \$z.Entries){"
            "\$p=Join-Path \$d \$e.FullName;"
            "if(\$e.FullName.EndsWith('/')){New-Item -Force -ItemType Directory \$p|Out-Null}"
            "else{New-Item -Force -ItemType Directory (Split-Path \$p)|Out-Null;"
            "[IO.Compression.ZipFileExtensions]::ExtractToFile(\$e,\$p,\$true)}"
            "};\$z.Dispose();"
            "Remove-Item _ih_*.b64,_ih_out.zip;"
            "Write-Host 'OK_EXTRACTED: $outputDir'"
            "}else{Write-Host \"HASH_MISMATCH: \$h\"}\n",

      // Pure Windows CMD using built-in certutil.exe + tar.exe (Windows 10 1803+ / 11)
      BatchShell.windowsCmd =>
        'del /q _ih_all.b64 _ih_out.zip 2>nul & '
            '(for /f "delims=" %f in (\'dir /b /on _ih_*.b64\') do @type "%f")>_ih_all.b64 && '
            'certutil -f -decode _ih_all.b64 _ih_out.zip >nul && '
            'certutil -hashfile _ih_out.zip SHA256 | findstr /i "$sha256Hex" && '
            '(mkdir "$outputDir" 2>nul & tar -xf _ih_out.zip -C "$outputDir" && '
            'del /q _ih_*.b64 _ih_out.zip && echo OK_EXTRACTED: $outputDir) || '
            'echo HASH_MISMATCH\n',

      // macOS (ditto preserves UTF-8 Korean filenames cleanly) with unzip fallback for Linux
      BatchShell.macosTerminal =>
        'cat _ih_*.b64 | base64 -d > _ih_out.zip && '
            'echo "$sha256Hex  _ih_out.zip" | shasum -a 256 -c - && '
            'mkdir -p "$outputDir" && '
            '(command -v ditto >/dev/null && ditto -x -k _ih_out.zip "$outputDir" || unzip -o _ih_out.zip -d "$outputDir") && '
            'rm -f _ih_*.b64 _ih_out.zip && echo "OK_EXTRACTED: $outputDir"\n',
    };
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}
