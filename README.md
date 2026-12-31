# OMP Switchboard

macOS 菜单栏应用 + omp 扩展：列出**所有终端窗口**（Ghostty / iTerm2 / Terminal.app 以及任何注册了 omp 会话的终端），按 **⌘⇧空格** 呼出 Spotlight 风格切换面板，点击即可聚焦到对应终端窗口。

[English](README.en.md)

## 组成

| 路径 | 说明 |
|---|---|
| `extension/switchboard.ts` | omp 扩展：`session_start` / `session_switch` / `session_shutdown` 时把会话元数据（sessionId、pid、tty、cwd、sessionFile、title）写入 `~/.omp/switchboard/registry/<sessionId>.json` |
| `app/main.m` | Objective-C / AppKit 菜单栏 App：多终端枚举 + 搜索面板 + 聚焦 |
| `app/Info.plist` | App bundle 配置（`LSUIElement` 无 Dock 图标，`NSAppleEventsUsageDescription` 声明自动化权限） |
| `build.sh` | 编译 `.app` 并 ad-hoc 签名 |
| `install.sh` | 安装扩展到 `~/.omp/agent/extensions/`、App 到 `~/Applications/` |

## 安装

```sh
./build.sh
./install.sh
open -g ~/Applications/OmpSwitchboard.app
```

首次点击菜单项或快捷键切换时，macOS 会弹一次「允许 OMP Switchboard 控制 Ghostty / iTerm / Terminal」，点允许即可。

## 使用

- **⌘⇧空格**：呼出 / 收起切换面板（Spotlight 风格，顶部搜索框 + 下方终端列表）
- 输入关键字实时筛选（匹配标题、路径、终端名，空格分隔多关键字）
- `↑`/`↓` 选择，`Enter` 或点击聚焦到该终端，`Esc` 关闭
- 菜单栏图标同样列出终端列表，并提供「打开切换面板」「刷新」「退出」

## 支持的终端

| 终端 | 枚举方式 | 聚焦方式 | 备注 |
|---|---|---|---|
| **Ghostty** | AppleScript `windows/tabs/terminals` | `activate` + `focus terminal id` | 首选支持，能拿到精确 terminal id |
| **iTerm2** | AppleScript `windows/tabs/sessions` | `activate` + `select session` | 按 session id 精确聚焦 |
| **Terminal.app** | AppleScript `windows/tabs`（tab 的 `tty`） | `activate` + `selected tab` + `frontmost` | 按 tty 匹配 tab |
| **其他终端**（Warp / Alacritty / Kitty / WezTerm …） | 通过 omp registry 的 tty 反查进程树定位宿主 App | 激活 App + Accessibility 按窗口标题匹配置前 | 需要 omp 扩展写 registry；首次使用需在「隐私与安全性 → 辅助功能」授权 |

## 工作原理

```mermaid
flowchart LR
    E["omp 扩展<br/>session_start/switch/shutdown"] -->|写 JSON| R["~/.omp/switchboard/registry/"]
    R --> A["菜单栏 App"]
    G["Ghostty / iTerm2 / Terminal AppleScript"] -->|打开面板时查询一次| A
    P["进程树 tty → 宿主 App<br/>ps / NSRunningApplication"] -->|兜底| A
    A -->|点击条目| F["对着终端执行聚焦的 AppleScript<br/>无字典则 AX 置前窗口"]
```

- 不轮询：只在打开面板/菜单时查询一次终端列表，并读 registry join
- 标题来源优先级：omp 会话 jsonl 头部 `title` → 终端标题 → cwd 末段
- 匹配优先级：registry pid → registry tty → 已结束条目的 tty（标题记忆）
- 已知终端 App 直接走原生聚焦接口；未知 App 走 Accessibility 兜底

## 依赖

- macOS 13+
- [Ghostty](https://ghostty.org) / iTerm2 / Terminal.app（任意一个或多个，或任何终端配合 omp）
- [omp](https://github.com/can1357/oh-my-pi)（交互式会话自动加载 `~/.omp/agent/extensions/*.ts`）

## 限制

- 仅支持 macOS
- 通用（非 Ghostty/iTerm2/Terminal）终端聚焦依赖 Accessibility 授权
- registry 只由交互式 omp 会话写（`-p` 无控制终端时跳过）
- 只做「已有终端聚焦」，不新建窗口、不 resume 已关闭会话

## License

MIT
