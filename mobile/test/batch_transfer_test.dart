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
      expect(BatchTransferBuilder.isMediaOrBinaryFile('assets/logo.png'), isTrue);
      expect(BatchTransferBuilder.isMediaOrBinaryFile('dist/app.min.js'), isTrue);
      expect(BatchTransferBuilder.isMediaOrBinaryFile('web/bundle.js.map'), isTrue);
      expect(BatchTransferBuilder.isMediaOrBinaryFile('src/main.dart'), isFalse);
    });

    test('ZeroShiftBase44 round-trips arbitrary bytes using ONLY unshifted keys', () {
      // Test all 256 byte values (even length) + odd length (257 bytes)
      final evenBytes = Uint8List.fromList(List.generate(256, (i) => i));
      final oddBytes = Uint8List.fromList([...evenBytes, 0xAB]);

      for (final data in [evenBytes, oddBytes, Uint8List(0), Uint8List.fromList([0]), Uint8List.fromList([255, 255])]) {
        final encoded = ZeroShiftBase44.encode(data);
        // Verify ZERO uppercase or shifted ASCII characters
        for (final ch in encoded.split('')) {
          expect(ZeroShiftBase44.alphabet.contains(ch), isTrue,
              reason: 'Non-Base44 char: $ch');
        }
        // Verify whitespace is ignored on decode
        final withSpaces = encoded.length > 10
            ? '${encoded.substring(0, 5)} ${encoded.substring(5)}\n'
            : encoded;
        expect(ZeroShiftBase44.decode(withSpaces), equals(data));
      }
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

      // Reassemble encoded slices -> decode Base64 -> verify SHA-256 -> decompress -> untar
      final joined = plan.chunks.map((c) => c.base64Slice).join();
      final decodedArchive = base64Decode(joined);
      final actualHash = sha256.convert(decodedArchive).toString();
      expect(actualHash, plan.sha256Hex);

      final tarData = plan.archiveFormat == 'tar.bz2'
          ? BZip2Decoder().decodeBytes(decodedArchive)
          : GZipDecoder().decodeBytes(decodedArchive);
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
            expect(plan.autonomousSetupCommand, contains('Text.StringBuilder'));
            expect(plan.autonomousSetupCommand, contains('Add_KeyPress'));
            expect(plan.autonomousSetupCommand, contains('FromBase64String'));
            expect(plan.autonomousSetupCommand, contains('tar -xf \$p'));
            expect(plan.autonomousSetupCommand, contains(plan.sha256Hex));
            expect(plan.vendorHidReceiverScript, isNotNull);
            expect(plan.vendorHidReceiverScript, contains('HidD_GetHidGuid'));
            expect(plan.vendorHidReceiverScript, contains('IH.R'));
            expect(plan.vendorHidReceiverScript, contains('0x80000000u'));
            expect(plan.vendorHidReceiverScript, contains('ca[3]==0&&ca[4]==0'));
            expect(plan.vendorHidReceiverScript, isNot(contains('WriteFile')));
            expect(plan.vendorHidReceiverScript, contains('tar -xf \$p'));
            expect(plan.vendorHidQuickScript, isNotNull);
            expect(plan.vendorHidQuickScript!.length, lessThan(600));
            expect(plan.autonomousBurstPayload, isNotNull);
            expect(plan.autonomousBurstPayload!.endsWith('\n'), isTrue);
            expect(plan.chunks.first.popupSetupCommand, contains('Add_KeyPress'));
            expect(plan.chunks.first.popupPayload!.endsWith('\n'), isTrue);
            expect(plan.finalizeCommand, contains('tar -xf \$p'));
            expect(plan.finalizeCommand, contains(plan.sha256Hex));
          case BatchShell.windowsCmd:
            expect(plan.chunks.first.command, contains('>>_ih_001.b64 echo '));
            expect(plan.finalizeCommand, contains('certutil -f -decode'));
            expect(plan.finalizeCommand, contains('tar -xf _ih_out.'));
            expect(plan.finalizeCommand, contains(plan.sha256Hex));
          case BatchShell.macosTerminal:
            expect(plan.finalizeCommand, contains('base64 -d'));
            expect(plan.finalizeCommand, contains('tar -xf _ih_out.'));
            expect(plan.finalizeCommand, contains(plan.sha256Hex));
        }
      }
    });

    test('estimates calibrated Windows USB HID burst durations accurately', () {
      final sample30k = 'abcdefghij0123456789-=[];,./ab' * 1000;
      final fast45Eta = BatchTransferBuilder.estimateBurstDuration(
        sample30k,
        BatchSpeedProfile.rolloverTurbo,
      );
      final defaultEta = BatchTransferBuilder.estimateBurstDuration(
        sample30k,
        BatchSpeedProfile.fast,
      );
      final safeEta = BatchTransferBuilder.estimateBurstDuration(
        sample30k,
        BatchSpeedProfile.safe,
      );

      expect(fast45Eta.inSeconds, lessThan(defaultEta.inSeconds));
      expect(defaultEta.inSeconds, lessThan(safeEta.inSeconds));

      // Verify 5-byte CTRL_SET_BURST_TIMING packet carries rollover flag
      final pkt = IhProtocol.buildSetBurstTimingControl(
        3,
        4,
        50,
        rollover: true,
      );
      expect(pkt, equals([0x05, 3, 4, 50, 0x01]));
    });

    test('parses v2 12-byte DongleStatus with 64KB burst spool & Vendor HID flags', () {
      final status = DongleStatus.fromBytes([
        0x02, // protocol v2
        0x1B, // usbMounted | queueBusy | vendorHidEnabled | rawHidActive
        0x00, // leds
        0x00,
        0x00, 0x00, // queueUsed = 0
        0x00, 0x04, // queueFree = 1024
        0x20, 0x4E, // burstUsed = 20000
        0xE0, 0xB1, // burstFree = 45536
      ]);
      expect(status.version, 2);
      expect(status.vendorHidEnabled, isTrue);
      expect(status.rawHidActive, isTrue);
      expect(status.burstUsed, 20000);
      expect(status.burstFree, 45536);
      expect(status.totalPendingKeys, 20000);

      final startPkt = IhProtocol.buildStartRawHidControl(0x00012345);
      expect(startPkt, equals([0x06, 0x45, 0x23, 0x01, 0x00]));
    });
  });
}
