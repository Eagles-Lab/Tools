# Tools 部署脚本使用说明

本目录提供 Rocky Linux 9（x86_64）下安装 Docker CE 和 Kubernetes 1.29.2 的脚本。所有脚本均需使用 `root` 执行，且应在 `/root/Tools` 目录下调用。

Kubernetes 使用 **Docker + cri-dockerd + Calico**，默认从阿里云镜像仓库拉取控制平面镜像。

> 下文示例使用 `192.168.33.132`（master01）和 `192.168.33.133`（node01），请替换为实际环境的值。

## 1. 运行前准备

### 1.1 系统与网络

- 各节点已配置最终使用的静态 IP、子网掩码和网关。
- 各节点可访问软件源、镜像源以及 `registry.aliyuncs.com`。
- 各节点主机名唯一，时间同步正常，节点之间网络互通。
- 每台节点有自己独立的 `/root/Tools` 目录。

**重要：** 当前 `init/init_network.sh` 只有在 `config/config.conf` 中的 `ip`、`netmask` 与当前网卡一致时才会跳过网络重配。请先通过系统工具配置好静态网络，并确保配置与现状一致，再执行安装脚本。

### 1.2 配置文件

`config/config.conf` 按当前节点填写：

master01：

```ini
apiserver=192.168.33.132
ip=192.168.33.132
netmask=24
gateway=192.168.33.2
```

node01（worker）：

```ini
apiserver=192.168.33.132
ip=192.168.33.133
netmask=24
gateway=192.168.33.2
```

- `apiserver`：控制平面对外通告的 API Server 地址，所有节点都填 master 的 IP。
- `ip`、`netmask`、`gateway`：当前节点自己的网络配置。`netmask` 填前缀长度，例如 `24`。

`config/hosts` 在所有节点保持一致，列出集群节点：

```text
192.168.33.132 master01
192.168.33.133 node01
```

`init_system_config.sh` 会按 `config/hosts` 更新 `/etc/hosts` 并设置当前节点主机名，脚本不会保留该文件之外的自定义 hosts 记录。

## 2. 只安装 Docker

只需要 Docker、不需要 Kubernetes 时，在目标节点执行：

```bash
cd /root/Tools
bash install/install_docker_ce.sh
```

脚本会完成以下工作：

- 未运行 Docker 时，从 Docker CE 源安装 `docker-ce`。
- 将 Docker 数据目录配置为 `/data/docker`。
- 配置 systemd cgroup、日志轮转和镜像加速地址。
- 启动并启用 Docker 服务。

如果 Docker 已在运行且现有配置包含 `data-root`，脚本不会覆盖配置，也不会无必要地重启 Docker。

验证：

```bash
docker version
docker info
systemctl status docker
```

只安装 Docker 时，不需要执行 `install_base.sh`、`install_master.sh` 或 `install_node.sh`，也不需要修改 `config.conf`。后续需要 Kubernetes 时，再执行下面的安装流程即可复用已有 Docker。

## 3. 安装单节点 Kubernetes

### 3.1 配置 master01

按 1.2 节填写 master 的 `config/config.conf`，并至少确认 `config/hosts` 包含：

```text
192.168.33.132 master01
```

### 3.2 初始化集群

```bash
cd /root/Tools
bash install/install_master.sh
```

`install_master.sh` 会自动执行基础环境准备，包括下载离线包、初始化系统、安装或检查 Docker、安装 cri-dockerd、加载镜像和安装 kubelet，然后执行：

1. `kubeadm init` 初始化控制平面；
2. 部署 Calico；
3. 等待 `master01` 变为 Ready（最长 300 秒）。

不要单独执行 `install/install_base.sh`，它是内部函数库。

### 3.3 验证

```bash
kubectl get nodes -o wide
kubectl get pods -A -o wide
```

脚本仅安装 Calico，不会安装 metrics-server 或 ingress-nginx。单节点若需要在该节点运行普通业务 Pod，可移除控制平面污点：

```bash
kubectl taint nodes master01 node-role.kubernetes.io/control-plane:NoSchedule-
```

## 4. 安装多节点 Kubernetes

当前脚本仅支持 **1 个 master + N 个 worker**，不支持多 master 高可用。当前版本不会从 master 自动 SSH 安装 worker，需要在每台 worker 上执行节点脚本。

### 4.1 准备每台节点

1. 为每台节点准备本目录中的脚本，复制到各自的 `/root/Tools`。
2. 每个节点分别填写自己的 `config.conf`：`ip`、`netmask`、`gateway` 使用本机值，`apiserver` 使用 master IP。
3. 所有节点的 `config/hosts` 包含 master 和所有 worker 的映射。
4. 确认所有节点的静态网络已配置完成，并与各自的 `config.conf` 一致。

### 4.2 先初始化 master

在 master 上执行：

```bash
cd /root/Tools
bash install/install_master.sh
```

确认 master 已 Ready：

```bash
kubectl get nodes -o wide
kubectl get pods -A -o wide
```

`install_master.sh` 会生成 `/root/Tools/join_command.sh`。推荐在 master 上刷新一次，以获得新 token 并避免重复附加 socket 参数：

```bash
kubeadm token create --print-join-command > /root/Tools/join_command.sh
chmod 600 /root/Tools/join_command.sh
```

`join_command.sh` 包含加入集群的 token 和 CA 校验值，默认 token 有效期为 24 小时。该文件权限应为 `600`，不要提交到版本库或泄露。

### 4.3 加入 worker

从 master 把加入命令复制到每台 worker：

```bash
scp /root/Tools/join_command.sh root@192.168.33.133:/root/Tools/join_command.sh
```

在 worker 上执行：

```bash
cd /root/Tools
chmod 600 join_command.sh
bash install/install_node.sh
```

`install_node.sh` 会先在该 worker 上执行基础安装，再自动使用 `join_command.sh` 加入集群。

### 4.4 验证

回到 master 执行：

```bash
kubectl get nodes -o wide
kubectl get pods -A -o wide
```

所有节点应为 Ready，且每个节点都有对应的 Calico Pod。增加更多 worker 时，重复 4.1、4.3、4.4 即可。

## 5. 脚本索引

| 脚本 | 用途 |
| --- | --- |
| `install/install_docker_ce.sh` | 独立安装或检查 Docker CE |
| `install/install_cri_docker.sh` | 安装 cri-dockerd，Kubernetes 的 Docker CRI 适配器 |
| `install/install_master.sh` | master 入口：基础安装、控制平面初始化、Calico、等待 Ready |
| `install/install_node.sh` | worker 入口：基础安装并加入集群 |
| `install/install_base.sh` | 内部基础安装流程，由 master/node 入口调用，不单独执行 |
| `install/install_kubelet.sh` | 内部脚本：安装 kubelet、kubeadm、kubectl |
| `utils/load_images.sh` | 内部脚本：加载离线镜像 |
| `install/install_registry.sh` | 可选：部署本地 Docker Registry，不是部署 Kubernetes 的前提；使用前请修改默认账号密码 |
| `install/install_cri_containerd.sh` | 未接入当前主流程，当前版本不建议直接使用 |

## 6. 注意事项

- 安装 Kubernetes 会修改 swap、SELinux、firewalld、主机名、`/etc/hosts` 和 Docker/systemd 配置，建议在实验或可恢复环境中使用，并提前备份。
- 默认禁用 swap 并注释 `/etc/fstab` 中的 swap 项，同时保留 `/etc/fstab` 备份。
- 安装 Kubernetes 会自动下载镜像包、Kubernetes RPM 包、cri-dockerd 和 Calico 清单，需要网络可达；下载失败时安装会停止。
- `kubeadm init` 使用真实 preflight 检查，不会再忽略全部错误。
- 多 worker 场景只需在 master 上初始化一次，不要在 worker 上执行 `install_master.sh`，也不要在 master 上执行 `install_node.sh`。
