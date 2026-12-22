$ErrorActionPreference = "Stop"

# 在仓库根目录展开新工程，保留已有文件。
function Invoke-CreateProject {
    param([string]$ProjectName)

    # 只允许创建当前目录下的新项目。
    if ($ProjectName -notmatch '^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$' -or
        (Test-Path -LiteralPath $ProjectName) -or (Test-Path -LiteralPath "CMakeLists.txt")) {
        throw "项目名无效、同名路径已存在或当前目录已初始化。"
    }

    docker compose run --rm esp-idf idf.py create-project $ProjectName
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    # 先检查所有目标路径，冲突时保留生成的工程。
    $items = Get-ChildItem -LiteralPath $ProjectName -Force
    foreach ($item in $items) {
        if (Test-Path -LiteralPath $item.Name) { throw "目标已存在，停止移动：$($item.Name)" }
    }
    foreach ($item in $items) {
        Move-Item -LiteralPath $item.FullName -Destination $PSScriptRoot
    }
    [IO.Directory]::Delete((Join-Path $PSScriptRoot $ProjectName))
}

# 首次使用时安装 Windows 串口服务工具。
function Initialize-Esptool {
    $server = Join-Path $PSScriptRoot "scripts\esptool-win64\esp_rfc2217_server.exe"
    if (Test-Path -LiteralPath $server -PathType Leaf) { return $server }

    # 校验固定版本的安装包后再解压。
    $url = "https://github.com/espressif/esptool/releases/download/v4.8.1/esptool-v4.8.1-win64.zip"
    $zip = Join-Path $env:TEMP "esptool-$([guid]::NewGuid()).zip"
    try {
        Write-Host "正在下载 esptool v4.8.1 ..."
        Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing -TimeoutSec 120
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne
            "2483D409E241D8826AE0FF023EECF31A7D4DE6C10CA5EE855B1420CDFD53AAF6") {
            throw "esptool 安装包 SHA256 校验失败。"
        }
        Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $PSScriptRoot "scripts") -Force
    } finally {
        if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip }
    }
    if (-not (Test-Path -LiteralPath $server -PathType Leaf)) { throw "未找到 $server" }
    return $server
}

if (!$args.Count -or $args[0] -eq 'help') {
    Write-Host @"
用法：.\idf.ps1 [idf.py 参数] <命令> [更多命令]

  .\idf.ps1 create-project my_app    在模板根目录初始化工程
  .\idf.ps1 set-target esp32c3       设置芯片
  .\idf.ps1 -p COM3 -b 460800 flash  自动启动并清理串口服务
  .\idf.ps1 build flash monitor      使用 ESPPORT 指定的串口
  .\idf.ps1 bash                     进入容器
  .\idf.ps1 --help                   查看 idf.py 帮助
"@
    exit 0
}

$bridge = $null
Push-Location -LiteralPath $PSScriptRoot
try {
    if ($args[0] -eq 'create-project' -and $args.Count -eq 2 -and $args[1] -notlike '-*') {
        Invoke-CreateProject $args[1]
        exit 0
    }
    if ($args[0] -eq 'bash') {
        docker compose run --rm esp-idf @args
        exit $LASTEXITCODE
    }

    # 跳过选项值和名称参数，跟踪当前串口命令。
    $serialCommand = $null
    $baudSpecified = $false
    $expectName = $false
    $ports = @()
    $idf = @(for ($i = 0; $i -lt $args.Count; $i++) {
        $arg = $args[$i]
        if ($arg -cin '-p', '--port') { $ports += [string]$args[++$i]; continue }
        if ($arg -cmatch '^(?:-p|--port=)(.*)$') { $ports += $Matches[1]; continue }
        $arg
        # -vb 等价于 -v -b，monitor 的 -b 只设置监视波特率。
        if ($serialCommand -ne 'monitor' -and $arg -cmatch '^(-v?b\d*|--baud(=.*)?)$') {
            $baudSpecified = $true
        }
        if ($arg -cin '-B','--build-dir','-C','--project-dir','-D','--define-cache-entry',
                       '-G','--generator','-b','-vb','--baud','--monitor-baud','--print-filter','-o','--output') {
            $i++
            if ($i -lt $args.Count) { $args[$i] }
        } elseif ($expectName -and $arg -notlike '-*') {
            $expectName = $false
        } elseif ($arg -cin 'create-component','create-project','set-target') {
            $expectName = $true
        } elseif ($arg -cmatch '^(monitor|flash|erase_flash|(app|bootloader|partition-table|encrypted|encrypted-app|erase)-flash|(read|erase)-otadata)$' -or
                  ($arg -clike 'efuse-*' -and $args -cnotcontains '--virt')) {
            $serialCommand = $arg
        }
    })
    if (!$serialCommand -or ($args -cmatch '^(-h|--help|--version)$')) {
        docker compose run --rm esp-idf idf.py @args
        exit $LASTEXITCODE
    }
    if ($ports.Count -gt 1) { throw '一次只能指定一个串口，请检查 -p 和 --port。' }

    # 只读取串口配置，不执行 .env 中的内容。
    $config = @{ ESPPORT = ''; ESPBAUD = ''; RFC2217_PORT = '4000' }
    if (Test-Path -LiteralPath .env) {
        foreach ($line in Get-Content -LiteralPath .env) {
            if ($line -match '^\s*(ESPPORT|ESPBAUD|RFC2217_PORT)\s*=\s*([^#]*)') {
                $config[$Matches[1]] = $Matches[2].Trim().Trim('"', "'")
            }
        }
    }
    foreach ($key in @($config.Keys)) {
        $value = [Environment]::GetEnvironmentVariable($key)
        if ($value) { $config[$key] = $value }
    }

    $port = if ($ports.Count) { $ports[0] } else { $config.ESPPORT }
    $options = @()
    if (!$baudSpecified -and $config.ESPBAUD) {
        if ($config.ESPBAUD -notmatch '^[1-9]\d*$') { throw 'ESPBAUD 必须为正整数。' }
        $options = @('-e', "ESPBAUD=$($config.ESPBAUD)")
    }
    if ($port -notmatch '^rfc2217://') {
        if ($port -notmatch '^COM[1-9]\d*$') { throw '请使用 -p COM3 或设置 ESPPORT 指定 Windows 串口。' }
        $tcp = $config.RFC2217_PORT
        if ($tcp -notmatch '^[1-9]\d{0,4}$' -or [int]$tcp -gt 65535) { throw 'RFC2217_PORT 应在 1 到 65535 之间。' }
        if ([int]$tcp -in (Get-NetTCPConnection -State Listen).LocalPort) { throw "TCP 端口 $tcp 已占用。" }
        $server = Initialize-Esptool

        # 只接受本次启动的进程或其解包子进程，避免探测连接触发串口复位。
        $bridge = Start-Process -FilePath $server -ArgumentList '-p', $tcp, $port -WindowStyle Hidden -PassThru
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while ($true) {
            if ($bridge.HasExited) { throw "串口服务启动失败，请检查 $port 是否存在或已被占用。" }
            $listener = Get-NetTCPConnection -State Listen -LocalPort $tcp -ErrorAction SilentlyContinue
            if ($listener) {
                $owner = $listener.OwningProcess
                if ($owner -eq $bridge.Id -or (Get-CimInstance Win32_Process -Filter "ProcessId=$owner").ParentProcessId -eq $bridge.Id) { break }
                throw "TCP 端口 $tcp 被其他进程占用。"
            }
            if ($timer.Elapsed.TotalSeconds -ge 10) { throw "等待 $port 串口服务启动超时。" }
            Start-Sleep -Milliseconds 150
        }
        $port = "rfc2217://host.docker.internal:${tcp}?ign_set_control"
    }
    docker compose run --rm @options esp-idf idf.py -p $port @idf
    exit $LASTEXITCODE
} catch {
    Write-Host $_ -ForegroundColor Red
    exit 1
} finally {
    try {
        if ($bridge -and !$bridge.HasExited) {
            taskkill.exe /PID $bridge.Id /T /F | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "taskkill 退出码 $LASTEXITCODE" }
        }
    } catch {
        Write-Warning "串口服务清理失败（PID $($bridge.Id)），请检查串口是否仍被占用。$_"
    } finally {
        Pop-Location
    }
}
