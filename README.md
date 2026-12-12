# Windows PowerShell Linux Command Translator

在 Windows PowerShell（同时兼容 **Windows PowerShell 5.1** 与 **PowerShell 7+**）中直接提供 **60 个常用 Linux 命令**，解决 Windows 原生不支持 `du` / `top` / `free` 以及 PowerShell 内置别名（如 `ls -la`、`cat`、`rm -rf`、`curl`）与 Linux 参数习惯冲突的问题。

## 实现方式

脚本采用**混合架构**，位于 [LinuxCmdTranslator.ps1](LinuxCmdTranslator.ps1)：

1. **移除冲突的 PowerShell 内置别名**：启动时安全移除 `ls`、`rm`、`cp`、`mv`、`cat`、`curl`、`wget`、`ps`、`kill`、`diff`、`sort`、`tee`、`man`、`pwd`、`clear`、`history` 这 16 个冲突别名，并配置 `C.UTF-8` 编码与 `LS_COLORS`。
2. **复用 Git for Windows 的 GNU 工具（19 个）**：对文本流与核心文件检索类命令，封装调用 `C:\Program Files\Git\usr\bin\*.exe`，保证原版 GNU 参数行为与 UTF-8 中文路径支持。
   - `ls`（自动补充 `--show-control-chars -N` 与彩色判断）、`du`、`cat`、`head`、`tail`、`wc`、`grep`、`find`、`sed`、`awk`、`cut`、`sort`、`uniq`、`tr`、`diff`、`stat`、`file`、`tar`、`date`
3. **纯 PowerShell + Windows CIM/WMI 手写实现（38 个）**：对强依赖 Windows 系统信息的监控/网络/压缩/环境变量与文件管理命令，用原生 PowerShell + `Get-CimInstance` / `Get-Process` / `Get-NetRoute` / `Get-FileHash` 等接口模拟 Linux 参数和输出格式。
   - **浏览与文件**：`ll`、`la`、`l`、`pwd`、`tree`、`realpath`、`touch`、`mkdir`（`-p`）、`rm`（`-r`/`-f`/`-rf`）、`cp`（`-r`）、`mv`、`ln`（`-s`）、`tee`、`which`
   - **磁盘与系统监控**：`df`（`-h`/`-T`）、`free`（`-h`/`-m`/`-g`）、`top`（支持 `-b`/`-n` 快照模式与 `q`/`c`/`m` 交互按键）、`ps`（`aux`/`-ef`）、`kill`（`-9`）、`pkill`、`uptime`、`uname`（`-a`）、`whoami`、`hostname`、`lscpu`、`env`、`export`、`unset`、`history`
   - **网络与工具**：`ifconfig`、`ip`（`a`/`addr`、`r`/`route`）、`zip`、`unzip`、`md5sum`、`sha256sum`、`base64`、`linux-help`、`man`
4. **封装 Windows 原生工具（3 个）**：`curl`、`wget`（基于系统自带 `curl.exe`）、`clear`。

## 前置条件

- **Windows 10 / 11**（PowerShell 5.1 或 PowerShell 7+）
- 推荐安装 **[Git for Windows](https://git-scm.com/download/win)**（默认路径 `C:\Program Files\Git\usr\bin`），供 `ls`、`du`、`grep`、`awk`、`sed`、`find` 等 19 个 GNU 包装命令使用。

## 快速安装

### 一行在线安装（推荐）

直接在新 Windows 机器的 PowerShell 中执行（自动下载到 `%USERPROFILE%\.config\win-linux-cmd-translator` 并写入 PowerShell 5.1 与 7+ 的 `$PROFILE`，保留你原有的其他配置）：

```powershell
irm https://raw.githubusercontent.com/OceanCT/win-linux-cmd-translator/main/install.ps1 | iex
```

> 如果遇到执行策略限制，可先运行一次 `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`；安装完成后重开终端，或立即生效：
> ```powershell
> . $PROFILE
> linux-help
> ```

### 本地克隆安装（方便开发与更新）

```powershell
git clone https://github.com/OceanCT/win-linux-cmd-translator.git
cd win-linux-cmd-translator
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

如果希望 `$PROFILE` 直接引用当前仓库目录（后续只需 `git pull` 更新），可以加 `-InPlace`：

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -InPlace
```

## 卸载

一行在线卸载：

```powershell
irm https://raw.githubusercontent.com/OceanCT/win-linux-cmd-translator/main/uninstall.ps1 | iex
```

或本地仓库执行：

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

## 运行自动化测试

仓库自带覆盖全部 60 个命令及 16 个别名冲突检查的端到端测试套件 [tests/test_linux_cmds.ps1](tests/test_linux_cmds.ps1)（支持 `-NoProfile` 独立运行，不修改用户现有文件）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\test_linux_cmds.ps1
```

测试完成后会在项目根目录生成 `test_report.txt`（已加入 `.gitignore`）。

## License

[MIT](LICENSE)
