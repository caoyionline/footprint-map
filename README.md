# 足迹地图 · Flutter 工程

本地优先的旅行足迹 App：地图选点、日期备注、照片本地存储、SQLite 元数据、三档比例尺地图图片导出，支持境内（GCJ-02）与境外（WGS84）坐标打卡。

- Dart 包名：`footprint_map`
- iOS Bundle ID（云端 `flutter create` 实际生成）：`com.rhea.footprintMap`
  - 若以后在腾讯控制台绑定 iOS 平台，授权包名应为此值；当前个人 Key 未绑定平台，不影响调用
- 技术栈：Flutter + 腾讯官方地图插件 `flutter_tencent_map` + sqflite + image_picker

## 目录

- `lib/main.dart`：地图首页、打卡表单、记录列表、导出入口
- `lib/config.dart`：从环境变量 `TMAP_KEY` 读取 Key（源码不含有效 Key）
- `lib/pages/search_page.dart`：地点搜索页（含手动输入坐标，境外可用）
- `lib/services/poi_search.dart`：腾讯 WebService 地点搜索
- `lib/models/visit.dart`：打卡数据模型
- `lib/data/db.dart`：SQLite 元数据表 `visits`
- `lib/data/photo_store.dart`：照片存入 App 文档目录 `photos/`
- `lib/services/map_export.dart`：地图 PNG 导出
- `lib/services/backup.dart`：完整 JSON 备份（含照片 base64）与恢复
- `ios/Podfile`、`ios/Runner/Info.plist`：iOS 最低版本与隐私权限文案
- `android/app/src/main/AndroidManifest.xml`：网络与相册权限

## 零成本云构建（推荐，无需 Mac / Flutter）

**手把手完整步骤见工程同级的 `footprint-guides/` 目录（不随本仓库上传）。** 简要流程：

1. GitHub Desktop 把整个 `footprint_app` 目录作为仓库上传
2. 仓库 Settings → Secrets → Actions 添加 `TMAP_KEY`（值为腾讯 Key）
3. Actions 页面运行 `build-unsigned-ipa`（工作流在仓库根 `.github/workflows/ci.yml`）
4. 云端会自动补全 iOS 原生壳、装 pods、构建未签名 IPA
5. 下载 IPA → Sideloadly 用免费 Apple ID 签名装到 iPhone

工作流位于**仓库根目录** `.github/workflows/ci.yml`，不是 `ci/` 子目录。

## 本地构建（需 Flutter / Xcode，可选）

1. 安装 Flutter SDK：`https://docs.flutter.dev/get-started/install`
2. 在工程根目录执行 `flutter create --platforms=ios,android .` 补全原生壳工程
3. 执行 `flutter pub get`，再 `cd ios && pod install`
4. Xcode 打开 `ios/Runner.xcworkspace`，核对 Bundle Identifier（默认 `com.rhea.footprintMap`）
5. 前往腾讯位置服务控制台创建 Key（详细图文步骤见工程同级 `footprint-guides/docs/腾讯位置服务Key申请指南.md`）：
   - 控制台：https://lbs.qq.com/dev/console/home
   - 勾选「地图 SDK」与「WebService API」
   - 若控制台出现 iOS 授权包名输入框，填实际 Bundle ID `com.rhea.footprintMap`
6. 通过环境变量注入 Key（不要写进源码）：
   - 本地：`flutter run --dart-define=TMAP_KEY=你的Key`
   - CI：在 GitHub Secrets 添加 `TMAP_KEY`，workflow 自动注入
7. `flutter build ios --release --no-codesign` 得到 `Runner.app` 后手工打包 IPA；或直接用 CI 云构建产物

## 数据边界

- 打卡元数据：App 文档目录 `footprint.db`（SQLite），含 `coordSystem` 字段区分 `gcj02`（境内）/ `wgs84`（境外）
- 照片原图：App 文档目录 `photos/`（不联网上传）
- 导出文件：App 文档目录 `exports/`（PNG 地图图片、完整 JSON 备份含照片 base64）
- 恢复备份：选择 JSON 后重建记录并把照片写回 `photos/`，兼容旧版仅含元数据的 JSON
- 地图瓦片与地点服务：腾讯位置服务，需联网

## 境外打卡

- 打卡页提供「境外地点」开关：开启后按 WGS84 记录，并可手动修改经纬度；关闭则按 GCJ-02（中国大陆）。
- 当前坐标落在境外范围时（粗判 `lat < 17 || lat > 54 || lng < 72 || lng > 136`）会自动开启境外模式，也可手动切换。
- 地点搜索页提供「手动输入坐标」入口：境外 POI 搜索默认不可用（腾讯海外 WebService API 需提交商务开通试用），可从当地地图 App 取经纬度后填入。
- 不使用 Google Maps / Apple Maps / OSM / Mapbox 等不合规图源补境外，避免上架与分发风险。详见工程同级 `footprint-guides/docs/腾讯位置服务Key申请指南.md` 第 3 节。

## 能力边界

本机无 Android SDK / Xcode，无法在此完成真实编译、签名与提审；以上步骤需在装有 Flutter 的机器或 CI 上执行。免费 Apple ID 侧载可用，但 App 有效期 7 天，需定期续签。云端构建配置见 `.github/workflows/ci.yml`，操作指南见工程同级 `footprint-guides/docs/从零到安装包-手把手.md`。
