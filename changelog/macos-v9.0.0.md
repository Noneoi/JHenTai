# JHenTai 9.0.0（352）· Apple Silicon

### 阅读与翻页

- **拖动进度条**　修复了滑块在原页和目标页之间来回闪动的问题。拖动时页码跟随滑块预览，松手后按实际停留的页面记录进度。连续拖动以最后一次选择为准，也可以随时手动接管滚动。
- **浏览缩略图**　用触控板或滚轮翻看缩略图时，先前的跳页动画不再把列表拉回。再次翻页后，缩略图会跟随正文。窄窗下仍可使用进度条和页码，自动翻页等操作收进工具菜单。
- **更快看到当前页**　在线阅读优先加载可见页，打开菜单后才按需加载缩略图。连续阅读按实际可见范围翻页，双页模式在横图引起重新排版后仍能定位到原图。实际加载速度取决于网络、缓存和图片大小。

### 稍后阅读、收藏与搜索

- **稍后阅读**　从画廊卡片直接加入本地清单，在侧栏打开「稍后阅读」或「本地标签订阅」。清单沿用收藏卡片，可从同一画廊的历史记录补回缺失的 WebP 封面。右键可复制完整标题和链接。移出清单不会取消在线收藏。
- **在线收藏**　可一次取消最多 25 册收藏。确认后会一并删除站点收藏备注，保留下载和本地文件。站点提供 10 个收藏夹，在浏览器用同一账号改名后，回到应用点「刷新名称」。画廊卡片可查看已知的全站收藏次数及采集时间。
- **组合搜索**　在详情页点「多选标签」，可在原站点同时搜索最多 5 个精确标签，完整查询限 200 个字符。同一标签的别名只计一次。调整窗口时，筛选框保留未提交的输入。清空下载搜索后，旧结果不再重新出现。标签联想、屏蔽筛选和下载库原文或译名搜索减少了重复查找。

### 窗口、热门与排行榜

- **并排浏览**　在双栏布局中按住 ⌘ 点击或用中键点击画廊，可新开详情标签。用 Ctrl+Tab 切换，⌘W 关闭。详情操作栏可调整顺序和显隐，窄窗底栏可固定第四个入口。通过 `jhentai://open` 打开支持的画廊链接时，可复用已运行的窗口和已有详情标签。详情中的重命名和剔除请愿在浏览器中打开，投票由你在站点确认。
- **热门与排行**　热门页可在本机隐藏类别。排行榜可选「沿用账号屏蔽」，只匹配当前账号已加载且启用的标签集中的隐藏标签。筛选只查榜单列出的标题和标签，保留原排名。自动补满当前屏幕时每次最多额外请求 3 页，点「查完整个榜单」可继续检查站点提供的其余榜页。
- **换网后重新检查**　已换网且站点可访问，但排行榜仍显示「本地记录还需等候」时，点页面底部的「仅换网后重新检查」。每次只检查当前榜单首页，成功后解除旧记录。失败后再次检查至少间隔 30 秒。应用不会自动重试。若显示「站点要求等候」，请等到期满。

### 本机书库、下载与升级

- **大书库与下载**　加快历史导入、归档默认排序和下载队列恢复。迁移下载目录前会核对副本，解压失败后重试优先使用已核验的 ZIP。归档分组改名会额外核对文件和记录，批量操作可能稍慢。恢复备份前会检查所选内容。删除本地画廊时只删除所选文件夹直属的图片，保留子文件夹、链接和其他文件。
- **账号与授权**　切换账号或站点后，旧请求不能代替当前账号确认归档解锁。无法核实原授权时会再次询问。在线图片页缓存按站点、登录身份和访问权限区分。升级后首次重开旧在线内容时，可能需要联网重新取得页面。离线阅读前请先下载所需画廊。

### 安装与校验

在 Apple Silicon Mac 上，把 `JHenTai-9.0.0-macOS.dmg` 与 `SHA256SUMS.txt` 下载到同一目录，在该目录运行 `shasum -a 256 -c SHA256SUMS.txt`。确认镜像显示 `OK` 后退出旧版，打开镜像，将 `jhentai.app` 拖入「应用程序」。应用采用 ad hoc 签名，未经 Apple 公证。磁盘镜像未签名。

---

## English

### Reading and page turns

- **Seek without flicker.** The slider no longer jumps between the old page and the target. The page number previews your selection as you drag. After you release the slider, progress follows the page you land on. The last of several quick drags wins, and you can take over by scrolling.
- **Browse thumbnails.** A previous page jump no longer pulls the strip back while you browse with a trackpad or mouse wheel. Turn a page to resume tracking. Narrow windows keep the slider and page number visible and move controls such as automatic page turning into the tools menu.
- **See the current page sooner.** Online reading prioritizes visible pages and loads thumbnails on demand when you open the menu. Continuous reading uses the visible area for page turns. Two-page mode keeps your place when a landscape image changes the layout. Loading speed depends on the network, cache and image size.

### Read Later, favorites and search

- **Read Later.** Save a gallery directly from its card. Open Read Later or Local tag subscriptions from the sidebar. Read Later uses the same cards as Favorites and can recover missing WebP covers from the same gallery in your history. Right-click to copy the full title or link. Removing an entry leaves online favorites intact.
- **Online favorites.** Remove up to 25 favorites at a time. Confirming also deletes their notes on the site. Downloads and local files stay in place. Rename any of the 10 folders in your browser with the same account, then click **Refresh names** in the app. Cards can show the last known site-wide favorite count and when it was recorded.
- **Combine tags.** Choose **Select multiple tags** in gallery details to search the original site for up to 5 exact tags. The full query can contain up to 200 characters. Aliases count as one tag. Filter drafts survive window resizing, and clearing a download search keeps earlier results from reappearing. Suggestions, block filters and searches by original or translated tags in Downloads do fewer repeat lookups.

### Windows, Popular and rankings

- **Keep several galleries open.** In split view, Command-click or middle-click a gallery to open a new detail tab. Use Control-Tab to switch and Command-W to close. Reorder or hide detail actions and pin a fourth destination in narrow windows. Supported gallery links opened through `jhentai://open` can reuse the running window and an existing detail tab. Rename and expunge petitions open in the browser so you can review and vote on the site.
- **Filter Popular and rankings.** Hide categories locally on Popular. In rankings, **Use hidden tags** applies hidden tags from loaded, enabled sets for the current account. Filters only see titles and tags listed on the board and preserve original ranks. Each automatic attempt to fill the screen fetches up to 3 new pages. Choose **Check entire ranking** to check the rest of the pages the site offers.
- **Recheck after changing networks.** If the site is reachable on your new network but the board still shows a saved wait time, click **Recheck only after changing networks** at the bottom. Each attempt checks just the first page of the current board. Success clears the old wait. After a failed check, wait at least 30 seconds before trying again. There are no automatic retries. If the site requested a pause, wait for it to expire.

### Local library, downloads and upgrades

- **Large libraries and downloads.** History imports, default archive sorting and download queue restoration are faster. The app checks copies before switching download folders and tries to reuse a verified ZIP after extraction fails. Extra file and record checks can make batch archive group renames a little slower. The app checks selected backup items before restoring them. Deleting a local gallery removes only images directly inside the selected folder and leaves subfolders, links and other files in place.
- **Accounts and authorization.** After an account or site change, an earlier request cannot confirm an archive unlock for the current account. The app asks again if it cannot verify the original authorization. Online image page caches are separated by site, login and access rights. The first time you reopen older online content after upgrading, you may need a connection to fetch the pages again. Download galleries in advance for offline reading.

### Installation and verification

On an Apple Silicon Mac, download `JHenTai-9.0.0-macOS.dmg` and `SHA256SUMS.txt` into the same directory. Run `shasum -a 256 -c SHA256SUMS.txt` there. Once the image reports `OK`, quit the previous version, open the image and drag `jhentai.app` into Applications. The app is ad hoc signed and has not been notarized by Apple. The disk image is unsigned.
