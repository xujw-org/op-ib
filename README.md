# op-ib

基于 **OpenWrt / ImmortalWrt / iStoreOS** 官方 ImageBuilder（25.x+ APK 架构）组装的 x86-64 与 NanoPi 固件仓库。

本仓库独立维护，构建、发布与配置均不跟随上游仓库；上游项目仅作为 ImageBuilder 来源与参考，并在下方鸣谢。

## 特性

- **三上游**：OpenWrt、ImmortalWrt、iStoreOS 均可构建 x86-64 固件；NanoPi 系列默认使用 OpenWrt（`OpenWrt-Matrix.yml` 亦支持选择 ImmortalWrt）
- **默认网络与升级保护**：管理地址 `http://10.1.1.2` / `https://10.1.1.2`（`255.255.255.0`，`luci-ssl` 支持 HTTP/HTTPS 并存，HTTPS 下支持现代浏览器剪贴板 API），强制 `proto=static` 并配置 `ip6assign=60`；上游未生成 LAN 或只给了 DHCP 时首次开机自动补全网桥与静态地址，主机名使用各上游默认；全部首次初始化脚本带持久化哨兵与存量设备升级兜底，**保留配置 `sysupgrade` 不会覆写用户既有网络、密码、语言或服务设置**
- **首次开机本地化**：自动初始化简体中文 LuCI 界面（`zh_cn`）、`Asia/Shanghai` 时区与国内 NTP 服务器，预装 Vantage 主题与全部配套中文语言包
- **ttyd 网页终端**：`http://10.1.1.2:7681`，默认调用 `/bin/login` 需系统账号密码登录并启用 Origin 校验
- **插件与代理**：
  - 透明代理核心：HomeProxy（`sing-box`）、Nikki（`mihomo`）、DAE Universe（`honk` / `dae` eBPF 透明代理）全平台全量内置，**默认均未启用——请勿同时开启多套透明代理核心，以免端口、nftables 或 eBPF 钩子冲突**
  - 内核 eBPF 差异说明：ImmortalWrt 25.12 官方内核原生内置 `/sys/kernel/btf/vmlinux`、`CONFIG_KERNEL_BPF_EVENTS` 与 `CONFIG_KERNEL_KPROBES`（构建时自动排除外部 `vmlinux-btf`）；官方 OpenWrt 25.12 预编译内核不含 `BPF_EVENTS`/`KPROBES`（影响 `dae`/`honk` 基于 kprobe 的进程名分流 `pname` 等能力），启动服务 `opib-tuning` 会在无内核 BTF 时自动维护 `/usr/lib/debug/boot/vmlinux-$(uname -r)` 软链
  - 其余预装：FlowCone（非 ImmortalWrt）、WireGuard（含 QR 码生成）、ZeroTier、SQM（CAKE / FQ_Codel）、NATMap-T、Bandix、AP-Modem、ARP 绑定、AirConnect、DDNS（含 Cloudflare）、UPnP、3cat、tinyproxy（HTTP/HTTPS，默认未启用，自动绑定 LAN IP 并允许 LAN 网段）、FileManager、PartExp、irqbalance
  - 注意：`SQM` 重载重建 `tc qdisc` 时可能影响挂载在同一网卡上的 TC eBPF 组件（FlowCone / dae / honk），调整 SQM 后建议同步重载对应 eBPF 服务
- **Full-Cone NAT**：OpenWrt 与 iStoreOS 默认使用 **FlowCone**（eBPF / TCX）提供 UDP Full-Cone NAT；ImmortalWrt 默认启用原生 firewall4 `nft_fullcone` 并排除 FlowCone，避免双重并发处理 UDP conntrack
- **底层优化**：TCP BBR 拥塞控制（沿用内置 `fq_codel`）；按内存合理封顶网卡 RX/TX Ring Buffer（防止 TX Bufferbloat 抵消 SQM/BBR）并独立开启 `adaptive-rx`/`adaptive-tx`；独立 `/etc/init.d/opib-tuning` 服务负责 Intel `intel_pstate` / AMD `amd-pstate-epp` 调频、动态 `zram` `vm.swappiness` 与 4–8 MiB QUIC/WireGuard Socket 缓冲区；多核设备默认开启 `packet_steering` 与 `irqbalance`；固件内写入 `/etc/opib-release` 记录仓库提交、构建日期与跳包清单
- **固件格式与恢复工具**：仅产出 `squashfs` 格式 `img.gz`（x86 为 `combined-efi` UEFI/BIOS 混合启动镜像，NanoPi 为 `sysupgrade` 镜像）及配套 `.img.gz.sha256` 校验文件；内置自主维护的 `/usr/bin/fuck` 工具（支持交互确认、`-y` 与 `--dry-run`，保留 `/overlay/work`、`uci-defaults` whiteout、`dropbear` SSH 密钥、`system` 哨兵与核心应用配置）
- **X86 驱动与特性层**：Intel 1G/2.5G/10G/40G、Realtek（统一使用 Linux 6.12 主线 `kmod-r8169` + USB `r8152`，显式排除 `kmod-r8125`/`kmod-r8168`）、Mellanox 10G/25G、VirtIO / VMXNet3、Intel 核显（i915 DRM）与 Intel/AMD CPU 微码；可选特性层位于 `profiles/features/`（`usb-tethering`、`no-igpu`）
- **NanoPi**：支持 R2S / R2C / R3S / R4S，适配 PWM 温控风扇驱动（**注意：NanoPi R4S 官方 OpenWrt 仅支持 4GB LPDDR4 版本，1GB DDR3 版本无法启动**）

## 支持设备与产物

| 设备 | Target/Subtarget | Profile | 默认 Rootfs | 产物前缀 | 说明 |
| :--- | :--- | :--- | :---: | :--- | :--- |
| **X86** | `x86/64` | `generic` | `1024 MiB` | `openwrt-` / `immortalwrt-` / `istoreos-` | 定时 + 手动 |
| **NanoPi R2S** | `rockchip/armv8` | `friendlyarm_nanopi-r2s` | `512 MiB` | `openwrt-` | 仅手动触发 |
| **NanoPi R2C** | `rockchip/armv8` | `friendlyarm_nanopi-r2c` | `512 MiB` | `openwrt-` | 仅手动触发 |
| **NanoPi R3S** | `rockchip/armv8` | `friendlyarm_nanopi-r3s` | `512 MiB` | `openwrt-` | 仅手动触发 |
| **NanoPi R4S** | `rockchip/armv8` | `friendlyarm_nanopi-r4s` | `512 MiB` | `openwrt-` | 仅手动触发；**仅限 4GB LPDDR4** |

产物命名示例（每个镜像均附带同名 `.sha256` 校验文件）：

```text
openwrt-x86-64-25.12.6-2026-12-05-squashfs-combined-efi.img.gz
openwrt-x86-64-25.12.6-2026-12-05-squashfs-combined-efi.img.gz.sha256

immortalwrt-x86-64-25.12.2-2026-12-05-squashfs-combined-efi.img.gz
istoreos-x86-64-snapshot-2026-12-05-squashfs-combined-efi.img.gz

openwrt-nanopi-r4s-25.12.6-2026-12-05-squashfs-sysupgrade.img.gz
```

## 构建与维护入口

| 入口 | 上游 / 用途 | 触发方式 |
| :--- | :--- | :--- |
| `X86-OpenWrt.yml` | OpenWrt x86-64 | 定时（`1-28/3` 02:00 UTC）+ 手动（支持 `publish` 干跑开关） |
| `X86-ImmortalWrt.yml` | ImmortalWrt x86-64 | 定时（`1-28/3` 06:00 UTC）+ 手动（支持 `publish` 干跑开关） |
| `X86-iStoreOS.yml` | iStoreOS x86-64（`snapshot`） | 定时（`1-28/3` 10:00 UTC）+ 手动（支持 `publish` 干跑开关） |
| `NanoPi-OpenWrt.yml` | NanoPi OpenWrt（可选 `ALL`/`R4S`/`R3S`/`R2S`/`R2C`） | 仅手动触发（支持 `publish` 干跑开关） |
| `OpenWrt-Matrix.yml` | 统一矩阵入口（自选 `upstream`、`targets`、`version`、`publish`） | `workflow_call` + 手动触发 |
| `Maintenance.yml` | 清理旧 Release（每上游保留 10 个，豁免 `istoreos-snapshot`）、按平台每 tag 保留最新 3 个构建日期资产、清理 14 天前运行日志 | 每周一 01:15 UTC + 手动（支持 `dry_run`） |
| `Keepalive.yml` | 双周保活定时工作流（每月 1、15 日；45 天无提交兜底） | 每月 1、15 日 + 手动 |
| `Lint.yml` | ShellCheck、`actionlint`、`targets.json`、重包、LF 换行与权限位校验 | Push / PR + 手动 |

每次构建从对应上游官方源与 `QiuSimons/OpenWrt-Add` 解析包版本，校验上游 ImageBuilder `sha256sums` 与固定入库的第三方源公钥。瞬时下载失败会先重试再判定缺包；若某非关键第三方插件因上游内核 ABI 差异无法安装，会跳过对应顶层包及配套中文包、写入 `/etc/opib-release` 与 GitHub Step Summary 告警；若核心必选包（`luci`、`dnsmasq-full`、`ethtool`、`kmod-fs-f2fs`、`f2fsck`）缺失或单轮大面积失败，则立即熔断报错。

## 本地构建

需要 `x86_64` Linux（或 WSL2 / 容器）+ Bash，宿主机依赖：`curl tar zstd make git sed gawk findutils file rsync unzip jq sha256sum`（`--dry-run` 模式仅需 `bash curl jq/python3 git`）。

```bash
# OpenWrt x86-64
./scripts/build.sh x86 64 generic packages.x86_64 25.12 openwrt

# ImmortalWrt x86-64
./scripts/build.sh x86 64 generic packages.x86_64 25.12.2 immortalwrt

# iStoreOS x86-64（滚动源，版本固定为 snapshot）
./scripts/build.sh x86 64 generic packages.x86_64 snapshot istoreos

# NanoPi R4S（OpenWrt，多板共享同一 rockchip/armv8 ImageBuilder 与 dl/ 缓存）
./scripts/build.sh rockchip armv8 friendlyarm_nanopi-r4s packages.rockchip 25.12 openwrt

# 预览解析版本、URL 与最终包清单（不下载不编译）
./scripts/build.sh --dry-run x86 64 generic packages.x86_64 latest openwrt

# 启用可选特性层（如 USB 网络共享、为虚拟机/AMD 主机剥离 Intel i915 核显）与追加/排除包
FEATURES="usb-tethering,no-igpu" EXTRA_PACKAGES="htop -luci-app-upnp" ROOTFS_PARTSIZE=512 \
  ./scripts/build.sh x86 64 generic packages.x86_64 latest openwrt

# 清理全部本地缓存与产物
./scripts/build.sh --clean
```

产物与 `.sha256` 校验文件写入 `artifact/`，同目标的共享工作目录位于 `build_<upstream>_<version>_<target>_<subtarget>/`。

## 目录结构

```text
profiles/
  targets.json             目标元数据单一事实来源（CI 与 build.sh 共用）
  packages.{common,x86_64,rockchip}  通用与平台包清单（应用与汉化成对编排）
  upstream.{openwrt,immortalwrt,istoreos}  上游声明式覆写
  features/*.list          可选特性层（usb-tethering、no-igpu）
files/
  etc/apk/keys/            固定入库的第三方 APK 源公钥
  etc/uci-defaults/        有序首次初始化脚本（zzz-{05,10,20,30,40}-opib-*）
  etc/init.d/opib-tuning   独立硬件/调频/BTF 软链/zram 与 Socket 缓冲调优服务
  etc/hotplug.d/net/       物理网卡 Ring Buffer 与 Coalesce 调优
  etc/sysctl.d/            BBR、zram page-cluster 与 Socket 缓冲区基线
  usr/bin/fuck             交互式安全 overlay 重置脚本
scripts/
  resolve-version.sh       统一上游版本解析与 APK 边界校验
  build.sh                 统一固件构建入口
.github/
  dependabot.yml           GitHub Actions 依赖周检
  workflows/               构建、矩阵、维护、保活与静态检查工作流
```

## 上游与鸣谢

本项目能够构建，依赖以下上游项目与社区：

| 上游 | 用途 |
| :--- | :--- |
| [OpenWrt](https://github.com/openwrt/openwrt) | 官方 ImageBuilder、软件包与 LuCI |
| [ImmortalWrt](https://github.com/immortalwrt/immortalwrt) | ImageBuilder 与软件包 |
| [iStoreOS](https://github.com/istoreos/istoreos) | ImageBuilder 与软件包（KoolCenter 分发） |
| [QiuSimons/YAOF](https://github.com/QiuSimons/YAOF) | 本仓库的起点与早期构建脚本参考 |
| [QiuSimons/OpenWrt-Add](https://github.com/QiuSimons/OpenWrt-Add) | 第三方签名 APK 源与早期脚本参考 |

同时感谢以下社区维护者与项目：

- [coolsnowwolf](https://github.com/coolsnowwolf)
- [Lienol](https://github.com/Lienol)
- [NoTengoBattery](https://github.com/NoTengoBattery)
- [tty228](https://github.com/tty228)
- [destan19](https://github.com/destan19)
- [jerrykuku](https://github.com/jerrykuku)
- [lisaac](https://github.com/lisaac)
- [rufengsuixing](https://github.com/rufengsuixing)
- [ElonH](https://github.com/ElonH)
- [NateLol](https://github.com/NateLol)
- [kiddin9](https://github.com/kiddin9)
- [AmadeusGhost](https://github.com/AmadeusGhost)
- [1715173329](https://github.com/1715173329)
- [vernesong](https://github.com/vernesong)

## 许可证

本仓库脚本与配置采用 GNU General Public License v3.0 许可，详见 [LICENSE](LICENSE)。发布的固件镜像聚合了 OpenWrt / Linux（GPLv2）、ImmortalWrt / iStoreOS 及 `QiuSimons/OpenWrt-Add` 中包含的 GPLv3 / AGPLv3 等开源软件，对应源码可从上述上游仓库获取。
