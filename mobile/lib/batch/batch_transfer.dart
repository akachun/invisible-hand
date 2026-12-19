import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

enum BatchShell {
  windowsPowerShell('Windows PowerShell', 'PS 5.1/7 + 내장 tar'),
  windowsCmd('Windows CMD', 'PowerShell 차단 환경 (certutil + tar)'),
  macosTerminal('macOS / Linux Terminal', 'zsh / bash (base64 + tar)');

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
    required this.subtitle,
    required this.pressMs,
    required this.gapMs,
    required this.enterGapMs,
  });

  final String name;
  final String subtitle;
  final int pressMs;
  final int gapMs;
  final int enterGapMs;

  /// Fast mode for macOS Terminal / Windows CMD (lighter console overhead)
  static const ultraFast = BatchSpeedProfile(
    name: '빠름 (Mac/CMD)',
    subtitle: '5/6ms · ~60자/초',
    pressMs: 5,
    gapMs: 6,
    enterGapMs: 45,
  );

  /// Proven zero-drop speed on Windows PowerShell with Held-Shift state machine
  static const fast = BatchSpeedProfile(
    name: '표준·무오타 (기본 추천)',
    subtitle: '6/8ms · ~50자/초',
    pressMs: 6,
    gapMs: 8,
    enterGapMs: 50,
  );

  static const balanced = BatchSpeedProfile(
    name: '안정',
    subtitle: '8/10ms · ~42자/초',
    pressMs: 8,
    gapMs: 10,
    enterGapMs: 60,
  );

  static const safe = BatchSpeedProfile(
    name: '안전 (원격/VDI)',
    subtitle: '12/16ms · ~30자/초',
    pressMs: 12,
    gapMs: 16,
    enterGapMs: 80,
  );

  static const List<BatchSpeedProfile> presets = [
    ultraFast,
    fast,
    balanced,
    safe,
  ];
}

class BatchFileItem {
  BatchFileItem({
    required this.path,
    required this.bytes,
    this.selected = true,
    this.isBloat = false,
  });

  final String path;
  final Uint8List bytes;
  bool selected;
  final bool isBloat;

  int get size => bytes.length;
}

class BatchChunk {
  BatchChunk({
    required this.index,
    required this.fileName,
    required this.base64Slice,
    required this.command,
    this.popupSetupCommand,
    this.popupPayload,
    this.popupDelayMs = 1800,
    this.state = BatchChunkState.pending,
  });

  /// 1-based chunk number (1, 2, 3...)
  final int index;
  final String fileName;
  final String base64Slice;
  final String command;

  /// Optional Stage-1 setup command (Windows PowerShell WinForms TextBox popup)
  /// paired with [popupPayload] streamed via ASCII_BURST after [popupDelayMs].
  final String? popupSetupCommand;
  final String? popupPayload;
  final int popupDelayMs;
  BatchChunkState state;
}

class BatchPlan {
  const BatchPlan({
    required this.shell,
    required this.outputDir,
    required this.fileCount,
    required this.originalBytes,
    required this.archiveBytes,
    required this.sha256Hex,
    required this.base64Length,
    required this.initCommand,
    required this.chunks,
    required this.finalizeCommand,
    this.autonomousSetupCommand,
    this.autonomousBurstPayload,
    this.autonomousDelayMs = 2500,
  });

  final BatchShell shell;
  final String outputDir;
  final int fileCount;
  final int originalBytes;

  /// Solid .tar.gz compressed archive bytes (30-45% smaller than .zip for code projects)
  final Uint8List archiveBytes;
  final String sha256Hex;
  final int base64Length;
  final String initCommand;
  final List<BatchChunk> chunks;
  final String finalizeCommand;

  /// Optional 1-shot two-stage autonomous command (Windows PowerShell WinForms TextBox
  /// bypasses Windows Terminal ConPTY 4KB input drop completely).
  final String? autonomousSetupCommand;
  final String? autonomousBurstPayload;
  final int autonomousDelayMs;

  int get compressedBytes => archiveBytes.length;

  double get compressionRatio =>
      originalBytes > 0 ? (compressedBytes / originalBytes) : 1.0;

  String get fullScript {
    if (autonomousSetupCommand != null && autonomousBurstPayload != null) {
      return '$autonomousSetupCommand# [WinForms TextBox -> ${autonomousBurstPayload!.length} Base64 chars + Enter]\n';
    }
    final sb = StringBuffer()..write(initCommand);
    for (final c in chunks) {
      sb.write(c.command);
    }
    sb.write(finalizeCommand);
    return sb.toString();
  }

  int get totalCommandChars {
    if (autonomousSetupCommand != null && autonomousBurstPayload != null) {
      return autonomousSetupCommand!.length + autonomousBurstPayload!.length;
    }
    var sum = initCommand.length + finalizeCommand.length;
    for (final c in chunks) {
      sum += c.command.length;
    }
    return sum;
  }

  /// True when the entire burst payload fits cleanly inside the ESP32-S3's 64KB RAM spool!
  bool get fitsInDongleSpool {
    final burstLen = autonomousBurstPayload?.length ?? totalCommandChars;
    return burstLen <= 62000;
  }
}

class BatchTransferBuilder {
  static const int lineWrapCols = 76;
  static const int singleLineCols = 160;

  /// Default Base64 chars per chunk (30 lines * 160 cols = 4800 chars; valid multiple of 4)
  static const int defaultChunkBase64Chars = 4800;

  static const Set<String> _bloatDirs = {
    '.git',
    'node_modules',
    'build',
    'dist',
    '.pio',
    '.dart_tool',
    '__pycache__',
    '.venv',
    'venv',
    'Pods',
    '.gradle',
    'target',
    '.next',
    '.nuxt',
    '.idea',
  };

  /// Returns true if the path belongs to common build/dependency bloat folders.
  static bool isProjectBloat(String cleanPath) {
    final segments = cleanPath.split('/');
    for (var i = 0; i < segments.length - 1; i++) {
      if (_bloatDirs.contains(segments[i])) return true;
    }
    final name = segments.last.toLowerCase();
    return name == 'package-lock.json' ||
        name == 'yarn.lock' ||
        name == 'pnpm-lock.yaml' ||
        name == 'podfile.lock' ||
        name == 'pubspec.lock';
  }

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
  /// Automatically unchecks common project bloat (`.git`, `node_modules`, `build`, etc.).
  static List<BatchFileItem> inspectZipBytes(
    Uint8List zipData, {
    bool autoExcludeBloat = true,
  }) {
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
      final bloat = isProjectBloat(cleanPath);
      items.add(
        BatchFileItem(
          path: cleanPath,
          bytes: bytes,
          selected: !(autoExcludeBloat && bloat),
          isBloat: bloat,
        ),
      );
    }

    items.sort((a, b) => a.path.compareTo(b.path));
    return items;
  }

  /// Packs selected files into a solid `.tar.gz` (Deflate Level 9 across all files),
  /// computes SHA-256, splits Base64 into resumable chunks, and builds OS commands.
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

    // Solid compression: TAR all files into one contiguous stream, then GZIP at max level
    final tarBytes = TarEncoder().encode(archive);
    final tgzBytes = Uint8List.fromList(
      GZipEncoder().encode(tarBytes, level: DeflateLevel.bestCompression),
    );

    final sha256Hex = sha256.convert(tgzBytes).toString().toLowerCase();
    final b64 = base64Encode(tgzBytes);

    // Ensure chunk size is a clean multiple of 4 (valid Base64 quantum)
    final safeChunkSize = ((chunkBase64Chars.clamp(760, 15200)) ~/ 4) * 4;
    final chunks = <BatchChunk>[];
    var chunkIndex = 1;

    for (var offset = 0; offset < b64.length; offset += safeChunkSize) {
      final end = (offset + safeChunkSize > b64.length)
          ? b64.length
          : offset + safeChunkSize;
      final slice = b64.substring(offset, end);
      final fileName = '_ih_${chunkIndex.toString().padLeft(3, '0')}.b64';
      final cmd = _buildChunkCommand(shell, fileName, slice);
      final popupSetup = shell == BatchShell.windowsPowerShell
          ? _buildPsChunkPopupSetup(fileName)
          : null;
      final popupPayload = shell == BatchShell.windowsPowerShell
          ? _formatPopupBase64Payload(slice)
          : null;
      chunks.add(
        BatchChunk(
          index: chunkIndex,
          fileName: fileName,
          base64Slice: slice,
          command: cmd,
          popupSetupCommand: popupSetup,
          popupPayload: popupPayload,
        ),
      );
      chunkIndex++;
    }

    final isPs = shell == BatchShell.windowsPowerShell;
    return BatchPlan(
      shell: shell,
      outputDir: safeDir,
      fileCount: selected.length,
      originalBytes: originalTotal,
      archiveBytes: tgzBytes,
      sha256Hex: sha256Hex,
      base64Length: b64.length,
      initCommand: _buildInitCommand(shell),
      chunks: chunks,
      finalizeCommand: _buildFinalizeCommand(shell, safeDir, sha256Hex),
      autonomousSetupCommand:
          isPs ? _buildPsAutonomousPopupSetup(safeDir, sha256Hex) : null,
      autonomousBurstPayload: isPs ? _formatPopupBase64Payload(b64) : null,
    );
  }

  /// Estimates physical typing time mirroring v0.3.3 Held-Shift executeBurstByte():
  /// - 2ms USB HID ACK cycle (press + release)
  /// - 8ms modifier settle ONLY when Shift transitions (0<->Shift)
  static Duration estimateBurstDuration(
    String script,
    BatchSpeedProfile speed,
  ) {
    const usbAckCycleMs = 2;
    const modSettleMs = 8;

    var totalMs = 0;
    var heldShifted = false;

    bool isShiftedAscii(int c) {
      if (c >= 0x41 && c <= 0x5A) return true; // A-Z
      return const {
        0x21, 0x40, 0x23, 0x24, 0x25, 0x5E, 0x26, 0x2A, 0x28, 0x29, // !@#$%^&*()
        0x5F, 0x2B, 0x7B, 0x7D, 0x7C, 0x3A, 0x22, 0x7E, 0x3C, 0x3E, 0x3F,
      }.contains(c);
    }

    for (var i = 0; i < script.length; i++) {
      final code = script.codeUnitAt(i);
      if (code == 0x0D) continue;
      final shifted = isShiftedAscii(code);
      if (shifted != heldShifted) {
        totalMs += modSettleMs + 1;
        heldShifted = shifted;
      }

      if (code == 0x0A) {
        totalMs += usbAckCycleMs + speed.pressMs + speed.enterGapMs;
      } else {
        totalMs += usbAckCycleMs + speed.pressMs + speed.gapMs;
      }
    }
    return Duration(milliseconds: totalMs);
  }

  static List<String> _wrapLines(String text, {int cols = lineWrapCols}) {
    final lines = <String>[];
    for (var i = 0; i < text.length; i += cols) {
      final end = (i + cols > text.length) ? text.length : i + cols;
      lines.add(text.substring(i, end));
    }
    return lines;
  }

  /// Inserts a space every 76 chars so Win32 EDIT word-wrap stays O(1),
  /// followed by a single Enter (\n) to trigger Form.AcceptButton and close the popup.
  /// .NET [Convert]::FromBase64String() natively ignores spaces.
  static String _formatPopupBase64Payload(String b64) {
    return '${_wrapLines(b64, cols: lineWrapCols).join(' ')}\n';
  }

  /// Compact 1-line PowerShell WinForms native Win32 TextBox receiver for 1-shot autonomous spool.
  /// Bypasses Windows Terminal (ConPTY) & PSReadLine completely — identical engine to Notepad!
  static String _buildPsAutonomousPopupSetup(
    String outputDir,
    String sha256Hex,
  ) {
    return "Add-Type -AssemblyName System.Windows.Forms;"
        "\$f=New-Object Windows.Forms.Form;\$f.Text='InvisibleHand';\$f.TopMost=\$true;"
        "\$t=New-Object Windows.Forms.TextBox;\$t.Multiline=\$true;\$t.MaxLength=2147483647;"
        "\$t.ScrollBars='Vertical';\$t.AcceptsReturn=\$false;\$t.Dock='Fill';"
        "\$b=New-Object Windows.Forms.Button;\$b.Text='OK';\$b.Dock='Bottom';\$b.DialogResult='OK';"
        "\$f.AcceptButton=\$b;\$f.Controls.Add(\$t);\$f.Controls.Add(\$b);\$f.ActiveControl=\$t;"
        "\$f.Add_Shown({\$f.Activate();\$t.Focus()});"
        "if(\$f.ShowDialog() -eq 'OK'){"
        "\$p=Join-Path \$PWD '_ih_out.tgz';"
        "[IO.File]::WriteAllBytes(\$p,[Convert]::FromBase64String(\$t.Text));"
        "\$h=(Get-FileHash \$p -Algorithm SHA256).Hash.ToLower();"
        "if(\$h -eq '$sha256Hex'){"
        "mkdir -Force '$outputDir'|Out-Null;"
        "tar -xzf \$p -C '$outputDir';rm \$p;"
        "echo 'OK_EXTRACTED: $outputDir'"
        "}else{echo \"HASH_MISMATCH: \$h\"}}\n";
  }

  /// Compact 1-line PowerShell WinForms TextBox receiver for a single resumable chunk file.
  static String _buildPsChunkPopupSetup(String fileName) {
    return "Add-Type -AssemblyName System.Windows.Forms;"
        "\$f=New-Object Windows.Forms.Form;\$f.Text='IH $fileName';\$f.TopMost=\$true;"
        "\$t=New-Object Windows.Forms.TextBox;\$t.Multiline=\$true;\$t.MaxLength=2147483647;"
        "\$t.ScrollBars='Vertical';\$t.AcceptsReturn=\$false;\$t.Dock='Fill';"
        "\$b=New-Object Windows.Forms.Button;\$b.Text='OK';\$b.Dock='Bottom';\$b.DialogResult='OK';"
        "\$f.AcceptButton=\$b;\$f.Controls.Add(\$t);\$f.Controls.Add(\$b);\$f.ActiveControl=\$t;"
        "\$f.Add_Shown({\$f.Activate();\$t.Focus()});"
        "if(\$f.ShowDialog() -eq 'OK'){"
        "[IO.File]::WriteAllText((Join-Path \$PWD '$fileName'),\$t.Text)}\n";
  }

  static String _buildInitCommand(BatchShell shell) {
    return switch (shell) {
      BatchShell.windowsPowerShell =>
        'Remove-Item -ErrorAction SilentlyContinue _ih_*.b64,_ih_out.tgz\n',
      BatchShell.windowsCmd => 'del /q _ih_*.b64 _ih_out.tgz 2>nul\n',
      BatchShell.macosTerminal => 'rm -f _ih_*.b64 _ih_out.tgz\n',
    };
  }

  static String _buildChunkCommand(
    BatchShell shell,
    String fileName,
    String b64Slice,
  ) {
    final sb = StringBuffer();

    switch (shell) {
      // Bypass PowerShell PSReadLine completely during Base64 streaming!
      // Interactive PSReadLine drops ~50% of keys past ~4KB on Windows Terminal,
      // whereas [Console]::ReadLine() reads directly from Win32 ReadConsole into
      // a buffered StreamWriter (zero PSReadLine overhead, 1 file write per chunk).
      // 76-char lines stay 3x below .NET Framework 4.8's 254-char ReadLine buffer.
      case BatchShell.windowsPowerShell:
        final lines = _wrapLines(b64Slice, cols: lineWrapCols);
        sb.writeln(
          "\$p=Join-Path \$PWD '$fileName';"
          '\$w=New-Object IO.StreamWriter \$p;'
          "try{while(\$null -ne (\$l=[Console]::ReadLine()) -and \$l -ne '---')"
          '{\$w.WriteLine(\$l)}}finally{\$w.Close()}',
        );
        for (final line in lines) {
          sb.writeln(line);
        }
        sb.writeln('---');
        sb.writeln();

      // Single-line CMD statements with leading redirection (avoids trailing-digit `2>>` bug!)
      case BatchShell.windowsCmd:
        final lines = _wrapLines(b64Slice, cols: singleLineCols);
        sb.writeln('del /q $fileName 2>nul');
        for (final line in lines) {
          sb.writeln('>>$fileName echo $line');
        }

      case BatchShell.macosTerminal:
        final lines = _wrapLines(b64Slice, cols: lineWrapCols);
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
      // Windows 10 1803+ / 11 built-in tar.exe (bsdtar) natively extracts .tar.gz with UTF-8 filenames!
      // Split across short lines so PowerShell PSReadLine never chokes on a single huge line,
      // and always resolve via (Join-Path $PWD '_ih_out.tgz') for .NET WriteAllBytes.
      BatchShell.windowsPowerShell =>
        "\$b=(Get-ChildItem _ih_*.b64|Sort-Object Name|%{Get-Content -Raw \$_})-join ''\n"
            "\$f=Join-Path \$PWD '_ih_out.tgz'\n"
            "[IO.File]::WriteAllBytes(\$f,[Convert]::FromBase64String(\$b))\n"
            "\$h=(Get-FileHash \$f -Algorithm SHA256).Hash.ToLower()\n"
            "if(\$h -eq '$sha256Hex'){\n"
            "mkdir -Force '$outputDir'|Out-Null\n"
            "tar -xzf \$f -C '$outputDir'\n"
            "rm _ih_*.b64,\$f\n"
            "echo 'OK_EXTRACTED: $outputDir'\n"
            "}else{echo \"HASH_MISMATCH: \$h\"}\n",

      // Pure Windows CMD using built-in certutil.exe + tar.exe
      BatchShell.windowsCmd =>
        'del /q _ih_all.b64 _ih_out.tgz 2>nul & '
            '(for /f "delims=" %f in (\'dir /b /on _ih_*.b64\') do @type "%f")>_ih_all.b64 && '
            'certutil -f -decode _ih_all.b64 _ih_out.tgz >nul && '
            'certutil -hashfile _ih_out.tgz SHA256 | findstr /i "$sha256Hex" && '
            '(mkdir "$outputDir" 2>nul & tar -xzf _ih_out.tgz -C "$outputDir" && '
            'del /q _ih_*.b64 _ih_out.tgz && echo OK_EXTRACTED: $outputDir) || '
            'echo HASH_MISMATCH\n',

      // macOS / Linux Terminal
      BatchShell.macosTerminal =>
        'cat _ih_*.b64 | base64 -d > _ih_out.tgz && '
            'echo "$sha256Hex  _ih_out.tgz" | shasum -a 256 -c - && '
            'mkdir -p "$outputDir" && '
            'tar -xzf _ih_out.tgz -C "$outputDir" && '
            'rm -f _ih_*.b64 _ih_out.tgz && echo "OK_EXTRACTED: $outputDir"\n',
    };
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}
