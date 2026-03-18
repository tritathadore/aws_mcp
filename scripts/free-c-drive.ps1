#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Frees up C: drive space by cleaning temp data and moving user folders to B: drive.

.DESCRIPTION
    This script helps when your C: drive is full and you have an empty secondary drive (B: by default).
    It performs three phases:
      1. ANALYZE  - Shows what's using space on C: and how much B: has free
      2. CLEANUP  - Removes temp files, Windows Update cache, and other safe-to-delete data
      3. MOVE     - Relocates large user folders (Downloads, Documents, Videos, Pictures, Desktop)
                    to B: and creates symlinks so applications still find them at the original path

.PARAMETER TargetDrive
    The drive letter to move data to. Defaults to "B".

.PARAMETER SkipCleanup
    Skip the temp file cleanup phase.

.PARAMETER SkipMove
    Skip the user folder move phase.

.PARAMETER DryRun
    Show what would be done without making any changes.

.EXAMPLE
    .\free-c-drive.ps1
    .\free-c-drive.ps1 -TargetDrive D
    .\free-c-drive.ps1 -DryRun
#>

param(
    [string]$TargetDrive = "B",
    [switch]$SkipCleanup,
    [switch]$SkipMove,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# --- Helpers ---

function Format-Size([long]$Bytes) {
    if ($Bytes -ge 1GB) { return "{0:N2} GB" -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return "{0:N2} MB" -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return "{0:N2} KB" -f ($Bytes / 1KB) }
    return "$Bytes bytes"
}

function Get-FolderSize([string]$Path) {
    if (-not (Test-Path $Path)) { return 0 }
    try {
        (Get-ChildItem -Path $Path -Recurse -Force -ErrorAction SilentlyContinue |
            Measure-Object -Property Length -Sum).Sum
    } catch { 0 }
}

function Write-Phase([string]$Title) {
    Write-Host ""
    Write-Host ("=" * 60) -ForegroundColor Cyan
    Write-Host "  $Title" -ForegroundColor Cyan
    Write-Host ("=" * 60) -ForegroundColor Cyan
    Write-Host ""
}

function Write-Action([string]$Message) {
    $prefix = if ($DryRun) { "[DRY RUN] " } else { "" }
    Write-Host "  ${prefix}${Message}" -ForegroundColor Yellow
}

function Write-Result([string]$Message) {
    Write-Host "  $Message" -ForegroundColor Green
}

# --- Pre-flight checks ---

$targetRoot = "${TargetDrive}:"
if (-not (Test-Path $targetRoot)) {
    Write-Host "ERROR: Drive ${targetRoot} does not exist." -ForegroundColor Red
    Write-Host "Available drives:"
    Get-PSDrive -PSProvider FileSystem | ForEach-Object {
        Write-Host ("  {0}:  {1} free of {2}" -f $_.Name, (Format-Size $_.Free), (Format-Size ($_.Used + $_.Free)))
    }
    exit 1
}

# ============================================================
# PHASE 1: ANALYZE
# ============================================================
Write-Phase "PHASE 1: DISK USAGE ANALYSIS"

Write-Host "  Drive overview:" -ForegroundColor White
Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -ne $null } | ForEach-Object {
    $total = $_.Used + $_.Free
    $usedPct = if ($total -gt 0) { [math]::Round(($_.Used / $total) * 100, 1) } else { 0 }
    $color = if ($usedPct -gt 90) { "Red" } elseif ($usedPct -gt 70) { "Yellow" } else { "Green" }
    Write-Host ("    {0}:  {1,10} used / {2,10} total  ({3}% used)" -f `
        $_.Name, (Format-Size $_.Used), (Format-Size $total), $usedPct) -ForegroundColor $color
}

Write-Host ""
Write-Host "  Largest folders on C:\Users\$env:USERNAME :" -ForegroundColor White

$userProfile = $env:USERPROFILE
$foldersToCheck = @(
    "Downloads", "Documents", "Videos", "Pictures", "Desktop",
    "Music", ".cache", "AppData\Local\Temp",
    "AppData\Local\Microsoft\WindowsApps",
    "AppData\Local\Packages"
)

$folderSizes = @()
foreach ($folder in $foldersToCheck) {
    $fullPath = Join-Path $userProfile $folder
    if (Test-Path $fullPath) {
        $size = Get-FolderSize $fullPath
        $folderSizes += [PSCustomObject]@{ Path = $folder; Size = $size; FullPath = $fullPath }
    }
}
$folderSizes | Sort-Object Size -Descending | ForEach-Object {
    Write-Host ("    {0,12}  {1}" -f (Format-Size $_.Size), $_.Path)
}

# Check common system temp locations
Write-Host ""
Write-Host "  Reclaimable temp/cache locations:" -ForegroundColor White

$tempPaths = @(
    @{ Name = "Windows Temp";          Path = "$env:SystemRoot\Temp" },
    @{ Name = "User Temp";             Path = "$env:TEMP" },
    @{ Name = "Windows Update Cache";  Path = "$env:SystemRoot\SoftwareDistribution\Download" },
    @{ Name = "Thumbnail Cache";       Path = "$env:LOCALAPPDATA\Microsoft\Windows\Explorer" },
    @{ Name = "Windows Installer Cache"; Path = "$env:SystemRoot\Installer\`$PatchCache`$" },
    @{ Name = "Recycle Bin";           Path = "C:\`$Recycle.Bin" }
)

$totalReclaimable = 0
foreach ($tp in $tempPaths) {
    if (Test-Path $tp.Path) {
        $size = Get-FolderSize $tp.Path
        $totalReclaimable += $size
        Write-Host ("    {0,12}  {1}" -f (Format-Size $size), $tp.Name)
    }
}
Write-Host ""
Write-Result "Total estimated reclaimable from temp/cache: $(Format-Size $totalReclaimable)"

# ============================================================
# PHASE 2: CLEANUP
# ============================================================
if (-not $SkipCleanup) {
    Write-Phase "PHASE 2: TEMP FILE CLEANUP"

    $freed = 0

    # Windows Temp
    $path = "$env:SystemRoot\Temp"
    if (Test-Path $path) {
        $size = Get-FolderSize $path
        Write-Action "Cleaning Windows Temp ($(Format-Size $size))..."
        if (-not $DryRun) {
            Get-ChildItem -Path $path -Recurse -Force -ErrorAction SilentlyContinue |
                Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            $freed += $size
        }
    }

    # User Temp
    $path = $env:TEMP
    if (Test-Path $path) {
        $size = Get-FolderSize $path
        Write-Action "Cleaning User Temp ($(Format-Size $size))..."
        if (-not $DryRun) {
            Get-ChildItem -Path $path -Recurse -Force -ErrorAction SilentlyContinue |
                Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            $freed += $size
        }
    }

    # Windows Update Download Cache
    $path = "$env:SystemRoot\SoftwareDistribution\Download"
    if (Test-Path $path) {
        $size = Get-FolderSize $path
        Write-Action "Cleaning Windows Update cache ($(Format-Size $size))..."
        if (-not $DryRun) {
            Stop-Service -Name wuauserv -Force -ErrorAction SilentlyContinue
            Get-ChildItem -Path $path -Recurse -Force -ErrorAction SilentlyContinue |
                Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            Start-Service -Name wuauserv -ErrorAction SilentlyContinue
            $freed += $size
        }
    }

    # Thumbnail Cache
    $path = "$env:LOCALAPPDATA\Microsoft\Windows\Explorer"
    if (Test-Path $path) {
        $thumbs = Get-ChildItem -Path $path -Filter "thumbcache_*" -ErrorAction SilentlyContinue
        $size = ($thumbs | Measure-Object -Property Length -Sum).Sum
        if ($size -and $size -gt 0) {
            Write-Action "Cleaning thumbnail cache ($(Format-Size $size))..."
            if (-not $DryRun) {
                $thumbs | Remove-Item -Force -ErrorAction SilentlyContinue
                $freed += $size
            }
        }
    }

    # Empty Recycle Bin
    Write-Action "Emptying Recycle Bin..."
    if (-not $DryRun) {
        try {
            Clear-RecycleBin -Force -ErrorAction SilentlyContinue
        } catch {}
    }

    # Run Windows Disk Cleanup (cleanmgr) for additional system files
    Write-Action "Running Windows Disk Cleanup (system files)..."
    if (-not $DryRun) {
        # Set up cleanmgr sageset registry keys for automated cleanup
        $regPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches"
        $categories = @(
            "Temporary Files",
            "Temporary Setup Files",
            "Old ChkDsk Files",
            "Setup Log Files",
            "System error minidump files",
            "System error memory dump files",
            "Windows Error Reporting Files",
            "Delivery Optimization Files",
            "Previous Installations",
            "Windows Upgrade Log Files"
        )
        foreach ($cat in $categories) {
            $catPath = Join-Path $regPath $cat
            if (Test-Path $catPath) {
                Set-ItemProperty -Path $catPath -Name "StateFlags0099" -Value 2 -ErrorAction SilentlyContinue
            }
        }
        Start-Process -FilePath "cleanmgr.exe" -ArgumentList "/sagerun:99" -Wait -ErrorAction SilentlyContinue
    }

    Write-Host ""
    if ($DryRun) {
        Write-Result "DRY RUN: Would free approximately $(Format-Size $totalReclaimable) from temp/cache"
    } else {
        Write-Result "Freed approximately $(Format-Size $freed) from temp/cache cleanup"
    }
}

# ============================================================
# PHASE 3: MOVE USER FOLDERS TO TARGET DRIVE
# ============================================================
if (-not $SkipMove) {
    Write-Phase "PHASE 3: MOVE USER FOLDERS TO ${targetRoot}"

    $foldersToMove = @("Downloads", "Documents", "Videos", "Pictures", "Desktop")

    # Show what will be moved
    Write-Host "  Folders to relocate:" -ForegroundColor White
    $moveTotal = 0
    foreach ($folder in $foldersToMove) {
        $src = Join-Path $userProfile $folder
        if (Test-Path $src) {
            # Skip if already a symlink
            $item = Get-Item $src -Force
            if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                Write-Host "    [SKIP]  $folder (already a symlink)" -ForegroundColor DarkGray
                continue
            }
            $size = Get-FolderSize $src
            $moveTotal += $size
            Write-Host ("    {0,12}  {1}" -f (Format-Size $size), $folder)
        }
    }

    Write-Host ""
    Write-Host "  Total to move: $(Format-Size $moveTotal)" -ForegroundColor White

    # Check target drive has enough space
    $targetDriveInfo = Get-PSDrive -Name $TargetDrive -ErrorAction SilentlyContinue
    if ($targetDriveInfo -and $targetDriveInfo.Free -lt $moveTotal) {
        Write-Host "ERROR: Not enough space on ${targetRoot} ($(Format-Size $targetDriveInfo.Free) free, need $(Format-Size $moveTotal))" -ForegroundColor Red
        exit 1
    }

    if (-not $DryRun) {
        Write-Host ""
        Write-Host "  WARNING: This will move your user folders to ${targetRoot}\Users\$env:USERNAME\" -ForegroundColor Red
        Write-Host "  Symlinks will be created so applications still find files at the original paths." -ForegroundColor Red
        Write-Host ""
        $confirm = Read-Host "  Type YES to proceed (or anything else to skip)"
        if ($confirm -ne "YES") {
            Write-Host "  Skipped folder move." -ForegroundColor Yellow
            $SkipMove = $true
        }
    }

    if (-not $SkipMove) {
        $destBase = Join-Path $targetRoot "Users\$env:USERNAME"

        foreach ($folder in $foldersToMove) {
            $src = Join-Path $userProfile $folder
            if (-not (Test-Path $src)) { continue }

            $item = Get-Item $src -Force
            if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                continue  # Already a symlink
            }

            $dest = Join-Path $destBase $folder

            Write-Action "Moving $folder -> ${dest} ..."

            if (-not $DryRun) {
                # Create destination directory structure
                if (-not (Test-Path $destBase)) {
                    New-Item -ItemType Directory -Path $destBase -Force | Out-Null
                }

                # Use robocopy for reliable large file moves (preserves permissions, retries)
                $robocopyArgs = @($src, $dest, "/E", "/MOVE", "/R:3", "/W:5", "/NP", "/NDL", "/NFL")
                $robocopyResult = Start-Process -FilePath "robocopy.exe" -ArgumentList $robocopyArgs -Wait -PassThru -NoNewWindow
                # Robocopy exit codes 0-7 are success
                if ($robocopyResult.ExitCode -le 7) {
                    # Remove the now-empty source directory
                    if (Test-Path $src) {
                        Remove-Item -Path $src -Recurse -Force -ErrorAction SilentlyContinue
                    }
                    # Create symbolic link: C:\Users\<name>\Downloads -> B:\Users\<name>\Downloads
                    New-Item -ItemType SymbolicLink -Path $src -Target $dest -Force | Out-Null
                    Write-Result "Moved and linked: $folder"
                } else {
                    Write-Host "  ERROR: robocopy failed for $folder (exit code $($robocopyResult.ExitCode))" -ForegroundColor Red
                    Write-Host "  The original folder may still be at $src" -ForegroundColor Red
                }
            }
        }

        # Update Windows Shell Folders registry to point to new locations
        if (-not $DryRun) {
            Write-Action "Updating Windows Known Folder registry entries..."
            $shellFolderMap = @{
                "Downloads" = "{374DE290-123F-4565-9164-39C4925E467B}"
                "Documents" = "Personal"
                "Videos"    = "My Video"
                "Pictures"  = "My Pictures"
                "Desktop"   = "Desktop"
            }
            $regBase = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
            foreach ($folder in $foldersToMove) {
                $dest = Join-Path $destBase $folder
                if (Test-Path $dest) {
                    $regName = $shellFolderMap[$folder]
                    if ($regName) {
                        Set-ItemProperty -Path $regBase -Name $regName -Value $dest -ErrorAction SilentlyContinue
                    }
                }
            }
        }
    }
}

# ============================================================
# SUMMARY
# ============================================================
Write-Phase "SUMMARY"

Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -ne $null } | ForEach-Object {
    $total = $_.Used + $_.Free
    $usedPct = if ($total -gt 0) { [math]::Round(($_.Used / $total) * 100, 1) } else { 0 }
    $color = if ($usedPct -gt 90) { "Red" } elseif ($usedPct -gt 70) { "Yellow" } else { "Green" }
    Write-Host ("    {0}:  {1,10} used / {2,10} total  ({3}% used)" -f `
        $_.Name, (Format-Size $_.Used), (Format-Size $total), $usedPct) -ForegroundColor $color
}

Write-Host ""
if ($DryRun) {
    Write-Host "  This was a DRY RUN. No changes were made." -ForegroundColor Yellow
    Write-Host "  Re-run without -DryRun to apply changes." -ForegroundColor Yellow
} else {
    Write-Host "  Done! Your C: drive should have more free space now." -ForegroundColor Green
    Write-Host "  User folders have been moved to ${targetRoot} with symlinks in place." -ForegroundColor Green
    Write-Host "  Applications will continue to work as before." -ForegroundColor Green
}
Write-Host ""
