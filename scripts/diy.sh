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

# 4. 集成适配 25.12 / nftables 的 AdGuard Home LuCI 插件
git clone --depth 1 https://github.com/w9315273/luci-app-adguardhome.git package/luci-app-adguardhome

# 5. 修改默认主机名与管理 IP (192.168.8.1)
sed -i 's/OpenWrt/JDCloud-AX1800Pro/g' package/base-files/files/bin/config_generate
sed -i 's/192.168.1.1/192.168.8.1/g' package/base-files/files/bin/config_generate

# 6. 首次开机自动切换默认主题为 MaoFan
mkdir -p files/etc/uci-defaults
cat << 'EOF' > files/etc/uci-defaults/99-maofan-default
uci set luci.main.mediaurlbase='/luci-static/maofan'
uci commit luci
exit 0
EOF
chmod +x files/etc/uci-defaults/99-maofan-default
