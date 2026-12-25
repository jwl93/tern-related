# File Open

Opens files in a new tab by default instead of replacing the current tab or
opening a split or hover preview, while leaving explicit placements untouched.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/file-open
```

## Features

让 Tern 打开文件时默认在新标签页打开，不再覆盖当前标签页，也不再在旁边分出一个小窗格。

## 行为

- 从文件窗格单击/双击文件、命令面板打开、终端里的路径链接等默认打开方式，改为 `how = "tab"`：新文件块在新标签页打开，当前标签页保持不变。
- 文件窗格原本的单击悬浮预览（`glimpse`）也被路由成新标签页文件块，因此单击即在新标签页进入编辑，不再出现悬浮卡片。
- 显式指定位置的打开保持原语义：`tern open --tab`、`--split`、`--split down`、`--preview`、文件块内链接的原地替换（`replace`）不拦截。

## 文件

| 文件 | 说明 |
| --- | --- |
| `plugin.toml` | 插件清单（id `file-open`，window 入口） |
| `window.luau` | `tern.route.open` 路由：默认打开改为 `tab` |

## 验证

在 Tern 里用 `tern plugin reload file-open` 重载，然后在文件窗格双击文件，或命令面板 **Open file…** 打开文件：文件块应在新标签页打开，当前标签页保持不变，不再出现并排分屏或悬浮预览卡片。
