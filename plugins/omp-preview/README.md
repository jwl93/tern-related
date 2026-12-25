# OMP Preview

Left-aligns omp chat content and stretches it across the pane width instead of
centering it in Tern's 880px / 920px column, and keeps browser previews docked
at the right of the pane they preview at about 40% of the split (the chat keeps
60%). Works with the default Reader and Spine chat skins; plugin block screens
are left alone.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/omp-preview
```

## Features

- omp 聊天内容（Reader / Spine 皮肤）贴左显示并铺满窗格宽度（不再居中留白）；插件块屏幕不受影响。
- 浏览器预览停靠在右侧分屏时，自动把分屏比例调整为 60/40（左聊天、右网页）。
- 结合 Tern 内置浏览器使用：在 Tern 窗格内运行
  `tern browser '{"op":"open","owner":'$TERN_PANE',"url":"http://localhost:3000","how":"beside"}'`
  打开的网页就会停靠在聊天区右边。

## Requirements

- Tern 自带的内置浏览器块可用。
- 左侧停靠栏（agent-panel）会把 `.tn-stage` 整体推到停靠栏右侧，因此本插件不再额外为停靠栏加 padding，聊天内容直接贴窗格左缘铺满。
- 无需额外 Python / 外部依赖。
