import 'dart:convert';
import 'dart:typed_data';

import 'package:csv/csv.dart' as csv;

import '../core/brands.dart';
import '../core/ids.dart';
import '../models/vault_models.dart';
import 'vault_repository.dart';

/// CSV 导入（features/0003）。
///
/// 流程：选择 CSV → 解析（UTF-8，含 BOM 容错）→ 字段映射向导
/// （预设映射 + 可调整 + 忽略列可并入备注）→ 重复检测（账号+名称）
/// → 导入「导入」分类 → 结果报告。
class CsvImportService {
  CsvImportService();

  /// 预设映射来源清单（features/0003 待定项决策）：
  /// Chrome、Edge、Firefox、Bitwarden、LastPass、1Password。
  static const List<CsvPreset> presets = [
    CsvPreset(
      name: 'Chrome / Edge',
      columns: {
        CsvField.name: ['name', 'title'],
        CsvField.account: ['username', 'login_username', 'user name'],
        CsvField.password: ['password', 'login_password'],
        CsvField.note: ['note', 'notes', 'comment'],
      },
    ),
    CsvPreset(
      name: 'Firefox',
      columns: {
        CsvField.name: ['name', 'title', 'url'],
        CsvField.account: ['username', 'login_username'],
        CsvField.password: ['password', 'login_password'],
        CsvField.note: ['notes', 'httprealm'],
      },
    ),
    CsvPreset(
      name: 'Bitwarden',
      columns: {
        CsvField.name: ['name', 'title'],
        CsvField.account: ['login_username', 'username'],
        CsvField.password: ['login_password', 'password'],
        CsvField.totp: ['login_totp', 'totp'],
        CsvField.note: ['notes', 'note'],
      },
    ),
    CsvPreset(
      name: 'LastPass',
      columns: {
        CsvField.name: ['name', 'title'],
        CsvField.account: ['username'],
        CsvField.password: ['password'],
        CsvField.note: ['extra', 'note'],
      },
    ),
    CsvPreset(
      name: '1Password',
      columns: {
        CsvField.name: ['title', 'name'],
        CsvField.account: ['username', 'user name'],
        CsvField.password: ['password'],
        CsvField.totp: ['otpauth', 'totp', 'one-time password'],
        CsvField.note: ['notes', 'notesplain'],
      },
    ),
  ];

  /// 解码 CSV 字节。仅支持 UTF-8（含 BOM）；非 UTF-8 抛
  /// [CsvImportException]（features/0003 待定项决策：MVP 编码范围）。
  String decodeCsvBytes(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: false);
    }
    try {
      return utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      throw const CsvImportException(
        '文件不是 UTF-8 编码（如 GBK），请先转换为 UTF-8 后重试',
      );
    }
  }

  /// 解析 CSV 文本为行列。返回 null 表示无可解析内容。
  List<List<String>> parse(String content) {
    // csv 包默认行尾为 \r\n；浏览器 / 密码管理器导出既有 \r\n 也有 \n，
    // 按内容自动适配，避免 \n 行尾文件整段被当作单行。
    final eol = content.contains('\r\n') ? '\r\n' : '\n';
    final parsed = csv.CsvToListConverter(
      shouldParseNumbers: false,
      allowInvalid: false,
      eol: eol,
    ).convert(content);
    // 去掉完全空行。
    return parsed
        .where((row) => row.any((cell) => cell.toString().trim().isNotEmpty))
        .map((row) => row.map((c) => c?.toString() ?? '').toList())
        .toList();
  }

  /// 从表头自动匹配预设（按命中列数最多的预设；不要求全部命中）。
  CsvPreset? detectPreset(List<String> header) {
    final lowered = header.map((h) => h.trim().toLowerCase()).toList();
    CsvPreset? best;
    var bestScore = 0;
    for (final preset in presets) {
      var score = 0;
      preset.columns.forEach((field, names) {
        for (final candidate in names) {
          if (lowered.contains(candidate)) {
            score++;
            break;
          }
        }
      });
      if (score > bestScore) {
        bestScore = score;
        best = preset;
      }
    }
    return bestScore >= 2 ? best : null;
  }

  /// 构造默认映射：预设命中列 → 对应字段；其余列标记为「忽略」。
  CsvMapping buildMapping(List<String> header, CsvPreset? preset) {
    final mapping = CsvMapping(header: header);
    if (preset != null) {
      final lowered = header.map((h) => h.trim().toLowerCase()).toList();
      preset.columns.forEach((field, names) {
        for (final candidate in names) {
          final idx = lowered.indexOf(candidate);
          if (idx >= 0) {
            mapping.assign(field, idx);
            break;
          }
        }
      });
    }
    return mapping;
  }

  /// 映射后的预览行（features/0003：示例展示前 5 行）。
  List<MappedRow> mapRows(List<List<String>> rows, CsvMapping mapping,
      {int startRow = 1, int limit = 5}) {
    final result = <MappedRow>[];
    final end = (startRow + limit).clamp(startRow, rows.length);
    for (var i = startRow; i < end; i++) {
      result.add(_mapRow(rows[i], mapping));
    }
    return result;
  }

  MappedRow _mapRow(List<String> row, CsvMapping mapping) {
    String at(int? index) {
      if (index == null || index < 0 || index >= row.length) {
        return '';
      }
      return row[index].trim();
    }

    final extra = <String>[];
    for (var i = 0; i < mapping.header.length; i++) {
      if (mapping.roleOf(i) == ColumnRole.appendToNote) {
        final value = at(i);
        final columnName = mapping.header[i];
        if (value.isNotEmpty) {
          extra.add('$columnName: $value');
        }
      }
    }
    final note = [at(mapping.fields[CsvField.note]), ...extra]
        .where((s) => s.isNotEmpty)
        .join('\n');
    return MappedRow(
      name: at(mapping.fields[CsvField.name]),
      account: at(mapping.fields[CsvField.account]),
      password: at(mapping.fields[CsvField.password]),
      totpSecret: at(mapping.fields[CsvField.totp]),
      note: note,
    );
  }

  /// 执行导入：
  /// - 全部条目归入自动创建的「导入」分类；
  /// - [skipIds] 为用户选择跳过的重复行（按数据行号，自 1 起，不含表头）；
  /// - 返回报告：成功 N 条、跳过 M 条、失败 K 条（含行号与原因）。
  /// 全部条目一次性批量写入，避免逐行触发全库加密重写落盘。
  Future<CsvImportReport> importRows({
    required VaultRepository repository,
    required List<List<String>> rows,
    required CsvMapping mapping,
    Set<int> skipRowNumbers = const {},
    required String importCategoryId,
  }) async {
    final report = CsvImportReport();
    final pending = <AccountEntry>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var i = 1; i < rows.length; i++) {
      final rowNumber = i; // 数据行号（自 1 起，不含表头）
      if (skipRowNumbers.contains(rowNumber)) {
        report.skipped.add(rowNumber);
        continue;
      }
      final mapped = _mapRow(rows[i], mapping);
      if (mapped.name.isEmpty && mapped.account.isEmpty) {
        report.failed.add(
          RowFailure(rowNumber: rowNumber, reason: '名称与账号均为空'),
        );
        continue;
      }
      pending.add(
        AccountEntry(
          id: uuidV4(),
          categoryId: importCategoryId,
          name: mapped.name.isEmpty ? '(未命名)' : mapped.name,
          account: mapped.account,
          password: mapped.password,
          totpSecret: mapped.totpSecret,
          note: mapped.note,
          // 品牌仅视觉标识：按名称 / 账号自动识别，可在编辑页修改。
          icon: BrandCatalog.suggestSlug(
            '${mapped.name} ${mapped.account}',
          ) ?? '',
          createdAt: now,
          updatedAt: now,
        ),
      );
      report.imported.add(rowNumber);
    }
    try {
      await repository.addEntries(pending);
    } on Object catch (e) {
      // 批量写入失败时，将全部待写入行记为失败并回滚报告。
      for (final rowNumber in report.imported) {
        report.failed.add(RowFailure(rowNumber: rowNumber, reason: e.toString()));
      }
      report.imported.clear();
    }
    return report;
  }

  /// 确保内置「导入」分类存在，返回其 id。
  /// 缺失（如旧版本库文件）时按预置分类重建，保持不可删除语义（interfaces/0001）。
  Future<String> ensureImportCategory(VaultRepository repository) async {
    final categories = repository.snapshot.categories;
    for (final c in categories) {
      if (c.name == BuiltInCategories.importCategoryName) {
        return c.id;
      }
    }
    final created = await repository.createCategory(
      BuiltInCategories.importCategoryName,
      builtIn: true,
    );
    return created.id;
  }
}

/// CSV 字段（Vaultly 侧映射目标）。
enum CsvField { name, account, password, totp, note }

/// 列角色：未映射 / 并入备注 / 忽略。
enum ColumnRole { unmapped, appendToNote, ignored }

/// 预设映射。
class CsvPreset {
  const CsvPreset({required this.name, required this.columns});

  final String name;
  final Map<CsvField, List<String>> columns;
}

/// 一次导入的列映射。
class CsvMapping {
  CsvMapping({required this.header});

  final List<String> header;

  /// 字段 → 列号。
  final Map<CsvField, int> fields = {};

  /// 列角色（默认忽略）。
  final Map<int, ColumnRole> roles = {};

  ColumnRole roleOf(int column) => roles[column] ?? ColumnRole.ignored;

  void assign(CsvField field, int column) {
    // 同一列不能同时映射到两个字段；同字段换列时清理旧列。
    final existing = fields[field];
    if (existing != null) {
      roles.remove(existing);
    }
    final conflicts = [
      for (final e in fields.entries)
        if (e.value == column && e.key != field) e.key,
    ];
    for (final f in conflicts) {
      fields.remove(f);
    }
    fields[field] = column;
    roles[column] = ColumnRole.unmapped;
  }

  void setAppendToNote(int column) {
    _clearColumn(column);
    roles[column] = ColumnRole.appendToNote;
  }

  void setIgnored(int column) {
    _clearColumn(column);
    roles[column] = ColumnRole.ignored;
  }

  void _clearColumn(int column) {
    fields.removeWhere((f, col) => col == column);
  }
}

/// 映射后的行数据。
class MappedRow {
  const MappedRow({
    required this.name,
    required this.account,
    required this.password,
    required this.totpSecret,
    required this.note,
  });

  final String name;
  final String account;
  final String password;
  final String totpSecret;
  final String note;
}

/// 导入报告（features/0003：成功 N 条、跳过 M 条、失败 K 条含行号与原因）。
class CsvImportReport {
  final List<int> imported = [];
  final List<int> skipped = [];
  final List<RowFailure> failed = [];

  int get importedCount => imported.length;
  int get skippedCount => skipped.length;
  int get failedCount => failed.length;
}

class RowFailure {
  const RowFailure({required this.rowNumber, required this.reason});

  final int rowNumber;
  final String reason;
}

class CsvImportException implements Exception {
  const CsvImportException(this.message);
  final String message;

  @override
  String toString() => message;
}
