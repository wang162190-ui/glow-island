# 微光岛 · Glow Island

微光岛是一个 macOS 菜单栏应用。它在屏幕顶部展示 Codex 与 Antigravity 桌面版的任务状态、完成提醒和待查看结果。

- 并排客户端标签，各自记忆项目筛选。
- 同一会话的多轮未读可以合并和展开，重启后保留待查看状态。
- 本地提取最终回复节选，悬停时可查看。节选仅在内存中暂存。
- 支持跳转到对话。目标无法确认时保留未读，也可以手动标记已读。

Antigravity 的真实任务状态、摘要和精确跳转仍待额度恢复后验收。

## 下载与安装

[下载 Glow Island](https://github.com/wang162190-ui/glow-island/releases/latest)

适用于 **Apple 芯片 Mac，macOS 15 或更新版本**。

1. 下载并解压 `Glow-Island-macOS-arm64.zip`。
2. 将 `Glow Island.app` 拖入「应用程序」，然后打开。
3. 在微光岛的「设置 → 安装引导」中启用所需的客户端 Hook。使用对话跳转时，请按需要处理 macOS 的权限提示。

此版本采用临时签名，尚未通过 Apple 公证。首次打开时可能需要在「系统设置 → 隐私与安全性」中确认打开。参见 [Apple 的说明](https://support.apple.com/zh-cn/102445)。

## 构建

需要 macOS 14 或更新版本，以及 Swift 6.2 工具链。

```sh
swift test
zsh scripts/launch-dev-app.sh
```

开发版启动时默认不安装客户端 Hook。可在确认所需权限后，从应用设置启用对应的集成。打包磁盘映像需要 `create-dmg`，运行 `zsh scripts/package-app.sh`，产物位于 `output/package/`。

## 数据与许可

新构建通过仓库的 Releases 页面提供手动更新入口。回复节选不会上传到该仓库。客户端 Hook 与桌面跳转所需的权限由系统和客户端分别管理。

微光岛是经修改的衍生版本，采用 GPL-3.0。版权和来源见 [NOTICE](NOTICE)，许可证见 [LICENSE](LICENSE)。

预编译安装包包含的第三方组件与许可证见 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES)。
