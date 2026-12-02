# FoldZip

一款 macOS 本地 ZIP 与 7z 工具。主窗口提供文件拖放、归档清单和选择性提取，Finder 服务提供压缩、AES-256 加密压缩和就地解压。

## 安装

从 [GitHub Releases](https://github.com/Artio-Li/FoldZip/releases/latest) 下载 macOS 的 `.dmg`，双击打开，再双击里面的“安装 FoldZip.pkg”，按提示完成安装。也可以把映像里的 `FoldZip.app` 拖到旁边的“应用程序”文件夹。当前版本未经 Apple 公证，macOS 可能会提示无法验证开发者。

## 在 Finder 中使用

1. 从“应用程序”打开 FoldZip 一次，注册 Finder 右键服务。
2. 选中一个或多个文件或文件夹，右键进入“服务”，选择“FoldZip · 压缩为 ZIP”或“FoldZip · 压缩为 7z”。加密时选“FoldZip · 加密压缩”（ZIP）或“FoldZip · 加密压缩为 7z”。输入一次密码，点“加密压缩”即可。
3. 对 ZIP 或 7z 选择“FoldZip · 解压到此处”。结果保存在压缩包旁边的新文件夹。遇到同名项目，可以保留两份、另选位置或取消。

如果服务未出现在菜单中，打开“系统设置 → 键盘 → 键盘快捷键 → 服务 → 文件和文件夹”，查找并勾选“FoldZip”的相应服务。主窗口也可以独立完成这些操作。选好文件后，可以在主窗口切换 ZIP 和 7z。要预览已有压缩包，可以拖入窗口，或在 Finder 的“打开方式”中选择“FoldZip”。

## 文件与密码

ZIP 加密使用 WinZip AES-256。密码仅用于本次操作。文件名、目录结构和大小可以在输入密码前查看。归档库对非空文件的数据加密，空文件和目录没有加密负载。接收方需使用支持 AES ZIP 的解压工具。

7z 普通压缩、预览和解压使用 macOS 自带的 libarchive。加密 7z 使用 7-Zip 的 AES-256，允许预览文件名。本版可提取文件名可见的加密 7z；第三方创建的隐藏文件名 7z 暂不支持。密码通过子进程的标准输入传递。

支持普通文件、隐藏文件及文件夹。压缩文件夹时会跳过其中的符号链接和特殊文件，并在完成后显示跳过数量和首个路径。链接指向的文件不会被读取。例如，指向外部依赖库的 `node_modules` 会被跳过，普通的 `node_modules` 目录会完整打包。直接选择符号链接或特殊文件时，应用会提示选择实际文件。工具保留普通文件的修改时间及所有者执行位，不适合备份 ACL、扩展属性、资源叉或完整应用包。

输出在目标位置临时写入，完成后发布。取消或读写失败会清理本次暂存结果。多项压缩默认保存到第一个所选项目旁边。

## 构建与验证

需要 macOS 和含 Swift 及 macOS SDK 的 Xcode Command Line Tools。无需下载第三方包。

```sh
./build.sh
./Tests/run.sh
./package-dmg.sh
```

打包脚本使用已构建的应用，在 `build/` 生成 `FoldZip-<版本>-macOS.dmg`。

项目内附校验过 Homebrew 发布摘要的 Intel 版 7zz 24.09，适用于 macOS 14 及以上。Apple Silicon 的加密 7z 功能优先使用已安装的 /opt/homebrew/bin/7zz，也可通过 Rosetta 运行内附工具。macOS 13 需使用兼容该系统的 Homebrew 7zz 来处理加密 7z。随附许可和来源位于 `Resources/7zip/`。

构建产物为 Intel 与 Apple Silicon 通用的 `build/FoldZip.app`，最低部署版本为 macOS 13。应用使用本机 ad-hoc 签名。归档逻辑位于 `Sources/Archive.swift`，界面与 Finder 服务分别位于 `Sources/Window.swift` 和 `Sources/FoldZip.swift`。
