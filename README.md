# 轻扫码

框选屏幕上的二维码，或把图片和 PDF 一起拖进窗口。应用用 Mac 自带的 Apple Vision 离线识别，按文件名和页码列出结果。

**v1.6.0**　[下载 Apple Silicon 应用](https://github.com/ljtdsjtw/lightscan/releases/download/v1.6.0/LightScan-1.6.0-arm64.zip) · [发布说明与校验值](https://github.com/ljtdsjtw/lightscan/releases/tag/v1.6.0) · [实测记录](https://github.com/ljtdsjtw/lightscan/releases/download/v1.6.0/Checks.txt)

这批货架照片和发货单里有 6 条结果。单号 A-0017 在照片和发货单第 1 页各出现一次，两处来源都保留。点「待查 2」就能找到空白页和打不开的照片。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/ledger-dark.png">
  <img src="docs/ledger.png" width="760" alt="扫描清单按文件和页码列出 6 条识别结果和 2 个待查项">
</picture>

## 开始扫码

解压后打开 `轻扫码.app`。预编译版适用于 Apple Silicon Mac 和 macOS 13 及以上系统，使用临时签名，尚未经过 Apple 公证。也可以下载源码，用系统命令行工具运行 `bash build.sh`，打开 `dist/轻扫码.app`。

- **框选屏幕**　按 **⌥⇧Q**，拖动鼠标框住二维码。按 Esc 取消。
- **批量选图**　按 **⌘O** 多选图片和 PDF，或从 Finder 拖进窗口。
- **识别剪贴板**　在主窗口按 **⌘V**。可以粘贴图片、PDF 或在 Finder 复制的一组文件。光标在查找框里时，⌘V 粘贴文字。

单张图片和屏幕截图会自动复制第一条结果。多文件或 PDF 扫描完成后，剪贴板保留原内容。点「复制内容」、切换结果，或在扫描清单里双击一条结果即可复制。网页链接需要点击「打开链接」。扫描文件时按 Esc 可以取消，之前的结果仍在。

## 核对和导出

点「扫描清单」查看每个文件。文件按系统提供的顺序编号，页码从 1 开始。每条结果占一行，同一张图片或同一页内按 UTF-8 字节去重。跨文件、跨页的重复码分别保留。

「待查」列出未发现二维码、打不开、需要密码、识别失败或部分分区未完成的文件和页。部分分区读到了多个码时，待查计数按页或图片计算，清单保留每条已识别的内容。后面的文件照常扫描。

「按内容」将 UTF-8 字节完全相同的结果放在一行，列出出现次数和对应页码。例如，一本 24 页的手册每页都有报名码，第 12 页还有地图码。汇总后只用看两行。双击其中一行会选中第一次出现的位置并复制内容。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/booklet-dark.png">
  <img src="docs/booklet.png" width="620" alt="活动手册中报名码出现 24 次，地图码在第 12 页出现 1 次">
</picture>

「导出清单」保存全部行，切换到「待查」后只保存待查行，切换到「按内容」后导出汇总。导出记录文件序号和文件名，省略目录路径。

- **CSV 表格**　UTF-8 带 BOM。文件名和内容会转义引号，空字符显示为 ␀。跳过开头的空白和控制字符后，若首字符为 `= + - @` 或对应全角符号，字段前会加一个制表符。用表格软件导入编号时，将该列设为文本以保留前导零。
- **JSON 原文**　明细中每行对应一个对象，字段为 `file`、`name`、`page`、`status`、`failedRegions`、`result`、`value`。保留原始文本和换行，缺失的页码、结果序号或内容用 `null` 表示。状态依次可为 `found`、`empty`、`unreadable`、`locked`、`failed`、`partial`。

汇总 CSV 包含来源、次数、待查次数和内容。汇总 JSON 的每条记录包含 `value`、`count`、`reviewCount` 和 `sources`，其中的每个来源都能按 `result` 对应回明细。没有读到内容的页面留在「全部」和「待查」中。

## 查找和复制

用下拉框、左右按钮或 **⌘[** 和 **⌘]** 切换结果。两条内容看起来相同但编码不同时，下拉菜单会列出字节数，或首个不同字节的位置和十六进制值。

多条结果时按 **⌘F** 查找内容，输入 `#84` 直达第 84 条。用上下键预览，回车确认并复制，Esc 回到之前的选择。底部的批量复制按钮只取当前匹配的内容，顺序保持不变。

<p><img src="docs/filter.png" width="394" alt="查找货架编号并复制匹配项"> <img src="docs/batch.png" width="394" alt="用 JSON 数组保留多行内容与组合字符"></p>

- **每条一行**　用换行分隔各条原文。遇到换行、制表符或空字符时，此项变灰。
- **JSON 数组**　只含识别文本，适合保留多行内容。需要文件名和页码时，从扫描清单导出。

## 系统权限和数据

首次框选屏幕时，按 macOS 提示在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中允许轻扫码，旧版系统称「屏幕录制」。建议先将应用移到打算长期使用的位置。选文件和读取剪贴板无需屏幕录制权限。快捷键被占用时可以用主窗口或菜单栏。

框选截图写入独立的临时目录，识别后删除。应用不上传图片、不保存扫描历史。手动导出的文件保存在你选择的位置，已复制的内容可被剪贴板历史工具记录。关闭窗口后可以从菜单栏再次打开，按 ⌘Q 退出。

## 识别与复测

默认先识别整图，未检出时尝试换底色或分区。透明图片会补查透明度图层。标签纸上有小码时，勾选「分区识别小码」可在整图已有结果时继续查找。分区适用于长边超过 768 像素且不超过 3,200 万像素的图像，最多 64 个区域，退出后恢复默认。PDF 按可见区域和页面方向逐页渲染，长边为 1,200 到 3,200 像素。

`Sources/Scanner.swift` 负责二维码识别，`Sources/FileBatch.swift` 读取文件、处理 PDF 和导出，`Sources/BatchPanel.swift` 实现拖放与清单，`Sources/main.swift` 管理窗口、快捷键和屏幕框选。

```sh
bash build.sh
bash test.sh --probe
python3 -IB UITests/check.py
python3 -IB UITests/export_roundtrip.py
```

测试在临时目录生成图片和 PDF，通过独立剪贴板和离屏 AppKit 窗口检查扫描、取消、查找、保存失败后重试及浅深色布局。CSV 和 JSON 由 Python 重新读取，逐字段核对 572 行明细，另测 26 条结果的分组和来源。测试不触发真实屏幕录制授权或全局快捷键。

在包含 v1.5.0 历史的 Git 克隆中，运行 `python3 -IB UITests/previous_batch.py` 可复现旧版粘贴 3 张图片只读取 1 张的问题。再运行 `python3 -IB UITests/check.py` 检查新版对同一组样本的处理。另有 `python3 -IB UITests/batch_roundtrip.py`，需要 Node.js 20 或更新版本，用 Python 和 Node.js 核对 524 批共 7,300 条文本的复制格式。
