#!/bin/bash
set -e

# 1. 添加 dae 官方 OpenWrt feed
echo 'src-git dae https://github.com/daeuniverse/openwrt-packages.git' >> feeds.conf.default

# 2. 集成 MaoFan 主题与仪表盘三件套
git clone --depth 1 https://github.com/huladabang/luci-theme-maofan.git /tmp/maofan
mkdir -p package/maofan
cp -r /tmp/maofan/packages/* package/maofan/
rm -rf /tmp/maofan

# 3. 集成 EasyTier 官方 OpenWrt 插件与核心
git clone --depth 1 https://github.com/EasyTier/luci-app-easytier.git package/easytier

# 4. 修改默认主机名与管理 IP (192.168.8.1)
sed -i 's/ImmortalWrt/JDCloud-AX1800Pro/g' package/base-files/files/bin/config_generate
sed -i 's/OpenWrt/JDCloud-AX1800Pro/g' package/base-files/files/bin/config_generate
sed -i 's/192.168.1.1/192.168.8.1/g' package/base-files/files/bin/config_generate

# 5. 写入 512MB 内存、网络与稳定性内核参数调优
mkdir -p files/etc/sysctl.d
cat << 'SYSCTL' > files/etc/sysctl.d/99-router-tuning.conf
# 崩溃 3 秒自动重启自愈
kernel.panic=3

# 512MB 内存保护：大文件共享时优先回收页缓存，降低 OOM 风险
vm.swappiness=20
vm.vfs_cache_pressure=150
vm.min_free_kbytes=16384

# eBPF JIT 加速（提升 dae 转发效率）
net.core.bpf_jit_enable=1

# 连接跟踪与 TCP 性能调优（BBR + TFO + 跳过冗余 conntrack 校验）
net.netfilter.nf_conntrack_max=32768
net.netfilter.nf_conntrack_checksum=0
net.core.default_qdisc=fq_codel
net.ipv4.tcp_congestion_control=bbr
net.ipv4.tcp_fastopen=3
SYSCTL

# 6. 写入 IPQ60xx EDMA 网卡中断与 NAPI 线程绑核脚本（RX -> CPU 1, TX -> CPU 2）
mkdir -p files/etc/init.d
cat << 'SMP' > files/etc/init.d/smp_affinity
#!/bin/sh /etc/rc.common

START=94
PROG=smp_affinity

get_irq() {
	awk -v name="$1" '$NF == name { sub(/:$/, "", $1); print $1; exit }' /proc/interrupts
}

get_napi_threads() {
	local comm comm_path id pid
	TX_NAPI_ID=
	TX_PID=
	RX_NAPI_ID=
	RX_PID=
	for comm_path in /proc/[0-9]*/comm; do
		[ -r "$comm_path" ] || continue
		read -r comm < "$comm_path"
		case "$comm" in
		napi/eth0-[0-9]*)
			id="${comm##*-}"
			pid="${comm_path#/proc/}"
			pid="${pid%/comm}"
			if [ -z "$TX_NAPI_ID" ] || [ "$id" -lt "$TX_NAPI_ID" ]; then
				TX_NAPI_ID="$id"
				TX_PID="$pid"
			fi
			if [ -z "$RX_NAPI_ID" ] || [ "$id" -gt "$RX_NAPI_ID" ]; then
				RX_NAPI_ID="$id"
				RX_PID="$pid"
			fi
			;;
		esac
	done
}

enable_affinity_edma() {
	local seconds=0 rx_irq tx_irq
	while [ "$seconds" -lt 60 ]; do
		rx_irq="$(get_irq edma_rxdesc)"
		tx_irq="$(get_irq edma_txcmpl)"
		get_napi_threads
		[ -n "$rx_irq" ] && [ -n "$tx_irq" ] &&
			[ -n "$RX_PID" ] && [ -n "$TX_PID" ] &&
			[ "$RX_PID" != "$TX_PID" ] && break
		seconds=$((seconds + 1))
		sleep 1
	done

	[ -n "$rx_irq" ] && [ -n "$tx_irq" ] &&
		[ -n "$RX_PID" ] && [ -n "$TX_PID" ] &&
		[ "$RX_PID" != "$TX_PID" ] || return

	echo 2 > "/proc/irq/$rx_irq/smp_affinity" 2>/dev/null || true
	echo 4 > "/proc/irq/$tx_irq/smp_affinity" 2>/dev/null || true
	if command -v taskset >/dev/null 2>&1; then
		taskset -p 2 "$RX_PID" >/dev/null 2>&1 || true
		taskset -p 4 "$TX_PID" >/dev/null 2>&1 || true
	fi
	logger -t "$PROG" "Pinned edma_rxdesc($rx_irq)/NAPI($RX_PID) to CPU1, edma_txcmpl($tx_irq)/NAPI($TX_PID) to CPU2"
}

boot() {
	enable_affinity_edma &
}
SMP
chmod +x files/etc/init.d/smp_affinity

# 7. 首次开机初始化：MaoFan 默认主题、中国时区、启用 EDMA 绑核、关闭流卸载、5G Wi-Fi 20dBm 限功率
mkdir -p files/etc/uci-defaults
cat << 'INIT' > files/etc/uci-defaults/99-custom-init
# 默认启用 MaoFan 主题
uci set luci.main.mediaurlbase='/luci-static/maofan'
uci commit luci

# 设置中国时区
uci set system.@system[0].zonename='Asia/Shanghai'
uci set system.@system[0].timezone='CST-8'
uci commit system

# 启用 EDMA 中断绑核服务
/etc/init.d/smp_affinity enable

# 关闭防火墙流卸载，避免绕过 dae 的 eBPF 钩子
uci set firewall.@defaults[0].flow_offloading='0'
uci set firewall.@defaults[0].flow_offloading_hw='0'
uci commit firewall

# 确保无线配置文件已生成，再将亚瑟 5G Wi-Fi 设为 CN 区域与 20dBm（避免高功率下速率受限）
[ -s /etc/config/wireless ] || wifi config
for radio in $(uci show wireless 2>/dev/null | grep "=wifi-device" | cut -d'.' -f2 | cut -d'=' -f1); do
    uci set wireless.${radio}.country='CN'
    band=$(uci -q get wireless.${radio}.band)
    if [ "$band" = "5g" ]; then
        uci set wireless.${radio}.txpower='20'
    fi
done
uci commit wireless

exit 0
INIT
chmod +x files/etc/uci-defaults/99-custom-init

# 8. 切换 jdcloud_re-ss-01 为 LZMA 压缩 FIT 镜像（内核 + BTF 超出 6MB 分区，gzip 压不进；LZMA 通常省 15-20%）
# 只改这一台设备，不动其他机型；FitImageLzma 已是 qualcommax 目标的既有选项
sed -i '/^define Device\/jdcloud_re-ss-01$/,/^endef$/ s/\$(call Device\/FitImage)/$(call Device\/FitImageLzma)/' target/linux/qualcommax/image/ipq60xx.mk
