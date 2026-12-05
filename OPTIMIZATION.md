# op-ib 优化审计与落地清单

本文档整合自对本仓库 **CI/工作流与文档**、**构建脚本与软件包配置（`scripts/`、`profiles/`）**、**运行时覆盖层（`files/`）** 三个维度的全量审计结果，已完成跨层去重并按风险与收益分级，供维护者拍板决策与分批落地。

---

## 1. 概览与优先级统计

本次三路审计及上游实源码复核共梳理出 **44 项** 去重后的可执行优化项（首轮 39 项基础上，补充上游源码与跨层核查新增 5 项独立优化并深化修订 12 项既有条目，同时已同步剔除决定移除的 `microsocks`）：

| 优先级 | 定位说明 | CI / 工作流与文档 | 构建脚本与软件包 | 运行时覆盖层 | 跨层合并 | 合计 |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| **P0** | 严重缺陷 / 安全隐患 / 数据丢失 | 4 | 2 | 3 | 1 | **10** |
| **P1** | 高收益稳定性、安全与性能改进 | 3 | 5 | 5 | 4 | **17** |
| **P2** | 架构精简、可维护性与配置纠偏 | 3 | 2 | 4 | 4 | **13** |
| **P3** | 仓库卫生、脚本细节与开发体验 | 1 | 1 | 1 | 1 | **4** |
| **合计** | — | **11** | **10** | **13** | **10** | **44** |

核心痛点聚焦在四类问题：
1. **供应链与安全基线**：Workflow 表达式注入、浮动分支 Action、未校验 ImageBuilder/公钥/远端脚本、`99-ttyd` 默认免密且无 Origin 校验的 LAN root shell。
2. **数据丢失与静默故障**：`Cleanup-Release-Assets.yml` 跨平台清空 NanoPi 固件、`Cleaning.yml` 误删 `istoreos-snapshot` 滚动 tag、保留配置 `sysupgrade` 无条件覆写用户网络与安全配置、源拉取瞬时失败误剥离全部第三方插件/核心包、`/usr/bin/fuck`（`clean-overlay.sh`）挂载态误删 `work`、`uci-defaults` whiteout 与 `/etc/dropbear` 导致配置复活覆写及 SSH 失联。
3. **跨上游与跨平台隐患**：`intel_pstate` 调频无状态复核锁死最低频、`QiuSimons/OpenWrt-Add` 置顶引发 ImmortalWrt Realtek 驱动被剥离、缺失 BBR 启用配置、TX Ring 拉满导致 Bufferbloat、Windows/WSL 检出 CRLF 污染镜像、`vmlinux-btf` 离线安装缺失 `uname -r` 软链与三上游 eBPF 内核开关差异、QUIC 代理 UDP 缓冲区受限与多核中断均衡缺失。
4. **重复维护与架构膨胀**：版本解析与目标元数据多处复制粘贴、11 个工作流存在冗余与保留期矛盾、4 套代理核心全量内置。

---

## 2. 需先拍板的设计权衡项

以下 6 项涉及产品定位、默认行为或安全与便利性的取舍，建议在动手修改前先明确策略：

| # | 议题 | 现状与矛盾 | 可选方案 | 已拍板结论 |
| :-: | :--- | :--- | :--- | :--- |
| **D1** | **`99-ttyd` 免密 Root Shell vs 安全性** | `files/etc/uci-defaults/99-ttyd` 默认 `/bin/sh -l` 监听 `@lan:7681` 且无 `check_origin='1'`，存在局域网零认证接管与浏览器跨站 WebSocket 劫持（CSWSH）风险。 | **A（推荐）**：默认改为 `command='/bin/login'` + `check_origin='1'`，保留配置升级不覆写；<br>**B**：仅监听 `127.0.0.1` 经 LuCI 鉴权反代；<br>**C**：维持免密，但强制补 `check_origin='1'`、首次初始化哨兵并在文档显式警示风险。 | **已选 A（第一批已落地）**：改为 `/bin/login` + `check_origin='1'` 与首次初始化哨兵（见 P0-7、P0-8）。 |
| **D2** | **移除 `addition-trans-zh` 后的中文界面 / 时区 / 国内 NTP 策略** | `addition-trans-zh` 已删且 ImmortalWrt 排除 `-default-settings-chn`，`README.md:14` 仍宣称“首次开机初始化中文环境、国内 NTP 与镜像源”，而 `packages.common:7-29` 仍预装 23 个 `luci-i18n-*-zh-cn` 但无初始化脚本。 | **A（推荐）**：新增带升级哨兵的 `zzz-05-opib-locale`，首次开机写入 `luci.main.lang='zh_cn'`、`Asia/Shanghai` 与国内 NTP，并按实情修正镜像源描述；<br>**B**：放弃开箱中文化，删减冗余文档承诺并评估精简语言包。 | **已选 A（第三批已落地）**：新增 `zzz-05-opib-locale` 首启初始化中文、时区、国内 NTP 与 `redirect_https='0'`（见 P2-4）。 |
| **D3** | **4 套代理核心全量内置 vs 可选分层** | `packages.common:32-38` 对含 1GB RAM NanoPi 在内的全部设备同时内置 `homeproxy`（sing-box）、`nikki`（mihomo）、`dae`、`honk` 与 `vmlinux-btf`，额外增加 80–120 MB rootfs 且易冲突。 | **A（推荐）**：拆为 `profiles/features/proxy-*.list`，提供默认精简核心（或 1–2 套）+ 按需构建/参数选择；<br>**B**：仅 x86 保留全量，ARM64（NanoPi）默认精简；<br>**C**：维持全量，但明确文档提醒互斥且严格做 `vmlinux-btf` 内核 ABI 校验。 | **已选 C（第三批已落地）**：全平台维持 4 套全量内置，已落地 ImmortalWrt `-vmlinux-btf`、离线 BTF 软链、ABI 校验与互斥文档（见 P1-9）。 |
| **D4** | **ImmortalWrt 上 `nft_fullcone` 与 `luci-app-flowcone` 分工与文档纠偏** | `OpenWrt-Add` 打包的 `flowcone.config` 默认 `option enable_v4 '1'` 开机自启（`START=99`，注入 `10-flowcone.nft` pre-chain 与 TCX eBPF），与 ImmortalWrt 上 `99-fullcone` 开启的原生 `nft_fullcone`（同为 UDP Full-Cone NAT）开箱即**双重并发生效**；`README.md:17` 对两者协议分工描述与实际相反。 | **A（推荐）**：ImmortalWrt 默认仅启用原生 `nft_fullcone`（或 `fullcone='2'` 按 zone 启用）并默认不启用/不预装 `flowcone`，OpenWrt/iStoreOS 使用 `flowcone`；<br>**B**：全上游统一使用 `flowcone`，移除 `99-fullcone`。 | **已选 A（第二批已落地）**：ImmortalWrt 仅用原生 `nft_fullcone`（排除 `flowcone`），OpenWrt 与 iStoreOS 使用 `flowcone`，第三批同步修正文档（见 P2-12、P2-4）。 |
| **D5** | **x86 Linux 6.12 上 `kmod-r8125` vs 主线 `kmod-r8169`** | `packages.x86_64:11-12` 同时包含 `kmod-r8169` 与 `kmod-r8125`，在 Linux 6.12 上共同匹配 RTL8125 PCI ID（`10ec:8125`）存在探针竞争，且 ImmortalWrt 的 `Device/generic` 原生内置 `kmod-r8125`/`kmod-r8168`，叠加 `OpenWrt-Add` 置顶触发 ABI 冲突后被反向排除。 | **A（推荐）**：6.12 上统一使用主线 `kmod-r8169` + 固件，移除 `kmod-r8125` 并显式传入 `-kmod-r8125 -kmod-r8168`（仅从 `packages.x86_64` 删除无法剥离 ImmortalWrt 目标默认包）；<br>**B**：保留 out-of-tree `kmod-r8125`，隔离第三方源仅从各上游官方源安装并处理与 `r8169` 的驱动竞争。 | **已选 A（第二批已落地）**：统一使用主线 `kmod-r8169` 并显式排除 `-kmod-r8125 -kmod-r8168`，同时将第三方源后置（见 P1-6）。 |
| **D6** | **`/usr/bin/fuck`（`clean-overlay.sh`）重构入库 vs 回归原生 `firstboot`** | `scripts/build.sh:177-180` 拉取的 `clean-overlay.sh` 无交互确认、挂载态直接删 `/overlay/work`、误删 `/overlay/upper/etc/uci-defaults` whiteout 引发重启后 `99-*` 复活覆写网络并击穿 `system` 哨兵，且漏保 `/etc/dropbear` 与 `/etc/homeproxy`。 | **A（推荐）**：收归 `files/usr/bin/fuck` 自主维护，补交互确认/`-y`、保留 `work` 与 `uci-defaults` whiteout 及 `dropbear`/`system`/`homeproxy`；<br>**B**：移除 `/usr/bin/fuck`，文档引导使用 OpenWrt 标准 `firstboot -y && reboot` 或保留配置 `sysupgrade`。 | **已选 A（第二批已落地）**：收归 `files/usr/bin/fuck` 重写修复并移除构建期远端脚本下载（见 P0-10）。 |

> 另已拍板：**P2-6** 仅构建 `squashfs` 镜像（禁用 `ext4`，第二批已落地）；**P2-13** 补装 `luci-ssl`（保持 `redirect_https='0'` 兼顾 HTTP/HTTPS，第三批已落地）。

---

## 3. 详细优化清单（按优先级分级）

### P0 — 严重缺陷 / 安全隐患 / 数据丢失

- [x] **P0-1：消除 Workflow Shell 脚本注入风险与 `xargs` 转义副作用**
  - **涉及文件**：`.github/workflows/OpenWrt-Matrix.yml:12, 59-60, 115-116, 121, 153-158`
  - **现状与根因**：直接在 `run:` 的 bash 双引号中插值 `${{ inputs.version }}`、`${{ inputs.upstream }}`、`${{ inputs.targets }}` 及透传的 `needs.setup.outputs.version`、`matrix.*`，且 workflow 顶层持有 `contents: write`；`workflow_call` 的 `upstream` 为自由 `string`；第 116 行 `xargs` 会解析引号与反斜杠导致异常分词。
  - **具体优化方案**：所有 GitHub 表达式统一经 step `env:` 传入并用 `"$VAR"` 引用；对 `upstream` 做白名单校验（`openwrt|immortalwrt|istoreos`），对 `version` 做正则校验（`^[a-zA-Z0-9._-]+$`）；用纯 bash 参数展开或 `tr` 替代 `xargs`。
  - **预期收益**：彻底消除 CI 命令注入面与特殊字符引发的脚本异常。
  - **工作量/风险**：低 / 极低。

- [x] **P0-2：重构 `Cleaning.yml` 消除浮动分支供应链风险、静默吞错与误删 `istoreos-snapshot`**
  - **涉及文件**：`.github/workflows/Cleaning.yml:1-41`
  - **现状与根因**：① 3 个第三方 Action（`delete-older-releases@master`、`gha-remove-artifacts@main`、`delete-workflow-runs@main`）全指向可变主干分支，上游被篡改即带写权限执行；② 未声明 `permissions`，默认 token 收敛为只读时全部失败；③ 每步设 `continue-on-error: true` 掩盖鉴权/API/Node 故障；④ `delete-older-releases` 按 `created_at` 排序保留 20 个并 `delete_tags: true`，长期复用的滚动标签 `istoreos-snapshot` 最早创建，超 20 个点版本后将被连带删 Release 与 tag。
  - **具体优化方案**：移除 3 个第三方 Action——用 `upload-artifact` 原生 `retention-days` 替代 artifact 清理；与 `Cleanup-Release-Assets.yml` 合并改用 Runner 内置 `gh api`/Python，按上游分组保留 Release 并显式豁免 `istoreos-snapshot`；声明最小 `permissions` 并移除 `continue-on-error: true`。
  - **预期收益**：消除高危第三方供应链面、防止误删滚动 Release、让维护故障可观测。
  - **工作量/风险**：中 / 低（先跑 dry-run 验证再启用实际删除）。

- [x] **P0-3：修复 `Cleanup-Release-Assets.yml` 跨平台误删 NanoPi 固件 Bug**
  - **涉及文件**：`.github/workflows/Cleanup-Release-Assets.yml:58-70`
  - **现状与根因**：脚本在单个 tag 内仅按文件名日期分组并 `keep = sorted(groups)[-3:]`，未区分平台。由于 X86 与 NanoPi（R2S/R2C/R3S/R4S）共用 `openwrt-<version>` tag，X86 每 3 天定时构建一次，约 9 天内就会把手动构建的 NanoPi 固件全部删空。
  - **具体优化方案**：从文件名解析 `(platform, date)`（如 `x86-64`、`nanopi-r2s` 等），按 **每个 tag 下每个 platform 独立保留最近 3 个构建日期**；同时兼容归属同一构建日期的 `.sha256` 校验文件。
  - **预期收益**：修复手动构建的非定时平台资产被静默清空的数据丢失 Bug。
  - **工作量/风险**：低 / 低。

- [x] **P0-4：为 7 个调用方 Workflow 补齐最小 `permissions` 声明**
  - **涉及文件**：`.github/workflows/{X86-OpenWrt,X86-ImmortalWrt,X86-iStoreOS,R2S-OpenWrt,R2C-OpenWrt,R3S-OpenWrt,R4S-OpenWrt}.yml`、`.github/workflows/OpenWrt-Matrix.yml:41-42`
  - **现状与根因**：`OpenWrt-Matrix.yml` 声明了 `contents: write`，但 7 个调用方均未声明 `permissions`。GitHub Actions 规定被调用 workflow 权限不能高于调用方；仓库将默认 token 收敛为官方推荐的 Read-only 或他人 Fork 后，7 个入口必然直接报错无法启动。
  - **具体优化方案**：在调用方 workflow 显式声明所需最小权限（`contents: write`），并在仓库 Settings 将默认 `GITHUB_TOKEN` 设为 Read-only。
  - **预期收益**：符合最小权限原则，修复 Fork 与安全加固环境下的必然启动失败。
  - **工作量/风险**：极低 / 极低。

- [x] **P0-5：补齐构建期供应链与完整性校验（ImageBuilder、签名公钥、远端脚本）**
  - **涉及文件**：`scripts/build.sh:117-125, 130-132, 177-183`
  - **现状与根因**：① OpenWrt/ImmortalWrt ImageBuilder 下载后未校验同目录 `sha256sums`（及 `.asc`），损坏或遭篡改的归档会被直接解压并运行宿主机 `make image`；② `custom-feed.rsa.pub` 每次从与 `packages.adb` 同域的 `qiusimons.github.io/OpenWrt-Add` 动态拉取并直接打入 `/etc/apk/keys/`，无公钥固定/指纹校验，站点被控即击穿签名校验；③ `/usr/bin/fuck` 从浮动 `master` 拉取 `clean-overlay.sh` 并 `chmod +x` 成为固件内 root 清盘工具，无 commit SHA 与 SHA-256 校验（且该脚本自身存在严重运行期逻辑缺陷，见 **P0-10**）。
  - **具体优化方案**：下载 OpenWrt/ImmortalWrt 同目录 `sha256sums` 校验归档；将 `custom-feed.rsa.pub` 固定入库或校验固定 SHA-256 指纹；彻底禁止浮动分支拉取 `clean-overlay.sh`，按 **D6 / P0-10** 收归仓库自主维护或移除。
  - **预期收益**：闭合构建期最核心的供应链投毒与损坏归档风险。
  - **工作量/风险**：低 / 极低（更新上游公钥时同步更新哈希）。

- [x] **P0-6：修复源拉取瞬时故障误判为“包不存在”、增加关键包熔断保护并显式解耦 `f2fsck`**
  - **涉及文件**：`scripts/build.sh:247-250, 260-298`、`profiles/packages.common:63, 80-81`
  - **现状与根因**：① `download_failure_in_log` 仅在 `[ -z "$skipped" ]` 时触发（290–291 行），当 `OpenWrt-Add` 或上游 feed 索引瞬时 503/超时时，`apk` 同时输出下载错误与 20+ 个 `(no such package):`，导致 `skipped` 非空、绕过重试并把所有第三方插件全部静默剔除，下一轮“成功”产出空壳固件；② `download_failure_in_log` 仅匹配 `wget`/`opkg_download`/`HTTP/1.[01]`，遗漏 `apk` v3 原生网络错误（`temporary error`/`network error`/`DNS lookup`/`timed out`/HTTP2/502-504）；③ 无关键包保护，若 `dnsmasq-full` 被跳过而 `-dnsmasq` 保留，会产出无 DHCP/DNS 的断网固件（`luci` 同理）；④ `1024 MiB` 分区下 squashfs overlay 会格式化为 F2FS，但 OpenWrt `x86`/`rockchip` 默认仅安装 `mkf2fs`（不含 `/usr/sbin/fsck.f2fs`），当前全靠第三方源的 `luci-app-partexp` 间接拉入 `+f2fs-tools`，一旦 `partexp` 被跳过或精简，异常断电后 `fstools` 将无法修复 F2FS 而退回只读 `/tmp/root`。
  - **具体优化方案**：将下载/索引拉取失败检测提前到包剔除逻辑之前并补全 `apk` v3 网络错误正则；在 `profiles/packages.common` 紧邻 `kmod-fs-f2fs` 显式加入 `f2fsck`；定义 `REQUIRED_PACKAGES`（如 `luci`、`dnsmasq-full`、`ethtool`、`kmod-fs-f2fs`、`f2fsck`）与单轮跳过数量上限/整源失败熔断，触碰即 `die`。
  - **预期收益**：杜绝网络抖动或上游故障时静默发布“缺插件/断网/无 UI/掉电无法修复 F2FS”残缺固件。
  - **工作量/风险**：低 / 低。

- [x] **P0-7：为全部 `uci-defaults` 增加首次初始化哨兵（含存量设备升级兼容兜底），修复保留配置 `sysupgrade` 覆写用户配置**
  - **涉及文件**：`files/etc/uci-defaults/99-network:58-73`、`99-ttyd:4-11`、`99-fullcone:4-6`、`99-tinyproxy:9-13`
  - **现状与根因**：OpenWrt 保留配置 `sysupgrade` 后，新 ROM 中的 `/etc/uci-defaults/*` 会对已恢复的 `/etc/config/*` 重新执行。由于仓库每 3 天自动发版且 4 个脚本均无“已初始化”判定，升级后会强行：① 将自定义 LAN IP 重置为 `10.1.1.2/24`、删除旁路由 `gateway`/`dns` 并重开 `dhcp.lan`（导致管理失联与局域网私接 DHCP 冲突）；② 将用户已加密码或禁用的 `ttyd` 还原为免密 root shell 并重启；③ 覆写 `fullcone`/`tinyproxy` 自定义配置。
  - **具体优化方案**：① 将持久化哨兵写入本身就在 `base-files` `CONFFILES` 内的 `/etc/config/system`（切勿试图靠新固件 `/etc/sysupgrade.conf` 登记独立哨兵文件，因为 `sysupgrade` 备份阶段读取的是**旧固件**的保留清单并会用旧 `/etc/sysupgrade.conf` 覆盖新文件）；② **存量现网设备迁移兜底**：由于已刷旧版 `op-ib` 的设备尚无新哨兵，须在 `S10boot`（`uci-defaults` 执行时机）检查 `/etc/dropbear/dropbear_*_host_key` 是否已存在（全新刷机要到 `S19dropbear` 才生成密钥，而保留配置 `sysupgrade` 在 `preinit` 解包恢复后 `S10boot` 时密钥已存在），若已存在则直接补写哨兵并跳过破坏性重置，避免老用户首次升级仍被清配置；③ LAN 默认地址也可评估下沉至 `/etc/board.d/`（仅无 `/etc/config/network` 时触发）。
  - **预期收益**：彻底消除保留配置升级（含存量老设备首次升级）导致的断网、DHCP 冲突与安全加固回退。
  - **工作量/风险**：低 / 低。

- [x] **P0-8：加固 `99-ttyd` 默认免密且无 Origin 校验的 LAN Root Shell（高危 RCE / CSWSH）**
  - **涉及文件**：`files/etc/uci-defaults/99-ttyd:4-10`
  - **现状与根因**：默认将 `ttyd` 设为 `command='/bin/sh -l'` 明文监听 `@lan:7681`，未启用 `check_origin='1'` 或 `credential`。局域网内任意 IoT/访客设备可直接免密拿 root，且用户浏览器访问恶意页面或遇 DNS Rebinding 时可被跨站 WebSocket 劫持（CSWSH）直接向 `ws://10.1.1.2:7681/ws` 执行任意 root 命令。
  - **具体优化方案**：按权衡项 **D1** 执行——默认恢复 `command='/bin/login'` 并启用 `option check_origin '1'`（或仅监听 `127.0.0.1` 经 LuCI 鉴权反代）；同步更新 `README.md` 说明。
  - **预期收益**：堵住路由器最高危的局域网横向移动与浏览器跨站提权入口。
  - **工作量/风险**：极低 / 极低。

- [x] **P0-9：修复 `rc.local` 中 `intel_pstate` 调频缺少状态复核导致 CPU 锁死最低频 Bug，并兼顾 AMD `amd-pstate-epp`**
  - **涉及文件**：`files/etc/rc.local:9-20`
  - **现状与根因**：第 11–13 行尝试写 `active` 未校验是否生效，也未排除 `status=off`（`acpi-cpufreq`），随后第 14–16 行无条件把所有核设为 `powersave`。`powersave` 仅在 `intel_pstate=active`（或 AMD Linux 6.12 的 `amd-pstate-epp`）下动态调频，在 `passive`（无 HWP 旧 Intel/Atom/J1900）或 `acpi-cpufreq` 下会将 CPU **永久锁死在最低频（如 800 MHz）**；第 17–19 行亦未校验 `energy_performance_available_preferences` 且未静音错误输出；同时未适配 AMD Zen 处理器在 Linux 6.12 默认启用的 `amd-pstate-epp` 驱动。
  - **具体优化方案**：写入 `active` 后加 `2>/dev/null` 并二次复核 `[ "$(cat "$PSTATE_STATUS_FILE" 2>/dev/null)" = "active" ]`，仅确认 `intel_pstate=active` 或 `scaling_driver=amd-pstate-epp` 后才写 `powersave` 及经可用列表校验的 `balance_performance`；非上述驱动时保持内核默认或切 `schedutil`（并结合 P2-10 迁出 `rc.local`）。
  - **预期收益**：消除老旧/非 HWP Intel 软路由开机即降频锁死的严重性能退化，并统一优化 AMD 软路由能效。
  - **工作量/风险**：低 / 极低。

- [x] **P0-10：重构或退役 `/usr/bin/fuck`（`clean-overlay.sh`），消除挂载态删 `work`、whiteout 丢失致配置被重置与 SSH 锁死 Bug** *(跨层合并)*
  - **涉及文件**：`scripts/build.sh:176-180`、`README.md:107`（新增或移除 `files/usr/bin/fuck`）
  - **现状与根因**：审计上游 `clean-overlay.sh` 源码发现多处严重运行期缺陷：① `clean_except "$OVERLAY_DIR" 'upper|\.fs_state'` 在 `/` 仍挂载读写时直接 `rm -rf /overlay/work` 并删改 `/overlay/upper`，违反 Linux OverlayFS 规范（易引发 dcache 错乱与脏页回写覆盖）；② 未保留 `/overlay/upper/etc/uci-defaults`，删除首次开机生成的 `c 0,0` whiteout 后导致重启时 `/rom/etc/uci-defaults/*` 全部复活重跑，直接把该脚本第 41 行特意保留的 `/etc/config/network` 与 `dhcp` 再次重置为 `10.1.1.2/24`，并因删除 `/etc/config/system` 直接击穿 **P0-7** 的初始化哨兵；③ 保留了 `/etc/config/homeproxy` 却在 `/etc` 层漏保 `/etc/homeproxy`（丢失规则集与证书），删除 `/etc/dropbear`（仅用公钥登录的用户重启即 SSH 失联），删除 `ttyd`/`tinyproxy`/`upnpd`/`3cat`/`bandix`/`natmapt`/`luci` 配置；④ `[ -e "$item" ]` 未加 `[ -L "$item" ]` 漏删悬空软链，且无任何交互确认，误敲 `fuck` 即清盘并在 5 秒后重启。
  - **具体优化方案**：按权衡项 **D6** 落地——若保留则将脚本收归仓库 `files/usr/bin/fuck` 自主维护（强制 TTY 交互确认或显式 `-y`/`--force`、保留 `work` 与 `uci-defaults` whiteout 及 `dropbear`/`system`/`homeproxy`、修正 `[ -e "$item" ] || [ -L "$item" ]` 悬空软链判断，并移除 `build.sh` 远端下载）；若退役则直接删除 `build.sh:176-180` 并在 `README.md` 引导使用标准 `firstboot -y && reboot`。
  - **预期收益**：彻底消除误清盘、SSH 锁死、OverlayFS 挂载态损坏与 whiteout 丢失导致的配置重置。
  - **工作量/风险**：低 / 极低。

### P1 — 高收益稳定性、安全与性能改进

- [x] **P1-1：拆分独立 `publish` Job 消除并发发布 Release 竞态、正文错乱与过宽写权限**
  - **涉及文件**：`.github/workflows/OpenWrt-Matrix.yml:41-42, 169-199`
  - **现状与根因**：① 多目标矩阵（如 `X86,R2S,R4S`）并发向同一 `tag` 创建/更新 Release，首次建 tag 存在 HTTP 422 竞态；② Release 正文硬编码 `*combined-efi.img.gz：UEFI 启动镜像`（NanoPi 实为 `*sysupgrade.img.gz`），正文引用单个 `${{ matrix.name }}` 导致后完成 job 覆盖先完成说明，且第 193 行硬编码仓库 URL `xujw-org/op-ib`；③ 顶层 `contents: write` 让 `setup` 与运行外部工具的 `build` job 均持有写权限；`ncipollo/release-action@v1` 未钉死 commit SHA。
  - **具体优化方案**：将发布拆为独立下游 `publish` job（`needs: [setup, build]`，`if: always()` 配合产物存在校验），仅 `publish` 声明 `permissions: contents: write`（`setup`/`build` 降为 `contents: read`）；用 `actions/download-artifact` 汇总产物，改用 Runner 内置 `gh release`（或 SHA 固定 action）单次原子发布，并按实际产物动态生成说明（使用 `${{ github.repository }}`）。
  - **预期收益**：根除发布竞态与正文错乱、收缩写权限攻击面、减少第三方 Action 依赖。
  - **工作量/风险**：中 / 低。

- [x] **P1-2：合并双份版本解析逻辑、修复 Fallback 死代码与正则误匹配并补前置校验** *(跨层合并)*
  - **涉及文件**：`.github/workflows/OpenWrt-Matrix.yml:55-102, 107-125`、`scripts/build.sh:46-89, 144-145`
  - **现状与根因**：① CI 与 `build.sh` 复制维护了两份几乎相同且带同款 Bug 的版本解析代码及硬编码 `25.12`/`25.12.6`；② 两处均先将空/`latest` 改写为 `req="25.12"`，令 `${req:-25.12.6}` 成为死代码——当上游 HTTP 与 `git ls-remote` 均失败时会输出无效的 `"25.12"` 拼接出必 404 的 URL；③ `build.sh:62` `grep -qx` 缺 `-F --`（`.` 当通配符），第 75 行前缀匹配无点边界（`25.1` 可误中 `25.12.6`），仅发 `-rc` 的分支会落空；④ `curl` 缺超时、`git ls-remote` 可能选中尚未发布 ImageBuilder 的新 tag；`OpenWrt-Matrix.yml:124-125` 未拦截空矩阵及 `istoreos` + 非 `X86`（浪费 runner 和 `apt-get` 后才失败）。
  - **具体优化方案**：抽离单一脚本 `scripts/resolve-version.sh`（或 `build.sh --resolve-version`）供 CI 与本地共用；优先读取结构化元数据（如 `downloads.openwrt.org/.versions.json`）并加 `--connect-timeout`/`--max-time` 与 `curl -fsI` 可达性校验；修复 `-F --`、点号边界与有效回退/报错；在 `setup` 阶段前置校验 `targets` 非空与 `istoreos` 仅允许 `X86`。
  - **预期收益**：消除版本解析 404 隐患与双份代码漂移，非法输入秒级快速失败。
  - **工作量/风险**：低 / 极低。

- [x] **P1-3：CI 构建加速（ImageBuilder 缓存、精简 `apt-get`、移除无效 Checkout）**
  - **涉及文件**：`.github/workflows/OpenWrt-Matrix.yml:52-53, 139-146`
  - **现状与根因**：① `setup` job 当前未读取仓库文件却执行 `actions/checkout@v6`（若后续共用 `resolve-version.sh`/`targets.json` 则保留）；② 第 139–146 行每次安装已无用的 `qemu-utils`（提交 `83ed810` 已禁虚拟机镜像格式）及非 ImageBuilder 必需的 `libncurses5-dev`/`xsltproc`/`libssl-dev`；③ 无任何 `actions/cache`，固定点版本 OpenWrt/ImmortalWrt（150–250 MiB）与来自 `fw20.koolcenter.com` 的 iStoreOS（344 MiB）以及 NanoPi 多板并行每次全量重下解压。
  - **具体优化方案**：精简 `apt-get` 仅安装 `ubuntu-24.04` 确实缺失的 ImageBuilder 依赖；用 `actions/cache` 缓存下载归档——OpenWrt/ImmortalWrt 以 `upstream-target-subtarget-version` 为 key，iStoreOS 以 `curl -sI` 返回的 `ETag`/`Last-Modified` 为 key（既缓存又防陈旧）。
  - **预期收益**：单次构建提速约 30–90 秒，大幅降低外部镜像站下载失败率。
  - **工作量/风险**：中 / 低（注意 snapshot 缓存键防陈旧）。

- [x] **P1-4：全局补齐 `concurrency` 并发控制、`timeout-minutes` 护栏与 HTTP 请求超时**
  - **涉及文件**：`.github/workflows/*.yml`（全部 11 个工作流）、`.github/workflows/Cleanup-Release-Assets.yml:37, 45`
  - **现状与根因**：全部工作流均无 `concurrency`（手动与定时重叠触发会竞争同一 Release）与 `timeout-minutes`（默认 360 分钟）；`Cleanup-Release-Assets.yml` 中 `urllib.request.urlopen` 未传 `timeout`，网络挂起可阻塞 6 小时。
  - **具体优化方案**：按 `upstream`（或 `workflow + upstream`）为构建流加 `concurrency`（Release 流设 `cancel-in-progress: false` 排队防竞争），维护流独立分组；按 job 设合理 `timeout-minutes`（`setup: 5`、`build: 30`、`publish: 10`、维护类 `10`）；为 Python HTTP 请求加 `timeout=30` 与基础重试。
  - **预期收益**：杜绝并发发布冲突与异常挂死消耗大量 CI 配额。
  - **工作量/风险**：低 / 极低。

- [x] **P1-5：新增 `.gitattributes` 强制 LF，消除 Windows/WSL 本地构建与固件 CRLF 污染** *(跨层合并)*
  - **涉及文件**：仓库根目录（新增 `.gitattributes`），关联 `scripts/build.sh:173`、`files/**`、`profiles/**`、`README.md:64`
  - **现状与根因**：`git ls-files --eol` 显示索引虽为 `i/lf`，但 Windows 默认 `core.autocrlf=true` 会将 `scripts/build.sh`、`profiles/*` 与 `files/` 下 7 个文件中的 6 个检出为 CRLF。用户按 `README.md:64` 在 WSL/容器构建时不仅 `build.sh` 会报 `\r` 错误，且 `cp -af files/.` 会将带 `\r` 的 `uci-defaults`/`rc.local`/`hotplug.d` 打入固件，引发路由器 `/bin/sh` 执行失败、UCI 配置污染与 sysfs `EINVAL`。
  - **具体优化方案**：根目录新增 `.gitattributes`（如 `* text=auto eol=lf`，并对 `*.sh`、`*.yml`、`scripts/**`、`files/**`、`profiles/**` 显式声明 `text eol=lf`）。
  - **预期收益**：彻底保证跨平台 LF 一致，消除 WSL 本地构建与固件运行期 CRLF 故障。
  - **工作量/风险**：极低 / 极低。

- [x] **P1-6：隔离第三方源优先级并理顺 x86 Realtek 网卡驱动（`kmod-r8125` vs `kmod-r8169`）**
  - **涉及文件**：`scripts/build.sh:134-139, 227-244, 277-288`、`profiles/packages.x86_64:11-12`
  - **现状与根因**：① `build.sh:138` 将 `QiuSimons/OpenWrt-Add` 无标签置顶写入 `${IB_DIR}/repositories`，使其针对最新 OpenWrt 内核编译的 `kmod-r8125`/`kmod-r8168` 覆盖 ImmortalWrt 官方源匹配内核的驱动并触发 ABI 冲突，随后第 280–284 行追加 `-kmod-r8125 -kmod-r8168` 反而将 ImmortalWrt 原生驱动彻底剥离；② `packages.x86_64:11-12` 并存主线 `kmod-r8169` 与 `kmod-r8125`，在 Linux 6.12 上竞争同一 `10ec:8125` PCI ID；③ ImmortalWrt 的 `x86/64` `Device/generic` 原生 `DEVICE_PACKAGES` 已包含 `kmod-r8125` 与 `kmod-r8168`，仅从 `packages.x86_64` 删除无法移除它们。
  - **具体优化方案**：按权衡项 **D5** 明确驱动选型（推荐 6.12 统一使用主线 `kmod-r8169` + 固件，移除 `kmod-r8125` 并在 `PACKAGES` 显式追加 `-kmod-r8125 -kmod-r8168` 剥离目标默认包）；对 `OpenWrt-Add` 研究使用 APK 仓库标签（`@custom`）或按内核 ABI 一致性控制其 `kmod-*` 可见性，防止第三方源抢占上游内核模块。
  - **预期收益**：修复 ImmortalWrt x86 丢失 Realtek 驱动隐患，消除驱动探针竞争与无效重编。
  - **工作量/风险**：中 / 中（需在 OpenWrt 与 ImmortalWrt x86 实测验证）。

- [x] **P1-7：修复 `conflicting_packages_from_log()` 解析缺陷、间接依赖剔除漏洞与重试 5 轮空转死循环 Bug**
  - **涉及文件**：`scripts/build.sh:232-244, 265-289, 300-309`、`profiles/packages.common:37`
  - **现状与根因**：① 280–288 行即使 `-${pkg}` 已在前一轮加入 `$kept`，仍无条件记入 `conflict_skipped`，导致 `$kept` 与上轮 `$PACKAGES` 完全一致时依然白白空转完 5 轮 `make image`；② ImageBuilder 的 `-pkg` 仅从顶层请求列表（APK `world`）过滤该包，无法阻止其他顶层包通过依赖拉入它——当 `$PACKAGES` 请求的 `luci-app-flowcone`、`dae`、`honk` 间接依赖的 `kmod-*` 或库发生 ABI 冲突/缺失时，仅追加 `-kmod-*` 而保留上层插件仍会反复失败（加上无进展熔断后会直接中止整次构建而非跳过该插件）；③ 243 行 `sed "s/-${kernel_abi}.*//"` 未转义 `${kernel_abi}` 中的 `.`，242 行硬编码 `^kmod-.*-[0-9]` 遗漏 `vmlinux-btf` 与依赖链错误；239 行 `sed -n '/breaks:/,/satisfies:/p'` 缺尾标记会匹配到文件末；④ 265/280 行未加引号展开变量存在 glob 风险，循环内反复派生数百子进程。
  - **具体优化方案**：增加无进展熔断（`[ "$kept" = "$PACKAGES" ] && die ...`）；转义 `kernel_abi`，解析 `ERROR: unable to select packages:` 时追踪 `satisfies: world[<pkg>]` / `required by:` 反查并剔除触发冲突/缺依赖的顶层请求包（联动剔除对应 `luci-i18n-*-zh-cn`），覆盖 `vmlinux-btf` 与间接依赖链；改用 Bash 数组/关联数组管理包集合消除 glob 与子进程开销。
  - **预期收益**：避免冲突失败时浪费 5 倍 CI 时间，修复间接依赖冲突导致整包失败的解析盲区，提升脚本性能。
  - **工作量/风险**：低 / 低。

- [x] **P1-8：明确 APK 与 opkg（OpenWrt 24.10）兼容边界，消除半残兼容静默失败陷阱**
  - **涉及文件**：`scripts/build.sh:113, 122, 128-139, 182-191, 223-224, 249`、`profiles/packages.common:9`
  - **现状与根因**：脚本保留了 `*.tar.xz` 与 `opkg` 错误解析，工作流提示也允许输入 `24.10`，但 128–139、182–191 行完全硬编码 APK 路径与 `packages.adb`，`packages.common:9` 写死 25.x 专属的 `luci-i18n-package-manager-zh-cn`。传入 `24.10` 时第三方源无法注入，会导致报错或静默剥离全部第三方插件。
  - **具体优化方案**：解压后按 `${IB_DIR}/repositories` vs `repositories.conf`（或 `.config` 的 `CONFIG_USE_APK=y`）探测包管理器——若仅支持 25.x APK，遇 opkg 立即 `die` 明确报错并清理 opkg 死代码；若确实要支持 24.10，则按双栈分支处理 feed 注入、overlay 路径与 `luci-i18n-opkg-zh-cn` 映射。
  - **预期收益**：消除文档提示与脚本行为割裂导致的误用与静默残缺固件。
  - **工作量/风险**：低（显式拒绝）/ 中（双栈兼容）。

- [x] **P1-9：拆分 4 套冗余代理核心，修复 `vmlinux-btf` 离线安装软链缺失与三上游 eBPF 能力错配**
  - **涉及文件**：`profiles/packages.common:32-38`、`scripts/build.sh:199-204`、`files/etc/init.d/opib-tuning`（规划新增）
  - **现状与根因**：① 所有设备（含 1GB RAM 的 NanoPi R2S/R2C）全量内置 `luci-app-homeproxy`、`luci-app-nikki`、`dae`、`honk`（`luci-app-daeuniverse`）与 `vmlinux-btf`，额外占用 80–120 MB rootfs 且并发启用易引发端口/nftables/eBPF hook 冲突；② `OpenWrt-Add` 的 `vmlinux-btf` 在 ImageBuilder 离线安装（`IPKG_INSTROOT` 非空）时跳过创建运行期 `/usr/lib/debug/boot/vmlinux-$(uname -r)` 软链，而 `libbpf` 仅自动查找带 `$(uname -r)` 的版本化路径（不读裸 `vmlinux`），一旦路由器实际内核号与编译该包的 SDK 小版本不同（如 iStoreOS 或点版本差异），CO-RE 加载将直接失败；③ ImmortalWrt 25.12 官方内核已开启 `CONFIG_KERNEL_DEBUG_INFO_BTF=y`（自带 `/sys/kernel/btf/vmlinux`），再装面向 OpenWrt 编译的 `vmlinux-btf` 纯属冗余；④ 官方 OpenWrt 25.12 预编译内核默认未开启 `CONFIG_KERNEL_BPF_EVENTS` 与 `CONFIG_KERNEL_KPROBES`（`dae`/`honk` 基于 kprobe/tracepoint 的进程名分流 `pname` 等能力依赖这两项，ImmortalWrt 已开启）。
  - **具体优化方案**：按权衡项 **D3** 将代理套件拆为可选特性层（`profiles/features/proxy-*.list`）；在 ImmortalWrt 上显式排除 `-vmlinux-btf`；在启动脚本（如 `opib-tuning`）中检测 `[ ! -e /sys/kernel/btf/vmlinux ] && [ -f /usr/lib/debug/boot/vmlinux ]` 时自动补建 `ln -sf vmlinux "/usr/lib/debug/boot/vmlinux-$(uname -r)"`；核查 `vmlinux-btf` 跨上游内核 ABI 一致性并在文档清晰标注 OpenWrt 与 ImmortalWrt 的 eBPF 内核特性差异。
  - **预期收益**：大幅减小镜像体积、修复非匹配小版本下 CO-RE BTF 加载失败，降低低内存 ARM 与 eBPF 故障率。
  - **工作量/风险**：中 / 低。

- [x] **P1-10：修复 ImageBuilder 非原子解压缓存中毒、snapshot 陈旧复用、curl 无超时与 0 产物伪成功**
  - **涉及文件**：`scripts/build.sh:54, 104-126, 132, 179, 315-334`
  - **现状与根因**：① 117–125 行仅靠 `[ ! -d "$IB_DIR" ]` 判定缓存，若 `tar` 中途失败则半成品目录留存导致下次直接命中损坏缓存，且无 `trap` 清理残留压缩包；② `istoreos` 固定目录名 `istoreos-imagebuilder-x86-64.Linux-x86_64`，本地重复构建会永久复用过期 snapshot；③ 全部 `curl` 缺 `--connect-timeout`/`--max-time` 且不支持镜像源环境变量覆写（如 `OPENWRT_MIRROR`）；④ 326–334 行 `find | while` 在子 shell 执行且不校验匹配数量，0 产物时仍打印 `Build completed successfully` 并返回 0，同时 `OUTPUT_DIR` 未清理旧产物易混杂历史镜像。
  - **具体优化方案**：临时目录解压 + 完成后 `mv`（或 `.extracted` 哨兵）+ `trap` 清理；对 `snapshot` 增加刷新/ETag 校验；封装带超时、重试与镜像源覆写的 `download_with_fallback`；改用 `while IFS= read -r` + 进程替换计数，匹配数为 0 时 `die`；构建前按目标清理输出目录或输出至独立子目录。
  - **预期收益**：消除半成品缓存中毒、网络挂死与“0 产物静默成功”。
  - **工作量/风险**：低 / 极低。

- [x] **P1-11：补齐 TCP BBR 启用配置，使预装的 `kmod-tcp-bbr` 与文档承诺真正生效**
  - **涉及文件**：`files/etc/sysctl.d/`（现状仅 `99-zram.conf`），对照 `profiles/packages.common:64`、`README.md:16`
  - **现状与根因**：OpenWrt 安装 `kmod-tcp-bbr` 仅加载模块，默认拥塞控制仍保持 `cubic`，不会自动切换为 BBR。
  - **具体优化方案**：新增启动校验脚本（检查 `grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control` 后写入 `net.ipv4.tcp_congestion_control=bbr`，或配合 `sysctl.d/99-bbr.conf`）。**注意**：未预装 `kmod-sched-fq`，切勿设置 `net.core.default_qdisc=fq`，直接沿用 OpenWrt 内置 `fq_codel`（Linux 6.6+/6.12 支持 BBR pacing）。
  - **预期收益**：BBR 真正生效，且当 `kmod-tcp-bbr` 因 ABI 冲突被跳过时不报错。
  - **工作量/风险**：极低 / 极低。

- [x] **P1-12：修复 `01-maximize_nic_rx_tx_buffers` 解析缺陷、双次链路重置、TX Bufferbloat 与 Coalesce 原子失败**
  - **涉及文件**：`files/etc/hotplug.d/net/01-maximize_nic_rx_tx_buffers:10-26`
  - **现状与根因**：① 16–17 行 `awk` 未限定 `Pre-set maximums:` 段且未校验正整数，遇 `n/a` 仍传入 `ethtool`，未对比 `Current`；② 19–20 行分两次调用 `ethtool -G`（先 `rx` 后 `tx`），导致支持调整的网卡上线连续触发两次 DMA 重分配与链路闪断；③ 盲目拉满 **TX** Ring（`igc`/`ixgbe`/`i40e` 4096、`mlx5` 8192）在硬件发送队列制造严重 Bufferbloat，抵消内置 `luci-app-sqm`（CAKE/FQ_Codel）与 BBR 效果，并在多队列 10G/25G 或 1GB NanoPi 上消耗大量不可换出 DMA 内存；④ 22–23 行合并 `adaptive-rx on adaptive-tx on` 为单次 ioctl，多数 Intel 网卡（`igb`/`igc`/`ixgbe`）不支持 `adaptive-tx on` 导致整条原子失败、连 `adaptive-rx` 一并失效；⑤ 26 行无论成败均打印成功日志、未过滤无线接口（`/wireless`、`/phy80211`）且缺末尾 `exit 0`。
  - **具体优化方案**：单次 `awk` 精准提取 `Pre-set maximums:` 与 `Current` 并校验正整数；为 RX/TX 设合理封顶（如 RX 上限 1024–2048，TX 保持默认或 ≤ 512–1024）；合并为单次 `ethtool -G "$NIC" rx ... tx ...`（失败再降级单项）；将 `adaptive-rx on` 与 `adaptive-tx on` 拆为两条独立命令；排除无线接口，仅实际成功变更时记录数值日志并补 `exit 0`。
  - **预期收益**：消除网卡双次闪断与 SQM/高延迟反效果，修复 `adaptive-rx` 静默失效，避免低内存 OOM。
  - **工作量/风险**：低 / 低。

- [x] **P1-13：修复 `99-network` CIDR 格式兼容性与空网桥/USB 网卡/单口机边界缺陷**
  - **涉及文件**：`files/etc/uci-defaults/99-network:12-73`
  - **现状与根因**：① 59–60 行写 `ipaddr='10.1.1.2/24'` 并删 `netmask`，虽 `netifd` 可解析但偏离 OpenWrt `/bin/config_generate` 标准（`ipaddr` + `netmask`），易导致假定 `ipaddr` 为纯 IPv4 的三方插件/脚本解析出错；② 13 行仅查 `br-lan` 节存在而不校验 `ports` 非空，会跳过损坏的空网桥；③ 32/39 行在 USB 网卡（如 NanoPi R2S/x86 `r8152`）未探测就绪或单口机 `wan` 占走唯一 `eth0` 导致 `ports` 为空时直接 `exit 0` 自删脚本，LAN 保持失效；33–36 行未处理 `wan.device` 为 VLAN（`eth0.2`）或网桥；19–20 行 `eth*` 未校验 `[ -d "$dev/device" ]` 与 `type=1`（可能混入虚拟/VLAN 接口）；④ 65 行未判 `[ -f /etc/config/dhcp ]` 且重建 LAN 时缺少 IPv6 默认项（`network.lan` 缺 `ip6assign`，`dhcp.lan` 缺 `ra`/`dhcpv6`）。
  - **具体优化方案**：改用标准 `ipaddr='10.1.1.2'` + `netmask='255.255.255.0'`；校验 `br-lan` 存在且 `ports` 非空；`lan_eths` 增加物理以太网校验并妥善处理 VLAN/网桥 `wan.device`；补 `/etc/config/dhcp` 存在性校验与 IPv6 默认项（注意 UCI 节归属：`option ip6assign '60'` 必须设在 **`network.lan`**，而 `ra='server'`、`dhcpv6='server'` 设在 **`dhcp.lan`**）；硬件未就绪或提交失败时打日志并 `exit 1`。
  - **预期收益**：显著提升对三方插件、iStoreOS、单口软路由与 USB 网卡设备的首启可靠性。
  - **工作量/风险**：中 / 低。

- [x] **P1-14：为 `99-fullcone` 增加 `nft_fullcone` 内核模块与防火墙配置前置校验**
  - **涉及文件**：`files/etc/uci-defaults/99-fullcone:3-6`（关联 `scripts/build.sh:227-288`）
  - **现状与根因**：第 3 行仅检测 `/usr/share/firewall4/templates/zone-fullcone.uc`，未检查 `/etc/config/firewall` 与 `nft_fullcone.ko` 是否存在。由于 `build.sh` 在 ABI 冲突时会自动跳过冲突 `kmod-*`，若模板留存但内核模块缺失，开启 `fullcone='1'` 会令 `fw4` nftables 规则整体加载失败（全网无 NAT）。
  - **具体优化方案**：补 `[ -f /etc/config/firewall ]` 及模块存在性检查（`modinfo nft_fullcone >/dev/null 2>&1 || ls /lib/modules/*/nft_fullcone.ko* >/dev/null 2>&1`）。
  - **预期收益**：彻底杜绝内核模块缺失时的防火墙启动崩溃风险。
  - **工作量/风险**：极低 / 极低。

- [x] **P1-15：移除 `99-ttyd` 在 `uci-defaults`（`S10boot`）阶段直接重启守护进程的竞态操作**
  - **涉及文件**：`files/etc/uci-defaults/99-ttyd:8-11`
  - **现状与根因**：`uci-defaults` 运行于 `S10boot`，早于 `S20network`（`netifd`），此时 `@lan` 接口尚未建立，直接 `/etc/init.d/ttyd restart` 易绑定失败并与后续 `S99ttyd` 重复启动；同时未校验 `ttyd.@ttyd[0]` 存在性或确保 `option enable '1'`。
  - **具体优化方案**：在 `uci-defaults` 中仅做 UCI 配置与 `enable`（并校验 section 存在），移除 `restart`，交由正常启动序列及 procd 接口触发器在 `@lan` 就绪后启动。
  - **预期收益**：符合 OpenWrt 启动生命周期规范，消除首启绑定竞态。
  - **工作量/风险**：极低 / 极低。

- [x] **P1-16：补齐固件内构建溯源元数据（`/etc/opib-release`）、统一矩阵构建日期并同步复用 Release 的 Git Tag** *(跨层合并)*
  - **涉及文件**：`scripts/build.sh:168-192, 318`、`.github/workflows/OpenWrt-Matrix.yml:45-51, 194-196`、`.github/workflows/X86-{OpenWrt,ImmortalWrt,iStoreOS}.yml:5`
  - **现状与根因**：① 固件内未记录本仓库的 Git Commit SHA、构建时间与实际被跳过的 `SKIPPED_PACKAGES`，滚动构建或触发 ABI 跳包后，用户在路由器端无法自查对应的仓库提交与缺包清单；② `DATE_STR` 在各 `build` job 末尾独立计算，北京时间上午 08:00（UTC 00:00）前后触发多目标矩阵构建时，快慢任务会跨零点产出两个不同日期的文件名并多占清理保留名额（另 `0 2 */3 * *` 在大月 31 日与次月 1 日会连续两天触发）；③ 更新已有 Release（如 `istoreos-snapshot`、`openwrt-25.12.6`）时，GitHub Release API 不会移动既有的 Git tag 引用，导致仓库 tag 永久指向首次创建时的旧 commit，与当前发布固件源码脱节。
  - **具体优化方案**：在最终一轮镜像组装前向 `${OVERLAY_DIR}/etc/opib-release` 写入 `OPIB_REVISION`、`OPIB_BUILD_DATE`、`OPIB_UPSTREAM`、`OPIB_SKIPPED_PACKAGES`；在 `setup` job 统一生成单次 `build_date` 透传给 `build.sh`；复用/滚动 tag 发布时通过 `git tag -f && git push --force` 或 `gh api` 同步更新对应 Git tag ref。
  - **预期收益**：设备侧可一键溯源固件来源与缺包状态，消除跨零点产物分裂与 tag/固件版本错位。
  - **工作量/风险**：低 / 极低。

- [x] **P1-17：补充 QUIC 代理 UDP 缓冲区调优、多核中断均衡（`irqbalance` / `packet_steering`）与 x86 CPU 微码** *(跨层合并)*
  - **涉及文件**：`files/etc/sysctl.d/`、`profiles/packages.{common,x86_64}`
  - **现状与根因**：① Linux 默认 `net.core.rmem_max` / `wmem_max` 仅 208 KiB，内置 `sing-box`（HomeProxy）与 `mihomo`（Nikki）运行 Hysteria2 / TUIC / QUIC 时触发 `quic-go` 缓冲区不足告警并限制高带宽高延迟吞吐（WireGuard 同受影响）；② 移除 `autocore` 后未预装 `irqbalance` 也未启用 `network.globals.packet_steering`，NanoPi R2S/R2C（USB3 与 GMAC 硬中断同压 `cpu0`）、R4S（RK3399 大小核）及多队列 2.5G/10G x86 易出现单核 SoftIRQ 瓶颈；③ 核查 OpenWrt 25.12 `x86/64` 默认配置确认未包含 `intel-microcode` 与 `amd64-microcode`（对 N100/N305 等主机稳定性关键）。
  - **具体优化方案**：在 `sysctl.d` 适度提高 `net.core.rmem_max` / `wmem_max`（x86 可设 4–8 MiB，1GB ARM 可按内存分级设 2–4 MiB）；评估开启 `network.globals.packet_steering='1'` 及/或预装启用 `irqbalance`；在 `profiles/packages.x86_64` 补充 `intel-microcode` 与 `amd64-microcode`。
  - **预期收益**：显著提升 QUIC/WireGuard 代理吞吐与多核转发上限，增强 x86 裸机软路由稳定性。
  - **工作量/风险**：低 / 低。

### P2 — 架构精简、可维护性与配置纠偏

- [x] **P2-1：收敛冗余 Workflow 架构并统一清理/保留策略**
  - **涉及文件**：`.github/workflows/R{2S,2C,3S,4S}-OpenWrt.yml:1-19`、`.github/workflows/Cleaning.yml:22-41`、`.github/workflows/Cleanup-Release-Assets.yml:1-72`、`.github/workflows/OpenWrt-Matrix.yml:167`
  - **现状与根因**：① 4 个 NanoPi 工作流的 `schedule` 均被注释，沦为与 `OpenWrt-Matrix.yml` 功能完全重叠的手动薄壳；② `Cleaning.yml`（周一 01:01，3 个独立 runner）与 `Cleanup-Release-Assets.yml`（周一 01:30，1 个 runner）割裂；③ `Cleaning.yml:28` 删 3 天前 Artifact 与 `OpenWrt-Matrix.yml:167` 的 `retention-days: 7` 直接矛盾，且 `retain_days: 3` 过短会把周任务与 3 天周期构建日志提前清空。
  - **具体优化方案**：将 4 个 NanoPi 入口合并为单个 `NanoPi-OpenWrt.yml`（`choice` 选 R2S/R2C/R3S/R4S/ALL）或直接由 `OpenWrt-Matrix.yml` 承担；将两个清理流合并为单一 `Maintenance.yml`；Artifact 保留期统一交由 `upload-artifact` 的 `retention-days`，workflow 运行日志保留期放宽至 `14–30` 天。
  - **预期收益**：工作流从 11 个精简至 6–7 个，消除策略冲突与多余 runner 消耗。
  - **工作量/风险**：中 / 低（同步更新 `Keepalive.yml` 与 `README.md`）。

- [x] **P2-2：降低 `Keepalive.yml` 频率、保留错误输出并关注分支保护兼容性**
  - **涉及文件**：`.github/workflows/Keepalive.yml:11, 30-35, 38-39, 53`
  - **现状与根因**：针对 GitHub 60 天失活阈值（45 天判定）每天运行并 checkout 一次（365 次/年），制造大量噪音；第 31 行 `>/dev/null 2>&1` 吞掉 `gh api` 的 403/404 诊断；第 30 行硬编码文件名列表在工作流调整后易失步；若 `25.12` 分支日后开启保护，第 53 行 `GITHUB_TOKEN` 直接 `git push` 会失败。
  - **具体优化方案**：将 cron 降至双周或每周（如 `'23 4 1,15 * *'`，降频 ~93%）；保留 stderr 便于排错；动态筛选含 `schedule` 的活跃 workflow 或与精简后清单同步；补充与分支保护兼容的说明/策略。
  - **预期收益**：大幅减少无效 CI 记录，异常可见。
  - **工作量/风险**：极低 / 极低。

- [x] **P2-3：补齐固件 SHA256 校验、`$GITHUB_STEP_SUMMARY` 可观测性与 CI 干跑发布开关** *(跨层合并)*
  - **涉及文件**：`.github/workflows/OpenWrt-Matrix.yml:20-39, 160-199`、`scripts/build.sh:311-313, 326-334`、`.gitignore:5-6`
  - **现状与根因**：① `.gitignore` 已预留 `*.sha256`/`*.sha256sum`，但构建与 CI 均未生成或发布校验文件；② 被跳过的包仅打一行普通日志（`build.sh:311-313`），缺少 `::warning::` 与 `$GITHUB_STEP_SUMMARY` 汇总，排查缺包需翻数百行日志；③ 手动 `workflow_dispatch` 无法跳过发布（172 行仅排除 PR），调试构建会直接写入正式 Release；④ 第 36 行 `version` 输入提示只写 OpenWrt，未说明 ImmortalWrt 与 iStoreOS（始终 `snapshot`）行为。
  - **具体优化方案**：在产物阶段生成 `.sha256`（或 `sha256sums.txt`）一并上传至 Artifact 与 Release；将解析版本、内核版本、产物大小/SHA256、跳过包清单写入 `$GITHUB_STEP_SUMMARY` 与 `::warning::`；为 `workflow_dispatch` 增加 `publish` 布尔开关支持安全测试构建；修正第 36 行提示文案。
  - **预期收益**：用户刷机可校验完整性，构建透明度与维护调试安全性显著提升。
  - **工作量/风险**：低 / 极低。

- [x] **P2-4：修正 `README.md` 多处过时/失实描述并闭环中文、时区与 NTP 默认策略** *(跨层合并)*
  - **涉及文件**：`README.md:14-17, 48-58, 64, 82-95`、`scripts/build.sh:203`、`profiles/packages.common:7-29`
  - **现状与根因**：① 第 14 行仍声称“首次开机初始化中文环境、国内 NTP 与镜像源”，但 `addition-trans-zh` 已删、ImmortalWrt 亦排除 `-default-settings-chn`，`files/` 下无初始化脚本，23 个中文语言包未自动激活；② 第 17 行对 `nft_fullcone` 与 `flowcone` 的协议分工描述与实际相反；③ 第 82–95 行遗漏已上线的 `Keepalive.yml`；④ 第 48–58 行未标明 NanoPi 仅手动触发；⑤ 第 64 行本地构建依赖遗漏 `file`/`rsync`/`gawk` 等，第 15 行插件列表遗漏已内置的 `filemanager` 与 `partexp`。
  - **具体优化方案**：按权衡项 **D2**（建议新增带升级哨兵的 `zzz-05-opib-locale` 设 `zh_cn`/`Asia/Shanghai`/国内 NTP）与 **D4** 落定运行时行为，随后逐项校对修订 `README.md` 并与工作流精简保持同步。
  - **预期收益**：消除文档与固件行为割裂，提升可信度与本地构建一次成功率。
  - **工作量/风险**：极低 / 无。

- [x] **P2-5：新增 Push/PR 轻量 `Lint.yml` 与 `.github/dependabot.yml`**
  - **涉及文件**：新增 `.github/workflows/Lint.yml`、`.github/dependabot.yml`（对照 `OpenWrt-Matrix.yml:172`）
  - **现状与根因**：`OpenWrt-Matrix.yml:172` 虽留有 `pull_request` 判断，但仓库无任何 PR/Push 自动校验，shell/YAML/配置改动需等正式构建才暴露错误；也无 Dependabot 跟踪已固定的 Actions 更新。
  - **具体优化方案**：新增秒级运行的 `Lint.yml`（`actionlint`、`shellcheck` 扫描 `scripts/` 与 `files/`、检查 `profiles/` 重复项及 LF/可执行权限位）；新增 `.github/dependabot.yml` 定期为 `github-actions` 提 PR。
  - **预期收益**：合并前拦截常见回归，自动化维持 Actions 安全基线。
  - **工作量/风险**：低 / 极低。

- [x] **P2-6：全上游统一禁用未采集的冗余镜像格式、评估 `ext4` 取舍并将 `ROOTFS_PARTSIZE` 改为可配置**
  - **涉及文件**：`scripts/build.sh:156-166, 216, 321-324`
  - **现状与根因**：① 156–158 行仅对 `immortalwrt` 禁用 `QCOW2/VDI/VMDK/VHDX`，且 x86 仍生成随后在 322–324 行被直接丢弃的传统 BIOS `combined.img.gz`（`CONFIG_GRUB_IMAGES`）与 `rootfs.tar.gz`（`CONFIG_TARGET_ROOTFS_TARGZ`），在 1024 MiB rootfs 下徒耗大量时间与磁盘；② 默认同时生成的 `1024 MiB` `ext4` 镜像（`CONFIG_TARGET_ROOTFS_EXT4FS`）使压缩耗时与发布体积翻倍，且 `ext4` 无 `/overlay`，既不支持 OpenWrt `firstboot` 恢复出厂，运行 `/usr/bin/fuck` 也会直接报错；③ 216 行将 `ROOTFS_PARTSIZE="1024"` 硬编码用于全部平台（含仅 1GB 内存且已内置 `luci-app-partexp` 的 NanoPi R2S/R2C），且无法经环境变量覆写。
  - **具体优化方案**：对全上游统一禁用未采集镜像格式（`QCOW2/VDI/VMDK/VHDX/ISO/TARGET_ROOTFS_TARGZ`，并验证禁用 `CONFIG_GRUB_IMAGES` 不影响 `CONFIG_GRUB_EFI_IMAGES`）；评估默认禁用 `CONFIG_TARGET_ROOTFS_EXT4FS`（仅构建 `squashfs` 或改为可选开关）；将 `ROOTFS_PARTSIZE` 改为可配置并按 x86/rockchip 设合理默认值。
  - **预期收益**：明显缩短构建与压缩时间、降低峰值磁盘与 Release 体积，改善低内存 ARM 刷机体验。
  - **工作量/风险**：低 / 低。

- [x] **P2-7：前移参数与工具校验、重写 `load_packages()` 修复空文件崩溃并删除冗余 `/etc/apk/arch` 覆盖逻辑**
  - **涉及文件**：`scripts/build.sh:7-17, 85, 92-102, 112, 138, 188-197`、`profiles/packages.rockchip:1-2`
  - **现状与根因**：① `PACKAGES_PROFILE` 在下载解压数百 MB ImageBuilder 后（195 行）才检查存在性，`TARGET` 在网络请求后校验，`istoreos` 未检 `SUBTARGET=64`，未检宿主机 `x86_64` 与必备工具（`zstd/make/curl/tar/awk/git`）；② `load_packages()` 在 `set -euo pipefail` 下遇仅剩注释/空行的 profile（`packages.rockchip` 仅余 1 行有效包）会因 `grep -v` 返回 1 崩溃，且未剥离 `\r`、行内 `#` 注释与重复项；③ 138 行 `sed -i "1i ..."` 强依赖 GNU sed 且有转义风险；④ 188–191 行对新建 `$OVERLAY_DIR` 写 `/etc/apk/arch` 会在打包时覆盖镜像原生 `/etc/apk/arch`，且经核查 `OpenWrt-Add` 的 `smart_fanout.py` 现已自动对 `aarch64_generic` 及 `cortex-a53/a55/a72/a76` 全部 ARM64 子架构独立生成索引，`rockchip/armv8` 原生架构即为 `aarch64_generic`，该 4 行已为无用遗留代码。
  - **具体优化方案**：全部参数、文件与宿主机依赖校验前移到开头；用 `awk` 重写 `load_packages()`（去 `\r`/行内注释/空白/去重、空文件返回 0）；用临时文件拼接替代 `sed -i 1i`；**直接删除 `scripts/build.sh:188-191`**。
  - **预期收益**：非法配置秒级失败，根除空 profile 崩溃、WSL 本地构建坑与未来 ARM 子架构覆盖隐患。
  - **工作量/风险**：低 / 极低。

- [x] **P2-8：引入声明式分层配置与共享目标元数据 `profiles/targets.json`（含缓存共享隔离、iStoreOS 源与 `-kmod-drm-i915` 显式排除）** *(跨层合并)*
  - **涉及文件**：`scripts/build.sh:92-104, 143-154, 199-204, 319-330`、`.github/workflows/OpenWrt-Matrix.yml:107-125`、`profiles/packages.{common,x86_64}`
  - **现状与根因**：① 目标矩阵与映射在 `OpenWrt-Matrix.yml`（108–112 行每项 `"upstream": "openwrt"` 还会被 124 行覆盖）和 `build.sh`（上游专属排除、`PLATFORM_LABEL`、`MATCH_PATTERN`、328 行未转义正则的 `clean_suffix`）两处硬编码；② `WORK_DIR` 含 `${PROFILE}`，本地连编 R2S/R2C/R3S/R4S 重复下解 4 份相同 `rockchip/armv8` ImageBuilder 与 `dl/`——但共享 `IB_DIR` 前必须修复 `321-330` 行 `MATCH_PATTERN="*sysupgrade.img.gz"` 未按 `${PROFILE}` 过滤且未清理 `${IB_BIN_DIR}` 的隐患（否则后编译的 R4S 会扫入残留的 R2S 镜像并冠以 `nanopi-r4s` 前缀，且并发构建会写坏共享 `build_dir/` 与 `tmp/`）；③ `istoreos` 注入 OpenWrt `targets/.../packages/packages.adb`（可能与 iStoreOS 内核 kmod 冲突）且运行时 `/etc/apk/repositories.d/` 未同步上游基础源；④ `packages.x86_64:24-25`（`kmod-drm-i915` + `i915-firmware-dmc`）拖入 15–30 MB DRM/KMS 栈，对 VM/AMD 纯冗余，且经核查 OpenWrt 25.12 `x86/64` `Device/generic` 的 `DEVICE_PACKAGES` 原生已包含 `kmod-drm-i915`，仅从 `packages.x86_64` 删除不会生效；⑤ `packages.common` 将 `luci-i18n-*-zh-cn` 与 `luci-app-*` 分区维护，易遗留孤儿语言包。
  - **具体优化方案**：外置单一目标元数据 `profiles/targets.json` 供 CI 与 `build.sh` 共用；引入 `profiles/upstream.<upstream>` 与 `profiles/features/*.list`（含代理套件、USB 共享、Intel i915 节能层——VM/AMD 精简层须显式传入 `-kmod-drm-i915`）；按 `${UPSTREAM}-${VERSION}-${TARGET}-${SUBTARGET}` 共享 ImageBuilder 与 `dl/` 缓存时，同步将 `MATCH_PATTERN` 收窄为 `*-${PROFILE}-*sysupgrade.img.gz`（x86 同理限定 `${PROFILE}`）、构建前清理该 profile 旧产物并对本地共享目录加 `flock` 文件锁；评估隔离 iStoreOS 构建/运行源；将 `luci-app-*` 与 `-zh-cn` 成对编排并在跳过应用时联动跳过语言包。
  - **预期收益**：单一事实来源、新增设备/上游零脚本改动、本地多板构建提速数倍且杜绝跨板型串包事故。
  - **工作量/风险**：中 / 低。

- [x] **P2-9：规范 `uci-defaults` 命名排序、错误重试与权限位**
  - **涉及文件**：`files/etc/uci-defaults/{99-fullcone,99-network,99-tinyproxy,99-ttyd}`
  - **现状与根因**：① `uci_apply_defaults` 按 ASCII 序执行（`'-'` < `'_'` < `'z'`），当前 `99-*` 早于上游/三方 `99_*`/`zzz-*` 执行且通用命名有被覆盖/覆盖上游的风险；② 4 个脚本在 `uci set`/`commit` 均以 `|| exit 0` 吞错，导致瞬态失败无日志且被 OpenWrt 误判成功而永久删除；③ `99-tinyproxy` git 权限为 `100644`，其余 3 个为 `100755`。
  - **具体优化方案**：重命名为带命名空间与显式序号的 `zzz-10-opib-network`、`zzz-20-opib-fullcone`、`zzz-30-opib-tinyproxy`、`zzz-40-opib-ttyd`；权限位统一 `100755`；区分“不适用（缺前置文件 -> `exit 0`）”与“写入/提交失败（`logger` 告警 -> `exit 1` 重试）”。
  - **预期收益**：确保执行次序可控、避免命名冲突、失败可观测可重试。
  - **工作量/风险**：低 / 极低。

- [x] **P2-10：将固件硬件调优从用户文件 `/etc/rc.local` 拆入独立 `init.d` 脚本并消除 ARM64 误判**
  - **涉及文件**：`files/etc/rc.local:5-20`
  - **现状与根因**：① `/etc/rc.local` 属于 `CONFFILES`（LuCI「本地启动脚本」），保留配置 `sysupgrade` 会保留旧文件，导致后续固件对调频/机型逻辑的修复**无法触达已部署设备**，且易与用户命令冲突；② 第 5–7 行兜底写入 `/tmp/sysinfo/model` 为 `"Standard PC"` 无 `x86_64` 架构判断、无 `mkdir -p /tmp/sysinfo`，同时打入 NanoPi ARM64 镜像，且漏掉常见主板占位字符串（`System Product Name`、`Not Specified`、`OEM`）。
  - **具体优化方案**：将 DMI 机型兜底（限定 `x86_64`、补 `mkdir -p /tmp/sysinfo` 与 `System Product Name|Not Specified|OEM` 过滤）、`intel_pstate` / `amd-pstate-epp` 调频（结合 P0-9）以及 `vmlinux-$(uname -r)` 软链补建（结合 P1-9）拆入独立 `files/etc/init.d/opib-tuning`（不入 `sysupgrade` 保留列表），将 `/etc/rc.local` 留白归还用户。
  - **预期收益**：固件系统调优随升级自动演进，消除跨架构污染与用户配置冲突。
  - **工作量/风险**：低 / 低。

- [x] **P2-11：将 `99-zram.conf` 静态 `vm.swappiness = 100` 改为按 zram 激活状态与内存动态调节**
  - **涉及文件**：`files/etc/sysctl.d/99-zram.conf:1-2`（关联 `profiles/packages.common:65`）
  - **现状与根因**：`vm.page-cluster = 0` 适合 zram，但静态 `vm.swappiness = 100` 在大内存 x86 路由上会过早压缩换出代理进程增加延迟；若 `zram-swap` 因 ABI 冲突被跳过或用户启用了 SSD/TF 卡 swap，更会加剧闪存磨损。
  - **具体优化方案**：静态文件仅留 `vm.page-cluster = 0`，在独立 init/hotplug 脚本中确认 `/proc/swaps` 激活 `/dev/zram` 后再按总内存动态设定 `swappiness`（低内存设备 100，大内存 x86 降至 20–60）。
  - **预期收益**：兼顾 1GB NanoPi 内存压缩效率与大内存 x86 低延迟、保护闪存寿命。
  - **工作量/风险**：低 / 极低。

- [x] **P2-12：收敛 `99-tinyproxy` 监听与网段耦合，厘清 ImmortalWrt 双 Full-Cone 重叠**
  - **涉及文件**：`files/etc/uci-defaults/99-tinyproxy:9-12`、`files/etc/uci-defaults/99-fullcone:4-5`、`profiles/packages.common:38, 41`、`README.md:17`
  - **现状与根因**：① `99-tinyproxy` 硬编码 `10.1.1.0/24` 且未设 `Listen`，用户启用后默认绑定 `0.0.0.0:8888`（暴露至 WireGuard/ZeroTier 等接口），且无过滤时允许经本地代理回访路由器 `127.0.0.1` 内部服务；② `OpenWrt-Add` 的 `flowcone.config` 默认 `enable_v4='1'` 开机自启（注入 `10-flowcone.nft` pre-chain 与 TCX eBPF），与 ImmortalWrt 上 `99-fullcone` 全局开启的 `fullcone='1'`（`nft_fullcone` 核心同为 UDP Full-Cone NAT）开箱即双重并发处理 UDP NAT/conntrack。
  - **具体优化方案**：`99-tinyproxy` 在网络初始化后动态读取 LAN IP/网段并将 `Listen` 绑定到 LAN IP；按权衡项 **D4** 在 ImmortalWrt 上明确二选一默认策略（或 `fullcone='2'` 按 zone 启用）并同步更正 `README.md:17`。
  - **预期收益**：收缩代理监听面、解除脚本硬编码耦合、消除双 Full-Cone 开箱并发干扰。
  - **工作量/风险**：低 / 低。

- [x] **P2-13：评估补齐 `luci-ssl` 解锁现代浏览器剪贴板 API，并补齐 NanoPi R4S 硬件变体与 SQM/eBPF 交互说明** *(跨层合并)*
  - **涉及文件**：`profiles/packages.common:2`、`README.md:15-17, 31`
  - **现状与根因**：① 当前仅装 `luci`（未装 `luci-ssl`），用户只能通过纯 HTTP 访问 `http://10.1.1.2`，现代 Chrome/Edge 在非安全上下文禁用 `navigator.clipboard` 与 WebCrypto，影响 `homeproxy`/`nikki`/`daeuniverse`/`wireguard`/`filemanager` 等现代 JS 插件的一键复制与终端粘贴；② OpenWrt 官方 `friendlyarm_nanopi-r4s` 仅适配 **4GB LPDDR4** 版（1GB DDR3 版刷入后卡死在 U-Boot 内存初始化），`README.md:31` 未作醒目提示；③ `luci-app-sqm` 重载重建 `tc qdisc` 时可能影响 `flowcone`/`dae`/`honk` 的 TC eBPF 挂载，`README.md` 缺少使用提示。
  - **具体优化方案**：评估补充 `luci-ssl`（保持 `uhttpd.main.redirect_https='0'` 兼顾 HTTP 与 HTTPS）；在 `README.md` 醒目标注 NanoPi R4S 仅限 4GB LPDDR4 变体，并补充 SQM 重载与 TC eBPF 插件的交互说明。
  - **预期收益**：改善现代浏览器 LuCI 使用体验，避免 R4S 1GB 用户误刷无法启动与 SQM/eBPF 排障盲区。
  - **工作量/风险**：极低 / 极低。

---

### P3 — 仓库卫生、脚本细节与开发体验

- [x] **P3-1：仓库卫生、Git 权限位与遗留项清理** *(跨层合并)*
  - **涉及文件**：`.dbg/`、`.gitignore:4-6, 12-13`、`scripts/build.sh`（git mode `100644`）、`.github/workflows/OpenWrt-Matrix.yml:151`、`.github/workflows/Cleanup-Release-Assets.yml:30-33`、git tag `25.12.6`
  - **现状与根因**：① 工作区存在未追踪空目录 `.dbg/`，`.gitignore` 遗留 `/flowcone/`、`/startup-backup-*/` 且未忽略未压缩 `*.img`；② `scripts/build.sh` git 权限为 `100644`，迫使 CI 第 151 行临时 `chmod +x`；③ 存在仓库更名前遗留的无前缀重复 tag `25.12.6`；④ `Cleanup-Release-Assets.yml` 缺 `X-GitHub-Api-Version: 2022-11-28` 头，且构建失败时缺少 `df -h` 辅助诊断。
  - **具体优化方案**：清理 `.dbg/` 并整理 `.gitignore`（补 `/.dbg/`、`*.img`）；将 `scripts/build.sh` 设为 `100755` 并移除 CI 冗余 `chmod +x`；按需清理无前缀旧 tag `25.12.6`；补齐 GitHub API 版本头与失败诊断 `df -h`。
  - **预期收益**：仓库更整洁规范，降低日常维护摩擦。
  - **工作量/风险**：极低 / 极低。

- [x] **P3-2：增强 `scripts/build.sh` 本地调试能力与脚本杂项打磨**
  - **涉及文件**：`scripts/build.sh:1, 7-17, 38, 110, 326`、`profiles/packages.common:41-42, 70-71`
  - **现状与根因**：本地不支持 `--dry-run`/`--print-config` 预览版本/URL/最终包清单，不支持 `--clean` 与 `EXTRA_PACKAGES` 追加/排除包；38 行 `UPSTREAM_URL` 在 110 行 `istoreos` 分支未复用；326 行 `while read -r` 缺 `IFS=`；`packages.common:41, 70` 显式列出的 `tinyproxy`/`ttyd` 已被对应 `luci-app-*` 依赖。
  - **具体优化方案**：新增 `--dry-run`、`--clean`、`EXTRA_PACKAGES` 支持；复用 `UPSTREAM_URL`、补 `IFS=`；为被依赖包加注释说明或按需精简。
  - **预期收益**：显著提升本地开发/排障效率与代码一致性。
  - **工作量/风险**：极低 / 无。

- [x] **P3-3：运行时 Shell 脚本 POSIX 卫生细节清理**
  - **涉及文件**：`files/etc/uci-defaults/99-fullcone:4-5`、`99-ttyd:4-6`、`99-network:42`、`files/etc/hotplug.d/net/01-maximize_nic_rx_tx_buffers:16-17, 26`
  - **现状与根因**：① `99-fullcone:4-5` 与 `99-ttyd:4-6` 中 `firewall.@defaults[0].*`、`ttyd.@ttyd[0].*` 未加引号，存在 `[0]` POSIX 通配符隐患且与 `99-tinyproxy` 风格不一致；② `99-network:42` 借助子进程 `wc -w` 计数；③ `01-maximize_nic_rx_tx_buffers` 使用 `echo` 且缺末尾 `exit 0`。
  - **具体优化方案**：UCI 路径统一单引号包裹；`99-network:42` 改用纯 POSIX `set -- $ports; [ $# -eq 1 ]`；`01-maximize_nic_rx_tx_buffers` 改用 `printf '%s\n'` 并补 `exit 0`。
  - **预期收益**：脚本更健壮、风格统一、消除静态检查告警。
  - **工作量/风险**：极低 / 极低。

- [x] **P3-4：消除 `LICENSE`（GPL-3.0）与 `README.md`“禁止商用”条款冲突、补充 GPL/AGPL 源码指引并为定时工作流增加 Fork 守卫**
  - **涉及文件**：`LICENSE`、`README.md:7`、`.github/workflows/{Keepalive,X86-OpenWrt,X86-ImmortalWrt,X86-iStoreOS,Cleaning,Cleanup-Release-Assets}.yml`
  - **现状与根因**：① `README.md:7`（`> 请勿用于商业用途。`）施加了禁止商用的附加限制，与仓库 `LICENSE`（`GPL-3.0` 第 7/10 条）直接冲突，且分发聚合了 GPLv2（OpenWrt/Linux）、GPLv3 与 AGPLv3（`dae`/`honk`）的二进制 Release 缺少上游对应源码获取说明；② 定时工作流与 `Keepalive.yml` 未校验仓库归属，他人 Fork 启用 Actions 后会自动向其仓库推送保活空提交并周期触发构建/发版。
  - **具体优化方案**：移除 `README.md:7` 与 GPLv3 冲突的禁止商用声明，并在 Release 正文补充上游对应源码获取指引；为 `Keepalive.yml` 与定时触发作业增加 `if: github.repository_owner == 'xujw-org'`（或仓库变量开关）防 Fork 误跑。
  - **预期收益**：消除开源协议法律冲突，杜绝 Fork 仓库的意外空提交与 CI 配额消耗。
  - **工作量/风险**：极低 / 无。

---

## 4. 分批落地路线图

建议按风险由低到高、收益由大到小分三批推进，每批完成后独立验证 CI 构建与实机/虚拟机启动表现：

### 第一批：低风险高紧急（安全止血、防数据丢失与基线修复）—— 已完成

- **批次目标**：以最小改动量立即消除高危安全入口、跨平台资产误删、升级覆写用户配置（含存量老设备迁移兜底）与 CPU 锁频 Bug，统一全仓库 LF 换行、基础权限规范与开源协议/Fork 守卫基线。
- **前置拍板**：确认 **D1**（`99-ttyd` 默认认证策略）。
- **纳入条目**：`P0-1`、`P0-3`、`P0-4`、`P0-7`、`P0-8`、`P0-9`、`P1-4`、`P1-5`、`P1-11`、`P1-14`、`P1-15`、`P3-1`、`P3-3`、`P3-4`。
- **涉及文件清单**：
  - 新增：`.gitattributes`、BBR 启用配置（`files/etc/sysctl.d/99-bbr.conf` 或启动校验脚本）
  - 修改：`.gitignore`、`README.md`、`scripts/build.sh`（git 权限位 `100755`）
  - 修改：`.github/workflows/OpenWrt-Matrix.yml`、`.github/workflows/Cleanup-Release-Assets.yml`、`.github/workflows/Keepalive.yml`、`.github/workflows/Cleaning.yml`、`.github/workflows/{X86-OpenWrt,X86-ImmortalWrt,X86-iStoreOS,R2S-OpenWrt,R2C-OpenWrt,R3S-OpenWrt,R4S-OpenWrt}.yml`
  - 修改：`files/etc/uci-defaults/{99-network,99-ttyd,99-fullcone,99-tinyproxy}`、`files/etc/rc.local`、`files/etc/hotplug.d/net/01-maximize_nic_rx_tx_buffers`

### 第二批：构建与运行时稳健性（供应链闭环、发布原子化与硬件/网络顽疾修复）—— 已完成

- **批次目标**：闭合构建期与清理工作流供应链缺口，重构或退役 `/usr/bin/fuck`，根除源故障静默缺包、冲突重试空转、并发发布竞态与非原子缓存中毒，补齐固件溯源元数据、UDP 缓冲区/多核中断/x86 微码与独立 `init.d` 调优服务改造。
- **前置拍板**：确认 **D4**（ImmortalWrt 双 Full-Cone 取舍）、**D5**（`kmod-r8125` vs `kmod-r8169`）与 **D6**（`/usr/bin/fuck` 重构入库 vs 回归原生 `firstboot`）。
- **纳入条目**：`P0-2`、`P0-5`、`P0-6`、`P0-10`、`P1-1`、`P1-2`、`P1-3`、`P1-6`、`P1-7`、`P1-8`、`P1-10`、`P1-12`、`P1-13`、`P1-16`、`P1-17`、`P2-6`、`P2-7`、`P2-9`、`P2-10`、`P2-11`、`P2-12`。
- **涉及文件清单**：
  - 新增：`scripts/resolve-version.sh`（或整合进 `scripts/build.sh --resolve-version`）、`files/etc/init.d/opib-tuning`、`files/etc/sysctl.d/99-net-buffer.conf`（UDP 缓冲区调优）、`files/usr/bin/fuck`（若 D6 选 A）、固定公钥哈希校验配置、构建期生成 `/etc/opib-release`
  - 修改：`scripts/build.sh`、`profiles/packages.{common,x86_64,rockchip}`（含显式 `f2fsck`、x86 微码与可选 `irqbalance`）
  - 修改/重构：`.github/workflows/OpenWrt-Matrix.yml`、`.github/workflows/Cleaning.yml`、`.github/workflows/Cleanup-Release-Assets.yml`（可合并为 `Maintenance.yml` 并先 dry-run 验证）
  - 重命名/修改：`files/etc/uci-defaults/99-*` -> `zzz-{10,20,30,40}-opib-*`、`files/etc/rc.local`（留白归还用户）、`files/etc/sysctl.d/99-zram.conf`、`files/etc/hotplug.d/net/01-maximize_nic_rx_tx_buffers`

### 第三批：架构精简与工程体验（分层解耦、自动化门禁与文档闭环）—— 已完成

- **批次目标**：建立目标元数据单一事实来源与可插拔特性包分层，收敛冗余工作流，补齐 PR 静态检查、Dependabot、SHA256/Job Summary、`luci-ssl` 评估与本地调试能力，并让 `README.md` 与实际固件行为完全一致。
- **前置拍板**：确认 **D2**（中文/时区/国内 NTP 默认策略）与 **D3**（4 套代理核心分层方式）。
- **纳入条目**：`P1-9`、`P2-1`、`P2-2`、`P2-3`、`P2-4`、`P2-5`、`P2-8`、`P2-13`、`P3-2`。
- **涉及文件清单**：
  - 新增：`profiles/targets.json`、`profiles/upstream.*`、`profiles/features/*.list`、`.github/workflows/Lint.yml`、`.github/dependabot.yml`、`files/etc/uci-defaults/zzz-05-opib-locale`（按 D2 决定）
  - 合并/精简：`.github/workflows/R{2S,2C,3S,4S}-OpenWrt.yml`（收敛为 `NanoPi-OpenWrt.yml` 或并入矩阵入口）
  - 修改：`.github/workflows/OpenWrt-Matrix.yml`、`.github/workflows/Keepalive.yml`、`scripts/build.sh`、`profiles/packages.{common,x86_64,rockchip}`、`README.md`
