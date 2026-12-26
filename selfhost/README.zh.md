# 小米平板 6S Pro（sheng）macOS 内核：自带 Mac 服务器构建包

本目录用于**绕开 GitHub Actions / Codemagic 排队**：在一台自己的 Apple Silicon Mac（macOS 26 + Xcode 26.6）上，从已固定的 GitHub 提交重新编译适用于本机双系统（A 槽 HyperOS + B 槽 macOS 27.3）的内核，产出可交给 Windows 端合成 `boot-12gb-*.img` 的 `kernel.macho`。

脚本只用来构建，**不接触平板、不写任何分区**。

## 两个变体

| 变体 | 组成 | 解决的问题 |
|---|---|---|
| `login` | 与之前 Codemagic #3 / `boot-12gb-login-r2.img` 相同的源码（AppleKeyStoreState PR #10，`92c55809`） | 复现登录修复内核；用来验证这台构建机流程是否跑通 |
| `full` | 在 `lab/sheng-64g-login-92c5580` 基础上：AppleKeyStoreState PR #11 头 `c2b320ff`（含 PR #10）+ 手工移植 UniXNU-sheng PR #295 的 `package/` 改动（`kern.unixnu_aks_users`） | 在登录修复之外，让「改开机密码 / 每用户 keybag」具备内核接口（配合 PR #429 的 `macos-local-user.sh`） |

> 固定依赖：UniXNU core `6a8a3639`、uefi-sheng `f8cd5789`、设备分支 `lab/sheng-64g-login-92c5580`（或 `selfhost/full`）、AKS 见上表。
> 构建完脚本会自动做 **VROOTKEY 锚点替换**：把 CI 默认的仓库夹具公钥（`896b3246…`）换成这台平板安装时生成的 owner key（`555a955a…`），并按 `crypto-hmac.json` 更新 `kernel_sha256`。不做这一步，内核会像 Codemagic #3 首次尝试那样报 `root policy handoff or authentication failed`。

## 环境要求

- Apple Silicon Mac（arm64），macOS 26
- **Xcode 26.6**（App Store 版，`/Applications/Xcode_26.6.app`；脚本会自动设 `DEVELOPER_DIR`）
- Homebrew（脚本自动 `brew install dtc llvm lld cmake ninja bison pkgconf unifdef openssl@3 zstd`，缺 `python@3.14` 也会装）
- 能访问 `github.com`，磁盘预留 ≥ 40 GB
- 全程约 1–2 小时（大头是 XNU 源码拉取和内核编译，与 Codemagic #3 的 120 分钟免费额度相当）

## 用法

```sh
git clone -b selfhost/build-kit https://github.com/Liuy2000/UniXNU-sheng.git sheng-build-kit
cd sheng-build-kit
chmod +x selfhost/build-kernel.sh

# 先跑 login 验证构建机（约 1 小时；与 r2 同源，不保证字节级相同）
./selfhost/build-kernel.sh login

# 登录验证通过后再跑 full（改密码需要的每用户 keybag 内核）
./selfhost/build-kernel.sh full
```

可选环境变量：`SHENG_BUILD_DIR=/path/to/work`（默认 `~/sheng-kernel-build`，源码在 `src/`，产物在 `dist/`）。

## 产物与回传

```
$SHENG_BUILD_DIR/dist/<variant>-<kernel sha256 前 12 位>/
    kernel.macho                     ~149 MB
    kernel.macho.crypto-hmac.json
    build.json                       (kernel / prelink / aks / core / uefi / anchor / boot_tested=false)
    sha256.txt
    macos-local-user.sh              (仅 full；来自 thirjp/UniXNU PR #429)
```

把整个文件夹打包（`zip -r` 或 `scp`）发回即可；后续 boot 镜像合成、刷机与验证在 Windows 侧完成。

## 说明与风险

- 产物是**未实机验证**的候选内核：合成 `boot-12gb-*.img` 后先刷 `boot_b` 测试；失败可随时刷回 `F:/boot-12gb-v3.img`（A 槽 HyperOS 不受影响）。
- `full` 变体首次解锁会把钥匙串 keybag 从 v1 槽原地迁移到每用户 v2 槽（AppleKeyStoreState #11 的设计）；测试前建议先在 macOS 里备份 `/private/var/.unixnu-aks-keybag-v1`。降级回旧内核后旧驱动将无法读取已迁移的 keybag。
- `full` 里 `selfhost/full` 分支只改了 `package/AksUsersExport.h`（新增）、`package/BootDiagExport.c`（+5 行 sysctl）、`package/KeyStoreProbe.cpp`（+2 行 `native_aks_caller_uid`）；`porting.toml` 与宿主测试脚本未移植（不影响内核构建）。
- 若 `./unixnu` 某一步报错，把整段终端输出（含 `===` 分段标题）发回，按报错调整。
- 参考上游：`UniXNU/AppleKeyStoreState` PR #10 / #11、`UniXNU/UniXNU-sheng` PR #295、`UniXNU/UniXNU` PR #429（作者 thirjp，均在 8 GB sheng 实机验证过）。
