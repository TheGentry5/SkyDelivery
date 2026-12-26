#requires -Version 5.1
<#
.SYNOPSIS
    苍穹外卖 SkyDelivery 一键启动脚本（MySQL/Redis -> 后端 -> nginx）
.DESCRIPTION
    1. 检查并尝试启动本机 MySQL、Redis 服务
    2. 必要时用 Maven 打包后端（jar 缺失或源码有改动时自动重新打包）
    3. 启动 Spring Boot 后端（端口 8080），日志输出到 logs\backend.log
    4. 启动 nginx（端口 80），托管管理端并代理后端接口
.PARAMETER Rebuild
    强制重新打包后端
#>
param(
    [switch]$Rebuild
)

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $OutputEncoding = [Console]::OutputEncoding
}
catch { }

$Root       = $PSScriptRoot
$BackendDir = Join-Path $Root 'Backend\sky-take-out'
$ServerDir  = Join-Path $BackendDir 'sky-server'
$JarPath    = Join-Path $ServerDir 'target\sky-server-1.0-SNAPSHOT.jar'
$DevConfig  = Join-Path $ServerDir 'src\main\resources\application-dev.yml'
$NginxDir   = Join-Path $Root 'Frontend\web\nginx-1.20.2'
$NginxExe   = Join-Path $NginxDir 'nginx.exe'
$LogDir     = Join-Path $Root 'logs'
$PidFile    = Join-Path $LogDir 'backend.pid'

$BackendPort = 8080
$NginxPort   = 80

function Write-Step([string]$Message) {
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Test-TcpPort {
    param(
        [string]$TargetHost = '127.0.0.1',
        [int]$Port,
        [int]$TimeoutMs = 800
    )
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $client.BeginConnect($TargetHost, $Port, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
            $client.EndConnect($ar)
            return $true
        }
        return $false
    }
    catch {
        return $false
    }
    finally {
        $client.Close()
    }
}

function Wait-TcpPort {
    param(
        [int]$Port,
        [int]$TimeoutSeconds
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-TcpPort -Port $Port) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return $false
}

function Get-ListeningProcessIds {
    param([int]$Port)
    $conns = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
    if (-not $conns) { return @() }
    return @($conns | Select-Object -ExpandProperty OwningProcess -Unique)
}

function Ensure-Middleware {
    $targets = @(
        @{ Name = 'MySQL'; Pattern = 'mysql*'; Port = 3306 },
        @{ Name = 'Redis'; Pattern = 'redis*'; Port = 6379 }
    )

    foreach ($t in $targets) {
        if (Test-TcpPort -Port $t.Port) {
            Write-Host "[OK]   $($t.Name) 已在运行 (端口 $($t.Port))" -ForegroundColor Green
            continue
        }

        $svc = Get-Service -Name $t.Pattern -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($svc) {
            if ($svc.Status -ne 'Running') {
                Write-Host "       正在启动服务 $($svc.Name) ..."
                try {
                    Start-Service -Name $svc.Name -ErrorAction Stop
                }
                catch {
                    Write-Warning "无法启动服务 $($svc.Name)：$($_.Exception.Message)（可能需要管理员权限）"
                }
            }
            if (Wait-TcpPort -Port $t.Port -TimeoutSeconds 20) {
                Write-Host "[OK]   $($t.Name) 已启动 (端口 $($t.Port))" -ForegroundColor Green
                continue
            }
        }

        throw "$($t.Name) 未运行，且端口 $($t.Port) 无法连接。请先启动本机 $($t.Name) 服务后重试。"
    }
}

function Test-NeedsBuild {
    if (-not (Test-Path $JarPath)) { return $true }

    $jarTime = (Get-Item $JarPath).LastWriteTimeUtc
    $files = @()
    foreach ($module in @('sky-common', 'sky-pojo', 'sky-server')) {
        $srcDir = Join-Path $BackendDir "$module\src\main"
        if (Test-Path $srcDir) {
            $files += Get-ChildItem -Path $srcDir -Recurse -File -ErrorAction SilentlyContinue
        }
        $pom = Join-Path $BackendDir "$module\pom.xml"
        if (Test-Path $pom) { $files += Get-Item $pom }
    }
    $rootPom = Join-Path $BackendDir 'pom.xml'
    if (Test-Path $rootPom) { $files += Get-Item $rootPom }

    foreach ($f in $files) {
        if ($f.LastWriteTimeUtc -gt $jarTime) { return $true }
    }
    return $false
}

function Build-Backend {
    $mvnCmd = Get-Command mvn.cmd -ErrorAction SilentlyContinue
    if (-not $mvnCmd) { $mvnCmd = Get-Command mvn -ErrorAction SilentlyContinue }
    if (-not $mvnCmd) { throw "未找到 Maven (mvn)，请确认已安装并加入 PATH。" }

    Write-Host "       正在打包后端（mvn -B -DskipTests package）..." -ForegroundColor Yellow
    $pom = Join-Path $BackendDir 'pom.xml'
    & $mvnCmd.Source -B -f $pom -DskipTests package
    if ($LASTEXITCODE -ne 0) {
        throw "后端打包失败（Maven 退出码 $LASTEXITCODE）。"
    }
    if (-not (Test-Path $JarPath)) {
        throw "打包完成但未找到 $JarPath。"
    }
    Write-Host "[OK]   后端打包完成" -ForegroundColor Green
}

function Start-Backend {
    $backendProcesses = @(
        Get-CimInstance Win32_Process -Filter "Name = 'java.exe' OR Name = 'javaw.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -and $_.CommandLine -match 'sky-server|SkyApplication' }
    )
    if ($backendProcesses.Count -gt 0) {
        Write-Host "[跳过] 后端已在运行 (PID $($backendProcesses.ProcessId -join ', '))" -ForegroundColor Yellow
        return
    }

    $occupied = Get-ListeningProcessIds -Port $BackendPort
    if ($occupied.Count -gt 0) {
        Write-Host "[跳过] 端口 $BackendPort 已被占用 (PID $($occupied -join ', '))，视为后端已启动。" -ForegroundColor Yellow
        return
    }

    if ($Rebuild -or (Test-NeedsBuild)) {
        Build-Backend
    }
    else {
        Write-Host "[OK]   后端 jar 已是最新，跳过打包" -ForegroundColor Green
    }

    $javaCmd = Get-Command java -ErrorAction SilentlyContinue
    if (-not $javaCmd) { throw "未找到 java，请确认已安装 JDK/JRE 并加入 PATH。" }

    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    $outLog = Join-Path $LogDir 'backend.log'
    $errLog = Join-Path $LogDir 'backend-error.log'

    Write-Host "       正在启动后端 Spring Boot (端口 $BackendPort) ..."
    $proc = Start-Process -FilePath $javaCmd.Source `
        -ArgumentList @('-jar', "`"$JarPath`"", '--spring.profiles.active=dev') `
        -WorkingDirectory $ServerDir `
        -RedirectStandardOutput $outLog `
        -RedirectStandardError $errLog `
        -WindowStyle Hidden `
        -PassThru

    Set-Content -Path $PidFile -Value $proc.Id -Encoding ASCII

    $deadline = (Get-Date).AddSeconds(120)
    $ready = $false
    while ((Get-Date) -lt $deadline) {
        if ($proc.HasExited) { break }
        if (Test-TcpPort -Port $BackendPort) {
            $ready = $true
            break
        }
        Start-Sleep -Milliseconds 500
    }

    if (-not $ready) {
        Write-Host "后端启动失败，输出日志末尾：" -ForegroundColor Red
        if (Test-Path $outLog) { Get-Content $outLog -Tail 30 -ErrorAction SilentlyContinue | Write-Host }
        if (Test-Path $errLog) { Get-Content $errLog -Tail 30 -ErrorAction SilentlyContinue | Write-Host }
        if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
        Remove-Item $PidFile -ErrorAction SilentlyContinue
        throw "后端在 120 秒内未监听端口 $BackendPort。"
    }

    Write-Host "[OK]   后端已启动 (PID $($proc.Id)，端口 $BackendPort)" -ForegroundColor Green
}

function Start-Nginx {
    if (-not (Test-Path $NginxExe)) {
        throw "未找到 nginx：$NginxExe"
    }

    $occupied = Get-ListeningProcessIds -Port $NginxPort
    if ($occupied.Count -gt 0) {
        Write-Host "[跳过] 端口 $NginxPort 已被占用 (PID $($occupied -join ', '))，视为 nginx 已启动。" -ForegroundColor Yellow
        return
    }

    # nginx 在 Windows 下要求 temp / logs 目录已存在，否则启动时报 CreateDirectory 失败
    foreach ($subDir in @('temp', 'logs')) {
        $dir = Join-Path $NginxDir $subDir
        if (-not (Test-Path $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }

    Write-Host "       正在启动 nginx (端口 $NginxPort) ..."
    Start-Process -FilePath $NginxExe -WorkingDirectory $NginxDir -WindowStyle Hidden

    if (-not (Wait-TcpPort -Port $NginxPort -TimeoutSeconds 10)) {
        Write-Host "nginx 启动失败，错误日志末尾：" -ForegroundColor Red
        $nginxErr = Join-Path $NginxDir 'logs\error.log'
        if (Test-Path $nginxErr) { Get-Content $nginxErr -Tail 20 -ErrorAction SilentlyContinue | Write-Host }
        throw "nginx 未监听端口 $NginxPort。"
    }

    Write-Host "[OK]   nginx 已启动 (端口 $NginxPort)" -ForegroundColor Green
}

try {
    Write-Host "========== SkyDelivery 一键启动 ==========" -ForegroundColor Cyan

    Write-Step '检查运行环境'
    if (-not (Test-Path $DevConfig)) {
        $template = Join-Path $ServerDir 'src\main\resources\application-dev-template.yml'
        throw "缺少配置文件 $DevConfig。`n请先复制 $template 为 application-dev.yml 并填写数据库/Redis 等配置。"
    }
    if (-not (Test-Path (Join-Path $BackendDir 'pom.xml'))) {
        throw "未找到后端目录：$BackendDir"
    }
    if (-not (Test-Path $NginxExe)) {
        throw "未找到 nginx：$NginxExe"
    }
    Write-Host "[OK]   项目目录与配置文件检查通过" -ForegroundColor Green

    Write-Step '检查 MySQL / Redis'
    Ensure-Middleware

    Write-Step '启动后端'
    Start-Backend

    Write-Step '启动 nginx'
    Start-Nginx

    Write-Host ""
    Write-Host "========== 启动完成 ==========" -ForegroundColor Green
    Write-Host "管理端地址：  http://localhost/"
    Write-Host "接口文档：    http://localhost:$BackendPort/doc.html"
    Write-Host "后端日志：    $LogDir\backend.log"
    Write-Host "关闭服务：    运行 stop.bat（或 .\stop.ps1）"
}
catch {
    Write-Host ""
    Write-Host "[错误] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
