# Swayframe for macOS

用本地视频、二次元和 ESA/Hubble、ESO 的公开素材做动态桌面。双击打开应用后，可以在素材库按分类浏览、搜索和预览，再选择设为壁纸。窗口顶部和菜单栏的「恢复系统壁纸」会关闭桌面视频并取消正在应用的素材下载。需要 macOS 14 或更新版本。

## 素材

- 可一次选中多个 MP4、MOV 或 M4V 导入，素材库保存文件位置。「本地」也会列出应用已下载的视频。
- 12 段在线素材来自 [ESA/Hubble](https://esahubble.org/public/copyright/) 和 [欧洲南方天文台（ESO）](https://www.eso.org/public/copyright/)，预览页保留原始署名。点击「下载 4K 并应用」时保存 3840×2160 MP4 供离线播放。
- 「二次元 4K」按需读取 [LiveWallpapers4Free](https://livewallpapers4free.com/about/) 的公开目录。支持网格、搜索、分页和本地收藏。应用从原站获取缩略图和视频，播放壁纸前核验视频分辨率为 3840×2160。二次元视频供个人设置桌面使用。
- 「热门番剧」默认显示 15 部，展开可查找 130 部番剧。使用中文、英文或常用别名搜索时，先显示已有缓存，再在后台刷新。实际 4K 素材随来源更新。
- 「素材来源」可在 [LiveWallpapers4Free](https://livewallpapers4free.com/)、[MoeWalls](https://moewalls.com/) 和 [MyLiveWallpapers](https://mylivewallpapers.com/) 间切换。三个来源使用同一套卡片、搜索缓存和素材详情。部分下载由来源站点提供，详情页可打开原始链接。

素材详情显示原片和主屏的像素尺寸。桌面默认完整显示，也可选填满屏幕或原始像素。原始像素模式以屏幕像素为单位居中显示，较小的视频可以 1:1 播放。

素材列表和详情共用缩略图缓存。选中素材先看静态缩略图，点击「播放视频」才加载视频预览。「下载 → 下载任务」显示进度和结果。「下载 → 已下载」可以查找、定位或将下载的壁纸移到废纸篓。

可通过 Dock 右键或 ⌘Q 退出应用界面，已应用的动态壁纸会继续播放。点击「恢复系统壁纸」或卸载 Swayframe 可停止动态壁纸。正在桌面使用的文件需先切换壁纸或还原后再移除。

## 设置

在主窗口右上角或菜单栏打开「设置」。可配置登录时启动，并在「存储」选择之后下载的壁纸保存目录，默认为 ~/Downloads/Swayframe。原有下载仍可从原目录使用。打开「设置 → 关于」即可检查 GitHub 上的最新正式 Release，发现新版时可下载 DMG。

## 构建与发布

本机已有 Xcode 或 Command Line Tools 时，执行下面的命令即可生成适用于当前 Mac 架构的 DMG，应用包含在 DMG 中。

```sh
bash scripts/build.sh
```

应用默认使用本机临时签名，构建也支持通过 `WALLPAPER_SIGNING_IDENTITY` 指定 Developer ID。发布时先更新 `Info.plist` 的版本及构建号，并提交到 GitHub。用对应版本的 tag 创建 GitHub Release，同时上传 `build` 内同版本的 DMG。以 v1.7.0 为例。

```sh
gh release create v1.7.0 build/Swayframe-1.7.0-arm64.dmg \
  --repo Conlin-Git/Swayframe --target main \
  --title 'Swayframe 1.7.0' --notes '统一原生图库，支持批量导入。'
```
