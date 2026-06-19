#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Updates an existing Mirth Connect installation with freshly built artifacts.

.DESCRIPTION
    Stops the Mirth Connect service, backs up conf\, removes old versioned JARs,
    copies all updated files from server\setup\ using robocopy (merge-safe),
    and restarts the service.

.PARAMETER InstallDir
    Path to the Mirth Connect installation directory.
    Default: C:\Program Files\Mirth Connect

.PARAMETER ServiceName
    Windows service name for Mirth Connect.
    Default: "Mirth Connect Service"

.PARAMETER NoBackup
    Skip the conf\ backup step.

.PARAMETER NoRestart
    Stop the service and copy files, but do not restart the service afterward.

.EXAMPLE
    .\update-install.ps1
    .\update-install.ps1 -InstallDir "D:\MirthConnect"
    .\update-install.ps1 -InstallDir "C:\Program Files\Mirth Connect" -NoRestart
#>

param(
    [string]$InstallDir     = "C:\Program Files\Mirth Connect",
    [string]$LauncherDir    = "C:\Program Files\Mirth Connect Administrator Launcher",
    [string]$ServiceName    = "Mirth Connect Service",
    [switch]$NoBackup,
    [switch]$NoRestart
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$setupDir = Join-Path $PSScriptRoot "server\setup"

function Write-Step { param($msg) Write-Host "" ; Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-OK   { param($msg) Write-Host "    [OK] $msg" -ForegroundColor Green }
function Write-Warn { param($msg) Write-Host "    [!!] $msg" -ForegroundColor Yellow }

function Invoke-Robocopy {
    param([string]$Src, [string]$Dst)
    & robocopy $Src $Dst /E /IS /IT /NFL /NDL /NJH /NJS
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed (exit $LASTEXITCODE): $Src -> $Dst" }
}

# Old versioned JARs to remove before copying new ones (avoids duplicate versions on classpath)
$oldJars = @(
    "log4j-api-2.17.2.jar", "log4j-core-2.17.2.jar", "log4j-1.2-api-2.17.2.jar",
    "jackson-annotations-2.14.3.jar", "jackson-core-2.14.3.jar", "jackson-databind-2.14.3.jar",
    "jackson-annotations-2.15.4.jar", "jackson-core-2.15.4.jar", "jackson-databind-2.15.4.jar",
    "jackson-dataformat-xml-2.14.3.jar", "jackson-datatype-jsr310-2.14.3.jar",
    "jackson-module-jaxb-annotations-2.14.3.jar",
    "xstream-1.4.20.jar",
    "bcprov-jdk18on-1.78.1.jar", "bcpkix-jdk18on-1.78.1.jar", "bcutil-jdk18on-1.78.1.jar",
    "guava-28.2-jre.jar",
    "commons-text-1.10.0.jar",
    "jetty-server-9.4.53.v20231009.jar", "jetty-util-9.4.53.v20231009.jar",
    "jetty-http-9.4.53.v20231009.jar", "jetty-io-9.4.53.v20231009.jar",
    "jetty-security-9.4.53.v20231009.jar", "jetty-servlet-9.4.53.v20231009.jar",
    "jetty-servlets-9.4.53.v20231009.jar", "jetty-webapp-9.4.53.v20231009.jar",
    "jetty-xml-9.4.53.v20231009.jar", "jetty-continuation-9.4.53.v20231009.jar",
    "jetty-deploy-9.4.53.v20231009.jar", "jetty-jmx-9.4.53.v20231009.jar",
    "jetty-rewrite-9.4.53.v20231009.jar"
)

Write-Step "Pre-flight checks"

if (-not (Test-Path $setupDir)) {
    throw "Build output not found: $setupDir - run ant -f server\mirth-build.xml build first."
}
if (-not (Test-Path $InstallDir)) {
    throw "Installation directory not found: $InstallDir"
}

$service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if (-not $service) {
    Write-Warn "Service $ServiceName not found - files will be copied but service will not be managed."
}

Write-OK "Source dir  : $setupDir"
Write-OK "Install dir : $InstallDir"
Write-OK "Service     : $ServiceName"

if ($service -and $service.Status -ne "Stopped") {
    Write-Step "Stopping service $ServiceName"
    Stop-Service -Name $ServiceName -Force
    $service.WaitForStatus("Stopped", (New-TimeSpan -Seconds 60))
    Write-OK "Service stopped."
}

if (-not $NoBackup) {
    Write-Step "Backing up conf\"
    $confSource = Join-Path $InstallDir "conf"
    if (Test-Path $confSource) {
        $timestamp  = Get-Date -Format "yyyyMMdd_HHmmss"
        $backupPath = Join-Path $InstallDir "conf_backup_$timestamp"
        Invoke-Robocopy $confSource $backupPath
        Write-OK "Backed up to: $backupPath"
    } else {
        Write-Warn "No conf\ found - skipping backup."
    }
}

Write-Step "Removing old versioned JARs"
$removedCount = 0
foreach ($jar in $oldJars) {
    foreach ($h in (Get-ChildItem $InstallDir -Recurse -Filter $jar -ErrorAction SilentlyContinue)) {
        Remove-Item $h.FullName -Force
        Write-Host "    Removed: $($h.Name) from $($h.DirectoryName.Replace($InstallDir,''))" -ForegroundColor Yellow
        $removedCount++
    }
}
Write-OK "Removed $removedCount old JAR(s)."

Write-Step "Deploying fixed log4j2.properties"
# conf\ is skipped during the bulk copy to preserve mirth.properties / keystores.
# log4j2.properties is safe to overwrite — it contains only logging config.
$srcLog4j2  = Join-Path $PSScriptRoot "server\conf\log4j2.properties"
$destLog4j2 = Join-Path $InstallDir  "conf\log4j2.properties"
if (Test-Path $srcLog4j2) {
    Copy-Item $srcLog4j2 $destLog4j2 -Force
    Write-OK "log4j2.properties deployed (log4j 2.26.0 compatible)."
} else {
    Write-Warn "server\conf\log4j2.properties not found - skipping."
}

Write-Step "Copying updated files"

$skipDirs = @("conf")
foreach ($dir in (Get-ChildItem -Path $setupDir -Directory | Where-Object { $_.Name -notin $skipDirs })) {
    $dest = Join-Path $InstallDir $dir.Name
    Write-Host "    $($dir.Name)\" -NoNewline
    Invoke-Robocopy $dir.FullName $dest
    Write-Host " -> OK" -ForegroundColor Green
}

foreach ($jar in (Get-ChildItem -Path $setupDir -Filter "*.jar")) {
    $dest = Join-Path $InstallDir $jar.Name
    Write-Host "    $($jar.Name)" -NoNewline
    Copy-Item -Path $jar.FullName -Destination $dest -Force
    Write-Host " -> OK" -ForegroundColor Green
}

Write-OK "All files copied."

if ($service -and -not $NoRestart) {
    Write-Step "Starting service $ServiceName"
    Start-Service -Name $ServiceName
    $service.WaitForStatus("Running", (New-TimeSpan -Seconds 60))
    Write-OK "Service running."
} elseif ($NoRestart) {
    Write-Warn "Skipped service restart (-NoRestart was set)."
}

# Deploy patched Administrator Launcher JAR (trusts our RSA signing cert)
$patchedLauncher = Join-Path $PSScriptRoot "dist\mirth-client-launcher.jar"
if (Test-Path $patchedLauncher) {
    Write-Step "Updating Administrator Launcher"
    if (Test-Path $LauncherDir) {
        Copy-Item $patchedLauncher "$LauncherDir\mirth-client-launcher.jar" -Force
        # Clear launcher JAR cache so it re-downloads freshly signed JARs
        $launcherCache = Join-Path $LauncherDir "cache\4.5.2"
        if (Test-Path $launcherCache) {
            Remove-Item $launcherCache -Recurse -Force
            Write-OK "Launcher cache cleared."
        }
        Write-OK "Patched launcher deployed to $LauncherDir"

        # Update the launcher's own lib\ JARs (its private classpath, not the downloaded cache)
        Write-Step "Updating launcher lib JARs"
        $launcherLib = Join-Path $LauncherDir "lib"
        if (Test-Path $launcherLib) {
            # log4j: remove 2.19.0, install 2.26.0
            $oldLog4j = @("log4j-api-2.19.0.jar", "log4j-core-2.19.0.jar")
            foreach ($jar in $oldLog4j) {
                $old = Join-Path $launcherLib $jar
                if (Test-Path $old) { Remove-Item $old -Force; Write-Host "    Removed: $jar" -ForegroundColor Yellow }
            }
            $log4jSrc = Join-Path $PSScriptRoot "client\lib"
            foreach ($jar in @("log4j-api-2.26.0.jar", "log4j-core-2.26.0.jar")) {
                $src = Join-Path $log4jSrc $jar
                if (Test-Path $src) {
                    Copy-Item $src $launcherLib -Force
                    Write-Host "    Copied : $jar" -ForegroundColor Green
                } else {
                    Write-Warn "Source not found: $src"
                }
            }
            # BouncyCastle: remove 1.78.1, install 1.80
            $oldBC = @("bcpkix-jdk18on-1.78.1.jar", "bcprov-jdk18on-1.78.1.jar", "bcutil-jdk18on-1.78.1.jar")
            foreach ($jar in $oldBC) {
                $old = Join-Path $launcherLib $jar
                if (Test-Path $old) { Remove-Item $old -Force; Write-Host "    Removed: $jar" -ForegroundColor Yellow }
            }
            $bcSrc = Join-Path $PSScriptRoot "server\lib"
            foreach ($jar in @("bcpkix-jdk18on-1.80.jar", "bcprov-jdk18on-1.80.jar", "bcutil-jdk18on-1.80.jar")) {
                $src = Join-Path $bcSrc $jar
                if (Test-Path $src) {
                    Copy-Item $src $launcherLib -Force
                    Write-Host "    Copied : $jar" -ForegroundColor Green
                } else {
                    Write-Warn "Source not found: $src"
                }
            }
            Write-OK "Launcher lib JARs updated."
        } else {
            Write-Warn "Launcher lib dir not found: $launcherLib - skipping."
        }
    } else {
        Write-Warn "Launcher dir not found: $LauncherDir - skipping launcher update."
    }
} else {
    Write-Warn "Patched launcher not found at dist\mirth-client-launcher.jar - skipping."
}

Write-Host ""
Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "  Update complete!" -ForegroundColor Green
Write-Host "==================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Updated security libraries:" -ForegroundColor White
Write-Host "    log4j          2.17.2  -> 2.26.0"
Write-Host "    jackson        2.14.3  -> 2.18.4"
Write-Host "    xstream        1.4.20  -> 1.4.21"
Write-Host "    bouncy castle  1.78.1  -> 1.80"
Write-Host "    commons-text   1.10.0  -> 1.12.0"
Write-Host "    jetty          9.4.53  -> 9.4.57"
Write-Host "    guava          28.2    -> 33.4.8"
Write-Host ""
Write-Host "  Administrator Launcher note:" -ForegroundColor Yellow
Write-Host "    The patched mirth-client-launcher.jar has been deployed automatically."
Write-Host "    It trusts the RSA 2048 signing cert used for all client JARs."
Write-Host "    The launcher cache was cleared and will re-download JARs on next connect."
Write-Host "    Launcher lib JARs updated: log4j 2.19.0->2.26.0, BC 1.78.1->1.80."
Write-Host ""