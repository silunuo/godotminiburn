#requires -Version 5.1

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new()

function Resolve-CommandPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$CommandName
    )

    $command = Get-Command $CommandName -ErrorAction SilentlyContinue
    if ($null -ne $command) {
        return $command.Source
    }

    return ""
}

function Resolve-VsDevCmd {
    $candidates = @(
        "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\BuildTools\Common7\Tools\VsDevCmd.bat",
        "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\Community\Common7\Tools\VsDevCmd.bat",
        "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\Professional\Common7\Tools\VsDevCmd.bat",
        "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\Enterprise\Common7\Tools\VsDevCmd.bat"
    )

    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) {
            return $candidate
        }
    }

    return ""
}

function Ensure-CMake {
    $cmakePath = Resolve-CommandPath -CommandName "cmake"
    if ($cmakePath) {
        return $cmakePath
    }

    $vsDevCmd = Resolve-VsDevCmd
    if (-not $vsDevCmd) {
        throw "没找到 cmake，也没找到 Visual Studio Build Tools。"
    }

    $cmakeCandidate = Join-Path (Split-Path (Split-Path $vsDevCmd -Parent) -Parent) "CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
    if (Test-Path $cmakeCandidate) {
        return $cmakeCandidate
    }

    throw "Visual Studio 里也没找到 cmake。"
}

function Ensure-Ninja {
    $ninjaPath = Resolve-CommandPath -CommandName "ninja"
    if ($ninjaPath) {
        return $ninjaPath
    }

    $vsDevCmd = Resolve-VsDevCmd
    if (-not $vsDevCmd) {
        throw "没找到 ninja，也没找到 Visual Studio Build Tools。"
    }

    $ninjaCandidate = Join-Path (Split-Path (Split-Path $vsDevCmd -Parent) -Parent) "CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
    if (Test-Path $ninjaCandidate) {
        return $ninjaCandidate
    }

    throw "Visual Studio 里也没找到 ninja。"
}

function Ensure-Compiler {
    $compiler = Resolve-CommandPath -CommandName "cl.exe"
    if ($compiler) {
        return @{ compiler = $compiler; vsdevcmd = "" }
    }

    $vsDevCmd = Resolve-VsDevCmd
    if (-not $vsDevCmd) {
        throw "没找到 cl.exe，也没找到 Visual Studio Build Tools。"
    }

    return @{ compiler = ""; vsdevcmd = $vsDevCmd }
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = Resolve-Path (Join-Path $scriptDir "..\..")
$buildDir = Join-Path $scriptDir "build"
$binDir = Join-Path $scriptDir "bin"
$config = "Release"
$cmakeExe = Ensure-CMake
$ninjaExe = Ensure-Ninja
$compilerInfo = Ensure-Compiler

New-Item -ItemType Directory -Force -Path $buildDir, $binDir | Out-Null

$configureArguments = @(
    "-S", $scriptDir,
    "-B", $buildDir,
    "-G", "Ninja",
    "-DCMAKE_BUILD_TYPE=$config",
    "-DCMAKE_MAKE_PROGRAM=$ninjaExe"
)

$buildArguments = @(
    "--build", $buildDir,
    "--config", $config
)

if ($compilerInfo.vsdevcmd) {
    $quotedConfigure = ($configureArguments | ForEach-Object { '"' + $_ + '"' }) -join " "
    $quotedBuild = ($buildArguments | ForEach-Object { '"' + $_ + '"' }) -join " "
    $command = "`"$($compilerInfo.vsdevcmd)`" -arch=x64 && `"$cmakeExe`" $quotedConfigure && `"$cmakeExe`" $quotedBuild"
    cmd.exe /d /c $command
}
else {
    & $cmakeExe @configureArguments
    & $cmakeExe @buildArguments
}

if ($LASTEXITCODE -ne 0) {
    throw "原生辅助模块构建失败。"
}

$builtExe = Join-Path $buildDir "audio_tools_cli.exe"
if (-not (Test-Path $builtExe)) {
    $candidate = Get-ChildItem -Path $buildDir -Filter audio_tools_cli.exe -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($candidate) {
        $builtExe = $candidate.FullName
    }
}

if (-not (Test-Path $builtExe)) {
    throw "构建完成了，但没找到 audio_tools_cli.exe。"
}

$targetExe = Join-Path $binDir "audio_tools_cli.exe"
Copy-Item -Path $builtExe -Destination $targetExe -Force
Write-Host "已复制到: $targetExe"
