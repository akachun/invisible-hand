import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invisible_hand/batch/batch_transfer.dart';
import 'package:invisible_hand/protocol/hid_protocol.dart';

void main() {
  group('BatchTransferBuilder.sanitizePath & isProjectBloat', () {
    test('strips metadata junk and blocks path traversal', () {
      expect(BatchTransferBuilder.sanitizePath('__MACOSX/foo.md'), isNull);
      expect(BatchTransferBuilder.sanitizePath('docs/.DS_Store'), isNull);
      expect(BatchTransferBuilder.sanitizePath('docs/._note.md'), isNull);
      expect(BatchTransferBuilder.sanitizePath('../etc/passwd'), isNull);
      expect(BatchTransferBuilder.sanitizePath('a/../../b.txt'), isNull);
      expect(
        BatchTransferBuilder.sanitizePath('/docs\\한글문서.md'),
        'docs/한글문서.md',
      );
    });

    test('detects common project bloat folders and lockfiles', () {
      expect(BatchTransferBuilder.isProjectBloat('node_modules/a/index.js'), isTrue);
      expect(BatchTransferBuilder.isProjectBloat('.git/HEAD'), isTrue);
      expect(BatchTransferBuilder.isProjectBloat('firmware/.pio/build/a.bin'), isTrue);
      expect(BatchTransferBuilder.isProjectBloat('mobile/pubspec.lock'), isTrue);
      expect(BatchTransferBuilder.isProjectBloat('src/main.dart'), isFalse);
      expect(BatchTransferBuilder.isProjectBloat('docs/가이드.md'), isFalse);
    });
  });

  group('BatchTransferBuilder solid tar.gz round-trip', () {
    test('re-compresses into solid tar.gz, auto-unchecks bloat, and verifies SHA-256',
        () {
      final src = Archive();
      final koreanText = utf8.encode('# 안녕하세요\n`agy --version` 테스트입니다!\n' * 80);
      final jsonText = utf8.encode('{"ok": true, "items": [1, 2, 3]}');
      src.addFile(ArchiveFile('docs/가이드.md', koreanText.length, koreanText));
      src.addFile(ArchiveFile('config/settings.json', jsonText.length, jsonText));
      src.addFile(ArchiveFile('node_modules/pkg/index.js', 10, List.filled(10, 65)));
      src.addFile(ArchiveFile('__MACOSX/._가이드.md', 4, [1, 2, 3, 4]));
      src.addFile(ArchiveFile('.DS_Store', 2, [0, 0]));
      final rawZip = Uint8List.fromList(ZipEncoder().encode(src));

      final inspected = BatchTransferBuilder.inspectZipBytes(rawZip);
      expect(inspected.length, 3);
      // node_modules entry must be auto-unchecked
      final bloatItem =
          inspected.firstWhere((e) => e.path == 'node_modules/pkg/index.js');
      expect(bloatItem.isBloat, isTrue);
      expect(bloatItem.selected, isFalse);

      final plan = BatchTransferBuilder.buildPlan(
        files: inspected,
        shell: BatchShell.windowsPowerShell,
        outputDir: 'my_batch_01',
        chunkBase64Chars: 760,
      );

      expect(plan.fileCount, 2);
      expect(plan.compressedBytes, lessThan(plan.originalBytes));

      // Reassemble base64 slices -> decode -> verify SHA-256 -> gunzip -> untar
      final joinedB64 = plan.chunks.map((c) => c.base64Slice).join();
      final decodedTgz = base64Decode(joinedB64);
      final actualHash = sha256.convert(decodedTgz).toString();
      expect(actualHash, plan.sha256Hex);

      final tarData = GZipDecoder().decodeBytes(decodedTgz);
      final restored = TarDecoder().decodeBytes(tarData);
      final restoredGuide =
          restored.firstWhere((e) => e.name == 'docs/가이드.md');
      expect(restoredGuide.content, koreanText);
    });

    test('executes generated macOS shell script end-to-end with Korean filenames',
        () async {
      if (!Platform.isMacOS && !Platform.isLinux) return;

      final tmpDir = await Directory.systemTemp.createTemp('ih_batch_test_');
      try {
        final koreanContent = '한글 본문 & `agy --version` & emoji 🚀\nline 2\n';
        final files = [
          BatchFileItem(
            path: '문서/가이드.md',
            bytes: Uint8List.fromList(utf8.encode(koreanContent)),
          ),
          BatchFileItem(
            path: 'src/hello.txt',
            bytes: Uint8List.fromList(utf8.encode('hello world')),
          ),
        ];

        final plan = BatchTransferBuilder.buildPlan(
          files: files,
          shell: BatchShell.macosTerminal,
          outputDir: 'extracted_out',
          chunkBase64Chars: 760,
        );

        final result = await Process.run(
          '/bin/bash',
          ['-e', '-c', plan.fullScript],
          workingDirectory: tmpDir.path,
        );

        expect(result.exitCode, 0, reason: 'stderr: ${result.stderr}');
        expect(result.stdout.toString(), contains('OK_EXTRACTED: extracted_out'));

        final extractedKorean =
            File('${tmpDir.path}/extracted_out/문서/가이드.md');
        expect(await extractedKorean.exists(), isTrue);
        expect(await extractedKorean.readAsString(), koreanContent);

        final extractedSrc = File('${tmpDir.path}/extracted_out/src/hello.txt');
        expect(await extractedSrc.readAsString(), 'hello world');
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('generates pure ASCII commands for PowerShell, CMD, and macOS', () {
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

        for (final code in plan.fullScript.runes) {
          expect(code, lessThanOrEqualTo(0x7F),
              reason: 'Non-ASCII char found in ${shell.name} script');
        }

        switch (shell) {
          case BatchShell.windowsPowerShell:
            expect(plan.autonomousSetupCommand, isNotNull);
            expect(plan.autonomousSetupCommand, contains('Windows.Forms.TextBox'));
            expect(plan.autonomousSetupCommand, contains('AcceptsReturn=\$false'));
            expect(plan.autonomousSetupCommand, contains("Join-Path \$PWD '_ih_out.tgz'"));
            expect(plan.autonomousSetupCommand, contains('tar -xzf \$p'));
            expect(plan.autonomousSetupCommand, contains(plan.sha256Hex));
            expect(plan.autonomousBurstPayload, isNotNull);
            expect(plan.autonomousBurstPayload!.endsWith('\n'), isTrue);
            expect(plan.chunks.first.popupSetupCommand, contains('Windows.Forms.TextBox'));
            expect(plan.chunks.first.popupPayload!.endsWith('\n'), isTrue);
            expect(plan.finalizeCommand, contains("Join-Path \$PWD '_ih_out.tgz'"));
            expect(plan.finalizeCommand, contains('tar -xzf \$f'));
            expect(plan.finalizeCommand, contains(plan.sha256Hex));
          case BatchShell.windowsCmd:
            expect(plan.chunks.first.command, contains('>>_ih_001.b64 echo '));
            expect(plan.finalizeCommand, contains('certutil -f -decode'));
            expect(plan.finalizeCommand, contains('tar -xzf _ih_out.tgz'));
            expect(plan.finalizeCommand, contains(plan.sha256Hex));
          case BatchShell.macosTerminal:
            expect(plan.finalizeCommand, contains('base64 -d'));
            expect(plan.finalizeCommand, contains('tar -xzf _ih_out.tgz'));
            expect(plan.finalizeCommand, contains(plan.sha256Hex));
        }
      }
    });

    test('estimates Held-Shift burst duration realistically for 38.5k Base64',
        () {
      // Realistic Base64 with uppercase/lowercase/digit runs
      final sample38k = 'ABcd12EFgh' * 3850;
      final ultraEta = BatchTransferBuilder.estimateBurstDuration(
        sample38k,
        BatchSpeedProfile.ultraFast,
      );
      final fastEta = BatchTransferBuilder.estimateBurstDuration(
        sample38k,
        BatchSpeedProfile.fast,
      );

      expect(ultraEta.inSeconds, lessThan(700));
      expect(fastEta.inSeconds, lessThan(820));
      expect(ultraEta.inSeconds, lessThan(fastEta.inSeconds));
    });

    test('parses v2 12-byte DongleStatus with 64KB burst spool counters', () {
      final status = DongleStatus.fromBytes([
        0x02, // protocol v2
        0x03, // usbMounted | queueBusy
        0x00, // leds
        0x00,
        0x00, 0x00, // queueUsed = 0
        0x00, 0x04, // queueFree = 1024
        0x20, 0x4E, // burstUsed = 20000
        0xE0, 0xB1, // burstFree = 45536
      ]);
      expect(status.version, 2);
      expect(status.burstUsed, 20000);
      expect(status.burstFree, 45536);
      expect(status.totalPendingKeys, 20000);
    });
  });
}
