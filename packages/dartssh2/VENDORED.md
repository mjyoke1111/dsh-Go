# dartssh2 本地补丁

- 上游：<https://github.com/vicajilau/dartssh2>，pub.dev `dartssh2 4.1.0`。
- 原版归档：<https://pub.dev/api/archives/dartssh2-4.1.0.tar.gz>。
- 归档 SHA-256：`39359aceafcf5940b868249e3c9c6d86e4e0f989eec7417d033c943157c84c51`。
- 保留上游 MIT 许可证及版权署名，见 [LICENSE](LICENSE)。仅导入源码、测试与必要包配置；不保留演示媒体、示例及上游 Docker/基准脚本。测试目录中的固定私钥均为上游公开测试夹具，不是用户凭据。
- 本 Fork（`mjyoke1111/dsh-Go` / **DSH Feather v3**）在上游 `ccch1mneyyy/dsh-Go` 压缩/串行写入/OpenSSH GCM 补丁之上，进一步扩展了零依赖 C11/SIMD FFI 硬件加速密码桥与真实上行背压，不改全局 pub cache。

## 修改范围

### 1. DSH Feather v2.7–v3.1.0 硬件加速 C11/SIMD FFI 密码与背压扩展
- `lib/src/utils/native_crypto{,_ffi,_stub}.dart`：通过 `dart:ffi`（`isLeaf: true` + 单块复用水池 + `NativeFinalizer`）对接 [`feather/android/app/src/main/cpp/feather_crypto.{h,c}`](../../feather/android/app/src/main/cpp/feather_crypto.h) 导出的全部 **43 个 `FEATHER_CRYPTO_API` 符号**（兼容 320B v1 与 640B 8 路流水线 v2 AES-GCM、8 路 AVX2/SSSE3/SSE2 ChaCha20-Poly1305、SHA-NI SHA-256、64 位 SHA-512、预展开 AES-CTR、中间态缓存 HMAC-SHA256/512、单次调用融合 AES-CTR+HMAC-ETM、恒定时间 RFC 7748 X25519 含低阶全零拒绝，以及 16B 头可擦除分配器 `feather_buf_wipe_free_auto`）。支持通过 `FEATHER_CRYPTO_LIB` 指定动态库路径，并在不支持或缺失原生库时透明回退。
- `lib/src/utils/fast_aes_gcm.dart` 与 `lib/src/utils/openssh_chacha20_poly1305.dart`：纯 Dart 高速 AES-GCM（约 `41×` vs PointyCastle）与复用实例/就地加密优化，作为无原生 FFI 时的自动回退路径。
- `lib/src/kex/kex_x25519.dart`：优先调用原生恒定时间 X25519，并在低阶点返回错误时抛出 `NativeX25519LowOrderError`。
- `lib/src/ssh_transport.dart` 与 `lib/src/utils/chunk_buffer.dart`：接入全部 v2/v3.1 原生加密/MAC/融合 ETM 路径，修复 rekey MAC 状态，限制 `_rekeyPendingPackets` 上限 16 MiB，消除 `ChunkBuffer` 在长流上的单调内存增长。
- `lib/src/ssh_channel.dart` 与 `lib/src/ssh_forward.dart`：新增 `SSHForwardChannel.waitForWritable({int maxBufferedBytes = 256 * 1024})` 提供真实队列字节级上行背压。
- 新增 `test/src/fast_aead_and_buffer_test.dart` 与 `test/src/v31_native_crypto_expanded_test.dart`。

### 2. 继承自上游 `ccch1mneyyy/dsh-Go` 的基础补丁

- `lib/src/ssh_client.dart`：新增 `SSHClient(..., compression: false)` 命名参数并传给 transport。
- `lib/src/key_pair/openssh_key_pair.dart`：导入 OpenSSH 的 AES-128/256-GCM 私钥时，保留密文长度字段以外的认证标签，使用 PointyCastle 验签解密；解码后的容器写回 PEM 时一并写回标签。`test/src/ssh_key_pair_encrypt_test.dart` 使用 ssh-keygen 重加密已有 Ed25519 测试夹具，覆盖正确及错误口令、篡改、标签截断和 PEM 往返。
- `lib/src/ssh_transport.dart`：独立协商两个方向的 `zlib@openssh.com` / `none`；`USERAUTH_SUCCESS` 本身不压缩，之后在应用回调前启用；发送/收到各方向的 `NEWKEYS` 后分别重置该方向的流，含认证后的 rekey。压缩发生在封包加密前，解压发生在完整验签解密后。
- 同一 transport 的已编码 socket 写入与 `flush()` 按调用顺序串行，避免 native `IOSink.flush()` 尚未完成时内部异步写入触发 bound-sink 异常；通常写入仍同步。`test/src/ssh_transport_flush_order_test.dart` 覆盖顺序与错误关闭，OpenSSH 互通回归包含数据写入期间的 flush。此补丁不修 channel/session/forward 异步输入管线尚未排空就调用 transport flush 的既有问题。
- `lib/src/compression/ssh_zlib*.dart`：条件导出 dart:io 的持续 `RawZLibFilter` 流，逐包 `Z_SYNC_FLUSH` 并保留字典，不按包 finish；解压累计上限 35000 字节（兼容 32768 字节 channel data 加消息头），超限或畸形数据以 `SSHPacketError` 终止连接。RawZLibFilter 没有 abort/dispose，关闭或 rekey 时丢弃引用交原生 finalizer；不继续 drain 不可信输入。
- `lib/src/{hostkey/hostkey_ed25519.dart,http/http_client.dart,message/msg_request.dart,sftp/sftp_file.dart,ssh_client.dart,ssh_kex_utils.dart,ssh_message.dart,utils/bcrypt.dart}`：清理上游遗留的注释掉的实现与调试输出；仅移除注释，不改变执行代码、协议或密码学实现。
- `pubspec.yaml`：禁止发布本地补丁包。
- 新增 `test/src/ssh_compression_test.dart`、`test/src/ssh_compression_web_test.dart` 和 `test/src/integration/openssh_compression_test.dart`。

## 使用契约

库默认关闭压缩，保持上游默认行为。App 可显式传 `compression: true`。dart:io 开启后优先广告延迟压缩，再回退 `none`；关闭时或 Web 平台只广告 `none`。不支持立即启用的 `zlib`。不提供自动重试。

## 验证入口

推荐同时编译独立版 `libfeather_crypto.so` 以验证实时原生 FFI 硬件密码与全套 780 项测试：

```sh
gcc -std=c11 -O3 -shared -fPIC -DFEATHER_CRYPTO_STANDALONE=1 \
  -Wall -Wextra -Werror -fvisibility=hidden \
  ../../feather/android/app/src/main/cpp/feather_crypto.c -o /tmp/libfeather_crypto.so
dart pub get
dart analyze
FEATHER_CRYPTO_LIB=/tmp/libfeather_crypto.so dart test --exclude-tags integration
```

浏览器回归单独运行（需要 Chrome）：

```sh
dart test --platform chrome test/src/ssh_compression_web_test.dart
```

OpenSSH 互通测试显式 opt-in（Linux，需安装 openssh-server / ssh-keygen，并预先创建 `/run/sshd`）：

```sh
SSH_COMPRESSION_TEST=1 dart test test/src/integration/openssh_compression_test.dart
```

该测试只创建临时 host/client 密钥及配置，使用运行测试的本机账号和随机 loopback 端口；分别启动 `Compression yes/no` 的一次性 sshd。覆盖启用、关闭、none 回退、GCM/ChaCha/CTR 与 EtM/普通 MAC、双向多包、服务端小 `RekeyLimit` 与客户端主动 rekey，最后关闭 sshd 并清理临时目录。不连接既有服务或使用个人认证资料。
