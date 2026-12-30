#!/bin/bash

CURRENT_DIR=$(dirname "$0")
ROOT_DIR=$(cd "$CURRENT_DIR/.." && pwd)

# 导入日志模块和检查工具模块
source $ROOT_DIR/logger.sh
source $ROOT_DIR/utils/utils.sh

# 读取集群配置
CONFIG_FILE="${ROOT_DIR}/config/config.conf"
if [ ! -r "$CONFIG_FILE" ]; then
    log_error "无法读取配置文件: ${CONFIG_FILE}"
    exit 1
fi
source "$CONFIG_FILE"
if [ -z "${apiserver:-}" ]; then
    log_error "请在 ${CONFIG_FILE} 中配置 apiserver"
    exit 1
fi
if ! validate_ip "$apiserver"; then
    log_error "配置的 apiserver 不是有效 IPv4 地址: ${apiserver}"
    exit 1
fi

# 导入基础安装脚本
source $ROOT_DIR/install/install_base.sh
run_base_install

# 集群状态检查
if [ -f /etc/kubernetes/admin.conf ]; then
    log_warn "检测到已存在的集群配置"
    exit 0
fi

log_info "开始初始化Kubernetes控制平面"
kubeadm init \
    --apiserver-advertise-address="${apiserver}" \
    --image-repository registry.aliyuncs.com/google_containers \
    --kubernetes-version 1.29.2 \
    --service-cidr=10.10.0.0/12 \
    --pod-network-cidr=10.244.0.0/16 \
    --cri-socket unix:///var/run/cri-dockerd.sock

if [ $? -ne 0 ]; then
    log_error "控制平面初始化失败，请检查错误日志"
    exit 1
fi

# 生成join命令备份
log_info "保存节点加入命令到 ${ROOT_DIR}/join_command.sh"
kubeadm token create --print-join-command 2>/dev/null | sed 's/$/ --cri-socket unix:\/\/\/var\/run\/cri-dockerd.sock/' > ${ROOT_DIR}/join_command.sh
chmod 600 ${ROOT_DIR}/join_command.sh

# 配置kubectl访问权限
mkdir -p $HOME/.kube
cp -i /etc/kubernetes/admin.conf $HOME/.kube/config
chown $(id -u):$(id -g) $HOME/.kube/config

log_info "主节点初始化完成，节点加入命令已保存至 ${ROOT_DIR}/join_command.sh"

# 安装网络插件calico
log_info "安装网络插件calico"
if ! download_file calico-typha.yaml; then
    log_error "下载 Calico 清单失败"
    exit 1
fi
kubectl apply -f calico-typha.yaml || {
    log_error "应用 Calico 清单失败"
    exit 1
}

# 安装metrics-server

# 检查master01节点Ready（最多等待300秒）
READY_TIMEOUT_SECONDS=300
READY_CHECK_INTERVAL=5
elapsed=0
while true; do
    STATUS=$(kubectl get nodes -o jsonpath='{.items[?(@.metadata.name=="master01")].status.conditions[?(@.type=="Ready")].status}')
    if [ "$STATUS" == "True" ]; then
        log_info "master01节点状态正常"
        break
    fi
    if [ "$elapsed" -ge "$READY_TIMEOUT_SECONDS" ]; then
        log_error "等待master01节点Ready超时（${READY_TIMEOUT_SECONDS}秒）"
        kubectl get nodes -o wide || true
        kubectl get pods -n kube-system -o wide || true
        exit 1
    fi
    log_warn "master01节点尚未Ready，${READY_CHECK_INTERVAL}秒后重试..."
    sleep "$READY_CHECK_INTERVAL"
    elapsed=$((elapsed + READY_CHECK_INTERVAL))
done
