# MSweb Linux · 一键部署

MSweb 建站面板的 Linux 版安装脚本。一条命令装好 Node 运行时、面板本体，以及 nginx / MySQL / Redis / PHP 四件套，装完直接能建站。

- 支持：Debian 12 / Ubuntu 22.04+（含 24.04 / 26.04，x86_64）
- 面板端口：`11451`
- 组件端口自动避让：80→8081、443→8443、3306→3307、6379→6380、9000→9001（被占用时才改）
- 装成 systemd 服务，开机自启；数据在 `<安装目录>/data/`，重复执行脚本＝升级，不会覆盖站点和数据库

## 一键安装

```bash
curl -fsSL https://raw.githubusercontent.com/miaofurry/msweb-linux/main/install.sh | sudo bash
```

国内网络用镜像源（同一份脚本）：

```bash
curl -fsSL https://dawn.jmjmc.icu/install.sh | sudo bash
```

装完打开 `http://<服务器IP>:11451`。**初始账号密码在安装结束时会直接打在屏幕上**（同时写进 `/opt/msweb/data/logs/initial-credentials.log`），第一次登录按要求改掉用户名和密码。

## 常用参数

```bash
# 换端口 / 换目录
curl -fsSL https://dawn.jmjmc.icu/install.sh | sudo bash -s -- --port 8080 --prefix /vol1/msweb

# 只装面板，不装 nginx/mysql/redis/php（自己已经有环境了）
curl -fsSL https://dawn.jmjmc.icu/install.sh | sudo bash -s -- --no-deps

# 只补装组件（面板已经在跑的时候用）
curl -fsSL https://dawn.jmjmc.icu/install.sh | sudo bash -s -- --deps-only
```

也可以用环境变量：`MSWEB_PORT`、`MSWEB_PREFIX`、`MSWEB_MIRROR`、`MSWEB_USER`。

## 日常运维

装完会有一个 `msweb` 命令：

```bash
sudo msweb status          # 看面板在不在跑
sudo msweb restart         # 重启
sudo msweb logs 100        # 最近 100 行日志
sudo msweb follow          # 实时跟日志
sudo msweb deps            # 重新装一遍组件
sudo msweb service user    # 重装 systemd 服务（指定运行用户）
```

日志：`/opt/msweb/data/logs/`（panel.log / nginx.log / mysql.log / redis.log / php.log）。

## 组件说明

Linux 版不下载 Windows 的 zip 包，而是直接用系统包：

| 组件 | 来源 |
| --- | --- |
| Node | 优先用内置 `runtime/node`，其次系统 `node`（≥18），最后从镜像取官方 v22 免安装包 |
| nginx | `apt-get download` + `dpkg -x` 提取二进制（不会自动起服务抢 80 端口）；端口 <1024 绑不上时自动落到 8081/8443 |
| PHP | 先问 apt 有哪些 `phpX.Y-cgi` 取最高版本（26.04 是 8.5），扩展逐个装，软链到 `components/php/php-cgi` |
| MySQL | 先试 Oracle 官方 minimal tarball（8.0.28）；缺 `libaio` 起不来时自动回退发行版 MariaDB，并写好 AppArmor 白名单、以 root 完成数据目录初始化 |
| Redis | 系统已装则软链，否则从 `redis-tools` 提取，缺 `liblzf` 时回退 `redis-server` 包 |
| frpc / cloudflared | 从镜像下载；系统已装 cloudflared 则软链 |

安装器会创建 `/usr/local/sbin/msweb-deps`（白名单：nginx/mysql/redis/php/frp/cloudflared）和对应的
`/etc/sudoers.d/msweb-deps`（NOPASSWD）。这样面板里点「安装 / 重装组件」是真的会装，进度也会走任务条，
不需要再回终端敲 `sudo msweb deps`（那条命令仍然保留，方便命令行操作）。

## 卸载

```bash
curl -fsSL https://dawn.jmjmc.icu/uninstall.sh | sudo bash            # 停服务、删单元，保留数据
curl -fsSL https://dawn.jmjmc.icu/uninstall.sh | sudo bash -s -- --purge   # 连目录一起删
```

## 常见问题

**面板起不来？** 先看日志：

```bash
sudo msweb status
sudo journalctl -u msweb -n 50 --no-pager
tail -50 /opt/msweb/data/logs/panel.log
```

**端口被占用？** 重跑安装脚本会自动挑空闲端口，也可以手动 `--port`。

**想换域名访问？** 在 Cloudflare 隧道（或 FRP）里加一条：`你的域名 → http://127.0.0.1:11451`。

---

主仓库：[miaofurry/MSweb](https://github.com/miaofurry/MSweb) · 面板本体（Lite / 标准版 / 桌面版 / Linux 版同版本号）
