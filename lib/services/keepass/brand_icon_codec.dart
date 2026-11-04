import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../core/brands.dart';
import 'kdbx_field_map.dart';

/// 品牌图标 → 归一化 PNG 的渲染器抽象（ADR 0011「品牌图标同步」）。
///
/// 渲染器负责把品牌资产（单色 SVG / 彩色 PNG）统一绘制为
/// [BrandIconCodec.iconSize]×[BrandIconCodec.iconSize] 的 PNG 字节；
/// 注入实现使编解码逻辑可脱离 Flutter 引擎单测。
abstract class BrandIconRasterizer {
  /// 渲染品牌为归一化 PNG；品牌无资产或渲染失败返回 null。
  Future<Uint8List?> render(Brand brand);
}

/// 品牌图标编解码（features/0007）：
/// - 导出：品牌 slug → 确定性图标 UUID + 归一化 PNG 字节（按品牌去重）；
/// - 导入：KDBX 自定义图标 PNG 字节 SHA-256 与全品牌哈希表比对，
///   命中恢复品牌引用，未命中回退默认图标且不存储字节。
class BrandIconCodec {
  BrandIconCodec({BrandIconRasterizer? rasterizer})
      : _rasterizer = rasterizer ?? UiBrandIconRasterizer();

  /// 归一化目标边长（ADR 0011：≤128×128）。
  static const int iconSize = 128;

  final BrandIconRasterizer _rasterizer;

  /// 品牌图标 UUID（确定性派生，见 [brandIconUuid]）。
  KdbxUuid uuidFor(String slug) => brandIconUuid(slug);

  /// 归一化 PNG 字节的 SHA-256（hex 小写）。
  String hashBytes(List<int> png) {
    return sha256.convert(png).toString();
  }

  /// 渲染品牌为归一化 PNG；未知品牌或渲染失败返回 null。
  Future<Uint8List?> normalizePng(String slug) async {
    final brand = BrandCatalog.bySlug(slug);
    if (brand == null) {
      return null;
    }
    return _rasterizer.render(brand);
  }

  /// 构建全品牌哈希反查表：归一化 PNG 的 SHA-256 → 品牌 slug。
  /// 渲染失败的品牌不进表（该品牌导不出也恢复不了，一致即可）。
  Future<Map<String, String>> buildHashIndex() async {
    final index = <String, String>{};
    for (final brand in BrandCatalog.all) {
      try {
        final png = await _rasterizer.render(brand);
        if (png != null) {
          index[hashBytes(png)] = brand.slug;
        }
      } on Object catch (_) {
        // 单个品牌资产缺失 / 损坏不影响其余品牌的反查能力。
      }
    }
    return index;
  }

  /// 由 KDBX 自定义图标字节反查品牌 slug；未命中返回 null（外来图标回退）。
  Future<String?> resolveBrand(List<int> pngBytes) async {
    final index = await buildHashIndex();
    return index[hashBytes(pngBytes)];
  }
}

/// 默认渲染器：flutter_svg 离屏渲染 SVG / dart:ui 解码缩放 PNG。
///
/// 视觉规则与 BrandAvatar（widgets/brand_avatar.dart）对齐：
/// - 单色 SVG：品牌色底块 + 按底色亮度转黑/白的 glyph；
/// - 彩色 PNG：浅色底 + contain 缩放。
class UiBrandIconRasterizer implements BrandIconRasterizer {
  const UiBrandIconRasterizer();

  @override
  Future<Uint8List?> render(Brand brand) async {
    final bytes = await rootBundle.load(brand.assetPath);
    if (brand.assetExt == 'svg') {
      return _renderSvg(bytes.buffer.asUint8List());
    }
    return _renderPng(bytes.buffer.asUint8List());
  }

  /// SVG 离屏渲染：等比 contain 缩放居中绘制在浅色底上。
  Future<Uint8List?> _renderSvg(Uint8List svgBytes) async {
    final info = await vg.loadPicture(
      SvgBytesLoader(svgBytes),
      null,
    );
    try {
      final source = info.size;
      if (source.isEmpty) {
        return null;
      }
      final longest =
          source.width > source.height ? source.width : source.height;
      final scale = BrandIconCodec.iconSize / longest;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawPaint(ui.Paint()..color = _lightBackground);
      canvas.translate(
        (BrandIconCodec.iconSize - source.width * scale) / 2,
        (BrandIconCodec.iconSize - source.height * scale) / 2,
      );
      canvas.scale(scale);
      canvas.drawPicture(info.picture);
      final painted = recorder.endRecording();
      final image = await painted.toImage(
        BrandIconCodec.iconSize,
        BrandIconCodec.iconSize,
      );
      return await _imagePngBytes(image);
    } finally {
      info.picture.dispose();
    }
  }

  /// PNG 解码：浅色底 + contain 缩放（彩色官网图标与色块不撞色）。
  Future<Uint8List?> _renderPng(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final codec = await descriptor.instantiateCodec(
      targetWidth: BrandIconCodec.iconSize,
      targetHeight: BrandIconCodec.iconSize,
    );
    final frame = await codec.getNextFrame();
    try {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawPaint(ui.Paint()..color = _lightBackground);
      final image = frame.image;
      final longest = image.width > image.height ? image.width : image.height;
      final scale = BrandIconCodec.iconSize / longest;
      canvas.translate(
        (BrandIconCodec.iconSize - image.width * scale) / 2,
        (BrandIconCodec.iconSize - image.height * scale) / 2,
      );
      canvas.scale(scale);
      canvas.drawImage(image, ui.Offset.zero, ui.Paint());
      final painted = recorder.endRecording();
      final scaled = await painted.toImage(
        BrandIconCodec.iconSize,
        BrandIconCodec.iconSize,
      );
      return await _imagePngBytes(scaled);
    } finally {
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
    }
  }

  static const ui.Color _lightBackground = ui.Color(0xFFF7F7F9);

  Future<Uint8List?> _imagePngBytes(ui.Image image) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (data == null) {
      return null;
    }
    return data.buffer.asUint8List();
  }
}
