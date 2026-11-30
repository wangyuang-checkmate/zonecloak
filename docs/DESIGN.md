# ZoneCloak 设计说明

ZoneCloak 是一个 macOS 菜单栏工具：让选中的应用（或全部应用）在启动时就带着指定的时区，并提供可选的出口同步与浏览器加固。本文记录架构、引擎规则、已核实的事实及其来源，以及仍待实验裁决的问题。

标注约定：**[已核实]** 读过一手来源或实测过，后面给出来源；**[待实验 Sx]** 由 CI 实验裁决；**[待本机]** CI 测不到，只能在真实的 Mac 上确认。

## 1. 机制

进程的时区在它出生时由环境决定，之后无法从外部修改。工具因此只做一件事：**让应用出生时就带着目标时区**。

| 范围 | 做法 | 覆盖 | 代价 |
|---|---|---|---|
| A 仅选中的应用 | 经 LaunchServices 以 `TZ` 与 `__XPC_TZ` 启动或重启规则内的应用；看门狗修复或提示工具外的启动 | 有规则的应用 | 只在工具运行时有效；工具外的冷启动先以真实时区运行 |
| B 会话级（实验性） | `launchctl setenv` 把两个变量写进登录会话，之后启动的应用继承 | 写入之后启动的应用 | 遗留机制；登录时由系统恢复的应用抢在前面；后台服务与终端也会继承 |
| C 系统级 | 用户把 macOS 的系统时区改成目标时区，工具把“保持真实”的应用用显式 `TZ` 钉回原时区 | 全部进程，工具不运行时也有效 | 所有与时钟有关的界面都显示目标时区 |

`__XPC_TZ` 的作用：XPC 服务（Safari 与 WKWebView 的网页进程）只继承宿主环境里带 `__XPC_` 前缀的变量，去掉前缀后生效。

## 2. 模块

| 模块 | 内容 |
|---|---|
| `ZCCore`（纯 Foundation，Linux 与 macOS 都能编译和测试） | 数据模型、引擎（`Planner`）、所有权清单、时区目录、`KERN_PROCARGS2` 解析、CLI 协议、出口同步状态机与解码器、浏览器策略适配器、菜单模型与中英文字符串 |
| `ZCMac`（仅 macOS） | NSWorkspace 启动与退出、进程探测、CFPreferences、`launchctl`、系统时区读取、网络、验证服务器、登录项、状态文件 |
| `zonecloak`（App 兼 CLI） | 菜单、设置、自检、命令行入口 |
| `zcprobe`（随包的辅助 App） | 金丝雀与 CI 实验驱动，见 `ci/README.md` |

引擎是纯函数：`Planner.step(state, config, world, event) -> actions`。它不读时钟、不碰文件、不启动进程；平台层把观测到的进程表和当前时间作为 `World` 传入，再执行返回的动作。因此全部启动与修复逻辑都能用假时钟和模拟进程表在 Linux 上测试（`Tests/ZCCoreTests/Sim.swift`）。

## 3. 引擎规则

```
systemZone  = /etc/localtime 符号链接指向的时区
realZone    = 范围 C ? homeZone : systemZone
carrierZone = 范围 B ? 已写入会话的时区 : systemZone
target(b)   = 总开关关闭或无规则 → nil；跟随 → activeZone；固定(z) → z；保持真实 → realZone
want(b)     = target(b) ?? carrierZone
actual(p)   = 环境可读 ? (其中的 TZ ?? systemZone) : (台账里的显式 TZ ?? p 出生时的载体时区)
```

对每个进程的判定（按顺序）：

1. 没有规则：`actual == carrierZone` → 不管；否则 → “仍带旧时区”，只能手动重启。
2. 该应用在当前注入方式下验证失败 → “未生效”。
3. `actual == target` → “已生效”，证据分三级：已验证（验证页实测）、已注入（环境读回或启动台账）、推定（由载体覆盖）。
4. 不是本工具启动的、也不是普通启动（父进程不是 launchd，或 argv 带有本工具不会附加的参数），且该应用另有实例 → “外部实例”，只标注。
5. 新出现的进程，且不是本工具启动的、规则允许自动修复、年龄小于 10 秒、是该应用的唯一实例、防循环闸允许 → 自动修复（退出并以目标时区重开一次）。
6. 其余 → “待重启”。时区、规则、范围的变化永远只到这一步，不会自动重启任何应用。

重启的规则：

- 只发优雅退出，从不强杀；退出前先把待办（intent）落盘。
- 只退出时区不对的、非外部的实例；时区正确的实例和外部实例不动。
- 20 秒没退出 → “等待退出”：不再发任何事件，用户自己退出后工具再重开；10 分钟过期。
- 被退出的实例全部消失后等 3 秒再重开，期间收到注销 / 关机通知就放弃。
- 本工具退出的应用一定重开，即使其间规则被删或总开关被关（此时按当前应有的时区重开）。
- 重开时要求系统回调返回的进程是新的（pid 不在启动前的集合里，启动时间不早于发起时刻），否则不记入台账。
- 同一应用 5 分钟内第 3 次自动修复被拒绝，应用进入“已暂停”。
- 重开交给系统之后，待办并不立刻清掉，而是进入“正在启动”并留在盘上，直到启动回调到来。工具若在这中间死掉，重新起来时：新实例已经在运行就把它记入台账；没有运行就补做这次重开。
- 启动回调可能先于进程表到达，所以台账条目入账后 30 秒内不会因为“进程不在表里”被清掉。
- 启动回调 60 秒不来（例如系统正弹着首次打开的对话框）就不再阻塞该应用；迟到的回调照常入账，其间出现的那个进程不会被当成冷启动。
- 重开失败会明说，并转为“待询问”，不会让应用悄悄停在关闭状态。崩溃后遗留的旧待办，应用仍在运行的继续等它退出，应用已不在的才询问；询问 10 分钟不答即作废，点“重启”或自己把应用启动起来都算回答。
- 收到注销 / 关机通知后的 5 分钟内不发起自动修复（否则应用会被退出却等不到重开）；用户主动操作则立即恢复正常。
- 工具准备退出时不再发起新的自动修复，但把进行中的重启做完。
- `terminate()` 被拒绝过、等过用户、或是崩溃后续上的重启，都不算“一次干净的手动重启”。
- 放进应用环境的只能是 `Region/City` 形式的时区名；配置文件里手改出来的其他写法不会被传下去。
- 应用启动完成之前不向它发退出请求（等它报告启动完成且进程已有 2 秒，最多等 8 秒）。实测：macOS 15.8.2 上的 Chrome 在启动后 0.15 秒收到退出请求，此后既不退出，也不理会之后的任何请求；等它起来再请求则一切正常。代价是冷启动的页面会先在真实时区里加载一两秒，好处是这个标签页进了会话，Chromium 重开后能恢复。
- 退出请求没有反应就重复：同样的正常退出请求，在第 3 秒和退出超时的一半各再发一次。超时之后不再发任何东西，更不会升级为强制退出。
- 重复的请求被系统回答“没发出去”不算拒绝：应用已经在退出的路上时就是这个回答（实测：macOS 27.0.1 上的 Edge 退出用了两秒多，其间的第二次请求得到的就是它）。只有第一次请求的回答才说明这个应用能不能被请求退出。
- 启动回调超时之后，那次重开的承诺仍留在盘上（工具若死掉，下次启动还知道），但不再挡住任何事：用户此时启动或重启该应用，就取代了这个承诺。
- 工具死掉再回来时，只认领“普通启动”的进程作为自己那次重开的产物；别人用自己的方式启动的实例（带自己的参数、不是 launchd 的子进程）永远不算。
- 一次打开落在了哪个实例上由系统决定。落在一个时区不对的外部实例上时，如实报告“交到了别的实例”，不报“已交付”。
- 没有任何启动能送达的时区（不是地名，也不是 UTC / GMT）不会让应用被退出、被提示重启或被保温：这样的规则显示为“未生效”。UTC 与 GMT 可以放进环境（系统设在世界时的机器上，“保持真实”的应用需要它），但不能被选作目标。
- “不带时区启动的应用读到什么”取决于会话里此刻有没有变量，而不是配置的范围：变量在配置范围 B 之前一刻就在，离开之后一刻还在。
- 会话变量活不过它所在的登录会话：工具启动时丢弃早于本次登录的会话记录（不知道登录时间、会话里又没有变量时，全部丢弃）。
- 系统时区上一次看到的值随状态保存；工具没运行期间的变化在下次启动时照样记入日志。
- 范围 C 下，没有自带时区、又未被证实会实时跟随的进程，可能带着出生时的系统时区，也可能已经跟到了现在的：两者都等于目标才算“已生效”，否则待重启。范围 C 没有记录原时区时，“保持真实”的规则没有目标。
- 证据级别不夸大：带 `TZFILE` 的进程、环境读不到且不在台账里的进程，都只算“推定”；一个应用有多个正确实例时，行里显示其中最弱的那个级别。
- 工具欠着一次重开的应用总有一行，即使它没有规则。
- 引擎做了什么、拒绝了什么，都以“结果回报”的形式说出来（已启动、已交给运行中的实例、启动失败、因时区不对而拒绝、等待退出、作废……），命令行据此作答，不靠猜状态。回报针对的是启动、重启和承诺的了结；“取消”和“恢复”由承诺所处的阶段单独决定，命令行直接据阶段作答，引擎对一次没有生效的取消不另发回报（也没有人在等它）。

生命周期评审之后补上的规则（每条都有当时会失败的测试；带种子的随机驱动器 `PlannerChaosTests` 把它们当作不变量检查）：

- 工具死掉再回来时，“那次重开的产物”有两个界限：进程启动于交出重开的同一个登录会话之内，且启动时间不晚于交出之后 10 分钟（一个迟到的回调被承认的期限）。界限加在进程的启动时间上，不加在工具离开了多久上：工具隔一天回来，真正的产物照样认得。界限之内、环境又读不到的普通启动仍然分辨不了，会被当成产物——这是已知的剩余。
- 已经交给系统的重开收不回来，所以注销 / 关机通知到来时不报“已放弃”：它照常完成，由它自己的回调说明结果（逾期未回调的那种，此前已经报过“启动停滞”）。还在等 3 秒的重开才是放弃。
- 应用已经在运行，就没有什么可问的：崩溃后遗留的旧待办、以及重开失败时，只要该应用有非外部的实例在运行，承诺就此了结并报“已由别处启动”，不提问。
- 回答“待询问”的重启请求照样带着它的地址。
- 一次启动回调算不算“重开的回调”，由它对应的那次启动决定，不由承诺所处的阶段决定：一个更早的、逾期的启动此时失败，不是重开失败。
- 两次带着不同时区的启动落在同一个进程上时（系统只启动一次应用，把第二次打开交给了那个实例），哪一次造出了它无从得知：这个进程不记入台账、不声称“已生效”，也不当作工具外的冷启动去自动修复，留给用户决定是否重启。
- 这条对“已经放弃的启动”同样成立：一次启动超过 10 分钟没有回调就不再等它，但系统仍可能在那之后把它做完，所以它在自己的回调真正到来之前一直算作“可能的来源”。它迟到的回调本身不被承认（不入账、不回报），只用来判断这个进程的来源是否有争议。（随机驱动器找到的：短时间常数、种子 501253。）
- 重开一律要求新实例，只要此刻运行着的都是外部实例——不管它们带着什么时区。用户自己请求的启动才允许落在时区正确的现有实例上。
- 工具死后补做的重开，承认“上一次交出时刻起”启动的进程为产物（系统可能仍把上一次交出的启动做完，或者已经做完而进程表还没显示）。否则工具会把自己刚重开的应用当成冷启动再退出一次。交出时带的时区随交出一起记着：回调指到的进程若早于这次补做的启动，它就不是补做的那次造的——是普通启动、且能读到的环境与当初交出的时区相符，才算上一次交出的产物，记的也是当初的时区；晚于补做的启动、而两次时区不同，则两次都可能是它的来源：能读到环境时由环境裁决（显示补做那次的时区，就是补做那次的产物；普通启动且显示当初的时区，就是上一次交出的产物），读不到、或两者都不符，才算来源有争议。被回答“失败”的重开同样记作一次交出（实测过“失败”之后应用照样出现）。
- 交出之后、工具又没有在等它的时候（正在询问用户，或那次重开被答了“失败”），出现的实例可能是那次交出终于做完，也可能是用户自己启动的——后者更常见，而环境读不到时两者无法区分。所以对这样的实例既不认领（不记账、不声称“已生效”），也不当作工具外的冷启动去自动重启，标为“待重启”交给用户。
- 重开到期时若有一个刚出现、参数还读不出来的实例（进程刚启动的那一瞬），先不重开，每秒再看：它可能正是用户自己启动的那一个，不能在它旁边再开一个。
- 没有规则的应用本该带的时区是“不带时区启动会读到的那个”，但不包括只在登录会话里停留片刻的时区（自检的那几秒）：那几秒里正常运行的应用不显示“仍带旧时区”；工具要重开一个没有规则的应用时，等这个变量撤掉再开，不让它带上自检的时区。
- 新的重启承诺与旧的交出无关：承诺被取代时，交出的记录随之作废。
- 已放弃的启动只“存疑”一次（它至多造出一个进程），最多记一天。
- 自检自己启动的浏览器实例不是用户的冷启动。Safari 没法带独立的 profile，自检只能像用户那样启动它；带自动修复的规则下引擎本会把它当成工具外的冷启动，退出它、再替用户打开一个 Safari。自检因此在启动这种实例之前告诉引擎“这个应用正在自检”，引擎对它只标记、不修复；它若在自检结束后仍留着（Safari 偶尔不理会退出请求），显示“待重启”，也不再自动处理。
- 截止时间一律写成“现在 ≥ 起点 + 时限”，与计算唤醒时刻用的是同一个表达式；写成减法时，恰好在唤醒时刻到来的那一步可能因为浮点舍入而判“未到”，再等一个看门狗周期。
- 会话里有时区变量、而它又不是配置的载体时（自检的那几秒，或上一次运行崩溃留下的变量在被收回之前），工具启动应用一律显式传时区：这个变量转眼就没，裸启动的应用读没读到它说不清。

状态文件、对外改动与退出（存储与驱动评审之后）：

- 对外的改动（登录项、自检放进登录会话的两个变量）先记账后写入；记账文件存不上，就不写（收回不受此限）。自检的会话变量也走这条路：它只存在几秒，但工具若恰在这几秒死掉，记账还在，下次启动的对账、“全部还原”（无论 App 在不在）和卸载脚本都会把变量收回。写之前先看两个变量：有一个已经被别人设了，就一个都不碰。
- 登录项是这个 App 自己的注册。有人明确说不要它（`autostart off`、菜单开关、还原）时，即使记账里没有条目也收回；工具启动时的对账不这样做。
- 工具启动时只收回、不写入：配置要而系统里没有的东西，留给明确提出它的那次请求。所以登录项只在有人要求时（`autostart on`、菜单开关）注册；用户在系统设置里移除了它，它就保持被移除，状态里一直提示“开机后不会自动保护”。`autostart on` 注册失败时，设置退回原值，免得回答说“失败”而配置说“开”、日后某次启动又悄悄把它注册上；为那次没写成的写入记的账也一并忘掉——否则它在设置为“关”之后读作“我方的、待收回”，下次启动会把用户此间自己加上的登录项删掉。同理，不写入的那种对账里，记账说“我方已写”而现值已回到写之前的样子（用户移除了它），条目就忘掉，自检不再把它列为“本工具写入的外部设置”。菜单里“开机启动”一行显示的是系统报告的状态而不是配置，点击请求的是它的反面：移除之后点一次就重新注册，而不是先把设置关掉。（Apple 文档：用户在系统设置里撤销许可后状态是 `requiresApproval`，工具把它算作“已注册、待批准”；从“登录时打开”列表里删除后的状态未实测。）
- 记账里早于本次登录的会话变量条目，启动时直接忘掉、不碰变量：会话变量活不过它的登录会话，此刻会话里同名同值的变量是别人的。不启动 App 的 `restore`（卸载脚本用的就是它）同样如此。这条规则只和“登录时刻”一样可靠：登录时刻取 Dock、Finder、菜单栏服务三者中最早的启动时间，三者若在工具死后都被重启过，条目会被当成上一次登录的而忘掉，变量却还在会话里、再无记录（未复现；与它要防的情形同样罕见，写在这里是因为后果更糟——那时只能注销一次来清掉）。
- “全部还原”按“全部关闭”的配置去撤销，即使这份配置存不上；存不上、或记账文件读不出来而被重置过，回答就不算干净（退出码 6），卸载脚本因此停下。记账丢失只说一次：由不得不在没有它的情况下做的那次还原说，之后再还原、已无可撤时就是干净的。
- 重开的承诺没写进磁盘，就不发退出请求：先再存一次，仍然失败则这一步里的所有退出请求都不发，这次重启就此作废并说明原因。这不算应用拒绝退出，不影响它的自动修复资格。这只对第一次请求成立：被扣下的若是重复请求，应用早已被请求过（那时承诺已在盘上），随时可能退出，承诺照旧。
- 同一轮从收件箱取出的请求全部答复之后才结束进程，`quit` 排在最后。一轮可以嵌套在另一轮里（处理请求时会跑 run loop），所以记的是深度；已取出而还没轮到的请求放在服务里而不是那一轮的局部变量里，退出在某一轮中途完成时（系统的“可以结束吗”恰在此时到来），它们当场得到“正在退出，未执行”的答复。`quit` 发现没有 App 在运行时回答“没有在运行”，不为了退出而把它拉起来。请求因为太长而发不出去时，回答是用法错误（退出码 2），不是“没有应答”；事先的长度检查用一个和真实时间戳一样宽的时间戳来编码（不超过 2^31：再大的数 Double 写出来的小数位更少，反而更短）。
- 等待辅助进程（`launchctl`、`csrutil`、`open`）时不运转 run loop（`SystemFacts.run`）：`Process.waitUntilExit()` 会在等待时轮询 run loop（Apple 文档），定时器、对收件箱的查看、系统的退出询问就可能落在一次对账或一次退出收尾的中间。服务层的顺序保证（先记账后写入、收尾只做一次）都以“对外的一次调用不会被别的事打断”为前提。
- 退出只收尾一次，谁先到谁算；一切落盘之后才给“正在等的那个 quit”答复，因为那个答复就是结束进程的信号。注销通知到来时若有 quit 正在等重开，立即结束等待。
- 系统问“可以结束吗”（活动监视器的“退出”、注销）时，先回答，后答复：回答的过程中不调用 `reply(toApplicationShouldTerminate:)`，也不请求终止（`TerminationGate`）。服务已经收尾而没法自己说出来时（正处在一轮收件箱处理中），直接回答“现在”。回答了“稍后”之后，系统在它自己的调用里等答复，压在那一轮收件箱处理之上：这时结束进程不再等那一轮看完，否则双方互等、进程永远退不掉（同一轮里还没轮到的请求得不到答复，胜过挂死）。
- 状态目录是实例的身份。它在运行中被删掉（常见的“重置”做法）之后：存储层发现自己持有的锁文件已不是路径上的那个，从此拒绝一切写入（那个路径上可能已经是别的实例的新目录）；实例在下一次查看收件箱时（最迟 5 秒）发现，不取走新目录里的请求，把自己对外的改动收回，做完在途的重开，然后退出。不重建目录：那会把用户想清掉的设置写回去。登录项属于 App 而不属于某个实例：离开时目录若已被重建、且新目录里的配置要求开机启动（后继实例可能刚向用户确认过“已开启”），登录项留给后继，只收回自己放进会话的变量；后继若从零开始（“删掉目录再重新设置”的常见情形），它的设置是“关”、记账是空的，登录项就随注册它的实例一起收回，不留下一个既无设置也无记账的登录项。
- `state.json`、`config.json` 任何同用户进程都能写，所以读入时清洗：状态里只留本工具自己会传的启动参数和网页地址；欠着重开的应用按包标识向系统重新查路径，文件里的路径一律不用，系统不认识的包标识不启动。配置里指向会话自身组件（Finder、Dock 等）的规则丢弃；丢掉的规则或时区会说一次，原文件另存一份；时间常数限制在合理范围内。
- 临时文件不跟随符号链接（先删再以 `O_EXCL | O_NOFOLLOW` 创建）；状态目录里的子目录必须是本用户的真实目录。

一个状态目录只有一个 App（`Store.beginAppStart`）。命令行发现状态锁空着，就把 App 作为新实例拉起来（`open -n`：LaunchServices 仍把一个正在退出的实例算作“在运行”时，不带 `-n` 什么也不会发生）。于是两个实例可能为同一条命令而生，其中一个还可能来得很晚。规则：

- 命令行拉起的实例带着标记；它拿到锁以后，如果收件箱里没有等它回答的命令（别的实例已经答过，或者提问的人已经不等了），就立刻退出。它本来就是为回答一条命令而生的。
- 任何启动若发现锁被一个活着的 App 占着（锁文件里记着它的进程号，隔 0.1 秒看两次都如此），立刻退出，而不是等它。
- 只有不是 App 的占用者才等：只是查看一下的命令行占一瞬间，最多等 3 秒；正在做离线还原的命令行最多等 30 秒。

这样后到的实例既不会成为第二个 App，也不会在前一个退出时接手状态目录。安装器因此不自己 `open` App，只调用 `status`，由命令行拉起一次。

命令行等待应答时，每秒看一眼状态目录还有没有进程持有：

- 没人持有，而请求还在收件箱里（命令到的时候原来的 App 正在退出，或者一次启动没有下文）→ 拉起 App；一条命令最多拉起三次，每次给 10 秒。
- 没人持有，而请求已经被取走、又没有应答 → App 在处理中途死了。立即如实报告“没有应答”，不重发：那条命令可能已经做了一半。

时区名：同一个时区常有不止一个名字（`Europe/Kyiv` 与 `Europe/Kiev`）。比较一律按 CLDR 的别名表（`Sources/ZCCore/ZoneLinks.swift`，由 `ci/gen-zonelinks.py` 从固定的 CLDR 发布版生成），只共用时钟的不同时区（`Europe/Stockholm` 与 `Europe/Berlin`）不算同一个。目标时区只取系统自己提供的名字（Foundation 的已知标识列表，与“系统设置”能设的一致）；别处给来的另一个名字（例如 IP 服务返回 `Asia/Kolkata`，而系统提供的是 `Asia/Calcutta`）先换成系统提供的那个。

保温（默认关闭，且要求开启出口同步）：应用的最后一个实例退出 30 秒后，先现做一次出口回显，确认是非本地出口才在后台隐藏启动。

## 4. 已核实的事实

| 事实 | 来源 |
|---|---|
| CoreFoundation 先查 `TZFILE`，再查 `TZ`，最后才读 `/etc/localtime` | [CFTimeZone.c](https://raw.githubusercontent.com/swiftlang/swift-corelibs-foundation/main/Sources/CoreFoundation/CFTimeZone.c) |
| Foundation 同样按 `TZFILE`、`TZ`、符号链接的顺序 | [TimeZone_Cache.swift](https://raw.githubusercontent.com/swiftlang/swift-foundation/main/Sources/FoundationEssentials/TimeZone/TimeZone_Cache.swift) |
| ICU 在读系统默认时区之前先读 `TZ` | [putil.cpp](https://raw.githubusercontent.com/unicode-org/icu/main/icu4c/source/common/putil.cpp) |
| SpiderMonkey（Firefox）读 `TZ` | [DateTime.cpp](https://raw.githubusercontent.com/mozilla-firefox/firefox/main/js/src/vm/DateTime.cpp) |
| JDK 读 `TZ`，否则才取平台时区 | [TimeZone_md.c](https://raw.githubusercontent.com/openjdk/jdk/master/src/java.base/unix/native/libjava/TimeZone_md.c) |
| XPC 服务只看到带 `__XPC_` 前缀的变量（WebKit 自己的测试工具依赖这一点） | [webkitpy/port/base.py](https://raw.githubusercontent.com/WebKit/WebKit/main/Tools/Scripts/webkitpy/port/base.py) |
| SIP 开启时，内核对带 `CS_RESTRICT` 标记的目标直接截掉 `KERN_PROCARGS2` 的环境段，不报错 | [kern_sysctl.c](https://raw.githubusercontent.com/apple-oss-distributions/xnu/main/bsd/kern/kern_sysctl.c) |
| Chromium 自重启走 LaunchServices，不带环境 | [relauncher.mm](https://raw.githubusercontent.com/chromium/chromium/main/chrome/browser/mac/relauncher.mm)、[launch_application.mm](https://raw.githubusercontent.com/chromium/chromium/main/base/mac/launch_application.mm) |
| Firefox 自重启把自己的环境传给新实例 | [MacLaunchHelper.mm](https://raw.githubusercontent.com/mozilla-firefox/firefox/main/toolkit/xre/MacLaunchHelper.mm) |
| 强杀会让 Chrome 把会话标记为崩溃 | [exit_type_service.cc](https://raw.githubusercontent.com/chromium/chromium/main/chrome/browser/sessions/exit_type_service.cc) |
| 强杀留下的 profile 锁会被 Firefox 计作启动崩溃 | [nsAppStartup.cpp](https://raw.githubusercontent.com/mozilla-firefox/firefox/main/toolkit/components/startup/nsAppStartup.cpp) |
| Chromium 把非强制的偏好值按“推荐级”加载 | [policy_loader_mac.mm](https://raw.githubusercontent.com/chromium/chromium/main/components/policy/core/common/policy_loader_mac.mm) |
| 内容设置的策略提供方只用 DCHECK 断言“受管”，随后直接读取生效值 | [content_settings_policy_provider.cc](https://raw.githubusercontent.com/chromium/chromium/main/components/content_settings/core/browser/content_settings_policy_provider.cc) |
| `disable_non_proxied_udp`：除非代理支持 UDP，否则 WebRTC 只用 TCP | [webrtc_ip_handling_policy.h](https://raw.githubusercontent.com/chromium/chromium/main/third_party/blink/public/common/peerconnection/webrtc_ip_handling_policy.h) |
| Firefox 读取用户级策略，但把它放在系统级与受管级之下 | [macOSPoliciesParser.sys.mjs](https://raw.githubusercontent.com/mozilla-firefox/firefox/main/toolkit/components/enterprisepolicies/macOSPoliciesParser.sys.mjs)、[policy-templates](https://raw.githubusercontent.com/mozilla/policy-templates/master/mac/README.md) |
| Firefox 把网络定位结果缓存在 profile 的 `networkGeolocationCache.json`，默认 30 天 | [NetworkGeolocationCache.sys.mjs](https://raw.githubusercontent.com/mozilla-firefox/firefox/main/dom/system/NetworkGeolocationCache.sys.mjs) |
| NSWorkspace 的“应用已启动 / 已退出”通知不覆盖后台应用和带 `LSUIElement` 的应用（菜单栏应用）；要看到全部应用，应对 `runningApplications` 做键值观察 | [didLaunchApplicationNotification](https://developer.apple.com/documentation/appkit/nsworkspace/didlaunchapplicationnotification)、[runningApplications](https://developer.apple.com/documentation/appkit/nsworkspace/runningapplications) |
| macOS 27 的 `NSMenu` 默认隐藏菜单项的符号图像 | [macOS 27 发行说明](https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes) |
| macOS 27.3 beta 2 把“控制其他应用”的授权拆细，按目标应用授予，并有与 Safari / WebKit 应用交互的已知问题 | [macOS 27.3 发行说明](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes) |
| macOS 自带的 bash 3.2 读 `$name` 时逐字节问 C 库“这是不是字母或数字”（`isalnum`），没有“只认 ASCII”的保护，所以名字在哪里结束取决于语言环境怎样看待 127 以上的字节。脚本里变量后面紧跟非 ASCII 字符时必须写成 `${name}` | [subst.c](https://raw.githubusercontent.com/apple-oss-distributions/bash/main/bash-3.2/subst.c)（`param_expand`）、[general.h](https://raw.githubusercontent.com/apple-oss-distributions/bash/main/bash-3.2/general.h)（`legal_variable_char`）、[chartypes.h](https://raw.githubusercontent.com/apple-oss-distributions/bash/main/bash-3.2/include/chartypes.h)（`ISALNUM`） |
| GitHub 的 `releases/latest` 不包含预发布 | [REST API 描述](https://raw.githubusercontent.com/github/rest-api-description/main/descriptions/api.github.com/api.github.com.yaml) |

### 本地实测（Chromium 158，Linux，2026-11-28）

用 `ci/beacon.py` 与 `Resources/verify.html`，以不同的 `TZ` 启动浏览器：

| 条件 | 结果 |
|---|---|
| `TZ=Asia/Tokyo` | 首个脚本、主线程、四类 Worker（URL、blob、Shared、Service）、跨站 iframe、`document.lastModified` 全部是东京时区 |
| `TZ=Europe/Kyiv`、`TZ=Asia/Kolkata` | 引擎报告的名称是 `Europe/Kiev`、`Asia/Calcutta`（ICU 的规范名）。所以比较时区必须按别名等价，不能比字符串 |
| `TZ=GMT+8` | `Intl` 报告 `+08:00`（偏移 −480 分钟），而 `document.lastModified` 给出 +480 分钟：ICU 与 libc 对 POSIX 偏移写法的符号理解相反。这类写法必须拒绝 |
| 进程 `TZ=Asia/Tokyo`，再用 DevTools 协议把时区覆盖成 `America/Los_Angeles` | 主线程、Worker、iframe 都是洛杉矶；`document.lastModified` 仍是东京。它反映的是进程时区，页面级或引擎级的覆盖都改不到它，所以验证页用它作为“原生通道” |

这些结果来自 Linux 上的 Chromium；macOS 上的各浏览器由实验 S2 重测。

## 5. 实验结果

托管 runner 上 SIP 是关闭的（`csrutil status` 实测），job 运行在图形登录会话里（`launchctl managername` 为 `Aqua`）。所以下面的结果是上界：SIP 开启的真实 Mac 上的行为要以应用内自检为准。

| 实验 | 系统 | 结果 |
|---|---|---|
| S0 环路 | macOS 15.8.2、26.7.2、27.0.1 | **通过**。工作流文件可以直接推送；每个 job 的结果都发布到了 `ci-results`；故意失败的分支没有取消其他分支，它自己的报告也发布了；试建的预发布可以匿名下载且校验和一致，随后连同 tag 一起删除 |
| S0 构建机 | Xcode 16.4（Swift 6.1.2）、26.6（6.3.3）、27.2（6.4.2） | 三台都能编译、打包并通过 ad-hoc 签名校验；三份产物在三个系统上都能经 LaunchServices 启动。此后只用 Xcode 27.2 构建，它与 Linux 一侧同为 Swift 6.4 |
| S1a 环境 | 同上三个系统 | **通过**。带着 `TZ=Asia/Tokyo` 启动后，Foundation 报告 `Asia/Tokyo`，libc 报告 JST（+32400 秒）；不带时两者都是 UTC。三条启动路径结果相同：`open --env`、由另一个经 LaunchServices 启动的进程调用 NSWorkspace、沙盒化的应用。被启动的进程父进程是 launchd（pid 1） |
| S1b XPC | 同上三个系统 | **通过**，并且把两个变量分开了：只给 `TZ` 时，应用自己是东京时区，但 WKWebView 里的网页仍是 UTC；只给 `__XPC_TZ` 时，应用自己是 UTC，网页是东京时区。两个都给，两处都是东京时区。所以两个变量缺一不可 |
| S1b 附带 | 同上三个系统 | `TZFILE` 与 `TZ` 同时存在时，系统自带的 Foundation 仍然采用 `TZ`（与开源版 CoreFoundation 的查找顺序不同） |
| S1b 沙盒 | 同上三个系统 | 沙盒化的应用（带 `com.apple.security.network.client` 权利）里，WKWebView 的网页同样是东京时区 |
| S2 浏览器 | 同上三个系统 | **通过**（Chrome 158、Edge 158、Firefox 160、Safari 27）。带环境冷启动后，首个脚本、主线程、四类 Worker（URL、blob、Shared、Service）、跨源 iframe 和 `document.lastModified` 在三个时区（Asia/Tokyo、Europe/Kyiv、America/New_York）下全部对应目标时区；不带环境时全部是 UTC。四个浏览器的环境都可读回（SIP 关闭），父进程都是 launchd。对 `TZ=Europe/Kyiv`，Chrome 与 Edge 报告的名字是 `Europe/Kiev`，Firefox 与 Safari 报告 `Europe/Kyiv`。runner 上这三个第三方浏览器带隔离属性，实验前先去掉，否则首次启动停在 Gatekeeper 的对话框 |
| S3 读回 | 同上三个系统 | SIP 关闭时，探针、访达、Dock 的环境都可读。SIP 开启时的情况只能在真实的 Mac 上记录 |
| S4 会话环境 | 同上三个系统 | **通过**（runner 的 job 在图形会话里，`launchctl managername` 为 Aqua）。由经 LaunchServices 启动的进程执行 `launchctl setenv TZ` 与 `__XPC_TZ` 之后，不带环境启动的应用（`open`、NSWorkspace、沙盒化的应用）读到会话里的时区，WKWebView 的网页也是；启动时显式给出的另一个时区胜出；`unsetenv` 之后新启动的应用回到原状。所以范围 B 可以构建，仍需每台 Mac 自己的金丝雀放行 |
| S5 退出 | 同上三个系统 | **通过**。`terminate()` 被接受；四个浏览器每个 4 次退出，全部在 3 s 内完成（最慢的是 Firefox，2.7 s）。（这一行原先还写着“这段时间的 TCC 日志里没有与本工具有关的记录”，不算数：CI 脚本库里有个叫 `log` 的函数遮住了系统的 `log` 命令，那条查询从未执行。修正后的记录见下面“隐私日志”一行。）拒绝退出的夹具被如实报告为“已接受但未退出”，没有任何升级动作。runner 上 TCC 已预授权，是否出现授权提示只能在真实的 Mac 上确认 |
| S10 系统时区 | 同上三个系统 | **通过**。系统时区从 America/New_York 改到 Asia/Tokyo 之后：用 `TZ` 钉在原时区的进程（改之前启动的和改之后启动的）仍是原时区，libc、Foundation 和 WKWebView 都是。不带 `TZ` 的进程实时跟随：改之前启动、一直在运行的探针，Foundation 与 libc 都变成了东京时区；Chrome、Firefox、Safari 里改之前就打开的页面再次上报时已是东京时区，新建的 Worker 和新开的标签页也是 |
| S2b Electron | 同上三个系统 | **通过**（Electron 45.5，Chromium 156）。带 `TZ` 启动时，主进程（Node）报告 Asia/Tokyo，渲染进程的主线程、Worker、Service Worker 和 `document.lastModified` 也都是；不带时全部是 UTC |
| S2c 时区名对照 | 同上三个系统 | **通过**。对 Europe/Kyiv / Europe/Kiev 与 Asia/Kolkata / Asia/Calcutta 两组名字：无论把哪个名字放进 `TZ`，每个浏览器报告的名字都和系统真的设在该时区时一样——Chrome 总是报告 `Europe/Kiev`、`Asia/Calcutta`，Firefox 与 Safari 总是报告 `Europe/Kyiv`、`Asia/Kolkata`。系统自己的列表（`systemsetup -listtimezones`，与 Foundation 的已知标识一致）两个 Kyiv 名字都有，而 Kolkata 只有 `Asia/Calcutta`；`systemsetup` 不接受 `Asia/Kolkata`，也不接受 `UTC`（接受 `GMT`） |
| S12 IP 服务 | 同上三个系统 | **通过**。回显：`checkip.amazonaws.com`（纯文本）、`www.cloudflare.com/cdn-cgi/trace` 与 `1.1.1.1/cdn-cgi/trace`（`ip=` 行）、`whatismyip.akamai.com`、`api.ipify.org`（纯文本，`?format=json` 时是 `{"ip": …}`）、`ipv4.icanhazip.com` 都能解码。定位：`get.geojs.io`（`timezone`、整数 `asn`）、`ipinfo.io`（`timezone`、`org` 以 `AS<编号>` 开头）、`ipwho.is`（`timezone.id`、`connection.asn`）给出单一时区与 ASN；`free.freeipapi.com` 的 `timeZones` 是整个国家的时区列表，不能单独用来定时区；`reallyfreegeoip.org` 对脚本返回 403 的人机验证页；`ipapi.co` 返回 429。runner 没有 IPv6，IPv6 回显没有测到 |

| S6 修复（夹具） | 同上三个系统 | **通过**。真实的 App 管理一个行为可控的夹具（探针的改名副本），每个场景从全新的状态目录开始：工具启动后不误伤自己的产物；换时区不触发任何重启；`auto` 规则下的冷启动 2 秒内被修复且只修复一次；`ask` 规则下只提示，错误时区运行时拒绝投递（退出码 4）；别人用自己的参数启动的第二实例被标注且不被退出；拒绝退出的目标从不被强制，取消后回到“待重启”，用户自己退出后照承诺重开；退出后自己重生的目标修两次即“已暂停”；工具在退出与重开之间被 `kill -9`，下次启动补上重开；强制“环境不可读”时靠台账判断，自己的产物不被当成冷启动；`restore` 关闭一切、不退出任何应用。夹具没有 Dock 图标，冷启动 2 秒内修复同时说明对 `runningApplications` 的键值观察有效 |
| S6 浏览器 | 同上三个系统 | **通过**（Chrome 158、Edge 158、Firefox 160、Safari 27，各用日常 profile）。工具带链接启动：页面是目标时区。换时区后不重启，请求重启后：新进程、新时区；Chrome 与 Edge 的页面随会话回来（`--restore-last-session`），Firefox 与 Safari 在默认设置下不回来。`auto` 规则下从外部带链接冷启动：5–13 秒内被修复为目标时区且只修复一次；触发冷启动的那个链接，**Chrome 与 Edge 保留**（退出请求等到应用启动完成才发，这个标签页已经进了会话，重开时随会话回来），**Firefox 与 Safari 不保留**（默认设置下不恢复上次会话）。带独立 profile 的第二实例被标注为外部实例，主实例重启时它不受影响。macOS 15.8.2 上的 Chrome 起初过不了冷启动修复：退出请求在进程启动后 0.15 秒发出，它既不退出，也不理会之后重复的请求（“重复请求”的规则因此加上，但单靠它无效）；改为“等应用启动完成再请求”之后，三个系统上四个浏览器全部通过 |
| 应用内自检 | 同上三个系统 | **通过**（真实的 App 经自己的命令行启动，`doctor --session --browsers`）。金丝雀：带时区启动后 libc、Foundation、WKWebView 都是目标时区，不带时是真实时区；环境可读回；优雅退出 0.1 s；会话变量被继承、显式值胜出、撤销后干净。浏览器：Chrome、Edge、Firefox 各起一个带独立 profile 的实例，Safari 在未运行时启动，四者的首个脚本、主线程、四类 Worker、跨源 iframe 和 `document.lastModified` 全部是目标时区；结果由 App 自己的回环服务器收取（`Sources/ZCCore/VerifyServer.swift`，POSIX socket，与 Linux 上的测试是同一份代码）；自检结束后没有留下浏览器进程和文件 |
| S11 安装与卸载 | 同上三个系统 | **通过**。用发布用的 `install.sh` / `uninstall.sh`，由系统自带的 `/bin/bash`（3.2.57）运行，App 装到 `/Applications`、状态目录在默认位置：全新安装后 App 在运行且只有一个实例；已安装版本的自检通过；`autostart on` 注册登录项成功（ad-hoc 签名下 `SMAppService.mainApp` 可用，后台项数据库里是 enabled）；以管道方式（与 `curl … \| bash` 相同）在运行中的旧版本上原位更新：旧进程交接退出、新进程应答、设置保留、不留旧包；随后三种卸载——更新后几秒内直接卸载（同样以管道方式）、先退出再卸载、App 已被移走再卸载——之后，`~/Library` 里名字带 zonecloak / zcprobe 的文件、偏好域、会话变量、进程四项相对安装前都没有新增。App 已被移走时卸载器以 3 退出并指出登录项要手动移除（没有 App 就没有办法注销它） |
| 安装脚本在系统 bash 下的测试 | 同上三个系统 | **通过**。`ci/tests/test_scripts.py`（假 Mac 上的 134 个用例，覆盖失败与回滚路径）用系统的 bash 3.2 在 `en_US.UTF-8` 与 `C` 两种语言环境下各跑一遍 |
| 隐私日志 | 同上三个系统 | 端到端运行结束后，取这段时间里隐私服务（TCC）的全部日志（约 5000 行），留下所有涉及本工具的请求（每条请求的完整记录：问的是哪项权限、谁问的、怎么答的）。结果：涉及本工具、探针和夹具的请求每次运行 82–123 条，**全部是“输入监听”权限的预检**（`kTCCServiceListenEvent`，`preflight=yes`，答复是“尚未决定”）——每个 AppKit 进程启动时由它自己和 WindowServer 各查一次，是例行查询，不会弹窗。**以本工具为发送方的 Apple 事件授权请求：0 条**，尽管这段时间里工具多次请求四个浏览器退出并重开它们。所以在这三个系统上，优雅退出（`NSRunningApplication.terminate()`）和经 NSWorkspace 的启动都不经过“自动化 / Apple 事件”这道授权。27.3 拆细了“控制其他应用”的授权，那里是否不同只能在真实的 Mac 上看。原始记录在 `ci-results` 各次运行的 `logs/tcc-e2e-*.txt` |

附带发现：

- **安装器第一次真机运行就在最后一行提示上崩溃**（`versionï: unbound variable`）。实测：runner 的步骤运行在 `en_US.UTF-8` 下（“终端”默认也是）；在这个语言环境里，系统的 bash 3.2 把 `$v` 后面紧跟的全角冒号的第一个字节并进了变量名，在 `C` 语言环境里则读得正确（成因见 §4 的 bash 一行）。两个脚本共 15 处这样的写法，5 处在“把旧版本放回去”的路径里；全部改成 `${name}`，并加了静态检查。Linux 上的 bash 5 看不出这个问题，所以脚本测试现在也在 macOS 上跑。
- **两个实例与“旧进程没有退出”**。安装器原先先 `open` App、随即调用 `status`；这时锁还空着，命令行又以 `open -n` 拉起一个。后到的实例等锁（最多 3 秒），先到的若在这 3 秒内退出（装完立刻更新或卸载），后到的就接手，成为一个没人知道的常驻进程，脚本于是等不到“进程消失”。修正后的规则见 §3“一个状态目录只有一个 App”；修正后的运行里，每次启动都只有一个实例（App 的日志记录了每个实例的进程号与启动缘由）。
- **重复的退出请求会被答“没发出去”**（macOS 27.0.1 上的 Edge，一次）：它退出用了两秒多，测试用的短超时下第二次请求恰好落在这段时间里；引擎把这个回答当成“拒绝”，取消了该应用的自动修复，随后的冷启动因此只提示、不修复。规则见 §3。
- **后台项数据库留什么**（27.0.1，`sfltool dumpbtm`）：注册后是 `[enabled, allowed, notified]`；由 App 注销并卸载后，条目还在，状态变成 `disabled`；App 被直接移走而没有注销时，条目仍是 `enabled`，指向已经不存在的路径——所以卸载器在这种情况下要提示用户到“登录项”里手动移除。
- **发布路径评审之后的规则**（每条都有测试，`ci/tests/test_ci.py` 与 `ci/tests/test_scripts.py`）：
  - 发布只出自完整矩阵：`VERSION` 去掉 `-dev` 时，如果 `ci/plan.json` 还留着实验用的收窄（少于三个系统、只跑端到端的一部分、故意失败的分支），计划阶段直接失败。标签已存在而没有对应的发布、或留着一个传到一半的草稿，同样不发布。
  - 没有运行的不算通过：端到端里因超时或浏览器缺失而没跑的场景记为失败；自检命令的退出码不作数，CI 读报告本身——每一行都得是通过或信息，四个浏览器各有一行通过；上一个场景留下的 App 不肯退出、或留下崩溃报告，都算失败。
  - 发布说明里的安装命令由发布脚本按本次的仓库与版本填入，并核对 README 里是同一条；发布之后在 macOS 上按这条命令原样安装、自检、卸载一遍（不带重试：重试会把下载的前一段再往管道里写一次）。
  - 安装器：只运行在 Info.plist 里写明自己是 ZoneCloak 的副本；旧版本退出之后、替换之前若被打断或无法继续，把它重新拉起；应答的若是别处的另一份副本，如实告知而不是报“已安装”；只清理自己留下的临时副本（名字是进程号）。
  - 卸载器：App 不在两个“应用程序”文件夹里并不等于不在了——Spotlight 找得到别处的副本时停下，请用户让那一份自己还原；同时清掉系统为 App 在该用户私有缓存与临时目录里建的文件夹。
  - 验证页：跨源 iframe 是从 `localhost` 这个名字取的，而名字不一定落在本服务器上（同一台 Mac 上别的用户可以监听同一端口的另一个回环地址），所以 iframe 端口有自己的令牌，能投递结果的那个令牌只发往 `127.0.0.1`。**已知局限**：Chrome、Edge、Firefox 的验证页地址是作为启动参数传入的，同一台 Mac 上的其他用户能从进程列表里读到它；在 0.1.0 里这只可能影响自检报告中那个浏览器的一行。
- **经系统退出**（活动监视器的“退出”、注销走的那条路；此前所有脚本都只用工具自己的 `quit`）。在改动之前的代码上实测（15.8.2、26.7.2、27.0.1）：那时工具在回答“稍后”之前就先给了最终答复，这不在 Apple 文档写明的顺序之内，但 AppKit 接受了它——空闲时进程 0.1 秒内消失；有重开在途时，重开做完、等重启的命令得到成功的回答，然后进程消失。仍然改成了文档写明的顺序（§3），因为另有两处确实会出错的地方只能靠它避免：注销分支里重入终止请求，以及退出事件在一轮收件箱处理当中到来时的互相等待。改动之后，同样的两步在三个系统上照样通过。
- **自检的会话变量被留下之后**（三个系统）：自检把时区放进登录会话的那几秒里用 `kill -9` 结束工具，变量确实留在会话里（会话变量活得比设置它的进程长，这正是范围 B 的前提），记账文件里有它的两条记录。随后（a）工具下一次启动，或（b）不启动工具、由命令行执行 `restore`，都在几秒内把两个变量收回并清掉记录。（b）同时说明：同一登录会话里由命令行进程执行的 `launchctl unsetenv` 作用于那个会话。
- **“应用已结束”要问内核**（27.0.1，每次运行）：探针请求工具退出后轮询 `NSRunningApplication.isTerminated`；工具用约 6 秒做完在途的重开后进程已经消失（`kill -0` 失败），这个属性在随后至少 24 秒里仍是 `false`。15.8.2 与 26.7.2 上、以及 27.0.1 上进程立刻退出的情形，没有这个现象；原因不明。产品里凡是等别的应用退出的地方（自检的浏览器与金丝雀、对“还在启动”的应用推迟发出的退出请求）因此同时看进程是否还在（`kill(pid, 0)` 报 `ESRCH`）；引擎本来就只按内核的进程表判断，不受影响。此前记下的“Safari 27 偶尔 20 秒内不退出”有可能部分是这个现象，改动之后由 CI 重新记录。
- **更新之后的登录项**（三个系统，S11）：管道方式原位更新之后，登录项状态仍是 `enabled`。这次更新装的是同一个构建（代码哈希没变）；不同构建之间的更新要到有第二个版本时才测得到。
- **运行中删掉状态目录**（三个系统）：实例在 5–6 秒内自行退出，没有把目录重建回来；下一条命令拉起的新实例不认识之前的规则。
- **bash 3.2 与中断的一个竞态**（15.8.2，测试桩，一次）：没有设 trap 的 shell 在等子进程时收到中断，若子进程恰好在那一刻正常结束，它会认为中断已由子进程处理而继续运行。安装脚本自己设了 trap，不受影响；用 shell 循环冒充被等待命令的测试桩受影响，已加 trap。
- **卸载后的登录项**：App 在运行或不在运行时卸载，三个系统上后台项数据库里 ZoneCloak 的条目都变成 `disabled`（不在运行时是命令行自己做的还原）。读这个数据库要整条读：26.7.2 上紧挨着的下一条属于 runner 镜像自带的代理，处于开启状态，按“匹配行前后若干行”截取会把它算进来。
- **WKWebView 的辅助进程留下的目录**：探针里的网页视图运行过之后，系统在该用户的私有缓存与临时目录（`getconf DARWIN_USER_CACHE_DIR`、`DARWIN_USER_TEMP_DIR`）里留下 `com.apple.WebKit.Networking+<包标识>` 与 `com.apple.WebKit.WebContent+<包标识>`；卸载器一并清除。`~/Library` 之下没有留下任何东西。
- **Firefox 的退出可以超过 6 秒**（26.7.2，一次，旁边开着带独立 profile 的第二个实例）。端到端测试对夹具用 6 秒的短超时，对真实浏览器改用产品自己的 20 秒。
- CI 脚本库里的 `log` 函数遮住了系统的 `log` 命令：此前每次运行“收集”的统一日志都只是这个函数的回显，S5 的 TCC 查询也从未执行。两处都改为按完整路径调用。
- runner 的系统时区是 `UTC`（`/etc/localtime` 指向它），Foundation 把它叫作 `GMT`，JavaScript 引擎报告 `UTC`。所以判断“报告的名字是不是系统自己的时区”时，UTC 与 GMT 两组名字按同一个时区处理；它们都不能作为目标时区（目标只能是地名）。
- macOS 27.0.1 上，Safari 在刚启动 2–3 秒时被要求退出，10 秒后仍未退出（一次）；改为等它完成启动再多等 1 秒后请求，之后的运行里都在 5 秒内退出。自检因此给实例一点时间，并把退出等待放宽到 20 秒，中途礼貌地再请求一次，仍然绝不强制。之后在 27.0.1 上又见过一次：等它启动完成后请求了两次，20 秒内没有退出，再等 30 秒也没有（窗口正常显示着验证页，没有任何对话框）。自检在报告里如实写明 `instance=left-running` 并把它留着；CI 只把“留下了却没说”算作失败，遇到时对那个进程采样，留作查明原因的材料。
- macOS 26.7.2 上，LaunchServices 有一次对 Edge 的启动请求回答“失败”，而 Edge 随后照常出现（一次）。所以启动回调报告的失败不是最终结论：自检继续等页面，并按“参数里带着本次的 profile 目录”认领实例，这同时也是退出它之前的归属证明。
- 命令行往收件箱写请求时先写临时文件再改名；App 一侧列目录与读文件之间文件可能已被改名，这种“消失的临时文件”不算异常。

另一条附带发现：一个带隔离属性、从未打开过的应用，经 NSWorkspace 启动时照样弹出 Gatekeeper 的首次打开对话框（即使 `promptsUserIfNeeded = false`），在用户回答之前完成回调不会到来。所以引擎不能无限期等待一次启动的回调。

由 S10 得出的规则：范围 C 下，原生应用和 Chrome、Firefox、Safari 在系统时区变化后不需要重启；Edge 与 Chrome 同属 Chromium，按同类处理（未单独测）；其余应用没有证据，仍提示重启。

由 S12 得出的默认端点：时区取 `geojs`、`ipinfo`、`ipwho.is` 中任意两家一致的结果，`freeipapi` 只用来核对“该时区在它给的列表里”，另外两家不进默认列表。

## 6. 待裁决的问题

| 实验 | 问题 | 失败时的退路 |
|---|---|---|
| S6 余项 | 浏览器自重启（`chrome://restart`、Firefox 更新后重启）之后落在哪个状态 | 按“环境可读则如实判断，不可读则只提示”处理（见 §3） |
| S7 | 隐藏启动是否真的不出窗口、不提前联网 | 该浏览器不提供保温 |
| S8 / S9 | 各策略键是否生效、能否干净撤销 | 隐藏对应的键 |
| S11 余项 | 设置窗口与完整菜单的截图、DMG 的安装路径（随 M3） | — |
| 登录项 | 原位更新到**另一个构建**（ad-hoc 签名，代码哈希变了）之后登录项是否仍然有效（同一构建重装后仍有效，见 §5）；从“登录时打开”列表里删除后 `SMAppService` 报告什么状态。工具启动时不再重写它（§3） | 更新会丢登录项的话：更新后提示重新执行 `autostart on`，或由安装器代为执行。菜单与状态显示的是系统报告的状态，所以丢了会看得见 |

只能在真实的 Mac 上确认的：高于 CI 最高版本的系统上的行为、SIP 开启时的环境可读性、27.3 的“控制其他应用”授权是否涉及优雅退出、更新与卸载时的“App 管理”权限（终端改动或删除已安装的 App 是否被拦下）、登录项在 App 被移走之后登录时会发生什么、注销通知相对于各应用退出的先后。

## 7. 不做的事

root 助手、代码注入、关闭 SIP、修改应用包、伪造 CoreLocation、强制杀进程、自动重启未列入规则的应用、改写浏览器 profile 内的文件、遥测、后台联网检查更新。
