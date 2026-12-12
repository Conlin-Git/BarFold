# BarFold

个人用 macOS 菜单栏管理器。Apple 芯片，macOS 26。系统升级到其他主版本时，仅保留设置和更新入口。

## 第一次使用

1. 将 BarFold.app 放到固定的“应用程序”目录后打开。首次会显示设置。若入口不可见，请在系统设置的“菜单栏”中确认允许显示 BarFold。
2. 进入“菜单栏布局”。按住 ⌘ 将图标拖到两个标记之间，点“收起图标”。三个区从左到右为始终隐藏、收纳、常驻。重新打开应用或右键入口选择“展开全部”可恢复。
3. 普通模式直接在菜单栏中展开。聚合模式需要辅助功能权限，鼠标悬停或单击入口显示浮条。在布局列表拖动一行可调整浮条展示顺序。更换系统分组会尝试 ⌘ 拖动，不可操作时请手动调整。
4. 屏幕录制权限可选。只采集可唯一关联的图标窗口快照，不保存、不录音。无法取图时显示应用图标。无法确认第三方菜单是否关闭时，点入口手动收起。
5. 菜单栏图标过多、无法唯一匹配、系统项不可移动或不提供辅助功能动作时，使用手动展开。状态异常时点“暂停管理”。重新打开设置可重置顺序。

## 私有分发

源码仅保存在私有仓库。构建、签名和分发分开执行，脚本不会上传安装文件。首次安装只发送 `BarFold-版本.zip`。自签名用于保持本机版本间的身份，不等同于 Apple 公证，其他 Mac 可能阻止打开。文件可被转发，没有账号、设备绑定或远程撤销。

更新时只发送 `BarFold-Updates-版本.zip`，解压外层后保留内部版本 ZIP 原样。在“软件更新”里选中包含 appcast.xml 的文件夹，点击“检查更新”。若将这些文件放入固定的更新目录，下次替换文件时请先放包，最后替换清单。也可开启每天自动检查。只从指定目录检查，不会从私有仓库拉取，不需要 GitHub 凭证。

更新沿用 Sparkle，使用本机回环地址、随机端口和随机路径向本机的 Sparkle 提供目录内受限文件。没有对局域网开放下载。清单、完整包和可用的增量包均需通过 EdDSA 验证。退出应用时监听随进程结束。默认目录为 `~/Library/Application Support/BarFold/Updates`。

## 开发

Xcode 27.2，Swift 6，部署目标 arm64 macOS 26.0。开发者工具需包含 swiftc、iconutil、ditto、codesign 和 Python 3。

```sh
Tools/bootstrap.sh
Tests/run.sh
BARFOLD_SIGN_IDENTITY=- Tools/build.sh
```

首次引入 Sparkle 2.10.1 会校验官方归档 SHA-256。构建和发布工具留在 Vendor，未加入仓库。临时签名仅用于开发，发布脚本拒绝临时签名。

正式发版需有钥匙串里的 Misaka Self Signed 代码签名证书和 Conlin-BarFold 更新签名账户。两者用途不同，不能在升级时任意更换。发布机需独立保管凭据。应用只包含更新公钥。

```sh
Tools/release.sh 1.0.0 Notes.md
Tests/updates.sh
```

后续填写新版本和更新说明，构建号随版本递增。Release 构建使用整体优化，dSYM 独立存放。输出在 Build/Release-版本。存在上一版完整 ZIP 时生成增量，重新应用并校验内容与签名。Tests/updates.sh 使用独立的旧版元数据测试副本和真实 Sparkle 信息检查，不安装或替换正在使用的应用。

## 文件导览

- Sources/Coordinator.swift 管理应用生命周期、分隔项、权限和状态切换。
- Sources/Discovery.swift 与 Placement.swift 负责识别、按需取图和用户发起的分组。
- Sources/Layout.swift 保存版本化的布局与备份。系统实际位置决定分区。
- Sources/Strip.swift 与 Views.swift 提供浮条和设置。
- Sources/UpdateService.swift 负责本地更新目录和 Sparkle。
- [技术方案](技术方案.md) 记录分组与更新设计，[交互原型](原型.html) 提供操作示例。
