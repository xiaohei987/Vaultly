/// 品牌目录（interfaces/0001：条目 `icon` 字段存品牌 slug）。
///
/// 纯静态数据，无上层依赖。品牌 logo 资产打包于 `assets/brands/`
/// （单色 SVG 渲染时按背景亮度转黑/白；彩色 PNG 置浅色底）。
/// 资产获取脚本：`tool/fetch_brands.sh`（国内批）、`tool/fetch_brands_round5.sh`（补拉）、
/// `tool/fetch_brands_overseas.sh` 与 `tool/fetch_brands_overseas_retry.sh`（海外批）。
library;

/// 单个品牌定义。
class Brand {
  const Brand({
    required this.slug,
    required this.name,
    required this.color,
    required this.group,
    this.assetExt = 'svg',
    this.aliases = const [],
  });

  /// 存储键与资产文件名（`assets/brands/<slug>.<assetExt>`）。
  final String slug;

  /// 展示名（中文优先）。
  final String name;

  /// 品牌色 `#RRGGBB`（选择器底色等场景）。
  final String color;

  /// 所属类型分组，与内置分类同名（用于选择器分组展示）。
  final String group;

  /// 资产扩展名：`svg`（单色，可转白）或 `png`（彩色，置浅色底）。
  final String assetExt;

  /// 自动识别别名（匹配时与 [name] 同权，均为小写）。
  final List<String> aliases;

  String get assetPath => 'assets/brands/$slug.$assetExt';
}

/// 品牌目录：分组顺序、检索与按名称/账号自动识别。
class BrandCatalog {
  BrandCatalog._();

  /// 类型分组（与内置分类的「类型」部分一致，含「其他」，不含「导入」）。
  static const List<String> groups = [
    'AI 助手',
    '社交媒体',
    '邮箱',
    '购物',
    '支付金融',
    '游戏',
    '影音娱乐',
    '云存储',
    '开发工具',
    '运营商',
    '生活服务',
    '其他',
  ];

  /// 全部品牌（按分组顺序排列）。
  static const List<Brand> all = [
    // ── AI 助手 ──
    Brand(slug: 'chatgpt', name: 'ChatGPT', color: '#412991', group: 'AI 助手', aliases: ['gpt', 'openai']),
    Brand(slug: 'claude', name: 'Claude', color: '#D97757', group: 'AI 助手', aliases: ['anthropic']),
    Brand(slug: 'googlegemini', name: 'Gemini', color: '#8E75B2', group: 'AI 助手', aliases: ['gemini', 'bard']),
    Brand(slug: 'deepseek', name: 'DeepSeek', color: '#5786FE', group: 'AI 助手'),
    Brand(slug: 'kimi', name: 'Kimi', color: '#000000', group: 'AI 助手', aliases: ['moonshot']),
    Brand(slug: 'qwen', name: '通义千问', color: '#6950EF', group: 'AI 助手', aliases: ['qwen', 'tongyi', '通义']),
    Brand(slug: 'githubcopilot', name: 'GitHub Copilot', color: '#000000', group: 'AI 助手', aliases: ['copilot']),
    Brand(slug: 'perplexity', name: 'Perplexity', color: '#1FB8CD', group: 'AI 助手'),
    Brand(slug: 'grok', name: 'Grok', color: '#000000', group: 'AI 助手', aliases: ['xai']),
    Brand(slug: 'mistralai', name: 'Mistral AI', color: '#FF7000', group: 'AI 助手', aliases: ['mistral']),
    Brand(slug: 'huggingface', name: 'Hugging Face', color: '#FFD21E', group: 'AI 助手', aliases: ['hf']),
    Brand(slug: 'cursor', name: 'Cursor', color: '#000000', group: 'AI 助手'),
    Brand(slug: 'midjourney', name: 'Midjourney', color: '#000000', group: 'AI 助手', aliases: ['mj']),
    Brand(slug: 'replit', name: 'Replit', color: '#F26207', group: 'AI 助手'),
    // ── 社交媒体 ──
    Brand(slug: 'wechat', name: '微信', color: '#07C160', group: '社交媒体', aliases: ['weixin']),
    Brand(slug: 'qq', name: 'QQ', color: '#1EBAFC', group: '社交媒体'),
    Brand(slug: 'sinaweibo', name: '微博', color: '#E6162D', group: '社交媒体', aliases: ['weibo', 'sina']),
    Brand(slug: 'tiktok', name: 'TikTok', color: '#000000', group: '社交媒体'),
    Brand(slug: 'xiaohongshu', name: '小红书', color: '#FF2442', group: '社交媒体', aliases: ['xhs', 'rednote']),
    Brand(slug: 'zhihu', name: '知乎', color: '#0084FF', group: '社交媒体'),
    Brand(slug: 'x', name: 'X', color: '#000000', group: '社交媒体', aliases: ['twitter']),
    Brand(slug: 'instagram', name: 'Instagram', color: '#FF0069', group: '社交媒体', aliases: ['ins']),
    Brand(slug: 'facebook', name: 'Facebook', color: '#0866FF', group: '社交媒体', aliases: ['fb']),
    Brand(slug: 'telegram', name: 'Telegram', color: '#26A5E4', group: '社交媒体', aliases: ['tg']),
    Brand(slug: 'discord', name: 'Discord', color: '#5865F2', group: '社交媒体'),
    Brand(slug: 'reddit', name: 'Reddit', color: '#FF4500', group: '社交媒体'),
    Brand(slug: 'linkedin', name: 'LinkedIn', color: '#0A66C2', group: '社交媒体', aliases: ['领英']),
    Brand(slug: 'whatsapp', name: 'WhatsApp', color: '#25D366', group: '社交媒体'),
    Brand(slug: 'threads', name: 'Threads', color: '#000000', group: '社交媒体'),
    Brand(slug: 'signal', name: 'Signal', color: '#3A76F0', group: '社交媒体'),
    Brand(slug: 'line', name: 'LINE', color: '#00C300', group: '社交媒体'),
    Brand(slug: 'snapchat', name: 'Snapchat', color: '#FFFC00', group: '社交媒体'),
    Brand(slug: 'pinterest', name: 'Pinterest', color: '#BD081C', group: '社交媒体'),
    Brand(slug: 'mastodon', name: 'Mastodon', color: '#6364FF', group: '社交媒体'),
    Brand(slug: 'bluesky', name: 'Bluesky', color: '#0285FF', group: '社交媒体', aliases: ['bsky']),
    // ── 邮箱 ──
    Brand(slug: 'gmail', name: 'Gmail', color: '#EA4335', group: '邮箱'),
    Brand(slug: 'outlook', name: 'Outlook', color: '#0F6CBD', group: '邮箱', aliases: ['hotmail'], assetExt: 'svg'),
    Brand(slug: 'mail163', name: '网易邮箱', color: '#DC1E32', group: '邮箱', aliases: ['163'], assetExt: 'png'),
    Brand(slug: 'qqmail', name: 'QQ邮箱', color: '#12B7F5', group: '邮箱', aliases: ['foxmail'], assetExt: 'png'),
    Brand(slug: 'protonmail', name: 'Proton', color: '#6D4AFF', group: '邮箱', aliases: ['proton']),
    Brand(slug: 'yahoo', name: 'Yahoo', color: '#6001D2', group: '邮箱'),
    // ── 购物 ──
    Brand(slug: 'taobao', name: '淘宝', color: '#E94F20', group: '购物'),
    Brand(slug: 'jingdong', name: '京东', color: '#E1251B', group: '购物', aliases: ['jd'], assetExt: 'png'),
    Brand(slug: 'amazon', name: 'Amazon', color: '#FF9900', group: '购物', aliases: ['亚马逊']),
    Brand(slug: 'ebay', name: 'eBay', color: '#E53238', group: '购物'),
    Brand(slug: 'aliexpress', name: '速卖通', color: '#FF4747', group: '购物'),
    Brand(slug: 'shopee', name: 'Shopee', color: '#EE4D2D', group: '购物'),
    Brand(slug: 'etsy', name: 'Etsy', color: '#F1641E', group: '购物'),
    // ── 支付金融 ──
    Brand(slug: 'alipay', name: '支付宝', color: '#1677FF', group: '支付金融'),
    Brand(slug: 'paypal', name: 'PayPal', color: '#002991', group: '支付金融'),
    Brand(slug: 'visa', name: 'Visa', color: '#1A1F71', group: '支付金融'),
    Brand(slug: 'mastercard', name: 'Mastercard', color: '#EB001B', group: '支付金融'),
    Brand(slug: 'wise', name: 'Wise', color: '#9FE870', group: '支付金融'),
    Brand(slug: 'revolut', name: 'Revolut', color: '#0075EB', group: '支付金融'),
    Brand(slug: 'binance', name: '币安', color: '#F0B90B', group: '支付金融', aliases: ['binance']),
    Brand(slug: 'coinbase', name: 'Coinbase', color: '#0052FF', group: '支付金融'),
    Brand(slug: 'stripe', name: 'Stripe', color: '#635BFF', group: '支付金融'),
    // ── 游戏 ──
    Brand(slug: 'steam', name: 'Steam', color: '#000000', group: '游戏'),
    Brand(slug: 'epicgames', name: 'Epic Games', color: '#313131', group: '游戏', aliases: ['epic']),
    Brand(slug: 'playstation', name: 'PlayStation', color: '#0070D1', group: '游戏', aliases: ['psn', 'ps4', 'ps5']),
    Brand(slug: 'nintendoswitch', name: 'Nintendo Switch', color: '#E60012', group: '游戏', aliases: ['nintendo', 'switch']),
    Brand(slug: 'xbox', name: 'Xbox', color: '#107C10', group: '游戏'),
    Brand(slug: 'mihoyo', name: '米哈游', color: '#4EA4DD', group: '游戏', aliases: ['hoyoverse']),
    Brand(slug: 'riotgames', name: '拳头游戏', color: '#EB0029', group: '游戏', aliases: ['riot']),
    Brand(slug: 'roblox', name: 'Roblox', color: '#000000', group: '游戏'),
    Brand(slug: 'battledotnet', name: '暴雪战网', color: '#0BC5FF', group: '游戏', aliases: ['blizzard', '暴雪', 'battle net']),
    Brand(slug: 'eaapp', name: 'EA App', color: '#000000', group: '游戏'),
    Brand(slug: 'ubisoft', name: '育碧', color: '#0070FF', group: '游戏'),
    // ── 影音娱乐 ──
    Brand(slug: 'bilibili', name: 'Bilibili', color: '#00A1D6', group: '影音娱乐', aliases: ['b站', 'bili']),
    Brand(slug: 'youtube', name: 'YouTube', color: '#FF0000', group: '影音娱乐', aliases: ['油管', 'yt']),
    Brand(slug: 'netflix', name: 'Netflix', color: '#E50914', group: '影音娱乐'),
    Brand(slug: 'spotify', name: 'Spotify', color: '#1ED760', group: '影音娱乐'),
    Brand(slug: 'neteasecloudmusic', name: '网易云音乐', color: '#D43C33', group: '影音娱乐', aliases: ['网易云']),
    Brand(slug: 'qqmusic', name: 'QQ音乐', color: '#FFC33D', group: '影音娱乐', assetExt: 'png'),
    Brand(slug: 'iqiyi', name: '爱奇艺', color: '#00BE06', group: '影音娱乐', assetExt: 'png'),
    Brand(slug: 'youku', name: '优酷', color: '#09AAFF', group: '影音娱乐', assetExt: 'png'),
    Brand(slug: 'tencentvideo', name: '腾讯视频', color: '#F0743C', group: '影音娱乐', assetExt: 'png'),
    Brand(slug: 'twitch', name: 'Twitch', color: '#9146FF', group: '影音娱乐'),
    Brand(slug: 'primevideo', name: 'Prime Video', color: '#00A8E1', group: '影音娱乐', aliases: ['prime']),
    Brand(slug: 'hulu', name: 'Hulu', color: '#1CE783', group: '影音娱乐'),
    Brand(slug: 'hbo', name: 'HBO Max', color: '#991EEB', group: '影音娱乐'),
    Brand(slug: 'applemusic', name: 'Apple Music', color: '#FA243C', group: '影音娱乐', aliases: ['itunes']),
    Brand(slug: 'appletv', name: 'Apple TV', color: '#000000', group: '影音娱乐'),
    Brand(slug: 'youtubemusic', name: 'YouTube Music', color: '#FF0000', group: '影音娱乐'),
    Brand(slug: 'soundcloud', name: 'SoundCloud', color: '#FF5500', group: '影音娱乐'),
    Brand(slug: 'vimeo', name: 'Vimeo', color: '#1AB7EA', group: '影音娱乐'),
    Brand(slug: 'crunchyroll', name: 'Crunchyroll', color: '#F47521', group: '影音娱乐'),
    // ── 云存储 ──
    Brand(slug: 'apple', name: 'Apple', color: '#000000', group: '云存储', aliases: ['苹果']),
    Brand(slug: 'icloud', name: 'iCloud', color: '#3693F3', group: '云存储'),
    Brand(slug: 'google', name: 'Google', color: '#4285F4', group: '云存储', aliases: ['谷歌']),
    Brand(slug: 'googledrive', name: 'Google Drive', color: '#4285F4', group: '云存储', aliases: ['gdrive']),
    Brand(slug: 'microsoft', name: 'Microsoft', color: '#0067B8', group: '云存储', aliases: ['微软']),
    Brand(slug: 'onedrive', name: 'OneDrive', color: '#0078D4', group: '云存储'),
    Brand(slug: 'dropbox', name: 'Dropbox', color: '#0061FF', group: '云存储'),
    Brand(slug: 'mega', name: 'MEGA', color: '#D9272E', group: '云存储'),
    Brand(slug: 'box', name: 'Box', color: '#0061D5', group: '云存储'),
    Brand(slug: 'googlephotos', name: 'Google 相册', color: '#4285F4', group: '云存储', aliases: ['gphotos']),
    // ── 开发工具 ──
    Brand(slug: 'github', name: 'GitHub', color: '#181717', group: '开发工具'),
    Brand(slug: 'gitlab', name: 'GitLab', color: '#FC6D26', group: '开发工具'),
    Brand(slug: 'stackoverflow', name: 'Stack Overflow', color: '#F58025', group: '开发工具'),
    Brand(slug: 'docker', name: 'Docker', color: '#2496ED', group: '开发工具', aliases: ['dockerhub']),
    Brand(slug: 'npm', name: 'npm', color: '#CB3837', group: '开发工具'),
    Brand(slug: 'pypi', name: 'PyPI', color: '#3775A9', group: '开发工具'),
    Brand(slug: 'jetbrains', name: 'JetBrains', color: '#000000', group: '开发工具'),
    Brand(slug: 'leetcode', name: 'LeetCode', color: '#FFA116', group: '开发工具', aliases: ['力扣']),
    Brand(slug: 'vercel', name: 'Vercel', color: '#000000', group: '开发工具'),
    Brand(slug: 'juejin', name: '掘金', color: '#1E80FF', group: '开发工具'),
    Brand(slug: 'csdn', name: 'CSDN', color: '#FC5531', group: '开发工具', assetExt: 'png'),
    Brand(slug: 'aws', name: 'AWS', color: '#FF9900', group: '开发工具', aliases: ['amazon aws']),
    Brand(slug: 'azure', name: 'Azure', color: '#0078D4', group: '开发工具'),
    Brand(slug: 'googlecloud', name: 'Google Cloud', color: '#4285F4', group: '开发工具', aliases: ['gcp']),
    Brand(slug: 'cloudflare', name: 'Cloudflare', color: '#F38020', group: '开发工具'),
    Brand(slug: 'bitbucket', name: 'Bitbucket', color: '#0052CC', group: '开发工具'),
    Brand(slug: 'firebase', name: 'Firebase', color: '#DD2C00', group: '开发工具'),
    Brand(slug: 'supabase', name: 'Supabase', color: '#3FCF8E', group: '开发工具'),
    Brand(slug: 'postman', name: 'Postman', color: '#FF6C37', group: '开发工具'),
    Brand(slug: 'figma', name: 'Figma', color: '#F24E1E', group: '开发工具'),
    Brand(slug: 'hackerrank', name: 'HackerRank', color: '#2EC866', group: '开发工具'),
    // ── 运营商 ──
    Brand(slug: 'chinamobile', name: '中国移动', color: '#0085D0', group: '运营商', aliases: ['移动'], assetExt: 'png'),
    Brand(slug: 'chinaunicom', name: '中国联通', color: '#E60012', group: '运营商', aliases: ['联通'], assetExt: 'png'),
    Brand(slug: 'chinatelecom', name: '中国电信', color: '#0066B3', group: '运营商', aliases: ['电信'], assetExt: 'png'),
    // 通用占位品牌：不绑定具体平台，统一表示海外 eSIM 流量卡（图标为通用 SIM 卡）。
    Brand(slug: 'overseas-esim', name: '国外eSIM卡', color: '#0A84FF', group: '运营商', aliases: ['esim', 'e-sim', '海外esim卡']),
    // ── 生活服务 ──
    Brand(slug: 'meituan', name: '美团', color: '#FFD100', group: '生活服务'),
    Brand(slug: 'eleme', name: '饿了么', color: '#0091FF', group: '生活服务', assetExt: 'png'),
    Brand(slug: 'ctrip', name: '携程', color: '#2B5A9E', group: '生活服务', aliases: ['ctrip'], assetExt: 'png'),
    Brand(slug: 'uber', name: 'Uber', color: '#000000', group: '生活服务'),
    Brand(slug: 'airbnb', name: 'Airbnb', color: '#FF5A5F', group: '生活服务', aliases: ['爱彼迎']),
    Brand(slug: 'bookingdotcom', name: 'Booking.com', color: '#003580', group: '生活服务', aliases: ['booking', '缤客']),
    Brand(slug: 'tripdotcom', name: 'Trip.com', color: '#28C1AA', group: '生活服务'),
    Brand(slug: 'starbucks', name: '星巴克', color: '#006241', group: '生活服务'),
    Brand(slug: 'ubereats', name: 'Uber Eats', color: '#06C167', group: '生活服务'),
    Brand(slug: 'duolingo', name: '多邻国', color: '#58CC02', group: '生活服务'),
    Brand(slug: 'coursera', name: 'Coursera', color: '#0056D2', group: '生活服务'),
    // ── 其他（办公 / 设计 / 工具类）──
    Brand(slug: 'adobe', name: 'Adobe', color: '#FF0000', group: '其他'),
    Brand(slug: 'canva', name: 'Canva', color: '#00C4CC', group: '其他'),
    Brand(slug: 'notion', name: 'Notion', color: '#000000', group: '其他'),
    Brand(slug: 'slack', name: 'Slack', color: '#4A154B', group: '其他'),
    Brand(slug: 'zoom', name: 'Zoom', color: '#0B5CFF', group: '其他'),
    Brand(slug: 'bitwarden', name: 'Bitwarden', color: '#175DDC', group: '其他'),
    Brand(slug: '1password', name: '1Password', color: '#0572EC', group: '其他'),
  ];

  static final Map<String, Brand> _bySlug = {
    for (final b in all) b.slug: b,
  };

  /// 按 slug 取品牌。
  static Brand? bySlug(String slug) => _bySlug[slug];

  /// 按展示名精确取品牌。
  static Brand? byName(String name) {
    for (final b in all) {
      if (b.name == name) {
        return b;
      }
    }
    return null;
  }

  /// 取某分组的全部品牌。
  static List<Brand> byGroup(String group) =>
      all.where((b) => b.group == group).toList();

  /// 从条目名称 / 账号文本自动识别品牌 slug，未命中返回 null。
  ///
  /// 匹配规则：名称、slug、别名均做小写包含匹配，命中键最长者优先
  /// （如「QQ音乐账号」同时命中 QQ 与 QQ音乐，取更长的 QQ音乐）；
  /// 单字符键不参与匹配，避免「X」等产生噪音。
  static String? suggestSlug(String text) {
    final t = text.trim().toLowerCase();
    if (t.isEmpty) {
      return null;
    }
    String? bestSlug;
    var bestLen = 0;
    for (final b in all) {
      final keys = [b.name, b.slug, ...b.aliases];
      for (final key in keys) {
        final k = key.trim().toLowerCase();
        if (k.length < 2 || k.length <= bestLen || !t.contains(k)) {
          continue;
        }
        bestSlug = b.slug;
        bestLen = k.length;
      }
    }
    return bestSlug;
  }
}
