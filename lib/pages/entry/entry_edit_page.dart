import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../models/vault_models.dart';
import '../../services/password_generator.dart';
import '../../services/totp.dart';
import '../../services/weak_password.dart';
import '../../state/providers.dart';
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
      });
    }
  }

  Future<void> _generatePassword() async {
    final generator = PasswordGenerator();
    final currentLength = _passwordController.text.length;
    final length = (currentLength >= 8 && currentLength <= 64) ? currentLength : 16;
    final password = generator.generate(length: length);
    _passwordController.value = TextEditingValue(
      text: password,
      selection: TextSelection.collapsed(offset: password.length),
    );
  }

  /// 解析 TOTP 输入：裸 Base32 或 otpauth:// 链接。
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
        note: _noteController.text,
        color: _color ?? '',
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
          padding: const EdgeInsets.all(16),
          children: [
            DropdownButtonFormField<String>(
              initialValue: _categoryId,
              decoration: const InputDecoration(labelText: '分类 *'),
              items: data.categories
                  .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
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
            const SizedBox(height: 16),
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
            const SizedBox(height: 16),
            TextFormField(
              controller: _noteController,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: '备注 / 恢复码 / 2FA 备注',
              ),
            ),
            const SizedBox(height: 16),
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
              children: [
                for (final tag in data.tags)
                  FilterChip(
                    label: Text(tag.name),
                    selected: _tagIds.contains(tag.id),
                    onSelected: (selected) => setState(() {
                      selected ? _tagIds.add(tag.id) : _tagIds.remove(tag.id);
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
              children: EntryPalette.colors
                  .map(
                    (c) => GestureDetector(
                      onTap: () => setState(() => _color = c),
                      child: CircleAvatar(
                        backgroundColor: Color(
                          int.parse(c.replaceFirst('#', ''), radix: 16),
                        ).withAlpha(255),
                        child: _color == c
                            ? const Icon(Icons.check, color: Colors.white)
                            : null,
                      ),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 32),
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
