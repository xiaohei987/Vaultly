import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/vault_models.dart';
import '../../services/csv_import_service.dart';
import '../../state/providers.dart';
import '../../widgets/error_banner.dart';

/// CSV 导入向导（features/0003）：
/// 选择 CSV → 列映射预览（前 5 行）→ 重复确认 → 导入报告。
class CsvImportPage extends ConsumerStatefulWidget {
  const CsvImportPage({super.key});

  @override
  ConsumerState<CsvImportPage> createState() => _CsvImportPageState();
}

enum _Step { pick, mapping, duplicates, report }

class _CsvImportPageState extends ConsumerState<CsvImportPage> {
  final _service = CsvImportService();
  _Step _step = _Step.pick;

  List<List<String>>? _rows;
  String? _fileName;
  CsvPreset? _preset;
  CsvMapping? _mapping;
  Map<int, List<AccountEntry>>? _duplicates;
  final Set<int> _skipRows = {};
  CsvImportReport? _report;
  String? _error;
  bool _busy = false;

  VaultRepository? _repo() => ref.watch(vaultSessionProvider).value?.repository;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('CSV 导入')),
      body: switch (_step) {
        _Step.pick => _buildPick(context),
        _Step.mapping => _buildMapping(context),
        _Step.duplicates => _buildDuplicates(context),
        _Step.report => _buildReport(context),
      },
    );
  }

  Widget _buildPick(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          '从浏览器或其他密码管理器导出的 CSV 文件导入。'
          '支持 UTF-8 编码（含 BOM）；若为 GBK 等编码请先转换。\n\n'
          '提供 Chrome / Edge、Firefox、Bitwarden、LastPass、1Password '
          '预设列映射，也可手动调整。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 24),
        if (_error != null) ...[
          ErrorBanner(message: _error!),
          const SizedBox(height: 12),
        ],
        FilledButton.icon(
          onPressed: _busy ? null : _pick,
          icon: const Icon(Icons.upload_file),
          label: Text(_busy ? '解析中…' : '选择 CSV 文件'),
        ),
        if (_fileName != null) ...[
          const SizedBox(height: 12),
          Text('已选择：$_fileName（${_rows!.length - 1} 行数据）'),
        ],
      ],
    );
  }

  Future<void> _pick() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final platform = ref.read(platformGatewayProvider);
      final picked = await platform.pickFile(extensions: ['csv', 'txt']);
      if (picked == null) {
        return;
      }
      final content = _service.decodeCsvBytes(picked.bytes);
      final rows = _service.parse(content);
      if (rows.isEmpty) {
        setState(() => _error = 'CSV 文件为空');
        return;
      }
      final preset = _service.detectPreset(rows.first);
      setState(() {
        _fileName = picked.name;
        _rows = rows;
        _preset = preset;
        _mapping = _service.buildMapping(rows.first, preset);
        _step = _Step.mapping;
      });
    } on CsvImportException catch (e) {
      setState(() => _error = e.message);
    } on Object catch (e) {
      setState(() => _error = '解析失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _buildMapping(BuildContext context) {
    final rows = _rows!;
    final mapping = _mapping!;
    final preview = _service.mapRows(rows, mapping);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('列映射', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Row(
          children: [
            Text('预设：', style: Theme.of(context).textTheme.bodySmall),
            Expanded(
              child: DropdownButton<CsvPreset?>(
                isDense: true,
                value: _preset,
                hint: const Text('无（手动映射）'),
                items: [
                  const DropdownMenuItem<CsvPreset?>(
                    value: null,
                    child: Text('无（手动映射）'),
                  ),
                  ...CsvImportService.presets.map(
                    (p) => DropdownMenuItem<CsvPreset?>(
                      value: p,
                      child: Text(p.name),
                    ),
                  ),
                ],
                onChanged: (p) {
                  setState(() {
                    _preset = p;
                    _mapping = _service.buildMapping(rows.first, p);
                  });
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ...CsvField.values.map((field) => _fieldRow(field, mapping)),
        const SizedBox(height: 16),
        Text('未映射列处理', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        ..._unmappedColumns(mapping).map(
          (col) => _columnRoleRow(col, mapping),
        ),
        const SizedBox(height: 16),
        Text('预览（前 5 行）', style: Theme.of(context).textTheme.titleSmall),
        ...preview.map(
          (r) => ListTile(
            dense: true,
            title: Text(r.name.isEmpty ? '(未命名)' : r.name),
            subtitle: Text(
              [r.account, if (r.password.isNotEmpty) '密码 ✓', if (r.totpSecret.isNotEmpty) 'TOTP ✓']
                  .join(' · '),
            ),
          ),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _prepareDuplicates,
          child: const Text('下一步：查重'),
        ),
      ],
    );
  }

  List<int> _unmappedColumns(CsvMapping mapping) {
    final mapped = mapping.fields.values.toSet();
    return [
      for (var i = 0; i < mapping.header.length; i++)
        if (!mapped.contains(i) && mapping.roleOf(i) == ColumnRole.ignored) i,
    ];
  }

  Widget _fieldRow(CsvField field, CsvMapping mapping) {
    return Row(
      children: [
        SizedBox(
          width: 88,
          child: Text(_fieldLabel(field)),
        ),
        Expanded(
          child: DropdownButton<int?>(
            isDense: true,
            isExpanded: true,
            value: mapping.fields[field],
            hint: const Text('不导入'),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('不导入')),
              for (var i = 0; i < mapping.header.length; i++)
                DropdownMenuItem<int?>(value: i, child: Text(mapping.header[i])),
            ],
            onChanged: (col) {
              setState(() {
                if (col == null) {
                  mapping.setIgnored(mapping.fields[field] ?? -1);
                } else {
                  mapping.assign(field, col);
                }
              });
            },
          ),
        ),
      ],
    );
  }

  Widget _columnRoleRow(int column, CsvMapping mapping) {
    return Row(
      children: [
        Expanded(child: Text(mapping.header[column])),
        const SizedBox(width: 8),
        SegmentedButton<ColumnRole>(
          segments: const [
            ButtonSegment(value: ColumnRole.appendToNote, label: Text('并入备注')),
            ButtonSegment(value: ColumnRole.ignored, label: Text('忽略')),
          ],
          selected: {mapping.roleOf(column)},
          onSelectionChanged: (roles) {
            setState(() {
              if (roles.first == ColumnRole.appendToNote) {
                mapping.setAppendToNote(column);
              } else {
                mapping.setIgnored(column);
              }
            });
          },
        ),
      ],
    );
  }

  String _fieldLabel(CsvField field) {
    switch (field) {
      case CsvField.name:
        return '名称';
      case CsvField.account:
        return '账号';
      case CsvField.password:
        return '密码';
      case CsvField.totp:
        return 'TOTP 密钥';
      case CsvField.note:
        return '备注';
    }
  }

  Future<void> _prepareDuplicates() async {
    final repo = _repo();
    final rows = _rows;
    final mapping = _mapping;
    if (repo == null || rows == null || mapping == null) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final duplicates = <int, List<AccountEntry>>{};
      for (var i = 1; i < rows.length; i++) {
        final mapped = _service.mapRows(rows, mapping, startRow: i, limit: 1);
        if (mapped.isEmpty) {
          continue;
        }
        final row = mapped.first;
        final existing = repo.findDuplicates(name: row.name, account: row.account);
        if (existing.isNotEmpty) {
          duplicates[i] = existing;
        }
      }
      setState(() {
        _duplicates = duplicates;
        _skipRows.clear();
        _skipRows.addAll(duplicates.keys);
        _step = _Step.duplicates;
      });
      if (duplicates.isEmpty) {
        await _doImport();
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _buildDuplicates(BuildContext context) {
    final duplicates = _duplicates!;
    if (duplicates.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('未发现疑似重复条目'),
            const SizedBox(height: 12),
            FilledButton(onPressed: _doImport, child: const Text('开始导入')),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          '发现 ${duplicates.length} 条疑似重复（按「账号 + 名称」匹配）。'
          '取消勾选的行将仍被导入。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 8),
        ...duplicates.entries.map((entry) {
          final rowNumber = entry.key;
          final existing = entry.value;
          final rows = _rows!;
          final mapping = _mapping!;
          final mapped = _service.mapRows(rows, mapping, startRow: rowNumber, limit: 1).first;
          return CheckboxListTile(
            value: _skipRows.contains(rowNumber),
            onChanged: (skip) => setState(() {
              skip == true ? _skipRows.add(rowNumber) : _skipRows.remove(rowNumber);
            }),
            title: Text('第 $rowNumber 行：${mapped.name.isEmpty ? '(未命名)' : mapped.name}'),
            subtitle: Text('与现有条目重复：${existing.map((e) => e.name).join('、')}'),
          );
        }),
        const SizedBox(height: 16),
        FilledButton(onPressed: _doImport, child: const Text('开始导入')),
      ],
    );
  }

  Future<void> _doImport() async {
    final repo = _repo();
    final rows = _rows;
    final mapping = _mapping;
    if (repo == null || rows == null || mapping == null) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final categoryId = await _service.ensureImportCategory(repo);
      final report = await _service.importRows(
        repository: repo,
        rows: rows,
        mapping: mapping,
        skipRowNumbers: _skipRows,
        importCategoryId: categoryId,
      );
      setState(() {
        _report = report;
        _step = _Step.report;
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _buildReport(BuildContext context) {
    final report = _report!;
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Center(
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Icon(
              Icons.task_alt,
              size: 32,
              color: theme.colorScheme.onPrimaryContainer,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '导入完成：成功 ${report.importedCount} 条，跳过 ${report.skippedCount} 条，'
          '失败 ${report.failedCount} 条。',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 12),
        const Text('全部条目已归入「导入」分类，可稍后整理。'),
        const SizedBox(height: 12),
        Text(
          '安全提示：导入数据已加密存储，请删除设备上的明文 CSV 源文件。',
          style: TextStyle(color: Theme.of(context).colorScheme.tertiary),
        ),
        if (report.failed.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('失败明细', style: Theme.of(context).textTheme.titleSmall),
          ...report.failed.map(
            (f) => ListTile(
              dense: true,
              leading: const Icon(Icons.error_outline, size: 18),
              title: Text('第 ${f.rowNumber} 行'),
              subtitle: Text(f.reason),
            ),
          ),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('完成'),
        ),
      ],
    );
  }
}
