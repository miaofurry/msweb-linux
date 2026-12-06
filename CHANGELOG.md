# 更新日志 / Changelog（MSweb Linux）

版本号规则：`1.0` → `1.0.1` → `1.0.2` 递增，**旧版本保留不删**。
从 1.0.1 起，Linux 版整体托管在本仓库（脚本、安装包、版本记录）；Windows 三版在主仓库
[miaofurry/MSweb](https://github.com/miaofurry/MSweb)。

## [1.0.3] — 2026-12-06

补上 32 位 ARM（armv7l / armhf），ARM 三档架构齐了。

### 新增
- **ARM32 全链路**：`install.sh` 识别 `armv7l` / `armv8l` / `armhf` → `ARCH=arm32`，安装包、
  Node（官方 `linux-armv7l`）、frpc（`linux_arm`）、cloudflared（`linux-arm`）全部取 32 位版本；
  新增 `MSweb-Linux-1.0.3-arm32.tar.gz`
- `package_linux.mjs` 支持 `--arch arm32`，并新增 `--version`，Linux 发行版号可独立于主仓推进
  （打包时同步改写面板 `app/version.mjs`）

### 说明
- ARM32 上 MySQL 同样走发行版 MariaDB（Oracle 没有 32 位 ARM 包）
- `armv6l`（树莓派 1 / Zero）明确拒绝：Node 22 没有 armv6 构建，提示换 armv7 设备

## [1.0.2] — 2026-12-06

Linux 版支持 ARM64（aarch64），同样一条命令装完；x86_64 安装包同步重出（脚本同源）。

### 新增
- **ARM64 全链路**：`install.sh` 按 `uname -m` 自动判定架构，安装包、Node、frpc、cloudflared
  都取对应 arm64 资产；`MSweb-Linux-1.0.2-arm64.tar.gz` 与 x64 包并列发布
- 打包脚本 `package_linux.mjs` 增加 `--arch x64|arm64`，产物名带架构后缀

### 修复
- ARM64 上 MySQL 不再硬找 Oracle 8.0.28（官方没有 aarch64 包），直接走发行版 MariaDB：
  装包 → AppArmor 白名单 → `mariadb-install-db` 初始化 → 软链进 `components/mysql/bin`
- x64 的 Oracle MySQL 下载补官方源兜底（镜像缺包时改走 dev.mysql.com）
- frpc / cloudflared 下载补 GitHub 官方兜底；cloudflared 固定 `2026.12.0`（latest 重定向在部分网络下超时）
- `libaio.so.1` 软链改用 `dpkg-architecture` 取真实 multiarch 路径，不再写死 `x86_64-linux-gnu`

## [1.0.1] — 2026-12-05

修复实际使用中踩到的四个问题，并把 Linux 版迁到本仓库。

### 修复
- **PHP 装不上**：脚本不再写死 `php8.2-cgi` / `php8.3-cgi`，先问 apt 有哪些 `phpX.Y-cgi`
  取最高版本（Ubuntu 26.04 自动装 `php8.5-cgi`）；扩展逐个安装，某个缺了不拖垮整体；
  装完打印 `php-cgi -v` 自证
- **面板里点「安装」只弹提示**：现在真的会装。安装器写白名单包装
  `/usr/local/sbin/msweb-deps` + `/etc/sudoers.d/msweb-deps`（NOPASSWD，只接受
  nginx/mysql/redis/php/frp/cloudflared），面板以普通用户调它，进度照样进任务条
- **一键安装不显示账号密码**：首次安装结束时直接把 `initial-credentials.log` 的内容打在屏幕上
- **公网提示写死作者域名**：改成通用说法（Cloudflare 隧道 / FRP 指向 `http://127.0.0.1:<端口>`）

### 平台兼容（实测 Ubuntu 26.04）
- MySQL 官方 minimal 包缺 `libaio` 起不来 → 自动回退发行版 MariaDB（注入 AppArmor 白名单 + root 初始化数据目录）
- nginx 非 root 绑不了 80/443 → 自动落到 8081/8443，临时目录写进站点目录
- Redis 缺 `liblzf` → 自动回退 `redis-server` 包

### 调整
- **仓库迁移**：Linux 版从主仓库迁到 `miaofurry/msweb-linux`；主仓 Releases 里的 Linux 资产已移除，
  `install.sh` 的安装包下载地址指向本仓 Releases，国内镜像不受影响

## [1.0] — 2026-12-04

首个 Linux 版（内容对应主仓库当时的 1.0.8）。

### 新增
- **一键部署**：`curl -fsSL https://raw.githubusercontent.com/miaofurry/msweb-linux/main/install.sh | sudo bash`，
  国内镜像 `https://dawn.jmjmc.icu/install.sh`
- Node 运行时（内置优先）、面板本体解包、组件按系统包方式安装、端口自动避让、systemd 服务
- `msweb` 命令：`start` / `stop` / `restart` / `status` / `logs` / `follow` / `deps` / `service`
- 卸载脚本 `uninstall.sh`（默认保留数据，`--purge` 连目录删）
