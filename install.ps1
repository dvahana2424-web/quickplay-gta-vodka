<#
    GTA VI -> VODKA launcher setup for an installed QuickPlay library.
    Does not modify the Hammer Decky downgrade installer.

    Usage (Windows PowerShell):
        irm https://raw.githubusercontent.com/dvahana2424-web/quickplay-gta-vodka/main/install.ps1 | iex
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference     = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$InstallUrl  = 'https://raw.githubusercontent.com/dvahana2424-web/quickplay-gta-vodka/main/install.ps1'
$InstallerUa = 'QuickPlayVodkaSetup/1.2'
$Repo        = 'skuza-oss/vodka'
$PrimaryRepo = 'https://git.vodka.build/skuza/vodka'
# Old gtahub path skuza/vodka is gone; releases mirrored here (vodka.build Gitea mirror).
$MirrorRepo  = 'https://git.gtahub.st/github/git.vodka.build--skuza--vodka'
$MirrorApi   = 'https://git.gtahub.st/api/v1/repos/github/git.vodka.build--skuza--vodka/releases?limit=15'
$MirrorReleasesPage = 'https://git.gtahub.st/github/git.vodka.build--skuza--vodka/releases'
# Pinned fallback when release APIs are unreachable (match SHA256SUMS on mirror).
$FallbackTag = 'v0.9.2'
$FallbackSha = '8661734d7297ecf32f295c882f81f193d0ed5b208aa2a840608133d46a92fb3c'
$GameExeName = 'game_scarlett_master.exe'

$work = $null
$failed = $false

function Write-Step([string]$message) {
    Write-Host $message -ForegroundColor Cyan
}

function Test-UnderPath([string]$child, [string]$parent) {
    if ([string]::IsNullOrWhiteSpace($child) -or [string]::IsNullOrWhiteSpace($parent)) { return $false }
    $c = [IO.Path]::GetFullPath($child).TrimEnd('\')
    $p = [IO.Path]::GetFullPath($parent).TrimEnd('\')
    if ($c.Equals($p, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $c.StartsWith($p + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Add-QuickPlayRoot([System.Collections.Generic.List[string]]$list, [string]$path) {
    if ([string]::IsNullOrWhiteSpace($path)) { return }
    $full = $path.Trim().Trim('"').TrimEnd('\')
    if (-not (Test-Path -LiteralPath (Join-Path $full 'QuickPlay.exe'))) { return }
    try { $full = [IO.Path]::GetFullPath($full) } catch { return }
    if (-not $list.Contains($full)) { [void]$list.Add($full) }
}

function Get-LnkTarget([string]$lnkPath) {
    try {
        $shell = New-Object -ComObject WScript.Shell
        return $shell.CreateShortcut($lnkPath).TargetPath
    } catch {
        return $null
    }
}

function Find-QuickPlayRoots {
    $roots = New-Object 'System.Collections.Generic.List[string]'
    foreach ($dir in @(
            'C:\Program Files (x86)\QuickPlay',
            'C:\Program Files\QuickPlay'
        )) {
        Add-QuickPlayRoot $roots $dir
    }

    $regRoots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($regRoot in $regRoots) {
        foreach ($item in @(Get-ItemProperty $regRoot -ErrorAction SilentlyContinue)) {
            if ($item.DisplayName -notmatch '^QuickPlay(\s|$)') { continue }
            Add-QuickPlayRoot $roots $item.InstallLocation
            if ($item.DisplayIcon) {
                Add-QuickPlayRoot $roots (Split-Path -Parent ($item.DisplayIcon -replace ',.*$', ''))
            }
            if ($item.UninstallString -match 'File\s+"([^"]+)"') {
                Add-QuickPlayRoot $roots (Split-Path -Parent $Matches[1])
            }
        }
    }

    foreach ($proc in @(Get-Process -Name 'QuickPlay' -ErrorAction SilentlyContinue)) {
        try { Add-QuickPlayRoot $roots (Split-Path -Parent $proc.Path) } catch {}
    }

    $lnkDirs = @(
        [Environment]::GetFolderPath('Desktop'),
        (Join-Path $env:USERPROFILE 'Desktop'),
        (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
        (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'),
        (Join-Path $env:PUBLIC 'Desktop')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique

    foreach ($dir in $lnkDirs) {
        foreach ($lnk in @(Get-ChildItem -LiteralPath $dir -Filter 'QuickPlay.lnk' -Recurse -ErrorAction SilentlyContinue)) {
            $target = Get-LnkTarget $lnk.FullName
            if ($target) { Add-QuickPlayRoot $roots (Split-Path -Parent $target) }
        }
    }

    return $roots
}

function Test-GtaName([string]$name) {
    if ([string]::IsNullOrWhiteSpace($name)) { return $false }
    $text = [Net.WebUtility]::HtmlDecode($name).Trim()
    if ($text -match 'Grand\s+Theft\s+Auto\s*(VI|6)\b') { return $true }
    if ($text -match '(^|[^A-Za-z0-9])GTA\s*(VI|6)\b') { return $true }
    return $false
}

function Find-ScarlettExe([string]$root) {
    if ([string]::IsNullOrWhiteSpace($root) -or -not (Test-Path -LiteralPath $root)) { return $null }
    $direct = Join-Path $root $GameExeName
    if (Test-Path -LiteralPath $direct) { return (Get-Item -LiteralPath $direct) }
    return Get-ChildItem -LiteralPath $root -Filter $GameExeName -File -Recurse -ErrorAction SilentlyContinue |
        Sort-Object { $_.FullName.Length } |
        Select-Object -First 1
}

function Read-JsonFile([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $raw = [IO.File]::ReadAllText($path)
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return $raw | ConvertFrom-Json
}

function Get-DownloadDir([string]$qpRoot) {
    $settings = Read-JsonFile (Join-Path $qpRoot 'settings.json')
    if (-not $settings -or [string]::IsNullOrWhiteSpace($settings.download_dir)) { return $null }
    try {
        $full = [IO.Path]::GetFullPath([string]$settings.download_dir)
    } catch {
        return $null
    }
    if (Test-Path -LiteralPath $full) { return $full }
    return $null
}

function Find-GtaInstall([string]$qpRoot) {
    $libraryPath = Join-Path $qpRoot 'library.json'
    $library = Read-JsonFile $libraryPath
    $downloadDir = Get-DownloadDir $qpRoot
    $entry = $null
    $games = @()
    if ($library -and $library.games) { $games = @($library.games) }

    foreach ($game in $games) {
        if (Test-GtaName ([string]$game.title)) {
            $entry = $game
            break
        }
    }

    $searchRoots = New-Object 'System.Collections.Generic.List[string]'
    if ($entry) {
        if ($entry.exe_path -and ([IO.Path]::GetFileName([string]$entry.exe_path) -eq $GameExeName) -and (Test-Path -LiteralPath ([string]$entry.exe_path))) {
            return [pscustomobject]@{
                Title      = [string]$entry.title
                InstallDir = [string]$entry.install_dir
                Exe        = Get-Item -LiteralPath ([string]$entry.exe_path)
                Library    = $libraryPath
            }
        }
        if ($entry.install_dir) { [void]$searchRoots.Add([string]$entry.install_dir) }
    }

    if ($downloadDir) {
        foreach ($dir in @(Get-ChildItem -LiteralPath $downloadDir -Directory -ErrorAction SilentlyContinue)) {
            if (Test-GtaName $dir.Name) { [void]$searchRoots.Add($dir.FullName) }
        }
        if ($searchRoots.Count -eq 0) { [void]$searchRoots.Add($downloadDir) }
    }

    foreach ($root in $searchRoots) {
        $exe = Find-ScarlettExe $root
        if ($exe) {
            $title = 'Grand Theft Auto VI'
            if ($entry -and $entry.title) { $title = [string]$entry.title }
            $installDir = $root
            if ($entry -and $entry.install_dir -and (Test-UnderPath $exe.FullName ([string]$entry.install_dir))) {
                $installDir = [string]$entry.install_dir
            }
            return [pscustomobject]@{
                Title      = $title
                InstallDir = $installDir
                Exe        = $exe
                Library    = $libraryPath
            }
        }
    }

    return [pscustomobject]@{
        Title      = $(if ($entry) { [string]$entry.title } else { 'Grand Theft Auto VI' })
        InstallDir = $(if ($entry) { [string]$entry.install_dir } else { '' })
        Exe        = $null
        Library    = $libraryPath
        Download   = $downloadDir
    }
}

function Get-VodkaDir {
    # Per-user folder. Program Files blocks the launcher window (WebView2 0x8000FFFF).
    return (Join-Path $env:LOCALAPPDATA 'QuickPlay\VODKA')
}

function Test-WritableDirectory([string]$dir) {
    try {
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $probe = Join-Path $dir ('.vodka_write_' + [Guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($probe, 'ok')
        Remove-Item -LiteralPath $probe -Force
        return $true
    } catch {
        return $false
    }
}

function Get-VodkaAssetUrls([string]$tag, [string]$fileName) {
    $encTag = [Uri]::EscapeDataString($tag)
    $encFile = [Uri]::EscapeDataString($fileName)
    @(
        "$MirrorRepo/releases/download/$encTag/$encFile",
        "https://git.gtahub.st/AlphaJack/vodka_backup/releases/download/$encTag/$encFile",
        "$PrimaryRepo/releases/download/$encTag/$encFile",
        "https://github.com/$Repo/releases/download/$encTag/$encFile"
    ) | Select-Object -Unique
}

function Save-UrlCurl([string]$url, [string]$dest) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & curl.exe -fL --retry 3 --retry-delay 2 -A $InstallerUa -o $dest $url 2>&1 | Out-Null
    } finally {
        $ErrorActionPreference = $prev
    }
    return ($LASTEXITCODE -eq 0)
}

function Save-UrlIwr([string]$url, [string]$dest) {
    try {
        Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing -UserAgent $InstallerUa
        return $true
    } catch {
        return $false
    }
}

function Save-UrlFromList([string[]]$urls, [string]$dest) {
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force }
    $lastCode = 0
    foreach ($url in $urls) {
        Write-Host "  try $url" -ForegroundColor DarkGray
        if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
            if (Save-UrlCurl $url $dest) { return }
            $lastCode = $LASTEXITCODE
        }
        if (Save-UrlIwr $url $dest) { return }
    }
    $mirror = (Get-VodkaAssetUrls $FallbackTag 'vodka-win64.zip')[1]
    $hint = @(
        'GitHub is often blocked (HTTP 451). Use the official mirrors:'
        "  $mirror"
        "  $MirrorReleasesPage/tag/$FallbackTag"
    ) -join "`n"
    throw "Download failed (curl exit $lastCode).`n$hint"
}

function New-VodkaReleaseObject([string]$tag) {
    return [pscustomobject]@{
        Tag     = $tag
        ZipUrls = @(Get-VodkaAssetUrls $tag 'vodka-win64.zip')
        SumUrls = @(Get-VodkaAssetUrls $tag 'SHA256SUMS.txt')
    }
}

function Get-VodkaReleaseFromGtahub {
    $headers = @{ 'User-Agent' = $InstallerUa }
    $releases = Invoke-RestMethod -Uri $MirrorApi -Headers $headers
    foreach ($release in @($releases)) {
        if ($release.draft -or $release.prerelease) { continue }
        $zip = @($release.assets) | Where-Object { $_.name -eq 'vodka-win64.zip' } | Select-Object -First 1
        if (-not $zip -or [string]::IsNullOrWhiteSpace($release.tag_name)) { continue }
        $tag = [string]$release.tag_name
        Write-Host "  Latest on mirror: $tag" -ForegroundColor DarkGray
        $obj = New-VodkaReleaseObject $tag
        $sums = @($release.assets) | Where-Object { $_.name -eq 'SHA256SUMS.txt' } | Select-Object -First 1
        if ($sums -and $sums.browser_download_url) {
            $obj.SumUrls = @(
                [string]$sums.browser_download_url
                $obj.SumUrls
            ) | Select-Object -Unique
        }
        if ($zip.browser_download_url) {
            $obj.ZipUrls = @(
                [string]$zip.browser_download_url
                $obj.ZipUrls
            ) | Select-Object -Unique
        }
        return $obj
    }
    throw 'No stable VODKA release found on the gtahub mirror.'
}

function Get-VodkaRelease {
    try {
        return Get-VodkaReleaseFromGtahub
    } catch {
        Write-Host "  Could not read gtahub releases ($($_.Exception.Message))." -ForegroundColor Yellow
    }
    try {
        $headers = @{
            'User-Agent' = $InstallerUa
            'Accept'     = 'application/vnd.github+json'
        }
        $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers $headers
        $zip = @($release.assets) | Where-Object { $_.name -eq 'vodka-win64.zip' } | Select-Object -First 1
        if ($release.tag_name -and $zip.browser_download_url) {
            $tag = [string]$release.tag_name
            Write-Host "  Latest on GitHub: $tag" -ForegroundColor DarkGray
            $obj = New-VodkaReleaseObject $tag
            $obj.ZipUrls = @([string]$zip.browser_download_url) + @($obj.ZipUrls) | Select-Object -Unique
            return $obj
        }
    } catch {
        Write-Host "  Could not read GitHub latest ($($_.Exception.Message))." -ForegroundColor Yellow
    }
    Write-Host "  Using pinned fallback $FallbackTag." -ForegroundColor Yellow
    return (New-VodkaReleaseObject $FallbackTag)
}

function Get-ExpectedHash([string]$tag, [string[]]$sumUrls, [string]$workDir) {
    if (-not $sumUrls -or $sumUrls.Count -eq 0) {
        if ($tag -eq $FallbackTag) { return $FallbackSha }
        throw "No SHA256SUMS.txt URLs for VODKA $tag."
    }
    $sumFile = Join-Path $workDir 'SHA256SUMS.txt'
    try {
        Save-UrlFromList $sumUrls $sumFile
    } catch {
        if ($tag -eq $FallbackTag) { return $FallbackSha }
        throw
    }
    $line = @(Get-Content -LiteralPath $sumFile) | Where-Object { $_ -match 'vodka-win64\.zip' } | Select-Object -First 1
    if ($line -match '([a-fA-F0-9]{64})') { return $Matches[1].ToLowerInvariant() }
    throw "SHA256SUMS.txt for $tag does not list vodka-win64.zip."
}

function Expand-VodkaZip([string]$zipPath, [string]$destDir) {
    $stage = Join-Path $work 'extract'
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    Expand-Archive -LiteralPath $zipPath -DestinationPath $stage -Force
    $launchers = @(Get-ChildItem -LiteralPath $stage -Filter 'vodka-launcher.exe' -File -Recurse -ErrorAction SilentlyContinue)
    $source = $null
    foreach ($launcher in $launchers) {
        if (Test-Path -LiteralPath (Join-Path $launcher.DirectoryName 'vodka.exe')) {
            $source = $launcher.DirectoryName
            break
        }
    }
    if (-not $source) { throw 'The VODKA archive does not contain vodka-launcher.exe and vodka.exe.' }

    if (-not (Test-Path -LiteralPath $destDir)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    }
    # Keep an existing data\ and cache\ so a re-run does not wipe saves or shaders.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & robocopy.exe $source $destDir /E /NFL /NDL /NJH /NJS /nc /ns /np /R:2 /W:1 | Out-Null
    } finally {
        $ErrorActionPreference = $prev
    }
    if ($LASTEXITCODE -ge 8) { throw "Could not copy VODKA into $destDir (robocopy exit $LASTEXITCODE)." }

    $core = Join-Path $destDir 'vodka.exe'
    $launcherExe = Join-Path $destDir 'vodka-launcher.exe'
    if (-not (Test-Path -LiteralPath $core) -or -not (Test-Path -LiteralPath $launcherExe)) {
        throw 'VODKA did not land in the library folder.'
    }
    return [pscustomobject]@{ Core = $core; Launcher = $launcherExe }
}

function Find-WorkingVodka {
    $candidates = @(
        (Join-Path ([Environment]::GetFolderPath('Desktop')) 'vodka'),
        (Join-Path $env:USERPROFILE 'Desktop\vodka'),
        (Join-Path $env:PUBLIC 'Desktop\vodka'),
        'C:\Program Files (x86)\QuickPlay\VODKA',
        'C:\Program Files\QuickPlay\VODKA'
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique

    foreach ($dir in $candidates) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        $full = [IO.Path]::GetFullPath($dir)
        $launcher = Join-Path $full 'vodka-launcher.exe'
        $core = Join-Path $full 'vodka.exe'
        if ((Test-Path -LiteralPath $launcher) -and (Test-Path -LiteralPath $core)) {
            return $full
        }
    }
    return $null
}

function Copy-WorkingVodka([string]$source, [string]$destDir) {
    if (-not (Test-Path -LiteralPath $destDir)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & robocopy.exe $source $destDir /E /NFL /NDL /NJH /NJS /nc /ns /np /R:2 /W:1 `
            /XD 'cheat gta' webview EBWebView `
            /XF '*.zip' '*.log' 'vodka-portable.txt' 'launcher-config.json' 'launcher-window.json' '.vodka-install.lock' |
            Out-Null
    } finally {
        $ErrorActionPreference = $prev
    }
    if ($LASTEXITCODE -ge 8) {
        throw "Could not copy the working VODKA into $destDir (robocopy exit $LASTEXITCODE)."
    }
    foreach ($name in @('vodka-portable.txt', 'launcher-config.json', 'launcher-window.json')) {
        $path = Join-Path $destDir $name
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
    $core = Join-Path $destDir 'vodka.exe'
    $launcherExe = Join-Path $destDir 'vodka-launcher.exe'
    if (-not (Test-Path -LiteralPath $core) -or -not (Test-Path -LiteralPath $launcherExe)) {
        throw 'The working VODKA copy is missing vodka.exe or vodka-launcher.exe.'
    }
    return [pscustomobject]@{ Core = $core; Launcher = $launcherExe }
}

function Write-VodkaConfig([string]$destDir, [string]$gameDir, [string]$core, [string]$dataDir, [string]$cacheDir) {
    # Keep launcher settings in AppData. A portable config inside Program Files
    # makes WebView2 fail with 0x8000FFFF (catastrophic failure).
    $configDir = Join-Path $env:APPDATA 'app.skuza.vodka'
    if (-not (Test-Path -LiteralPath $configDir)) {
        New-Item -ItemType Directory -Path $configDir -Force | Out-Null
    }
    $configPath = Join-Path $configDir 'launcher-config.json'
    $cfg = $null
    if (Test-Path -LiteralPath $configPath) {
        try { $cfg = Read-JsonFile $configPath } catch { $cfg = $null }
    }
    if (-not $cfg) { $cfg = [pscustomobject]@{} }
    if (-not ($cfg.PSObject.Properties.Name -contains 'paths') -or -not $cfg.paths) {
        $cfg | Add-Member -NotePropertyName 'paths' -NotePropertyValue ([pscustomobject]@{}) -Force
    }
    $existingData = ''
    $existingCache = ''
    if ($cfg.paths.PSObject.Properties.Name -contains 'dataDir') { $existingData = [string]$cfg.paths.dataDir }
    if ($cfg.paths.PSObject.Properties.Name -contains 'cacheDir') { $existingCache = [string]$cfg.paths.cacheDir }
    if (-not [string]::IsNullOrWhiteSpace($existingData)) { $dataDir = $existingData }
    if (-not [string]::IsNullOrWhiteSpace($existingCache)) { $cacheDir = $existingCache }
    $values = @{
        gameDir  = $gameDir
        larpExe  = $core
        dataDir  = $dataDir
        cacheDir = $cacheDir
    }
    foreach ($key in $values.Keys) {
        if ($cfg.paths.PSObject.Properties.Name -contains $key) {
            $cfg.paths.$key = $values[$key]
        } else {
            $cfg.paths | Add-Member -NotePropertyName $key -NotePropertyValue $values[$key]
        }
    }
    $json = ($cfg | ConvertTo-Json -Depth 30).Trim() + "`n"
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [IO.File]::WriteAllText($configPath, $json, $utf8)
    $portable = Join-Path $destDir 'vodka-portable.txt'
    if (Test-Path -LiteralPath $portable) { Remove-Item -LiteralPath $portable -Force }
}

function Set-QuickPlayGtaExe([string]$qpRoot, [string]$vodkaExe) {
    $libraryPath = Join-Path $qpRoot 'library.json'
    if (-not (Test-Path -LiteralPath $libraryPath)) {
        Write-Host '  library.json was not found, so the Play button was left as it is.' -ForegroundColor Yellow
        return
    }
    $text = [IO.File]::ReadAllText($libraryPath)
    $titleRx = [regex]'"title"\s*:\s*"(?<title>(?:\\.|[^"\\])*)"'
    $exeRx = [regex]'"exe_path"\s*:\s*"(?:\\.|[^"\\])*"'
    $vodkaJson = ($vodkaExe | ConvertTo-Json).Trim()
    $replacement = '"exe_path": ' + $vodkaJson
    foreach ($titleMatch in $titleRx.Matches($text)) {
        $title = [regex]::Unescape($titleMatch.Groups['title'].Value)
        if (-not (Test-GtaName $title)) { continue }
        $start = $titleMatch.Index
        $next = $text.IndexOf('"title"', $start + $titleMatch.Length)
        $regionEnd = if ($next -lt 0) { $text.Length } else { $next }
        $exeMatch = $exeRx.Match($text, $start, $regionEnd - $start)
        if (-not $exeMatch.Success) { continue }
        $text = $text.Remove($exeMatch.Index, $exeMatch.Length).Insert($exeMatch.Index, $replacement)
        $utf8 = New-Object System.Text.UTF8Encoding $false
        try {
            [IO.File]::WriteAllText($libraryPath, $text, $utf8)
        } catch {
            Write-Host "  Could not update the QuickPlay Play button ($($_.Exception.Message))." -ForegroundColor Yellow
            return
        }
        Write-Host "  QuickPlay Play: $vodkaExe" -ForegroundColor Green
        return
    }
    Write-Host '  Grand Theft Auto VI was not in library.json, so the Play button was left as it is.' -ForegroundColor Yellow
}

function Get-WritableDesktop {
    $candidates = @(
        [Environment]::GetFolderPath('Desktop'),
        (Join-Path $env:USERPROFILE 'Desktop'),
        [Environment]::GetFolderPath('CommonDesktopDirectory'),
        (Join-Path $env:PUBLIC 'Desktop')
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique

    foreach ($dir in $candidates) {
        try {
            if (-not (Test-Path -LiteralPath $dir)) {
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
            }
            $probe = Join-Path $dir ('.gta_write_' + [Guid]::NewGuid().ToString('N'))
            [IO.File]::WriteAllText($probe, 'ok')
            Remove-Item -LiteralPath $probe -Force
            return $dir
        } catch {
            continue
        }
    }
    return $null
}

function New-GtaShortcut([string]$launcher, [string]$workDir, [string]$iconSource) {
    $desktop = Get-WritableDesktop
    if (-not $desktop) { throw 'No writable Desktop folder found.' }
    $lnk = Join-Path $desktop 'GTA VI.lnk'
    $shell = New-Object -ComObject WScript.Shell
    $sc = $shell.CreateShortcut($lnk)
    $sc.TargetPath = $launcher
    $sc.Arguments = ''
    $sc.WorkingDirectory = $workDir
    $sc.WindowStyle = 1
    $sc.Description = 'GTA VI'
    if ($iconSource -match '\.ico$') {
        $sc.IconLocation = $iconSource
    } else {
        $sc.IconLocation = "$iconSource,0"
    }
    $sc.Save()
    return $lnk
}

try {
    Write-Host ''
    Write-Host '==============================================' -ForegroundColor Cyan
    Write-Host '  GTA VI  -  VODKA launcher setup' -ForegroundColor Cyan
    Write-Host '==============================================' -ForegroundColor Cyan

    Write-Step 'Checking QuickPlay...'
    $qpRoots = @(Find-QuickPlayRoots)
    if ($qpRoots.Count -eq 0) {
        throw 'QuickPlay is not installed. Install QuickPlay first, then run this again.'
    }

    $chosen = $null
    $lastMiss = $null
    foreach ($qpRoot in $qpRoots) {
        Write-Host "  Found QuickPlay: $qpRoot" -ForegroundColor DarkGray
        $hit = Find-GtaInstall $qpRoot
        if ($hit.Exe) {
            $chosen = [pscustomobject]@{ Root = $qpRoot; Game = $hit }
            break
        }
        $lastMiss = $hit
    }
    if (-not $chosen) {
        $where = $lastMiss.Library
        if ($lastMiss.InstallDir) {
            throw "QuickPlay is installed, but $GameExeName was not found under '$($lastMiss.InstallDir)'."
        }
        throw "QuickPlay is installed, but Grand Theft Auto VI is not in the library ($where)."
    }

    $qpRoot = $chosen.Root
    $gameDir = [IO.Path]::GetFullPath($chosen.Game.Exe.DirectoryName)
    $installDir = $chosen.Game.InstallDir
    if ([string]::IsNullOrWhiteSpace($installDir)) { $installDir = $gameDir }
    Write-Host "  Game folder: $gameDir" -ForegroundColor Green

    $vodkaDir = Get-VodkaDir
    Write-Step 'Installing VODKA into a normal user folder...'
    Write-Host "  $vodkaDir" -ForegroundColor DarkGray
    if (-not (Test-WritableDirectory (Split-Path -Parent $vodkaDir))) {
        throw "Cannot create $vodkaDir"
    }
    if (-not (Test-WritableDirectory $vodkaDir)) {
        throw "Cannot create $vodkaDir"
    }

    $already = (Test-Path -LiteralPath (Join-Path $vodkaDir 'vodka-launcher.exe')) -and
               (Test-Path -LiteralPath (Join-Path $vodkaDir 'vodka.exe'))
    $localVodka = Find-WorkingVodka
    if ($already) {
        Write-Host '  VODKA is already in the user folder.' -ForegroundColor DarkGray
        $bins = [pscustomobject]@{
            Core     = (Join-Path $vodkaDir 'vodka.exe')
            Launcher = (Join-Path $vodkaDir 'vodka-launcher.exe')
        }
    } elseif ($localVodka -and -not (Test-UnderPath $vodkaDir $localVodka) -and -not (Test-UnderPath $localVodka $vodkaDir)) {
        Write-Step 'Using the working VODKA already on this PC...'
        Write-Host "  $localVodka" -ForegroundColor DarkGray
        $bins = Copy-WorkingVodka $localVodka $vodkaDir
    } else {
        $work = Join-Path $env:TEMP ('vodka_setup_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $work -Force | Out-Null

        $release = Get-VodkaRelease
        Write-Step "Downloading VODKA $($release.Tag)..."
        $zipPath = Join-Path $work 'vodka-win64.zip'
        Save-UrlFromList @($release.ZipUrls) $zipPath
        $zipInfo = Get-Item -LiteralPath $zipPath
        if ($zipInfo.Length -lt 5MB) { throw 'The VODKA download is too small to be the real archive.' }
        $header = New-Object byte[] 2
        $stream = [IO.File]::OpenRead($zipPath)
        try { [void]$stream.Read($header, 0, 2) } finally { $stream.Close() }
        if ($header[0] -ne 0x50 -or $header[1] -ne 0x4B) { throw 'The VODKA download is not a zip file.' }

        $expected = Get-ExpectedHash $release.Tag @($release.SumUrls) $work
        $actual = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected.ToLowerInvariant()) {
            throw "VODKA zip hash does not match the published checksum.`nExpected $expected`nGot      $actual"
        }
        Write-Host '  Checksum OK' -ForegroundColor Green

        Write-Step 'Extracting VODKA...'
        $bins = Expand-VodkaZip $zipPath $vodkaDir
        $portable = Join-Path $vodkaDir 'vodka-portable.txt'
        if (Test-Path -LiteralPath $portable) { Remove-Item -LiteralPath $portable -Force }
        $besideConfig = Join-Path $vodkaDir 'launcher-config.json'
        if (Test-Path -LiteralPath $besideConfig) { Remove-Item -LiteralPath $besideConfig -Force }
    }

    $appConfig = Join-Path $env:APPDATA 'app.skuza.vodka'
    $dataDir = Join-Path $appConfig 'data'
    $cacheDir = Join-Path $appConfig 'cache'
    foreach ($dir in @($dataDir, $cacheDir)) {
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }

    Write-Step 'Saving game folder, VODKA core, data, and shader cache...'
    Write-VodkaConfig $vodkaDir $gameDir $bins.Core $dataDir $cacheDir
    Write-Host "  Game folder   : $gameDir" -ForegroundColor DarkGray
    Write-Host "  VODKA core    : $($bins.Core)" -ForegroundColor DarkGray
    Write-Host "  Data          : $dataDir" -ForegroundColor DarkGray
    Write-Host "  Shader cache  : $cacheDir" -ForegroundColor DarkGray

    Write-Step 'Setting QuickPlay library Play to vodka.exe...'
    Set-QuickPlayGtaExe $qpRoot $bins.Core

    Write-Step 'Creating the GTA VI desktop shortcut...'
    $icon = $chosen.Game.Exe.FullName
    $ico = Get-ChildItem -LiteralPath $gameDir -Filter '*.ico' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match 'gta|vi|scarlett' } |
        Select-Object -First 1
    if ($ico) { $icon = $ico.FullName }
    $shortcut = New-GtaShortcut $bins.Launcher $vodkaDir $icon

    Write-Host ''
    Write-Host '==============================================' -ForegroundColor Green
    Write-Host '  GTA VI is ready to play' -ForegroundColor Green
    Write-Host "  VODKA    : $vodkaDir" -ForegroundColor Green
    Write-Host "  Shortcut : $shortcut" -ForegroundColor Green
    Write-Host '  Double-click GTA VI on the desktop.' -ForegroundColor Green
    Write-Host '==============================================' -ForegroundColor Green
}
catch {
    $failed = $true
    Write-Host ''
    Write-Host "Setup failed: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    if ($work -and (Test-Path -LiteralPath $work)) {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host 'Press any key to close...'
try { $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown') } catch {}
if ($failed) { return }
