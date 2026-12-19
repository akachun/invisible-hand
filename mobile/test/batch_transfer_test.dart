import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invisible_hand/batch/batch_transfer.dart';

void main() {
  group('BatchTransferBuilder.sanitizePath', () {
    test('strips metadata junk and blocks path traversal', () {
      expect(BatchTransferBuilder.sanitizePath('__MACOSX/foo.md'), isNull);
      expect(BatchTransferBuilder.sanitizePath('docs/.DS_Store'), isNull);
      expect(BatchTransferBuilder.sanitizePath('docs/._note.md'), isNull);
      expect(BatchTransferBuilder.sanitizePath('../etc/passwd'), isNull);
      expect(BatchTransferBuilder.sanitizePath('a/../../b.txt'), isNull);
      expect(BatchTransferBuilder.sanitizePath('/docs\\한글문서.md'), 'docs/한글문서.md');
    });
  });

  group('BatchTransferBuilder inspect + buildPlan round-trip', () {
    test('re-compresses, chunks, and verifies SHA-256 & Korean filenames', () {
      // Build an input zip containing nested dirs, Korean filename, and macOS junk
      final src = Archive();
      final koreanText = utf8.encode('# 안녕하세요\n`agy --version` 테스트입니다!\n' * 80);
      final jsonText = utf8.encode('{"ok": true, "items": [1, 2, 3]}');
      src.addFile(ArchiveFile('docs/가이드.md', koreanText.length, koreanText));
      src.addFile(ArchiveFile('config/settings.json', jsonText.length, jsonText));
      src.addFile(ArchiveFile('__MACOSX/._가이드.md', 4, [1, 2, 3, 4]));
      src.addFile(ArchiveFile('.DS_Store', 2, [0, 0]));
      final rawZip = Uint8List.fromList(ZipEncoder().encode(src));

      final inspected = BatchTransferBuilder.inspectZipBytes(rawZip);
      expect(inspected.length, 2);
      expect(inspected.map((e) => e.path), containsAll(['docs/가이드.md', 'config/settings.json']));

      // Build chunked plan (small chunk size to force multiple chunks)
      final plan = BatchTransferBuilder.buildPlan(
        files: inspected,
        shell: BatchShell.windowsPowerShell,
        outputDir: 'my_batch_01',
        chunkBase64Chars: 760,
      );

      expect(plan.chunks.length, greaterThanOrEqualTo(1));
      expect(plan.compressedBytes, lessThan(plan.originalBytes));

      // Reassemble base64 slices from chunks -> decode -> verify SHA-256 & unzip
      final joinedB64 = plan.chunks.map((c) => c.base64Slice).join();
      final decodedZip = base64Decode(joinedB64);
      final actualHash = sha256.convert(decodedZip).toString();
      expect(actualHash, plan.sha256Hex);

      final restored = ZipDecoder().decodeBytes(decodedZip);
      final restoredGuide = restored.firstWhere((e) => e.name == 'docs/가이드.md');
      expect(restoredGuide.content, koreanText);
    });

    test('generates pure ASCII shell commands for PowerShell, CMD, and macOS', () {
      final item = BatchFileItem(
        path: '한글/테스트.txt',
        bytes: Uint8List.fromList(utf8.encode('Hello 한글!')),
      );

      for (final shell in BatchShell.values) {
        final plan = BatchTransferBuilder.buildPlan(
          files: [item],
          shell: shell,
          outputDir: 'out_test',
        );

        // Every generated command MUST be 100% pure ASCII (no IME switching ever!)
        for (final script in [
          plan.initCommand,
          ...plan.chunks.map((c) => c.command),
          plan.finalizeCommand,
        ]) {
          for (final code in script.runes) {
            expect(code, lessThanOrEqualTo(0x7F),
                reason: 'Non-ASCII char found in ${shell.name} script');
          }
        }

        // Verify shell-specific tooling keywords
        switch (shell) {
          case BatchShell.windowsPowerShell:
            expect(plan.finalizeCommand, contains('Text.Encoding]::UTF8'));
            expect(plan.finalizeCommand, contains(plan.sha256Hex));
          case BatchShell.windowsCmd:
            expect(plan.finalizeCommand, contains('certutil -f -decode'));
            expect(plan.finalizeCommand, contains('tar -xf _ih_out.zip'));
            expect(plan.finalizeCommand, contains(plan.sha256Hex));
          case BatchShell.macosTerminal:
            expect(plan.finalizeCommand, contains('base64 -d'));
            expect(plan.finalizeCommand, contains('ditto -x -k'));
            expect(plan.finalizeCommand, contains(plan.sha256Hex));
        }
      }
    });
  });
}
