# 微光岛 · Glow Island

微光岛是一个 macOS 菜单栏应用。它在屏幕顶部展示 Codex 与 Antigravity 桌面版的任务状态、完成提醒和待查看结果。

**[直接下载最新版 ZIP](https://github.com/wang162190-ui/glow-island/releases/latest/download/Glow-Island-macOS-arm64.zip)** · [更新说明](https://github.com/wang162190-ui/glow-island/releases/latest) · [SHA-256 校验文件](https://github.com/wang162190-ui/glow-island/releases/latest/download/SHA256SUMS.txt)

- 并排客户端标签，各自记忆项目筛选。
- 同一会话的多轮未读可以合并和展开，重启后保留待查看状态。
- 本地提取最终回复节选，悬停时可查看。节选仅在内存中暂存。
- 支持跳转到对话。目标无法确认时保留未读，也可以手动标记已读。
- Codex 可显示跨对话问题标题，过滤空白侧聊，并在有记录时显示主任务和子智能体各自的模型及思考强度。
- 客户端提供数据时，可按标签查看 5 小时剩余额度和重置时间。

## 下载与安装

适用于 **Apple 芯片 Mac，macOS 15 或更新版本**。

1. 下载并解压 `Glow-Island-macOS-arm64.zip`。升级前先退出旧版。
2. 将 `Glow Island.app` 拖入「应用程序」，然后打开。
3. 在微光岛的「设置 → 安装引导」中启用所需的客户端 Hook。使用对话跳转时，请按需要处理 macOS 的权限提示。

此版本采用临时签名，尚未通过 Apple 公证。首次打开时可能需要在「系统设置 → 隐私与安全性」中确认打开。请先确认下载来源，参见 [Apple 的说明](https://support.apple.com/zh-cn/102445)。

如需校验下载，请将 ZIP 和校验文件放在同一目录，在该目录的终端运行 `shasum -a 256 -c SHA256SUMS.txt`。校验失败时请勿安装。

反重力额度来自 Antigravity 桌面版的「设置 → 用量」或模型菜单的「查看用量」。该功能需要 macOS 辅助功能权限，升级后可能需要为新版重新授权。关闭用量界面后，上次读数最多保留 15 分钟。客户端没有提供对应数据时，微光岛会显示提示。对话直达能力取决于客户端版本。

## 构建

需要 macOS 14 或更新版本，以及 Swift 6.2 工具链。

```sh
swift test
zsh scripts/launch-dev-app.sh
```

开发版启动时默认不安装客户端 Hook。可在确认所需权限后，从应用设置启用对应的集成。打包磁盘映像需要 `create-dmg`，运行 `zsh scripts/package-app.sh`，产物位于 `output/package/`。

## 数据与许可

新构建通过仓库的 Releases 页面提供手动更新入口。微光岛从本地记录读取任务信息。重启后，旧未读的标题和回复节选可从仍可用的 Codex 记录恢复。只有能对应到该轮次的最终回复才会显示为摘要。无法匹配时保留未读并显示「仅标题」。客户端 Hook 与桌面跳转所需的权限由系统和客户端分别管理。

微光岛是经修改的衍生版本，采用 GPL-3.0。版权和来源见 [NOTICE](NOTICE)，许可证见 [LICENSE](LICENSE)。

预编译安装包包含的第三方组件与许可证见 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES)。
