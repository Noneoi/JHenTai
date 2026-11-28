# JHenTai 的 macOS 维护约定

`Noneoi/JHenTai` 维护 Apple Silicon（arm64）上的 JHenTai。共享 Flutter 代码涉及 Mac 行为时也在维护范围内。上游项目是 [`jiangtian616/JHenTai`](https://github.com/jiangtian616/JHenTai)。

## 分支和更新

- `upstream/master` 跟踪原作者的提交。fork 的 `master` 是它的镜像，只做快进更新。Mac 补丁提交到从 `macos` 切出的工作分支，PR 的目标是 `Noneoi/JHenTai:macos`。
- [定时同步](.github/workflows/sync-upstream.yml) 设在每日北京时间 08:23（00:23 UTC）。镜像更新和向 `macos` 提交同步 PR 独立运行。同一时间只保留一个从上游 `master` 到 `macos` 的同步 PR，后续上游提交会进入已打开的 PR。
- 合并前查看上游变更对 Mac 的影响，在最新的合并结果上通过 `macOS arm64` 检查。上游升级 Flutter 时，一并核对 macOS 检查固定的 SDK 版本。同步 PR 使用 **Create a merge commit**，保留上游提交的祖先关系，下一次检查就能准确识别新增提交。
- 遇到冲突，从 `macos` 建一个修复分支，在该分支合并 `upstream/master` 并解决冲突，再向 `macos` 提 PR。若镜像快进被拒绝，先比较两边提交。若是上游修改了工作流而令牌权限不足，可在 fork 的 `master` 上使用 **Sync fork → Update branch** 快进。镜像出现独有提交时，先查明来源并保存补丁。

在本地运行 `git fetch --no-tags upstream`，再用 `git log --oneline macos..upstream/master` 查看还有哪些上游提交等待合入。全新克隆可用 `git remote add -t master --no-tags upstream https://github.com/jiangtian616/JHenTai.git` 添加上游。

## 分工

| 角色 | 职责 |
| --- | --- |
| `gpt-6.2-astra`，Max，标准速度 | 负责技术决策、任务分配、PR 审查和合入判断。Flutter 界面、布局、交互和 macOS 前端实现也交给 Astra。 |
| `gpt-6.2-sol`，Max，Ultrafast | 负责非前端实现，包括 macOS 原生集成、依赖、构建、CI 和修复。提交时附复现或验证结果。 |
| `grok-4.7`，High | 由 Astra 按需安排独立复现、兼容性核查和回归验证。将结果和证据交回 Astra。 |

## 在 Apple Silicon 上复核 PR

使用 [macOS 检查](.github/workflows/macos-arm64.yml) 固定的 Flutter 版本，在仓库根目录运行以下命令。两个二进制文件分别是 macOS 启动程序和 Flutter 编译出的应用代码。

```sh
flutter test
flutter build macos --release --target lib/src/main.dart
app=build/macos/Build/Products/Release/jhentai.app
xcrun lipo -verify_arch arm64 "$app/Contents/MacOS/jhentai"
xcrun lipo -verify_arch arm64 "$app/Contents/Frameworks/App.framework/App"
```

macOS 27 SDK 支持的最低部署版本是 macOS 12.0。Runner 和 CocoaPods 已为该 SDK 设置相应下限，直接运行上面的 Flutter 命令即可。其他 SDK 继续使用项目和各依赖原有的部署设置。

### 合并前的性能复核

- 每个 PR 都要根据实际差异判断常用路径的运行成本是否会变，并将结论记入 PR 正文或审查记录。纯文档改动可直接说明无运行时影响，暂无热点证据时简记判断依据即可。
- 发现可疑热点时，在同一台 Apple Silicon Mac 上用相同输入和配置复现相关场景，对比基线与候选版本的耗时、内存占用等相关指标。若优化能保持行为正确且有实际净收益，就落实改动并复测。记录场景、指标与结果、采取的行动及剩余取舍。
- 合并前核对性能复核、独立 PR 审查和测试的结论是否适用于最终代码，补做受后续改动影响的检查。只有在性能复核确认最终代码无阻塞问题并记录必要的取舍、独立 PR 审查同意合入、相关回归测试通过后，才可合入 `Noneoi/JHenTai:macos`。

## 首次在 GitHub 启用

1. 将带有维护配置的 `macos` 发布到 fork 并设为默认分支。GitHub 从默认分支读取定时工作流。保留 `master` 的上游历史。
2. 在 fork 的 Actions 页面启用维护工作流。禁用继承的 **Build & Release** 和 **Validate Fastlane metadata**，避免手动快进镜像或打标签时启动上游的多平台任务。
3. 在 **Settings → Actions → General → Workflow permissions** 允许 GitHub Actions 创建 PR。仓库默认令牌权限可保持只读，各任务在工作流中申请所需权限。
4. 手动运行一次上游同步和 macOS 检查。机器人创建的 PR 若显示 **Approve workflows to run**，由有写权限的维护者批准运行。在 `macos` 分支规则中要求通过首次运行产生的 `macOS arm64` 检查后再合并。直接以上游分支为来源时，保持 **Require branches to be up to date before merging** 关闭，因为维护者只能在自己的 fork 内更新分支。

公共仓库连续 60 天没有活动时，GitHub 会暂停定时工作流，恢复维护时可在 Actions 页面重新启用。[GitHub 定时工作流说明](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule)
