# 引擎移植验证说明

`App/MapArtEngine.swift` 是安卓版 `MapArtEngine.java` 的忠实移植。
本机（Linux VM）无 Swift 工具链（`swift --version` 查无此命令），
因此 Swift 代码本身**未编译、未运行**；验证分两层：

## 1. Python 等价验证（已跑，529 项全过）

```
python3 Verification/verify_port.py
```

- 静态核对 Swift 源码：关键常量、API 名、中文报错文案与 Java 版
  逐项对照（唯一预期差异：「导入参数为空」在 Swift 非可选
  `Options` 下不可达）、无 UI 依赖、括号配平、SHA-256 回退常量表。
- 原语镜像：CRC32C 已知向量、纯 Swift SHA-256/inflate 回退的
  算法镜像（对 zlib 各等级原始 DEFLATE 流、stored 流、以及
  prototype-db 真实压缩块）、stored-block 编码、zlib 封装剥头尾
  与 Adler32 校验、NBT 尺寸与模板自校验。
- 引擎等价镜像跑真实存档副本（大表硬链接、MANIFEST 真复制，
  源 prototype-db 只读且前后快照一致）：
  基线 858,569 条记录、聚合哈希
  `c3cb37812b0f97b499d651c68264f0073f941a8a25c9ac72d8612393e6ec4883`；
  4×4/5bit/平滑石头背板 `mapart:海报1` 增量 23,930 字节
  （estimate 20,464；安卓 AWT 测试图实测 26,259，测试图不同
  只应同量级）、撞名中文报错且文件不变、2×2 无背板增量
  10,934、2×2/4bit 石英增量 6,834；每步独立回读校验像素、
  模板逐格、中心 %128==0、MANIFEST next_file/last_sequence、
  原有记录聚合哈希不变。合成小库覆盖去重/复用/取消/
  MANIFEST padding+分片/.log seq 基线/超长模板名/
  孤儿表与旧日志忽略（只扫 MANIFEST 存活表与当前日志）。
- 网易加解密往返（镜像 `App/SaveCrypto.swift`，核心移植自存档解密
  DecryptEngine）：默认密钥/自定义密钥（CURRENT 明文反推）/长
  MANIFEST 号往返逐字节还原、.log 撞魔数不误判、LOCK/.log 不加密、
  旧版 AES 魔数/混合状态/坏 CURRENT/MANIFEST 缺失明确报错、
  全空正文往返、三格式（网易加密 zip/解密 zip/.mcworld）按 db
  魔数识别、直接注入镜像（临时校验→.bak 备份→原子替换、校验失败
  不碰原文件不覆盖旧备份、恢复备份）、静态核对 GPL-3.0 头/命名/
  默认另外导出/导出跟随导入格式/闪退回退项未加回/版本 0.2.5 (16)。
- 存档块压缩类型实测：type 4 共 5,736 块、type 0 共 2 块，
  无 snappy/zlib 封装块。type 4 = 原始 DEFLATE
  （Java `Deflater(9, nowrap=true)`），Apple Compression 的
  `COMPRESSION_ZLIB` 同为原始 DEFLATE（RFC 1951，无 zlib 头），
  直接对接；差别仅压缩等级（Compression 固定约 5 级 vs Java
  9 级），增量字节数不保证与安卓逐字节相等，解压结果一致。

注意：本机 `/tmp` 仅 512M 且常被占满，脚本工作副本放在
`Verification/.verify-work`（与源 db 同文件系统才能硬链接），
成功后自动删除。

## 2. Swift 命令行测试（待有工具链时跑）

```
swiftc -O App/MapArtEngine.swift Verification/EngineTestMain.swift \
    -o /tmp/mapart-engine-test
/tmp/mapart-engine-test [prototype-db/db 路径]
```

复制源 db 到临时目录，跑 scanDb 基线、4×4 带背板、撞名、
2×2 无背板、2×2/4bit 石英，校验 Result 与文件增量一致。
测试图与 `verify_port.py` 的 `make_tiles` 逐像素一致，
Swift 实测增量应与 Python 镜像同量级（Compression 5 级
压缩，略大于 Python zlib 9 级的 23,930）。

## 未验证

- Swift 源码编译（本机无工具链）：API 已与 UI 侧
  `ContentView.swift` 调用逐项对齐，但类型/语法错误只能靠
  首次 Xcode/CI 构建暴露。
- Compression 框架实际压缩字节数与 `compression_*_buffer`
  行为（格式口径已查证为原始 DEFLATE）。
- 游戏内显示（与安卓版相同，未真机验证）：结构方块加载、
  朝向、背板贴合、`mapart:` 命名空间接受度、parentMapId=-1。
