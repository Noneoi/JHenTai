JHenTai 8.0.21（构建 348）适用于搭载 Apple 芯片的 Mac。

### 从首页打开和整理快速搜索

- 在宽窗图库首页点顶栏的书签按钮，右栏会列出已存的快速搜索。点一条预设，结果会在左栏搜索页签打开。窄窗的普通首页和简洁首页都可以从右上角的三点按钮打开快速搜索抽屉。
- 在快速搜索清单给预设选择分组，可以新建组、折叠组、改组名和拖动条目调整组内顺序。旧预设保留原有顺序，解散组会把成员移回「未分组」。同一次启动中，独立管理页和桌面右栏分别记住上次浏览的条目和折叠的分组。改变窗宽后首次打开另一处会从头显示，回到原处仍能接着浏览。条目已删除时会寻找相邻项，移入折叠组时会定位到组标题。
- 点搜索历史会把内容填回输入框。进入编辑后，删一条就会退出编辑，再点下一条即可填入。要删多条，点「选择搜索历史」勾选，再核对本次要删的记录。清空全部历史会单独确认。

### 在搜索结果中继续浏览

- 在普通搜索结果的「更多」菜单点「保存浏览位置」，从屏幕上可见的画廊中选一册。原站点、关键词、筛选、发布顺序和所选画廊一起保存在本机。同一查询再次保存会更新位置。下次可从快速搜索清单或结果菜单打开「已保存的浏览位置」，选一条继续，也可逐条移除。
- 继续时会按原站点、查询和当前屏蔽规则寻找那一册，找到后会滚到对应卡片并标出。找不到时会按发布日期查找可见的同日结果，或回到原查询起点。检查的页面没有可显示的画廊时会单独提示。离开该搜索或切换站点会停止正在进行的恢复。站点要求暂停时会停止查找，并在重开应用后继续遵守该站点的等待期限。
- 焦点在图库首页或普通搜索结果区时，按 Page Up 或 Page Down 可向上或向下翻一屏。输入框、输入法、搜索建议和右栏仍可使用自己的按键。
- 在结果菜单点「上一页搜索结果」或「下一页搜索结果」，应用会以打开菜单时可见的第一册为准，跳到相邻一批的首个可见结果。页尾不足一屏时会尽量靠近该册。已加载的批次可以直接定位，到了边界每次只向原站请求一批。如果整批都是重复项或没有结果，画面会停在原处，有后续页时可再翻一次。

### 稍后阅读、标签与收藏

- 在画廊详情菜单点「加入稍后阅读」，之后可从桌面侧栏或窄窗首页菜单打开清单。离线时能查看保存的标题、移除条目，联网后点标题可回到原站详情。
- 右键或长按详情中的标签，选「本地订阅」。打开「本地标签订阅」可离线整理清单，勾选后点「搜索所选标签」才发起普通搜索。每次最多组合 5 个精确标签。
- 在收藏页顶栏输入标题或标签并提交，可在当前收藏夹按站方顺序查询。作品类别筛选、标题自然排序和随机打开都只作用于已加载的匹配作品。页面显示已载页数、册数和当前匹配数，翻页后会纳入新载入的作品。
- 登录后，在热门、搜索或收藏卡片点「选择收藏夹」可处理单册。在搜索或收藏页点「选择画廊」，可从已加载的作品中勾选，再用「管理收藏」逐册加入、移动或取消收藏，每批最多 25 个不同地址。移动会带上原备注，批量取消前会列出所选作品，并提示确认后也将删除它们的站方备注。
- 从详情选夹时会读入原站的收藏夹和完整备注。只改备注可直接点「OK」。提交前如果发现收藏夹或备注已变，会提示重新查看。操作结果待核实时，可点「核实当前状态」读回站方记录。

### 安装

将 `JHenTai-8.0.21-macOS.dmg` 和 `SHA256SUMS.txt` 下载到同一目录，在该目录运行 `shasum -a 256 -c SHA256SUMS.txt`。看到镜像文件名后显示 `OK`，再打开镜像，将 `jhentai.app` 拖到「应用程序」。应用采用 ad hoc 签名，未经 Apple 公证。磁盘镜像未签名。

[搜索结果翻页说明](https://github.com/Noneoi/JHenTai/blob/9642116aa351816ede09e9faf79169fb59ee62c5/docs/macos-search-navigation.md) · [稍后阅读、标签与收藏 #13](https://github.com/Noneoi/JHenTai/pull/13)

--------------------

JHenTai 8.0.21 (build 348) for Apple Silicon Macs lets you open saved searches from Home, organize them into groups, and resume a search from a gallery you choose. The standalone manager and the desktop right pane each remember their own list position and folded groups for the current session. Resuming a search respects current block rules and keeps site-requested pauses across restarts. Page Up and Page Down scroll the active results pane. The results menu moves between adjacent batches. This version also adds local Read Later and tag lists, filters for loaded favorites, and batch favorite actions with note checks. The app is ad hoc signed and has not been notarized by Apple.
