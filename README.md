# Swayframe for macOS

用本地视频、二次元和 ESA/Hubble、ESO 的公开素材做动态桌面。双击打开应用后，可以在素材库按分类浏览、搜索和预览，再选择设为壁纸。窗口顶部和菜单栏的「恢复系统壁纸」会关闭桌面视频并取消正在应用的素材下载。需要 macOS 14 或更新版本。

## 素材

- 可一次选中多个 MP4、MOV 或 M4V 导入，素材库保存文件位置。「本地」也会列出应用已下载的视频。右键素材卡片或打开详情中的「管理素材」，可移除导入记录并保留原文件，也可确认将素材原文件移到废纸篓。
- 12 段在线素材来自 [ESA/Hubble](https://esahubble.org/public/copyright/) 和 [欧洲南方天文台（ESO）](https://www.eso.org/public/copyright/)，预览页保留原始署名。点击「下载」或「设为壁纸」可保存 3840×2160 MP4，并在「本地」找到已保存的视频。
- 「二次元」按需读取 [LiveWallpapers4Free](https://livewallpapers4free.com/about/) 的公开目录。支持网格、搜索、分页和本地收藏。应用从原站获取缩略图和视频，播放壁纸前核验视频分辨率为 3840×2160。二次元视频供个人设置桌面使用。
- 顶部的「分类」横向排列本地、天文素材和 24 个 [Wallpaper Engine 创意工坊](https://steamcommunity.com/workshop/browse/?appid=431960) 题材，点击「更多」可搜索和选择完整分类。各题材支持搜索、分页、预览与下载，MMD 也支持非 4K 原片，下载后显示文件的实际分辨率。
- 「热门番剧」展示当前宽度放得下的快捷选项，点击「更多」可搜索或翻页选择番剧。使用中文、英文或常用别名搜索时，先显示已有缓存，再在后台刷新。实际 4K 素材随来源更新。
- 在线题材按 [LiveWallpapers4Free](https://livewallpapers4free.com/)、[MoeWalls](https://moewalls.com/)、[MyLiveWallpapers](https://mylivewallpapers.com/) 的顺序续载。接近列表底部时预取下一页，每个来源读完后自动衔接下一个。三个来源使用同一套卡片、搜索缓存和素材详情。部分下载由来源站点提供，详情页可打开原始链接。

素材详情显示原片和主屏的像素尺寸。桌面默认完整显示，也可选填满屏幕或原始像素。原始像素模式以屏幕像素为单位居中显示，较小的视频可以 1:1 播放。

素材列表和详情共用缩略图缓存。点击「播放视频」或「全屏预览」时会优先读取缓存中的预览视频。「下载 → 下载任务」显示下载进度，可以暂停或继续。下载完成后，任务会自动移出列表。「下载 → 已下载」可以查找、定位或将下载的壁纸移到废纸篓。

可通过 Dock 右键或 ⌘Q 退出应用界面，已应用的动态壁纸会继续播放。点击「恢复系统壁纸」或卸载 Swayframe 可停止动态壁纸。正在桌面使用的文件需先切换壁纸或还原后再移除。

## 设置

在主窗口右上角或菜单栏打开「设置」。「通用 → 开机自启动」可让 Swayframe 在登录 macOS 后启动。「存储」可以修改壁纸下载目录（默认为 ~/Downloads/Swayframe），也可以清除预览视频和缩略图缓存。打开「设置 → 关于」即可检查 GitHub 上的最新正式 Release，发现新版时可下载 DMG。

### 屏幕保护程序

在「设置 → 通用」点击「安装并选择屏幕保护程序」。macOS 26 在「系统设置 → 墙纸 → 屏幕保护程序 → 自定义 → 其他」里选择 Swayframe，macOS 14 和 15 可在「屏幕保护程序」设置中选择。此后切换壁纸或调整桌面显示方式会同步到屏保。屏保静音循环播放，退出主应用后仍可运行。

应用在 `~/Library/Screen Savers` 安装当前用户的模块，并将当前视频的屏保副本保存在仅该用户可读写的 `/Users/Shared/Swayframe-ScreenSaver-<uid>`。切换壁纸会替换旧副本，恢复系统壁纸会清除副本；此时可在系统设置中选择其他屏保。

## 构建与发布

本机已有 Xcode 26 或更新版本时，执行下面的命令即可生成适用于当前 Mac 架构的 DMG，应用包含在 DMG 中。

```sh
bash scripts/build.sh
```

应用、屏保、壁纸助手和 DMG 使用同一张品牌证书签名。在「关于」中点击「下载并验签」，校验通过后在访达中打开 DMG 安装。

## 签名与发版

构建正式应用需要本项目的品牌证书和私钥。签名指纹、仓库与产物路径见 [release.conf](scripts/release.conf)。证书缺失时构建停止。请保留 Bundle ID 和签名身份，避免影响已有系统授权。自签名无法替代 Apple 公证。

请把 Sparkle 的 `generate_keys` 和 `sign_update` 放在 `~/Library/Developer/Sparkle/bin`，或设置 `SPARKLE_BIN`。脚本使用钥匙串中的更新密钥，为每个安装包生成同名 `.sig`。应用内下载会在使用安装包前验证 Ed25519 签名。发布前递增版本号和构建号。

```bash
./scripts/release.sh package   # 只在本地构建、打包并验签
./scripts/release.sh verify    # 复验本地产物
./scripts/release.sh publish   # 提交并推送后，重新打包并创建 GitHub Release
```
