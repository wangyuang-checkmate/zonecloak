# ZoneCloak

ZoneCloak 让整台 Mac 的系统时区跟随 VPN 出口。新打开的 App，以及绝大多数正在运行的 App（连已经打开的网页在内），当场就看到 VPN 出口所在的时区；少数只在启动时读一次时区的 App 要重新打开一次，窗口会把受保护的 App 里的这些列出来。VPN 断开、VPN 出口还没有确认，或者 VPN 出口换了地区时，它先把你指定的 App 暂停（停住它们的进程：不退出、不丢数据，它们自己的进程也不再发出任何请求），确认之后再恢复运行。围绕 VPN 出口，它还逐项检查、加固这台 Mac 让其他 App 看到的东西：定位服务、系统存储的城市、电脑名称、绕开隧道的 IPv6 和 DNS 等；做不到的如实列出。

> **当前版本：0.4.7（预发布）。** 0.4.7 修复了手动退出时后台代理自动重启、内核扩展提示不准确的问题，并让安装器先验证下载压缩包的 GitHub 构建来源。0.4.0 起 ZoneCloak 自己更新（见“自动更新”）：装着 0.4.0 到 0.4.6 的话，0.4.7 会自己装上，不用做任何事。0.4.6 的可选隐私加固和已知限制见下文“0.4.6 的隐私加固”；从 0.3.x 或更早的版本更新，仍要粘贴一次下面的安装命令。
>
> 0.3 换了做法。0.2 版在启动时把时区交给单个 App：只有经 ZoneCloak 启动的 App 带着目标时区，App 自己也能看出时区被改过。0.3 起由 ZoneCloak 助手（以 root 运行）直接设定系统时区：无论 App 怎么打开，读到的都是同一个系统时区，进程里没有任何时区变量。改系统时区需要管理员权限，所以安装时会用 `sudo` 询问一次密码。
>
> 托管在 CI 上的 Mac 都关闭了系统完整性保护（SIP），真实的 Mac 通常开着。装好之后打开“隐私检查”页（打开时会自动运行一次）：“助手诊断”显示 SIP 开没开、助手在这台 Mac 上读得到什么。改时区和各项隐私加固成没成，要看助手第一次去做之后“概览”页的状态；做不到的事窗口会写明，并让受保护的 App 保持暂停，而不是假装一切正常。

## 需要什么

- Apple 芯片的 Mac，macOS 15 或更新。
- 手动安装或更新时需要 GitHub CLI（`gh`），用于验证安装包是否由本仓库的正式发布流程构建。推荐用 Homebrew 安装：`brew install gh`。安装器找不到 `gh` 或来源验证失败时，会在改动系统前停止。
- 一个管理员账户。一台 Mac 上只有安装它的那个账户能用，也只暂停这个账户的 App。安装和卸载要管理员密码；在窗口里，只有削弱或改写保护的操作才需要管理员密码（移除 App、关闭保护、手动设定时区、恢复跟随 VPN 出口、启用一项新的隐私加固、暂时放行隧道外断网、重置 Chrome 记着的国家），添加 App、打开保护、重试隐私加固和安装更新都不需要。
- **Mullvad**（官方 App，连接着）：直接可用，不需要改任何设置。建议在 Mullvad 里打开 Lockdown 模式（它的断网保护）。被你放进 Mullvad 分流排除名单的受保护的 App 会绕开 VPN，窗口会指出来。
- 或者一个开着 **TUN** 的 VPN 客户端：Clash Verge Rev、ClashX Meta、Clash Party、FlClash、Clash Nyanpasu、Hiddify、Surge、Stash 这类。需要保护时请用**全局模式**：规则模式下哪些连接直连，ZoneCloak 看不到，所以客户端不是全局模式时，受保护的 App 会被暂停。只开了系统代理、没有 TUN 时也一样。系统 DNS 也要走进隧道：用客户端“设置系统 DNS”一类的选项，或手动填写；网络自动分配的 DNS 会被系统绑定在无线局域网或以太网上，那样受保护的 App 会一直暂停，窗口会说明（“让 DNS 经过 VPN”）。
- 不需要你填写任何东西。ZoneCloak 自己认出正在运行的客户端，找到它的只读控制接口（本地套接字、客户端自己的配置文件、常用端口），只读它的模式、TUN、节点和连接，从不改客户端的设置。读不到控制接口的客户端（v2rayN、sing-box、Loon、Quantumult X、Shadowrocket）开着 TUN 也能用，只是窗口里会写明哪些看不到；读不到控制接口时，ZoneCloak 看不出客户端是不是全局模式，也就不会因此暂停 App，请自己确认客户端在全局模式；VPN 出口和你原来所在的时区相同时，没有客户端的连接列表就无法确认（见下文）。

## 安装

打开“终端”，粘贴这一行（不要加 `sudo`：安装器以你自己的身份运行，需要时自己调用 `sudo`）：

```bash
curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.4.7/install.sh | bash
```

安装器会做这些事（想先看再跑，就把脚本下载下来读一遍；用 `bash install.sh --dry-run` 运行，它只列出要做的事，不做任何改动）：

1. 下载与自己同版本的压缩包，校验脚本里写死的 SHA-256，再用 `gh` 验证它确实来自本仓库 `main` 分支的 GitHub Actions 发布工作流；任一检查失败都不会安装。
2. 经 `sudo`（询问一次密码），在只有 root 能写的目录里再校验一遍（SHA-256、代码签名、加固运行时、没有例外授权），然后：
   - 安装 ZoneCloak 助手 `/Library/PrivilegedHelperTools/dev.lumen.helper`，由 `/Library/LaunchDaemons/dev.lumen.helper.plist` 开机即运行；它的数据在 `/Library/Application Support/dev.lumen.helper`，只有 root 能读写；
   - 登记授权规则 `dev.lumen.helper.manage`：更改保护时需要管理员密码，每次都问，不缓存；
   - 把 App 放到 `/Applications/ZoneCloak.app`，归 root 所有，你账户里的程序改不了它的内容；助手只认安装时登记的这一份（按代码散列），就算有程序把它整个换掉（macOS 26、27 上管理员账户做得到），换上来的那一份也指挥不了助手。
3. 让 ZoneCloak 以你的身份在后台运行（后台项目 `~/Library/LaunchAgents/dev.lumen.agent.plist`），然后打开它的窗口。

**装好之后，助手马上做下文“隐私加固”里的那些事**：关闭定位服务（“查找”随之无法定位这台 Mac）、删除系统存储的城市、把电脑名称改成机型名、让 `ipconfig` 不显示无线局域网名称，条件满足时在无线局域网和以太网上关闭 IPv6；VPN 出口确认之后，ZoneCloak 再让地区格式跟随 VPN 出口所在的国家或地区。这些在窗口里不能单独关掉，关闭保护也不会改回；卸载时改回（例外见下文“隐私加固”）。

“系统设置 > 通用 > 登录项与扩展”的“允许在后台”里会多出两项：ZoneCloak 和 ZoneCloak 助手（可能显示为 dev.lumen.helper，开发者未知）。两项都要保持打开：关掉助手，时区就不再跟随 VPN 出口，受保护的 App 由 ZoneCloak 自己暂停着，窗口提醒“允许 ZoneCloak 在后台运行”。ZoneCloak 那一项关掉时，窗口同样提醒“允许 ZoneCloak 在后台运行”，并给出“打开登录项与扩展”按钮；你打开它之后，ZoneCloak 自己让 launchd 加载它的后台项目并把位置让给它，提醒随之消失（它从不替你打开开关）。开关开着而后台项目没在运行时，提醒的是“注销后重新登录”：先注销再登录，仍在就重新运行安装命令。后台项目的文件不见了时，提醒的是“后台项目缺失”：`/Applications` 里由安装器装的那一份点“恢复”即可放回，其他情况给出安装命令。

**从 0.3.x 更新**：运行同一条命令，设置和受保护的 App 都保留。这是最后一次需要粘贴命令：0.3.x 里没有更新器，0.4.0 起新版本由 ZoneCloak 自己装（见“自动更新”）。

**从 0.2.x 更新**：运行同一条命令。
- 0.2 规则里跟随目标时区或固定了某个时区的 App 交给助手保护（0.3 起整台 Mac 只有一个时区，固定的时区不再保留）；“保持真实时区”的 App、VPN 客户端、装在“应用程序”文件夹之外的 App 不受保护。这些变化在“概览”里逐条列出。
- 更新之后保护是开着的，哪怕 0.2 是关着的：迁移过来的 App 在 VPN 不满足条件（没开 TUN、不是全局模式……）时马上就会被暂停。
- 0.2 的“登录时启动”关闭，改由上面的后台项目运行；0.2 留在登录会话里的时区变量清掉；0.2 启动的、还带着时区变量在运行的受保护的 App，会被标出来建议重新打开。
- 安装器如果说旧版本移不开（macOS 的“App 管理”不让“终端”动它）：把 `/Applications/ZoneCloak.app` 拖进废纸篓（从 0.2.x 更新时先从菜单栏图标退出 ZoneCloak；0.3 的那一份由安装器停掉），然后再运行一次。0.2 规则里的 App 照样交给助手。

**不要从发布页下载压缩包后直接双击。** App 是 ad-hoc 签名、没有经过 Apple 公证的，这样打开会被系统拦下；而且没有助手，它不能改时区，也不能暂停 App。这样打开的一份会在窗口里写明“ZoneCloak 尚未安装”，给出安装命令和“打开终端”按钮；装好之前它不动这台 Mac 上的任何设置（不接管 0.2 的设置，不删除系统存储的城市，也不暂停 App）；装好之后它自己退出，由装好的 ZoneCloak 打开窗口，不用先手动退出它。

卸载（“设置”页的“卸载 ZoneCloak…”也显示这条命令）：

```bash
curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.4.7/uninstall.sh | bash
```

卸载器先请助手把它改过的东西逐一改回原样（各项隐私加固，然后系统时区；受保护的 App 在这期间暂停着，之后恢复运行），再删除助手、它的数据、授权规则、App、后台项目和状态目录。有哪一项没能改回，卸载器就什么都不删，并说明是哪一项；这时能改回的（通常包括系统时区）都已改回，保护也已关闭。查看之后可以重新运行，或加 `--force` 照样删除（那一项保持现状），经管道运行时写成 `curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.4.7/uninstall.sh | bash -s -- --force`。加 `--dry-run` 只列出要做的事。

请直接用上面的命令卸载，不要先把 App 拖进废纸篓：那样助手还在运行，ZoneCloak 却不再向它报告，受保护的 App 会一直暂停着；之后再运行卸载命令，ZoneCloak 在你自己账户里改过的地区格式也没法自动改回，要到“系统设置 > 通用 > 语言与地区”里自己改。

## 装好之后

窗口是“系统设置”的样式：左边的边栏有五页（概览、App、时区、隐私检查、设置），右边是分组的列表，只用系统的颜色。要你回答的问题用系统自己的提示框；做完一件事的结果显示在页面顶部。较细的内部信息收在“详细信息”和 ⓘ 按钮后面。窗口里的时间跟随窗口的语言（中文用 24 小时制）。

- **概览**：最上面是一个状态标题，每种状态一个：“已受保护”（旁边是 VPN 出口所在城市的时钟）、“已受保护 · 1 项待处理”、“受保护的 App 已暂停”、“保护已关闭”、“正在连接助手…”，或者“ZoneCloak 尚未安装”这类问题；有一件事最该先做时，标题里带着那一个按钮。要你处理的事列在“待处理”里，每件旁边是处理它的按钮或在系统设置里去哪里改；“允许 ZoneCloak 在后台运行”这一件直接写在状态标题里。边栏的“概览”旁标着件数。下面是“连接”：VPN 出口、VPN 客户端、时区；“详细信息”里是状态（例如“已确认”）、依据、运行模式和 TUN、DNS 模式（Fake-IP 或真实 IP）、时区 ID。最后一行是“隐私加固 · 已启用 5 项（共 6 项）”这样的摘要，点开看每一项做到了哪一步。
- **App**：受保护的 App，最多 32 个，每行写着它的状态（运行中、未打开，或者“仍在使用旧时区”和“重新打开”按钮），旁边的 ⓘ 里是“同时暂停由它打开的程序”开关和说明，还有一句提醒：有“本地网络”权限的 App 可以绕开 VPN 向路由器问出公网 IP，ZoneCloak 读不到它有没有这项权限，可在“系统设置”>“隐私与安全性”>“本地网络”里关掉。列表下方的 + 打开“添加 App”面板：可以搜索，浏览器排在最前，也可以一次勾选多个，或点“选择其他 App…”；选中一行再点 − 移除它（需要管理员密码）。每个 App 只能有一份在列表里（用“选择其他 App…”选中同一 App 的另一份副本时，窗口会说明受保护的是哪一份、这一份不受保护）。只能保护“应用程序”文件夹、你自己的“应用程序”文件夹和 Apple 自带的 App，访达、程序坞、系统设置、ZoneCloak 自己和已知的 VPN 客户端不能加进来。暂停的是这个 App 自己的进程，和归属于它的进程：Safari 的网页进程、App 自己启动的程序都算在内。系统自带的程序（`/usr`（含 `/usr/local`）、`/bin`、`/sbin`、`/Library/Apple` 下的，比如 shell、`curl`、`ssh`、`ping`）永远不暂停，哪怕是受保护的 App 启动的。“同时暂停由它打开的程序”关着时，暂停 App 本身、系统算作它一部分的进程（通常已包括它启动的程序，例如在终端里运行的工具），以及它启动的、认不出来路的程序；打开时，系统没说明归属的、它启动的程序也一并暂停。一般用不着。打开不需要密码，关掉需要管理员密码（算放松保护）。
- **时区**：“当前”写着助手设定的时区和设定方式（自动（跟随 VPN 出口）、手动，或已暂停跟随）。在“手动设定”里搜索城市或时区，可以手动指定一个时区（需要管理员密码）：那之后系统时区不再跟随 VPN 出口，点“恢复跟随…”回到自动；受保护的 App 仍然要等 ZoneCloak 经 VPN 测到的 VPN 出口通过助手的确认之后才运行（VPN 出口落在这台 Mac 原来的时区里时，还要客户端表明检测经过了节点）。
- **隐私检查**：三部分。“泄漏检测”（只读，看这台 Mac 让 App 和网站看到了什么；其中“这台 Mac 实际在哪里”一组看这台 Mac 自己透露的所在地：附近无线局域网的国家码、机器的销售地区、macOS 自己推算的所在国家，与 VPN 出口的国家比；网关的 MAC 地址能不能读到；本地网络（DHCP）给的是路由器自己的地址，还是运营商的 DNS 或域名；App 能不能向路由器问出公网地址；无线局域网用的是不是真实硬件地址；App 能读到已存网络的名字还是只能看到个数（旁边有“忘记网络…”）；以及“查找”里的位置可能来自 iPhone 的固定说明）；“助手诊断”（由 ZoneCloak 助手只读地查看 SIP、系统的时区列表、谁在回答 DNS、Preboot 卷里的时区副本、定位服务和“自动设定时区”读不读得到、ZoneCloak 的签名）；以及“无法隐藏的痕迹”。打开这一页时前两项会自动运行（10 分钟内已有结果则不重跑），“开始检查”“运行诊断”用来重新运行。每一项标着正常、提示、留意、问题或未知，正常的几项收在一行里。泄漏检测的报告只写结论，不含时区名、城市、IP、用户名和路径，可以直接贴出来；“拷贝报告”放进剪贴板的内容只留在这台 Mac 上，60 秒后自动清除。
- **设置**：“保护”里是保护的总开关“VPN 出口未确认时暂停 App”（关闭需要管理员密码）、“发送通知”和“时区变化后自动重新打开 App”；“地区格式”；“软件更新”（有新版本时：自动安装 / 通知我 / 不检查，以及“立即检查”）；“外观”（跟随系统、浅色、深色）；“关于”（版本、“关于 ZoneCloak”、“查看发布页”）；最下面是“卸载 ZoneCloak…”和“退出 ZoneCloak…”。

第一次打开时，“概览”把装着的浏览器、聊天和 AI App 列出来并预先勾好，点“保护 7 个 App”这样的按钮即可一次加进来。

通知（可在“设置”里关掉“发送通知”）：受保护的 App 暂停了（附原因和能做的一步）、恢复运行、有 App 需要重新打开、更新的结果。时区换了以后，只在启动时读一次时区的受保护的 App（Electron、Java、Go 一类）在它离开最前面一分钟后自动正常退出并重新打开，不强制结束（可在“设置”里关掉“时区变化后自动重新打开 App”）。因 VPN 出口换地区太频繁而暂停跟随时，一小时后自己恢复跟随（一天内反复发生时等待时间加倍，最长八小时）。

关掉窗口不会停止保护。“退出 ZoneCloak”会先请求管理员关闭保护，再停止本次登录中的后台代理，因此不会几秒后自动重开；下次登录仍会启动。保护关闭后，受保护的 App 会继续连接网络。已保存的隐私加固选择会保留，仅在保护开启时生效的项目会停用；卸载 ZoneCloak 可还原其余系统设置。

菜单栏图标和 App 图标是同一幅画：黑色的西装、白衬衫的 V 和一条细黑领带。平常是原图；有待处理的事时右下角多一个小点；受保护的 App 暂停时领带换成两条暂停竖线，旁边写着“已暂停”；正在连接助手、即将恢复运行或保护已关闭时图标变淡。点开的菜单第一行是状态（例如“已受保护”“已暂停”“保护已关闭”）；有要处理的事时，下面列出处理它们的项（最多三项，例如“打开 TUN 模式…”，更多的写“还有 N 项待处理…”）；然后在能用时是“立即检查”和“关闭保护…”（“立即检查”只在能检查时出现；点了之后这一项变成灰色的“正在检查…”，检查完发一条通知说 VPN 出口是否已确认；窗口在最前面时不发通知，结果看“概览”里“VPN 出口”一行）（保护关着时是“打开保护”）；再下面是“打开 ZoneCloak”“设置…”（⌘,）“关于 ZoneCloak”和“退出 ZoneCloak”（⌘Q）。菜单里不写时区。

“关于 ZoneCloak”窗口写着版本、许可证、隐私说明和项目网站。“检查更新…”在 App 菜单（“ZoneCloak”菜单）里，也就是“设置 > 软件更新”里的“立即检查”。

## 自动更新

- **检查**：每天一次（带最多一小时的随机偏移），ZoneCloak 启动时也查一次。只访问 GitHub（读 `updates` 分支上的 `stable.json`，从发布页下载），不带任何标识。自动检查和下载只在去往互联网的路由全部走隧道、并且系统的 DNS 也经过 VPN 时进行（0.4.1 起：DNS 被系统绑定在无线局域网上时，GitHub 的域名会交给运营商解析）；本机回环地址上的 DNS 服务器只在助手没有报告 DNS 问题时才算经过 VPN。不满足时点“立即检查”或“安装”会先问你并说明原因，因为 GitHub 或你的运营商会看到这次检查。
- **谁下载、谁验证**：下载由你账户里的 ZoneCloak 做，下载到的东西不被信任。助手（root，不联网）把压缩包和它的构建来源证明拷进只有 root 能读的暂存目录，在本机校验：证明必须是本仓库的发布流程（`.github/workflows/ci.yml`，`main` 分支，GitHub 托管的 runner）签发的 Sigstore 证明，证书链、签名、透明日志的记录都要对得上，证明里的 SHA-256 必须等于这个压缩包的；包里的 App 签名要完整，版本必须是正式版、而且比现在装着的新。所以更新不需要密码：能装上的只有本仓库已经发布的、更新的版本。
- **怎么装**：助手让 launchd 以 root 运行一次**新版本包里**的更新脚本：替换助手和 App、起新的助手并确认它在运行、重新打开 ZoneCloak。已经暂停的 App 在新旧助手交接时保持暂停。“自动安装”挑空闲的时候做（没有受保护的 App 在运行，或者你两分钟没有操作），装完通知一句。
- **装不上时**：退回原来的版本并说明，同一个压缩包七天内不再重试。只有“来历已证明、本机替换失败”时才给出终端里的安装命令；来历没通过时只说“此更新与已发布的版本不符，未安装”，不给任何命令。
- **如实说明**：开着 SIP 的 Mac 上，macOS 的“App 管理”可能不让更新脚本替换 `/Applications/ZoneCloak.app`（CI 上测不到：托管的 Mac 关着 SIP）。被拦下时自动退回原版本，改用安装命令更新即可。Sigstore 的根证书或日志格式变了的话，已装的版本会拒绝更新（宁可不装），这时也用安装命令。

## 它怎么做

- **VPN 出口**。只有本机路由确认流量走隧道、并且读得到的客户端说是全局模式时（读不到客户端时只看路由），ZoneCloak 才经 VPN 测一次出口 IP：大约每 90 秒一次（前后浮动 30 秒），网络变化或唤醒后等 10 秒再测；每次请求发出之前，还要再确认一次去往互联网的路由走的是隧道。出口 IP 变了，要在 2.5 秒后再看到一次，再由两家地理定位服务给出一致的时区才采用；两家不一致、或其中一家出错或没有回答时问第三家（它因为限流正被搁置时也问，只要它没拒绝过这个出口 IP，或者你点了“立即检查”）；先问的两家都没有回答时不再问第三家，免得白白把出口 IP 告诉它。仍然没有两家一致，这个出口 IP 一小时内不再查询，受保护的 App 暂停着，窗口建议换一个节点，换好之后可以点“立即检查”。读得到客户端时，还从它的连接列表里查看这次检测走的是哪条链：走了直连，这次检测作废，VPN 出口判为直连，出口 IP 不再告诉任何人。出口 IP 只留在内存里。
- **系统时区**。没有管理员密码时，ZoneCloak 只能把测得的 VPN 出口提交给助手，不能指定时区。助手不接受落在这台 Mac 原来时区里的 VPN 出口，除非客户端的连接列表显示这次检测经过了节点（VPN 出口和你原来的时区相同、又读不到客户端时，就无法确认，受保护的 App 暂停着，窗口会建议“换用其他地区的节点”）；检测是直连出去的，VPN 出口判为直连，受保护的 App 也暂停着。接受之后，它先暂停受保护的 App，经系统的 `systemsetup` 改系统时区（不行时直接改 `/etc/localtime`），确认后再恢复运行。之后别的程序再改系统时区，它先暂停再改回；10 分钟里改回过两次还被改，就先不改回（受保护的 App 暂停着），等离上一次改回满 10 分钟（或者 VPN 出口换了地区、管理员做了更改）再改回一次，免得和系统来回拉锯。VPN 出口在两个地区之间来回跳（10 分钟内两次测得的地区不同），受保护的 App 暂停到 VPN 出口稳定为止；一小时里换了不止一次地区，就暂停跟随，受保护的 App 暂停着，直到一小时后自动恢复跟随，或你在窗口里点“恢复跟随…”（需要管理员密码）。
- **暂停**。下面任何一条成立，受保护的 App 就被暂停（SIGSTOP），全部消失 3 秒后再恢复运行（SIGCONT）：没有网络；没有隧道；只有系统代理、系统代理是自动配置的（PAC），或者系统代理指向的端口没有程序在监听；看不出流量走哪块网卡；IPv6 或 DNS 走在隧道外，或者看不出走哪里；客户端说它不是全局模式、全局组的尽头是直连，或者 TUN 关着（系统代理指向一个关着 TUN 的客户端、流量由另一个 VPN 承载时也算：打开它的 TUN，或者关掉指向它的系统代理）；VPN 出口还没有确认、是直连、不稳定或已暂停跟随；系统时区与 VPN 出口不符或正在改；定位服务开着或读不到，或者“自动设定时区”在定位服务开着（或读不到）时打开着或读不到；ZoneCloak 没有按时报告，或者向助手报告的不是安装时登记的那一份；这台 Mac 正要睡眠，或者醒来之后还没有确认 VPN 出口。客户端内核一停，受保护的 App 在 1 秒内全部暂停（CI 实测 0.40–0.83 秒）；暂停期间新打开的受保护的 App 一出现就被暂停。
- **Mullvad**：ZoneCloak 读 Mullvad 自带的命令行（`mullvad status -j`，只读；只运行 root 拥有的那一份，用固定的参数和空的环境）。连接着、去往互联网的路由走它的隧道网卡时，Mullvad 守护进程在本机回答的 DNS 算作经过 VPN（断开时不算：Mullvad 断开时也占着本机的 DNS 端口）。VPN 出口落在你原来的时区时，Mullvad 自己报告的出口 IP 与这次测到的一致，就算这次检测经过了节点。Mullvad 未连接时报告的是这台 Mac 的真实地址：ZoneCloak 不记录、不显示，也不拿它当证据。没连接时窗口给出连接 Mullvad 的按钮；Mullvad 没登录或处在阻断状态时有专门的建议。
- **DNS 由这台 Mac 上的程序回答时**（客户端在 127.0.0.1 这类地址上回答 DNS）：只有它对一个随机的名字给出客户端的假 IP（fake-ip），才算 DNS 走客户端。ZoneCloak 直接向这个本机的 DNS 服务器提问（一个 UDP 查询，不出这台 Mac；0.4.1 起从不经系统解析器问，别的 DNS 服务器只在每一台的路由都走隧道时才问，否则这次不问，所以 VPN 断开时这个随机名字不会出现在运营商那里），每分钟问一次，网络变化或唤醒之后马上再问、约两秒后再问一次；在那之前的回答作废，问到之前算“看不出走哪里”，助手也只认在当前这组 DNS 服务器下问到的回答。回答的是真实地址，窗口会请你在客户端里打开 fake-ip 模式，或者在“系统设置 > 网络”里手动填一个公共 DNS 服务器，由客户端的 TUN 把它劫持到隧道里。
- **网络变化和唤醒之后**：读得到客户端、它仍是全局模式、TUN 开着、节点没变时，30 秒内先按客户端的说法当作已确认，同时在后台重新测；读不到客户端时，要等重新测完。
- **注销、重启和关机**：从系统开始注销、重启或关机起（最多 3 分钟），受保护的 App 不暂停，好让它们正常退出；这期间 ZoneCloak 不测 VPN 出口，助手也不接受新的 VPN 出口。注销被取消时系统不发通知：受保护的 App 要等这 3 分钟期满，或你切换用户再回到这个会话时，才再暂停。
- **隐私加固**（卸载时改回；助手改的，原值记在只有 root 能读的记录里）：
  - 关闭定位服务（“查找”随之无法定位这台 Mac）。助手按这台 Mac 的硬件 UUID 改 locationd 的设置，再让 launchd 重新启动 locationd（`launchctl kickstart -k` 自 macOS 14.4 起对它不起作用）；没能让 locationd 重读时把写入撤回，这一项显示“无法启用”，下次启动再试（0.3.0 写了文件而没生效的，更新后只补一次重新启动 locationd）；开着 SIP 的 Mac 上能不能关掉，以你的 Mac 上“概览”和“隐私检查”的结果为准。助手关不掉时，窗口会请你到“系统设置 > 隐私与安全性 > 定位服务”里关掉，在那之前受保护的 App 暂停着；你自己重新打开定位服务，受保护的 App 也会被暂停，助手下次启动时（比如重启 Mac 后）会再把它关掉。
  - 删除系统存储的城市（“所选城市”及其经纬度，沙盒里的 App 不用授权也读得到）。所有用户共用的那一份由助手删除，卸载时改回；你自己账户里的那一份由 ZoneCloak 删除，不留副本（它写着你原来的城市和坐标），卸载后 macOS 会在你下次设定时区时重新写入。之后每次改时区都再看一遍；共用的那一份每分钟看一次，你账户里的那一份每 10 分钟看一次。
  - 电脑名称、本地主机名和主机名改成机型名。原来没有设主机名的，也设上（否则内核里的主机名可能取自 DHCP 或运营商的反查名），卸载时再去掉；你后来自己改过的不动。0.4.6 起同时管 Windows 网络名（NetBIOS）和文件共享的描述（见“0.4.6 的隐私加固”）。
  - 不让 `ipconfig` 的详细模式说出无线局域网的名称。
  - 无线局域网或以太网上有运营商分配的公网 IPv6、而网络又有 IPv4 时，关掉这些网卡的 IPv6（之后新出现的网卡，比如扩展坞的以太网，也一样）；到了没有 IPv4 的网络，马上改回。网络没有给 Mac 分配公网 IPv6 时无事可做：“概览”打开时跑一次只读的泄漏检测，确认之后这一行显示“暂不需要”。0.4.6 起，网络发来 IPv6 路由器通告时也关掉（见“0.4.6 的隐私加固”）[需核实：CI 上没有实测到]。
  - 地区格式跟随 VPN 出口所在的国家或地区（数字和日期的格式、单位、每周第一天随 macOS 的地区设定变化；你单独改过的单位或每周第一天保持不变），界面语言不变。“首选语言”里每一项的地区也随之改成 VPN 出口所在的国家或地区（0.4.1）：只换地区，语言和书写系统保留，例如“简体中文（中国）”变成“简体中文（日本）”；地区隐含另一种书写系统时把原来的写明（“中文（香港）”变成“繁体中文（日本）”）。只影响之后打开的 App。这一项由 ZoneCloak 在你自己的账户里改，原值记在它的状态文件里（见“信任模型”）。
  - 系统 DNS 跟随 VPN（0.4.4，可选，默认关；在“概览”>“隐私加固”里开启，开启和关闭都需要管理员密码）：只要 VPN 承载全部流量、并在这台 Mac 上应答 DNS 查询，助手把各个网络服务的 DNS 设成经过 VPN 的地址，DNS 查询不再发给本地网络（运营商）的服务器。改之前先把每个服务原来的设置记进只有 root 能读的记录并存盘，存不了就不改；VPN 不再承载全部流量、关掉这一项、关闭保护、助手停止或卸载时，立即改回原来的设置，期间你自己改过的设置不覆盖、也不改回。写上去后 15 秒内看不出它在应答，就改回原样，等网络或客户端变化后再试。开启后“无法隐藏的痕迹”里多一项：连接网络时 Mac 仍会向本地网络申请地址。生效期间切换网络位置时不做新的修改，回到原来的位置再改回；生效期间给网络服务改名或删掉它，这一项会停在“等待 VPN”，改名后的服务保留着当时的 DNS，要你把名字改回来或手动设置。
  - 阻止 App 向路由器查询公网地址（0.4.5，新装默认开；从 0.4.4 更新上来的 Mac 在“待处理”里点“开启…”）：任何 App 都能绕开 VPN、用 NAT-PMP、PCP 或 UPnP 向路由器问出你的真实公网地址。助手用 pf 的独立锚点（`com.apple/250.ZoneCloak`，不改 `/etc/pf.conf`）挡住物理网卡上发往这三个端口的数据报，并取得一个 pf 启用令牌；关闭或卸载时清空锚点、交还令牌。pf 的主规则集不再引用这个锚点时（`/etc/pf.conf` 被改过），这一项不算生效，并说明原因。代价：开启期间 App 无法通过 UPnP 发现局域网里的电视、音箱、媒体服务器和部分打印机，需要端口映射的游戏和下载工具也会受影响。
  - 使用中性的时间服务器（0.4.5，同上）：系统的网络时间服务器是地区性的（Apple 的地区服务器、国家或大洲的 pool、国家顶级域、一国的服务商）时改成 `time.apple.com`；原来的 `/etc/ntp.conf` 整个记下，关闭或卸载时逐字节写回（你后来改过的不动）。
  - 不让 `ipconfig` 说出无线局域网名称的那一项，0.4.5 起同时写 `HideWiFiInfo`，把隐去固定下来（原值记下，三方还原）。
  - 隐藏本地网络下发的信息（0.4.5，可选，默认关）：把主物理网络服务从 DHCP 固定为同样的手动设置（地址、掩码、路由器），App 就读不到网络下发的 DNS 和域名；DNS 用路由器（它能应答时），否则用网络给的服务器，你自己设的 DNS 不碰。写之前先记账存盘；写后 10 秒内路由器不应答就改回、并且在换网络之前不再试。换了网络（路由器不见了或换了、链路断开超过 10 秒）立即改回自动获取；租约过半前改回自动获取一次、拿到新租约再固定；关闭、关闭保护、助手停止、全部还原、卸载时都改回。网络下发的原始数据只有在路由器上改才能根除。
  - Mac 的地区跟随 VPN（0.4.5，可选，默认关）：App 能从 I/O 注册表读到这台 Mac 的销售地区（如 `CH/A`）。开启后，助手把 App 自带的内核扩展装进 `/Library/Extensions` 并载入，由它把销售地区改成 VPN 出口所在国家的地区；关闭、全部还原、卸载时写回原值并卸下扩展。只在关闭了 SIP 的 Mac 上可用，第一次还要在“系统设置”>“隐私与安全性”里允许并重新启动（安全策略不允许第三方内核扩展时，窗口里有在“启动安全性实用工具”里放宽的步骤）。
- **需要重新打开的 App**。实测原生 App、Chrome、Firefox、Safari 当场跟随系统时区，连已经打开的网页也会跟着变。Electron App 的主进程、用 Java 和 Go 写的 App 可能只在启动时读一次时区（尚未实测）；在 ZoneCloak 第一次设定时区之前就在运行的 App，也看到了那一次变化。这些受保护的 App 在“App”页标为“仍在使用旧时区”，“概览”的“待处理”里建议重新打开一次。

## 0.4.6 的隐私加固

0.4.6 先在 CI 的 Mac 上（macOS 15.8、26.7、27.0.1）逐项探路。隧道外断网和浏览器的 WebRTC 策略在 CI 上实测有效；保护开启时关闭无线局域网是退而求其次的办法，CI 的 Mac 没有无线局域网，效果只能在你的 Mac 上确认。三项新的隐私加固都是**可选的，默认关**，新装和更新上来的一样；**从旧版本更新上来的 Mac 不会自动打开它们**。它们不在“概览”的“待处理”里（那里的“有新的隐私加固可用”仍只针对 0.4.5 的几项），要用时在“概览”>“隐私加固”里各自的那一行打开，打开需要管理员密码；关掉、全部还原、卸载时改回原样（隧道外断网和关闭无线局域网在关闭保护时也撤销；浏览器的 WebRTC 策略不随保护开关变化，保护关着时仍写着），你中途自己改过的不动。

- **隧道外断网**：隧道开着时，macOS 自己的服务（DNS、NetBIOS）和把连接绑在物理网卡上的 App 仍会从无线局域网或以太网直接出去（探路实测）。开启后，隧道承载全部流量时，助手用 pf 的另一个独立锚点（`com.apple/251.ZoneCloakTunnel`，不改 `/etc/pf.conf`，与 0.4.5 的锚点互不相干）丢掉物理网卡上除了发往 VPN 服务器、DHCP 和 IPv6 邻居发现以外的所有包；隧道一断、关闭保护、助手停止时立即撤销；助手意外退出（崩溃）时规则留在锚点里，直到 launchd 再次启动助手、它第一次查看时清空。
  - **代价**：开着期间，局域网打印、投屏、AirDrop 以外的本地服务、走物理网卡的 DNS 都不通。连需要网页登录的网络（酒店、机场）时，点“暂时放行 5 分钟”（需要管理员密码），时间到了自动恢复。
  - **条件**：要先让系统 DNS 走隧道（打开“系统 DNS 跟随 VPN”或客户端的 DNS 劫持），否则这一项一直等着。助手从路由表里找客户端为 VPN 服务器加的那条路由，找到之前不断网（否则隧道本身也会断）；基于 Network Extension 的 VPN 没有这条路由，这一项会一直写着“等待找到 VPN 服务器的地址”。Mullvad 的锁定模式已经在做同样的事，这时窗口会说明。
  - **保险**：每次加上规则后，ZoneCloak 要在 90 秒内经隧道确认一次 VPN 出口，确认不了就撤销，10 分钟内不再试；连续 3 次确认不了，这一项显示“无法启用”（关掉再打开会重新试）。助手卡住 2 分钟时，独立的看门狗清空规则。
- **保护开启时关闭无线局域网**：附近无线局域网信号里的国家码改不了（见“藏不住的东西”）；开启后，保护开着时助手关掉无线局域网，关闭保护或这一项时恢复原来的状态。**代价**：没有无线局域网。只在有线网络连着时才能开启；关掉之后有线网络断了，无线局域网仍关着（自己打开就又暴露了国家码），要用无线局域网请先关掉这一项。关机或重启时不打开它 [需核实：助手在关机时能否读到“正在关机”；读不到时，关机时会把无线局域网的电源改回，开机后几秒内再关掉]。效果只能在你的 Mac 上确认：CI 的 Mac 没有无线局域网。
- **浏览器的 WebRTC 不绕过 VPN**：开启后，助手以你的身份给装着的 Chrome 和 Firefox 写入 WebRTC 策略（Chrome 的 `WebRtcIPHandling` 设为 `disable_non_proxied_udp`；Firefox 的 `Preferences` 策略），网页通话不再绕过 VPN 透露这台 Mac 和本地网络的地址；原值记在只有 root 能读的记录里，关掉时逐项改回，Firefox 策略里别人加的条目不动。重新打开浏览器后生效。**代价**：浏览器会显示“由你的单位管理”；部分视频通话会改走 TCP 或连不上。Edge 没有测过，不碰。
- **重置 Chrome 记着的国家**（一次性操作）：Chrome 记着它上次看到的出口国家，网站可能据此判断你在哪里。“泄漏检测”发现它与 VPN 出口不一致时给出“重置 Chrome 记着的国家…”（需要管理员密码，先退出 Chrome）：助手把原值记下再删掉，Chrome 下次连着 VPN 打开时重新判断。全部还原和卸载时，只在 Chrome 还没有重新写入时放回原值。
- **原有的两项改了**：“在无线局域网和以太网上关闭 IPv6”在网络发来 IPv6 路由器通告时也生效（通告里的 DNS 和搜索域任何 App 都读得到，关掉 IPv6 之后就读不到了）[需核实：CI 上没有发通告的路由器，放宽后的生效没有实测到]；“通用的电脑名称”同时把 Windows 网络名（NetBIOS）和文件共享的描述改成机型名，原值先记下，卸载时改回（macOS 会让这两项自己跟着电脑名称变，助手等它变完再写）。从已改过名称的旧版本更新上来的 Mac，这两项原来的值已经不可知，助手不记、也从不删除它们。
- **“泄漏检测”的新行**（只读，只写结论）：IPv6 路由器通告里的 DNS；连上无线局域网时 macOS 可能绕开 VPN 的网络探测（说明）；网络位置、VPN 配置或代理自动配置地址里像地名或人名的名字；打印机的名字和位置说明；你自己添加的根证书；局域网里别的设备经 Bonjour 广播的名字（建议不要给受保护的 App“本地网络”权限）；浏览器记着的国家与 VPN 出口是否一致。
- **助手停止时**：隧道外断网的规则每次都撤销。被 `launchctl bootout` 停掉时（比如手动装回 0.4.5），无线局域网的电源和浏览器策略也改回，下次 0.4.6 的助手启动时几秒内重新生效；关机、重启和更新到 0.4.6 或更新的版本时只撤销隧道外断网 [需核实：助手在关机时能否读到“正在关机”；读不到时，关机时无线局域网的电源和浏览器策略也改回，开机后几秒内重新生效]。Windows 网络名、文件共享描述和 Chrome 的重置不在停止时改回（理由与限制见“藏不住的东西”和[设计说明](docs/DESIGN.md)第 18 节）。
- **助手的程序不在时卸载**：助手每次存好记录，都在旁边留一份卸载器读得懂的清单（`undo-0.4.6.txt`）。加 `--force` 卸载时，卸载器照它清空隧道外断网的锚点、恢复无线局域网的电源和文件共享的两项、删掉原来没有的 Chrome 策略；Firefox 的两项策略、原来有值的 Chrome 策略和 Chrome 记着的国家只列出来，要你手动改回（记录的副本里有原值）。

## 藏不住的东西

能如实承诺的是：和 VPN 出口一致，逐项检查，告诉你哪些藏不住。“隐私检查”页的“无法隐藏的痕迹”按这台 Mac 的实际情况列出其中几项：装着 ZoneCloak 助手、系统日志里较早条目的 UTC 偏移（这两项总会列出），时区设置的修改时间（ZoneCloak 设过时区之后），Preboot 卷里过时的时区副本；此外还可能列出被删除的城市记录又出现了、这台 Mac 上关不掉定位服务、某个受保护的 App 的网页内容暂停不到。下面其余几条在每台 Mac 上都成立：

- **掉线的那一瞬间**：从 VPN 断开到 ZoneCloak 发现（实测不到一秒），正在运行的 App 可能已经经物理网卡连了出去。这个窗口只有客户端自己的断网保护（kill switch、严格路由）能关掉，请在客户端里打开它。
- **系统自带的程序**：受保护的 App 启动的系统程序（`/usr`、`/bin`、`/sbin`、`/Library/Apple` 下的，比如受保护的“终端”里运行的 shell、`curl`、`ssh`）不会被暂停。来自别处的程序（例如 Homebrew 或 Xcode 命令行工具里的 `git`）会随受保护的 App 一起暂停。
- **系统替 App 做的事**：受保护的 App 交给系统服务去做的网络工作（例如后台下载、上传，iCloud 同步）由系统进程完成，暂停期间照常进行。
- **受保护的 App 的网页内容**：读不到某个受保护的 App 的资源 coalition 时，分辨不出它的网页进程，这些进程不会随它暂停；出现这种情况时，“隐私检查”页会列出。
- **时区变化本身**：正在运行的 App 能收到“时区变了”的通知，所以换地区时先暂停受保护的 App。`/etc/localtime` 的修改时间告诉 App 时区最近一次是什么时候变的；系统日志里较早的条目保留着原来的 UTC 偏移，卸载后新条目又是真实的偏移。
- **Preboot 卷里的时区副本**：在开着 SIP 的 Mac 上，助手改不了它。
- **ZoneCloak 和它的助手本身**：任何 App 都能看到装着 ZoneCloak 助手（它的后台项目和进程），也能看到你在用 VPN（隧道网卡、代理设置）。
- **绕开隧道的连接**：把连接绑定到物理网卡的 App（例如通话类 App 收集 WebRTC 候选地址时），TUN 拦不住；只有客户端的断网保护，或可选的“隧道外断网”能拦（浏览器的网页通话另有可选的“浏览器的 WebRTC 不绕过 VPN”）。App 向路由器询问公网 IP（NAT-PMP、PCP、UPnP）也拦不住，建议在路由器上关掉这些功能。
- **Apple 用来判断地区的东西**：Apple 账户与 App Store 的地区、这台 Mac 出厂时的销售地区、附近无线局域网信号里的国家码。三样都不经过 VPN 和定位服务，开着 SIP 时任何第三方软件都改不了（销售地区在关闭 SIP 后可以改，见上）；“Apple 功能在你所在地区不可用”这类提示多半来自它们（Apple 没有公开用哪一样）。ZoneCloak 能做的是在“隐私检查”的“泄漏检测”里读出能读到的几样，并告诉你哪一样与 VPN 出口的国家不一致（只写结论，不写国家）：Apple 账户地区只能你自己在 Apple 账户里改；无线局域网的国家码可以关掉无线局域网、改用有线网络避开（0.4.6 的可选“保护开启时关闭无线局域网”在保护开着时替你关掉）；机器的销售地区在关闭了 SIP 的 Mac 上可以用可选的“Mac 的地区跟随 VPN”改（开着 SIP 时改不了）。
- **地图、天气、“查找”里的位置**：定位服务真的关掉时，这台 Mac 上的 App 拿不到位置；“查找”里“我”的位置常常是 iPhone 报上去的，要在 iPhone 上关掉“共享我的位置”，或把位置共享设成另一台设备。网关的 MAC 地址、DHCP 给的运营商 DNS 与域名、存过的无线局域网名称，任何 App 都读得到，也只能在“泄漏检测”里看到提示。
- **系统的强制门户探测**：连上无线局域网时，macOS 会向 Apple 发一次探测（captive.apple.com），用来判断这个网络要不要网页登录；它可能绕开 VPN、直接从无线局域网出去 [需核实：CI 上看不到这次探测，请按下面的步骤在你的 Mac 上检查]。CI 的 Mac 只有以太网，在那里不论怎么设置都看不到这次探测，所以证实不了关掉它的办法有效，0.4.6 不改它。要避开它：用有线网络，或开启“保护开启时关闭无线局域网”。你可以在自己的 Mac 上检查（这是你的检查，只看不改）：连着无线局域网、隧道开着时，
  1. 在“终端”里运行 `networksetup -listallhardwareports`，记下“Wi‑Fi”下面的 Device（通常是 `en0`）；
  2. 运行下面这行（把 `en0` 换成上一步的名字），它只抓包、不改任何设置：

     ```bash
     sudo tcpdump -n -l -A -i en0 'udp port 53 or tcp port 80' | grep -i --line-buffered captive
     ```
  3. 在菜单栏里关掉无线局域网再打开，让 Mac 重新加入网络；
  4. 有输出，说明探测或它的 DNS 查询从无线局域网网卡直接出去了，没有经过 VPN；按 Control-C 结束。输出里有地址，不要贴到公开的地方。没有输出不能证明没有探测 [需核实：探测在你的系统上走不走 HTTP、经不经系统 DNS]。
- **DHCP 租约文件**：`/var/db/dhcpclient/leases/` 里有路由器的地址和硬件地址，但只有 root 能读，App（带不带沙盒都一样）读不到，无事可做。普通用户能用 `ipconfig getpacket` 读到网络下发的内容，0.4.5 的“隐藏本地网络下发的信息”已经覆盖。
- **附近无线局域网信号里的国家码（802.11d）**：改不了（开着 SIP 时任何第三方软件都改不了，关着 SIP 也没有试过）。只有关掉无线局域网才藏得住：可选的“保护开启时关闭无线局域网”。
- **路由器的硬件地址**：任何 App 都能从 ARP 表读到网关（路由器）的硬件地址；它可能被公开的无线局域网定位库查到 [推断]。这台 Mac 上改不了；真正的办法在网络结构上：把 VPN 放在一台单独的路由器上（或在前面再加一台旅行路由器）。
- **这台 Mac 的习惯**：输入法、键盘布局、已安装的字体、Siri 的语言，以及崩溃报告里的 UTC 偏移，都可能透露你来自哪里。
- **降级之后**：用 0.4.5 的安装命令装回 0.4.5 时，助手先把无线局域网的电源和浏览器策略改回、撤销隧道外断网；但 Chrome 记着的国家不会因此放回（Chrome 下次启动本来也会重新写入），Windows 网络名和文件共享描述保持通用名的形式（电脑名称这时仍是通用名，只放回这两项反而透露是谁的 Mac）。之后 0.4.5 自己改回名称时，macOS 会按改回的名称重新生成这两项，你原来在这两项里手动设过的值就没了。要完整地回到 0.4.5，请先用 0.4.6 的卸载命令卸载，再安装。
- **其他**：浏览器的语言（地区会跟着 VPN 出口，但 WebKit 不管地区怎么写都把简体中文报成 `zh-CN`）、App Store 的地区、硬件序列号、用户名。浏览器建议每个 VPN 出口用一个单独的配置。另一个 macOS 用户里运行的 App 不受 ZoneCloak 保护。

ZoneCloak 不伪造定位，不改 IP，不是反取证工具。

## 实测范围

由 GitHub Actions 在托管的 Mac 上验证，结果公开在 [`ci-results` 分支](https://github.com/wangyuang-checkmate/zonecloak/tree/ci-results)，结论记在[设计说明](docs/DESIGN.md)里。

| 系统 | 状态 |
|---|---|
| macOS 15.8、26.7、27.0.1 | 每次完整运行都跑一遍端到端：先装已发布的 0.4.4 并设好受保护的 App，再把本次构建的安装脚本像 README 那样经管道交给 bash 来更新（发布的就是这一份，压缩包由本地提供）；受保护的 App 在助手的记录里原样保留；在同一台 Mac 上起两个 mihomo 内核（一个当节点、直接出网，一个是开 TUN、全局模式经这个节点的客户端内核，假 IP DNS），并把系统 DNS 手动指到隧道里，VPN 出口经节点确认后系统时区跟过去；助手诊断的结果出现在“隐私检查”页；客户端内核停止后受保护的 App（一个测试用的 App 和 Safari，含它的网页进程）在 1 秒内全部暂停，暂停期间新打开的受保护的 App 一出现就被暂停，内核回来、VPN 出口重新确认后恢复运行；换节点时先暂停、确认后恢复运行；用测试钩子模拟注销（与系统的注销通知走同一段代码，没有真的注销）：恢复运行，会话继续后再暂停；管理员授权规则用测试程序实测（给对密码放行，没有密码或密码错误都拒绝，授权不被缓存；在窗口里点按钮、输入管理员密码的整条流程只能真实点击，CI 上没有跑）；最后以管道方式运行本次构建的卸载脚本：系统时区改回原样（其他账户读得到），助手、规则、App、后台项目都不留。窗口的五页以中文和英文各画一遍，泄漏检测在没有 VPN 的托管 Mac 上逐项判定。**更新**：用 runner 上现做的测试信任根（只有 root 能启用，窗口里亮红字），把同一份构建打成更高版本的包，经一个本机的“GitHub”替身走完检查、下载、助手校验、替换、新版本应答，受保护的 App 全程暂停；反例逐一被拒：篡改的包、另一个构件的证明、拿新版本的名字装旧版本或开发版、只坏一个签名（信封的密钥、信封内容、证书的签发者）、暂存时的符号链接和硬链接、重定向到名单外的主机；新助手起不来时退回原版本；已发布的 0.4.4 用它自己的更新器装上本次构建，手动再打开一次也没有后台项目缺失的提醒，新的后台项目由 launchd 拉起、没有登录项与扩展的提醒。**登录项与扩展**：关掉后台项目再手动打开 App 时出现提醒，只把开关打开后两分钟内 launchd 的后台项目接手、提醒消失。**隧道外不探测**：DNS 指向隧道外时抓包 75 秒，没有一条探测查询。**主机名与首选语言**：隐私加固后主机名是通用名、首选语言的地区换成 VPN 出口所在的国家（内置浏览器报告的语言随之改变），卸载后都回到原样。用 App 内置的校验器（只认正式信任）校验已发布的 0.3.1 压缩包和 GitHub 为它签发的真实证明。**Mullvad**：用官方安装包装上 Mullvad，检查识别、守护进程的归属、未连接和阻断状态下的暂停与建议、未连接时它的 DNS 不算经过 VPN。**本地网络（0.4.5）**：从 0.4.4 更新上来时新的加固一个都没被打开、“概览”出现“有新的隐私加固可用”；打开后物理网卡上抓不到发往路由器的 NAT-PMP、PCP、SSDP，关闭后三种都在、pf 回到原样；两行、第二行是地区服务器的 `/etc/ntp.conf` 被换成中性服务器，关闭后逐字节写回；固定租约开启后 DHCP 选项从系统里消失、仍能上网，续租、助手被停止后拉起、关闭后都回到原样；HideWiFiInfo 开、关、再开；内核扩展已打包，载入要用户批准（托管的 Mac 上没人点“允许”，只记录这一点）。**隐私加固（0.4.6，下面的结果来自 macOS 27.0.1 的运行）**：WebRTC 策略以用户身份写入 Chrome 和 Firefox，关掉后回到之前；Chrome 关着时重置它记着的国家，三个键没了、其余不变；隧道外断网加上后 pf 多一个引用，物理网卡上发往别处的包被丢弃、发往节点的放行，暂时放行和隧道断开时都撤销，没有确认的一次约 90 秒后撤销并进入等待期；没有无线局域网的 Mac 上“关闭无线局域网”一直等着、什么都不改；Windows 网络名和文件共享描述随通用名称变，助手被 bootout 时保持不变，重新拉起后其余各项重新生效；macOS 15、26 上的结果和卸载时这两项的最终结果以发布前的完整矩阵为准。发布之后，另在 macOS 27 上按 README 的原样命令全新安装（核对阻止路由器查询已生效、中性时间服务器已开启）和卸载一次 |
| 更高的版本（含 27.3） | CI 没有对应的机器，以你 Mac 上的实际情况为准 |

Mullvad 连接着的状态没有在 CI 上测过（没有账号）。连接着仍有不对的地方时，“隐私检查”页“泄漏检测”的“拷贝报告”里有一段不含隐私的 Mullvad 诊断。

托管的 Mac 关闭了 SIP，而真实的 Mac 通常开着。开着 SIP 时助手能不能改系统时区、能不能关掉定位服务、读不读得到“自动设定时区”的开关，只有你的 Mac 能回答：装好之后看“隐私检查”页和“概览”页。

## 与 GeoSpoof 的关系

[GeoSpoof](https://github.com/GeoSpoof/geospoof) 是一个浏览器扩展，在页面里覆盖时区、定位与 WebRTC。两者作用在不同的层面，可以一起用：

- 系统时区跟随出口之后，扩展的时区覆盖可以关掉：它变得多余，而且页面能查出“被覆盖过”的破绽。
- 定位伪装和 WebRTC 设置仍然用扩展；ZoneCloak 只是把定位服务整个关掉，浏览器要定位时就拿不到真实位置。

本项目与 GeoSpoof 没有关联，没有使用它的代码；以上只依据它公开的说明。

## 信任模型

- 安装命令从本仓库的 Release 下载。安装器用 `gh` 验证压缩包的 GitHub Actions 来源、签发工作流和 `main` 分支，再检查 SHA-256、代码签名和权限；GitHub CLI 缺失或验证失败时，不会进入系统修改阶段。SHA-256 本身只发现下载损坏，不能防篡改。手动验证当前发布的压缩包：

  ```bash
  gh attestation verify ZoneCloak-0.4.7-x27.zip --repo wangyuang-checkmate/zonecloak --cert-identity https://github.com/wangyuang-checkmate/zonecloak/.github/workflows/ci.yml@refs/heads/main
  ```
- 安装器脚本本身仍通过 Release 的 HTTPS 地址获取，脚本未单独做来源证明验证；构建证明验证针对压缩包。
- App 是 ad-hoc 签名、未公证的。用 `curl` 安装的文件不带隔离属性，所以不会经过 Gatekeeper 的检查；信任来自这个仓库和它的构建记录。
- ZoneCloak 助手以 root 运行，所以它的门窄：它只接受安装时登记的那一份 App（按代码散列）在你的账户里发来的请求；没有管理员密码时，ZoneCloak 只能提交测得的 VPN 出口，不能指定时区；削弱或改写保护的更改（移除受保护的 App、关闭保护、手动设定时区、恢复跟随）每次都需要管理员密码。例外是注销、重启或关机开始时：ZoneCloak 不用管理员密码就让助手暂时不暂停 App（每次最多 3 分钟），好让 App 正常退出，这期间助手也不接受新的 VPN 出口。
- 你原来的时区链接只记在助手只有 root 能读的记录里；ZoneCloak 的日志、窗口和命令行输出里都没有它，也没有任何形式的 IP。ZoneCloak 的状态文件 `~/Library/Application Support/ZoneCloak/agent.json`（只有你的账户能读，你账户里不在沙盒中的程序也读得到）记着它改之前的地区格式，卸载时用来改回：其中的地区就是你所在的国家。你自己账户里的“所选城市”删除时不留副本。
- 你账户里的程序改不了 App 的内容。更新有两条路：安装命令（`sudo`），或者助手验证过构建来源证明的自动更新（见上文）。自动更新的信任锚是本仓库 `main` 分支上的发布流程：能往 `main` 推送的人就能发布更新，所以请维护者的 GitHub 账号开着两步验证。没有吊销机制：换掉发布页上文件的人装不了假包、也降不了级，但能让更新失败。
- 自动更新的检查和下载不带任何标识，只在路由走隧道时自动进行；不走隧道时先问你。

## 文档

- [设计说明](docs/DESIGN.md)：机制、规则、经过查证的事实及来源、实验结果。
- [CI 约定](ci/README.md)：构建与实验是怎么在 GitHub Actions 上跑的。

## 附录：命令行

下表的命令只读；表后另有三条会改动东西的命令，都不需要管理员密码。命令行不改你的 `PATH`，入口就是包里的可执行文件，下文简写为 `zonecloak`：

```bash
/Applications/ZoneCloak.app/Contents/MacOS/zonecloak version
```

| 命令 | 作用 |
|---|---|
| `status [--json]` | 保护的状态 |
| `environment [--json]` | 泄漏检测：只读，不联网，报告只写结论 |
| `doctor` | 请助手运行一次只读的助手诊断，结果在窗口的“隐私检查”页 |
| `show [overview\|apps\|zone\|check\|settings]` | 打开窗口，并停在指定的那一页（概览、App、时区、隐私检查、设置） |
| `version` | 版本 |

| 会改动东西的命令 | 作用 |
|---|---|
| `restore` | 撤销 ZoneCloak 在你自己设置里的改动（地区格式，以及 0.2 留下的）；在 ZoneCloak 重新启动之前不再做这些改动。卸载器会用它 |
| `autostart off` | 移除 0.2 的登录项 |
| `quit` | 立即退出，不询问；后台项目几秒内会再启动它，重新测 VPN 出口期间受保护的 App 暂停着 |

需要管理员密码的更改，zonecloak 命令行做不了，请在窗口里点按钮。管理员也可以在“终端”里用 `sudo` 运行助手的维护命令：`sudo /Library/PrivilegedHelperTools/dev.lumen.helper admin set-enabled on|off`、`set-protected <App 路径>…`、`restore-all`（改回一切并关闭保护）；手动设定时区和恢复跟随只能在窗口里。助手没有在运行时（窗口说助手无响应、受保护的 App 已暂停），这些命令到不了 ZoneCloak 自己的暂停：请在“系统设置 > 通用 > 登录项与扩展”里重新允许 ZoneCloak 助手，或者运行卸载命令。0.2 的 `zone`、`rule`、`open`、`relaunch` 等命令已经取消，运行它们会告诉你用窗口。

## English summary

ZoneCloak makes the Mac's system time zone follow your VPN location, and pauses the apps you choose
(SIGSTOP: nothing quits, nothing is lost, their own processes send nothing more) whenever the VPN location is not verified:
the VPN dropped, TUN is off, the client is not in global mode, IPv6 or DNS go around the tunnel,
the exit IP has not been verified or changed region, the system time zone does not match, Location
Services are on, or ZoneCloak stopped reporting. A DNS server on the Mac itself (a client answering
on 127.0.0.1) counts as the client's only while it answers a random name with a fake-IP address;
ZoneCloak asks that server itself (one UDP question that never leaves the Mac) every minute, again
at once after a change of the network or a wake and once more two seconds later, and the helper
takes an answer only for the DNS servers it was asked under. ZoneCloak Helper (a root LaunchDaemon installed through
`sudo` by the install script) makes every system-wide change: it accepts an exit IP that ZoneCloak measured
only after its own checks (an exit in the Mac's original time zone only when the client shows the check
went through a node), sets the time zone through `systemsetup`, keeps the original of everything it
changes in a root-only record, applies the Privacy Fixes as soon as it is installed (Location Services
off, the stored city removed for every user, a generic computer name, the Wi‑Fi name hidden from ipconfig,
IPv6 off on Wi‑Fi and Ethernet while they hold a public IPv6 address and the network has IPv4; an
unset HostName set to the generic name and removed again on uninstall) and puts
it all back when uninstalled. From 0.4.5 two more fixes are on for a fresh install (an updated Mac is offered them once in Overview): a pf anchor of its own stops NAT-PMP, PCP and SSDP to the router on the physical interfaces, so no app can learn the real public address that way (UPnP discovery of TVs, speakers and printers stops while it is on), and a regional network time server is replaced by time.apple.com (/etc/ntp.conf put back byte for byte); the ipconfig fix also sets HideWiFiInfo. Two more are opt-in: keeping the DHCP lease as the same manual setup so apps cannot read the DNS servers and domain the network hands out, and, on a Mac with SIP off, a bundled kernel extension that makes the sales region the Mac reports follow the VPN location (it needs your approval in Privacy & Security and a restart). Another fix is opt-in (0.4.4, off by default, an administrator password to turn
on or off): System DNS follows the VPN. While the VPN carries all traffic and answers DNS on the Mac, the
helper points each network service's DNS at it, after saving the originals on disk (nothing is written if
they cannot be saved); it puts them back at once when the VPN stops carrying all traffic, when the fix or
protection is turned off, when the helper stops and on uninstall, leaving alone any value you set yourself. ZoneCloak itself changes settings of your own account: once the VPN
location is verified it sets your region format, and the region of each of your preferred languages
(language and script kept), to the VPN location's country, keeping the originals to put back on uninstall, and it removes the city stored in your own preferences without keeping a copy. ZoneCloak finds the VPN client by itself
(Clash family, Surge, Stash) and reads its control interface read-only; nothing has to be entered.
Adding apps, turning protection on and retrying a Privacy Fix need no password; removing apps,
turning protection off, setting a time zone by hand and resuming following the VPN location require an administrator password.
The fake-IP DNS probe is never sent through the system resolver, and to a server off the Mac only
while its route takes the tunnel; automatic update checks also wait for DNS through the tunnel.
The Login Items & Extensions advice follows launchd's background item as measured: once you allow ZoneCloak there, it
has launchd load its background item and hands over to it.
Mullvad works as it is: while it is connected and the route goes through its tunnel, its own DNS on
the Mac counts as the VPN's; the address it reports while disconnected is the Mac's own and is never
kept or shown. From 0.4.0 on ZoneCloak updates itself: it downloads from GitHub only while the
route goes through the tunnel (it asks otherwise), and the helper, which never goes online,
installs an archive only if its Sigstore provenance shows it was built by this repository's release
workflow on `main`, it is a release and it is newer; a failed swap is rolled back. Updating from 0.3.x
to 0.4.0 still takes the install command once.
The window follows the System Settings style: a sidebar with Overview, Apps, Time Zone, Privacy Check
and Settings, grouped lists and system colours only. Overview has one status header for each state (Protected,
with the clock of your VPN location; Protected · 1 Issue; Protected Apps Are Paused; Protection Is Off;
Connecting to Helper…; or a problem such as ZoneCloak Is Not Installed), what needs you is in one
Issues list under it, and the finer details are behind Details rows and ⓘ buttons. On Apps, + and −
under the list add apps (in the Add Apps sheet) and remove them (removing requires an administrator password).
Privacy Check has Leak Test, Helper Diagnostics and What ZoneCloak Can't Hide, each line marked Passed, Info,
Warning, Issue or Unknown. Leak Test also reads where the Mac itself says it is: the Wi‑Fi country code
of nearby access points, the Mac's sales region, the country macOS works out for itself, whether the router's hardware
address can be read, whether the network hands out more than the router's own address, whether apps can ask the router for the public address, whether Wi‑Fi uses the real hardware address, whether apps can read the saved Wi‑Fi names (Forget Networks… removes them, also on your other devices through iCloud Keychain), and a fixed note on
Find My. The App Store storefront is no longer compared: it is the Apple Account's, not where the Mac is. It writes conclusions only (for example "differs from the country of your VPN location"), never
the country. The Apple Account region, the sales region and the Wi‑Fi country code cannot be changed by any
third-party app while SIP is on (the sales region can with SIP off, see above); ZoneCloak says which of them differs and what you can do. Appearance
in Settings is System, Light or Dark. Questions are the system's own alerts, and outcomes appear at the top of the page.
The menu-bar menu shows the state, up to three Issues, then, when they can be used, Check Now and Turn Off
Protection… (or Turn On Protection), Open
ZoneCloak, Settings… (⌘,), About ZoneCloak and Quit ZoneCloak (⌘Q); it never names a time zone. Check for
Updates… is in the app menu and, as Check Now, in Settings > Software Update.
0.4.6 adds three opt-in fixes, off by default and never turned on by an update (turn each on from its own row in Overview > Privacy Fixes; the Issues list does not offer them): Block traffic outside the tunnel (a pf anchor of its own, com.apple/251.ZoneCloakTunnel, lets the physical interfaces send only to the VPN server, DHCP and IPv6 neighbor discovery while the tunnel carries all traffic; printing on your network, casting and DNS outside the tunnel stop; lifted at once when the tunnel goes, with Allow for 5 Minutes for sign-in pages, a 90-second confirmation through the tunnel after each apply, and a watchdog), Turn off Wi‑Fi while protected (only with a wired network; the Wi‑Fi country code cannot be changed otherwise), and Browsers' WebRTC stays in the VPN (Chrome and Firefox policies written as you; the browsers then say they are managed). Chrome's remembered country can be reset once while Chrome is closed. IPv6 is also turned off where the network sends IPv6 router advertisements, and the generic computer name now covers the NetBIOS name and the file sharing description. New Leak Test lines: router-advertised DNS, the captive probe, names that look like a place or a person, printers, root certificates someone added, Bonjour, and the country a browser remembers. Not done, because CI could not show it works: turning off macOS's captive-portal probe (README gives a check you can run on your own Mac). A stop by launchctl bootout (a downgrade) takes back Wi‑Fi power and the browser policies; the NetBIOS name, the file sharing description and Chrome's reset stay, as explained in docs/DESIGN.md section 18.
One account per Mac. A copy opened from the downloaded archive is not installed: its window says
so and shows the install command, changes nothing until it is installed, and then quits by itself so that the installed ZoneCloak takes over. Version 0.4.6 is a prerelease,
verified end to end on hosted runners with macOS 15.8, 26.7 and 27.0.1 (SIP off) with a real proxy
node and a TUN client core; on a Mac with SIP on, Privacy Check (Helper Diagnostics) and Overview say what works
there. Requirements: Apple silicon, macOS 15 or later, an administrator account. See
[docs/DESIGN.md](docs/DESIGN.md) (in Chinese) for the design and the list of verified facts.

## 作者与版权

ZoneCloak 由 **王宇昂（WANG Yu'ang）** 设计与开发，版权归作者所有：© 2026 WANG Yu'ang（王宇昂）。

本软件以 [MIT 许可证](LICENSE) 发布：你可以使用、修改和再分发，但须保留上面的版权声明和许可证全文；软件按“原样”提供，不附任何担保。图标也是代码的一部分（由源码绘制），同样以 MIT 许可证提供。作者的一项请求（不是许可证的附加条件）：再分发修改过的版本时，请换用别的名称和图标，免得与本项目混淆。随包附带的第三方声明见 [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt)（Unicode CLDR 的时区别名数据）。

Author and copyright: ZoneCloak is designed and developed by WANG Yu'ang (王宇昂), © 2026 WANG Yu'ang. It is released under the [MIT License](LICENSE); keep the copyright notice and the licence text with any copy. The icon is drawn by the source code and is under the same licence. As a request, not a condition of the licence: please give a modified redistribution another name and icon, so that it is not taken for this project. Third-party notices (Unicode CLDR time zone data) are in [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt).
