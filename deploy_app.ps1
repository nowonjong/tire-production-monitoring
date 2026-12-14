$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Write-Step {
    param([string]$Message)
    Write-Host "`n== $Message ==" -ForegroundColor Cyan
}

function Assert-LastExitCode {
    param([string]$StepName)
    if ($LASTEXITCODE -ne 0) {
        throw "$StepName 실패 (종료 코드: $LASTEXITCODE)"
    }
}

function Backup-File {
    param([string]$Path, [string]$RelativePath, [string]$BackupRoot)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $backupPath = Join-Path $BackupRoot $RelativePath
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $backupPath) | Out-Null
    Copy-Item -LiteralPath $Path -Destination $backupPath -Force
}

function Copy-DeployFile {
    param(
        [string]$Source,
        [string]$Destination,
        [string]$RelativePath,
        [string]$BackupRoot
    )
    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) {
        throw "배포할 파일이 없습니다: $Source"
    }
    Backup-File -Path $Destination -RelativePath $RelativePath -BackupRoot $BackupRoot
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Destination) | Out-Null
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
}

function Merge-JsonConfig {
    param(
        [string]$Template,
        [string]$Destination,
        [string]$RelativePath,
        [string]$BackupRoot
    )
    if (-not (Test-Path -LiteralPath $Template -PathType Leaf)) {
        throw "설정 원본이 없습니다: $Template"
    }

    $templateObject = Get-Content -LiteralPath $Template -Raw | ConvertFrom-Json
    $merged = [ordered]@{}
    foreach ($property in $templateObject.PSObject.Properties) {
        $merged[$property.Name] = $property.Value
    }

    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        Backup-File -Path $Destination -RelativePath $RelativePath -BackupRoot $BackupRoot
        $currentObject = Get-Content -LiteralPath $Destination -Raw | ConvertFrom-Json
        # 현장에서 바꾼 IP, 포트, 토큰은 현재 값을 우선합니다.
        foreach ($property in $currentObject.PSObject.Properties) {
            $merged[$property.Name] = $property.Value
        }
    }

    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Destination) | Out-Null
    $json = $merged | ConvertTo-Json -Depth 20
    [IO.File]::WriteAllText($Destination, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
}

function Read-IniConfig {
    param([string]$Path)
    $result = [ordered]@{}
    $section = ''
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $result }

    foreach ($rawLine in Get-Content -LiteralPath $Path) {
        $line = $rawLine.Trim()
        if (-not $line -or $line.StartsWith(';') -or $line.StartsWith('#')) { continue }
        if ($line -match '^\[(.+)\]$') {
            $section = $Matches[1]
            if (-not $result.Contains($section)) { $result[$section] = [ordered]@{} }
            continue
        }
        if ($line -match '^([^=]+)=(.*)$') {
            if (-not $result.Contains($section)) { $result[$section] = [ordered]@{} }
            $result[$section][$Matches[1].Trim()] = $Matches[2].Trim()
        }
    }
    return $result
}

function Merge-IniConfig {
    param(
        [string]$Template,
        [string]$Destination,
        [string]$RelativePath,
        [string]$BackupRoot
    )
    if (-not (Test-Path -LiteralPath $Template -PathType Leaf)) {
        throw "설정 원본이 없습니다: $Template"
    }

    $merged = Read-IniConfig -Path $Template
    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        Backup-File -Path $Destination -RelativePath $RelativePath -BackupRoot $BackupRoot
        $current = Read-IniConfig -Path $Destination
        # 현장에서 바꾼 값은 유지하고, 원본에 새로 생긴 항목만 보충합니다.
        foreach ($section in $current.Keys) {
            if (-not $merged.Contains($section)) { $merged[$section] = [ordered]@{} }
            foreach ($key in $current[$section].Keys) {
                $merged[$section][$key] = $current[$section][$key]
            }
        }
    }

    $lines = [Collections.Generic.List[string]]::new()
    foreach ($section in $merged.Keys) {
        if ($section) { $lines.Add("[$section]") }
        foreach ($key in $merged[$section].Keys) {
            $lines.Add("$key=$($merged[$section][$key])")
        }
        $lines.Add('')
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Destination) | Out-Null
    [IO.File]::WriteAllLines($Destination, $lines, [Text.UTF8Encoding]::new($false))
}

function Copy-PublishDirectory {
    param(
        [string]$SourceDirectory,
        [string]$DestinationDirectory,
        [string[]]$ExcludedNames,
        [string]$DeployRelativeDirectory,
        [string]$BackupRoot
    )
    foreach ($file in Get-ChildItem -LiteralPath $SourceDirectory -Recurse -File) {
        if ($ExcludedNames -contains $file.Name) { continue }
        $relative = $file.FullName.Substring($SourceDirectory.Length).TrimStart('\')
        Copy-DeployFile -Source $file.FullName `
            -Destination (Join-Path $DestinationDirectory $relative) `
            -RelativePath (Join-Path $DeployRelativeDirectory $relative) `
            -BackupRoot $BackupRoot
    }
}

function Assert-SameFileHash {
    param([string]$Source, [string]$Destination, [string]$Name)
    $sourceHash = (Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash
    $destinationHash = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash
    if ($sourceHash -ne $destinationHash) {
        throw "$Name 배포 검증 실패: 파일 해시가 다릅니다."
    }
}

try {
    $sourceRoot = $PSScriptRoot
    $packageRoot = Split-Path -Parent $sourceRoot
    $deployRoot = Join-Path $packageRoot '실행 앱'
    $serverProject = Join-Path $sourceRoot 'TireProductionServer\TireProductionServer.csproj'
    $winFormsProject = Join-Path $sourceRoot 'WinForms\TireEquipmentHMI.csproj'
    $mfcProject = Join-Path $sourceRoot 'MFC\TireProductionMFC.vcxproj'
    $stagingRoot = Join-Path $sourceRoot '.deploy-staging'
    $serverStaging = Join-Path $stagingRoot 'server'
    $winFormsStaging = Join-Path $stagingRoot 'winforms'

    if (-not (Test-Path -LiteralPath $deployRoot -PathType Container)) {
        throw "실행앱 폴더를 찾지 못했습니다: $deployRoot"
    }

    # 통합 최종본에서 하드웨어 소스가 빠진 채 배포되는 것을 방지합니다.
    $requiredHardwareSources = @(
        'RaspberryPi\dual_camera_server.py',
        'RaspberryPi\inspect_side_integrated.py',
        'RaspberryPi\inspection_outbox.py',
        'RaspberryPi\tire_line_controller.py',
        'RaspberryPi\tire_line_hardware.py',
        'Arduino\conveyor_arduino\conveyor_arduino.ino'
    )
    foreach ($relativeSource in $requiredHardwareSources) {
        $hardwareSource = Join-Path $sourceRoot $relativeSource
        if (-not (Test-Path -LiteralPath $hardwareSource -PathType Leaf)) {
            throw "필수 하드웨어 소스가 없습니다: $relativeSource"
        }
    }

    $running = Get-Process -Name 'TireProductionServer', 'TireEquipmentHMI', 'TireProductionMFC' -ErrorAction SilentlyContinue
    if ($running) {
        $names = ($running | Select-Object -ExpandProperty ProcessName -Unique) -join ', '
        throw "프로그램이 실행 중입니다. 먼저 종료해주세요: $names"
    }

    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) {
        throw 'Visual Studio 빌드 도구(vswhere.exe)를 찾지 못했습니다.'
    }
    $msbuild = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
    if (-not $msbuild -or -not (Test-Path -LiteralPath $msbuild -PathType Leaf)) {
        throw 'MSBuild.exe를 찾지 못했습니다.'
    }

    if (Test-Path -LiteralPath $stagingRoot) {
        Remove-Item -LiteralPath $stagingRoot -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $serverStaging, $winFormsStaging | Out-Null

    Write-Step '중앙서버 Release 단일 파일 게시'
    & dotnet publish $serverProject -c Release -r win-x64 --self-contained true -o $serverStaging '-p:PublishSingleFile=true' '-p:IncludeNativeLibrariesForSelfExtract=true' '-p:DebugType=None' '-p:DebugSymbols=false'
    Assert-LastExitCode '중앙서버 게시'

    Write-Step '로그인/작업자 프로그램 Release 단일 파일 게시'
    & dotnet publish $winFormsProject -c Release -r win-x64 --self-contained true -o $winFormsStaging '-p:PublishSingleFile=true' '-p:IncludeNativeLibrariesForSelfExtract=true' '-p:DebugType=None' '-p:DebugSymbols=false'
    Assert-LastExitCode '로그인/작업자 프로그램 게시'

    Write-Step '관리자 MFC 프로그램 Release x64 빌드'
    & $msbuild $mfcProject /m /t:Build /p:Configuration=Release /p:Platform=x64 /nologo
    Assert-LastExitCode '관리자 MFC 빌드'

    $serverExe = Join-Path $serverStaging 'TireProductionServer.exe'
    $winFormsExe = Join-Path $winFormsStaging 'TireEquipmentHMI.exe'
    $mfcExe = Join-Path $sourceRoot 'MFC\x64\Release\TireProductionMFC.exe'
    foreach ($file in @($serverExe, $winFormsExe, $mfcExe)) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw "빌드 결과가 없습니다: $file"
        }
    }

    $timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $backupRoot = Join-Path (Join-Path $packageRoot '이전 버전') $timestamp
    New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null

    Write-Step '기존 실행 앱과 DB 백업'
    $databasePath = Join-Path $deployRoot '01_중앙서버\data\production.db'
    Backup-File -Path $databasePath -RelativePath '01_중앙서버\data\production.db' -BackupRoot $backupRoot

    Write-Step '게시 결과와 필요한 실행 파일 배포'
    Copy-PublishDirectory -SourceDirectory $serverStaging `
        -DestinationDirectory (Join-Path $deployRoot '01_중앙서버') `
        -ExcludedNames @('server_config.json') `
        -DeployRelativeDirectory '01_중앙서버' -BackupRoot $backupRoot
    Copy-PublishDirectory -SourceDirectory $winFormsStaging `
        -DestinationDirectory (Join-Path $deployRoot '02_클라이언트') `
        -ExcludedNames @('client_config.json', 'camera_config.json') `
        -DeployRelativeDirectory '02_클라이언트' -BackupRoot $backupRoot
    Copy-DeployFile -Source $mfcExe `
        -Destination (Join-Path $deployRoot '02_클라이언트\Admin\TireProductionMFC.exe') `
        -RelativePath '02_클라이언트\Admin\TireProductionMFC.exe' -BackupRoot $backupRoot

    Write-Step '기존 값을 보존하며 설정 파일 병합'
    Merge-JsonConfig -Template (Join-Path $serverStaging 'server_config.json') `
        -Destination (Join-Path $deployRoot '01_중앙서버\server_config.json') `
        -RelativePath '01_중앙서버\server_config.json' -BackupRoot $backupRoot
    Merge-JsonConfig -Template (Join-Path $winFormsStaging 'client_config.json') `
        -Destination (Join-Path $deployRoot '02_클라이언트\client_config.json') `
        -RelativePath '02_클라이언트\client_config.json' -BackupRoot $backupRoot
    Merge-JsonConfig -Template (Join-Path $winFormsStaging 'camera_config.json') `
        -Destination (Join-Path $deployRoot '02_클라이언트\camera_config.json') `
        -RelativePath '02_클라이언트\camera_config.json' -BackupRoot $backupRoot
    Merge-IniConfig -Template (Join-Path $sourceRoot 'MFC\client_config.ini') `
        -Destination (Join-Path $deployRoot '02_클라이언트\Admin\client_config.ini') `
        -RelativePath '02_클라이언트\Admin\client_config.ini' -BackupRoot $backupRoot

    Write-Step '배포 결과 검증'
    Assert-SameFileHash -Source $serverExe -Destination (Join-Path $deployRoot '01_중앙서버\TireProductionServer.exe') -Name '중앙서버'
    Assert-SameFileHash -Source $winFormsExe -Destination (Join-Path $deployRoot '02_클라이언트\TireEquipmentHMI.exe') -Name '로그인/작업자 프로그램'
    Assert-SameFileHash -Source $mfcExe -Destination (Join-Path $deployRoot '02_클라이언트\Admin\TireProductionMFC.exe') -Name '관리자 프로그램'

    $cameraConfig = Get-Content -LiteralPath (Join-Path $deployRoot '02_클라이언트\camera_config.json') -Raw | ConvertFrom-Json
    if (-not $cameraConfig.CameraBaseUrl) { throw 'camera_config.json의 CameraBaseUrl이 비어 있습니다.' }
    $adminIni = Get-Content -LiteralPath (Join-Path $deployRoot '02_클라이언트\Admin\client_config.ini') -Raw
    if ($adminIni -notmatch '(?m)^\[CAMERA\]\s*$' -or $adminIni -notmatch '(?m)^URL=\S+') {
        throw '관리자 client_config.ini의 CAMERA URL이 없습니다.'
    }
    if (-not (Test-Path -LiteralPath $databasePath -PathType Leaf)) {
        throw '기존 production.db가 사라졌습니다.'
    }

    Write-Step '배포 완료'
    Write-Host '새 EXE와 게시 결과를 실행 앱에 적용했습니다.' -ForegroundColor Green
    Write-Host '기존 IP/포트/토큰은 유지하고 누락된 설정만 추가했습니다.'
    Write-Host 'production.db는 보존했으며, 실행 전 상태를 백업했습니다.'
    Write-Host 'DB 구조는 중앙서버가 시작될 때 없는 테이블/컬럼만 자동 추가합니다.'
    Write-Host '최신 RaspberryPi/Arduino 소스 포함 여부를 확인했습니다.'
    Write-Host '주의: 다시 빌드는 실제 라즈베리파이·아두이노 장치에 파일을 자동 전송하지 않습니다.' -ForegroundColor Yellow
    Write-Host "이번 백업: $backupRoot"
}
catch {
    Write-Host "`n배포 실패: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    if ($stagingRoot -and (Test-Path -LiteralPath $stagingRoot)) {
        Remove-Item -LiteralPath $stagingRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
