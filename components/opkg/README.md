# opkg（OpenWrt 包管理器精简版）

OpenWrt 官方 opkg-lede 的极限精简静态版：musl 静态、-Os、UPX，
关 usign 签名校验（源走 https、包带 sha256），libubox 只编
blob/md5/utils 三文件。装到独立目录用，不碰系统根目录，
详见 RuiNyanRouter 的 opkg 工具卡（搜索/装卸/兼容性自动判）。

非路由器也能跑：下载对应架构二进制，`opkg -f <你的opkg.conf> update`，
conf 里 dest/lists_dir 指到自己的目录即可。
