# 两台 Mac 之间同步文字和图片

两台电脑登录桌面，连接后在任意一端按 ⌘C，等对端收到再按 ⌘V。
组件在后台运行，不接管快捷键。打开旧菜单栏看到的是 **Windows 配对状态**。

| 可以同步 | 不会同步 |
| --- | --- |
| 单项纯文字，UTF-8 最多 1 MiB | 启动前和断线期间的内容、富文本排版 |
| 单张 PNG 或 TIFF 图片内容，传输为 PNG | 访达中复制的文件、文件夹、多项复制 |
| 原始图片和输出各最多 32 MiB，最多 3200 万像素，单边最多 32768 像素 | 带已知敏感、临时、远程来源或 CopyBridge 标记的项目 |

**开启后会自动发送符合条件的新复制。** 普通文本中的口令、验证码等不一定有敏感标记。
请只连接自己信任的两台电脑。处理机密资料前先停用，不要依赖锁屏暂停。
如果两台电脑上同时启用了其他剪贴板工具，建议只保留一种同步方式。

## 选定两端

- A 主动连接，B 接受连接。两端都能收发，角色与芯片无关。
- 两台 Mac 需要 macOS 14 或更新、Swift 编译工具和系统自带的 OpenSSH、nc。使用相同版本源码，在两端各自构建。
- B 的系统「远程登录」需要已允许目标桌面账户使用 SSH，端口为 22。安装脚本不会开启它。
- 使用可信局域网内稳定的私有 IPv4 地址。两端地址前三段必须相同，末段在 1 至 254 之间且不同。只选择活动的以太网或 Wi-Fi 接口（`en*`）。不支持主机别名、跨网段转发或自动发现。
- 以下 `A_IP`、`B_IP` 代表各自的实际地址，`B_USER` 是 B 上运行 `id -un` 看到的短用户名。短用户名仅接受 1 至 64 位英文字母、数字、下划线、点和连字符，开头不能是点或连字符。

## 先构建，再授权

在两端的仓库根目录各运行一次。构建会生成 arm64 和 x86_64 应用并进行本地签名校验，不安装或启动服务。

```sh
bash scripts/macos/build-mac-lan.sh
bash scripts/macos/test-mac-lan.sh
```

第二条只使用独立命名剪贴板和本地套接字，不连接其他设备。测试内容见[验证记录](VERIFICATION.md#mac-lan)。

### 1. 在 A 准备独立身份

以下步骤只用于首次配置。遇到同名文件先核实用途，保留已有文件。
将私钥留在 A，**只把以 `.pub` 结尾的公钥**通过可信渠道交给 B。

```sh
mkdir -p -m 700 "$HOME/.ssh"
ssh-keygen -t ed25519 -C CopyBridgeMacLAN -f "$HOME/.ssh/copybridge_maclan"
```

后台连接不会提示输入口令，也不读取 SSH 代理的身份。此配置需要专用、可无交互读取的私钥。
若选择空口令，任何能读取私钥的人都可能使用这份授权。确保私钥权限为 600，务必按下一步限权。
如果设备策略要求私钥口令，不要降低现有密钥的保护级别来安装这个组件。

### 2. 在 B 只允许这把钥匙运行桥接命令

在 B 的目标桌面账户下，将下面模板**作为一整行追加**到 `~/.ssh/authorized_keys`。
把 `A_IP` 换成 A 的地址，把 `A_PUBLIC_KEY` 换成 A 的整行公钥。保留引号、反斜杠和 `$HOME` 字样。
若文件不存在，先建用户自己的 `~/.ssh` 目录（700）与 `authorized_keys` 文件（600）。不要重复添加一条无限制公钥。

```text
from="A_IP",restrict,command="exec \"$HOME/Applications/CopyBridgeMacLAN.app/Contents/MacOS/CopyBridgeMacLAN\" --relay" A_PUBLIC_KEY
```

这条授权限制来源和执行命令，关闭端口转发、终端和代理转发。参见 [OpenSSH 公钥选项](https://man.openbsd.org/sshd.8#AUTHORIZED_KEYS_FILE_FORMAT)。
能以同一桌面账户执行其他命令的用户或程序也能访问这个账户的本地套接字。

### 3. 在 A 核对 B 的主机身份

在 B 本机查看系统 SSH 主机**公钥** `/etc/ssh/ssh_host_ed25519_key.pub`，用可信方式核对指纹和公钥。
在 A 单独新建 `~/.ssh/copybridge_maclan_known_hosts`（600），写入一行，按下方格式填入 B 的真实地址以及公钥里的算法和公钥字段。

```text
B_IP ssh-ed25519 B_HOST_PUBLIC_KEY_DATA
```

可在 B 运行 `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`，在 A 运行 `ssh-keygen -lf ~/.ssh/copybridge_maclan_known_hosts`。
两边指纹必须相同。不要复制主机私钥，也不要关闭主机校验。

## 安装与使用

两台电脑分别在自己的桌面终端执行，不用 sudo。先在 **B** 运行

```sh
bash scripts/macos/install-mac-lan.sh "build/lan/$(uname -m)/CopyBridgeMacLAN.app" --listen
```

然后在 **A** 运行，先把两个引号里的占位符换成 B 的地址和短用户名。

```sh
bash scripts/macos/install-mac-lan.sh "build/lan/$(uname -m)/CopyBridgeMacLAN.app" --connect "B_IP" "B_USER"
```

安装会注册当前用户的登录启动项并立即尝试运行。已有安装不会被覆盖。
两端分别查看最新状态，核对本次启动时间。

```sh
launchctl print "gui/$(id -u)/local.copybridge.maclan"
tail -n 12 "$HOME/Library/Application Support/CopyBridgeMacLAN/events.log"
```

B 的 `LISTEN` 表示本地服务就绪。两边出现 `CONNECTED` 后，再复制一段无隐私的文字或一张图片。
接收端的 `RECEIVED` 表示已经写入，发送端的 `ACK` 表示对端已确认。连续快速复制可能只同步最后一项。
双方同时复制时，优先保留各自的新内容。系统没有原子条件写入接口，检查与写入之间仍有很短的竞争窗口。

## 连接不上时

- `NO_MATCHING_LAN` 表示 A 没有找到匹配的局域网来源地址，或目标地址属于本机。此时不会发起 SSH 连接。
- 看见 `DISCONNECTED` 时，A 会按 2、4、8、16、30 秒的间隔重试，之后保持 30 秒，另计连接耗时。握手成功后重置间隔。单帧读写限时 6 秒，慢网络上的大图可能失败。重连后请重新复制。
- 检查两端桌面是否已登录、B 的远程登录权限、地址、端口、专用密钥文件、授权行和主机指纹。B 的非交互式 shell 不应向标准输出打印欢迎语。
- A 地址变化时核对 B 的 `from` 限制。B 地址变化时重新核对主机公钥，更新专用主机记录并按下节重新配置 A。不要修改全局代理或其他 SSH 配对来排查。
- A 只为自身的 SSH 子进程指定 [独立配置](https://man.openbsd.org/ssh.1#F)，绑定本地来源地址，禁用代理命令、连接复用和转发。B 核对 SSH 会话地址后才接入同一用户的私有套接字。组件不开额外 TCP 监听，不改变系统网络或代理规则。实际路径仍由系统路由决定。
- 此组件不保存收件历史，事件日志只记录时间和状态。启动项包含对端地址与用户名，日志时间也可能透露活动规律，请勿公开配置或整个运行目录。
- Mac ↔ Windows 客户端仍按自己的开关运行。两种组件会忽略彼此接收的内容，但一份新的本机复制可能分别发送到两个已连接的对端。需要限制去向时请分别停用。

## 暂停、恢复、改配置和移除

**原菜单栏的暂停或退出不控制双 Mac 组件。** 在 A 和 B 的桌面终端分别执行下面的命令。先停止 A，再停止 B。

```sh
launchctl bootout "gui/$(id -u)/local.copybridge.maclan"
```

只执行以上命令，下次登录仍会自动启动。要在本次登录中恢复，先 B 后 A 分别运行

```sh
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/local.copybridge.maclan.plist"
```

需要长期停用、重新安装或移除时，先停止组件，确认对应服务已经退出。在访达中使用「前往文件夹」逐项处理。

1. 把 `~/Library/LaunchAgents/local.copybridge.maclan.plist` 移出启动目录并妥善保管，即可取消下次自动启动。
2. 如需重装或移除，再移走 `~/Applications/CopyBridgeMacLAN.app` 及 `~/Library/Application Support/CopyBridgeMacLAN/`。安装中途失败时也先核实并移走本次创建的项目。重装前重新核对授权，再按新参数执行安装。
3. 永久移除时，在 B 的 `authorized_keys` 中核对并只撤销这把专用公钥对应的一行。在 A 安全归档或删除 `copybridge_maclan`、`copybridge_maclan.pub`、`copybridge_maclan_known_hosts` 三份专用文件。
4. 保留原来的 `CopyBridge.app`、`local.copybridge.mac.plist`、Windows 配对数据、其他 SSH 授权和主机记录。
