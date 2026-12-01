# JHenTai 8.0.23（350）· Apple Silicon

在默认点击分区下，点页面中部可打开阅读菜单，再点齿轮进入「阅读设置」。

### 图片菜单与返回

- 在至少 600 逻辑像素宽的窗口选用「平板模式」，右键、触控板辅助点按或长按图片，菜单会出现在指针旁。双页中点哪一张就操作哪一张。在线页可重载、已下载页可重新下载，在线、下载及归档页可分享和保存。在线原图仍需登录且页面提供原图。外部本地图片的菜单只提供「朗读或翻译页内文字」。
- 打开「阅读设置 → 点击区域样式」，点「预览」的左上格，选择「返回」。之后点左上格即可退出并保留阅读进度。可重新选择翻页或套用原预设。已有分区和键盘返回绑定继续生效。

### 放大与平移

- **双击与滚轮**　在「阅读设置」开启「允许双击放大图片」，选择 1.5×、2× 或 2.5× 自适应倍率。再次双击恢复自适应。原开关及旧配置的 2.5× 倍率继续生效。鼠标默认按住 Control 再滚动滚轮才会缩放，可改用 Option、Shift、Command 或关闭滚轮缩放。触控板双指开合直接缩放，两指同向滑动继续按当前读法滚动或翻页。
- **横向单页**　开启「按住临时放大」后，在图上按住鼠标主键并移动，指针所指的部分会按原倍率的两倍显示，最高为自适应的 2.5 倍。松开回到原处。此项默认关闭，关闭时长按仍开菜单，右键始终可开菜单。
- **翻页时的倍率与位置**　在横向单页阅读菜单点顶部的锁，下一页继承本册手调的倍率。再点一次恢复自适应。在「放大后单页的起始角」可选屏幕四角，超出视口的方向会靠边。这两项支持从左或从右开始的单页及适配宽度模式。新打开的书默认不锁倍率，起始角默认沿用手势位置。
- **键盘平移**　在「阅读设置 → 键盘快捷键」给四个平移方向绑定按键或鼠标侧键，初始为空。与翻页键共用时，放大后沿图片移动，自适应时照常翻页。双页移动整幅跨页，连续布局移动放大的条带。

开发回归使用 Flutter 合成的鼠标、键盘和触控板事件。物理外设手感尚未实测。

### 安装与校验

在 Apple Silicon Mac 上，将 `JHenTai-8.0.23-macOS.dmg` 和 `SHA256SUMS.txt` 下载到同一目录。在该目录运行 `shasum -a 256 -c SHA256SUMS.txt`，确认镜像显示 `OK` 后打开，将 `jhentai.app` 拖到「应用程序」。应用采用 ad hoc 签名，未经 Apple 公证。磁盘镜像未签名。

---

## English

With the default tap zones, click the middle of a page to open the reader menu. The gear opens **Read Setting**.

### Page menus and Back

- Choose **Tablet** layout in a window at least 600 logical pixels wide. Right-click, secondary-click on a trackpad, or long-press a page to open its menu at the pointer. Each half of a spread has its own menu. Reload an online page, re-download a downloaded page, or share and save online, downloaded and archive images. Saving an online original requires signing in and an available original. External local files offer **Read or translate page text** only.
- In **Read Setting → Tap Zone Style**, select the top-left cell in the preview and choose **Back**. Click that cell to leave the book with your progress saved. Choose a page-turn action or a preset to switch back. Existing zones and keyboard Back bindings keep their meanings.

### Zoom and pan

- **Double-click and wheel.** Enable double-tap zoom in the reader settings and choose 1.5×, 2× or 2.5× the fitted size. Double-click again to return to fit. Existing settings keep their switch state and the original 2.5× level. With a mouse, hold Control and turn the wheel to zoom by default. You can choose Option, Shift or Command, or turn off wheel zoom. With a trackpad, pinch or spread two fingers directly to zoom. Slide both fingers in the same direction to scroll or turn pages as usual.
- **Hold to zoom.** On a horizontal single page, enable **Hold to zoom**, hold the primary mouse button on the image and move the pointer to inspect details at twice your previous scale, capped at 2.5× fit. Release to restore your view. The setting starts off, so a long press opens the page menu by default. Secondary click stays available.
- **Zoom across pages.** Click the lock at the top of the single-page reader menu to carry your zoom to the next page. Unlock to return to fit. In the reader settings, choose a **Starting corner for zoomed single pages** to align overflowing edges. Both features work in left-to-right and right-to-left single-page views, including Fit Width. Each book opens unlocked. The default corner follows the gesture.
- **Keyboard panning.** Under **Read Setting → Keyboard Shortcuts**, assign a key or side mouse button to each pan direction. All four start unbound. A shared page-turn key pans while zoomed and turns pages at fit. A spread pans as one image. Continuous views pan the zoomed strip.

Development tests use synthetic Flutter mouse, keyboard and trackpad events. Physical input devices have yet to be tested.

### Installation and verification

On an Apple Silicon Mac, download `JHenTai-8.0.23-macOS.dmg` and `SHA256SUMS.txt` into the same folder. Run `shasum -a 256 -c SHA256SUMS.txt` there. Once the image reports `OK`, open it and drag `jhentai.app` into Applications. The app is ad hoc signed and has not been notarized by Apple. The disk image is unsigned.
