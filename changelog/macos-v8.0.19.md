这是 JHenTai fork 面向 Apple Silicon Mac 的首个发行版，版本为 8.0.19（构建 346）。

### 搜索与下载

- 编辑搜索词、选择标签补全或历史记录时，当前结果和滚动位置会保留。提交后可按最新或最早发布浏览，也可按日期跳转。快捷搜索可同时保存关键词、筛选条件和排序。
- 普通搜索的列表和瀑布流都能从卡片直接把画廊加入下载。下载库显示已完成册的续读页码和总页数，可按下载状态及「无阅读记录」「在读」「上次到末页」筛选。
- 批量暂停、继续下载、重新下载、改分组和删除仅处理当前分组中符合条件的已选任务。删除前会提示本地图片也会删除，并重新核对选中的任务。

### 阅读与导航

- 可以给同一册的多个页面分别加书签。在线、已下载和已解压归档共用这些书签。连续滚动和双页阅读按实际可见并显示出的原页保存续读位置。
- 详情封面可设置为开始或继续阅读，仍可用旁边的放大按钮预览。单页链接可直达对应原页。从详情加载前一组缩略图时，当前可见的缩略图和位置会保留。
- 当前可见的在线原页在收到响应头后，如果连续 25 秒没有收到新字节，会向同一地址自动重试一次。可以在快捷键设置中绑定键盘键或鼠标侧键，手动重载当前在线页。

### 离线整理与修复

- 已完成的下载可先检查缺页、空文件和中断的修补，再确认补齐并复查。阅读正在下载的册时，可以优先重试当前缺页，保留已下载的邻页。
- 已解压归档优先使用阅读顺序中的第一张本地图作封面。阅读器支持通过系统保存面板将单张图片另存到指定位置，并记住上次另存的目录。
- 修复了 macOS 27 标题栏透明异常、Dock 图标留白、单图保存目录无法更改，以及本地图库遇到不可读子目录时启动卡住等问题。实测中，启用词频的搜索建议、大型本地图库刷新和离线归档封面查找更快。下载同一组页面时也减少了重复的分组请求。

### 排行榜

- 「包含」和「排除」会在本地按已加载条目的标题和随榜标签筛选，保留原榜的顺序和名次。例如，添加包含条件 `language:chinese` 可保留随榜标签注明中文的条目。仍可手动翻页加载更多条目。

打开 `JHenTai-8.0.19-macOS.dmg`，将 `jhentai.app` 拖到「应用程序」。镜像可用 `SHA256SUMS.txt` 核对。应用使用本地 ad hoc 签名，未使用 Developer ID 签名，也未经过 Apple 公证。

改动来自 JHenTai macOS fork 的已合并 PR。[#1](https://github.com/Noneoi/JHenTai/pull/1) · [#2](https://github.com/Noneoi/JHenTai/pull/2) · [#3](https://github.com/Noneoi/JHenTai/pull/3) · [#4](https://github.com/Noneoi/JHenTai/pull/4) · [#5](https://github.com/Noneoi/JHenTai/pull/5) · [#6](https://github.com/Noneoi/JHenTai/pull/6) · [#7](https://github.com/Noneoi/JHenTai/pull/7) · [#8](https://github.com/Noneoi/JHenTai/pull/8)

--------------------

First release of this JHenTai fork for Apple Silicon Macs. It adds improved search and direct downloads, reading progress and page bookmarks, page repair and retry, native image saving, and local filtering of loaded ranking entries. The app is ad hoc signed and has not been notarized by Apple.
