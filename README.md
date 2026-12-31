# OMP Switchboard

macOS 菜单栏应用 + omp 扩展：列出当前所有 Ghostty 终端（带 omp 会话标题与工作目录），按 **⌘⇧空格** 呼出 Spotlight 风格切换面板，点击即可聚焦到对应终端。

## 组成

| 路径 | 说明 |
|---|---|
| `extension/switchboard.ts` | omp 扩展：`session_start` / `session_switch` / `session_shutdown` 时把会话元数据（sessionId、pid、tty、cwd、sessionFile、title）写入 `~/.omp/switchboard/registry/<sessionId>.json` |
| `app/main.m` | Objective-C / AppKit 菜单栏 App：读 Ghostty 终端 + registry，Support 菜单与搜索面板，点击条目调用 Ghostty AppleScript `focus terminal id` |
| `app/Info.plist` | App bundle 配置（`LSUIElement` 无 Dock 图标，`NSAppleEventsUsageDescription` 声明自动化权限） |
| `build.sh` | 编译 `.app` 并 ad-hoc 签名 |
| `install.sh` | 安装扩展到 `~/.omp/agent/extensions/`、App 到 `~/Applications/` |

## 安装

```sh
./build.sh
./install.sh
open -g ~/Applications/OmpSwitchboard.app
```

首次点击菜单项或快捷键切换时，macOS 会弹一次「允许 OMP Switchboard 控制 Ghostty」，点允许。

## 使用

- **⌘⇧空格**：呼出 / 收起切换面板（Spotlight 风格，顶部搜索框 + 下方终端列表）
- 输入关键字实时筛选（匹配标题与路径，空格分隔多关键字）
- `↑`/`↓` 选择，`Enter` 或点击聚焦到该终端，`Esc` 关闭
- 菜单栏图标同样列出终端列表，并提供「打开切换面板」「刷新」「退出」

## 工作原理

```mermaid
flowchart LR
    E["omp 扩展<br/>session_start/switch/shutdown"] -->|写 JSON| R["~/.omp/switchboard/registry/"]
    R --> A["菜单栏 App"]
    G["Ghostty AppleScript<br/>windows/tabs/terminals"] -->|打开面板时查询一次| A
    A -->|点击条目：activate + focus terminal id| G
```

- 不轮询：只在打开面板/菜单时查询一次 Ghostty，并读 registry 与当前终端 join
- 标题来源优先级：omp 会话 jsonl 头部 `title` → 终端名（清理 spinner 与 nerd-font 私有区字形）
- 匹配优先级：registry pid → registry tty → 已结束条目的 tty（标题记忆）

## 依赖

- macOS 13+
- [Ghostty](https://ghostty.org)（AppleScript 接口提供 terminal 列表与 focus）
- [omp](https://github.com/can1357/oh-my-pi)（交互式会话自动加载 `~/.omp/agent/extensions/*.ts`）

## 限制

- 仅支持 macOS + Ghostty
- registry 只由交互式 omp 会话写（`-p` 无控制终端时跳过）
- 只做「已有终端聚焦」，不新建窗口、不 resume 已关闭会话

## License

MIT
