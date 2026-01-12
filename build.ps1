<#
.SYNOPSIS
    Flutter Engine Build Script with Hikari Obfuscation Support

.DESCRIPTION
    This script builds Flutter Engine for Windows with optional Hikari LLVM obfuscation.
    Supports RustDesk-compatible builds with matching snapshot hash.

.PARAMETER Obfuscate
    Enable Hikari obfuscation. Options: "none", "light", "full"
    - none: No obfuscation (default)
    - light: String encryption + indirect calls only (~20MB)
    - full: All obfuscation features (~400MB+)

.PARAMETER UseProxy
    Enable HTTP proxy for downloads

.PARAMETER ProxyAddress
    Proxy address (default: http://127.0.0.1:7890)

.PARAMETER SkipFetch
    Skip depot_tools and engine fetch (use existing)

.PARAMETER SkipSync
    Skip gclient sync

.PARAMETER SkipHikari
    Skip Hikari download (use existing or system clang)

.PARAMETER Clean
    Clean build output before building

.EXAMPLE
    .\build.ps1
    # Build without obfuscation

.EXAMPLE
    .\build.ps1 -Obfuscate full -UseProxy
    # Build with full obfuscation using proxy

.EXAMPLE
    .\build.ps1 -Obfuscate light -SkipFetch -SkipSync
    # Quick rebuild with light obfuscation
#>

param(
    [ValidateSet("none", "light", "full")]
    [string]$Obfuscate = "none",
    
    [switch]$UseProxy,
    [string]$ProxyAddress = "http://127.0.0.1:7890",
    
    [switch]$SkipFetch,
    [switch]$SkipSync,
    [switch]$SkipHikari,
    [switch]$Clean
)

$ErrorActionPreference = "Stop"
$ProjectDir = $PSScriptRoot
$EngineDir = Join-Path $ProjectDir "engine"
$DepotToolsDir = Join-Path $ProjectDir "depot_tools"
$HikariDir = Join-Path $ProjectDir "hikari"
$PatchesDir = Join-Path $ProjectDir "patches"
$ConfigDir = Join-Path $ProjectDir "config"

# Flutter Engine version (RustDesk compatible)
$FlutterVersion = "3.24.5"
$EngineCommit = "a18df97ca57a249df5d8d68cd0820600223ce262"
$ExpectedSnapshotHash = "ccfc17e3575a1ecc23c0d7bf8ff6f6cc"

# Hikari version
$HikariVersion = "llvm-21.1.4-obf1.8.1"
$HikariUrl = "https://github.com/komimoe/Hikari/releases/download/$HikariVersion/Win64-MT-$HikariVersion.7z"

function Write-Step {
    param([string]$Message)
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host " $Message" -ForegroundColor Cyan
    Write-Host "========================================`n" -ForegroundColor Cyan
}

function Write-Success {
    param([string]$Message)
    Write-Host "✅ $Message" -ForegroundColor Green
}

function Write-Warning {
    param([string]$Message)
    Write-Host "⚠️ $Message" -ForegroundColor Yellow
}

function Write-Error {
    param([string]$Message)
    Write-Host "❌ $Message" -ForegroundColor Red
}

# Setup proxy if needed
if ($UseProxy) {
    Write-Step "Setting up proxy: $ProxyAddress"
    $env:HTTP_PROXY = $ProxyAddress
    $env:HTTPS_PROXY = $ProxyAddress
    Write-Success "Proxy configured"
} else {
    # Clear proxy
    $env:HTTP_PROXY = $null
    $env:HTTPS_PROXY = $null
}

# Step 1: Get depot_tools
if (-not $SkipFetch) {
    Write-Step "Step 1: Getting depot_tools"
    
    if (Test-Path $DepotToolsDir) {
        Write-Host "Updating existing depot_tools..."
        Push-Location $DepotToolsDir
        git pull
        Pop-Location
    } else {
        Write-Host "Cloning depot_tools..."
        git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git $DepotToolsDir
    }
    
    $env:PATH = "$DepotToolsDir;$env:PATH"
    $env:DEPOT_TOOLS_WIN_TOOLCHAIN = "0"
    Write-Success "depot_tools ready"
}

$env:PATH = "$DepotToolsDir;$env:PATH"
$env:DEPOT_TOOLS_WIN_TOOLCHAIN = "0"

# Step 2: Download Hikari (if obfuscation enabled)
if ($Obfuscate -ne "none" -and -not $SkipHikari) {
    Write-Step "Step 2: Downloading Hikari LLVM"
    
    $hikariZip = Join-Path $ProjectDir "hikari.7z"
    
    if (-not (Test-Path $HikariDir)) {
        if (-not (Test-Path $hikariZip)) {
            Write-Host "Downloading Hikari $HikariVersion..."
            Invoke-WebRequest -Uri $HikariUrl -OutFile $hikariZip -TimeoutSec 600
        }
        
        Write-Host "Extracting Hikari..."
        & "C:\Program Files\7-Zip\7z.exe" x $hikariZip -o"$HikariDir" -y
        Write-Success "Hikari extracted"
    } else {
        Write-Success "Hikari already exists"
    }
}

# Step 3: Fetch Flutter Engine
if (-not $SkipFetch) {
    Write-Step "Step 3: Fetching Flutter Engine"
    
    if (-not (Test-Path $EngineDir)) {
        New-Item -ItemType Directory -Force -Path $EngineDir | Out-Null
    }
    
    Push-Location $EngineDir
    
    if (-not (Test-Path ".gclient")) {
        Write-Host "Creating .gclient file..."
        @"
solutions = [
  {
    "managed": False,
    "name": "src/flutter",
    "url": "https://github.com/flutter/engine.git@$EngineCommit",
    "custom_deps": {},
    "deps_file": "DEPS",
    "safesync_url": "",
  },
]
"@ | Out-File -FilePath ".gclient" -Encoding ASCII
    }
    
    Pop-Location
    Write-Success "Engine configured for $FlutterVersion ($EngineCommit)"
}

# Step 4: Sync dependencies
if (-not $SkipSync) {
    Write-Step "Step 4: Syncing dependencies (this may take a while)"
    
    Push-Location $EngineDir
    
    # Clean any local changes
    if (Test-Path "src\flutter") {
        Push-Location "src\flutter"
        git reset --hard HEAD
        git clean -fd
        Pop-Location
    }
    
    gclient sync -D --force --reset
    
    Pop-Location
    Write-Success "Dependencies synced"
}

$SrcDir = Join-Path $EngineDir "src"

# Step 5: Apply patches
Write-Step "Step 5: Applying patches"

Push-Location $SrcDir

# Helper function to apply patch
function Apply-Patch {
    param([string]$PatchFile, [string]$Description)
    
    $patchPath = Join-Path $PatchesDir $PatchFile
    if (Test-Path $patchPath) {
        Write-Host "Applying $Description ($PatchFile)..."
        $checkResult = git apply --check $patchPath 2>&1
        if ($LASTEXITCODE -eq 0) {
            git apply $patchPath
            Write-Success "$Description applied"
            return $true
        } else {
            Write-Warning "$Description already applied or conflicts"
            return $false
        }
    } else {
        Write-Warning "Patch file not found: $PatchFile"
        return $false
    }
}

# Fix SDK version (direct modification for reliability)
Write-Host "Fixing SDK version..."
$setupToolchain = Join-Path $SrcDir "build\toolchain\win\setup_toolchain.py"
if (Test-Path $setupToolchain) {
    $content = Get-Content $setupToolchain -Raw
    # Detect installed SDK version
    $sdkVersions = Get-ChildItem "C:\Program Files (x86)\Windows Kits\10\include" -Directory | 
                   Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
                   Sort-Object Name -Descending |
                   Select-Object -First 1
    if ($sdkVersions) {
        $installedSdk = $sdkVersions.Name
        Write-Host "Detected SDK version: $installedSdk"
        $content = $content -replace "SDK_VERSION = '[^']+", "SDK_VERSION = '$installedSdk"
        $content | Set-Content $setupToolchain -NoNewline
        Write-Success "SDK version set to $installedSdk"
    }
}

# Apply MSVC STL compatibility (needed for newer VS 2022)
Apply-Patch "msvc_stl_compat.patch" "MSVC STL compatibility"

# Apply Dart SDK patch (for RustDesk snapshot hash compatibility)
Push-Location (Join-Path $SrcDir "flutter\third_party\dart")
$dartPatch = Join-Path $PatchesDir "dart_sdk.patch"
if (Test-Path $dartPatch) {
    Write-Host "Applying Dart SDK patch..."
    $checkResult = git apply --check $dartPatch 2>&1
    if ($LASTEXITCODE -eq 0) {
        git apply $dartPatch
        Write-Success "Dart SDK patch applied"
    } else {
        Write-Warning "Dart SDK patch already applied or conflicts"
    }
}
Pop-Location

# Apply Flutter engine direct modifications (more reliable than patch)
Write-Host "Applying Flutter engine modifications..."

# 1. hex_codec.h - add #include <string>
$hexCodec = Join-Path $SrcDir "flutter\fml\hex_codec.h"
if (Test-Path $hexCodec) {
    $content = Get-Content $hexCodec -Raw
    if ($content -notmatch '#include <string>\s*\n#include <string_view>') {
        $content = $content -replace '#include <string_view>', "#include <string>`n#include <string_view>"
        $content | Set-Content $hexCodec -NoNewline
        Write-Success "hex_codec.h modified"
    }
}

# 2. flutter_windows_engine.cc - ClearCurrent -> MakeCurrent
$engineCC = Join-Path $SrcDir "flutter\shell\platform\windows\flutter_windows_engine.cc"
if (Test-Path $engineCC) {
    $content = Get-Content $engineCC -Raw
    if ($content -match 'ClearCurrent') {
        $content = $content -replace 'ClearCurrent', 'MakeCurrent'
        $content | Set-Content $engineCC -NoNewline
        Write-Success "flutter_windows_engine.cc: ClearCurrent -> MakeCurrent"
    }
}

# 3. platform_handler.cc - DWORD to int conversion
$platformHandler = Join-Path $SrcDir "flutter\shell\platform\windows\platform_handler.cc"
if (Test-Path $platformHandler) {
    $content = Get-Content $platformHandler -Raw
    if ($content -match 'return ::GetLastError\(\);') {
        $content = $content -replace 'return ::GetLastError\(\);', 'return static_cast<int>(::GetLastError());'
        $content | Set-Content $platformHandler -NoNewline
        Write-Success "platform_handler.cc: GetLastError type fix"
    }
}

# Apply Clang 21 compatibility patch ONLY if using Hikari (Clang 21)
# Original Clang 18 doesn't support -Wno-character-conversion
if ($Obfuscate -ne "none") {
    Apply-Patch "clang21_compat.patch" "Clang 21 compatibility"
}

Pop-Location

# Step 6: Setup Hikari (if obfuscation enabled)
if ($Obfuscate -ne "none") {
    Write-Step "Step 6: Configuring Hikari obfuscation ($Obfuscate mode)"
    
    $clangDir = Join-Path $SrcDir "flutter\buildtools\windows-x64\clang"
    $clangBackup = "${clangDir}_original"
    
    # Backup original clang
    if ((Test-Path $clangDir) -and -not (Test-Path $clangBackup)) {
        Write-Host "Backing up original Clang..."
        Rename-Item $clangDir $clangBackup
    }
    
    # Copy Hikari
    if (-not (Test-Path $clangDir)) {
        Write-Host "Installing Hikari as Clang..."
        Copy-Item $HikariDir $clangDir -Recurse
    }
    
    # Select config file
    $configFile = switch ($Obfuscate) {
        "light" { "hikari_light.json" }
        "full"  { "hikari.json" }
    }
    
    $hikariConfigSrc = Join-Path $ConfigDir $configFile
    $hikariConfigDst = Join-Path $SrcDir "hikari.json"
    Copy-Item $hikariConfigSrc $hikariConfigDst -Force
    
    # Apply Hikari patch with correct path
    $buildGnPath = Join-Path $SrcDir "build\config\compiler\BUILD.gn"
    $hikariPatch = Join-Path $PatchesDir "hikari_obfuscation.patch"
    
    if (Test-Path $hikariPatch) {
        $patchContent = Get-Content $hikariPatch -Raw
        $patchContent = $patchContent -replace "__HIKARI_CONFIG_PATH__", ($hikariConfigDst -replace "\\", "/")
        $tempPatch = Join-Path $env:TEMP "hikari_temp.patch"
        $patchContent | Out-File $tempPatch -Encoding ASCII -NoNewline
        
        Push-Location $SrcDir
        git apply --check $tempPatch 2>$null
        if ($LASTEXITCODE -eq 0) {
            git apply $tempPatch
            Write-Success "Hikari obfuscation configured"
        }
        Pop-Location
    }
    
    Write-Success "Hikari $Obfuscate mode configured"
} else {
    Write-Step "Step 6: Using standard Clang (no obfuscation)"
    
    $clangDir = Join-Path $SrcDir "flutter\buildtools\windows-x64\clang"
    $clangBackup = "${clangDir}_original"
    
    # Restore original clang if backup exists
    if ((Test-Path $clangBackup) -and (Test-Path $clangDir)) {
        Remove-Item $clangDir -Recurse -Force
        Rename-Item $clangBackup $clangDir
        Write-Success "Original Clang restored"
    }
}

# Step 7: Clean (if requested)
if ($Clean) {
    Write-Step "Step 7: Cleaning build output"
    $outDir = Join-Path $SrcDir "out\host_release"
    if (Test-Path $outDir) {
        Remove-Item $outDir -Recurse -Force
        Write-Success "Build output cleaned"
    }
}

# Step 8: Generate build files
Write-Step "Step 8: Generating build files"

if (-not (Test-Path $SrcDir)) {
    Write-Error "Source directory not found: $SrcDir"
    Write-Host "Please run without -SkipFetch -SkipSync first to download the engine."
    exit 1
}

Push-Location $SrcDir

$gnScript = Join-Path $SrcDir "flutter\tools\gn"
if (-not (Test-Path $gnScript)) {
    Write-Error "GN script not found: $gnScript"
    exit 1
}

Write-Host "Running GN in: $SrcDir"
python $gnScript --runtime-mode=release --no-prebuilt-dart-sdk
$gnResult = $LASTEXITCODE

Pop-Location

if ($gnResult -ne 0) {
    Write-Error "GN failed with exit code $gnResult"
    exit 1
}

$buildNinja = Join-Path $SrcDir "out\host_release\build.ninja"
if (-not (Test-Path $buildNinja)) {
    Write-Error "build.ninja not generated at: $buildNinja"
    exit 1
}

Write-Success "Build files generated"

# Step 9: Build
Write-Step "Step 9: Building flutter_windows.dll"

$buildStart = Get-Date

Push-Location $SrcDir
Write-Host "Building in: $(Get-Location)"
ninja -C out\host_release flutter/shell/platform/windows:flutter_windows
$buildResult = $LASTEXITCODE
Pop-Location

$buildTime = (Get-Date) - $buildStart

if ($buildResult -eq 0) {
    Write-Success "Build completed in $($buildTime.TotalMinutes.ToString('F1')) minutes"
} else {
    Write-Error "Build failed with exit code $buildResult"
    exit 1
}

# Step 10: Verify output
Write-Step "Step 10: Verifying output"

$dllPath = Join-Path $SrcDir "out\host_release\flutter_windows.dll"

if (Test-Path $dllPath) {
    $dllInfo = Get-Item $dllPath
    $sizeMB = [math]::Round($dllInfo.Length / 1MB, 2)
    
    # Check snapshot hash
    $bytes = [System.IO.File]::ReadAllBytes($dllPath)
    $text = [System.Text.Encoding]::ASCII.GetString($bytes)
    $hashMatch = $text -match $ExpectedSnapshotHash
    
    Write-Host "`n" -NoNewline
    Write-Host "╔══════════════════════════════════════════════════════════╗" -ForegroundColor Green
    Write-Host "║               BUILD COMPLETED SUCCESSFULLY               ║" -ForegroundColor Green
    Write-Host "╠══════════════════════════════════════════════════════════╣" -ForegroundColor Green
    Write-Host "║ Output: $dllPath" -ForegroundColor Green
    Write-Host "║ Size:   $sizeMB MB" -ForegroundColor Green
    Write-Host "║ Mode:   $(if ($Obfuscate -eq 'none') { 'Standard' } else { "Obfuscated ($Obfuscate)" })" -ForegroundColor Green
    Write-Host "║ Hash:   $(if ($hashMatch) { '✅ ' + $ExpectedSnapshotHash } else { '❌ Hash mismatch!' })" -ForegroundColor $(if ($hashMatch) { 'Green' } else { 'Red' })
    Write-Host "╚══════════════════════════════════════════════════════════╝" -ForegroundColor Green
    
    # Copy to output directory
    $outputDir = Join-Path $ProjectDir "output"
    New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
    
    $outputName = "flutter_windows$(if ($Obfuscate -ne 'none') { "_$Obfuscate" } else { '' }).dll"
    Copy-Item $dllPath (Join-Path $outputDir $outputName) -Force
    
    Write-Host "`nCopied to: $(Join-Path $outputDir $outputName)" -ForegroundColor Cyan
} else {
    Write-Error "flutter_windows.dll not found!"
    exit 1
}
