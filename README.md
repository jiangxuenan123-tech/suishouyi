# 随手译 1.3.1

选中文字或框选屏幕，翻译成简体中文，或获得 100 字以内的名词、句子和短段落解释。

## 使用

| 操作 | Mac | Windows |
| --- | --- | --- |
| 翻译 | Option+D | Ctrl+Shift+F8 |
| 解释 | Option+E | Ctrl+Shift+F9 |

先在其他应用选中文字，再按快捷键；没有选中文字时进入框选截图。Esc 取消框选。

结果窗口可以切换翻译／解释、展开原文和复制结果。两种模式沿用同一份原文，默认同时生成翻译与解释，先完成的先显示。切换时直接读取当前窗口的结果，未完成时显示进度，不重复请求。可以在设置中关闭“同时生成”；关闭后仅生成当前选择的内容。同时生成会增加模型用量。处理中可以取消；关闭窗口会取消未完成的请求。

菜单栏／托盘和结果窗口可以切换 AI 模型，CodeBuddy 默认 HY3；设置提供快捷键和“简洁精致”“深色科技”两种外观。Windows 设置窗口按外观、AI 模型与生成、快捷键分区；点击皮肤预览卡片即可换肤。外观和模型选择自动保存，快捷键修改后点击“应用快捷键”。切换模型用于下一次请求，当前结果标注它实际使用的模型。

## 安装

统一下载页：[随手译下载](https://jiangxuenan123-tech.github.io/suishouyi/)。电脑打开时推荐对应版本；手机显示两个平台的下载入口。

GitHub 公开仓库：[suishouyi](https://github.com/jiangxuenan123-tech/suishouyi)。现有 Mac 与 Windows 安装包在 [Releases](https://github.com/jiangxuenan123-tech/suishouyi/releases) 下载；源码中的 `Dist/` 保留校验清单和界面预览。本机签名私钥、含旧密码的备份和重复构建目录不上传。

Mac 需要 macOS 26 或更新版本；支持 Apple Silicon 与 Intel。安装包在 `Dist/`。Windows 候选版面向 Windows 10 2004 或更新版本的 x64 电脑，安装包也在 `Dist/`。

默认通过本人豆包 API 使用 AI。首次按向导准备本人火山方舟账号、填写 API Key 和可用模型 ID，点击验证并保存。验证成功才启用豆包；费用由自己的账户承担。选择豆包无需安装或登录 CodeBuddy；CodeBuddy 在设置的“其他接入方式”中手动选择。Windows 包含 .NET 运行依赖与中英文 OCR，必要时自动准备微软运行库。Mac 屏幕录制、辅助功能以及系统安装确认由本人完成。无需输入命令或安装开发工具。

截图识字在本机完成，识别后的文字会发送给所选 AI 模型。豆包使用本人的火山方舟账户与额度，CodeBuddy 使用本人的 CodeBuddy 账户与额度；安装包不含开发者账号或密钥。

登录失效时点“重新登录”，模型不可用时点“切换模型”；完成后点“重试”，沿用原文。Mac 的 AI 网络故障可以使用已安装的苹果本地翻译，窗口会标注“本地翻译”。解释需要 AI。

## 1.3.1 功能与首次配置

- 两端：选中文字或截图翻译、100 字以内解释、同时生成、双主题、豆包直连配置与连通验证、CodeBuddy 备用。
- Mac：保留实时界面中文覆盖、框选区域原位翻译、按住按键看原文、自定义词典与缓存、可选在线精译。
- Windows：结果浮窗与可调整快捷键；尚未包含 Mac 实时界面覆盖模式。
- Chrome 扩展：`BrowserExtension/chrome` 为独立组件，未自动装入浏览器。
- 接入教程：`Distribution/豆包接入教程.html`，已随两个安装包携带，可在设置打开。
- 当前仓库的下载网站和已有 GitHub Releases 未更新到 1.3.1；本次交付是本机 Dist 中的新安装包。

## 当前交付状态

1.3.1 已完成源码、Mac 双架构构建、Windows 自包含安装包构建及包内容核对。本次未执行真实 API、功能测试或实际安装。旧版检查记录见交付清单。

当前为测试候选版。Mac 未具备 Developer ID 签名和 Apple 公证；Windows 未签名、尚未经过 Windows 真机安装及操作验证。干净 Mac、Intel Mac、多屏混合缩放等检查仍待完成。不要将这些包标为已经验证的正式发行版。

详细使用与验证状态见 `Distribution/RELEASE-CHECKLIST.md`、`Windows/USER-GUIDE.md`。

## 构建检查

Mac：`bash build.sh`；检查：`bash Tests/run-checks.sh`。剪贴板和 AppKit 检查需要桌面会话权限。`--live` 额外调用本人账号的四个公开 HY3 样例。

Mac 包：`bash Distribution/package-mac.sh`。Windows：设置 `SUISHOUYI_DOTNET` 为 .NET 10 SDK 的 dotnet 路径后运行 `bash Distribution/build-windows.sh`。
