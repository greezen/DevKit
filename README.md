# DevKit 开发者工具箱

DevKit 是一个中文 Tauri 2 桌面应用。八个工具在本机工作。输入、结果、JWT 密钥和贴图保存在当前会话中，切换工具可继续编辑。重启后保留收藏和模块启停设置。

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
| `npm run dev` | 在浏览器预览界面。系统截图和置顶贴图使用桌面版 |
| `npm run build` | 构建前端，含独立贴图窗口 |
| `npm run tauri -- build` | 为当前操作系统生成原生安装包，默认输出到 `src-tauri/target/release/bundle/` |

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

macOS 调用系统区域选择器，首次截图可能需要在系统设置中授予屏幕录制权限。Windows 可选择显示器，再在预览中框选。Linux 调用桌面的 XDG Screenshot portal，截图选择器和截图文件位置由桌面环境决定。Wayland 下窗口置顶取决于合成器支持。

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

将本目录作为仓库根目录，保留 `.github/workflows/desktop.yml`、`package-lock.json` 和 `src-tauri/Cargo.lock`。向 `main` 或 `master` 推送、推送 `v*` 标签，或手动运行 **Desktop packages**，会触发四个独立的构建任务。

| Actions 工件 | 平台 | 安装包 |
| --- | --- | --- |
| `DevKit-windows-x64` | Windows x64 | NSIS `.exe` |
| `DevKit-linux-x64` | Ubuntu 22.04 x64 构建基线 | Debian `.deb` |
| `DevKit-macos-arm64` | macOS Apple Silicon | `.dmg` |
| `DevKit-macos-x64` | macOS Intel | `.dmg` |

每个任务安装锁定依赖、执行测试、构建原生安装包，然后上传到该次运行的 **Artifacts**。构建任务使用只读权限，发布任务单独使用写权限上传安装包。macOS 使用 ad-hoc 签名，Windows 安装包未配置发布者证书；对外发布的公证或签名需使用发布者自己的凭据。

推送与应用版本匹配的标签（例如 `v0.1.0`）后，四个构建任务全部成功时，工作流会将原始安装包上传到 [GitHub Releases](https://github.com/greezen/DevKit/releases)。新 Release 在四个附件通过 SHA-256 核对后发布。已有 Release 缺少附件时，分支构建也可从其标签对应的成功构建中补传；同名附件会保留。

打开 [Desktop packages 构建记录](https://github.com/greezen/DevKit/actions/workflows/desktop.yml)，选择一次成功的运行，在页面底部的 **Artifacts** 下载对应平台的安装包。
