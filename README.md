# ZoneCloak

ZoneCloak 让整台 Mac 的系统时区跟随 VPN 出口。新打开的应用，以及绝大多数正在运行的应用（连已经打开的网页在内），当场就看到出口所在的时区；少数只在启动时读一次时区的程序要重启一次，窗口会把受保护应用里的这些列出来。VPN 断开、出口还没有核实，或者出口换了地区时，它先把你指定的应用冻结（暂停它们的进程：不退出、不丢数据，它们自己的进程也不再发出任何请求），核实无误后再让它们继续。围绕 VPN 出口，它还逐项检查、修复这台 Mac 让其他应用看到的东西：定位服务、系统记下的城市、电脑名称、绕开隧道的 IPv6 和 DNS 等；修不了的如实列出。

> **当前版本：0.4.2（预发布）。** 0.4.0 起 ZoneCloak 自己更新（见“自动更新”）：装着 0.4.0 或 0.4.1 的话，0.4.2 会自己装上，不用做任何事。0.4.2 是新外观（新图标、重新设计的窗口、“关于 ZoneCloak”），不再误报“后台任务不见了”（真不见了时点一下“恢复后台任务”即可），打开窗口时也不再弹出没有说明的本地网络提示（见发布说明）。从 0.3.x 或更早的版本更新，仍要粘贴一次下面的安装命令。
>
> 0.3 换了做法。0.2 版在启动时把时区交给单个应用：只有经 ZoneCloak 启动的应用带着目标时区，应用自己也能看出时区被改过。0.3 由一个系统助手直接设定系统时区：无论应用怎么打开，读到的都是同一个系统时区，进程里没有任何时区变量。改系统时区需要管理员权限，所以安装时会用 `sudo` 询问一次密码。
>
> 托管在 CI 上的 Mac 都关闭了系统完整性保护（SIP），真实的 Mac 通常开着。装好之后到“自检”页运行一次：它显示 SIP 开没开、系统助手在这台 Mac 上读得到什么。改时区和各项修复成没成，要看系统助手第一次去做之后“概览”页的状态；做不到的事窗口会写明，并把受保护的应用冻结着，而不是假装一切正常。

## 需要什么

- Apple 芯片的 Mac，macOS 15 或更新。
- 一个管理员账户。一台 Mac 上只有安装它的那个账户能用，也只冻结这个账户的应用。安装和卸载要管理员密码；在窗口里，只有削弱或改写保护的操作才要管理员批准（移除应用、关闭保护、手动设定或取消时区、重新跟随出口、新开一项修复），添加应用、打开保护、重试修复和安装更新都不再问。
- **Mullvad**（官方 App，连接着）：直接可用，不需要改任何设置。建议在 Mullvad 里打开 Lockdown 模式（它的断网保护）。被你放进 Mullvad 分流排除名单的受保护应用会绕开 VPN，窗口会指出来。
- 或者一个开着 **TUN** 的 VPN 客户端：Clash Verge Rev、ClashX Meta、Clash Party、FlClash、Clash Nyanpasu、Hiddify、Surge、Stash 这类。需要保护时请用**全局模式**：规则模式下哪些连接直连，ZoneCloak 看不到，所以客户端不是全局模式时，受保护的应用会被冻结。只开了系统代理、没有 TUN 时也一样。系统 DNS 也要走进隧道：用客户端“设置系统 DNS”一类的选项，或手动填写；网络自动下发的 DNS 会被系统绑在 Wi‑Fi 或以太网上，那样受保护的应用会一直冻结，窗口会说明。
- 不需要你填写任何东西。ZoneCloak 自己认出正在运行的客户端，找到它的只读控制接口（本地套接字、客户端自己的配置文件、常用端口），只读它的模式、TUN、节点和连接，从不改客户端的设置。读不到控制接口的客户端（v2rayN、sing-box、Loon、Quantumult X、Shadowrocket）开着 TUN 也能用，只是窗口里会写明哪些看不到；读不到控制接口时，ZoneCloak 看不出客户端是不是全局模式，也就不会因此冻结，请自己确认客户端在全局模式；出口和你原来所在的时区相同时，没有客户端的连接列表就无法核实（见下文）。

## 安装

打开“终端”，粘贴这一行（不要加 `sudo`：安装器以你自己的身份运行，需要时自己调用 `sudo`）：

```bash
curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.4.2/install.sh | bash
```

安装器会做这些事（想先看再跑，就把脚本下载下来读一遍；用 `bash install.sh --dry-run` 运行，它只列出要做的事，不做任何改动）：

1. 下载与自己同版本的压缩包，核对脚本里写死的 SHA-256。
2. 经 `sudo`（询问一次密码），在只有 root 能写的目录里再核对一遍（SHA-256、代码签名、加固运行时、没有例外授权），然后：
   - 安装系统助手 `/Library/PrivilegedHelperTools/dev.lumen.helper`，由 `/Library/LaunchDaemons/dev.lumen.helper.plist` 开机即运行；它的数据在 `/Library/Application Support/dev.lumen.helper`，只有 root 能读写；
   - 登记授权规则 `dev.lumen.helper.manage`：更改保护时要管理员批准，每次都问，不缓存；
   - 把 App 放到 `/Applications/ZoneCloak.app`，归 root 所有，你账户里的程序改不了它的内容；系统助手只认安装时登记的这一份（按代码散列），就算有程序把它整个换掉（macOS 26、27 上管理员账户做得到），换上来的那一份也指挥不了系统助手。
3. 让 ZoneCloak 以你的身份在后台运行（`~/Library/LaunchAgents/dev.lumen.agent.plist`），然后打开它的窗口。

**装好之后，系统助手马上做下文“隐私修复”里的那些事**：关闭定位服务（“查找我的 Mac”随之失效）、删除系统记下的城市、把电脑名称改成机型名、关掉 `ipconfig` 的详细模式，条件满足时关掉物理网卡的 IPv6；出口核实之后，ZoneCloak 再让地区格式跟随出口所在的国家。这些在窗口里不能单独关掉，关闭保护也不会改回；卸载时改回（例外见下文“隐私修复”）。

“系统设置 > 通用 > 登录项与扩展”的“允许在后台”里会多出两项：ZoneCloak 和它的系统助手（可能显示为 dev.lumen.helper，开发者未知）。两项都要保持打开：关掉系统助手，时区就不再跟随出口，受保护的应用由 ZoneCloak 自己冻结着，窗口会提醒你重新打开它。ZoneCloak 那一项关掉时，窗口提醒“在登录项中允许 ZoneCloak”；你打开它之后，ZoneCloak 自己让 launchd 加载它的后台任务并把位置让给它，提醒随之消失（它从不替你打开开关）。开关开着而后台任务没在运行时，提醒的是“让 ZoneCloak 的后台任务重新运行”：先注销再登录，仍在就重新运行安装命令。

**从 0.3.x 更新**：运行同一条命令，设置和受保护的应用都保留。这是最后一次需要粘贴命令：0.3.x 里没有更新器，0.4.0 起新版本由 ZoneCloak 自己装（见“自动更新”）。

**从 0.2.x 更新**：运行同一条命令。
- 0.2 规则里跟随目标时区或固定了某个时区的应用交给系统助手保护（0.3 整台 Mac 只有一个时区，固定的时区不再保留）；“保持真实时区”的应用、VPN 客户端、装在“应用程序”文件夹之外的应用不受保护。这些变化在“概览”里逐条列出。
- 更新之后保护是开着的，哪怕 0.2 是关着的：迁移过来的应用在 VPN 不满足条件（没开 TUN、不是全局模式……）时马上就会被冻结。
- 0.2 的“登录时启动”关闭，改由上面的后台项运行；0.2 留在登录会话里的时区变量清掉；0.2 启动的、还带着时区变量在运行的受保护应用，会被标出来建议重启。
- 安装器如果说旧版本移不开（macOS 的“App 管理”不让“终端”动它）：把 `/Applications/ZoneCloak.app` 拖进废纸篓（从 0.2.x 更新时先从菜单栏图标退出 ZoneCloak；0.3 的那一份由安装器停掉），然后再运行一次。0.2 规则里的应用照样交给系统助手。

**不要从发布页下载压缩包后直接双击。** 应用是 ad-hoc 签名、没有经过 Apple 公证的，这样打开会被系统拦下；而且没有系统助手，它不能改时区，也不能冻结应用。这样打开的一份会在窗口里写明“ZoneCloak 没有安装”，给出安装命令和打开“终端”的按钮；装好之前它不动这台 Mac 上的任何设置（不接管 0.2 的设置，不删除“所选城市”，也不冻结应用）；装好之后它自己退出，由装好的 ZoneCloak 打开窗口，不用先手动退出它。

卸载：

```bash
curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.4.2/uninstall.sh | bash
```

卸载器先请系统助手把它改过的东西逐一改回原样（各项修复，然后系统时区；受保护的应用在这期间冻结着，之后解冻），再删除系统助手、它的数据、授权规则、App、后台项和状态目录。有哪一项没能改回，卸载器就什么都不删，并说明是哪一项；这时能改回的（通常包括系统时区）都已改回，保护也已关闭。查看之后可以重新运行，或加 `--force` 照样删除（那一项保持现状），经管道运行时写成 `curl -fsSL https://github.com/wangyuang-checkmate/zonecloak/releases/download/v0.4.2/uninstall.sh | bash -s -- --force`。加 `--dry-run` 只列出要做的事。

请直接用上面的命令卸载，不要先把 App 拖进废纸篓：那样系统助手还在运行，ZoneCloak 却不再向它报告，受保护的应用会一直冻结着；之后再运行卸载命令，ZoneCloak 在你自己账户里改过的地区格式也没法自动改回，要到“系统设置 > 通用 > 语言与地区”里自己改。

## 装好之后

窗口左边是五页：

- **概览**：保护状态（“受保护”，或“已冻结”和原因）；需要你处理的事，每件旁边是处理它的按钮或去哪里改；VPN 出口（时区、是否已核实、证据）；VPN 客户端（哪个客户端、模式和 TUN、DNS 是否走客户端的假 IP）；各项隐私修复做到了哪一步。
- **应用**：受保护的应用，最多 32 个，每个应用只能有一份在列表里（从“其他…”选中同一应用的另一份拷贝时，窗口会说明受保护的是哪一份、这一份不受保护）。从已安装的应用里添加（浏览器排在最前），或点“其他…”；只能保护“应用程序”文件夹、你自己的“应用程序”文件夹和 Apple 自带的应用，访达、程序坞、系统设置、ZoneCloak 自己和已知的 VPN 客户端不能加进来。冻结的是这个应用自己的进程，和归属于它的进程：Safari 的网页进程、应用自己启动的程序都算在内。系统自带的程序（`/usr`（含 `/usr/local`）、`/bin`、`/sbin`、`/Library/Apple` 下的，比如 shell、`curl`、`ssh`、`ping`）永远不冻结，哪怕是受保护的应用启动的。每个应用还有“一并冻结它启动的程序”，说明就写在开关下面：关着时，冻结应用本身、系统算作它一部分的进程（通常已包括它启动的程序，例如在终端里运行的工具），以及它启动的、认不出来路的程序；打开时，系统没说明归属的、它启动的程序也一并冻结。一般用不着。打开不需要密码，关掉需要管理员批准（算放松保护）。
- **时区**：系统助手接受的出口时区；默认跟随出口。也可以手动指定一个时区（需要管理员批准）：那之后系统时区不再跟随出口；受保护的应用仍然要等 ZoneCloak 经 VPN 测到的出口通过系统助手的核实之后才运行（出口落在这台 Mac 原来的时区里时，还要客户端表明检测经过了节点）。
- **自检**：“环境检查”（只读，看这台 Mac 让其他应用看到了什么）；系统助手的自检（只读，看 SIP、系统的时区列表、谁在回答 DNS、Preboot 卷里的时区副本、定位服务和“自动设定时区”读不读得到、ZoneCloak 的签名）；以及这台 Mac 上藏不住的东西。报告只写结论，不含时区名、城市、IP、用户名和路径，可以直接贴出来；“拷贝报告”放进剪贴板的内容只留在这台 Mac 上，60 秒后自动清除。
- **设置**：保护的总开关（关闭需要管理员批准）、更新（自动安装 / 有新版时通知我 / 关闭，以及“立即检查”）、通知、时区变化后自动重启需要的应用、地区格式、版本、卸载命令、退出。

第一次打开时，“应用”页把装着的浏览器、聊天和 AI 客户端列出来并预先勾好，确认即可一次加进来；之后也可以一次勾选多个。

通知（可在“设置”里关）：受保护的应用被冻结了（附原因和能做的一步）、恢复运行、有应用要重启、更新的结果。时区换了以后，只在启动时读一次时区的受保护应用（Electron、Java、Go 一类）在它离开最前面一分钟后自动正常退出并重开，不强制结束（可在“设置”里关）。因出口换地区太频繁而停止跟随时，一小时后自己恢复跟随（一天内反复发生时等待时间加倍，最长八小时）。

关掉窗口不会停止保护，退出 ZoneCloak 也不会：退出前会先问一次，系统几秒内会把它重新启动；它回来后要重新测一次出口，这期间（十几秒）受保护的应用冻结着。要停止保护，在“设置”里关闭（需要管理员批准）。关闭保护后，系统时区停在最后一个出口的时区，各项修复也保持原样（系统记下的城市照样会被删掉）；要恢复原样，请卸载。

菜单栏图标：平常只有图标；“已冻结”表示受保护的应用正被冻结；`!` 表示有需要你处理的事；`…` 表示正在等系统助手应答；图标变淡表示保护关着。

## 自动更新

- **检查**：每天一次（带最多一小时的随机偏移），ZoneCloak 启动时也查一次。只访问 GitHub（读 `updates` 分支上的 `stable.json`，从发布页下载），不带任何标识。自动检查和下载只在去往互联网的路由全部走隧道、并且系统的 DNS 也经过 VPN 时进行（0.4.1 起：DNS 被系统绑在 Wi‑Fi 上时，GitHub 的域名会交给运营商解析）；本机回环地址上的 DNS 服务器只在系统助手没有报告 DNS 问题时才算经过 VPN。不满足时点“立即检查”或“安装”会先问你并说明原因，因为 GitHub 或你的运营商会看到这次检查。
- **谁下载、谁验证**：下载由你账户里的 ZoneCloak 做，下载到的东西不被信任。系统助手（root，不联网）把压缩包和它的构建来源证明拷进只有 root 能读的暂存目录，在本机校验：证明必须是本仓库的发布流程（`.github/workflows/ci.yml`，`main` 分支，GitHub 托管的 runner）签发的 Sigstore 证明，证书链、签名、透明日志的记录都要对得上，证明里的 SHA-256 必须等于这个压缩包的；包里的 App 签名要完整，版本必须是正式版、而且比现在装着的新。所以更新不需要密码：能装上的只有本仓库已经发布的、更新的版本。
- **怎么装**：系统助手起一个一次性的 root 任务，运行**新版本包里**的更新脚本：替换系统助手和 App、起新的系统助手并确认它在运行、重启 ZoneCloak。已经冻结的应用在新旧系统助手交接时保持冻结。“自动安装”挑空闲的时候做（没有受保护的应用在运行，或者你两分钟没有操作），装完通知一句。
- **装不上时**：退回原来的版本并说明，同一个压缩包七天内不再重试。只有“来历已证明、本机替换失败”时才给出终端里的安装命令；来历没通过时只说“这个更新与已发布的构建不符，没有安装”，不给任何命令。
- **如实说明**：开着 SIP 的 Mac 上，macOS 的“App 管理”可能不让后台任务替换 `/Applications/ZoneCloak.app`（CI 上测不到：托管的 Mac 关着 SIP）。被拦下时自动退回原版本，改用安装命令更新即可。Sigstore 的根证书或日志格式变了的话，已装的版本会拒绝更新（宁可不装），这时也用安装命令。

## 它怎么做

- **出口**。只有本机路由确认流量走隧道、并且读得到的客户端说是全局模式时（读不到客户端时只看路由），ZoneCloak 才经 VPN 测一次出口：大约每 90 秒一次（前后浮动 30 秒），网络变化或唤醒后等 10 秒再测；每次请求发出之前，还要再确认一次去往互联网的路由走的是隧道。出口地址变了，要在 2.5 秒后再看到一次，再由两家地理定位服务给出一致的时区才采用；两家不一致、或其中一家出错或没有回答时问第三家（它因为限流正被搁置时也问，只要它没拒绝过这个出口，或者你点了“立即检查”）；先问的两家都没有回答时不再问第三家，免得白白把出口地址告诉它。仍然没有两家一致，这个地址一小时内不再查询，受保护的应用冻结着，窗口建议换一个节点，换好之后可以点“立即检查”。读得到客户端时，还从它的连接列表里核对这次检测走的是哪条链：走了直连，这次检测作废，出口判为直连，地址不再告诉任何人。出口地址只留在内存里。
- **系统时区**。没有管理员批准时，ZoneCloak 只能把测得的出口提交给系统助手，不能指定时区。系统助手不接受落在这台 Mac 原来时区里的出口，除非客户端的连接列表显示这次检测经过了节点（出口和你原来的时区相同、又读不到客户端时，就无法核实，受保护的应用冻结着，窗口会建议换一个其他地区的节点）；检测是直连出去的，出口判为直连，受保护的应用也冻结着。接受之后，它先冻结受保护的应用，经系统的 `systemsetup` 改系统时区（不行时直接改 `/etc/localtime`），核实后再让它们继续。之后别的程序再改系统时区，它先冻结再改回；10 分钟里改回过两次还被改，就先不改回（受保护的应用冻结着），等离上一次改回满 10 分钟（或者出口换了地区、管理员做了更改）再改回一次，免得和系统来回拉锯。出口在两个地区之间来回跳（10 分钟内两次测得的地区不同），受保护的应用冻结到出口稳定为止；一小时里换了不止一次地区，就停止跟随并冻结着，等管理员在窗口里点“重新跟随出口”（需要管理员批准）。
- **冻结**。下面任何一条成立，受保护的应用就被冻结（SIGSTOP），全部消失 3 秒后再继续（SIGCONT）：没有网络；没有隧道；只有系统代理、系统代理是自动配置的（PAC），或者系统代理指向的端口没有程序在监听；看不出流量走哪块网卡；IPv6 或 DNS 走在隧道外，或者看不出走哪里；客户端说它不是全局模式、全局组的尽头是直连，或者 TUN 关着（系统代理指向一个关着 TUN 的客户端、流量由另一个 VPN 承载时也算：打开它的 TUN，或者关掉指向它的系统代理）；出口还没有核实、是直连、不稳定或停止跟随；系统时区与出口不符或正在改；定位服务开着或读不到，或者“自动设定时区”在定位服务开着（或读不到）时打开着或读不到；ZoneCloak 没有按时报告，或者向系统助手报告的不是安装时登记的那一份；这台 Mac 正要睡眠，或者醒来之后还没有核实出口。客户端内核一停，受保护的应用在 1 秒内全部被冻结（CI 实测 0.40–0.83 秒）；冻结期间新打开的受保护应用一出现就被冻结。
- **Mullvad**：ZoneCloak 读 Mullvad 自带的命令行（`mullvad status -j`，只读；只运行 root 拥有的那一份，用固定的参数和空的环境）。连接着、去往互联网的路由走它的隧道网卡时，Mullvad 守护进程在本机回答的 DNS 算作经过 VPN（断开时不算：Mullvad 断开时也占着本机的 DNS 端口）。出口落在你原来的时区时，Mullvad 自己报告的出口地址与这次测到的一致，就算这次检测经过了节点。Mullvad 未连接时报告的是这台 Mac 的真实地址：ZoneCloak 不记录、不显示，也不拿它当证据。没连接时窗口给出“连接”按钮；Mullvad 没登录或处在阻断状态时有专门的建议。
- **DNS 由这台 Mac 上的程序回答时**（客户端在 127.0.0.1 这类地址上回答 DNS）：只有它对一个随机的名字给出客户端的假 IP（fake-ip），才算 DNS 走客户端。ZoneCloak 直接向这个本机的 DNS 服务器提问（一个 UDP 查询，不出这台 Mac；0.4.1 起从不经系统解析器问，别的 DNS 服务器只在每一台的路由都走隧道时才问，否则这次不问，所以 VPN 断开时这个随机名字不会出现在运营商那里），每分钟问一次，网络变化或唤醒之后马上再问、约两秒后再问一次；在那之前的回答作废，问到之前算“看不出走哪里”，系统助手也只认在当前这组 DNS 服务器下问到的回答。回答的是真实地址，窗口会请你在客户端里打开 fake-ip 模式，或者在“系统设置 > 网络”里手动填一个公共 DNS 服务器，由客户端的 TUN 把它劫持到隧道里。
- **网络变化和唤醒之后**：读得到客户端、它仍是全局模式、TUN 开着、节点没变时，30 秒内先按客户端的说法当作已核实，同时在后台重新测；读不到客户端时，要等重新测完。
- **注销、重启和关机**：从系统开始注销、重启或关机起（最多 3 分钟），受保护的应用不冻结，好让它们正常退出；这期间 ZoneCloak 不测出口，系统助手也不接受新的出口。注销被取消时系统不发通知：受保护的应用要等这 3 分钟期满，或你切换用户再回到这个会话时，才再冻结。
- **隐私修复**（卸载时改回；系统助手改的，原值记在只有 root 能读的记录里）：
  - 关闭定位服务（“查找我的 Mac”随之失效）。系统助手按这台 Mac 的硬件 UUID 改 locationd 的设置，再让 launchd 重新启动 locationd（`launchctl kickstart -k` 自 macOS 14.4 起对它不起作用）；没能让 locationd 重读时把写入撤回，状态写“这台 Mac 上做不到”，下次启动再试（0.3.0 写了文件而没生效的，更新后只补一次重启）；开着 SIP 的 Mac 上能不能关掉，以你的 Mac 上“概览”和“自检”的结果为准。系统助手关不掉时，窗口会请你到“系统设置 > 隐私与安全性 > 定位服务”里关掉，在那之前受保护的应用冻结着；你自己重新打开定位服务，受保护的应用也会被冻结，系统助手下次启动时（比如重启 Mac 后）会再把它关掉。
  - 删除系统记下的“所选城市”及其经纬度（沙盒里的应用不用授权也读得到）。所有用户共用的那一份由系统助手删除，卸载时改回；你自己账户里的那一份由 ZoneCloak 删除，不留副本（它写着你原来的城市和坐标），卸载后 macOS 会在你下次设定时区时重新写入。之后每次改时区都再看一遍；共用的那一份每分钟看一次，你账户里的那一份每 10 分钟看一次。
  - 电脑名称、本地主机名和主机名改成机型名。原来没有设主机名的，也设上（否则内核里的主机名可能取自 DHCP 或运营商的反查名），卸载时再去掉；你后来自己改过的不动。
  - 不让 `ipconfig` 的详细模式说出 Wi‑Fi 的名字。
  - 物理网卡上有运营商分配的公网 IPv6、而网络又有 IPv4 时，关掉这些网卡的 IPv6（之后新出现的网卡，比如扩展坞的以太网，也一样）；到了没有 IPv4 的网络，马上改回。网络没有给 Mac 分配公网 IPv6 时无事可做：“概览”打开时跑一次只读的环境检查，确认之后这一行显示绿色的“现在不需要”。
  - 地区格式跟随出口所在的国家（数字和日期的格式、单位、每周第一天随 macOS 的地区设定变化；你单独改过的单位或每周第一天保持不变），界面语言不变。“首选语言”里每一项的地区也随之改成出口国家（0.4.1）：只换地区，语言和书写系统保留，例如“简体中文（中国）”变成“简体中文（日本）”；地区隐含另一种书写系统时把原来的写明（“中文（香港）”变成“繁体中文（日本）”）。只影响之后启动的应用。这一项由 ZoneCloak 在你自己的账户里改，原值记在它的状态文件里（见“信任模型”）。
- **需要重启的应用**。实测原生应用、Chrome、Firefox、Safari 当场跟随系统时区，连已经打开的网页也会跟着变。Electron 应用的主进程、Java 和 Go 程序可能只在启动时读一次时区（尚未实测）；在 ZoneCloak 第一次设定时区之前就在运行的应用，也看到了那一次变化。这些受保护的应用会在“应用”页标出来，建议重启一次。

## 藏不住的东西

能如实承诺的是：和出口一致，逐项检查，告诉你哪些藏不住。“自检”页的“这台 Mac 上藏不住的”按这台 Mac 的实际情况列出其中几项：装着一个系统助手、系统日志里较早条目的 UTC 偏移（这两项总会列出），时区设置的修改时间（ZoneCloak 设过时区之后），Preboot 卷里过时的时区副本；此外还可能列出被删除的城市记录又出现了、这台 Mac 上关不掉定位服务、某个受保护应用的网页内容冻结不到。下面其余几条在每台 Mac 上都成立：

- **掉线的那一瞬间**：从 VPN 断开到 ZoneCloak 发现（实测不到一秒），正在运行的应用可能已经经物理网卡连了出去。这个窗口只有客户端自己的断网保护（kill switch、严格路由）能关掉，请在客户端里打开它。
- **系统自带的程序**：受保护的应用启动的系统程序（`/usr`、`/bin`、`/sbin`、`/Library/Apple` 下的，比如受保护的“终端”里运行的 shell、`curl`、`ssh`）不会被冻结。来自别处的程序（例如 Homebrew 或 Xcode 命令行工具里的 `git`）会随受保护的应用一起冻结。
- **系统替应用做的事**：受保护的应用交给系统服务去做的网络工作（例如后台下载、上传，iCloud 同步）由系统进程完成，冻结期间照常进行。
- **受保护应用的网页内容**：读不到某个受保护应用的资源 coalition 时，分辨不出它的网页进程，这些进程不会随它冻结；出现这种情况时，“自检”页会列出。
- **时区变化本身**：正在运行的应用能收到“时区变了”的通知，所以换地区时先冻结受保护的应用。`/etc/localtime` 的修改时间告诉应用时区最近一次是什么时候变的；系统日志里较早的条目保留着原来的 UTC 偏移，卸载后新条目又是真实的偏移。
- **Preboot 卷里的时区副本**：在开着 SIP 的 Mac 上，系统助手改不了它。
- **系统助手和 ZoneCloak 本身**：任何应用都能看到装着一个系统助手（它的后台项和进程），也能看到你在用 VPN（隧道网卡、代理设置）。
- **绕开隧道的连接**：把连接绑定到物理网卡的应用（例如通话类应用收集 WebRTC 候选地址时），TUN 拦不住；只有客户端的断网保护能拦。应用向路由器询问公网 IP（NAT-PMP、PCP、UPnP）也拦不住，建议在路由器上关掉这些功能。
- **其他**：浏览器的语言（地区会跟着出口，但 WebKit 不管地区怎么写都把简体中文报成 `zh-CN`）、App Store 的地区、输入法、字体、硬件序列号、用户名、路由器的 MAC 地址。浏览器建议每个出口用一个单独的配置。另一个 macOS 用户里运行的应用不受 ZoneCloak 保护。

ZoneCloak 不伪造定位，不改 IP，不是反取证工具。

## 实测范围

由 GitHub Actions 在托管的 Mac 上验证，结果公开在 [`ci-results` 分支](https://github.com/wangyuang-checkmate/zonecloak/tree/ci-results)，结论记在[设计说明](docs/DESIGN.md)里。

| 系统 | 状态 |
|---|---|
| macOS 15.8、26.7、27.0.1 | 每次完整运行都跑一遍端到端：先装已发布的 0.4.1 并设好受保护的应用，再把本次构建的安装脚本像 README 那样经管道交给 bash 来更新（发布的就是这一份，压缩包由本地提供）；受保护的应用在系统助手的记录里原样保留；在同一台 Mac 上起两个 mihomo 内核（一个当节点、直接出网，一个是开 TUN、全局模式经这个节点的客户端内核，假 IP DNS），并把系统 DNS 手动指到隧道里，出口经节点核实后系统时区跟过去；系统助手的自检结果出现在“自检”页；客户端内核停止后受保护的应用（一个测试用的应用和 Safari，含它的网页进程）在 1 秒内全部冻结，冻结期间新打开的受保护应用一出现就被冻结，内核回来、出口重新核实后解冻；换节点时先冻结、核实后解冻；用测试钩子模拟注销（与系统的注销通知走同一段代码，没有真的注销）：解冻，会话继续后再冻结；管理员授权规则用测试程序实测（给对密码放行，没有批准或密码错误都拒绝，批准不被缓存；窗口里点按钮的整条批准流程只能真实点击，CI 上没有跑）；最后以管道方式运行本次构建的卸载脚本：系统时区改回原样（其他账户读得到），系统助手、规则、App、后台项都不留。窗口的五页以中文和英文各画一遍，环境检查在没有 VPN 的托管 Mac 上逐项判定。**更新**：用 runner 上现做的测试信任根（只有 root 能启用，窗口里亮红字），把同一份构建打成更高版本的包，经一个本机的“GitHub”替身走完检查、下载、系统助手校验、替换、新版本应答，受保护的应用全程冻结；反例逐一被拒：篡改的包、另一个构件的证明、拿新版本的名字装旧版本或开发版、只坏一个签名（信封的密钥、信封内容、证书的签发者）、暂存时的符号链接和硬链接、重定向到名单外的主机；新系统助手起不来时退回原版本；已发布的 0.4.1 用它自己的更新器装上本次构建，手动再打开一次也没有“后台任务不见了”，新的后台任务由 launchd 拉起、没有登录项提醒。**登录项**：关掉开机任务再手动打开 App 时出现提醒，只把开关打开后两分钟内 launchd 的任务接手、提醒消失。**隧道外不探测**：DNS 指向隧道外时抓包 75 秒，没有一条探测查询。**主机名与首选语言**：修复后主机名是通用名、首选语言的地区换成出口国家（内置浏览器报告的语言随之改变），卸载后都回到原样。用 App 内置的校验器（只认正式信任）核对已发布的 0.3.1 压缩包和 GitHub 为它签发的真实证明。**Mullvad**：用官方安装包装上 Mullvad，核对识别、守护进程的归属、未连接和阻断状态下的冻结与建议、未连接时它的 DNS 不算经过 VPN。发布之后，另在 macOS 27 上按 README 的原样命令全新安装和卸载一次 |
| 更高的版本（含 27.3） | CI 没有对应的机器，以你 Mac 上的实际情况为准 |

Mullvad 连接着的状态没有在 CI 上测过（没有账号）。连接着仍有不对的地方时，“自检 > 拷贝报告”里有一段不含隐私的 Mullvad 诊断。

托管的 Mac 关闭了 SIP，而真实的 Mac 通常开着。开着 SIP 时系统助手能不能改系统时区、能不能关掉定位服务、读不读得到“自动设定时区”的开关，只有你的 Mac 能回答：装好之后看“自检”页和“概览”页。

## 与 GeoSpoof 的关系

[GeoSpoof](https://github.com/GeoSpoof/geospoof) 是一个浏览器扩展，在页面里覆盖时区、定位与 WebRTC。两者作用在不同的层面，可以一起用：

- 系统时区跟随出口之后，扩展的时区覆盖可以关掉：它变得多余，而且页面能查出“被覆盖过”的破绽。
- 定位伪装和 WebRTC 设置仍然用扩展；ZoneCloak 只是把定位服务整个关掉，浏览器要定位时就拿不到真实位置。

本项目与 GeoSpoof 没有关联，没有使用它的代码；以上只依据它公开的说明。

## 信任模型

- 安装命令从本仓库的 Release 下载；压缩包由 GitHub Actions 从对应的提交构建，带构建来源证明。脚本内置的 SHA-256 只能发现下载损坏，不能防篡改；想核实来源，把压缩包下载下来后执行：

  ```bash
  gh attestation verify ZoneCloak-0.4.2-x27.zip --repo wangyuang-checkmate/zonecloak
  ```
- 应用是 ad-hoc 签名、未公证的。用 `curl` 安装的文件不带隔离属性，所以不会经过 Gatekeeper 的检查；信任来自这个仓库和它的构建记录。
- 系统助手以 root 运行，所以它的门窄：它只接受安装时登记的那一份 App（按代码散列）在你的账户里发来的请求；没有管理员批准时，ZoneCloak 只能提交测得的出口，不能指定时区；更改保护（受保护的应用、总开关、手动时区、重新跟随）每次都要管理员批准。例外是注销、重启或关机开始时：ZoneCloak 不经批准就让系统助手暂停冻结（每次最多 3 分钟），好让应用正常退出，这期间系统助手也不接受新的出口。
- 你原来的时区链接只记在系统助手只有 root 能读的记录里；ZoneCloak 的日志、窗口和命令行输出里都没有它，也没有任何形式的 IP。ZoneCloak 的状态文件 `~/Library/Application Support/ZoneCloak/agent.json`（只有你的账户能读，你账户里不在沙盒中的程序也读得到）记着它改之前的地区格式，卸载时用来改回：其中的地区就是你所在的国家。你自己账户里的“所选城市”删除时不留副本。
- 你账户里的程序改不了 App 的内容。更新有两条路：安装命令（`sudo`），或者系统助手校验过构建来源证明的自动更新（见上文）。自动更新的信任锚是本仓库 `main` 分支上的发布流程：能往 `main` 推送的人就能发布更新，所以请维护者的 GitHub 账号开着两步验证。没有吊销机制：换掉发布页上文件的人装不了假包、也降不了级，但能让更新失败。
- 自动更新的检查和下载不带任何标识，只在路由走隧道时自动进行；不走隧道时先问你。

## 文档

- [设计说明](docs/DESIGN.md)：机制、规则、已核实的事实及来源、实验结果。
- [CI 约定](ci/README.md)：构建与实验是怎么在 GitHub Actions 上跑的。

## 附录：命令行

下表的命令只读；表后另有三条会改动东西的命令，都不需要管理员批准。命令行不改你的 `PATH`，入口就是包里的可执行文件，下文简写为 `zonecloak`：

```bash
/Applications/ZoneCloak.app/Contents/MacOS/zonecloak version
```

| 命令 | 作用 |
|---|---|
| `status [--json]` | 保护的状态 |
| `environment [--json]` | 环境检查：只读，不联网，报告只写结论 |
| `doctor` | 请系统助手运行一次只读自检，结果在窗口的“自检”页 |
| `show [overview\|apps\|zone\|check\|settings]` | 打开窗口，并停在指定的那一页 |
| `version` | 版本 |

| 会改动东西的命令 | 作用 |
|---|---|
| `restore` | 撤销 ZoneCloak 在你自己设置里的改动（地区格式，以及 0.2 留下的）；在 ZoneCloak 重新启动之前不再做这些改动。卸载器会用它 |
| `autostart off` | 移除 0.2 的登录项 |
| `quit` | 立即退出，不询问；后台项几秒内会再启动它，重新测出口期间受保护的应用冻结着 |

需要管理员批准的更改，zonecloak 命令行做不了，请在窗口里点按钮。管理员也可以在“终端”里用 `sudo` 运行系统助手的维护命令：`sudo /Library/PrivilegedHelperTools/dev.lumen.helper admin set-enabled on|off`、`set-protected <应用路径>…`、`restore-all`（改回一切并关闭保护）；手动时区和重新跟随只能在窗口里。系统助手没有在运行时（窗口说受保护的应用是 ZoneCloak 自己冻结的），这些命令到不了 ZoneCloak 自己的冻结：请在“系统设置 > 通用 > 登录项与扩展”里重新允许系统助手，或者运行卸载命令。0.2 的 `zone`、`rule`、`open`、`relaunch` 等命令已经取消，运行它们会告诉你用窗口。

## English summary

ZoneCloak makes the Mac's system time zone follow the VPN exit, and freezes the apps you choose
(SIGSTOP: nothing quits, nothing is lost, their own processes send nothing more) whenever the exit is not verified:
the VPN dropped, TUN is off, the client is not in global mode, IPv6 or DNS go around the tunnel,
the exit has not been confirmed or changed region, the system zone does not match, Location
Services are on, or the agent stopped reporting. A DNS server on the Mac itself (a client answering
on 127.0.0.1) counts as the client's only while it answers a random name with a fake-IP address;
the agent asks that server itself (one UDP question that never leaves the Mac) every minute, again
at once after a change of the network or a wake and once more two seconds later, and the helper
takes an answer only for the DNS servers it was asked under. A root helper (a LaunchDaemon installed through
`sudo` by the install script) makes every system-wide change: it accepts an exit the agent measured
only after its own checks (an exit in the Mac's original zone only when the client shows the check
went through a node), sets the zone through `systemsetup`, keeps the original of everything it
changes in a root-only record, applies privacy fixes as soon as it is installed (Location Services
off, the stored city removed for every user, a generic computer name, ipconfig's verbose mode off,
IPv6 off on physical interfaces that hold a public IPv6 address while the network has IPv4; an
unset HostName set to the generic name and removed again on uninstall) and puts
it all back when uninstalled. The agent itself changes settings of your own account: once an
exit is confirmed it sets your region format, and the region of each of your preferred languages
(language and script kept), to the exit's country, keeping the originals to put back on uninstall, and it removes the city stored in your own preferences without keeping a copy. The agent finds the VPN client by itself
(Clash family, Surge, Stash) and reads its control interface read-only; nothing has to be entered.
Adding apps, switching protection on and retrying a fix need no password; removing apps,
switching protection off, setting a zone by hand and following the exit again need an administrator.
The fake-IP DNS probe is never sent through the system resolver, and to a server off the Mac only
while its route takes the tunnel; automatic update checks also wait for DNS through the tunnel.
The Login Items advice follows launchd's job as measured: once you switch ZoneCloak on there, it
has launchd load its job and hands over to it.
Mullvad works as it is: while it is connected and the route goes through its tunnel, its own DNS on
the Mac counts as the VPN's; the address it reports while disconnected is the Mac's own and is never
kept or shown. From 0.4.0 on ZoneCloak updates itself: the agent downloads from GitHub only while the
route goes through the tunnel (it asks otherwise), and the root helper, which never goes online,
installs an archive only if its Sigstore provenance shows it was built by this repository's release
workflow on `main`, it is a release and it is newer; a failed swap is rolled back. Updating from 0.3.x
to 0.4.0 still takes the install command once.
One account per Mac. A copy opened from the downloaded archive is not installed: its window says
so and shows the install command, changes nothing until it is installed, and then quits by itself so that the installed ZoneCloak takes over. Version 0.4.2 is a prerelease,
verified end to end on hosted runners with macOS 15.8, 26.7 and 27.0.1 (SIP off) with a real proxy
node and a TUN client core; on a Mac with SIP on, the self-test and the overview say what works
there. Requirements: Apple silicon, macOS 15 or later, an administrator account. See
[docs/DESIGN.md](docs/DESIGN.md) (in Chinese) for the design and the list of verified facts.

## 作者与版权

ZoneCloak 由 **王宇昂（WANG Yu'ang）** 设计与开发，版权归作者所有：© 2026 WANG Yu'ang（王宇昂）。

本软件以 [MIT 许可证](LICENSE) 发布：你可以使用、修改和再分发，但须保留上面的版权声明和许可证全文；软件按“原样”提供，不附任何担保。图标也是代码的一部分（由源码绘制），同样以 MIT 许可证提供。作者的一项请求（不是许可证的附加条件）：再分发修改过的版本时，请换用别的名称和图标，免得与本项目混淆。随包附带的第三方声明见 [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt)（Unicode CLDR 的时区别名数据）。

Author and copyright: ZoneCloak is designed and developed by WANG Yu'ang (王宇昂), © 2026 WANG Yu'ang. It is released under the [MIT License](LICENSE); keep the copyright notice and the licence text with any copy. The icon is drawn by the source code and is under the same licence. As a request, not a condition of the licence: please give a modified redistribution another name and icon, so that it is not taken for this project. Third-party notices (Unicode CLDR time zone data) are in [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt).
