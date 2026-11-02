import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/core/brands.dart';
import 'package:vaultly/widgets/brand_avatar.dart';
import 'package:vaultly/widgets/entry_tile.dart';

import 'package:vaultly/models/vault_models.dart';

/// 头像与列表条目渲染验收：
/// - 未知 / 未设置品牌 → 首字母 + 预设色兜底；
/// - 已知品牌 → 渲染品牌 logo（SVG），不再显示首字母。
void main() {
  Widget host(Widget child) => MaterialApp(
        home: Scaffold(body: Center(child: child)),
      );

  testWidgets('未设置品牌回退首字母头像', (tester) async {
    await tester.pumpWidget(host(
      const BrandAvatar(
        brandSlug: '',
        fallbackName: 'Github测试',
        colorHex: '#4C8DFF',
      ),
    ));
    expect(find.text('G'), findsOneWidget);
  });

  testWidgets('非法色值回退主题容器色，仍显示首字母', (tester) async {
    await tester.pumpWidget(host(
      const BrandAvatar(brandSlug: '', fallbackName: 'abc', colorHex: 'zzz'),
    ));
    expect(find.text('A'), findsOneWidget);
  });

  testWidgets('已知品牌渲染 SVG logo，首字母不出现', (tester) async {
    await tester.pumpWidget(host(
      const BrandAvatar(
        brandSlug: 'github',
        fallbackName: 'GitHub',
        colorHex: '#4C8DFF',
      ),
    ));
    await tester.pump();
    expect(find.byType(SvgPicture), findsOneWidget);
    expect(find.text('G'), findsNothing);
  });

  testWidgets('全部 SVG 品牌资产逐一渲染无异常', (tester) async {
    final svgBrands =
        BrandCatalog.all.where((b) => b.assetExt == 'svg').toList();
    expect(svgBrands, isNotEmpty);
    for (final b in svgBrands) {
      await tester.pumpWidget(host(
        BrandAvatar(
          brandSlug: b.slug,
          fallbackName: b.name,
          colorHex: '#4C8DFF',
        ),
      ));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '${b.slug} SVG 渲染异常');
    }
  });

  testWidgets('EntryTile 有品牌时用品牌头像', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final entry = AccountEntry(
      id: 'e1',
      categoryId: 'c1',
      name: 'GitHub',
      icon: 'github',
      color: '#4C8DFF',
      createdAt: now,
      updatedAt: now,
    );
    await tester.pumpWidget(host(
      EntryTile(entry: entry, categoryName: '开发工具'),
    ));
    await tester.pump();
    expect(find.byType(BrandAvatar), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget, reason: '标题显示名称');
    expect(find.text('开发工具'), findsOneWidget, reason: '副标题显示类型分类');
  });
}
