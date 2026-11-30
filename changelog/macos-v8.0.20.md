JHenTai 8.0.20（构建 347）适用于搭载 Apple 芯片的 Mac。

### 排行榜

- 在日榜、月榜、年榜或总榜提交关键词或标签筛选后，已加载页的匹配会立即显示，保留原榜名次。新榜页返回后，符合条件的条目会逐页加入结果。
- 结果不足一屏时，每轮最多自动补取 3 个未缓存的榜页。向下滚到结果末尾可再补一轮，也可以点「查完整个榜单」。点「停止查找」会保留已查结果，再点「查完整个榜单」可从没查过的页继续。
- 筛选框旁的齿轮「榜单翻页间隔」可分别调整翻页请求间隔和后备冷却。客户端默认每次正常翻页请求间隔 5 秒，网站限流却未给出有效等待时间时默认冷却 5 分钟。网站给出的有效期限优先，关闭再打开应用也会保留尚未结束的冷却。

### 下载与通知

- 在搜索结果和个人收藏里点「多选下载」，从已加载的条目中逐册勾选，再为整批选择分组和图片规格。「入队结果」会列出每册的结果，失败或未提交的册可单独重试。点「停止提交剩余项」后，已经入队的册会继续下载。
- 搜索、收藏和排行榜的卡片分别标出普通下载和归档，能看出各自是否已有任务、是否完成。普通下载的列表和组内网格会区分等待与活动，暂停和继续按钮更容易点中。
- 在「下载设置」里，可分别调整「同时活动的普通画廊数」和「同时下载图片数量」。「默认分组（下载）」可设为「上次使用的分组」，分组选项随窗口宽度自动折行。登录后选择原图时会看到图片配额和 GP 提示。
- 「普通下载通知」默认关闭。开启并允许 macOS 通知后，系统会显示整册完成与因明确错误而停止的数量。多选下载会等已入队的任务结算后汇总一次，点击通知可回到普通下载。
- 多窗口共用下载库时，重试缺页会先同步当前进度，另一个窗口刚下载好的页面可以直接读。图片换源后，迟到的旧响应不会覆盖新来源的图片。复用缓存或旧册图片时，遇到截断到无法解码的副本会重新下载该页。保留文件移除任务后，恢复时会从磁盘找回已有页面，并保留分组和优先级。

### 安装

将 `SHA256SUMS.txt` 与 `JHenTai-8.0.20-macOS.dmg` 放在同一目录，可在该目录运行 `shasum -a 256 -c SHA256SUMS.txt` 核对镜像。打开镜像后，将 `jhentai.app` 拖到「应用程序」。应用使用 ad hoc 签名，未经 Apple 公证。镜像本身未签名。

改动来自已合并的排行榜与下载功能。[排行榜 #10](https://github.com/Noneoi/JHenTai/pull/10) · [下载 #11](https://github.com/Noneoi/JHenTai/pull/11)

--------------------

JHenTai 8.0.20 (build 347) for Apple Silicon Macs adds incremental ranking filters with a stoppable full ranking search, multi-select downloads from search and favorites, separate limits for active galleries and concurrent images, and optional macOS download summaries. It also improves page retry and recovery across windows. The app is ad hoc signed and has not been notarized by Apple.
