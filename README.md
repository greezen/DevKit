# DevKit 开发者工具箱

DevKit 是一个中文 Tauri 2 桌面应用，提供十一个本地工具。转换工具的输入、结果、JWT 密钥和贴图保存在当前会话中。短语库、鼠标设置、收藏和模块启停设置会保留到下次启动。

在右上角的「外观」选择「随系统」「浅色」或「深色」。默认随系统实时切换。手动选择会保存在本机，重启后继续生效。

在桌面版主窗口按 Esc 或点击系统关闭按钮可转入后台，已开启的全局短语、鼠标手势和剪贴板历史继续工作。弹窗或搜索栏打开时，Esc 会先收起它。用托盘菜单的「显示主窗口」或再次打开 DevKit 可回到原窗口。macOS 也可点击程序坞图标。要结束进程，请选择「退出 DevKit」。

主窗口底部的「登录时自动启动」默认关闭。开启后，当前用户下次登录时，DevKit 会在后台启动。手动打开应用或点击托盘里的「显示主窗口」可回到工作台。关闭开关会取消后续自动启动，当前进程继续运行。正式版和预览版分别设置。请先把应用放在固定位置，移动应用后需关闭再开启此开关。若系统限制了后台运行，请同时检查系统登录项设置。

JSON 格式化的输入框会按照窗口宽度自动折行，行号和行数按原文计算。折行不插入换行符，不改变校验、格式化、压缩或复制结果。

## 本地运行

准备 Node.js 22.12+、npm、稳定版 Rust 和对应系统的原生构建环境。macOS 使用 Xcode Command Line Tools，Windows 使用 Microsoft C++ Build Tools 和 WebView2，Linux 使用 WebKitGTK 4.1。Ubuntu 的依赖清单见构建工作流。[Tauri 环境准备](https://v2.tauri.app/start/prerequisites/) · [本项目构建工作流](.github/workflows/desktop.yml)

在含有 `package.json` 的目录运行：

```sh
npm ci
npm run tauri -- dev
```

| 命令 | 用途 |
| --- | --- |
| `npm test` | 运行转换逻辑与边界测试 |
| `bash .github/scripts/test_mouse_macos.sh` | 在 macOS 编译并测试鼠标事件处理、手势识别和动作分派，无需开启全局监听 |
| `bash .github/scripts/test_history_macos.sh` | 用独立剪贴板、内存密钥和合成图片测试历史记录、格式还原、文字识别和按键处理 |
| `npm run dev` | 在浏览器预览界面。系统截图、置顶贴图、脚本运行和跨应用短语展开使用桌面版 |
| `npm run build` | 构建前端，含独立贴图窗口 |
| `npm run tauri -- build` | 为当前操作系统生成原生安装包，默认输出到 `src-tauri/target/release/bundle/` |
| `npm run tauri -- build --config src-tauri/tauri.preview.conf.json --bundles app -- --locked` | 生成独立的 macOS 预览版 DevKit Preview，保留正式版的应用标识和配置 |

预览版使用 `app.devkit.toolbox.preview`，设置、历史目录和钥匙串项目与正式版分开。预览版不会导入正式版的数据。系统授权时请按应用路径核对版本。两个版本若同时运行，不能同时注册同一组全局快捷键。

## 工具

| 工具 | 支持范围 |
| --- | --- |
| JSON 格式化 | 格式化、压缩、语法校验，支持空格或 Tab 缩进。排版保留重复键、长整数和转义字符的原文 |
| 日期转换 | Unix 秒、毫秒与日期双向转换。可指定本地时区、UTC 或输入 ISO 8601 偏移量 |
| JWT 编解码 | 查看 Header 与 Payload，使用 HS256、HS384、HS512 签发和验签。验签状态仅反映签名，过期时间、签发方和受众由业务判断 |
| UUID 生成器 | 单个或批量生成 UUID v4，可切换大小写，每批最多 1,000 个 |
| Hash 摘要 | 对 UTF-8 文本计算 SHA-1、SHA-256、SHA-384、SHA-512 |
| URL 编解码 | 处理完整 URI 或单个参数值，分别保留或编码分隔符 |
| Base64 编解码 | UTF-8 文本与标准 Base64、Base64URL 双向转换 |
| 截图贴图 | 截屏、打开或粘贴图片，拖选区域，复制 PNG，创建可移动的置顶贴图。Esc 关闭贴图 |
| 全局短语 | 保存文本或脚本，手动复制结果，或在其他应用中输入缩写自动展开 |
| 剪贴板历史 | 在 macOS 记录和检索文本、图片、文件、链接、邮箱及颜色，按原格式或纯文本粘贴 |
| 鼠标手势 | 在 macOS 识别按键、按应用设置鼠标手势、调节指针和滚轮。其他平台和浏览器仅支持配置预览 |

macOS 调用系统区域选择器，首次截图可能需要在系统设置中授予屏幕录制权限。Windows 可选择显示器，再在预览中框选。Linux 调用桌面的 XDG Screenshot portal，截图选择器和截图文件位置由桌面环境决定。Wayland 下窗口置顶取决于合成器支持。

## 剪贴板历史

在 macOS 上，点击「剪贴板历史」或按设置中的全局快捷键，会在鼠标所在屏幕打开独立浮窗。主窗口保留当前工具、输入和滚动位置。再次按同一个快捷键、按 ⌘W 或点击窗口外部可收起浮窗。Esc 会先关闭菜单或清空筛选，再收起浮窗。收起后，下次打开会重新选中列表第一条。

macOS 桌面版默认关闭记录。先在「剪贴板历史 → 设置 → 隐私与排除」添加不希望记录的应用，再点击「开启剪贴板历史」。只记录此后新复制的内容。隐藏主窗口后仍会记录，暂停、停用模块或退出 DevKit 后停止。暂停会保留已有历史。

| 操作 | 快捷键 |
| --- | --- |
| 选择记录，按名称、内容、识别文字或来源搜索 | ↑ / ↓，直接输入关键词 |
| 按类型筛选、打开操作菜单 | ⌘P、⌘K |
| 粘贴到上一个应用、复制回剪贴板 | 回车、⌘回车 |
| 重命名、置顶或取消置顶 | ⌘E、⌘. |
| 删除单条、按时间范围批量删除 | ⌘X、⇧⌘X，确认后生效 |

- 在设置中指定打开历史、顺序粘贴、重置顺序的全局快捷键。开启记录后快捷键生效，默认不占用快捷键。顺序粘贴从最新一条开始，默认每段文本末尾换行。复制新内容或超过设定间隔会重置顺序。
- 自动粘贴需要辅助功能权限。点击「授权自动粘贴」，在系统设置中允许当前运行的 DevKit。粘贴前请核对底部按钮显示的目标应用。未授权或无法确认目标时，可使用 ⌘回车复制后手动粘贴。
- 本地签名变化后，macOS 可能要求再次确认钥匙串访问。若读取失败，应用会保留原有历史，点击「重试」可重新载入。若记录已暂停，需另行点击「未开启」恢复。
- 可改用回车复制，或优先按纯文本粘贴。操作菜单按来源提供的格式支持 HTML、RTF 和 PNG。编辑后保存为纯文本。图片文字识别和二维码解析使用本机 Vision。转存全局短语会生成默认停用的明文短语。分享会打开系统面板，由你选择接收方。
- 配置位于 `~/Library/Application Support/app.devkit.toolbox/clipboard-settings.json`。历史记录逐条加密写入同目录的 `clipboard-history/`，密钥保存在登录钥匙串。密钥不可用时不会改存明文。默认保留 7 天，最多 500 条、约 96 MiB 编码数据。置顶项不自动过期。较早的未置顶记录会在容量用尽时自动清理。
- 每次复制最多 128 项、8 MiB 原始数据、1 MiB 纯文本。文件只保留本机引用，移走原文件后可能无法粘贴。约每 300 毫秒检查一次变更，快速连续复制可能只保留最后一项。图片会保留一个可用的原始图像格式，并支持转为 PNG。
- 默认跳过常见密码工具和带私密、临时或自动生成标记的内容。来源缺失时根据前台应用推断，无法保证排除所有敏感内容。处理密码、验证码或密钥前建议暂停记录。默认跳过带远程标记的通用剪贴板内容。不抓取网页预览，不接入云端 AI，不导入其他工具的历史库。

## 鼠标手势

1. 首次使用时总开关关闭。[预置的 10 条规则](src/tools/mouse/defaults.js)中有 9 条已勾选。按住右键下划再右划会关闭当前标签页。访达直接调用「文件」菜单中的「关闭标签页」，只剩一页时允许关闭窗口。其他应用执行 ⌘W。旧配置可在「手势设置」把这条规则的动作改为「关闭标签页」。「关闭窗口」会点击红色关闭按钮，可能关闭整个窗口内的标签页。
2. 暂停其他鼠标手势软件的接管。在「鼠标手势」点击「开启鼠标手势」。按提示到「系统设置 → 隐私与安全性」允许 DevKit 使用「输入监控」和「辅助功能」。必要时从托盘退出后重新打开，确认状态为「运行中」。
3. 在「按键识别」测试左键、右键、中键、四至八键和滚轮。此页位于前台时暂停手势。要适配侧键，勾选「开始设置」，将指针移到目标键上，按住实际侧键约半秒。可锁定适配，或在黑名单中按应用保留指定按键的原始功能。
4. 在「手势设置」选择所有应用或指定应用。支持单击、长按一秒、按下、松开、组合按键、四向滚轮、划线和模拟手势。可加修饰键。应用专用规则优先。勾选「光标」后，执行动作前会尝试激活手势起点下的窗口。
5. 在「平滑滚轮」调节默认速度（2–9 档，默认 5 档），或为应用单独设置平滑和速度。水平、垂直方向可独立反转。按住修饰键时暂停滚轮调整，连续滚动事件保持原样。

支持多选、拖动排序、跨应用复制和导入导出。规则文件使用 DevKit 的 `devkit.mouse.v1` JSON 格式，不能直接读取 BAB 专用配置。导入的规则默认停用。只启用来源可信且已核对的 AppleScript，执行时可能需要授予自动化权限。

macOS 配置保存在 `~/Library/Application Support/app.devkit.toolbox/mouse.json`。退出进程会停止接管，下次启动时按保存的开关恢复。在「模块管理」停用鼠标手势会同时关闭总开关。

仅上报厂商专用信号或键盘快捷键的侧键可能无法识别。多只鼠标同时操作时，系统事件可能无法准确归属设备。关闭加速度需要设备提供原始位移。缩放、旋转等模拟手势的效果取决于 macOS 版本和目标应用。

## 全局短语

1. 在桌面版打开「全局短语」，点击「新建」。名称填 `签名`，缩写填 `:sig`，类型选「纯文本」，内容填 `开发组`。
2. 勾选「启用此短语」，点击「保存短语」。点击「复制文本」即可粘贴到其他应用，手动复制不需要开启全局展开。
3. 点击「开启全局展开」，确认状态为「运行中」。切换到文本编辑器，逐字键入 `:sig`、`：ｓｉｇ` 或 `：sｉg`。输入最后一个字符后，缩写会被替换成 `开发组`。

缩写以冒号开头，后接 1–32 个英文字母、数字、下划线或连字符。全角和半角可混用，保存后统一显示为半角。字母区分大小写。每条短语需使用唯一缩写。由于输入最后一个字符就会展开，像 `:day` 和 `:daytime` 这样的前缀组合只能启用其中一个。全局展开初始关闭。退出 DevKit 会停止展开，下次启动时会尝试恢复。可在短语页面关闭，或在「模块管理」停用整个工具。

### 脚本短语

把类型选为 Python，缩写填 `:today`，保存以下内容。点击「运行并复制」可检查结果。开启全局展开后，在其他应用输入 `:today` 会插入本地日期。

```python
from datetime import date
print(date.today().isoformat(), end="")
```

要插入本机 PHP 版本，类型选 PHP，缩写填 `:phpver`。将以下完整的 PHP CLI 文件保存为脚本。`echo` 的输出就是展开结果。

```php
<?php
echo PHP_VERSION;
```

| 类型 | 本机解释器 |
| --- | --- |
| Python | macOS、Linux 使用 `python3`。Windows 依次尝试 `py -3`、`python`、`python3` |
| PHP | 使用本机的 `php` 命令。找不到命令时，请安装 PHP CLI，将其可执行文件所在目录加入 `PATH`，重新打开 DevKit |
| JavaScript | Node.js 的 `node`，按 CommonJS 执行。可用 `process.stdout.write()` 输出 |
| Shell | macOS、Linux 使用 `/bin/sh`。Windows 使用 `cmd.exe` 执行批处理语法 |
| PowerShell | 使用 `pwsh`。Windows 还可使用 `powershell.exe`，须允许执行本地脚本 |

脚本以当前用户的权限在临时目录中运行。安装缺少的解释器后，重新打开 DevKit。成功时会原样插入 UTF-8 标准输出，含空格和末尾换行。执行时限为 5 秒。单条内容、标准输出和标准错误输出各限 256 KiB。脚本执行期间请保持目标输入框焦点，等待结果后再继续输入。

### 平台与存储

| 桌面环境 | 跨应用展开条件 |
| --- | --- |
| macOS | 按提示在「系统设置 → 隐私与安全性」中为 DevKit 开启「输入监控」与「辅助功能」，按提示重启。系统安全输入和已识别的密码框会跳过展开 |
| Windows | 在与 DevKit 同权限级别的普通文本编辑器中测试。目标输入框需允许系统模拟输入 |
| Linux | 使用带 XInput、XKB 和 XTest 的 X11 桌面。非空展开结果通过系统剪贴板粘贴，会替换原剪贴板内容。Wayland 会话可在短语面板手动复制结果 |

macOS 测试包使用临时签名。安装新版后，如果 DevKit 仍提示缺少权限，而系统开关已打开，请从提示对应的权限列表移除旧 DevKit，点「+」重新选择 `/Applications/DevKit.app`，再完全退出并重新打开 DevKit。已保存的短语可继续使用。

在 macOS 的网页单行输入框、多行输入框和可编辑区域中，DevKit 通过键盘输入替换缩写，页面可以通过 `input` 事件读取更新后的内容。单行输入框会去掉短语中的换行，多行输入框会保留换行。只读或禁用的网页控件会跳过展开。若网页控件的 Tab 输入方式未知，含 Tab 的短语会保留原缩写，可在短语面板复制结果。

VS Code 代码编辑区和 Codex 桌面输入框也使用键盘输入。macOS 展开会保留系统剪贴板。编辑器首次提供辅助功能信息可能需要几秒。若已配置 `:ttt`，逐字输入最后一个 `t` 即会触发展开，无需按回车。

桌面短语库保存为应用配置目录中的 UTF-8 明文 JSON 文件 `snippets.json`，包含名称、缩写、正文或脚本及启用状态。可备份这个文件。macOS 的目录为 `~/Library/Application Support/app.devkit.toolbox/`，Windows 为 `%APPDATA%\app.devkit.toolbox\`，Linux 为 `$XDG_CONFIG_HOME/app.devkit.toolbox/`（默认 `~/.config/app.devkit.toolbox/`）。浏览器预览将短语存入当前站点的本地存储，和桌面短语库独立。

## 模块扩展

侧栏的「模块管理」可以即时启停内置工具。停用会释放该工具当前面板，重新启用会创建新的面板。已有独立贴图可单独关闭。

新增工具时，在 `src/tools/<id>/index.js` 导出模块描述。Vite 根据目录自动发现工具；添加或移除工具目录后重新构建即可。无需编辑侧栏或路由表。[模块注册](src/registry.js)

```js
export default {
  id: 'length',
  title: '文本长度',
  subtitle: '计算输入文本的 Unicode 码点数。',
  icon: 'file',
  order: 90,
  group: '文本',
  mount(container) {
    const input = document.createElement('textarea');
    input.setAttribute('aria-label', '输入文本');
    const output = document.createElement('output');
    const count = () => { output.textContent = String([...input.value].length); };
    input.addEventListener('input', count);
    count();
    container.append(input, output);
    return () => input.removeEventListener('input', count);
  },
};
```

- `id` 使用小写英文字母开头，可含数字和连字符。`all`、`favorites` 和 `modules` 为内置页面保留。
- `mount(container, ctx)` 接收独立容器。可选的清理函数负责释放监听器、计时器或对象 URL。导航期间保留面板，停用时执行清理。
- `ctx.copy(text)` 和 `ctx.paste()` 返回 Promise，桌面端连接系统剪贴板。`ctx.notify(message)` 提供操作反馈。
- 纯文本工具可复用 `src/tool-panel.js`。原生扩展还需在 `src-tauri` 注册 Rust 命令，并在 capabilities 中给对应窗口授权。

## GitHub 自动打包

版本更新记录见 [v0.1.5](docs/releases/v0.1.5.md)、[v0.1.4](docs/releases/v0.1.4.md)、[v0.1.3](docs/releases/v0.1.3.md)、[v0.1.2](docs/releases/v0.1.2.md) 和 [v0.1.1](docs/releases/v0.1.1.md)。

将本目录作为仓库根目录，保留 `.github/workflows/desktop.yml`、`package-lock.json` 和 `src-tauri/Cargo.lock`。向 `main` 或 `master` 推送、推送 `v*` 标签，或手动运行 **Desktop packages**，会触发四个独立的构建任务。

| Actions 工件 | 平台 | 安装包 |
| --- | --- | --- |
| `DevKit-windows-x64` | Windows x64 | NSIS `.exe` |
| `DevKit-linux-x64` | Ubuntu 22.04 x64 构建基线 | Debian `.deb` |
| `DevKit-macos-arm64` | macOS Apple Silicon | `.dmg` |
| `DevKit-macos-x64` | macOS Intel | `.dmg` |

每个任务安装锁定依赖、执行测试、构建原生安装包，然后上传到该次运行的 **Artifacts**。构建任务使用只读权限，发布任务单独使用写权限上传安装包。macOS 使用 ad-hoc 签名，Windows 安装包未配置发布者证书；对外发布的公证或签名需使用发布者自己的凭据。

推送与应用版本匹配的标签（例如 `v0.1.5`）后，四个构建任务全部成功时，工作流会将原始安装包上传到 [GitHub Releases](https://github.com/greezen/DevKit/releases)。新 Release 使用 `docs/releases/<标签>.md` 中的更新说明，在四个附件通过 SHA-256 核对后发布。已有 Release 缺少附件时，分支构建也可从其标签对应的成功构建中补传。已上传的同名附件会保留。

打开 [Desktop packages 构建记录](https://github.com/greezen/DevKit/actions/workflows/desktop.yml)，选择一次成功的运行，在页面底部的 **Artifacts** 下载对应平台的安装包。
