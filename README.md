# ESP32 Docker 开发模板

使用 Docker Compose 运行 ESP-IDF。Windows 下通过 `idf.ps1` 直接执行命令，无需在宿主机安装 ESP-IDF 或 Python。

## 快速开始

安装并启动 Docker Desktop，使用 Linux 容器。在模板根目录打开 PowerShell，确认 `docker compose version` 可用。首次构建需要联网拉取镜像。

```powershell
.\idf.ps1 create-project my_app
.\idf.ps1 set-target esp32c3
.\idf.ps1 build
```

`create-project` 会把新工程的文件放在模板根目录，无需进入子目录。已有工程请跳过初始化。按实际芯片设置目标，日常编译只需执行 `.\idf.ps1 build`，产物位于 `build/`。

## 烧录和查看日志

将 `COM3` 换成设备的实际串口。在同一个 PowerShell 窗口执行以下命令即可完成编译、烧录和日志监视。

```powershell
.\idf.ps1 -p COM3 build flash monitor
```

也可以分别执行。用 `-b` 指定烧录波特率，按 Ctrl+] 退出监视器。

```powershell
.\idf.ps1 -p COM3 -b 460800 flash
.\idf.ps1 -p COM3 monitor
```

首次使用串口时，脚本会下载并校验 Windows x64 版 esptool v4.8.1，缓存在 `scripts/esptool-win64/`。脚本在后台启动 RFC2217 服务，最多等待 10 秒就绪。命令结束或按 Ctrl+C 中断时，脚本会清理本次启动的服务。服务监听宿主机的 TCP 端口，请限制非可信网络访问。

组合命令只启动一个容器，编译期间也会占用串口。如需缩短占用时间，可先单独执行 `.\idf.ps1 build`，再执行 `.\idf.ps1 -p COM3 flash monitor`。

每次调用只能指定一个串口。如果服务启动失败，请检查串口和 TCP 端口是否空闲。已有 RFC2217 服务时，可用 `-p 'rfc2217://host.docker.internal:4000?ign_set_control'` 直接连接，脚本不会启动或关闭该服务。

如果清理串口服务失败，脚本会显示警告和进程 PID，并保留 Docker 命令的退出码。再次烧录前，请检查该进程是否仍占用串口。

## 本地配置

无需配置文件即可使用。要保存常用设置，可在仓库根目录新建 `.env`（Git 已忽略），按需填写以下内容。命令行参数优先，其次是宿主机环境变量、`.env` 和默认值。

```dotenv
ESPPORT=COM3
ESPBAUD=460800
RFC2217_PORT=4000
```

| 配置 | 用途 | 未设置时 |
| --- | --- | --- |
| `ESPPORT` | Windows 串口，如 `COM3` | 串口命令需要 `-p` 或 `--port` |
| `ESPBAUD` | 烧录波特率，可用 `-b` 或 `--baud` 覆盖 | 由 ESP-IDF 决定 |
| `RFC2217_PORT` | 宿主机 TCP 端口 | `4000` |
| `IDF_VERSION` | Compose 使用的镜像标签 | `docker-compose.yml` 中的 `v5.4.1` |

设置 `ESPPORT` 后可直接执行 `.\idf.ps1 build flash monitor`。在命令前或 `flash` 后指定 `-b`、`--baud` 时，脚本会忽略本次调用的 `ESPBAUD`。放在 `monitor` 后的 `-b` 或 `--monitor-baud` 只设置监视波特率。

```powershell
.\idf.ps1 -b 921600 flash monitor -b 115200
.\idf.ps1 flash monitor --monitor-baud 115200
```

第一条命令使用 921600 烧录，第二条使用配置的 `ESPBAUD` 烧录。两条命令的监视波特率均为 115200。

## 命令参考

`.\idf.ps1` 或 `.\idf.ps1 help` 显示脚本用法。`create-project <项目名>` 用于初始化模板，`bash` 进入容器。其他命令和参数传给 `idf.py`，例如：

```powershell
.\idf.ps1 --help
.\idf.ps1 --version
.\idf.ps1 create-component flash
.\idf.ps1 menuconfig
.\idf.ps1 -B build-debug build
.\idf.ps1 size-components
.\idf.ps1 fullclean
```

`flash`、`app-flash`、`erase-flash`、`monitor` 等串口操作会自动使用 RFC2217。普通构建和帮助命令无需配置串口。脚本返回 Docker 命令的退出码，脚本自身的配置或启动错误返回 1。

## Linux 和 macOS

在已有 ESP-IDF 工程的根目录执行以下命令。也可以在容器终端执行其他 `idf.py` 命令。

```bash
docker compose run --rm esp-idf idf.py set-target esp32c3
docker compose run --rm esp-idf idf.py build
docker compose run --rm esp-idf bash
```

## GitHub Actions

[构建与发布工作流](.github/workflows/esp32.yml) 需要仓库中已有完整的 ESP-IDF 工程。默认目标为 `esp32c3`，更换芯片时请同步修改工作流中的目标和产物文件名。

推送到 `release` 分支、推送匹配 `v*` 的标签或手动触发都会启动工作流。当前工作流在构建成功后都会尝试创建 GitHub Release，使用当前分支名或标签名作为发布标签。
