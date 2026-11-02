import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../core/brands.dart';

/// 条目头像：品牌已知时在圆角色块内渲染品牌 logo，否则回退名称首字母。
///
/// - 背景色：条目 `color`（hex），缺省回退 primaryContainer；
/// - logo 前景：单色 SVG 按背景亮度转黑/白（同示例图风格）；
///   彩色 PNG（官网图标）整体置白底圆片，避免与色块撞色。
class BrandAvatar extends StatelessWidget {
  const BrandAvatar({
    super.key,
    required this.brandSlug,
    required this.fallbackName,
    this.colorHex = '',
    this.size = 44,
    this.cornerRadius = 14,
  });

  /// 品牌标识（条目 `icon` 字段），空串或未知时回退首字母。
  final String brandSlug;

  /// 回退首字母来源（条目名称）。
  final String fallbackName;

  /// 背景色 hex（`#RRGGBB`），为空或非法时回退主题容器色。
  final String colorHex;

  final double size;
  final double cornerRadius;

  /// 单色 logo 前景滤镜：按目标色转置（保留原 alpha）。
  static ColorFilter _tintFilter(Color color) {
    return ColorFilter.matrix([
      0, 0, 0, 0, color.r,
      0, 0, 0, 0, color.g,
      0, 0, 0, 0, color.b,
      0, 0, 0, 1, 0,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandCatalog.bySlug(brandSlug);
    final background = _parseColor(context, colorHex) ??
        Theme.of(context).colorScheme.primaryContainer;
    // 品牌色块跨深浅模式共用，logo 前景按背景亮度自适应保证可读。
    final monoForeground = background.computeLuminance() > 0.5
        ? Colors.black87
        : Colors.white;

    Widget? logo;
    if (brand != null) {
      if (brand.assetExt == 'svg') {
        logo = SvgPicture.asset(
          brand.assetPath,
          width: _logoSize,
          height: _logoSize,
          colorFilter: _tintFilter(monoForeground),
        );
      } else {
        // 彩色官网图标：白底圆片承载，避免与色块撞色。
        logo = Container(
          width: _logoSize + 8,
          height: _logoSize + 8,
          padding: const EdgeInsets.all(4),
          decoration: const BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
          ),
          child: Image.asset(
            brand.assetPath,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
          ),
        );
      }
    }

    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(cornerRadius),
      ),
      child: logo ?? Text(
        fallbackName.isEmpty ? '?' : fallbackName[0].toUpperCase(),
        style: TextStyle(
          color: monoForeground,
          fontWeight: FontWeight.w600,
          fontSize: size * 0.39,
        ),
      ),
    );
  }

  double get _logoSize => size * 0.5;

  /// 解析 `#RRGGBB` / `#AARRGGBB`，非法返回 null（交由调用方兜底）。
  static Color? _parseColor(BuildContext context, String hex) {
    final value = hex.replaceFirst('#', '');
    if (value.length != 6 && value.length != 8) {
      return null;
    }
    final parsed = int.tryParse(
      value.length == 8 ? value.substring(2) : value,
      radix: 16,
    );
    if (parsed == null) {
      return null;
    }
    return Color(parsed).withAlpha(255);
  }
}
