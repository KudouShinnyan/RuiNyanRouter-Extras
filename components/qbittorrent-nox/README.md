# qBittorrent-nox（只评估，不出包）

## 上游与许可证

- 上游：[qbittorrent/qBittorrent](https://github.com/qbittorrent/qBittorrent)，
  GPL-2.0-or-later（带 OpenSSL 链接例外）。
- 若将来出包，二进制按 GPL-2.0+ 分发；本仓脚本本身
  是 Apache-2.0。

## 跟随方式

不出包，无跟随构建。若将来条件变化，按 GitHub Actions
定时查上游 release（release-X.Y.Z）、有新版才编的
口径接入。

## 更新活跃度

活跃。最新 release-5.3.2（2026-12-24 发布），仓库
2026-12-28 仍有推送。

## 为什么不出包

- 依赖链太重：Qt（Core/Network/Xml/Sql）+ libtorrent
  + Boost + OpenSSL + zlib，全静态交叉编译链长且脆，
  Qt 的插件/平台抽象在 musl 静态下尤其难收拾。
- 体积不适合小闪存：官方静态 nox amd64 二进制实测
  约 71 MB（74,116,992 B，2026-12-29 本地核查上游
  静态包），UPX 后仍是几十 MB 量级，塞不进小闪存
  路由器的够用边界。硬砍 Qt 功能等于砍 Web UI/分类/
  RSS 等常用功能，不符合精简口径。
- 替代：BT 下载用本仓 Transmission（gz 约 3.7 MB，
  带 Web UI/RPC）或 aria2（gz 约 2.1 MB，带 RPC）；
  非要 qBittorrent 的人请用上游静态包或固件自带包，
  卡片里指路径即可。

## 状态

只评估，不出包，无 build.sh。未验项：无（未构建）。
