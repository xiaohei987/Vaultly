import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/models/entry_filter.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/services/csv_import_service.dart';
import 'package:vaultly/services/vault_repository.dart';
import 'package:vaultly/services/vault_store.dart';

/// CSV 导入验收（features/0003）：
/// - 通用 CSV 与常见密码管理器导出格式可导入（预设命中主要字段）
/// - 映射可调整、未映射列不静默丢失（并入备注或明确忽略）
/// - 重复条目提示且可跳过
/// - 结果报告与实际导入数量一致
/// - 仅支持 UTF-8（含 BOM）
void main() {
  final service = CsvImportService();

  group('编码与解析', () {
    test('UTF-8 无 BOM', () {
      final bytes = Uint8List.fromList(utf8.encode('name,username,password\nA,u1,p1\n'));
      final text = service.decodeCsvBytes(bytes);
      expect(text.startsWith('name,'), isTrue);
    });

    test('UTF-8 BOM 容错', () {
      final raw = utf8.encode('name,username\nA,u1\n');
      final bytes = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...raw]);
      expect(service.decodeCsvBytes(bytes), 'name,username\nA,u1\n');
    });

    test('非 UTF-8（GBK 字节）明确报错', () {
      // "密码" 的 GBK 编码字节，非合法 UTF-8 序列。
      final bytes = Uint8List.fromList([0xC3, 0xDC, 0xC2, 0xEB, 0x0A]);
      expect(
        () => service.decodeCsvBytes(bytes),
        throwsA(isA<CsvImportException>()),
      );
    });

    test('解析含引号转义与空行', () {
      final rows = service.parse('name,note\n"A,1","line1\nline2"\n\nB,x\n');
      expect(rows, hasLength(3));
      expect(rows[1][0], 'A,1');
      expect(rows[1][1], contains('\n'));
    });
  });

  group('预设映射', () {
    test('Chrome 导出格式命中名称/账号/密码', () {
      const header = ['name', 'url', 'username', 'password', 'note'];
      final preset = service.detectPreset(header);
      expect(preset, isNotNull);
      final mapping = service.buildMapping(header, preset);
      expect(mapping.fields[CsvField.name], 0);
      expect(mapping.fields[CsvField.account], 2);
      expect(mapping.fields[CsvField.password], 3);
      expect(mapping.fields[CsvField.note], 4);
    });

    test('Bitwarden 导出格式命中 TOTP', () {
      const header = [
        'folder', 'favorite', 'type', 'name', 'notes', 'fields', 'reprompt',
        'login_uri', 'login_username', 'login_password', 'login_totp',
      ];
      final preset = service.detectPreset(header);
      expect(preset!.name, 'Bitwarden');
      final mapping = service.buildMapping(header, preset);
      expect(mapping.fields[CsvField.name], 3);
      expect(mapping.fields[CsvField.account], 8);
      expect(mapping.fields[CsvField.password], 9);
      expect(mapping.fields[CsvField.totp], 10);
    });

    test('Firefox / LastPass / 1Password 预设可识别', () {
      // Firefox 导出（logins.csv）。
      const firefoxHeader = ['url', 'username', 'password', 'httpRealm', 'notes'];
      expect(service.detectPreset(firefoxHeader)!.name, 'Firefox');
      // LastPass 导出。
      const lastpassHeader = ['url', 'username', 'password', 'extra', 'name'];
      expect(service.detectPreset(lastpassHeader)!.name, 'LastPass');
      // 1Password 导出。
      const onePasswordHeader = [
        'Title', 'Url', 'Username', 'Password', 'OTPAuth', 'Notes',
      ];
      expect(service.detectPreset(onePasswordHeader)!.name, '1Password');
    });

    test('无命中列时返回 null（手动映射）', () {
      expect(service.detectPreset(['foo', 'bar']), isNull);
    });
  });

  group('映射与未映射列', () {
    test('忽略列并入备注', () {
      const header = ['name', 'username', 'password', 'url'];
      final mapping = service.buildMapping(header, service.detectPreset(header));
      mapping.setAppendToNote(3);
      final mapped = service.mapRows(
        [
          header,
          ['MySite', 'u1', 'p1', 'https://x.example.com'],
        ],
        mapping,
        startRow: 1,
        limit: 1,
      ).single;
      expect(mapped.name, 'MySite');
      expect(mapped.account, 'u1');
      expect(mapped.password, 'p1');
      expect(mapped.note, 'url: https://x.example.com');
    });

    test('映射可调整：换列映射', () {
      const header = ['name', 'username', 'password'];
      final mapping = service.buildMapping(header, null);
      mapping.assign(CsvField.name, 1);
      expect(mapping.fields[CsvField.name], 1);
      mapping.assign(CsvField.name, 0);
      expect(mapping.fields[CsvField.name], 0);
      // 一列不能映射两个字段。
      mapping.assign(CsvField.account, 0);
      expect(mapping.fields[CsvField.name], isNull);
      expect(mapping.fields[CsvField.account], 0);
    });

    test('预览默认前 5 行', () {
      final rows = [
        ['name', 'username', 'password'],
        for (var i = 1; i <= 10; i++) ['s$i', 'u$i', 'p$i'],
      ];
      final mapping = service.buildMapping(rows.first, null);
      mapping.assign(CsvField.name, 0);
      mapping.assign(CsvField.account, 1);
      mapping.assign(CsvField.password, 2);
      expect(service.mapRows(rows, mapping), hasLength(5));
      expect(service.mapRows(rows, mapping).last.name, 's5');
    });
  });

  group('导入与报告', () {
    late VaultRepository repo;
    late Directory tmp;
    VaultStore? store;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('vaultly_csv_test');
      store = VaultStore(file: File('${tmp.path}${Platform.pathSeparator}v.vly'));
      await store!.load(List<int>.generate(32, (i) => i));
      repo = VaultRepository(store: store!, passwordHistoryLimit: 10);
      repo.dek = Uint8List.fromList(List<int>.generate(32, (i) => i));
    });

    tearDown(() {
      repo.dispose();
      tmp.deleteSync(recursive: true);
    });

    test('导入归入「导入」分类并出报告；跳过行不计入成功', () async {
      final categoryId = await service.ensureImportCategory(repo);
      expect(
        repo.snapshot.categories.map((c) => c.name),
        contains('导入'),
      );
      final rows = [
        ['name', 'username', 'password'],
        ['Site1', 'u1', 'p1'],
        ['Site2', 'u2', 'p2'],
        ['', '', ''],
      ];
      final mapping = service.buildMapping(rows.first, null)
        ..assign(CsvField.name, 0)
        ..assign(CsvField.account, 1)
        ..assign(CsvField.password, 2);
      final report = await service.importRows(
        repository: repo,
        rows: rows,
        mapping: mapping,
        skipRowNumbers: {1},
        importCategoryId: categoryId,
      );
      expect(report.importedCount, 1, reason: '第 1 行被跳过，第 2 行成功');
      expect(report.skippedCount, 1);
      expect(report.failedCount, 1, reason: '空行失败（名称与账号均为空）');
      expect(report.failed.single.rowNumber, 3);
      expect(report.failed.single.reason, contains('名称与账号均为空'));
      final entries = repo.filteredEntries(const EntryFilter());
      expect(entries, hasLength(1));
      expect(entries.single.name, 'Site2');
      expect(
        repo.snapshot.categories
            .firstWhere((c) => c.id == entries.single.categoryId)
            .name,
        '导入',
      );
    });

    test('导入行按名称自动识别品牌 icon（仅视觉标识）', () async {
      final categoryId = await service.ensureImportCategory(repo);
      final rows = [
        ['name', 'username', 'password'],
        ['GitHub 主账号', 'me@example.com', 'p1'],
        ['我的GPT', 'u2', 'p2'],
        ['无名网站', 'admin', 'p3'],
      ];
      final mapping = service.buildMapping(rows.first, null)
        ..assign(CsvField.name, 0)
        ..assign(CsvField.account, 1)
        ..assign(CsvField.password, 2);
      final report = await service.importRows(
        repository: repo,
        rows: rows,
        mapping: mapping,
        importCategoryId: categoryId,
      );
      expect(report.importedCount, 3);
      final entries = repo.filteredEntries(const EntryFilter());
      String iconOf(String name) =>
          entries.firstWhere((e) => e.name == name).icon;
      expect(iconOf('GitHub 主账号'), 'github');
      expect(iconOf('我的GPT'), 'chatgpt');
      expect(iconOf('无名网站'), '', reason: '无法识别时留空，回退首字母头像');
    });

    test('重复检测按账号+名称', () async {
      await service.ensureImportCategory(repo);
      await repo.addEntries([
        AccountEntry(
          id: 'dup-1',
          categoryId: 'cat-x',
          name: 'Site1',
          account: 'u1',
          createdAt: 0,
          updatedAt: 0,
        ),
      ]);
      expect(repo.findDuplicates(name: 'site1', account: 'U1'), hasLength(1));
      expect(repo.findDuplicates(name: 'other', account: 'u1'), isEmpty);
    });
  });
}
