/// 腾讯位置服务 Key。
/// 申请地址：https://lbs.qq.com/dev/console/home
///
/// 安全约定：Key 不写进源码。通过 --dart-define=TMAP_KEY=你的Key 注入。
/// - 本地调试：flutter run --dart-define=TMAP_KEY=你的Key
/// - CI 构建：在 GitHub Secrets 里配置 TMAP_KEY，workflow 自动注入
///
/// 本仓库不含任何有效 Key。未传入时保持占位符，地图会提示鉴权失败。
const String _keyPlaceholder =
    'Please apply for your own key at 腾讯位置服务开放平台 and replace this placeholder';

const String appMapKey = String.fromEnvironment(
  'TMAP_KEY',
  defaultValue: _keyPlaceholder,
);

/// 天地图 Key（用于导出底图 WMTS 瓦片拼接）。
/// 申请入口：天地图官网 → 开发资源 → 地图 API → 申请 Key（应用类型选「浏览器端」）
/// 安全约定：同样不写进源码，通过 --dart-define=TD_MAP_KEY=你的Key 注入，
/// CI 在 GitHub Secrets 里配置 TD_MAP_KEY。
const String _tdKeyPlaceholder =
    'Please apply for your own key at 天地图开放平台 and replace this placeholder';

const String tdMapKey = String.fromEnvironment(
  'TD_MAP_KEY',
  defaultValue: _tdKeyPlaceholder,
);
