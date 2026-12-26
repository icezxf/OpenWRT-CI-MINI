#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

. $(dirname "$(realpath "$0")")/function.sh
#移除luci-app-attendedsysupgrade
sed -i "/attendedsysupgrade/d" $(find ./feeds/luci/collections/ -type f -name "Makefile")
#修改默认主题
sed -i "s/luci-theme-bootstrap/luci-theme-$WRT_THEME/g" $(find ./feeds/luci/collections/ -type f -name "Makefile")
#修改immortalwrt.lan关联IP
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $(find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js")
#添加编译日期标识
sed -i "s/(\(luciversion || ''\))/(\1) + (' \/ DaeWRT-$WRT_DATE')/g" $(find ./feeds/luci/modules/luci-mod-status/ -type f -name "10_system.js")

WIFI_SH=$(find ./target/linux/{mediatek/filogic,qualcommax}/base-files/etc/uci-defaults/ -type f -name "*set-wireless.sh" 2>/dev/null)
WIFI_UC="./package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
#优先用 GitHub Secrets，未设置时退回默认值（开箱即用）
WIFI_KEY="${WIFI_PW:-gpsgpsgp}"
ROOT_HASH_PW="${ROOT_PW:-boc95566}"
[ -n "$WIFI_PW" ] || echo "INFO: 未设置 WIFI_PW secret，使用默认 WIFI 密码"
[ -n "$ROOT_PW" ] || echo "INFO: 未设置 ROOT_PW secret，使用默认 root 密码"

if [ -f "$WIFI_SH" ]; then
	#修改WIFI名称
	sed -i "s/BASE_SSID='.*'/BASE_SSID='$WRT_SSID'/g" $WIFI_SH
	#修改WIFI密码
	if [ -n "$WIFI_KEY" ]; then
		sed -i "s/BASE_WORD='.*'/BASE_WORD='$WIFI_KEY'/g" $WIFI_SH
	fi
elif [ -f "$WIFI_UC" ]; then
	#新版 mac80211.uc 改为函数生成；用多层替换，不依赖单一行结构
	#1) 直接改 default_ssid 返回值（去掉频段后缀，两频段同名）
	sed -i "s|return substr(hostname, 0, size) + '-' + suffix;|return '$WRT_SSID';|" $WIFI_UC
	#2) 改兜底字面量（防止上游改了 return 行后仍落到 OWRT / 12345678）
	sed -i "s/'OWRT'/'$WRT_SSID'/g" $WIFI_UC
	sed -i "s/'12345678'/'$WIFI_KEY'/g" $WIFI_UC
	#3) 改旧版 preset.key 写法（若存在）
	sed -i "s|preset.key : '12345678'|preset.key : '$WIFI_KEY'|g" $WIFI_UC
	#4) 修改WIFI地区
	sed -i "s/'US'/'CN'/" $WIFI_UC
	#加密方式已由 mac80211.uc 内置为 psk2+ccmp / sae+ccmp，无需修改

	#5) 始终投放开机覆盖脚本，兜底保证 /etc/config/wireless 名称与密码
	mkdir -p ./files/etc/uci-defaults
	cat > ./files/etc/uci-defaults/99-wifi-defaults <<EOF_WIFI
#!/bin/sh
# 覆盖默认 WiFi 名称与密码（首次启动执行一次，成功后自动删除）
[ -f /etc/config/wireless ] || exit 0

uci -q set wireless.default_radio0.ssid='$WRT_SSID'
uci -q set wireless.default_radio0.key='$WIFI_KEY'
uci -q set wireless.default_radio0.encryption='psk2+ccmp'
uci -q set wireless.default_radio0.disabled='0'
if uci -q get wireless.default_radio1 >/dev/null 2>&1; then
	uci -q set wireless.default_radio1.ssid='$WRT_SSID'
	uci -q set wireless.default_radio1.key='$WIFI_KEY'
	uci -q set wireless.default_radio1.encryption='psk2+ccmp'
	uci -q set wireless.default_radio1.disabled='0'
fi
if uci -q get wireless.default_radio2 >/dev/null 2>&1; then
	uci -q set wireless.default_radio2.ssid='$WRT_SSID'
	uci -q set wireless.default_radio2.key='$WIFI_KEY'
	uci -q set wireless.default_radio2.encryption='psk2+ccmp'
	uci -q set wireless.default_radio2.disabled='0'
fi
uci -q commit wireless

exit 0
EOF_WIFI
	chmod +x ./files/etc/uci-defaults/99-wifi-defaults
fi

#podman 依赖的 Rust 包需要 rust 工具链：本树（VIKINGYFY/immortalwrt main）缺少 rust 支持，
#而 feeds/packages master 已把 lang/rust 移出。从 openwrt-25.12 分支取回旧式 rust 工具链，
#并把 podman 栈对齐到同一分支（podman/crun/aardvark-dns/netavark），
#同时补回 glib2 依赖的 libffi（master 也已移除）
if [ ! -d ./feeds/packages/lang/rust ]; then
	_imm_pkg="$(mktemp -d)"
	git clone -q --depth=1 --single-branch -b openwrt-25.12 https://github.com/immortalwrt/packages "$_imm_pkg/packages"
	for _p in lang/rust libs/libffi utils/podman utils/crun net/aardvark-dns net/netavark; do
		rm -rf "./feeds/packages/$_p"
		cp -a "$_imm_pkg/packages/$_p" "./feeds/packages/$_p"
	done
	rm -rf "$_imm_pkg"
	mkdir -p ./package/feeds/packages
	for _p in lang/rust libs/libffi utils/podman utils/crun net/aardvark-dns net/netavark; do
		ln -sfn "../../../feeds/packages/$_p" "./package/feeds/packages/$(basename $_p)"
	done
	rm -rf ./tmp/.packageinfo ./tmp/.packageinfo.* ./tmp/info 2>/dev/null
	echo "rust 工具链、libffi 与 podman 依赖已从 openwrt-25.12 分支补齐"
fi

#投放自定义文件（默认旁路由配置等）
mkdir -p ./files
cp -a $GITHUB_WORKSPACE/files/. ./files/
chmod +x ./files/etc/uci-defaults/* 2>/dev/null

#默认 root 密码：从 GitHub Secrets 读取，构建时再生成哈希，仓库里不留明文与哈希
if [ -n "$ROOT_HASH_PW" ]; then
	mkdir -p ./files/etc/uci-defaults
	ROOT_HASH=$(openssl passwd -6 "$ROOT_HASH_PW")
	cat > ./files/etc/uci-defaults/99-root-password <<EOF
#!/bin/sh
ROOT_HASH='$ROOT_HASH'

[ -f /etc/shadow ] || exit 0

if grep -q "^root:\$ROOT_HASH:" /etc/shadow; then
	exit 0
fi

sed -i "s|^root:[^:]*:|root:\$ROOT_HASH:|" /etc/shadow

exit 0
EOF
	chmod +x ./files/etc/uci-defaults/99-root-password
	echo "root 密码已注入（首次开机生效）"
else
	echo "WARNING: 未设置 ROOT_PW secret，固件 root 将是空密码！"
fi

CFG_FILE="./package/base-files/files/bin/config_generate"
#修改默认IP地址
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $CFG_FILE
#修改默认主机名
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" $CFG_FILE

vlmcsd_patches="./feeds/packages/net/vlmcsd/patches/"
mkdir -p $vlmcsd_patches && cp -f ../patches/001-fix_compile_with_ccache.patch $vlmcsd_patches

sed -i 's/mirrors.vsean.net\/openwrt/mirror.nju.edu.cn\/immortalwrt/g' ./package/emortal/default-settings/files/99-default-settings-chinese

#配置文件修改
echo "CONFIG_PACKAGE_luci=y" >> ./.config
echo "CONFIG_LUCI_LANG_zh_Hans=y" >> ./.config
echo "CONFIG_PACKAGE_luci-theme-$WRT_THEME=y" >> ./.config
#echo "CONFIG_PACKAGE_luci-app-$WRT_THEME-config=y" >> ./.config

#手动调整的插件
if [ -n "$WRT_PACKAGE" ]; then
	echo -e "$WRT_PACKAGE" >> ./.config
fi

#高通平台调整
DTS_PATH="./target/linux/qualcommax/dts/"
if [[ "${WRT_TARGET^^}" == *"QUALCOMMAX"* ]]; then
	#取消nss相关feed
	echo "CONFIG_FEED_nss_packages=n" >> ./.config
	echo "CONFIG_FEED_sqm_scripts_nss=n" >> ./.config
	#开启sqm-nss插件
	echo "CONFIG_PACKAGE_luci-app-sqm=y" >> ./.config
	echo "CONFIG_PACKAGE_sqm-scripts-nss=y" >> ./.config
	#设置NSS版本
	echo "CONFIG_NSS_FIRMWARE_VERSION_11_4=n" >> ./.config
	if [[ "${WRT_CONFIG,,}" == *"ipq50"* ]]; then
		echo "CONFIG_NSS_FIRMWARE_VERSION_12_2=y" >> ./.config
	else
		echo "CONFIG_NSS_FIRMWARE_VERSION_12_5=y" >> ./.config
	fi
	#无WIFI配置调整Q6大小
	if [[ "${WRT_CONFIG,,}" == *"wifi"* && "${WRT_CONFIG,,}" == *"no"* ]]; then
		find $DTS_PATH -type f ! -iname '*nowifi*' -exec sed -i 's/ipq\(6018\|8074\).dtsi/ipq\1-nowifi.dtsi/g' {} +
		echo "qualcommax set up nowifi successfully!"
	fi
	#其他调整
	echo "CONFIG_PACKAGE_kmod-usb-serial-qualcomm=y" >> ./.config
fi
#亚瑟修复USB2.0日志报错问题
wget -qO - https://github.com/davidtall/immortalwrt/commit/ce39feb4.patch | patch -p1
cat ./target/linux/qualcommax/dts/ipq6000-re-ss-01.dts
