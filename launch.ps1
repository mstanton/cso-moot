<#
    launch.ps1 - CSO-Moot-Kit web-launch bootstrap (spec 2.2, WEB-LAUNCH-PLAN.md W.2)

    Run in an elevated PowerShell window on an online customer machine:
        irm <$BootstrapUrl, below> | iex

    What it does: downloads the pinned release zip, checks its SHA-256, extracts it to
    %ProgramData%\CSO-Moot-Kit\kit\<version>\ and runs CSO-Moot-Kit.ps1 there as a child process,
    with CSO_MOOT_DATA_DIR pointing logs and reports at %ProgramData%\CSO-Moot-Kit\data\.
    Afterwards it zips this run's logs and report to the Desktop (bring it back to the shop) and
    removes the kit's code (kit\, download\); data\ stays on the machine.
    The kit itself is unchanged; this file only delivers it. Offline machines: use the USB.

    Rules, because this runs under 'iex':
    - Everything is inside one script block, so nothing is left in the technician's session.
    - 'return', never 'exit' ('exit' would close the technician's window).
    - Nothing downloaded is ever passed to iex; the kit runs from disk with -File.
    - ASCII only. Write-Host, because the kit's logger isn't loaded yet.
    - Never under %TEMP%: the kit's cleanup modules delete old temp files, and extracted
      files keep the zip's dates.

    The two pins below ($KitVersion, $KitSha256) are rewritten by tools\New-ReleasePackage.ps1
    on every release. An empty or malformed hash means "nothing pinned": the launch refuses.

    The two host settings below ($BootstrapUrl, $KitUrlTemplate) say where this file and the release
    zip are served from. To move to another host (e.g. a shop domain), change only those two lines.
    Both must be https. {version} in the template becomes $KitVersion, and it is required: every
    release keeps its own URL, so an older launch.ps1 still finds the zip its hash was pinned to.
#>
& {
    # Pins (tools\New-ReleasePackage.ps1)
    $KitVersion   = '2.15.1'
    $KitSha256    = '2DFB07191F48E64120CF084843B9CDADBE19A573ECD2C7823A7091E1F8872239'

    # Host settings
    $BootstrapUrl   = 'https://raw.githubusercontent.com/mstanton/cso-moot/main/launch.ps1'
    $KitUrlTemplate = 'https://github.com/mstanton/cso-moot/releases/download/v{version}/cso-moot-kit-v{version}.zip'

    function Enable-Tls12 {
        # Older PS 5.1 setups default to TLS 1.0, which most https sites refuse. Adds 1.2, keeps the rest.
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    }

    function Test-IsAdmin {
        $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }

    function Get-LaunchPaths {
        # Where everything goes on the customer machine (spec 7.1.1). Pure.
        param([Parameter(Mandatory = $true)] [string]$BaseDirectory, [Parameter(Mandatory = $true)] [string]$Version)
        $rootDir  = Join-Path $BaseDirectory 'CSO-Moot-Kit'
        $download = Join-Path $rootDir 'download'
        $kit      = Join-Path (Join-Path $rootDir 'kit') $Version
        return @{
            Root     = $rootDir
            Download = $download
            Zip      = Join-Path $download "cso-moot-kit-v$Version.zip"
            Kit      = $kit
            Script   = Join-Path $kit 'CSO-Moot-Kit.ps1'
            Data     = Join-Path $rootDir 'data'
        }
    }

    function Get-ElevatedRelaunchArguments {
        # Same one-liner in an elevated window. Elevation comes first: a UAC relaunch doesn't keep
        # this process's environment variables. -NoExit keeps the window open to read. Pure.
        param([Parameter(Mandatory = $true)] [string]$BootstrapUrl)
        return "-NoProfile -ExecutionPolicy Bypass -NoExit -Command `"irm '$BootstrapUrl' | iex`""
    }

    function Get-DownloadFailureMessage {
        # A wrong clock breaks TLS before the kit's Preflight can say so (FIELD-DATA-PLAN F4). Pure.
        param([Parameter(Mandatory = $true)] [string]$ErrorMessage, [Parameter(Mandatory = $true)] [datetime]$Now)
        return @(
            "Download failed: $ErrorMessage",
            "This computer's clock says: $($Now.ToString('yyyy-MM-dd HH:mm'))",
            "If that date or time is wrong, fix the clock first: a wrong clock breaks secure (TLS) connections.",
            "Otherwise check the internet connection, or use the USB kit."
        )
    }

    function Resolve-KitUrl {
        # The release zip's URL from the host template. $null when the template is not https or has no
        # {version} placeholder: never download over plain http, and never from a URL a later release
        # would overwrite (the pinned hash would then refuse every launch). Pure.
        param([Parameter(Mandatory = $true)] [AllowEmptyString()] [string]$Template, [Parameter(Mandatory = $true)] [string]$Version)
        if ($Template -notlike 'https://*' -or $Template -notlike '*{version}*') { return $null }
        return $Template.Replace('{version}', $Version)
    }

    function Test-KitHash {
        param([Parameter(Mandatory = $true)] [string]$Path, [AllowEmptyString()] [string]$ExpectedSha256)
        if ($ExpectedSha256 -notmatch '^[0-9a-fA-F]{64}$') { return $false }
        if (-not (Test-Path -LiteralPath $Path)) { return $false }
        return ((Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash -eq $ExpectedSha256)
    }

    function Install-KitPackage {
        # Verify, then extract. Nothing is extracted from a zip whose hash doesn't match the pin.
        param(
            [Parameter(Mandatory = $true)] [string]$ZipPath,
            [AllowEmptyString()] [string]$ExpectedSha256,
            [Parameter(Mandatory = $true)] [string]$Destination
        )
        if ($ExpectedSha256 -notmatch '^[0-9a-fA-F]{64}$') {
            return @{ Success = $false; Message = 'No release checksum is pinned in launch.ps1; nothing was run.'; ScriptPath = $null }
        }
        if (-not (Test-KitHash -Path $ZipPath -ExpectedSha256 $ExpectedSha256)) {
            Remove-Item -LiteralPath $ZipPath -Force -ErrorAction SilentlyContinue
            return @{ Success = $false; Message = 'The download does not match the pinned checksum (SHA-256). It was deleted; nothing was run.'; ScriptPath = $null }
        }
        try {
            if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Recurse -Force }
            Expand-Archive -LiteralPath $ZipPath -DestinationPath $Destination -Force
            Get-ChildItem -LiteralPath $Destination -Recurse -File | Unblock-File
        } catch {
            return @{ Success = $false; Message = "Could not extract the kit: $($_.Exception.Message)"; ScriptPath = $null }
        }
        $scriptPath = Join-Path $Destination 'CSO-Moot-Kit.ps1'
        if (-not (Test-Path -LiteralPath $scriptPath)) {
            return @{ Success = $false; Message = 'The package has no CSO-Moot-Kit.ps1; nothing was run.'; ScriptPath = $null }
        }
        return @{ Success = $true; Message = "Kit ready in $Destination"; ScriptPath = $scriptPath }
    }

    function Start-Kit {
        # Child process, same console: a real script folder for the kit's modules, and its 'exit'
        # ends only the child. Start-Process (not '& powershell.exe') so output isn't captured.
        param([Parameter(Mandatory = $true)] [string]$ScriptPath, [Parameter(Mandatory = $true)] [string]$DataDirectory)
        $previous = $env:CSO_MOOT_DATA_DIR
        $env:CSO_MOOT_DATA_DIR = $DataDirectory
        try {
            $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
            $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -NoNewWindow -Wait -PassThru
            return $process.ExitCode
        } finally {
            $env:CSO_MOOT_DATA_DIR = $previous
        }
    }

    function Get-BundleName {
        # CSO-Moot-Kit_<COMPUTERNAME>_<yyyyMMdd_HHmm>.zip (spec 2.2). Pure.
        param([Parameter(Mandatory = $true)] [string]$ComputerName, [Parameter(Mandatory = $true)] [datetime]$Now)
        $safeName = $ComputerName -replace '[^A-Za-z0-9_-]', '_'
        return "CSO-Moot-Kit_${safeName}_$($Now.ToString('yyyyMMdd_HHmm')).zip"
    }

    function Get-BundleFiles {
        # Files this run wrote in the data folder (logs\, reports\): changed since the kit started.
        # Earlier visits' files stay on the machine but out of the bundle.
        param([Parameter(Mandatory = $true)] [string]$DataDirectory, [Parameter(Mandatory = $true)] [datetime]$Since)
        if (-not (Test-Path -LiteralPath $DataDirectory)) { return @() }
        return @(Get-ChildItem -LiteralPath $DataDirectory -Recurse -File | Where-Object { $_.LastWriteTime -ge $Since })
    }

    function New-LogBundle {
        # Flat zip of this run's logs + report for the shop (D15): the layout tools\Analyze-FieldLogs.ps1
        # reads. Returns @{ Success; Path; FileCount; Message }.
        param(
            [Parameter(Mandatory = $true)] [string]$DataDirectory,
            [Parameter(Mandatory = $true)] [datetime]$Since,
            [Parameter(Mandatory = $true)] [string]$Destination,
            [Parameter(Mandatory = $true)] [string]$ComputerName,
            [Parameter(Mandatory = $true)] [datetime]$Now
        )
        $files = @(Get-BundleFiles -DataDirectory $DataDirectory -Since $Since)
        if ($files.Count -eq 0) {
            return @{ Success = $false; Path = $null; FileCount = 0; Message = 'The kit wrote no logs this run; no log bundle was made.' }
        }
        $bundlePath = Join-Path $Destination (Get-BundleName -ComputerName $ComputerName -Now $Now)
        try {
            Compress-Archive -LiteralPath @($files | ForEach-Object { $_.FullName }) -DestinationPath $bundlePath -Force
        } catch {
            return @{ Success = $false; Path = $null; FileCount = 0; Message = "Could not make the log bundle: $($_.Exception.Message). The logs are in $DataDirectory" }
        }
        return @{ Success = $true; Path = $bundlePath; FileCount = $files.Count; Message = "Log bundle ($($files.Count) files): $bundlePath" }
    }

    function Remove-KitFiles {
        # D16: no runnable toolkit is left on the customer machine. Removes kit\ (every version) and
        # download\; data\ (logs + reports) stays. Returns $true when both are gone.
        param([Parameter(Mandatory = $true)] [hashtable]$Paths)
        foreach ($folder in (Join-Path $Paths.Root 'kit'), $Paths.Download) {
            if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
        }
        return (-not (Test-Path -LiteralPath (Join-Path $Paths.Root 'kit')) -and -not (Test-Path -LiteralPath $Paths.Download))
    }

    function Invoke-Launch {
        # Download -> verify -> extract -> run -> log bundle -> remove the kit's code.
        # Returns @{ Success; ExitCode; Message; BundlePath }.
        param(
            [Parameter(Mandatory = $true)] [string]$KitUrl,
            [AllowEmptyString()] [string]$KitSha256,
            [Parameter(Mandatory = $true)] [hashtable]$Paths,
            [Parameter(Mandatory = $true)] [string]$BundleDirectory
        )
        if ($KitSha256 -notmatch '^[0-9a-fA-F]{64}$') {
            $message = 'No release checksum is pinned in launch.ps1; nothing was downloaded or run.'
            Write-Host $message -ForegroundColor Red
            return @{ Success = $false; ExitCode = $null; Message = $message; BundlePath = $null }
        }

        try {
            Write-Host "Downloading the kit..." -ForegroundColor Cyan
            try {
                New-Item -ItemType Directory -Path $Paths.Download -Force | Out-Null
                Invoke-WebRequest -Uri $KitUrl -OutFile $Paths.Zip -UseBasicParsing
            } catch {
                $lines = Get-DownloadFailureMessage -ErrorMessage $_.Exception.Message -Now (Get-Date)
                $lines | ForEach-Object { Write-Host $_ -ForegroundColor Yellow }
                return @{ Success = $false; ExitCode = $null; Message = ($lines -join ' '); BundlePath = $null }
            }

            $install = Install-KitPackage -ZipPath $Paths.Zip -ExpectedSha256 $KitSha256 -Destination $Paths.Kit
            if (-not $install.Success) {
                Write-Host $install.Message -ForegroundColor Red
                return @{ Success = $false; ExitCode = $null; Message = $install.Message; BundlePath = $null }
            }
            Write-Host "[OK] Checksum verified. Logs and reports: $($Paths.Data)" -ForegroundColor Green

            $started = Get-Date
            $exitCode = Start-Kit -ScriptPath $install.ScriptPath -DataDirectory $Paths.Data

            $bundle = New-LogBundle -DataDirectory $Paths.Data -Since $started -Destination $BundleDirectory -ComputerName $env:COMPUTERNAME -Now (Get-Date)
            Write-Host $bundle.Message -ForegroundColor $(if ($bundle.Success) { 'Green' } else { 'Yellow' })
            if ($bundle.Success) { Write-Host "Bring the log bundle back to the shop." -ForegroundColor Cyan }
            return @{ Success = $true; ExitCode = $exitCode; Message = "CSO-Moot-Kit exited with code $exitCode"; BundlePath = $bundle.Path }
        } finally {
            # Every way out after the download started, including a bad checksum or a failed extract
            if (-not (Remove-KitFiles -Paths $Paths)) {
                Write-Host "Could not remove all kit files from $($Paths.Root); delete kit\ and download\ by hand." -ForegroundColor Yellow
            }
        }
    }

    # --- main ---
    $ProgressPreference = 'SilentlyContinue'   # PS 5.1's progress bar slows downloads and Expand-Archive badly
    Enable-Tls12
    Write-Host "CSO-Moot-Kit web launch (v$KitVersion)" -ForegroundColor Cyan

    # Host settings are checked first, so a misconfigured launcher fails before any UAC prompt
    $kitUrl = Resolve-KitUrl -Template $KitUrlTemplate -Version $KitVersion
    if (-not $kitUrl) {
        Write-Host "launch.ps1 is misconfigured: `$KitUrlTemplate must be an https URL containing {version}. Nothing was run." -ForegroundColor Red
        return
    }
    if ($BootstrapUrl -notlike 'https://*') {
        Write-Host "launch.ps1 is misconfigured: `$BootstrapUrl must be an https URL. Nothing was run." -ForegroundColor Red
        return
    }

    if (-not (Test-IsAdmin)) {
        Write-Host "Administrator rights are needed. Asking Windows (UAC)..." -ForegroundColor Yellow
        try {
            Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList (Get-ElevatedRelaunchArguments -BootstrapUrl $BootstrapUrl) | Out-Null
            Write-Host "Continuing in the new administrator window." -ForegroundColor Cyan
        } catch {
            Write-Host "Elevation was cancelled. CSO-Moot-Kit was not started." -ForegroundColor Yellow
        }
        return
    }

    $paths = Get-LaunchPaths -BaseDirectory $env:ProgramData -Version $KitVersion
    $launch = Invoke-Launch -KitUrl $kitUrl -KitSha256 $KitSha256 -Paths $paths -BundleDirectory ([Environment]::GetFolderPath('Desktop'))
    Write-Host $launch.Message -ForegroundColor $(if ($launch.Success) { 'Cyan' } else { 'Yellow' })
}
