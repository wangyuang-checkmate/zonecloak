# ZoneCloak

> **状态：开发早期，尚无可安装的版本。** 下面描述的是设计目标；每项能力在对应的实验通过之前都不算数。

ZoneCloak 是一个 macOS 菜单栏工具，让你选中的应用在启动时就带着指定的时区。

浏览器扩展只能改页面里的 `Date` 和 `Intl`，够不到浏览器以外的应用，也改不到页面的第一批脚本和部分 Worker。ZoneCloak 换了一个层面：进程的时区在它出生时由环境决定，所以由工具来启动应用，并在启动时把时区交给它。应用自己读到的就是目标时区，不需要在页面里覆盖任何接口。

## 它做什么

- **按应用规则**：每个应用可以设为跟随当前时区、固定某个时区，或保持真实时区。
- **三种范围**：只管选中的应用；整个登录会话（实验性）；或配合你手动修改的系统时区，把“保持真实”的应用钉回原时区。
- **看门狗**：应用若在工具之外被启动，工具会提示，或按你的设置让它退出并以目标时区重开一次。只做优雅退出，从不强杀。
- **一键还原**：工具对外做的每一处改动都有记录，可以全部撤回。
- 可选：跟随 VPN 出口同步时区、Chrome / Edge / Firefox 的 WebRTC 策略加固。

## 它不做什么

- 不伪造定位，不改 IP，不是反取证工具。刻意检查的本机应用仍然能看出端倪。
- 不注入代码，不需要 root，不关闭 SIP，不修改任何应用的文件。
- 不联网上报任何数据。

## 系统要求

Apple 芯片的 Mac，macOS 15 或更新。

## 文档

- [设计说明](docs/DESIGN.md)：机制、引擎规则、已核实的事实及来源、待实验裁决的问题。
- [CI 约定](ci/README.md)：构建与实验是怎么在 GitHub Actions 上跑的。

## English summary

ZoneCloak is a macOS menu bar tool that gives the apps you choose a time zone at launch. A process
takes its time zone from its environment when it starts, so the tool starts (or restarts) the app
and hands it the zone; nothing is patched inside pages or apps. It is at an early stage and there is
no installable release yet. Requirements: Apple silicon, macOS 15 or later. See
[docs/DESIGN.md](docs/DESIGN.md) (in Chinese) for the design and the list of verified facts.

## 许可证

[MIT](LICENSE)
