# miniDLNA（只评估，不出包）

## 上游与许可证

- 上游：[minidlna（SourceForge）](https://sourceforge.net/projects/minidlna/)，
  GPL-2.0-only。
- 若将来出包，二进制按 GPL-2.0 分发；本仓脚本本身
  是 Apache-2.0。

## 跟随方式

不出包，无跟随构建。若将来接入，按 GitHub Actions
定时查 SourceForge 发布目录、有新版才编的口径。

## 更新活跃度

低。最新 1.3.3（2023-05-31），多年无新版。

## 为什么不出包

- 依赖链重且碎：sqlite3、ffmpeg 的
  libavformat/libavcodec/libavutil、libexif、
  libjpeg、libid3tag、libvorbis/libogg、FLAC 等，
  全静态交叉编译脚本巨大且脆；动态链接又依赖固件
  自带这些库，小固件不保证有。
- 体积与收益不匹配：DLNA 媒体服务在小闪存路由器上
  是低频需求，为它背一整套 ffmpeg 静态库不划算。
- 替代：文件共享用本仓 WebDAV（dufs，gz 约 1.7 MB，
  带 Web 浏览/上传）；电视/播放器非要 DLNA 的，
  请用固件自带或 OpenWrt 软件源的 minidlna 包
  （依赖由固件包管理解决）。

## 状态

只评估，不出包，无 build.sh。未验项：无（未构建）。
