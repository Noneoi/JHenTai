# macOS 搜索结果导航

在图库首页或普通搜索结果区按 Page Down 或 Page Up，会按当前可见高度向下或向上移动一屏，到边界即停。输入框、输入法、建议面板、右栏和列表中已支持翻屏的控件沿用各自的键盘操作。

在宽窗搜索栏的“更多”菜单，或窄窗搜索栏的结果操作菜单中，选择“上一页搜索结果”或“下一页搜索结果”。菜单以打开时可见的首册为基准，按当前发布顺序定位到相邻批次保留下来的首册。已加载的批次直接在本机定位。未加载的批次使用当前查询的原站游标请求一页。页尾空间不足时，滚到最靠近目标的位置。

相邻批次重复的画廊只显示一次。站点返回空批次或整批重复时，保留当前画面。如果还有游标，可以再次翻页。失败时可重试，切换查询后旧操作失效。等待时主动滚动会取消这次定位。日期跳转、继续浏览、滚轮和触控板仍按原入口使用。

## 控制器接口

- 两种搜索布局共用 `SearchPageLogicMixin.visiblePageAnchor`。它返回当前结果集的版本、可见画廊对象及其稳定逻辑位置。打开菜单时捕获一次，前插批次后该位置仍对应原册。空结果页仍有游标时，锚点中的画廊为 `null`。
- `canMoveSearchPage(anchor, forward: …)` 检查当前查询、所选行和相邻边界。`moveSearchPage(anchor, forward: …, isActive: …)` 执行一次移动。调用方用 `isActive` 核对发起操作的页签、路由和编辑状态。
- `GallerySearchResults.pageAt(index, offset: …)` 在展示顺序中返回已加载的批次范围。相邻导航和 `requestAt(index)` 共用这些范围。`GalleryViewportController.reveal(gallery, index: …, isCurrent: …)` 使用实际列表或瀑布流布局定位，传入索引时还会核对画廊对象。
- `fetchGalleryPageInPublishOrder` 继续使用具名游标参数并返回画廊页。需要记录原站游标时，`fetchOrderedGalleryPage` 同时返回画廊页和实际请求参数。
