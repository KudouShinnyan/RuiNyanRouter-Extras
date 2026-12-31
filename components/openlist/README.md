# OpenList 精简

多存储聚合网盘（本地、WebDAV、各类网盘挂载成一个网页
文件列表）。按需安装、手动/定时按卡片开关，不用可删。先明说：这是本仓体积最大的
一个，精简完 amd64 成品仍约 28 MiB，小闪存路由器慎装。

## 上游与许可证

- 上游：[OpenListTeam/OpenList](https://github.com/OpenListTeam/OpenList)，
  AGPL-3.0；前端
  [OpenListTeam/OpenList-Frontend](https://github.com/OpenListTeam/OpenList-Frontend)，
  MIT。
- 本组件是精简构建，不是官方发行版，不冒充官方。后端构建自
  未修改的上游源码，对应源码就是上游同版本 tag；前端取
  前端仓同版本 release 的 dist 包并删掉可选预览资源
  （见下）。构建脚本 `build.sh` 入仓可复现。二进制按
  AGPL-3.0 分发；本仓脚本本身是 Apache-2.0。

## 跟随方式与更新活跃度

- 跟随上游 release tag：构建时传后端版本号（如 `v4.2.10`），
  前端默认取同版本号的 dist 包（上游 build.sh 取的是
  frontend latest，这里钉同版本保证可复现；对不上时用
  `OPENLIST_FRONTEND_VERSION=<前端版本>` 覆盖）。
- 活跃度中高：v4.2.10 是 2026-11-19 发的，仓库
  2026-12-29 仍有推送。

## 精简口径

砍掉（前端可选重型预览资源，原始 dist 约 70.7 MB）：

- `static/monaco-editor`（约 25.6 MB）：网页内文本编辑器
- `static/mermaid`（约 5.5 MB）：markdown 里的 mermaid 图渲染
- `static/fonts`（约 5.8 MB）：思源黑体等内嵌字体，改用系统字体
- `static/libass-wasm`（约 2.7 MB）：ASS 字幕渲染
- `static/libheif`（约 1.6 MB）：HEIF 图片预览
- `*legacy*` 双份构建（约 11.9 MB）：给老浏览器的兼容包，
  只留现代浏览器版
- `*.map` sourcemap
- 后端 `CGO_ENABLED=0`（glebarez 纯 Go sqlite）静态构建、
  tags `jsoniter`（与上游一致）、`-trimpath -ldflags '-s -w'`、
  UPX 压缩。

保留（够用）：

- 前端核心：文件浏览、搜索、上传下载、管理后台、常规
  图片/视频/PDF/文本预览——前端是 OpenList 的核心，
  砍完仍约 17.6 MB，明说它和后端驱动一起是体积大头。
- 全部存储驱动：砍驱动要改 `drivers/all.go` 导入清单，
  挂载被砍的网盘会直接报错，所以不改源码全保留；
  这也是后端原始二进制近 117 MB 的主要原因。

够用边界：网页内文本编辑、mermaid 渲染、HEIF 预览、
ASS 字幕渲染不可用或降级，老浏览器打不开；其余与上游
同版本等价。需要完整预览的人请用上游发行版。

## 实测体积（amd64，2026-12-30 本机串行构建）

| 项 | 字节 |
|---|---|
| 前端 dist（砍可选预览资源后） | 17,617,961（原始 70,720,347） |
| 原始二进制（已 `-s -w`，含前端） | 116,895,904 |
| UPX 后二进制 | 29,628,440 |
| 二进制成品 | 29,632,804（约 28.3 MiB） |

已实测成品解压后 `openlist version` 正常输出
`Version: v4.2.10-slim`。

## 成品与构建

Releases 里 `openlist-slim-<架构>` + `.sha256`，
架构 arm64 / armv7 / amd64 / i386 / mipsle（mips 入参归一为
mipsle 软浮点）。其中只有 amd64 在本机实测过，其余架构
脚本支持但未逐一真机构建验证；mipsle 尤其存疑：上游
mips 系包走 musl CGO + `sqlite_cgo_compat` 标签，本脚本
是 `CGO_ENABLED=0` 纯 Go 构建，mipsle 能不能编过未验证，
编不出就明说、不冒充。

```sh
sh build.sh v4.2.10 arm64   # 架构 arm64/armv7/amd64/i386/mipsle
```
