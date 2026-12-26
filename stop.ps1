#requires -Version 5.1
<#
.SYNOPSIS
    苍穹外卖 SkyDelivery 一键关闭脚本（nginx -> 后端）
.DESCRIPTION
    默认只关闭本项目启动的 nginx 与 Spring Boot 后端，不会操作 MySQL/Redis 服务。
.PARAMETER IncludeServices
    同时停止本机 MySQL、Redis 服务（需要管理员权限，且可能影响其他程序）
#>
param(
    [switch]$IncludeServices
)

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $OutputEncoding = [Console]::OutputEncoding
}
catch { }

$Root     = $PSScriptRoot
$NginxDir = Join-Path $Root 'Frontend\web\nginx-1.20.2'
$NginxExe = Join-Path $NginxDir 'nginx.exe'
$LogDir   = Join-Path $Root 'logs'
$PidFile  = Join-Path $LogDir 'backend.pid'

$BackendPort = 8080
$NginxPort   = 80

function Write-Step([string]$Message) {
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Get-ListeningProcessIds {
    param([int]$Port)
    $conns = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
    if (-not $conns) { return @() }
    return @($conns | Select-Object -ExpandProperty OwningProcess -Unique)
}

function Get-NginxProcessIds {
    $result = @()
    foreach ($p in @(Get-Process -Name 'nginx' -ErrorAction SilentlyContinue)) {
        try {
            $path = $p.Path
            if ($path -and ([System.IO.Path]::GetFullPath($path) -ieq [System.IO.Path]::GetFullPath($NginxExe))) {
                $result += $p.Id
            }
        }
        catch {
            # 无法读取路径（权限不足）时忽略，避免误杀其他 nginx
        }
    }
    return $result
}

function Stop-Nginx {
    $nginxPids = @(Get-NginxProcessIds)
    if ($nginxPids.Count -eq 0) {
        $occupied = Get-ListeningProcessIds -Port $NginxPort
        if ($occupied.Count -gt 0) {
            Write-Host "[跳过] 端口 $NginxPort 被其他程序占用 (PID $($occupied -join ', '))，不属于本项目 nginx，未处理。" -ForegroundColor Yellow
        }
        else {
            Write-Host "[跳过] nginx 未运行" -ForegroundColor Yellow
        }
        return
    }

    Write-Host "       正在关闭 nginx (PID $($nginxPids -join ', ')) ..."
    if (Test-Path $NginxExe) {
        Push-Location $NginxDir
        try {
            & $NginxExe -s quit 2>$null | Out-Null
        }
        catch { }
        finally {
            Pop-Location
        }
    }

    $deadline = (Get-Date).AddSeconds(5)
    while ((Get-Date) -lt $deadline) {
        if (@(Get-NginxProcessIds).Count -eq 0) { break }
        Start-Sleep -Milliseconds 300
    }

    $remaining = @(Get-NginxProcessIds)
    if ($remaining.Count -gt 0) {
        Write-Host "       优雅退出超时，强制结束剩余 nginx 进程..."
        Stop-Process -Id $remaining -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500
    }

    $stillListening = @(Get-ListeningProcessIds -Port $NginxPort)
    if ($stillListening.Count -gt 0) {
        Write-Host "[警告] 端口 $NginxPort 仍被占用 (PID $($stillListening -join ', '))" -ForegroundColor Yellow
    }
    else {
        Write-Host "[OK]   nginx 已关闭" -ForegroundColor Green
    }
}

function Get-SkyBackendProcessIds {
    $ids = @()

    # 1. 脚本启动时记录的 PID
    if (Test-Path $PidFile) {
        $pidText = (Get-Content $PidFile -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($pidText -match '^\d+$') {
            $fromFile = [int]$pidText
            $proc = Get-Process -Id $fromFile -ErrorAction SilentlyContinue
            if ($proc -and $proc.ProcessName -match '^javaw?$') {
                $trust = $true
                try {
                    $ci = Get-CimInstance Win32_Process -Filter "ProcessId = $fromFile" -ErrorAction SilentlyContinue
                    if ($ci -and $ci.CommandLine -and ($ci.CommandLine -notmatch 'sky-server|SkyApplication')) {
                        # PID 已被其他 Java 进程复用
                        $trust = $false
                    }
                }
                catch { }
                if ($trust) { $ids += $fromFile }
            }
        }
    }

    # 2. 通过命令行识别本项目后端（兼容 IDE / Maven 启动的情况）
    $candidates = Get-CimInstance Win32_Process -Filter "Name = 'java.exe' OR Name = 'javaw.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -match 'sky-server|SkyApplication' }
    foreach ($c in $candidates) {
        $ids += [int]$c.ProcessId
    }

    # 3. 占用 8080 且确认为 java 的进程兜底
    foreach ($ownerPid in @(Get-ListeningProcessIds -Port $BackendPort)) {
        $proc = Get-Process -Id $ownerPid -ErrorAction SilentlyContinue
        if ($proc -and $proc.ProcessName -match '^javaw?$') {
            try {
                $ci = Get-CimInstance Win32_Process -Filter "ProcessId = $ownerPid" -ErrorAction SilentlyContinue
                if (-not $ci -or -not $ci.CommandLine -or $ci.CommandLine -match 'sky-server|SkyApplication') {
                    $ids += [int]$ownerPid
                }
            }
            catch {
                $ids += [int]$ownerPid
            }
        }
    }

    return @($ids | Select-Object -Unique)
}

function Stop-Backend {
    $ids = @(Get-SkyBackendProcessIds)
    if ($ids.Count -eq 0) {
        $occupied = Get-ListeningProcessIds -Port $BackendPort
        if ($occupied.Count -gt 0) {
            Write-Host "[跳过] 端口 $BackendPort 被非本项目进程占用 (PID $($occupied -join ', '))，未处理。" -ForegroundColor Yellow
        }
        else {
            Write-Host "[跳过] 后端未运行" -ForegroundColor Yellow
        }
        Remove-Item $PidFile -ErrorAction SilentlyContinue
        return
    }

    Write-Host "       正在关闭后端 (PID $($ids -join ', ')) ..."
    foreach ($procId in $ids) {
        Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
    }

    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline) {
        if (@(Get-ListeningProcessIds -Port $BackendPort).Count -eq 0) { break }
        Start-Sleep -Milliseconds 300
    }

    Remove-Item $PidFile -ErrorAction SilentlyContinue

    $stillListening = @(Get-ListeningProcessIds -Port $BackendPort)
    if ($stillListening.Count -gt 0) {
        Write-Host "[警告] 端口 $BackendPort 仍被占用 (PID $($stillListening -join ', '))" -ForegroundColor Yellow
    }
    else {
        Write-Host "[OK]   后端已关闭" -ForegroundColor Green
    }
}

function Stop-MiddlewareServices {
    $services = @()
    foreach ($pattern in @('mysql*', 'redis*')) {
        $services += Get-Service -Name $pattern -ErrorAction SilentlyContinue
    }
    $services = @($services | Sort-Object Name -Unique)

    if ($services.Count -eq 0) {
        Write-Host "[跳过] 未找到 MySQL / Redis 服务" -ForegroundColor Yellow
        return
    }

    foreach ($svc in $services) {
        if ($svc.Status -eq 'Stopped') {
            Write-Host "[跳过] 服务 $($svc.Name) 已停止" -ForegroundColor Yellow
            continue
        }
        Write-Host "       正在停止服务 $($svc.Name) ..."
        try {
            Stop-Service -Name $svc.Name -Force -ErrorAction Stop
            Write-Host "[OK]   服务 $($svc.Name) 已停止" -ForegroundColor Green
        }
        catch {
            Write-Host "[警告] 无法停止服务 $($svc.Name)：$($_.Exception.Message)（可能需要管理员权限）" -ForegroundColor Yellow
        }
    }
}

try {
    Write-Host "========== SkyDelivery 一键关闭 ==========" -ForegroundColor Cyan

    Write-Step '关闭 nginx'
    Stop-Nginx

    Write-Step '关闭后端'
    Stop-Backend

    if ($IncludeServices) {
        Write-Step '关闭 MySQL / Redis 服务'
        Stop-MiddlewareServices
    }

    Write-Host ""
    Write-Host "========== 关闭完成 ==========" -ForegroundColor Green
    if (-not $IncludeServices) {
        Write-Host "提示：MySQL / Redis 服务默认保持运行；如需一并停止，请运行 stop.bat -IncludeServices"
    }
}
catch {
    Write-Host ""
    Write-Host "[错误] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
