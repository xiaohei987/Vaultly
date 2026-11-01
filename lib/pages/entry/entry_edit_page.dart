import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../models/vault_models.dart';
import '../../services/totp.dart';
import '../../state/providers.dart';
import '../../widgets/password_generator_dialog.dart';
import '../../widgets/section_header.dart';
import '../../widgets/strength_meter.dart';

/// 条目编辑（新增 / 修改）：分类、名称、账号、密码（生成器）、TOTP、
/// 备注、标签、收藏、颜色。
class EntryEditPage extends ConsumerStatefulWidget {
  const EntryEditPage({super.key, this.entryId});

  final String? entryId;

  @override
  ConsumerState<EntryEditPage> createState() => _EntryEditPageState();
}

class _EntryEditPageState extends ConsumerState<EntryEditPage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _accountController = TextEditingController();
  final _passwordController = TextEditingController();
  final _totpController = TextEditingController();
  final _noteController = TextEditingController();

  String? _categoryId;
  String? _color;
  bool _favorite = false;
  final Set<String> _tagIds = {};
  TotpAlgorithm _totpAlgorithm = TotpAlgorithm.sha1;
  int _totpDigits = 6;
  int _totpPeriod = 30;
  bool _busy = false;
  String? _totpError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadExisting());
  }

  @override
  void dispose() {
    _nameController.dispose();
    _accountController.dispose();
    _passwordController.dispose();
    _totpController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _loadExisting() {
    final repo = ref.read(vaultSessionProvider).value?.repository;
    if (repo == null) {
      return;
    }
    final entry = widget.entryId == null ? null : repo.entryById(widget.entryId!);
    if (entry != null) {
      setState(() {
        _nameController.text = entry.name;
        _accountController.text = entry.account;
        _passwordController.text = entry.password;
        _totpController.text = entry.totpSecret;
        _noteController.text = entry.note;
        _categoryId = entry.categoryId;
        _color = entry.color;
        _favorite = entry.favorite;
        _tagIds.addAll(entry.tagIds);
        _totpAlgorithm = entry.totpAlgorithm;
        _totpDigits = entry.totpDigits;
        _totpPeriod = entry.totpPeriod;
      });
    }
  }

  /// 生成随机强密码：弹出可调长度 / 字符集的生成器（features/0001）。
  Future<void> _generatePassword() async {
    final currentLength = _passwordController.text.length;
    final password = await showDialog<String>(
      context: context,
      builder: (_) => PasswordGeneratorDialog(
        initialLength: (currentLength >= 8 && currentLength <= 64)
            ? currentLength
            : 16,
      ),
    );
    if (password == null || password.isEmpty) {
      return;
    }
    setState(() {
      _passwordController.value = TextEditingValue(
        text: password,
        selection: TextSelection.collapsed(offset: password.length),
      );
    });
  }

  /// 解析 TOTP 输入：裸 Base32 或 otpauth:// 链接；解析出的
  /// 算法 / 位数 / 周期一并带入表单（interfaces/0001 totp_* 字段）。
  void _parseTotp() {
    final input = _totpController.text.trim();
    if (input.isEmpty) {
      setState(() => _totpError = null);
      return;
    }
    try {
      final parsed = TotpService.parsePastedSecret(input);
      setState(() {
        _totpError = null;
        _totpController.value = TextEditingValue(
          text: parsed.secretBase32,
          selection: TextSelection.collapsed(
            offset: parsed.secretBase32.length,
          ),
        );
        _totpAlgorithm = parsed.algorithm;
        _totpDigits = parsed.digits;
        _totpPeriod = parsed.period;
      });
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'TOTP 密钥有效（${parsed.algorithm.name.toUpperCase()} / '
            '${parsed.digits} 位 / ${parsed.period} 秒）',
          ),
        ),
      );
    } on FormatException catch (e) {
      setState(() => _totpError = e.message);
    }
  }

  Future<void> _save() async {
    final repo = ref.read(vaultSessionProvider).value?.repository;
    if (repo == null || !_formKey.currentState!.validate()) {
      return;
    }
    setState(() => _busy = true);
    try {
      final existing =
          widget.entryId == null ? null : repo.entryById(widget.entryId!);
      final now = DateTime.now().millisecondsSinceEpoch;
      final entry = AccountEntry(
        id: existing?.id ?? uuidV4(),
        categoryId: _categoryId ?? repo.snapshot.categories.first.id,
        name: _nameController.text.trim(),
        account: _accountController.text.trim(),
        password: _passwordController.text,
        totpSecret: _totpController.text.trim(),
        totpAlgorithm: _totpAlgorithm,
        totpDigits: _totpDigits,
        totpPeriod: _totpPeriod,
        note: _noteController.text,
        color: _color ??
            (existing == null
                ? EntryPalette.colorFor(_nameController.text.trim())
                : ''),
        favorite: _favorite,
        tagIds: _tagIds.toList(),
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
        deletedAt: existing?.deletedAt,
      );
      await repo.upsertEntry(entry, previous: existing);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(vaultSessionProvider).value;
    final repo = session?.repository;
    if (repo == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final data = repo.snapshot;
    _categoryId ??= data.categories.firstOrNull?.id;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.entryId == null ? '新增条目' : '编辑条目'),
        actions: [
          IconButton(
            onPressed: _busy ? null : _save,
            icon: const Icon(Icons.check),
            tooltip: '保存',
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            const SectionHeader('基本信息'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: _categoryId,
                      decoration: const InputDecoration(labelText: '分类 *'),
                      items: data.categories
                          .map(
                            (c) => DropdownMenuItem(value: c.id, child: Text(c.name)),
                          )
                          .toList(),
                      onChanged: (v) => setState(() => _categoryId = v),
                      validator: (v) => v == null ? '请选择分类' : null,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _nameController,
                      decoration: const InputDecoration(labelText: '名称 *'),
                      validator: (v) =>
                          (v == null || v.trim().isEmpty) ? '名称不能为空' : null,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _accountController,
                      decoration: const InputDecoration(
                        labelText: '账号（用户名 / 手机号 / 邮箱）',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            const SectionHeader('凭据'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    TextFormField(
                      controller: _passwordController,
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: '密码 / 密钥',
                        suffixIcon: IconButton(
                          tooltip: '生成随机强密码',
                          icon: const Icon(Icons.casino_outlined),
                          onPressed: _generatePassword,
                        ),
                      ),
                    ),
                    StrengthMeter(password: _passwordController.text),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _totpController,
                      decoration: InputDecoration(
                        labelText: 'TOTP 密钥（Base32 或 otpauth:// 链接）',
                        helperText: '粘贴后点击右侧按钮校验',
                        errorText: _totpError,
                        suffixIcon: IconButton(
                          tooltip: '校验密钥',
                          icon: const Icon(Icons.verified_outlined),
                          onPressed: _parseTotp,
                        ),
                      ),
                    ),
                    if (_totpController.text.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<TotpAlgorithm>(
                              initialValue: _totpAlgorithm,
                              decoration: const InputDecoration(
                                labelText: 'TOTP 算法',
                                isDense: true,
                              ),
                              items: TotpAlgorithm.values
                                  .map(
                                    (a) => DropdownMenuItem(
                                      value: a,
                                      child: Text(a.name.toUpperCase()),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (v) => setState(
                                () => _totpAlgorithm = v ?? TotpAlgorithm.sha1,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: DropdownButtonFormField<int>(
                              initialValue: _totpDigits,
                              decoration: const InputDecoration(
                                labelText: '位数',
                                isDense: true,
                              ),
                              items: const [6, 8]
                                  .map(
                                    (d) => DropdownMenuItem(
                                      value: d,
                                      child: Text('$d 位'),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (v) =>
                                  setState(() => _totpDigits = v ?? 6),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: DropdownButtonFormField<int>(
                              initialValue: _totpPeriod,
                              decoration: const InputDecoration(
                                labelText: '周期（秒）',
                                isDense: true,
                              ),
                              items: const [30, 60]
                                  .map(
                                    (p) => DropdownMenuItem(
                                      value: p,
                                      child: Text('$p 秒'),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (v) =>
                                  setState(() => _totpPeriod = v ?? 30),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            const SectionHeader('备注与其他'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFormField(
                      controller: _noteController,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: '备注 / 恢复码 / 2FA 备注',
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      title: const Text('收藏置顶'),
                      value: _favorite,
                      onChanged: (v) => setState(() => _favorite = v),
                      contentPadding: EdgeInsets.zero,
                    ),
                    const SizedBox(height: 8),
                    Text('标签', style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final tag in data.tags)
                          FilterChip(
                            label: Text(tag.name),
                            selected: _tagIds.contains(tag.id),
                            onSelected: (selected) => setState(() {
                              selected
                                  ? _tagIds.add(tag.id)
                                  : _tagIds.remove(tag.id);
                            }),
                          ),
                        ActionChip(
                          avatar: const Icon(Icons.add, size: 18),
                          label: const Text('新建标签'),
                          onPressed: () => _createTag(repo),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text('颜色', style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final c in EntryPalette.colors)
                          _ColorSwatch(
                            colorHex: c,
                            selected: _color == c,
                            onTap: () => setState(() => _color = c),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _busy ? null : _save,
              child: Text(_busy ? '保存中…' : '保存'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createTag(VaultRepository repo) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('新建标签'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '标签名'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) {
      return;
    }
    final tag = await repo.createTag(name);
    if (mounted) {
      setState(() => _tagIds.add(tag.id));
    }
  }
}

/// 颜色选择圆点：选中描边 + 按背景亮度自适应对勾颜色。
class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({
    required this.colorHex,
    required this.selected,
    required this.onTap,
  });

  final String colorHex;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = Color(
      int.parse(colorHex.replaceFirst('#', ''), radix: 16),
    ).withAlpha(255);
    // 业务预设色跨深浅模式共用，前景按亮度自适应保证对勾可读。
    final checkColor =
        color.computeLuminance() > 0.5 ? Colors.black87 : Colors.white;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: selected
              ? Border.all(
                  color: Theme.of(context).colorScheme.primary,
                  width: 3,
                )
              : null,
        ),
        child: selected ? Icon(Icons.check, size: 18, color: checkColor) : null,
      ),
    );
  }
}
