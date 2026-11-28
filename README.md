# Swayframe for macOS

用本地视频、二次元和 ESA/Hubble、ESO 的公开素材做动态桌面。双击打开应用后，可以在素材库按分类浏览、搜索和预览，再选择设为壁纸。窗口顶部和菜单栏的「恢复系统壁纸」会关闭桌面视频并取消正在应用的素材下载。需要 macOS 14 或更新版本。

## 素材

- 支持导入本地 MP4、MOV 和 M4V，素材库保存文件位置。
- 12 段在线素材来自 [ESA/Hubble](https://esahubble.org/public/copyright/) 和 [欧洲南方天文台（ESO）](https://www.eso.org/public/copyright/)，预览页保留原始署名。点击「下载 4K 并应用」时保存 3840×2160 MP4 供离线播放。
- 「二次元 4K」按需读取 [LiveWallpapers4Free](https://livewallpapers4free.com/about/) 的公开目录。支持网格、搜索、分页和本地收藏。应用从原站获取缩略图和视频，播放壁纸前核验视频分辨率为 3840×2160。二次元视频供个人设置桌面使用。
- 在「热门番剧」中可按番剧筛选，也可以输入番剧的中文、英文或常见别名，例如「灵笼」「Date A Live」「Fate」。

素材详情显示原片和主屏的像素尺寸。桌面默认完整显示，也可选填满屏幕或原始像素。原始像素模式以屏幕像素为单位居中显示，较小的视频可以 1:1 播放。

素材列表和详情共用缩略图缓存。选中素材先看静态缩略图，点击「播放视频」才加载视频预览。窗口顶部及菜单栏的「下载」可以查看本次运行的下载进度、取消任务和查看完成或失败状态。

## 检查更新

在主窗口右上角或菜单栏打开「关于」，再点击「检查更新」。应用直接读取 GitHub 上的最新正式 Release，无需登录 GitHub。发现新版时可以打开对应的发布页下载 DMG。

## 构建与发布

本机已有 Xcode 或 Command Line Tools 时，执行下面的命令即可生成适用于当前 Mac 架构的 DMG，应用包含在 DMG 中。

```sh
bash scripts/build.sh
```

应用默认使用本机临时签名，构建也支持通过 `WALLPAPER_SIGNING_IDENTITY` 指定 Developer ID。发布时先更新 `Info.plist` 的版本及构建号，并提交到 GitHub。用对应版本的 tag 创建 GitHub Release，同时上传 `build` 内同版本的 DMG。以 v1.4.0 为例。

```sh
gh release create v1.4.0 build/Swayframe-1.4.0-arm64.dmg \
  --repo Conlin-Git/Swayframe --target main \
  --title 'Swayframe 1.4.0' --notes '新增番剧筛选和别名搜索。'
```
