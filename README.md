# ZoneCloak

ZoneCloak 是一个 macOS 菜单栏工具，让你选中的应用在启动时就带着指定的时区。

浏览器扩展只能改页面里的 `Date` 和 `Intl`，够不到浏览器以外的应用，也改不到页面的第一批脚本和部分 Worker。ZoneCloak 换了一个层面：进程的时区在它出生时由环境决定，所以由工具来启动（或重启）应用，并在启动时把时区交给它。应用自己读到的就是目标时区，不需要在页面里覆盖任何接口，也不注入任何代码。

> **当前版本：0.1.0（预发布）。** 引擎、命令行和自检可用；配置通过命令行完成，菜单栏只有状态、自检、登录项、全部还原和退出。出口同步、浏览器加固、保温、“全部应用”范围和设置窗口在后续版本。

## 安装

要求：Apple 芯片的 Mac，macOS 15 或更新。

```bash
curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.1.0/install.sh | bash
```

脚本只下载与自己同版本的压缩包并核对内置的 SHA-256，核对代码签名与包标识，然后装到 `/Applications/ZoneCloak.app`（不可写时装到 `~/Applications`）。它不改你的 `PATH`，命令行入口就是包里的可执行文件：

```bash
/Applications/ZoneCloak.app/Contents/MacOS/zonecloak version
```

下文把它简写为 `zonecloak`。想先看再跑的话，把脚本下载下来读一遍再执行；信任模型见[下文](#信任模型)。

装完之后菜单栏里会出现 ZoneCloak 的图标。更新就是再跑一次新版本的安装命令：旧版本会被请求正常退出，新版本应答之后才删除旧包，中途失败会把旧版本放回去。

卸载（先还原工具对外做过的每一处改动，再删除应用和它的状态目录）：

```bash
curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.1.0/uninstall.sh | bash
```

## 先做一次自检

```bash
zonecloak doctor --session --browsers
```

自检只启动工具自带的探针，以及（因为加了 `--browsers`）各浏览器的一个临时实例：Chrome、Edge、Firefox 用独立的临时 profile，和你正开着的浏览器互不相干；Safari 没有这种机制，只在它没在运行时才测。每个实例看完验证页就被请求退出，从不强制——Safari 偶尔不理会这个请求（在 macOS 27.0.1 上见过），报告里会写明它“留在运行”，你自己关掉即可。给 Safari 设了自动修复规则也不要紧：自检启动的那个实例，引擎不会去动它。

`--session` 会把一个时区变量放进登录会话几秒钟再撤销，这几秒里你自己启动的应用会带上测试时区，重启该应用即恢复。这个改动和工具对外的其他改动一样先记账再执行：工具若恰好在这几秒里被强制退出，变量会在它下次启动、执行 `restore` 或卸载时被收回。

报告里时区只写“目标 / 真实 / 其他”，不含 IP、用户名和路径，可以直接贴出来。

## 用法

```bash
zonecloak zone 东京                             # 目标时区：地名，或 Asia/Tokyo 这样的标识
zonecloak rule set chrome                       # 让 Chrome 跟随目标时区（默认只提示，不自动重启）
zonecloak open chrome                           # 以目标时区启动它
zonecloak status                                # 每个受管应用的状态
```

应用已经在运行（不是由工具启动的）时，它带的是真实时区，`status` 会显示“待重启”：

```bash
zonecloak relaunch chrome                       # 请它正常退出，退出后以目标时区重开
zonecloak relaunch --all
```

其他命令：

| 命令 | 作用 |
|---|---|
| `rule set <应用> follow\|real\|<时区> [--auto\|--ask]` | 跟随目标时区 / 保持真实时区 / 固定某个时区。`--auto`：应用在工具之外冷启动时，自动请它退出并以目标时区重开一次；`--ask`（默认）：只提示 |
| `rule remove <应用>` | 不再管理该应用 |
| `open <应用> [网址…] [--restart]` | 启动应用，或把网址交给已在正确时区运行的实例；应用正以错误时区运行时拒绝，加 `--restart` 则先重启 |
| `cancel <应用>` / `resume <应用>` | 取消等待中的重启 / 解除“已暂停” |
| `enable` / `disable` | 总开关 |
| `autostart on\|off` | 登录时启动 |
| `status [--json]` | 状态 |
| `restore` | 全部还原：关闭总开关、撤销登录项，列出仍带着目标时区运行的应用 |
| `quit` | 退出工具（先把进行中的重启做完） |

应用可以用简称（`chrome`、`edge`、`firefox`、`safari`）、包标识（`com.tinyspeck.slackmacgap`）或应用的路径（`/Applications/Slack.app`）指定。不带参数运行 `zonecloak` 可以看到完整的用法说明。

## 工作方式与边界

- **只在进程出生时生效。** 已经在运行的进程改不了，只能重启一次；工具只发“正常退出”的请求，从不强杀，应用不肯退出就等你自己退出后再重开。
- **只在工具运行时有效。** 工具没运行时启动的应用是真实时区。建议打开“登录时启动”（`autostart on`）。你若在系统设置里把它从登录项移除，工具不会自己加回去；菜单里那一行显示的是系统的实际状态，点一下即可重新注册。
- **想重置就用 `restore`，或者卸载重装。** 直接删掉状态目录也行：正在运行的工具会在几秒内发现，收回登录项后自行退出，下一条命令从空白设置开始。
- **工具之外的冷启动**（点 Dock、点链接、登录时恢复）先以真实时区运行，随后被提示，或按 `--auto` 规则被重启一次（实测 5–13 秒内完成）。触发冷启动的那个链接：Chrome 重开后还在；Edge 有时在、有时不在（实测约一半的运行里保留）；Firefox 与 Safari 需要再点一次。这几秒里页面看到的是真实时区；要避免这段窗口，从工具启动应用（`zonecloak open chrome <网址>`）。应用若不理会退出请求（Safari 在 macOS 27.0.1 上偶尔如此），工具不会强制它，状态停在“等待退出”：你自己退出它之后，工具把它以目标时区重开。
- **重启后的窗口**：Chrome 与 Edge 会恢复上次的窗口和标签页；Firefox 与 Safari 在默认设置下不会，可以在它们的“历史记录”菜单里恢复上次的会话。
- **未列入规则的应用永远不会被自动重启。**
- 不伪造定位，不改 IP，不是反取证工具：刻意检查的本机应用仍然能看出端倪（环境变量本身、`/etc/localtime`、IP、语言）。
- 不需要 root，不关闭 SIP，不修改任何应用的文件，不联网（0.1.0 没有任何联网功能）。

## 实测范围

由 GitHub Actions 在托管的 Mac 上验证，结果公开在 [`ci-results` 分支](https://github.com/wangyuang-checkmate/zonecloak/tree/ci-results)，结论记在[设计说明](docs/DESIGN.md)里。

| 系统 | 状态 |
|---|---|
| macOS 15.8、26.7、27.0.1 | 每次提交都跑：原生应用（libc、Foundation）、WKWebView、Chrome 158、Edge 158、Firefox 160、Safari 27 的首个脚本、主线程、各类 Worker、跨源 iframe 全部跟随目标时区。安装、原位更新、三种情形的卸载（之后不留文件、偏好设置和进程）也在这三个系统上用发布的脚本实跑。Electron 应用（主进程和渲染进程）单独实测过一次，结果相同，不在每次提交的范围里 |
| 更高的版本（含 27.3） | CI 没有对应的机器，以你 Mac 上的自检为准 |

托管的 Mac 关闭了系统完整性保护（SIP），而真实的 Mac 通常是开启的。两者的差别主要在“能否读回其他进程的环境”，工具对此有独立的路径（它记得自己启动过谁），但这条路径只在测试里用强制开关演练过。所以请先跑一次自检。

在高于 CI 实测最高版本的系统上，`--auto` 规则先按“只提示”执行，直到该应用在这台 Mac 上干净地手动重启过一次。

## 与 GeoSpoof 的关系

[GeoSpoof](https://github.com/GeoSpoof/geospoof) 是一个浏览器扩展，在页面里覆盖时区、定位与 WebRTC。ZoneCloak 不是它的替代品，两者作用在不同的层面，可以一起用：

- ZoneCloak 管浏览器之外的应用，以及页面里扩展够不到的位置（标签页的第一批脚本、部分 Worker）：进程时区从一开始就是目标时区。
- 定位伪装、按站点规则、WebRTC 开关仍然用扩展。
- 两层的时区请保持一致（同一个城市）。在 ZoneCloak 管理的浏览器里，扩展的“站点排除”对时区不再起作用：被排除的站点读到的是进程时区。

本项目与 GeoSpoof 没有关联，没有使用它的代码；以上对比只依据它公开的说明，未做同机对测。

## 信任模型

- 安装命令从本仓库的 Release 下载；压缩包由 GitHub Actions 从对应的提交构建，带构建来源证明。脚本内置的 SHA-256 只能发现下载损坏，不能防篡改；想核实来源，把压缩包下载下来后执行：

  ```bash
  gh attestation verify ZoneCloak-0.1.0-x27.zip --repo wangyuang-checkmate/zonecloak
  ```
- 应用是 ad-hoc 签名、未公证的。用 `curl` 安装的文件不带隔离属性，所以不会经过 Gatekeeper 的检查；信任来自这个仓库和它的构建记录。
- 工具的状态在 `~/Library/Application Support/ZoneCloak/`（仅本人可读写）。它对外的改动只有两样：登录项，以及自检时放进登录会话几秒钟的时区变量。两样都先记录在案再执行，可用 `restore` 撤回。卸载之后，系统的“登录项”列表里可能还留着一条已停用的 ZoneCloak 记录，那是系统自己的账本，可以在“系统设置 > 通用 > 登录项”里删掉。
- 如果你是先把 App 拖进了废纸篓再想起卸载，卸载脚本没有办法替一个已经不在的 App 注销登录项，它会提示你到同一个地方手动移除。

## 文档

- [设计说明](docs/DESIGN.md)：机制、引擎规则、已核实的事实及来源、实验结果与待裁决的问题。
- [CI 约定](ci/README.md)：构建与实验是怎么在 GitHub Actions 上跑的。

## English summary

ZoneCloak is a macOS menu bar tool that gives the apps you choose a time zone at launch. A process
takes its time zone from its environment when it starts, so the tool starts (or restarts) the app
and hands it the zone; nothing is patched inside pages or apps, and no code is injected. Version
0.1.0 is a prerelease driven from the command line: `zonecloak zone Asia/Tokyo`,
`zonecloak rule set com.google.Chrome follow`, `zonecloak open com.google.Chrome`,
`zonecloak status`, `zonecloak relaunch <app>`, `zonecloak doctor --session --browsers`,
`zonecloak restore`. It is verified on hosted runners with macOS 15.8, 26.7 and 27.0.1 for native
apps, WKWebView, Chrome, Edge, Firefox, Safari and Electron; newer systems rely on the built-in
self-check. Requirements: Apple silicon, macOS 15 or later.
See [docs/DESIGN.md](docs/DESIGN.md) (in Chinese) for the design and the list of verified facts.

## 许可证

[MIT](LICENSE)
