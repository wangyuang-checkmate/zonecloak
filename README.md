# ZoneCloak

ZoneCloak 是一个 macOS 菜单栏工具，让你选中的应用在启动时就带着指定的时区。

浏览器扩展只能改页面里的 `Date` 和 `Intl`，够不到浏览器以外的应用，也改不到页面的第一批脚本和部分 Worker。ZoneCloak 换了一个层面：进程的时区在它出生时由环境决定，所以由工具来启动（或重启）应用，并在启动时把时区交给它。应用自己读到的就是目标时区，不需要在页面里覆盖任何接口，也不注入任何代码。

> **当前版本：0.2.1（预发布）。** 新增“环境检查”：只读地核对这台 Mac 围绕 VPN 让其他应用看到了什么，每项给出结论和改法。
>
> **0.2 版有两个根本局限**：只有经 ZoneCloak 启动或重启的应用带着目标时区；应用自己也能看出时区被改过。0.3.0 会换一种做法：由一个系统助手让整台 Mac 的系统时区跟随 VPN 出口，并在 VPN 断开或出口变化时冻结你指定的应用。在那之前，请按“环境检查”的建议手动设置系统时区（见[工作方式与边界](#工作方式与边界)）。

## 安装

要求：Apple 芯片的 Mac，macOS 15 或更新。打开“终端”，粘贴这一行：

```bash
curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.2.1/install.sh | bash
```

装好之后 ZoneCloak 的窗口会自己打开。以后从“应用程序”文件夹打开它（或用聚焦搜索 ZoneCloak），或者点菜单栏里的图标。

脚本只下载与自己同版本的压缩包并核对内置的 SHA-256，核对代码签名与包标识，然后装到 `/Applications/ZoneCloak.app`（不可写时装到 `~/Applications`）。想先看再跑的话，把脚本下载下来读一遍再执行；信任模型见[下文](#信任模型)。

**不要从发布页下载压缩包后直接双击。** 应用没有经过 Apple 公证，这样打开会被系统拦下，而且会在一个临时位置运行，登录时启动和自检都不可靠。窗口顶部会在这种情况下提示你。

已经装过 0.1.0 或 0.2.0 的话，直接运行上面的命令即可：旧版本会被请求正常退出，新版本应答之后才删除旧包，时区和规则保留，中途失败会把旧版本放回去。以后的更新同理。

卸载（先还原工具对外做过的每一处改动，再删除应用和它的状态目录）：

```bash
curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.2.1/uninstall.sh | bash
```

## 装好之后

窗口左边是五页：

- **概览**：总开关、目标时区和本机时区，以及现在需要你处理的事，每件事旁边就是处理它的按钮（例如“Chrome 待重启 [重启]”）。
- **应用**：从列表里添加要管理的应用（浏览器排在最前；列表里没有的点“其他…”）。每个应用可以选“跟随目标时区”“保持真实时区”或“固定为其他时区…”，以及它在 ZoneCloak 之外被启动时是“只提示”还是“自动重启一次”。没在运行的应用，它那一行有“以该时区启动”。
- **时区**：按城市搜（中文或英文都行，比如“东京”“Tokyo”），点一下就是目标时区。
- **自检**：上半页是“环境检查”（见[下文](#环境检查说明)）；下半页是原来的自检：点“运行自检”，看这台 Mac 上时区是否真的生效。两份报告都只写结论，不含时区名、城市、IP、用户名和路径，可以直接贴出来；“拷贝报告”放进剪贴板的内容只留在这台 Mac 上，60 秒后自动清除（期间你又拷贝了别的就不动）。
- **设置**：登录时启动、全部还原、版本、退出。

第一次用，“概览”里有一份“开始使用”清单：选时区、添加应用、开启登录时启动、运行一次自检。选好时区并添加了第一个应用之后，清单就不再显示：登录时启动改在“概览”的“需要处理”里（或“设置”页）开启，自检到“自检”页运行。

**带着目标时区的，是由 ZoneCloak 启动或重启的应用。** 从程序坞、链接等别处启动的受管应用先以真实时区运行，窗口和菜单栏图标会把它标出来（“待重启”）：点“重启”，ZoneCloak 请它正常退出，退出后以目标时区重开。重启前会先问你，因为隐私窗口、未提交的表单、进行中的下载和通话可能丢失。想让这一步自动发生，把该应用的第二个选项改成“自动重启一次”。

总开关关着的时候，规则不生效：ZoneCloak 不会自己启动或重启任何应用，现在启动的应用都用真实时区，“应用”页会写明这一点。之前带上了时区、现在还在运行的应用旁边有“重启”，点了它就以真实时区重开。

关掉窗口不会退出 ZoneCloak：它留在菜单栏里继续工作。窗口开着时 Dock 里有它的图标，关窗后图标消失。要真正退出，用“设置”页或菜单里的“退出”。

### 菜单栏图标

| 样子 | 含义 |
|---|---|
| 图标 | 一切正常 |
| 图标 + `!` | 有需要处理的事（有应用待重启，或没有开启登录时启动）。打开窗口的“概览”页就能看到 |
| 图标 + `…` | 正在自检 |
| 图标变淡 | 总开关关着 |

点图标出来的菜单里有每个应用的状态和最常用的几个动作；“打开 ZoneCloak…”打开窗口。

### 自检说明

自检只启动工具自带的探针。勾选“同时检查已安装的浏览器”时，还会给 Chrome、Edge、Firefox 各开一个临时实例（独立的临时配置，和你正开着的浏览器互不相干）；Safari 没有这种机制，只在它没在运行时才测。每个实例看完验证页就被请求退出，从不强制——Safari 偶尔不理会这个请求（在 macOS 27.0.1 上见过），报告里会写明它“留在运行”，你自己关掉即可。

勾选“同时检查会话变量”会把一个测试时区（`TZ` 与 `__XPC_TZ` 两个变量）放进登录会话几秒钟再撤销，这几秒里你自己启动的应用会带上测试时区，重启该应用即恢复。这个改动和工具对外的其他改动一样先记账再执行：工具若恰好在这几秒里被强制退出，这两个变量会在它下次启动、执行“全部还原”或卸载时被收回。

### 环境检查说明

“环境检查”只读，不需要管理员权限，也不向外发出任何请求。它看的是这台 Mac 让其他应用看到的东西：

| 项目 | 怎么看 |
|---|---|
| VPN | 去往互联网的流量走哪块网卡（只问路由表，不发包），以及系统代理；系统代理指向本机时，从系统的套接字列表看那个端口有没有程序在监听（列表读不到时在本机回环地址上试连一下，连接不出这台 Mac） |
| IPv6 | IPv6 流量走哪块网卡；不是隧道的网卡上有没有运营商分配的公网 IPv6 地址（任何应用不联网就能读到它）。只有 IPv6 的网络不会被建议关掉 IPv6 |
| DNS | 系统的 DNS 查询经哪块网卡出去：网络自动下发的 DNS 会被系统绑在 Wi‑Fi 或以太网上（TUN 的路由管不到），手动填写的才按路由走；是不是客户端的假 IP 地址 |
| 系统时区 | 是不是 ZoneCloak 的目标时区 |
| 所选城市 | 系统偏好里记下的城市在不在应用应当看到的时区里（选了目标时区就跟目标时区比）；应用不需要授权就能读到这个城市和它的经纬度 |
| 定位服务、自动设定时区 | 开着还是关着；自动设定时区的开关存在只有管理员才能读的地方，读不到就如实说（旧位置的记录实测与实际设置不符，不采用） |
| 电脑名称 | 名称和本地主机名里像不像有人名 |
| SIP | 开着还是关着（0.3.0 的设计需要知道） |

它看不到的：客户端在规则模式下让哪些连接直连（需要保护时请用全局模式）；路由器替这台 Mac 做的代理；以“网络扩展”透明代理方式接管流量的客户端。结论分“正常 / 说明 / 注意 / 问题”四档，“注意”和“问题”下面写着怎么改。命令行版本是 `zonecloak environment`（加 `--json` 输出给脚本用的格式）。

## 工作方式与边界

- **0.2 版的局限（0.3.0 会换做法）。** 时区是在启动那一刻交给单个应用的，所以：从程序坞、访达、链接或登录时打开的应用先用系统时区；ZoneCloak 没在运行时没有任何保护，也没有“锁”；应用能读到自己进程里的时区变量，与系统时区一比就知道被改过。在 0.3.0 之前，最稳妥的做法是把系统时区手动设成 VPN 所在地（系统设置 > 通用 > 日期与时间，关掉自动设定时区，把“最近的城市”改成 VPN 所在地的城市），并关掉定位服务——“环境检查”会逐项核对。
- **只在进程出生时生效。** 已经在运行的进程改不了，只能重启一次；工具只发“正常退出”的请求，从不强杀，应用不肯退出就等你自己退出后再重开。
- **只在工具运行时有效。** 工具没运行时启动的应用是真实时区。建议打开“登录时启动”（“设置”页）。你若在系统设置里把它从登录项移除，工具不会自己加回去；“设置”页显示的是系统的实际状态：开关是关的，点一下即可重新注册；开关还开着并写着“登录项还需要批准”，就点旁边的“打开系统设置”去允许（移除之后系统报告的是哪一种，没有实测）。登录时启动的 ZoneCloak 按设计只出现在菜单栏，不弹出窗口（真实的登录在 CI 里测不到；窗口万一出现，关掉即可，工具照常留在菜单栏）。
- **想撤回工具对系统做过的改动，用“全部还原”（“设置”页）**：登录项被收回，总开关关闭；时区和规则保留。想从头开始就卸载重装，或者删掉状态目录：正在运行的工具会在几秒内发现，收回登录项后自行退出，下次打开时是空白设置。
- **工具之外的冷启动**（点 Dock、点链接、登录时恢复）先以真实时区运行，随后被提示，或按“自动重启一次”的规则被重启一次（实测 5–13 秒内完成）。触发冷启动的那个链接：Chrome 重开后还在；Edge 有时在、有时不在（实测约一半的运行里保留）；Firefox 与 Safari 需要再点一次。这几秒里页面看到的是真实时区；要避免这段窗口，从 ZoneCloak 启动应用（应用没在运行时，它那一行有“以该时区启动”）。应用若不理会退出请求（Safari 在 macOS 27.0.1 上偶尔如此），工具不会强制它，状态停在“等待退出”：你自己退出它之后，工具把它以目标时区重开。
- **重启后的窗口**：Chrome 与 Edge 会恢复上次的窗口和标签页；Firefox 与 Safari 在默认设置下不会，可以在它们的“历史记录”菜单里恢复上次的会话。
- **未列入规则的应用永远不会被自动重启。**
- 不伪造定位，不改 IP，不是反取证工具：刻意检查的本机应用仍然能看出端倪（环境变量本身、`/etc/localtime`、IP、语言）。
- 不需要 root，不关闭 SIP，不修改任何应用的文件，不联网（0.2.x 没有任何联网功能，环境检查也不向外发出任何请求；“设置”页的“打开发布页”只是让浏览器打开一个网址）。

## 实测范围

由 GitHub Actions 在托管的 Mac 上验证，结果公开在 [`ci-results` 分支](https://github.com/wangyuang-checkmate/zonecloak/tree/ci-results)，结论记在[设计说明](docs/DESIGN.md)里。

| 系统 | 状态 |
|---|---|
| macOS 15.8、26.7、27.0.1 | 每次完整运行都跑（发布所用的提交必须是一次完整运行；平时的提交按 `ci/plan.json` 的模式，可能只跑其中一部分）：原生应用（libc、Foundation）、WKWebView、Chrome 158、Edge 158、Firefox 160、Safari 27 的首个脚本、主线程、各类 Worker、跨源 iframe 全部跟随目标时区。安装、原位更新、三种情形的卸载（之后不留文件、偏好设置和进程）也在这三个系统上用发布的脚本实跑。Electron 应用（主进程和渲染进程）单独实测过一次，结果相同，不在完整运行的范围里 |
| 更高的版本（含 27.3） | CI 没有对应的机器，以你 Mac 上的自检为准 |

托管的 Mac 关闭了系统完整性保护（SIP），而真实的 Mac 通常是开启的。两者的差别主要在“能否读回其他进程的环境”，工具对此有独立的路径（它记得自己启动过谁），但这条路径只在测试里用强制开关演练过。所以请先跑一次自检。窗口本身也在这三个系统上验证：五页各以中文和英文画一遍，深色外观每页一张；选时区、添加和修改规则、重启应用、总开关、自检并拷贝报告、全部还原、退出这几条流程由脚本按控件执行，并以工具随后的实际状态判定（不只看窗口上的文字）。脚本走的是与点击相同的那段代码，但没有真的移动鼠标；最近几次运行的截图公开在结果分支里。

环境检查也在这三个系统上每次完整运行都跑一遍：托管的 Mac 上没有 VPN，所以验证的是“没有隧道”时的结论、报告里没有时区名、地址和电脑名称，以及系统的套接字列表能看到 root 开的监听端口；接了 VPN 的各种情况只能在你的 Mac 上看。

在高于 CI 实测最高版本的系统上，“自动重启一次”先按“只提示”执行，直到你用 ZoneCloak 里的“重启”按钮把该应用干净地重启过一次；应用那一行会写明这一点。

## 与 GeoSpoof 的关系

[GeoSpoof](https://github.com/GeoSpoof/geospoof) 是一个浏览器扩展，在页面里覆盖时区、定位与 WebRTC。ZoneCloak 不是它的替代品，两者作用在不同的层面，可以一起用：

- ZoneCloak 管浏览器之外的应用，以及页面里扩展够不到的位置（标签页的第一批脚本、部分 Worker）：进程时区从一开始就是目标时区。
- 定位伪装、按站点规则、WebRTC 开关仍然用扩展。
- 两层的时区请保持一致（同一个城市）。在 ZoneCloak 管理的浏览器里，扩展的“站点排除”对时区不再起作用：被排除的站点读到的是进程时区。

本项目与 GeoSpoof 没有关联，没有使用它的代码；以上对比只依据它公开的说明，未做同机对测。

## 信任模型

- 安装命令从本仓库的 Release 下载；压缩包由 GitHub Actions 从对应的提交构建，带构建来源证明。脚本内置的 SHA-256 只能发现下载损坏，不能防篡改；想核实来源，把压缩包下载下来后执行：

  ```bash
  gh attestation verify ZoneCloak-0.2.1-x27.zip --repo wangyuang-checkmate/zonecloak
  ```
- 应用是 ad-hoc 签名、未公证的。用 `curl` 安装的文件不带隔离属性，所以不会经过 Gatekeeper 的检查；信任来自这个仓库和它的构建记录。
- 工具的状态在 `~/Library/Application Support/ZoneCloak/`（仅本人可读写）。它对外的改动只有两样：登录项，以及自检时放进登录会话几秒钟的时区变量。两样都先记录在案再执行，可用“全部还原”撤回。卸载之后，系统的“登录项”列表里可能还留着一条已停用的 ZoneCloak 记录，那是系统自己的账本，可以在“系统设置 > 通用 > 登录项”里删掉。
- 如果你是先把 App 拖进了废纸篓再想起卸载，卸载脚本没有办法替一个已经不在的 App 注销登录项，它会提示你到同一个地方手动移除。

## 文档

- [设计说明](docs/DESIGN.md)：机制、引擎规则、已核实的事实及来源、实验结果与待裁决的问题。
- [CI 约定](ci/README.md)：构建与实验是怎么在 GitHub Actions 上跑的。

## 附录：命令行

窗口能做的事，命令行都能做，适合写脚本。它不改你的 `PATH`，入口就是包里的可执行文件，下文简写为 `zonecloak`：

```bash
/Applications/ZoneCloak.app/Contents/MacOS/zonecloak version
```

```bash
zonecloak zone 东京                             # 目标时区：地名，或 Asia/Tokyo 这样的标识
zonecloak rule set chrome                       # 让 Chrome 跟随目标时区（默认只提示，不自动重启）
zonecloak open chrome                           # 以目标时区启动它
zonecloak status                                # 每个受管应用的状态
zonecloak relaunch chrome                       # 请它正常退出，退出后以目标时区重开
zonecloak doctor --session --browsers           # 自检，报告打印在终端里
zonecloak environment                           # 环境检查，只写结论
zonecloak show                                  # 打开窗口
```

| 命令 | 作用 |
|---|---|
| `rule set <应用> follow\|real\|<时区> [--auto\|--ask]` | 跟随目标时区 / 保持真实时区 / 固定某个时区。`--auto`：应用在工具之外冷启动时，自动请它退出并以目标时区重开一次；`--ask`（默认）：只提示 |
| `rule remove <应用>` | 不再管理该应用 |
| `open <应用> [网址…] [--restart]` | 启动应用，或把网址交给已在正确时区运行的实例；应用正以错误时区运行时拒绝，加 `--restart` 则先重启 |
| `relaunch <应用>` / `relaunch --all` | 重启一个 / 全部待重启的应用 |
| `cancel <应用>` / `resume <应用>` | 取消等待中的重启 / 解除“已暂停” |
| `enable` / `disable` | 总开关 |
| `autostart on\|off` | 登录时启动 |
| `status [--json]` | 状态 |
| `environment [--json]` | 环境检查：只读，不联网，报告只写结论 |
| `show [overview\|apps\|zone\|check\|settings]` | 打开窗口，并停在指定的那一页 |
| `restore` | 全部还原：关闭总开关、撤销登录项，列出仍带着目标时区运行的应用 |
| `quit` | 退出工具（先把进行中的重启做完） |

应用可以用简称（`chrome`、`edge`、`firefox`、`safari`）、包标识（`com.example.app`）或应用的路径（`/Applications/Example.app`）指定。不带参数运行 `zonecloak` 可以看到完整的用法说明。

## English summary

ZoneCloak is a macOS menu bar app that gives the apps you choose a time zone at launch. A process
takes its time zone from its environment when it starts, so the tool starts (or restarts) the app
and hands it the zone; nothing is patched inside pages or apps, and no code is injected. Version
0.2.1 is a prerelease with an icon and a full window: choose the target zone, add apps, see what
each one runs with, restart those that need it, run the self-check and copy its report, all
without a terminal. New in 0.2.1 is a read-only environment check (no administrator rights, no
network requests) of what the Mac shows other apps around the VPN: whether traffic, IPv6 and DNS
go through the tunnel, the system zone, the stored city, Location Services, automatic time zone and
the computer name, with conclusions only in its report. Version 0.2 has two inherent limits: only
apps started by ZoneCloak get the zone, and an app can tell that its zone was changed; 0.3.0 moves
to a system helper that makes the system zone follow the VPN exit and freezes chosen apps when the
VPN drops. The window and the reports are in Chinese or English, following the system
language. Everything can also be done from the command line (`zonecloak zone Asia/Tokyo`,
`zonecloak rule set com.google.Chrome follow`, `zonecloak open com.google.Chrome`,
`zonecloak status`, `zonecloak doctor --session --browsers`, `zonecloak environment`, `zonecloak restore`). It is verified
on hosted runners with macOS 15.8, 26.7 and 27.0.1 for native apps, WKWebView, Chrome, Edge,
Firefox, Safari and Electron; newer systems rely on the built-in self-check. Requirements: Apple
silicon, macOS 15 or later.
See [docs/DESIGN.md](docs/DESIGN.md) (in Chinese) for the design and the list of verified facts.

## 许可证

[MIT](LICENSE)
