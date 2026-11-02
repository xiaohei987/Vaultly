import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/brands.dart';
import '../../core/ids.dart';
import '../../models/vault_models.dart';
import '../../services/totp.dart';
import '../../state/providers.dart';
import '../../widgets/brand_avatar.dart';
import '../../widgets/password_generator_dialog.dart';
import '../../widgets/section_header.dart';
import '../../widgets/strength_meter.dart';
import '../../widgets/totp_scan.dart';

/// 条目编辑（新增 / 修改）：分类、品牌、名称、账号、密码（生成器）、
/// TOTP（扫码 / 粘贴录入 + 校验）、备注、标签、收藏、颜色。
class EntryEditPage extends ConsumerStatefulWidget {
  const EntryEditPage({super.key, this.entryId, this.initialTotp});

  final String? entryId;

  /// 主页底部「扫码」入口直入新增时预填的识别文本（features/0004）。
  final String? initialTotp;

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
  String _brandSlug = '';
  String? _color;
  /// 用户手动改过品牌 / 分类后，自动识别不再覆盖对应字段。
  bool _brandTouched = false;
  bool _categoryTouched = false;
  bool _favorite = false;
  final Set<String> _tagIds = {};
  TotpAlgorithm _totpAlgorithm = TotpAlgorithm.sha1;
  int _totpDigits = 6;
  int _totpPeriod = 30;
  bool _busy = false;
  bool _scanning = false;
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
        _brandSlug = entry.icon;
        // 既有条目视为已手动确定，自动识别不覆盖；分类同理不自动改。
        _brandTouched = entry.icon.isNotEmpty;
        _categoryTouched = true;
        _color = entry.color;
        _favorite = entry.favorite;
        _tagIds.addAll(entry.tagIds);
        _totpAlgorithm = entry.totpAlgorithm;
        _totpDigits = entry.totpDigits;
        _totpPeriod = entry.totpPeriod;
      });
    } else if (widget.initialTotp != null) {
      // 主页扫码直入新增：按粘贴链路解析预填（有效则带入参数并提示）
      _applyTotpInput(widget.initialTotp!);
    }
  }

  /// 按名称 / 账号自动识别品牌（仅新增、且用户未手动选过品牌时生效）；
  /// 类型分类未被手动改过时，跟随品牌所属分组自动带出。
  void _autoDetect() {
    if (widget.entryId != null || _brandTouched) {
      return;
    }
    final slug = BrandCatalog.suggestSlug(
      '${_nameController.text} ${_accountController.text}',
    );
    if ((slug ?? '') == _brandSlug) {
      return;
    }
    setState(() {
      _brandSlug = slug ?? '';
      if (slug != null && !_categoryTouched) {
        final group = BrandCatalog.bySlug(slug)!.group;
        final match = ref
            .read(vaultSessionProvider)
            .value
            ?.repository
            ?.snapshot
            .categories
            .where((c) => c.name == group)
            .firstOrNull;
        if (match != null) {
          _categoryId = match.id;
        }
      }
    });
  }

  /// 品牌选择：底部弹层按分组展示，支持搜索；返回 null 表示未选择。
  Future<void> _pickBrand() async {
    final slug = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _BrandPickerSheet(
        selectedSlug: _brandSlug.isEmpty ? null : _brandSlug,
      ),
    );
    if (slug == null) {
      return;
    }
    setState(() {
      _brandSlug = slug;
      _brandTouched = true;
    });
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

  /// 既有「校验密钥」按钮入口：解析输入框当前内容。
  void _parseTotp() {
    final input = _totpController.text.trim();
    if (input.isEmpty) {
      setState(() => _totpError = null);
      return;
    }
    _applyTotpInput(input);
  }

  /// 解析 TOTP 输入文本并应用到表单：裸 Base32 或 otpauth:// 链接；
  /// 解析出的算法 / 位数 / 周期一并带入表单（interfaces/0001 totp_* 字段）。
  /// 解析失败仅更新内联错误，不改动表单已有内容（features/0004）。
  void _applyTotpInput(String input) {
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

  /// 扫码导入（features/0004 / 0005 分流）：原生扫描页返回二维码文本后，
  /// `vlyx://` 全账号导出码已在共享层就地进入导入流程；其余文本（TOTP）
  /// 走与粘贴相同的解析校验链路；用户取消（返回 null）不做任何改动。
  /// 扫码进行中忽略重复触发，避免原生结果槽位被二次调用覆盖。
  Future<void> _scanTotp() async {
    if (_scanning) {
      return;
    }
    _scanning = true;
    try {
      final text = await scanQrText(context, ref);
      if (text == null || !mounted) {
        return;
      }
      _applyTotpInput(text);
    } finally {
      _scanning = false;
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
        icon: _brandSlug,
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
                      onChanged: (v) => setState(() {
                        _categoryId = v;
                        _categoryTouched = true;
                      }),
                      validator: (v) => v == null ? '请选择分类' : null,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _nameController,
                      decoration: const InputDecoration(labelText: '名称 *'),
                      onChanged: (_) => _autoDetect(),
                      validator: (v) =>
                          (v == null || v.trim().isEmpty) ? '名称不能为空' : null,
                    ),
                    const SizedBox(height: 16),
                    _BrandField(
                      brand: BrandCatalog.bySlug(_brandSlug),
                      onPick: _pickBrand,
                      onClear: () => setState(() {
                        _brandSlug = '';
                        _brandTouched = true;
                      }),
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _accountController,
                      decoration: const InputDecoration(
                        labelText: '账号（用户名 / 手机号 / 邮箱）',
                      ),
                      onChanged: (_) => _autoDetect(),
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
                        helperText: '粘贴或扫码后点击右侧按钮校验',
                        errorText: _totpError,
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: '扫码导入',
                              icon: const Icon(Icons.qr_code_scanner),
                              onPressed: _scanTotp,
                            ),
                            IconButton(
                              tooltip: '校验密钥',
                              icon: const Icon(Icons.verified_outlined),
                              onPressed: _parseTotp,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_totpController.text.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      // 系统大字体下三列宽度不足以容纳「值 + 下拉箭头」的
                      // 固有宽度，isExpanded + FittedBox 让内容受约束缩放，
                      // 避免 RenderFlex 横向溢出告警。
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<TotpAlgorithm>(
                              initialValue: _totpAlgorithm,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: '算法',
                                isDense: true,
                              ),
                              items: TotpAlgorithm.values
                                  .map(
                                    (a) => DropdownMenuItem(
                                      value: a,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(a.name.toUpperCase()),
                                      ),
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
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: '位数',
                                isDense: true,
                              ),
                              items: const [6, 8]
                                  .map(
                                    (d) => DropdownMenuItem(
                                      value: d,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text('$d 位'),
                                      ),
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
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: '周期',
                                isDense: true,
                              ),
                              items: const [30, 60]
                                  .map(
                                    (p) => DropdownMenuItem(
                                      value: p,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text('$p 秒'),
                                      ),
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
                      runSpacing: 8,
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

/// 品牌选择字段：展示当前品牌（logo + 名称），点按弹出分组选择弹层。
class _BrandField extends StatelessWidget {
  const _BrandField({
    required this.brand,
    required this.onPick,
    required this.onClear,
  });

  final Brand? brand;
  final VoidCallback onPick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onPick,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: '品牌（图标）',
          suffixIcon: brand == null
              ? const Icon(Icons.arrow_drop_down)
              : IconButton(
                  tooltip: '清除品牌',
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: onClear,
                ),
        ),
        child: Row(
          children: [
            if (brand != null) ...[
              BrandAvatar(
                brandSlug: brand!.slug,
                fallbackName: brand!.name,
                colorHex: brand!.color,
                size: 28,
                cornerRadius: 8,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(brand!.name)),
            ] else
              Expanded(
                child: Text(
                  '自动识别或手动选择',
                  style: TextStyle(color: Theme.of(context).colorScheme.outline),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 品牌选择弹层：搜索框 + 按类型分组的 logo 网格；顶部提供「不使用品牌」。
/// 选中返回 slug（不使用品牌返回空串），下滑 / 关闭返回 null。
class _BrandPickerSheet extends StatefulWidget {
  const _BrandPickerSheet({required this.selectedSlug});

  final String? selectedSlug;

  @override
  State<_BrandPickerSheet> createState() => _BrandPickerSheetState();
}

class _BrandPickerSheetState extends State<_BrandPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.75,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: '搜索品牌',
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                ListTile(
                  leading: Icon(
                    Icons.block_outlined,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                  title: const Text('不使用品牌'),
                  onTap: () => Navigator.pop(context, ''),
                ),
                if (q.isEmpty)
                  for (final group in BrandCatalog.groups) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 12, bottom: 8),
                      child: Text(
                        group,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    _brandGrid(BrandCatalog.byGroup(group)),
                  ]
                else ...[
                  const SizedBox(height: 8),
                  _brandGrid(BrandCatalog.all.where((b) {
                    return b.name.toLowerCase().contains(q) ||
                        b.slug.contains(q) ||
                        b.aliases.any((a) => a.contains(q));
                  }).toList()),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _brandGrid(List<Brand> brands) {
    if (brands.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: Text(
            '未找到匹配的品牌',
            style: TextStyle(color: Theme.of(context).colorScheme.outline),
          ),
        ),
      );
    }
    return GridView.count(
      crossAxisCount: 4,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      mainAxisSpacing: 12,
      crossAxisSpacing: 8,
      childAspectRatio: 0.82,
      children: [
        for (final b in brands)
          _BrandCell(
            brand: b,
            selected: b.slug == widget.selectedSlug,
            onTap: () => Navigator.pop(context, b.slug),
          ),
      ],
    );
  }
}

/// 品牌网格单元：品牌色块 logo + 名称，选中描边。
class _BrandCell extends StatelessWidget {
  const _BrandCell({
    required this.brand,
    required this.selected,
    required this.onTap,
  });

  final Brand brand;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final avatar = BrandAvatar(
      brandSlug: brand.slug,
      fallbackName: brand.name,
      colorHex: brand.color,
      size: 48,
      cornerRadius: 14,
    );
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          selected
              ? Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: Theme.of(context).colorScheme.primary,
                      width: 2,
                    ),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: avatar,
                )
              : avatar,
          const SizedBox(height: 4),
          Text(
            brand.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall,
          ),
        ],
      ),
    );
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
