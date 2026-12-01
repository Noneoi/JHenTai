JHenTai 8.0.22（构建 349）适用于搭载 Apple 芯片的 Mac。点阅读页中部可打开阅读菜单。

### 画布、亮度与缩小显示

- 在「阅读设置 → 阅读外观」给页外画布换上黑、白或深灰底色。单页、双页和连续模式的页间空隙与加载占位都会跟随底色。
- 「正文图片亮度」可在 0–100% 之间调暗图片。菜单和系统屏幕亮度独立于这项设置。初始为黑底和 100%，更改后会记住。
- 大幅缩小清晰的静态扫描页时，阅读器会改用适合缩小的采样方式，减轻网点和细线的锯齿。它按解码后实际绘制的像素判断，源区长边至少 1024 像素、显示尺寸缩到一半或更小时生效。放大阅读时会随显示比例调整。

### 裁白边与复制多页

- 在「阅读外观」打开「自动裁去白边」，可让白边清晰的静态 JPEG、PNG 和 WebP 扫描页更充分地利用窗口。宽白色也可能是画面的一部分，可在同一处按当前可见的原页号选择「保留白边」，保留至离开本册。关闭总开关即可恢复所有页的原始边界。动图、长图和超出大小限制的页面按原样显示，保存和复制始终取原图。
- 在页码滑杆旁点「复制多页」，从本册已下载、已解包、本机文件或已缓存的在线页中勾选，最多 32 页。剪贴板按原页号排列，并给接收应用提供文件和 PNG 图像。缺页或超出容量时可以修改选择再试。请及时粘贴，文件副本是临时的，后续复制会按 24 小时、最近 4 批和 256 MiB 的限额清理。

### 听读与翻译

- 在页码滑杆旁点「朗读或翻译页内文字」，或在双页、连续模式右键或长按要读的那一页。选择原文的中文或日语，再点「识别文字」。可用 Mac 已有的对应声音朗读整页，也可勾选几行按原顺序听读。面板顶部可以停止，切页、隐藏窗口、换册或退出也会停止。适用于清晰的单帧横排文字，日文识别需要 macOS 13 或以上版本。竖排、多栏和手写的识别或顺序可能不准确。
- 识别日文后，可点「翻译：日语 → 简体中文」。此方向需要 macOS 26 或以上版本，以及系统已安装的对应离线翻译资源。原文和译文可对照查看，点译文旁的关闭按钮即可收起译文。缺少语音或翻译资源时仍可看原文。识别失败时可关闭面板继续看原图。文字和图像在本机处理。

### 按原图宽度自动放大

- 阅读工具栏和「阅读设置」中都可开启「自动超分辨率」，初始关闭。在设置中选择 540、720、1080、1440 或 2160 像素的原图宽度阈值，默认为 720。只有文件实际编码宽度**小于**阈值才会放大。例如阈值为 720 时，宽 719 像素的符合条件，宽 720 像素的保持原样。
- 阅读器先显示原图。打开功能后，可见的静态正文优先，其次是阅读器按原有预载设置已经加载的邻页。在线页使用现成的正文缓存，下载、解包和本地页使用已有文件。这个开关不会额外请求邻页或下载整册。每次处理一页，遇到已有离线整册超分任务会让位。动图、长宽比达到 4∶1 的页面、超过 24 MiB 或 700 万像素的原图等会跳过。
- 应用内置 nagadomi 的 **waifu2x UpConv7 Art 2×（仅放大）** 模型。Core ML 在本机运行，权重及 MIT 许可随应用提供，离线也能使用。结果缓存最多 128 页、256 MiB，有效期 7 天。处理失败时继续显示原图。关闭开关、切换原图或离开阅读器会取消过期任务。原文件继续用于复制、分享和保存。

### 安装

将 `JHenTai-8.0.22-macOS.dmg` 与 `SHA256SUMS.txt` 下载到同一目录，在该目录运行 `shasum -a 256 -c SHA256SUMS.txt`。看到镜像文件名后显示 `OK`，再打开镜像，将 `jhentai.app` 拖到「应用程序」。应用采用 ad hoc 签名，未经 Apple 公证。磁盘镜像未签名。

--------------------

JHenTai 8.0.22 (build 349) is for Apple Silicon Macs. Click the middle of a reader page to open the reading menu.

### Page appearance and copying

- In the reader settings, choose a black, white or dark gray canvas and set image brightness from 0–100%. Page gaps and loading placeholders follow the canvas color. Dimming applies to the page image. The defaults are black and 100% brightness.
- Static pages with a source region at least 1,024 pixels on its long side use improved sampling at half size or smaller to reduce jagged lines and moiré.
- Enable automatic white-margin trimming to preview static JPEG, PNG and WebP scans with clear borders. Use the visible page numbers in the reader settings to keep a page’s margins for this reading session. Turn trimming off to restore every page. Animated, very long and oversized images retain their framing. Saved and copied pages use the original files.
- Choose **Copy pages** next to the page slider to copy up to 32 downloaded, extracted, local or already cached pages in their original order. The clipboard offers file URLs and PNG images. Paste promptly. Subsequent copies clean up temporary files according to a 24-hour, four-batch and 256 MiB retention limit.

### Read aloud and translate

- Open **Read or translate page text** beside the slider, or right-click or long-press a specific page in a spread or continuous view. Choose Chinese or Japanese and recognize clear horizontal text. Read the whole page or selected lines in order with an available system voice. Stop from the panel header. Turning the page, hiding the window, changing books or leaving the reader also stops speech. Japanese recognition requires macOS 13 or later. Vertical writing, multiple columns and handwriting may be misread.
- Japanese text can be translated to Simplified Chinese on macOS 26 or later with the offline language pair installed. Read both versions, or dismiss the translation to keep the original. Missing voices and language packs leave the recognized text available. Close the panel to return to the page after a recognition failure. Images and text are processed on the Mac.

### Automatic 2× upscaling

- Enable **Automatic page upscaling** in the reader toolbar or settings. It starts off. Select a source-width threshold of 540, 720, 1080, 1440 or 2160 pixels. The default is 720. An image’s encoded width must be strictly below the threshold.
- The original appears immediately. Visible pages get priority, followed by nearby pages already loaded by the reader’s existing preload settings. Upscaling uses existing online cache files or local originals and makes no extra page requests. It processes one page at a time and yields to offline whole-book upscaling. Animated pages, pages with an aspect ratio of 4∶1 or wider/taller, and sources exceeding 24 MiB or 7 megapixels are among those skipped.
- The app ships nagadomi’s **waifu2x UpConv7 Art 2× scale-only** weights and MIT notice. Core ML runs the model locally, including offline. Enhanced copies are cached for up to seven days, with limits of 128 pages and 256 MiB. Disabling the option or leaving the reader cancels obsolete work. Upscaling failures leave the original visible. Copy, share and save use the source image.

### Installation

Download `JHenTai-8.0.22-macOS.dmg` and `SHA256SUMS.txt` to the same directory. Run `shasum -a 256 -c SHA256SUMS.txt` there and check that the disk image reports `OK`. Open the image and drag `jhentai.app` into Applications. The app is ad hoc signed and has not been notarized by Apple. The disk image is unsigned.
