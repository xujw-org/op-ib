<div align="center">

# op-ib

基于 **OpenWrt / ImmortalWrt / iStoreOS** 官方 ImageBuilder（25.x+ APK 架构）自动组装的 x86-64 与 NanoPi 软路由固件仓库

[![Lint](https://img.shields.io/github/actions/workflow/status/xujw-org/op-ib/Lint.yml?branch=25.12&style=flat-square&label=Lint&logo=githubactions&logoColor=white)](https://github.com/xujw-org/op-ib/actions/workflows/Lint.yml)
[![X86-OpenWrt](https://img.shields.io/github/actions/workflow/status/xujw-org/op-ib/X86-OpenWrt.yml?branch=25.12&style=flat-square&label=X86-OpenWrt&logo=openwrt&logoColor=white)](https://github.com/xujw-org/op-ib/actions/workflows/X86-OpenWrt.yml)
[![X86-ImmortalWrt](https://img.shields.io/github/actions/workflow/status/xujw-org/op-ib/X86-ImmortalWrt.yml?branch=25.12&style=flat-square&label=X86-ImmortalWrt&logo=githubactions&logoColor=white)](https://github.com/xujw-org/op-ib/actions/workflows/X86-ImmortalWrt.yml)
[![X86-iStoreOS](https://img.shields.io/github/actions/workflow/status/xujw-org/op-ib/X86-iStoreOS.yml?branch=25.12&style=flat-square&label=X86-iStoreOS&logo=githubactions&logoColor=white)](https://github.com/xujw-org/op-ib/actions/workflows/X86-iStoreOS.yml)

[![Releases](https://img.shields.io/github/v/release/xujw-org/op-ib?style=flat-square&label=Releases&color=brightgreen)](https://github.com/xujw-org/op-ib/releases)
![Architecture](https://img.shields.io/badge/Arch-x86--64%20%7C%20Rockchip%20ARMv8-0078D4?style=flat-square)
![Package Manager](https://img.shields.io/badge/OpenWrt-25.12%2B%20APK-00B5E2?style=flat-square)
[![License](https://img.shields.io/github/license/xujw-org/op-ib?style=flat-square&color=blue)](LICENSE)

[快速上手](#quick-start) · [上游选型](#upstream) · [支持设备](#devices) · [预装插件](#packages) · [底层优化](#tuning) · [刷机与重置](#flash) · [自动化工作流](#workflows) · [本地构建](#local-build) · [常见问题](#faq) · [鸣谢](#credits)

</div>

> [!NOTE]
> 本仓库独立维护，构建脚本、发布周期与默认配置均不跟随上游仓库；上游项目仅作为 ImageBuilder 来源与参考，并在文末鸣谢。

---

<a id="quick-start"></a>

## ⚡ 快速上手（默认配置速查）

刷入并首次启动后，可通过以下默认参数直接接入并管理路由器：

| 配置项 | 默认值 / 行为说明 |
| :--- | :--- |
| **管理后台** | `http://10.1.1.2` 或 `https://10.1.1.2`（内置 `luci-ssl`，HTTP / HTTPS 并存且不强制跳转；HTTPS 下支持现代浏览器剪贴板 API） |
| **LAN 网络与 DHCP** | 固定 LAN IP `10.1.1.2` / `255.255.255.0`（强制 `proto=static`），DHCP 地址池 `100`–`249`（租期 `12h`），IPv6 `ip6assign=60`（RA + DHCPv6 服务端）；单网口设备首次开机自动将唯一物理口划入 LAN 防止失联 |
| **账号与主机名** | 默认用户 `root`，登录密码与主机名沿用各上游默认设定；首次登录后建议立即设置高强度密码 |
| **网页终端（ttyd）** | `http://10.1.1.2:7681`（仅监听 `@lan`，强制调用 `/bin/login` 密码鉴权并启用 Origin 校验） |
| **界面与时间** | 默认简体中文 LuCI 界面 + **Vantage** 主题，时区 `Asia/Shanghai`（`CST-8`），内置国内 NTP（阿里云、腾讯云、`cn.ntp.org.cn`、Apple） |
| **固件元信息** | SSH 登录后执行 `cat /etc/opib-release` 可查看当前固件对应的仓库提交、构建日期与跳包记录 |

> [!TIP]
> **保留配置升级安全**：全部首次初始化脚本（`zzz-{05,10,20,30,40}-opib-*`）均写入 `system.opib_state.*` 持久化哨兵，并对存在 `/etc/dropbear/dropbear_*_host_key` 的存量设备自动兜底。**保留配置执行 `sysupgrade` 不会覆写**你既有的网络、密码、语言或服务配置。

---

<a id="upstream"></a>

## 🧭 三大上游选型对比

仓库内置三套上游构建配置，可根据个人需求直接选择对应 Release：

| 对比维度 | OpenWrt | ImmortalWrt | iStoreOS |
| :--- | :--- | :--- | :--- |
| **版本策略** | `25.12.x` 官方稳定版 | `25.12.x` 社区稳定版 | `snapshot` 滚动更新（KoolCenter 分发） |
| **支持平台** | x86-64、NanoPi R2S / R2C / R3S / R4S | x86-64（NanoPi 可通过 Matrix 手动构建） | x86-64 |
| **Full-Cone NAT** | **FlowCone**（eBPF / TCX 实现） | 原生 firewall4 `nft_fullcone`（自动排除 FlowCone） | **FlowCone**（eBPF / TCX 实现） |
| **内核 BTF / eBPF** | 预编译内核不含 `BPF_EVENTS`/`KPROBES`（由 `vmlinux-btf` + `opib-tuning` 补全软链），**不支持 `dae`/`honk` 基于 kprobe 的 `pname` 进程名分流** | **原生内置** `/sys/kernel/btf/vmlinux`、`BPF_EVENTS` 与 `KPROBES`（构建时自动排除外部 `vmlinux-btf`），完整支持 `dae`/`honk` | 附带外部 `vmlinux-btf` + `opib-tuning` 软链维护 |
| **适用场景** | 追求官方上游原汁原味与长期稳定 | **推荐**：重度使用 `dae`/`honk` eBPF 分流与原生 Full-Cone NAT | 习惯 iStoreOS 生态与快速迭代特性 |

---

<a id="devices"></a>

## 📦 支持设备与产物说明

所有目标的元数据统一定义在 [`profiles/targets.json`](profiles/targets.json)，由构建脚本与 GitHub Actions 共同读取：

| 设备 | Target / Subtarget | Profile | 默认 Rootfs | 产物前缀 | 镜像格式 | 构建策略 |
| :--- | :--- | :--- | :---: | :--- | :--- | :--- |
| **X86** | `x86/64` | `generic` | `1024 MiB` | `openwrt-` / `immortalwrt-` / `istoreos-` | `squashfs-combined-efi.img.gz` | 定时 + 手动 |
| **NanoPi R2S** | `rockchip/armv8` | `friendlyarm_nanopi-r2s` | `512 MiB` | `openwrt-`（Matrix 可选 `immortalwrt-`） | `squashfs-sysupgrade.img.gz` | 仅手动触发 |
| **NanoPi R2C** | `rockchip/armv8` | `friendlyarm_nanopi-r2c` | `512 MiB` | `openwrt-`（Matrix 可选 `immortalwrt-`） | `squashfs-sysupgrade.img.gz` | 仅手动触发 |
| **NanoPi R3S** | `rockchip/armv8` | `friendlyarm_nanopi-r3s` | `512 MiB` | `openwrt-`（Matrix 可选 `immortalwrt-`） | `squashfs-sysupgrade.img.gz` | 仅手动触发 |
| **NanoPi R4S** | `rockchip/armv8` | `friendlyarm_nanopi-r4s` | `512 MiB` | `openwrt-`（Matrix 可选 `immortalwrt-`） | `squashfs-sysupgrade.img.gz` | 仅手动；**仅限 4GB LPDDR4** |

> [!IMPORTANT]
> 本仓库仅产出 **`squashfs`** 格式镜像（x86 为 UEFI / Legacy BIOS 混合 `combined-efi`，NanoPi 为 `sysupgrade`），且每个镜像均附带同名 `.sha256` 校验文件。**NanoPi R4S 官方 OpenWrt 仅支持 4GB LPDDR4 版本，1GB DDR3 版本无法启动。**

前往 [GitHub Releases](https://github.com/xujw-org/op-ib/releases) 下载最新镜像，产物命名格式如下：

```text
openwrt-x86-64-25.12.6-2026-12-05-squashfs-combined-efi.img.gz
openwrt-x86-64-25.12.6-2026-12-05-squashfs-combined-efi.img.gz.sha256

immortalwrt-x86-64-25.12.2-2026-12-05-squashfs-combined-efi.img.gz
istoreos-x86-64-snapshot-2026-12-05-squashfs-combined-efi.img.gz

openwrt-nanopi-r4s-25.12.6-2026-12-05-squashfs-sysupgrade.img.gz
```

---

<a id="packages"></a>

## 🧩 预装插件与硬件驱动

### 核心预装软件包

| 分类 | 包含组件（均配齐简体中文语言包） |
| :--- | :--- |
| **界面与主题** | `LuCI`、`luci-ssl`、`luci-theme-vantage`、`luci-app-vantage` |
| **透明代理核心** | `HomeProxy`（sing-box）、`Nikki`（mihomo）、`DAE Universe`（`honk` / `dae`）— **默认均未启用** |
| **网络与流量控制** | `dnsmasq-full`、`FlowCone`（非 ImmortalWrt）、`SQM`（CAKE / FQ_Codel）、`NATMap-T`、`Bandix`、`ARP 绑定`、`AP-Modem`、`tinyproxy`（默认未启用，自动绑定 LAN IP 与允许 LAN `/24`） |
| **VPN 与内网服务** | `WireGuard`（含 `qrencode` 二维码生成）、`ZeroTier`、`DDNS`（含 `ddns-scripts-cloudflare`）、`UPnP`、`3cat`、`AirConnect` |
| **系统、存储与运维** | `ttyd`、`FileManager`、`PartExp`、`ethtool`、`kmod-fs-f2fs`、`f2fsck`、`kmod-tcp-bbr`、`zram-swap`、`irqbalance`、`/usr/bin/fuck` |

> [!WARNING]
> **透明代理核心请勿同时启用**：`HomeProxy`、`Nikki`、`DAE Universe` 均默认内置且处于关闭状态。按需仅启用其中一套，**切勿同时开启多套透明代理核心**，以免造成端口占用、nftables 规则冲突或 eBPF 钩子异常。

### 硬件驱动与可选特性层

| 平台 | 内置驱动 / 微码清单 |
| :--- | :--- |
| **x86-64** | **Intel 网卡**：1G / 2.5G / 10G / 40G（`igc` / `igb` / `e1000e` / `i40e` / `iavf` / `ixgbe` / `ixgbevf`）<br>**Realtek 网卡**：统一使用 Linux 6.12 主线 `kmod-r8169` + USB `r8152` + `r8152-firmware`（显式排除 `kmod-r8125`/`kmod-r8168`/`kmod-usb-net-rtl8152-vendor`）<br>**Mellanox / 虚拟化**：`mlx4`、`mlx5`、`vmxnet3`<br>**核显与微码**：Intel `i915` DRM（`kmod-drm-i915` + `i915-firmware-dmc`）、`intel-microcode`、`amd64-microcode` |
| **NanoPi (Rockchip)** | `kmod-hwmon-pwmfan` PWM 温控风扇驱动 |

<details>
<summary>展开查看可选特性层（profiles/features/*.list，本地构建时按需启用）</summary>

| 特性层名称 | 文件路径 | 作用与包含条目 |
| :--- | :--- | :--- |
| `usb-tethering` | `profiles/features/usb-tethering.list` | 启用 Android（RNDIS / CDC-Ether）与 iOS（`usbmuxd` / `ipheth`）USB 网络共享支持 |
| `no-igpu` | `profiles/features/no-igpu.list` | 剥离 `-kmod-drm-i915` 与 `-i915-firmware-dmc`，适合纯虚拟机或 AMD 平台精简镜像 |

</details>

> [!NOTE]
> **SQM 与 TC eBPF 联动提示**：在 LuCI 中调整或重载 `SQM` 时，会重建对应网卡上的 `tc qdisc`，可能影响挂载在同一网卡上的 TC eBPF 组件（`FlowCone` / `dae` / `honk`）。修改 SQM 配置后建议同步重载对应 eBPF 服务。

---

<a id="tuning"></a>

## ⚙️ 底层网络与系统优化

- **拥塞控制与队列**：默认开启 TCP **BBR**（[`99-bbr.conf`](files/etc/sysctl.d/99-bbr.conf)），并保留 OpenWrt 内置的 `fq_codel` 队列管理以降低延迟抖动。
- **网卡 Ring Buffer 与中断合并**：热插拔脚本 [`01-maximize_nic_rx_tx_buffers`](files/etc/hotplug.d/net/01-maximize_nic_rx_tx_buffers) 按系统内存合理封顶 RX Ring Buffer（内存 < 1.5 GiB 时上限 `1024`，≥ 1.5 GiB 时上限 `2048`），并将 TX Ring 控制在适度范围（仅对 `< 512` 的默认值适度提升至不超过 `512`，避免 TX Bufferbloat 抵消 SQM/BBR），同时独立为物理网卡启用 `adaptive-rx` 与 `adaptive-tx`。
- **Socket 缓冲区与 ZRAM**：[`99-net-buffer.conf`](files/etc/sysctl.d/99-net-buffer.conf) 设定 `4 MiB` 默认上限（内存 ≥ 2 GiB 时由调优服务进一步提升至 `8 MiB`）以优化 QUIC / WireGuard 高吞吐表现；[`99-zram.conf`](files/etc/sysctl.d/99-zram.conf) 保持 `vm.page-cluster = 0`，配合动态 `vm.swappiness` 策略平衡响应速度。
- **CPU 调频、多核分发与引导调优**：独立系统服务 [`/etc/init.d/opib-tuning`](files/etc/init.d/opib-tuning) 在开机时自动开启 `intel_pstate`（`active` + `powersave` / `balance_performance` EPP）或 `amd-pstate-epp`（其余驱动切换至 `schedutil`）、修正 x86 设备常见 OEM 占位型号名称，并在缺少内置 BTF 时自动维护 `/usr/lib/debug/boot/vmlinux-$(uname -r)` 软链；多核设备首次开机自动启用 `packet_steering` 与 `irqbalance`。
- **构建链校验与容错熔断**：校验上游 ImageBuilder `sha256sums` 与固定入库的第三方 APK 源公钥（[`custom-feed.rsa.pub`](files/etc/apk/keys/custom-feed.rsa.pub)）；瞬时网络下载自动重试，非关键第三方包因内核 ABI 差异缺失时仅跳过对应包及中文包并记录至 `/etc/opib-release` 与 GitHub Step Summary，核心必选包（`luci`、`dnsmasq-full`、`ethtool`、`kmod-fs-f2fs`、`f2fsck`）缺失或单轮大面积失败会立即熔断中止。

---

<a id="flash"></a>

## 🛠️ 下载校验、刷机与安全重置

### 1. 校验镜像完整性

从 [Releases](https://github.com/xujw-org/op-ib/releases) 下载对应设备的 `.img.gz` 与同名 `.sha256` 文件后，建议先做校验：

```bash
# Linux / macOS / WSL
sha256sum -c openwrt-x86-64-*.img.gz.sha256
```

```powershell
# Windows PowerShell
Get-FileHash .\openwrt-x86-64-*.img.gz -Algorithm SHA256
Get-Content  .\openwrt-x86-64-*.img.gz.sha256
```

### 2. 全新写盘与保留配置升级

- **全新安装**：x86-64 或 NanoPi 设备可使用 Rufus、BalenaEtcher、Ventoy 或 `dd` 写入磁盘 / TF 卡（`.img.gz` 支持多数现代写盘工具直接写入，Proxmox VE 可先 `gzip -d` 解压后通过 `qm importdisk` 导入）：

  ```bash
  gzip -dc openwrt-x86-64-*.img.gz | dd of=/dev/sdX bs=4M status=progress conv=fsync
  ```

- **保留配置升级**：进入 LuCI「系统 → 备份与升级」，直接上传 `.img.gz` 并保持勾选保留配置即可。初始化哨兵与密钥检测兜底会自动跳过出厂覆写。

### 3. 安全重置 Overlay（`/usr/bin/fuck`）

仅适用于 `squashfs`（OverlayFS）固件。仓库内置交互式重置脚本 [`/usr/bin/fuck`](files/usr/bin/fuck)，可在清理残留插件数据与第三方修改的同时，自动保留 `/overlay/work`、`uci-defaults` whiteout、`dropbear` SSH 密钥、`system` 哨兵以及核心网络与常用应用配置：

```sh
# 预览将被删除的目录与文件（安全检查，不删文件不重启）
fuck --dry-run

# 交互式确认后执行清理并自动重启
fuck

# 跳过交互确认直接执行重置并重启（适用于非交互脚本）
fuck -y
```

---

<a id="workflows"></a>

## 🤖 GitHub Actions 自动化工作流

| 工作流 | 用途说明 | 触发周期（UTC / 北京时间） | 手动参数 |
| :--- | :--- | :--- | :--- |
| [`X86-OpenWrt.yml`](.github/workflows/X86-OpenWrt.yml) | 构建并发布 OpenWrt x86-64 固件 | 每月 `1-28/3` 日 `02:00 UTC`（`10:00 CST`） | `version`、`publish` |
| [`X86-ImmortalWrt.yml`](.github/workflows/X86-ImmortalWrt.yml) | 构建并发布 ImmortalWrt x86-64 固件 | 每月 `1-28/3` 日 `06:00 UTC`（`14:00 CST`） | `version`、`publish` |
| [`X86-iStoreOS.yml`](.github/workflows/X86-iStoreOS.yml) | 构建并发布 iStoreOS x86-64 固件（`snapshot`） | 每月 `1-28/3` 日 `10:00 UTC`（`18:00 CST`） | `publish` |
| [`NanoPi-OpenWrt.yml`](.github/workflows/NanoPi-OpenWrt.yml) | 构建 NanoPi R2S/R2C/R3S/R4S 固件 | 仅手动触发 | `board`（`ALL`/`R4S`/`R3S`/`R2S`/`R2C`）、`version`、`publish` |
| [`OpenWrt-Matrix.yml`](.github/workflows/OpenWrt-Matrix.yml) | 统一矩阵构建与 Release 原子发布入口 | `workflow_call` + 手动触发 | `targets`、`upstream`、`version`、`publish` |
| [`Maintenance.yml`](.github/workflows/Maintenance.yml) | 每上游保留 10 个 Release（豁免 `istoreos-snapshot`）、每平台每 tag 保留最新 3 个构建日期资产、清理 14 天前运行日志 | 每周一 `01:15 UTC`（`09:15 CST`）+ 手动 | `dry_run` |
| [`Keepalive.yml`](.github/workflows/Keepalive.yml) | 双周自动重新启用定时工作流并在 45 天无提交时保活 | 每月 1、15 日 `04:23 UTC`（`12:23 CST`）+ 手动 | — |
| [`Lint.yml`](.github/workflows/Lint.yml) | ShellCheck、`actionlint`、`targets.json`、重复包、LF 换行与执行权限校验 | Push（`25.12`/`main`/`master`）/ PR + 手动 | — |

---

<a id="local-build"></a>

## 💻 本地构建与进阶定制

需要 `x86_64` Linux（或 WSL2 / 容器）与 Bash 环境。完整构建宿主机依赖：`curl tar zstd make git sed gawk findutils file rsync unzip jq sha256sum`（仅运行 `--dry-run` 预览解析结果时仅需 `bash curl jq/python3 git`）。

```bash
# OpenWrt x86-64
./scripts/build.sh x86 64 generic packages.x86_64 25.12 openwrt

# ImmortalWrt x86-64
./scripts/build.sh x86 64 generic packages.x86_64 25.12.2 immortalwrt

# iStoreOS x86-64（滚动源，版本固定为 snapshot）
./scripts/build.sh x86 64 generic packages.x86_64 snapshot istoreos

# NanoPi R4S（OpenWrt；同目标共享同一 ImageBuilder 与 dl/ 缓存）
./scripts/build.sh rockchip armv8 friendlyarm_nanopi-r4s packages.rockchip 25.12 openwrt

# 仅预览版本解析结果、上游 URL 与最终合并包清单（不下载、不编译）
./scripts/build.sh --dry-run x86 64 generic packages.x86_64 latest openwrt

# 启用可选特性层并动态增删软件包、覆盖 rootfs 分区大小（MiB）
FEATURES="usb-tethering,no-igpu" EXTRA_PACKAGES="htop -luci-app-upnp" ROOTFS_PARTSIZE=512 \
  ./scripts/build.sh x86 64 generic packages.x86_64 latest openwrt

# 清理全部本地缓存与构建产物
./scripts/build.sh --clean
```

<details>
<summary>展开查看全部 CLI 参数、环境变量与仓库目录结构</summary>

### CLI 参数

| 参数 | 说明 |
| :--- | :--- |
| `-n`, `--dry-run`, `--print-config` | 解析上游版本并打印最终配置、ImageBuilder URL 与包清单，不执行下载或打包 |
| `-c`, `--clean` | 清理缓存与构建产物（单独使用清理全部；配合目标参数先清理对应目标） |
| `-f`, `--feature <name>` | 启用 `profiles/features/<name>.list` 中的可选特性层（可多次指定） |
| `-h`, `--help` | 打印帮助信息 |

### 环境变量

| 变量 | 说明 |
| :--- | :--- |
| `FEATURES` | 逗号或空格分隔的可选特性层名称（例如 `usb-tethering,no-igpu`） |
| `EXTRA_PACKAGES` | 空格分隔的追加或排除包列表（例如 `htop -luci-app-upnp`） |
| `ROOTFS_PARTSIZE` | 覆盖默认 rootfs 分区大小（MiB，默认读取 `profiles/targets.json`） |
| `BUILD_DATE` | 覆盖产物的 `YYYY-MM-DD` 日期戳 |
| `IB_CACHE_DIR` | 自定义本地 ImageBuilder 压缩包缓存目录 |
| `OPENWRT_MIRROR` / `IMMORTALWRT_MIRROR` / `ISTOREOS_MIRROR` | 覆盖对应上游镜像源地址 |

构建成品与 `.sha256` 校验文件统一输出至 `artifact/`，按上游/版本/目标隔离的工作目录位于 `build_<upstream>_<version>_<target>_<subtarget>/`。

### 仓库目录结构

```text
profiles/
  targets.json                             目标元数据单一事实来源（CI 与 build.sh 共用）
  packages.{common,x86_64,rockchip}        通用与平台软件包清单（应用与中文包成对编排）
  upstream.{openwrt,immortalwrt,istoreos}  上游声明式包增减覆写
  features/*.list                          可选特性层（usb-tethering、no-igpu）
files/
  etc/apk/keys/                            固定入库的第三方 APK 源公钥
  etc/uci-defaults/                        有序首次初始化脚本（zzz-{05,10,20,30,40}-opib-*）
  etc/init.d/opib-tuning                   独立硬件 / 调频 / BTF 软链 / zram 与 Socket 缓冲调优服务
  etc/hotplug.d/net/                       物理网卡 Ring Buffer 与 Coalesce 调优
  etc/sysctl.d/                            BBR、zram page-cluster 与 Socket 缓冲区基线
  usr/bin/fuck                             交互式安全 Overlay 重置脚本
scripts/
  resolve-version.sh                       统一上游版本解析与 APK 边界校验
  build.sh                                 统一固件构建与完整性校验入口
.github/
  dependabot.yml                           GitHub Actions 依赖每周自动检查
  workflows/                               构建、矩阵、维护、保活与静态检查工作流
```

</details>

---

<a id="faq"></a>

## ❓ 常见问题（FAQ）

<details>
<summary>1. 如何查看当前固件版本、仓库提交以及本次构建是否跳过过非关键软件包？</summary>

SSH 登录路由器后执行 `cat /etc/opib-release`，里面记录了构建上游、版本号、Git 提交 SHA、构建日期以及（如有）被跳过的非关键包清单；同时 GitHub Actions 每次构建的 Job Summary 也会摘要展示本次跳包情况。

</details>

<details>
<summary>2. 单网口设备（如单口小主机或单网卡虚拟机）刷机后是否会因为默认分配给了 WAN 而失联？</summary>

不会。`zzz-10-opib-network` 在没有除 WAN 以外的可用物理网口时，会自动触发单网口兜底逻辑，撤销 `wan`/`wan6` 占用并将该物理网卡绑定至 `lan`（固定 `10.1.1.2/24` 并开启 DHCP），确保随时可直连管理。

</details>

<details>
<summary>3. 为什么后台能看到 tinyproxy 服务但默认没有监听运行？</summary>

为了避免在未配置 ACL 或代理策略前意外暴露 HTTP 代理端口，固件内置了 `tinyproxy` 并预先配置好了监听 LAN IP 与仅允许 LAN `/24` 网段访问，但默认关闭自启；如有需要，直接在 LuCI 服务界面勾选启用即可。

</details>

<details>
<summary>4. GitHub Actions 构建日志中出现 packages.adb: No such file or directory 或 uci: command not found 警告正常吗？</summary>

正常，不影响固件使用：
- `packages/packages.adb: No such file or directory`：因为所有软件均通过远程 APK 源在线拉取，本地 `packages/` 目录为空时 `apk` 会先提示本地索引不存在，随后立即拉取远端索引正常装包。
- `uci/ubus/jsonfilter: command not found`：宿主机打包阶段扫描部分第三方 `init.d` 脚本时触发的提示，路由器真实启动后相关系统命令均完备。
- `grub-bios-setup: warning` / `mkfs.fat: Warning`：OpenWrt 官方 x86-64 `combined-efi` 打包流程的固有输出，UEFI 与 Legacy BIOS 均可正常启动。

</details>

---

<a id="credits"></a>

## 🙏 上游鸣谢与许可证

本项目能够顺利构建，离不开以下上游开源项目与社区基础设施：

| 上游项目 | 贡献与用途 |
| :--- | :--- |
| [OpenWrt](https://github.com/openwrt/openwrt) | 官方 ImageBuilder、核心软件包与 LuCI 框架 |
| [ImmortalWrt](https://github.com/immortalwrt/immortalwrt) | ImageBuilder、原生内核 BTF / Full-Cone 支持与软件包 |
| [iStoreOS](https://github.com/istoreos/istoreos) | ImageBuilder 与软件包（KoolCenter 分发） |
| [QiuSimons/YAOF](https://github.com/QiuSimons/YAOF) | 本仓库的起点与早期构建脚本参考 |
| [QiuSimons/OpenWrt-Add](https://github.com/QiuSimons/OpenWrt-Add) | 第三方签名 APK 源与早期脚本参考 |

同时感谢以下社区维护者与贡献者：
[coolsnowwolf](https://github.com/coolsnowwolf) · [Lienol](https://github.com/Lienol) · [NoTengoBattery](https://github.com/NoTengoBattery) · [tty228](https://github.com/tty228) · [destan19](https://github.com/destan19) · [jerrykuku](https://github.com/jerrykuku) · [lisaac](https://github.com/lisaac) · [rufengsuixing](https://github.com/rufengsuixing) · [ElonH](https://github.com/ElonH) · [NateLol](https://github.com/NateLol) · [kiddin9](https://github.com/kiddin9) · [AmadeusGhost](https://github.com/AmadeusGhost) · [1715173329](https://github.com/1715173329) · [vernesong](https://github.com/vernesong)

### 许可证

本仓库脚本与配置采用 GNU General Public License v3.0 许可，详见 [LICENSE](LICENSE)。发布的固件镜像聚合了 OpenWrt / Linux（GPLv2）、ImmortalWrt / iStoreOS 及 `QiuSimons/OpenWrt-Add` 中包含的 GPLv3 / AGPLv3 等开源软件，对应源码可从上述上游仓库获取。
