#!/bin/bash

CURRENT_DIR=$(dirname "$0")
ROOT_DIR=$(cd "$CURRENT_DIR/.." && pwd)

# 导入日志模块和检查工具模块
source $ROOT_DIR/logger.sh
source $ROOT_DIR/utils/check_utils.sh
source $ROOT_DIR/utils/utils.sh

# 主要安装流程
log_info "开始安装Docker CE"

# 检查必要的命令
check_command "dnf" || exit 1
check_command "systemctl" || exit 1

# 检查并安装wget
if ! check_command "wget"; then
    log_info "安装wget工具"
    yum -y install wget || exit 1
fi

# 检查Docker是否已运行
DOCKER_WAS_RUNNING=0
if docker info >/dev/null 2>&1; then
    DOCKER_WAS_RUNNING=1
fi

# 检查Docker是否已安装
if [ "$DOCKER_WAS_RUNNING" -eq 0 ]; then
    # 添加docker-ce yum源
    log_info "添加docker-ce yum源(中科大)"
    sudo dnf config-manager --add-repo https://mirrors.ustc.edu.cn/docker-ce/linux/centos/docker-ce.repo
    
    # 切换中科大源
    if [ -f "/etc/yum.repos.d/docker-ce.repo" ]; then
        log_info "切换到中科大源"
        sed -i 's#download.docker.com#mirrors.ustc.edu.cn/docker-ce#g' /etc/yum.repos.d/docker-ce.repo
    fi

    # 安装docker-ce
    log_info "安装docker-ce"
    yum -y install docker-ce
fi

# 配置daemon
DOCKER_CONFIG_CHANGED=0
log_info "配置Docker daemon"
check_directory "/etc/docker"
check_directory "/etc/systemd/system/docker.service.d"
check_directory "/data/docker"

if [ ! -f "/etc/docker/daemon.json" ] || ! grep -q "data-root" "/etc/docker/daemon.json"; then
    cat > /etc/docker/daemon.json <<EOF
{
  "data-root": "/data/docker",
  "exec-opts": ["native.cgroupdriver=systemd"],
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "100m",
    "max-file": "100"
  },
  "registry-mirrors": [
    "https://docker.1ms.run",
    "https://docker.1panel.live",
    "https://docker.xuanyuan.me",
    "https://dockerproxy.net",
    "https://docker.fast360.cn",
    "https://cloudlayer.icu",
    "https://docker-registry.nmqu.com",
    "https://hub.amingg.com",
    "https://docker.amingg.com",
    "https://docker.hlmirror.com"
  ]
}
EOF
    DOCKER_CONFIG_CHANGED=1
    log_info "已创建Docker daemon配置文件"
fi

# 仅在Docker未运行或配置发生变化时重启，避免中断现有容器
systemctl daemon-reload || {
    log_error "重新加载systemd配置失败"
    exit 1
}
if [ "$DOCKER_WAS_RUNNING" -eq 0 ] || [ "$DOCKER_CONFIG_CHANGED" -eq 1 ]; then
    log_info "重启Docker服务"
    systemctl restart docker || {
        log_error "重启Docker服务失败"
        exit 1
    }
else
    log_info "Docker已运行且配置未变化，跳过重启以保留现有容器"
fi
systemctl enable docker || {
    log_error "启用Docker开机自启失败"
    exit 1
}
if ! docker info >/dev/null 2>&1; then
    log_error "Docker服务未正常运行"
    exit 1
fi

log_info "Docker CE安装完成"
