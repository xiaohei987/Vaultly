import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/core/brands.dart';
import 'package:vaultly/services/keepass/brand_icon_codec.dart';

/// 品牌图标编解码验收（features/0007 / ADR 0011「品牌图标同步」）：
/// - 确定性 UUID 与哈希稳定性（往返反查的基础）；
/// - 哈希反查命中恢复品牌引用、未命中回退；
/// - 真实渲染链路：SVG / PNG 品牌归一化为 128×128 PNG。
void main() {
  // 固定字节假渲染器：同 slug 稳定、跨 slug 不同。
  final fake = _FixedRasterizer();

  BrandIconCodec codec() => BrandIconCodec(rasterizer: fake);

  test('hashBytes：相同字节同哈希，不同字节不同哈希', () {
    final c = codec();
    final a = Uint8List.fromList([1, 2, 3]);
    expect(c.hashBytes(a), c.hashBytes(Uint8List.fromList([1, 2, 3])));
    expect(c.hashBytes(a), isNot(c.hashBytes(Uint8List.fromList([9, 9]))));
    expect(c.hashBytes(a).length, 64, reason: 'SHA-256 hex');
  });

  test('uuidFor：同品牌稳定、跨品牌不同', () {
    final c = codec();
    expect(c.uuidFor('github').string, c.uuidFor('github').string);
    expect(c.uuidFor('github').string, isNot(c.uuidFor('qq').string));
  });

  test('buildHashIndex：全品牌入表，resolveBrand 命中恢复 slug', () async {
    final c = codec();
    final index = await c.buildHashIndex();
    expect(index.length, BrandCatalog.all.length,
        reason: '假渲染器对全部品牌可渲染');
    final githubPng = await fake.render(BrandCatalog.bySlug('github')!);
    final resolved = await c.resolveBrand(githubPng!);
    expect(resolved, 'github');
  });

  test('resolveBrand：外来字节未命中返回 null（回退默认图标）', () async {
    final c = codec();
    final resolved = await c.resolveBrand([1, 2, 3, 4, 5]);
    expect(resolved, isNull);
  });

  test('normalizePng：未知品牌返回 null', () async {
    expect(await codec().normalizePng('not-a-brand'), isNull);
  });

  testWidgets('真实渲染：SVG 品牌归一化为 128×128 PNG', (tester) async {
    // github 为单色 SVG 资产；离屏渲染需真实异步（tester.runAsync）。
    Uint8List? png;
    await tester.runAsync(() async {
      final c = BrandIconCodec();
      png = await c.normalizePng('github');
    });
    expect(png, isNotNull);
    final data = png!;
    expect(data.length, greaterThan(100));
    // PNG 魔数。
    expect(data.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    // IHDR 宽高：128×128（大端 u32 位于固定偏移）。
    final width = (data[16] << 24) | (data[17] << 16) | (data[18] << 8) | data[19];
    final height = (data[20] << 24) | (data[21] << 16) | (data[22] << 8) | data[23];
    expect(width, BrandIconCodec.iconSize);
    expect(height, BrandIconCodec.iconSize);
  });

  testWidgets('真实渲染：PNG 品牌归一化为 128×128 PNG', (tester) async {
    // 有若干彩色 PNG 品牌资产（assets/brands/*.png）。
    final pngBrand = BrandCatalog.all.firstWhere((b) => b.assetExt == 'png');
    Uint8List? png;
    await tester.runAsync(() async {
      final c = BrandIconCodec();
      png = await c.normalizePng(pngBrand.slug);
    });
    expect(png, isNotNull);
    expect(png!.sublist(0, 8),
        [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  });
  testWidgets('真实渲染哈希反查闭环：归一化字节命中品牌 slug', (tester) async {
    await tester.runAsync(() async {
      final c = BrandIconCodec();
      final png = await c.normalizePng('github');
      final resolved = await c.resolveBrand(png!);
      expect(resolved, 'github');
    });
  });
}

/// 确定性假渲染器：slug → 固定字节。
class _FixedRasterizer implements BrandIconRasterizer {
  @override
  Future<Uint8List?> render(Brand brand) async {
    return Uint8List.fromList('fixed:${brand.slug}'.codeUnits);
  }
}
