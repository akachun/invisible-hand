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
    this.rollover = false,
  });

  final String name;
  final String subtitle;
  final int pressMs;
  final int gapMs;
  final int enterGapMs;

  /// Enables firmware 1-Key Rollover Pipelining (1 USB report/char instead of 2)
  final bool rollover;

  /// Fast pure-keyboard speed for zero-repaint StringBuilder popup (~65 chars/s)
  static const rolloverTurbo = BatchSpeedProfile(
    name: '빠름 (4/5ms)',
    subtitle: '4/5ms · ~65자/초',
    pressMs: 4,
    gapMs: 5,
    enterGapMs: 50,
    rollover: false,
  );

  /// Balanced speed for zero-repaint StringBuilder popup / macOS (~50 chars/s)
  static const fast = BatchSpeedProfile(
    name: '표준·무오타 (기본 추천)',
    subtitle: '8/10ms · ~40자/초',
    pressMs: 8,
    gapMs: 10,
    enterGapMs: 50,
    rollover: false,
  );

  /// Extra-safe timing matching proven v0.2.0 21,000-char zero-drop run (~33 chars/s)
  static const balanced = BatchSpeedProfile(
    name: '안정 (v0.2.0 검증)',
    subtitle: '10/14ms · ~33자/초',
    pressMs: 10,
    gapMs: 14,
    enterGapMs: 60,
    rollover: false,
  );

  static const safe = BatchSpeedProfile(
    name: '초안전 (원격/VDI)',
    subtitle: '12/16ms · ~28자/초',
    pressMs: 12,
    gapMs: 16,
    enterGapMs: 80,
    rollover: false,
  );

  static const List<BatchSpeedProfile> presets = [
    rolloverTurbo,
    fast,
    balanced,
    safe,
  ];
}

/// Zero-Shift Base44 binary-to-text encoder (RFC 9285 Base45-style: 2 bytes -> 3 chars).
/// Uses ONLY 44 unshifted US-QWERTY keys (`mod == 0`) with zero backtick/backslash/quotes:
/// - Eliminates 100% of 8ms Windows Shift transitions
/// - Enables 1-Key Rollover Pipelining at 200-330 chars/sec with zero Shift bleed!
class ZeroShiftBase44 {
  static const String alphabet =
      'abcdefghijklmnopqrstuvwxyz0123456789-=[];,./';
  static const int base = 44;
  static const int baseSq = 44 * 44; // 1936

  static String encode(Uint8List bytes) {
    final sb = StringBuffer();
    final len = bytes.length;
    var i = 0;
    while (i + 1 < len) {
      final v = (bytes[i] << 8) | bytes[i + 1];
      sb.write(alphabet[v % base]);
      final q1 = v ~/ base;
      sb.write(alphabet[q1 % base]);
      sb.write(alphabet[q1 ~/ base]);
      i += 2;
    }
    if (i < len) {
      final v = bytes[i];
      sb.write(alphabet[v % base]);
      sb.write(alphabet[v ~/ base]);
    }
    return sb.toString();
  }

  static Uint8List decode(String text) {
    final map = <int, int>{};
    for (var i = 0; i < base; i++) {
      map[alphabet.codeUnitAt(i)] = i;
    }
    final clean = <int>[];
    for (var i = 0; i < text.length; i++) {
      final cu = text.codeUnitAt(i);
      if (cu == 0x20 || cu == 0x0A || cu == 0x0D || cu == 0x09) continue;
      final idx = map[cu];
      if (idx == null) {
        throw FormatException('Invalid Base44 char: ${text[i]}');
      }
      clean.add(idx);
    }

    final out = BytesBuilder(copy: false);
    var i = 0;
    while (i + 2 < clean.length) {
      final v = clean[i] + clean[i + 1] * base + clean[i + 2] * baseSq;
      out.addByte((v >> 8) & 0xFF);
      out.addByte(v & 0xFF);
      i += 3;
    }
    if (i + 1 < clean.length) {
      final v = clean[i] + clean[i + 1] * base;
      out.addByte(v & 0xFF);
    }
    return out.takeBytes();
  }
}

class BatchFileItem {
  BatchFileItem({
    required this.path,
    required this.bytes,
    this.selected = true,
    this.isBloat = false,
    this.isMediaOrBinary = false,
  });

  final String path;
  final Uint8List bytes;
  bool selected;
  final bool isBloat;
  final bool isMediaOrBinary;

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
    required this.archiveFormat,
    required this.archiveFileName,
    required this.encodingLabel,
    required this.sha256Hex,
    required this.base64Length,
    required this.initCommand,
    required this.chunks,
    required this.finalizeCommand,
    this.autonomousSetupCommand,
    this.autonomousBurstPayload,
    this.autonomousDelayMs = 2500,
    this.vendorHidReceiverScript,
    this.vendorHidQuickScript,
  });

  final BatchShell shell;
  final String outputDir;
  final int fileCount;
  final int originalBytes;

  /// Solid compressed archive bytes (auto-best of BZip2 L9 vs GZip L9)
  final Uint8List archiveBytes;

  /// Winning archive format label: 'tar.bz2' or 'tar.gz'
  final String archiveFormat;
  final String archiveFileName;

  /// Wire payload encoding label: 'Base64'
  final String encodingLabel;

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

  /// Optional Windows PowerShell Vendor HID (Report ID 6, 10-30 KB/s) binary receiver scripts:
  /// - [vendorHidReceiverScript]: defines `IH.V` once (if not yet loaded) + receives + extracts
  /// - [vendorHidQuickScript]: tiny 380-char invoke when `IH.V` is already loaded in this PowerShell
  final String? vendorHidReceiverScript;
  final String? vendorHidQuickScript;

  int get compressedBytes => archiveBytes.length;

  double get compressionRatio =>
      originalBytes > 0 ? (compressedBytes / originalBytes) : 1.0;

  String get fullScript {
    if (autonomousSetupCommand != null && autonomousBurstPayload != null) {
      return '$autonomousSetupCommand# [WinForms TextBox -> ${autonomousBurstPayload!.length} $encodingLabel chars + Enter]\n';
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

  static const Set<String> _mediaBinaryExts = {
    '.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp', '.ico', '.svg', '.avif',
    '.mp4', '.mov', '.avi', '.mkv', '.webm', '.mp3', '.wav', '.ogg', '.flac',
    '.pdf', '.psd', '.ai', '.sketch', '.fig', '.xlsx', '.xls', '.pptx', '.docx',
    '.woff', '.woff2', '.ttf', '.otf', '.eot',
    '.zip', '.tar', '.gz', '.bz2', '.xz', '.7z', '.rar',
    '.jar', '.apk', '.ipa', '.aab', '.exe', '.dll', '.so', '.dylib', '.a', '.o',
    '.pyc', '.class', '.wasm', '.map', '.sqlite', '.db', '.bin', '.dat',
  };

  /// Returns true if the file is an image, media asset, font, binary, or sourcemap
  /// that typically dominates repo size while not being editable source code.
  static bool isMediaOrBinaryFile(String cleanPath) {
    final lower = cleanPath.toLowerCase();
    if (lower.endsWith('.min.js') || lower.endsWith('.min.css')) return true;
    final dot = lower.lastIndexOf('.');
    if (dot < 0) return false;
    return _mediaBinaryExts.contains(lower.substring(dot));
  }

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
      final mediaBin = isMediaOrBinaryFile(cleanPath);
      items.add(
        BatchFileItem(
          path: cleanPath,
          bytes: bytes,
          selected: !(autoExcludeBloat && bloat),
          isBloat: bloat,
          isMediaOrBinary: mediaBin,
        ),
      );
    }

    items.sort((a, b) => b.size.compareTo(a.size));
    return items;
  }

  /// Packs selected files into solid `.tar` compressed with auto-best of BZip2 L9 (900KB BWT)
  /// vs GZip L9 (32KB Deflate), computes SHA-256, encodes as Zero-Shift Base44 (PowerShell)
  /// or Base64 (CMD/macOS), splits into resumable chunks, and builds OS commands.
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

    // Solid compression: TAR all files into one contiguous stream, then pick smaller of BZip2 vs GZip!
    final tarBytes = TarEncoder().encode(archive);
    final gzBytes = Uint8List.fromList(
      GZipEncoder().encode(tarBytes, level: DeflateLevel.bestCompression),
    );
    final bz2Bytes = Uint8List.fromList(BZip2Encoder().encode(tarBytes));

    final bool useBz2 = bz2Bytes.length < gzBytes.length;
    final compressedBytes = useBz2 ? bz2Bytes : gzBytes;
    final archiveFormat = useBz2 ? 'tar.bz2' : 'tar.gz';
    final archiveFileName = useBz2 ? '_ih_out.tbz2' : '_ih_out.tgz';

    final sha256Hex = sha256.convert(compressedBytes).toString().toLowerCase();
    final isPs = shell == BatchShell.windowsPowerShell;
    final encodedPayload = base64Encode(compressedBytes);
    const encodingLabel = 'Base64';
    const chunkExt = 'b64';

    // Ensure chunk size is a clean multiple of 12 (valid Base64 quantum)
    final safeChunkSize = ((chunkBase64Chars.clamp(756, 15192)) ~/ 12) * 12;
    final chunks = <BatchChunk>[];
    var chunkIndex = 1;

    for (var offset = 0; offset < encodedPayload.length; offset += safeChunkSize) {
      final end = (offset + safeChunkSize > encodedPayload.length)
          ? encodedPayload.length
          : offset + safeChunkSize;
      final slice = encodedPayload.substring(offset, end);
      final fileName = '_ih_${chunkIndex.toString().padLeft(3, '0')}.$chunkExt';
      final cmd = _buildChunkCommand(shell, fileName, slice);
      final popupSetup = isPs ? _buildPsChunkPopupSetup(fileName) : null;
      final popupPayload = isPs ? _formatPopupBase64Payload(slice) : null;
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

    return BatchPlan(
      shell: shell,
      outputDir: safeDir,
      fileCount: selected.length,
      originalBytes: originalTotal,
      archiveBytes: compressedBytes,
      archiveFormat: archiveFormat,
      archiveFileName: archiveFileName,
      encodingLabel: encodingLabel,
      sha256Hex: sha256Hex,
      base64Length: encodedPayload.length,
      initCommand: _buildInitCommand(shell),
      chunks: chunks,
      finalizeCommand:
          _buildFinalizeCommand(shell, safeDir, sha256Hex, archiveFileName),
      autonomousSetupCommand: isPs
          ? _buildPsAutonomousPopupSetup(
              safeDir,
              sha256Hex,
              archiveFileName,
              encodedPayload.length,
            )
          : null,
      autonomousBurstPayload:
          isPs ? _formatPopupBase64Payload(encodedPayload) : null,
      vendorHidReceiverScript: isPs
          ? _buildPsVendorHidScript(
              safeDir,
              sha256Hex,
              archiveFileName,
              compressedBytes.length,
              includeTypeDef: true,
            )
          : null,
      vendorHidQuickScript: isPs
          ? _buildPsVendorHidScript(
              safeDir,
              sha256Hex,
              archiveFileName,
              compressedBytes.length,
              includeTypeDef: false,
            )
          : null,
    );
  }

  /// Estimates physical typing time mirroring v0.4.0 Held-Shift + 1-Key Rollover executeBurstByte().
  static Duration estimateBurstDuration(
    String script,
    BatchSpeedProfile speed,
  ) {
    const modSettleMs = 8;

    var totalMs = 0;
    var heldShifted = false;
    var prevCode = -1;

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
        prevCode = -1;
      }

      if (code == 0x0A) {
        totalMs += 6 + speed.pressMs + speed.enterGapMs;
        prevCode = -1;
      } else if (speed.rollover) {
        // 1-Key Rollover: 1 USB frame (~3ms) + pressMs; extra release + gapMs ONLY on identical key!
        if (code == prevCode) {
          totalMs += 3 + speed.gapMs;
        }
        totalMs += 3 + speed.pressMs;
        prevCode = code;
      } else {
        // Real Windows USB HID polling observed at ~6ms per down+up report pair
        totalMs += 6 + speed.pressMs + speed.gapMs;
        prevCode = code;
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

  /// Pure Base64 payload terminated by a single Enter (\n) for the zero-repaint Form.KeyPress receiver.
  static String _formatPopupBase64Payload(String b64) {
    return '$b64\n';
  }

  /// C# 5 compatible Read-Only (`IN-Only`) Vendor HID receiver class (`IH.R`) using Windows
  /// built-in `hid.dll`, `setupapi.dll`, `kernel32.dll`, and `user32.dll` (zero drivers, zero
  /// admin, zero `WriteFile`, strictly `GENERIC_READ` on `Output=0, Feature=0` collection).
  /// Signals readiness via a 1-bit standard Keyboard ScrollLock LED toggle and restores it in `finally`.
  static const String _psVendorHidCSharp =
      'using System;using System.Text;using System.Runtime.InteropServices;'
      'namespace IH{public static class R{'
      '[StructLayout(LayoutKind.Sequential)]struct D{public uint s;public Guid g;public uint f;public IntPtr r;}'
      '[DllImport("hid.dll")]static extern void HidD_GetHidGuid(out Guid g);'
      '[DllImport("hid.dll")]static extern bool HidD_GetPreparsedData(IntPtr h,out IntPtr p);'
      '[DllImport("hid.dll")]static extern bool HidD_FreePreparsedData(IntPtr p);'
      '[DllImport("hid.dll")]static extern int HidP_GetCaps(IntPtr p,[Out]ushort[] c);'
      '[DllImport("hid.dll")]static extern bool HidD_GetProductString(IntPtr h,byte[] b,uint l);'
      '[DllImport("hid.dll")]static extern bool HidD_SetNumInputBuffers(IntPtr h,uint n);'
      '[DllImport("setupapi.dll",CharSet=CharSet.Unicode)]static extern IntPtr SetupDiGetClassDevsW(ref Guid g,IntPtr e,IntPtr w,uint f);'
      '[DllImport("setupapi.dll")]static extern bool SetupDiEnumDeviceInterfaces(IntPtr s,IntPtr d,ref Guid g,uint i,ref D o);'
      '[DllImport("setupapi.dll",CharSet=CharSet.Unicode)]static extern bool SetupDiGetDeviceInterfaceDetailW(IntPtr s,ref D d,IntPtr t,uint z,out uint r,IntPtr i);'
      '[DllImport("setupapi.dll")]static extern bool SetupDiDestroyDeviceInfoList(IntPtr s);'
      '[DllImport("kernel32.dll",CharSet=CharSet.Unicode)]static extern IntPtr CreateFileW(string p,uint a,uint sh,IntPtr sc,uint dp,uint fl,IntPtr t);'
      '[DllImport("kernel32.dll")]static extern bool ReadFile(IntPtr h,byte[] b,uint n,out uint r,IntPtr o);'
      '[DllImport("kernel32.dll")]static extern bool CloseHandle(IntPtr h);'
      '[DllImport("user32.dll")]static extern void keybd_event(byte v,byte s,uint f,IntPtr e);'
      'static void Sl(){keybd_event(0x91,0x46,0,IntPtr.Zero);keybd_event(0x91,0x46,2,IntPtr.Zero);}'
      'public static byte[] Recv(int total){'
      'IntPtr Z=IntPtr.Zero,M=new IntPtr(-1),h=M;'
      'Guid g;HidD_GetHidGuid(out g);'
      'IntPtr s=SetupDiGetClassDevsW(ref g,Z,Z,0x12);'
      'try{D d=new D();d.s=(uint)Marshal.SizeOf(typeof(D));'
      'for(uint i=0;SetupDiEnumDeviceInterfaces(s,Z,ref g,i,ref d);i++){'
      'uint rq=0;SetupDiGetDeviceInterfaceDetailW(s,ref d,Z,0,out rq,Z);if(rq<8)continue;'
      'IntPtr p=Marshal.AllocHGlobal((int)rq);string path=null;'
      'try{Marshal.WriteInt32(p,IntPtr.Size==8?8:6);'
      'if(SetupDiGetDeviceInterfaceDetailW(s,ref d,p,rq,out rq,Z))path=Marshal.PtrToStringUni(new IntPtr(p.ToInt64()+4));}'
      'finally{Marshal.FreeHGlobal(p);}if(path==null)continue;'
      'IntPtr c=CreateFileW(path,0x80000000u,3u,Z,3u,0u,Z);if(c==M)continue;'
      'IntPtr pp=Z;bool ok=false;'
      'if(HidD_GetPreparsedData(c,out pp)){ushort[] ca=new ushort[32];HidP_GetCaps(pp,ca);HidD_FreePreparsedData(pp);'
      'if(ca[1]==0xFF00&&ca[2]==64&&ca[3]==0&&ca[4]==0){byte[] ps=new byte[128];'
      'if(HidD_GetProductString(c,ps,128)&&Encoding.Unicode.GetString(ps).StartsWith("USB HID Keyboard"))ok=true;}}'
      'if(ok){h=c;break;}CloseHandle(c);}}finally{SetupDiDestroyDeviceInfoList(s);}'
      'if(h==M)throw new Exception("IH_HID_NOT_FOUND");'
      'bool sl=false;try{HidD_SetNumInputBuffers(h,512);Sl();sl=true;'
      'byte[] o=new byte[total],rep=new byte[64];int got=0;ushort ex=0;'
      'while(got<total){uint rd=0;'
      'if(!ReadFile(h,rep,64,out rd,Z)||rd<8)throw new Exception("READ_ERR");'
      'if(rep[0]!=6||rep[1]!=73||rep[2]!=72)continue;'
      'if(rep[3]==1){ushort sq=(ushort)(rep[4]|(rep[5]<<8));int ln=rep[6];'
      'if(sq!=ex)throw new Exception("SEQ:"+sq+"!="+ex);ex++;'
      'int tk=Math.Min(ln,total-got);Buffer.BlockCopy(rep,7,o,got,tk);got+=tk;}'
      'else if(rep[3]==2)break;}return o;}finally{if(sl)Sl();CloseHandle(h);}}}}';

  static String _buildPsVendorHidScript(
    String outputDir,
    String sha256Hex,
    String archiveFileName,
    int totalBytes, {
    required bool includeTypeDef,
  }) {
    final initPart = includeTypeDef
        ? "if(-not('IH.R' -as [type])){Add-Type -TypeDefinition '$_psVendorHidCSharp'};"
        : '';
    return "$initPart"
        "\$sw=[Diagnostics.Stopwatch]::StartNew();"
        "\$p=Join-Path \$PWD '$archiveFileName';"
        "[IO.File]::WriteAllBytes(\$p,[IH.R]::Recv($totalBytes));"
        "\$el=[Math]::Round(\$sw.Elapsed.TotalSeconds,2);"
        "\$h=(Get-FileHash \$p -Algorithm SHA256).Hash.ToLower();"
        "if(\$h -eq '$sha256Hex'){"
        "mkdir -Force '$outputDir'|Out-Null;"
        "tar -xf \$p -C '$outputDir';rm \$p;"
        "\$kbps=[Math]::Round($totalBytes/1024/[Math]::Max(0.05,\$sw.Elapsed.TotalSeconds),1);"
        "echo \"OK_EXTRACTED: $outputDir (\${el}s, $totalBytes B, \${kbps} KB/s)\""
        "}else{echo \"HASH_MISMATCH: \$h (\${el}s)\"}\n";
  }

  /// Zero-repaint O(1) PowerShell WinForms KeyPress -> StringBuilder receiver for pure-keyboard mode.
  /// Eliminates BOTH Windows Terminal ConPTY 4KB drop AND Win32 TextBox O(N^2) repaint slowdown!
  static String _buildPsAutonomousPopupSetup(
    String outputDir,
    String sha256Hex,
    String archiveFileName,
    int expectedChars,
  ) {
    return "Add-Type -AssemblyName System.Windows.Forms;"
        "\$sw=[Diagnostics.Stopwatch]::StartNew();"
        "\$sb=New-Object Text.StringBuilder($expectedChars);"
        "\$f=New-Object Windows.Forms.Form;\$f.Text='InvisibleHand';\$f.TopMost=\$true;\$f.KeyPreview=\$true;"
        "\$l=New-Object Windows.Forms.Label;\$l.Text='Receiving 0/$expectedChars...';\$l.Dock='Fill';\$f.Controls.Add(\$l);"
        "\$f.Add_KeyPress({param(\$o,\$e);\$c=[int]\$e.KeyChar;"
        "if(\$c -eq 13){\$f.DialogResult='OK';\$f.Close()}"
        "elseif(\$c -gt 32){[void]\$sb.Append(\$e.KeyChar);"
        "if(\$sb.Length%500 -eq 0){\$l.Text=\"Receiving \$(\$sb.Length)/$expectedChars...\"}};"
        "\$e.Handled=\$true});"
        "\$f.Add_Shown({\$f.Activate()});"
        "if(\$f.ShowDialog() -eq 'OK'){"
        "\$el=[Math]::Round(\$sw.Elapsed.TotalSeconds,1);"
        "\$s=\$sb.ToString();"
        "if(\$s.Length -ne $expectedChars){"
        "echo \"LEN_MISMATCH: \$(\$s.Length)/$expectedChars (\${el}s)\""
        "}else{"
        "\$p=Join-Path \$PWD '$archiveFileName';"
        "[IO.File]::WriteAllBytes(\$p,[Convert]::FromBase64String(\$s));"
        "\$h=(Get-FileHash \$p -Algorithm SHA256).Hash.ToLower();"
        "if(\$h -eq '$sha256Hex'){"
        "mkdir -Force '$outputDir'|Out-Null;"
        "tar -xf \$p -C '$outputDir';rm \$p;"
        "\$cps=[Math]::Round(\$s.Length/[Math]::Max(0.1,\$sw.Elapsed.TotalSeconds),1);"
        "echo \"OK_EXTRACTED: $outputDir (\${el}s, \$(\$s.Length) chars, \${cps} c/s)\""
        "}else{echo \"HASH_MISMATCH: \$h (\${el}s)\"}}}\n";
  }

  /// Zero-repaint O(1) PowerShell WinForms KeyPress receiver for a single resumable chunk file.
  static String _buildPsChunkPopupSetup(String fileName) {
    return "Add-Type -AssemblyName System.Windows.Forms;"
        "\$sb=New-Object Text.StringBuilder;"
        "\$f=New-Object Windows.Forms.Form;\$f.Text='IH $fileName';\$f.TopMost=\$true;\$f.KeyPreview=\$true;"
        "\$l=New-Object Windows.Forms.Label;\$l.Text='Receiving $fileName...';\$l.Dock='Fill';\$f.Controls.Add(\$l);"
        "\$f.Add_KeyPress({param(\$o,\$e);\$c=[int]\$e.KeyChar;"
        "if(\$c -eq 13){\$f.DialogResult='OK';\$f.Close()}"
        "elseif(\$c -gt 32){[void]\$sb.Append(\$e.KeyChar);if(\$sb.Length%500 -eq 0){\$l.Text=\"$fileName: \$(\$sb.Length) chars\"}};"
        "\$e.Handled=\$true});"
        "\$f.Add_Shown({\$f.Activate()});"
        "if(\$f.ShowDialog() -eq 'OK'){"
        "[IO.File]::WriteAllText((Join-Path \$PWD '$fileName'),\$sb.ToString())}\n";
  }

  static String _buildInitCommand(BatchShell shell) {
    return switch (shell) {
      BatchShell.windowsPowerShell =>
        'Remove-Item -ErrorAction SilentlyContinue _ih_*.b44,_ih_*.b64,_ih_out.tgz,_ih_out.tbz2\n',
      BatchShell.windowsCmd =>
        'del /q _ih_*.b64 _ih_out.tgz _ih_out.tbz2 2>nul\n',
      BatchShell.macosTerminal =>
        'rm -f _ih_*.b64 _ih_out.tgz _ih_out.tbz2\n',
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
    String archiveFileName,
  ) {
    return switch (shell) {
      // Windows 10 1803+ / 11 built-in tar.exe (bsdtar) auto-detects both .tar.bz2 & .tar.gz via `tar -xf`!
      BatchShell.windowsPowerShell =>
        "\$b=(Get-ChildItem _ih_*.b64|Sort-Object Name|%{Get-Content -Raw \$_})-join ''\n"
            "\$p=Join-Path \$PWD '$archiveFileName'\n"
            "[IO.File]::WriteAllBytes(\$p,[Convert]::FromBase64String(\$b))\n"
            "\$h=(Get-FileHash \$p -Algorithm SHA256).Hash.ToLower()\n"
            "if(\$h -eq '$sha256Hex'){\n"
            "mkdir -Force '$outputDir'|Out-Null\n"
            "tar -xf \$p -C '$outputDir'\n"
            "rm _ih_*.b64,\$p\n"
            "echo 'OK_EXTRACTED: $outputDir'\n"
            "}else{echo \"HASH_MISMATCH: \$h\"}\n",

      // Pure Windows CMD using built-in certutil.exe + tar.exe (`tar -xf` auto-detects gz/bz2)
      BatchShell.windowsCmd =>
        'del /q _ih_all.b64 $archiveFileName 2>nul & '
            '(for /f "delims=" %f in (\'dir /b /on _ih_*.b64\') do @type "%f")>_ih_all.b64 && '
            'certutil -f -decode _ih_all.b64 $archiveFileName >nul && '
            'certutil -hashfile $archiveFileName SHA256 | findstr /i "$sha256Hex" && '
            '(mkdir "$outputDir" 2>nul & tar -xf $archiveFileName -C "$outputDir" && '
            'del /q _ih_*.b64 $archiveFileName && echo OK_EXTRACTED: $outputDir) || '
            'echo HASH_MISMATCH\n',

      // macOS / Linux Terminal (`tar -xf` auto-detects both .tar.bz2 and .tar.gz)
      BatchShell.macosTerminal =>
        'cat _ih_*.b64 | base64 -d > $archiveFileName && '
            'echo "$sha256Hex  $archiveFileName" | shasum -a 256 -c - && '
            'mkdir -p "$outputDir" && '
            'tar -xf $archiveFileName -C "$outputDir" && '
            'rm -f _ih_*.b64 $archiveFileName && echo "OK_EXTRACTED: $outputDir"\n',
    };
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}
