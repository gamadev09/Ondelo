<#
.SYNOPSIS
  Builds the custom single-file Ondelo Desktop Windows installer (Ondelo-Setup.exe).
.DESCRIPTION
  1. Optionally builds :ondelo-desktop:createDistributable (skip with -SkipGradle if already built).
  2. Builds the Rust WebView2 installer stub (ondelo-installer.exe) with embedded icon.ico.
  3. Zips ondelo-desktop\build\compose\binaries\main\app\Ondelo and appends it to the stub
     with the 16-byte footer ([u64 LE length]["ONDPAY01"]) to create release-out\Ondelo-Setup.exe.
#>
param(
    [switch]$SkipGradle,
    [string]$Output = ""
)

$ErrorActionPreference = "Stop"
$InstallerDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$DesktopDir = Split-Path -Parent $InstallerDir
$RepoRoot = Split-Path -Parent $DesktopDir

if (-not $Output) {
    $Output = Join-Path $RepoRoot "release-out\Ondelo-windows.exe"
} elseif (-not [System.IO.Path]::IsPathRooted($Output)) {
    $Output = Join-Path $RepoRoot $Output
}

if (-not $SkipGradle) {
    Write-Host "[1/3] Building Ondelo Desktop distributable via Gradle..." -ForegroundColor White
    Push-Location $RepoRoot
    try {
        & .\gradlew.bat :ondelo-desktop:createDistributable
        if ($LASTEXITCODE -ne 0) { throw "Gradle build failed with exit code $LASTEXITCODE" }
    } finally {
        Pop-Location
    }
}

$DistDir = Join-Path $DesktopDir "build\compose\binaries\main\app\Ondelo"
if (-not (Test-Path (Join-Path $DistDir "Ondelo.exe"))) {
    throw "Distributable not found at $DistDir. Run without -SkipGradle first."
}

Write-Host "[2/3] Building Rust custom installer stub..." -ForegroundColor White
Push-Location $InstallerDir
try {
    cargo build --release
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
}

$StubExe = Join-Path $InstallerDir "target\release\ondelo-installer.exe"
$TempZip = Join-Path $env:TEMP ("ondelo-payload-" + [Guid]::NewGuid().ToString("N") + ".zip")

Write-Host "[3/3] Packaging single-file offline installer -> $Output..." -ForegroundColor White
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (Test-Path $TempZip) { Remove-Item $TempZip -Force }
    [System.IO.Compression.ZipFile]::CreateFromDirectory(
        $DistDir,
        $TempZip,
        [System.IO.Compression.CompressionLevel]::Optimal,
        $false
    )

    $OutDir = Split-Path -Parent $Output
    if ($OutDir -and -not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir | Out-Null }
    if (Test-Path $Output) { Remove-Item $Output -Force }

    $outStream = [System.IO.File]::Create($Output)
    try {
        $stubStream = [System.IO.File]::OpenRead($StubExe)
        try { $stubStream.CopyTo($outStream) } finally { $stubStream.Dispose() }

        $zipInfo = Get-Item $TempZip
        $zipStream = [System.IO.File]::OpenRead($TempZip)
        try { $zipStream.CopyTo($outStream) } finally { $zipStream.Dispose() }

        $lenBytes = [System.BitConverter]::GetBytes([uint64]$zipInfo.Length)
        $magicBytes = [System.Text.Encoding]::ASCII.GetBytes("ONDPAY01")
        $outStream.Write($lenBytes, 0, $lenBytes.Length)
        $outStream.Write($magicBytes, 0, $magicBytes.Length)
    } finally {
        $outStream.Dispose()
    }

    $finalSizeMb = [Math]::Round((Get-Item $Output).Length / 1MB, 1)
    Write-Host "Done! Built $Output ($finalSizeMb MB)" -ForegroundColor Green
} finally {
    if (Test-Path $TempZip) { Remove-Item $TempZip -Force }
}
