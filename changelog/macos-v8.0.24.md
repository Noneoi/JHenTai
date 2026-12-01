# JHenTai 8.0.24（351）· Apple Silicon

### 搜索与筛选

- **从类别搜索**　在详情中点类别徽标，即可从第一页搜索同类画廊。新搜索使用该类别，保留来源搜索的其他适用条件和站点。宽窗新开标签页，窄窗返回即可回到详情。
- **浏览本机词库**　在搜索筛选或快捷搜索编辑框点「从本机词库选标签」。可按命名空间分页、按原文或译名查找，再把多项加入同一查询。已安装的词库可离线使用，覆盖范围取决于该版词库。
- **补查站点标签**　在搜索框或筛选框的本地联想中点「补查站点标签」，可联网补入站方返回的原词，保留已有译名。主搜索框在本地翻译联想不可用时仍沿用站方联想。
- **调整联想顺序**　点联想列表的排序按钮可为一个命名空间设定优先级，点「更多本地匹配」可展开其余本地命中。两项都可离线使用，站方补查数量由站点决定。
- **编辑标签条件**　在筛选或快捷搜索编辑框选「包含」「排除」或「或」。可点已选标签修改条件，手输的运算符和引号随查询保留。
- **暂时放宽搜索**　在当前结果的更多菜单中暂停或恢复筛选，也可切换到已移除画廊。关键词和排序会保留，结果在原站点从起点查询。修改当前结果的筛选条件也沿用该站点。点「保存为快捷搜索」才会保存当时生效的条件。
- **排除 AI 生成**　在当前搜索的筛选框开启「排除 AI 生成」，只筛除站方带有 `other:ai generated` 标签的画廊。关闭开关即可撤销。已手输的同义精确排除由原文管理。暂停筛选会暂时移除结构化排除，手写词仍参与查询。
- **贡献缺失的译名**　右键或长按详情标签，或点联想行的「标签原文与翻译」信息按钮，即可复制原始键。确认本机词库缺译后可主动打开浏览器。原作、角色、团队、作者、角色扮演者会预填到 EhTag Editor，投稿由用户在浏览器登录 GitHub 后完成。其他类别打开官方参与指南。查看词条及复制可离线完成。

### 安装与校验

在 Apple Silicon Mac 上，把 `JHenTai-8.0.24-macOS.dmg` 与 `SHA256SUMS.txt` 下载到同一目录，运行 `shasum -a 256 -c SHA256SUMS.txt`。确认镜像显示 `OK` 后打开，将 `jhentai.app` 拖入「应用程序」。应用采用 ad hoc 签名，未经 Apple 公证。磁盘镜像未签名。

---

## English

### Search and filters

- **Search by category.** Click the category badge in gallery details to start a search for that category from the first page. Other applicable filters and the original site carry over. Wide windows open a new tab. In a narrow window, Back returns to the details.
- **Browse local tags.** Open **Choose local tags** in a search filter or quick search editor. Browse a namespace by page, look up original or translated names, and add several tags to one query. The installed dictionary works offline and covers the entries in that version.
- **Look up site tags.** Click **Look up site tags** in search or filter suggestions to fetch additional matches. Existing local translations stay visible. The main search field still uses site suggestions when local translation suggestions are unavailable.
- **Order and expand suggestions.** Use the order button to prioritize a namespace or **More local matches** to reveal additional local results. Both work offline. The site controls how many online suggestions it returns.
- **Edit tag conditions.** Choose Include, Exclude or OR in a filter or quick search editor. Click a selected tag to change its condition. Handwritten operators and quoted terms retain their meaning.
- **Pause filters.** The results menu lets you pause or restore filters and switch to expunged galleries. The search keeps the keywords and sort order and fetches fresh results from the original site. Editing the current filters also keeps that site. **Save as quick search** saves the effective conditions.
- **Exclude AI-generated galleries.** The switch in the current search filter excludes galleries carrying the site’s `other:ai generated` tag. Switch it off to undo the filter. An equivalent handwritten exclusion stays under your control in the original text. Pausing filters suspends structured exclusions and keeps handwritten terms.
- **Contribute a missing translation.** Right-click or long-press a tag in gallery details, or use **Original tag and translation** on a suggestion to copy the original key. When the installed dictionary lacks a translation, you can open the contribution link in your browser. Parody, character, group, artist and cosplayer entries open a prefilled EhTag Editor form. Sign in to GitHub there to submit. Other namespaces open the official contribution guide. Inspecting and copying a tag work offline.

### Installation and verification

On an Apple Silicon Mac, download `JHenTai-8.0.24-macOS.dmg` and `SHA256SUMS.txt` into the same directory. Run `shasum -a 256 -c SHA256SUMS.txt`. Once the image reports `OK`, open it and drag `jhentai.app` into Applications. The app is ad hoc signed and has not been notarized by Apple. The disk image is unsigned.
