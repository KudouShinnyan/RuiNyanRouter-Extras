# opkg（OpenWrt 包管理器精简版）

OpenWrt 官方 opkg-lede 的极限精简静态版：musl 静态、-Os、UPX，
关 usign 签名校验（源走 https、包带 sha256），libubox 只编
blob/md5/utils 三文件。装到独立目录用，不碰系统根目录，
详见 RuiNyanRouter 的 opkg 工具卡（搜索/装卸/兼容性自动判）。

非路由器也能跑：下载对应架构二进制，`opkg -f <你的opkg.conf> update`，
conf 里 dest/lists_dir 指到自己的目录即可。

多分区：patch 存 `patches/`，Actions/本地 build.sh 拉上游 opkg-lede 后逐个打。`-d <dest>` 只决定新包装到哪个根，依赖只要任一根的 status 账本里已装就算满足，跨根复用不重复装。

版本号是上游日期版加咱们的修订号（如 `2025.11.05.1`）：上游不变、再改 patch 就递增修订号，上游出新版就跟新版、修订号重新从 `.1` 算。功能更新发新 Release，不清旧版。
