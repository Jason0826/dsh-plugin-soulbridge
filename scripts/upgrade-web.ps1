# @tool name: sbp-upgrade-web
# @tool desc: Upgrade the DSH install that serves dsh web
# @tool when: When a new DSH build must be installed on the serving machine
# @tool cmd: powershell -File scripts/upgrade-web.ps1 -Installer <exe>
# @tool kind: deploy
# Upgrade the DeepSeek Harness desktop install that also serves `dsh web`, then bring the
# host back and republish a verified launch URL.
#
# Why this is not `restart-web.ps1`: that script only replaces the host process. Upgrading
# replaces the install directory the host is running from -- web-host.cmd resolves
# DeepSeek Harness.exe inside it -- so the installer must not meet a live host. The order is
# the whole point: stop the watchdog chain, stop the host, back up, install, verify, start the
# same scheduled task that normally owns the host.
#
# The watchdog chain has three layers and all of them must be down before the installer runs:
#   DshWebHeartbeat (every 5 min) -> starts DshWebHost when the port is dead
#   DshWebHost -> web-host-hidden.vbs -> web-host-supervisor.ps1 -> web-host.cmd -> host
# Stopping only the host leaves the supervisor, which restarts it in 5 s -- mid-install.
#
# Rollback, because a failed upgrade leaves no GUI at all: the old install is mirrored to
# E:\DSH\upgrade\backup-<version> first, and restored when the new version does not report the
# expected version, does not accept the host flags web-host.cmd passes, or never serves a
# token URL. The plugin bundle entry is removed on rollback too -- the plugin requires
# >=0.2.2-rc.1, so an entry left behind would keep the old version from booting.
#
# Exit codes:
#   0  expected version installed, host up, URL verified and published
#   5  installer failed or did not finish
#   6  installed version is not the expected one (previous install restored)
#   7  no authenticating token URL appeared
#   8  another upgrade held the lock
param(
  [string]$Installer = 'E:\DSH\upgrade\deepseek-harness-0.2.2-rc.5-win-x64.exe',
  [string]$ExpectVersion = '0.2.2-rc.5',
  [int]$Port = 3080,
  [string]$Profile = 'web',
  [string]$PluginPackage = '@mars-sea/dsh-commandcode-provider',
  [string]$HostTask = 'DshWebHost',
  [string]$HeartbeatTask = 'DshWebHeartbeat',
  [string]$SelfTask = 'DshUpgradeOnce',
  [int]$InstallTimeoutSeconds = 900,
  [int]$WaitSeconds = 180,
  # Grace period before the host is stopped, so the turn that scheduled this upgrade can finish
  # printing its own reply while the GUI is still up.
  [int]$DelaySeconds = 0,
  # Only skips the bundle-list edit; the package itself is already in the profile.
  [switch]$SkipPluginEnable,
  [switch]$SkipBackup
)

$ErrorActionPreference = 'Continue'

$homeDir = Join-Path $env:USERPROFILE '.soulbridge'
New-Item -ItemType Directory -Force -Path $homeDir | Out-Null
$upgradeLog = Join-Path $homeDir 'upgrade-web.log'
$resultFile = Join-Path $homeDir 'upgrade-web-result.json'
$hostLog = Join-Path $homeDir 'web-host.log'
$urlFile = Join-Path $homeDir 'web-url.txt'
$shortcut = Join-Path $homeDir 'DSH-Web.url'
$lockFile = Join-Path $homeDir 'upgrade-web.lock'

$installDir = 'C:\Users\DELL\AppData\Local\Programs\DeepSeek Harness'
$exe = Join-Path $installDir 'DeepSeek Harness.exe'
$profileDir = Join-Path $env:USERPROFILE '.dsh\profiles\' | Join-Path -ChildPath $Profile

$steps = New-Object System.Collections.ArrayList

function Write-Log([string]$message) {
  $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'), $message
  try { Add-Content -Path $upgradeLog -Value $line -Encoding utf8 -ErrorAction Stop } catch { }
  Write-Host $line
}

function Add-Step([string]$name, [string]$status, [string]$detail = '') {
  $null = $steps.Add([pscustomobject]@{ step = $name; status = $status; detail = $detail })
  $script:result.steps = @($steps)
}

function Get-InstalledVersion {
  try { return (Get-Item $exe).VersionInfo.FileVersion } catch { return $null }
}

function Get-ListeningPids {
  $ids = @()
  foreach ($conn in @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) {
    if ($conn.OwningProcess -gt 0) { $ids += [int]$conn.OwningProcess }
  }
  return $ids | Sort-Object -Unique
}

# Every process that belongs to the host chain: the supervisor (which would restart a host we
# just killed), the cmd wrapper, the cli entry, and anything that matched the port.
function Get-ChainPids {
  $ids = @()
  $ids += @(Get-ListeningPids)
  foreach ($proc in @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)) {
    if (-not $proc.CommandLine) { continue }
    $cl = $proc.CommandLine
    if ($cl -match 'web-host-supervisor\.ps1' -or $cl -match 'web-host\.cmd' -or $cl -match "cli\.js.*--port\s+$Port") {
      $ids += [int]$proc.ProcessId
    }
  }
  return $ids | Sort-Object -Unique
}

function Stop-HostChain([int]$TimeoutSeconds = 25) {
  $null = schtasks /end /tn $HostTask 2>&1
  Start-Sleep -Seconds 2
  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  while ((Get-ChainPids).Count -gt 0 -and (Get-Date) -lt $deadline) {
    foreach ($chainPid in @(Get-ChainPids)) {
      Write-Log "killing chain pid $chainPid"
      Stop-Process -Id $chainPid -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 800
  }
  return @(Get-ChainPids).Count
}

function Test-TokenUrl([string]$candidate) {
  $ok = @(200, 302, 303)
  try {
    $request = [System.Net.HttpWebRequest]::Create($candidate)
    $request.AllowAutoRedirect = $false
    $request.Timeout = 8000
    $request.Method = 'GET'
    $response = $request.GetResponse()
    $status = [int]$response.StatusCode
    $response.Close()
    return ($ok -contains $status)
  } catch [System.Net.WebException] {
    if ($_.Exception.Response) { return ($ok -contains [int]$_.Exception.Response.StatusCode) }
    return $false
  } catch { return $false }
}

function Find-ServingUrl([int]$maxTries = 20) {
  $lines = @(Get-Content $hostLog -ErrorAction SilentlyContinue)
  $tries = 0
  for ($i = $lines.Count - 1; $i -ge 0; $i--) {
    if ($lines[$i] -match "dsh web: (http://127\.0\.0\.1:$Port/\?token=[A-Za-z0-9_\-]+)") {
      $candidate = $Matches[1].Trim()
      $tries++
      if (Test-TokenUrl $candidate) { return $candidate }
      if ($tries -ge $maxTries) { break }
    }
  }
  return $null
}

# The bundle list is what makes a plugin load; the dependency alone installs files nobody
# imports.
function Set-BundleEntry([string]$package, [bool]$present) {
  $pkgPath = Join-Path $profileDir 'package.json'
  if (-not (Test-Path $pkgPath)) { return "missing $pkgPath" }
  $json = [System.IO.File]::ReadAllText($pkgPath) | ConvertFrom-Json
  $bundles = @($json.dsh.profile.bundles)
  $listed = ($bundles -contains $package)
  if ($present -and -not $listed) {
    $json.dsh.profile.bundles = @($bundles + $package)
    [System.IO.File]::WriteAllText($pkgPath, ($json | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
    return 'added'
  }
  if (-not $present -and $listed) {
    $json.dsh.profile.bundles = @($bundles | Where-Object { $_ -ne $package })
    [System.IO.File]::WriteAllText($pkgPath, ($json | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
    return 'removed'
  }
  if ($present) { return 'already listed' }
  return 'not listed'
}

function Start-HostAndWait {
  $urlBefore = ''
  if (Test-Path $urlFile) { $urlBefore = (Get-Content $urlFile -Raw).Trim() }
  $null = schtasks /run /tn $HostTask 2>&1
  Write-Log "task $HostTask started"
  for ($waited = 0; $waited -lt $WaitSeconds; $waited += 3) {
    Start-Sleep -Seconds 3
    if (Test-Path $urlFile) {
      $candidate = (Get-Content $urlFile -Raw).Trim()
      if ($candidate -and $candidate -ne $urlBefore -and (Test-TokenUrl $candidate)) { return $candidate }
    }
    $serving = Find-ServingUrl
    if ($serving) { return $serving }
  }
  return $null
}

function Restore-Backup([string]$source) {
  if (-not (Test-Path $source)) { return 'missing backup' }
  Write-Log "restoring $source -> $installDir"
  $null = robocopy $source $installDir /MIR /NFL /NDL /NJH /NJS /R:1 /W:1
  return "robocopy exit $LASTEXITCODE"
}

$script:result = [ordered]@{
  startedAt = (Get-Date -Format o)
  installer = $Installer
  expectVersion = $ExpectVersion
  versionBefore = $null
  versionAfter = $null
  url = $null
  ok = $false
  rolledBack = $false
  steps = @()
}

$lockHeld = $false
$heartbeatWasEnabled = $false
$heartbeatStateKnown = $false

try {
  try {
    $stream = [System.IO.File]::Open($lockFile, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes("$PID $(Get-Date -Format o)")
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Close()
    $lockHeld = $true
  } catch {
    Write-Log 'BUSY - another upgrade holds the lock'
    Add-Step 'lock' 'busy'
    exit 8
  }

  $script:result.versionBefore = Get-InstalledVersion
  Write-Log "upgrade: start (installed $($result.versionBefore), target $ExpectVersion)"
  Add-Step 'versionBefore' 'ok' $result.versionBefore

  if ($DelaySeconds -gt 0) {
    Write-Log "waiting ${DelaySeconds}s before touching the host"
    Start-Sleep -Seconds $DelaySeconds
  }

  if (-not (Test-Path $Installer)) {
    Write-Log "installer missing: $Installer"
    Add-Step 'installer' 'missing' $Installer
    exit 5
  }
  $installerSize = (Get-Item $Installer).Length
  $expectedSize = 299594368
  Write-Log "installer: $Installer ($([math]::Round($installerSize/1MB,1)) MB)"
  Add-Step 'installer' $(if ($installerSize -eq $expectedSize) { 'ok' } else { 'sizeMismatch' }) "$installerSize bytes"

  # 0. Mirror the current install before touching it. Everything below assumes a way back.
  $backupDir = Join-Path 'E:\DSH\upgrade' ("backup-" + $result.versionBefore)
  if ($SkipBackup) {
    Write-Log 'backup: skipped by request'
    Add-Step 'backup' 'skipped'
  } elseif (Test-Path (Join-Path $backupDir 'DeepSeek Harness.exe')) {
    Write-Log "backup: reusing $backupDir"
    Add-Step 'backup' 'reused' $backupDir
  } else {
    $backupStart = Get-Date
    $null = robocopy $installDir $backupDir /MIR /NFL /NDL /NJH /NJS /R:1 /W:1
    $backupCode = $LASTEXITCODE
    $backupOk = Test-Path (Join-Path $backupDir 'DeepSeek Harness.exe')
    Write-Log "backup: $backupDir (robocopy $backupCode, $([int]((Get-Date)-$backupStart).TotalSeconds)s, ok=$backupOk)"
    Add-Step 'backup' $(if ($backupOk) { 'ok' } else { 'failed' }) $backupDir
    if (-not $backupOk) {
      Write-Log 'backup FAILED - refusing to upgrade without a way back'
      exit 5
    }
  }

  # 1. Heartbeat off first: it exists to restart the host exactly when the port is dead, which
  #    is the whole window this script needs the port to stay dead.
  # Read the state through the cmdlet, not `schtasks /query`: that output is localized (this
  # machine answers "状态: 就绪" when the console code page is not English), so the first run's
  # "Ready|Running" match silently failed, the script believed the heartbeat had never been
  # enabled, and left it Disabled after a successful upgrade (2026-11-28).
  $heartbeatWasEnabled = $true
  try {
    $state = (Get-ScheduledTask -TaskName $HeartbeatTask -ErrorAction Stop).State
    $heartbeatWasEnabled = ($state -ne 'Disabled')
    $heartbeatStateKnown = $true
  } catch {
    Write-Log "heartbeat: could not read its state ($($_.Exception.Message)); assuming enabled"
  }
  $null = schtasks /change /tn $HeartbeatTask /disable 2>&1
  Write-Log "heartbeat: disabled (was enabled: $heartbeatWasEnabled)"
  Add-Step 'heartbeat' 'disabled' "wasEnabled=$heartbeatWasEnabled"

  # 2. Stop the owner task, then the supervisor, then the host.
  $leftover = Stop-HostChain
  Write-Log "chain stopped; leftover pids: $leftover"
  Add-Step 'stopHost' $(if ($leftover -eq 0) { 'ok' } else { 'warn' }) "leftover $leftover"

  # 3. Install.
  Write-Log 'installer: running /S'
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $proc = Start-Process -FilePath $Installer -ArgumentList '/S' -PassThru -WindowStyle Hidden
  $exited = $proc.WaitForExit($InstallTimeoutSeconds * 1000)
  if (-not $exited) {
    Write-Log "installer: no exit within ${InstallTimeoutSeconds}s, killing"
    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    Add-Step 'install' 'timeout' $InstallTimeoutSeconds
    exit 5
  }
  $sw.Stop()
  $code = $proc.ExitCode
  Write-Log "installer: exit $code after $([int]$sw.Elapsed.TotalSeconds)s"
  Add-Step 'install' $(if ($code -eq 0) { 'ok' } else { 'failed' }) "exit $code"

  # 4. Verify. A silent installer that exits 0 but replaced nothing is the failure mode this
  #    check exists for; the version string is the only authority.
  for ($i = 0; $i -lt 30; $i++) {
    $script:result.versionAfter = Get-InstalledVersion
    if ($result.versionAfter -eq $ExpectVersion) { break }
    Start-Sleep -Seconds 2
  }
  Write-Log "version after install: $($result.versionAfter)"
  Add-Step 'versionAfter' $(if ($result.versionAfter -eq $ExpectVersion) { 'ok' } else { 'mismatch' }) $result.versionAfter

  $needRollback = ($result.versionAfter -ne $ExpectVersion) -or ($code -ne 0)

  # 5. The CLI must exist where web-host.cmd expects it. `dsh web --help` is deliberately not
  #    used as a flag probe: measured 2026-11-28, it does not print help and exit, it mounts the
  #    app and hangs, which inside this script would look like a dead upgrade. If the new build
  #    stopped accepting `--host/--port/--no-open`, the host-ready check below catches it and
  #    the rollback runs.
  $dshCmd = Join-Path $installDir 'resources\runtime\cli\bin\dsh.cmd'
  if (-not $needRollback -and -not (Test-Path $dshCmd)) {
    Write-Log "cli missing after install: $dshCmd"
    Add-Step 'cli' 'missing' $dshCmd
    $needRollback = $true
  }

  if ($needRollback) {
    Write-Log 'ROLLBACK: the new install did not verify; restoring the previous one'
    Add-Step 'rollback' 'started' $backupDir
    $null = Stop-HostChain
    $restore = Restore-Backup $backupDir
    Write-Log "rollback: $restore"
    $script:result.rolledBack = $true
    $script:result.versionAfter = Get-InstalledVersion
    Add-Step 'rollback' 'done' "$restore -> $($result.versionAfter)"
    if (-not $SkipPluginEnable) {
      $detail = Set-BundleEntry $PluginPackage $false
      Write-Log "bundle entry for ${PluginPackage}: $detail (rolled back, plugin needs >=0.2.2-rc.1)"
      Add-Step 'pluginEnable' 'removed' $detail
    }
    $url = Start-HostAndWait
    if ($url) {
      $result.url = $url
      Add-Step 'host' 'ready' $url
    } else {
      Add-Step 'host' 'notReady'
    }
    exit 6
  }

  # 6. Only now is the plugin allowed into the bundle list.
  if (-not $SkipPluginEnable) {
    $detail = Set-BundleEntry $PluginPackage $true
    Write-Log "bundle entry for ${PluginPackage}: $detail"
    Add-Step 'pluginEnable' 'ok' $detail
  }

  # 7. Compose the profile without mounting it: a bad entry is caught here instead of as a
  #    dead port.
  $dump = & $dshCmd --profile $Profile --dump-config 2>&1 | Out-String
  $hasRow = $dump -match 'llm-commandcode'
  Write-Log "dump-config: commandcode row present = $hasRow"
  Add-Step 'dumpConfig' $(if ($hasRow) { 'ok' } else { 'missing' }) "row=$hasRow"

  # 8. Start the owner task again; the supervisor inside it starts the host and publishes the
  #    URL, this script only verifies what it published.
  $url = Start-HostAndWait
  if ($url) {
    Set-Content -Path $urlFile -Value $url -Encoding utf8
    @('[InternetShortcut]', "URL=$url") | Set-Content -Path $shortcut -Encoding ascii
    $result.url = $url
    Write-Log "READY: $url"
    Add-Step 'host' 'ready' $url
  } else {
    Write-Log 'NOT READY on the new version - rolling back to keep the GUI reachable'
    Add-Step 'host' 'notReady'
    $null = Stop-HostChain
    $restore = Restore-Backup $backupDir
    $script:result.rolledBack = $true
    $script:result.versionAfter = Get-InstalledVersion
    Add-Step 'rollback' 'done' "$restore -> $($result.versionAfter)"
    if (-not $SkipPluginEnable) {
      $detail = Set-BundleEntry $PluginPackage $false
      Write-Log "bundle entry for ${PluginPackage}: $detail"
      Add-Step 'pluginEnable' 'removed' $detail
    }
    $url = Start-HostAndWait
    if ($url) {
      $result.url = $url
      Write-Log "READY (previous version): $url"
      Add-Step 'host' 'readyAfterRollback' $url
    }
    exit 7
  }

  $script:result.ok = $true
  exit 0
}
finally {
  # The heartbeat is the only thing that brings the host back after a crash; leaving it off
  # would turn one failed upgrade into a permanently dead GUI. Enable it whenever it was
  # enabled before -- and, defensively, whenever the state could not be read at all.
  $restoreHeartbeat = $heartbeatWasEnabled -or (-not $heartbeatStateKnown)
  if ($restoreHeartbeat) {
    $null = schtasks /change /tn $HeartbeatTask /enable 2>&1
    $finalState = 'unknown'
    try { $finalState = (Get-ScheduledTask -TaskName $HeartbeatTask -ErrorAction Stop).State } catch { }
    Write-Log "heartbeat: re-enabled (state now $finalState)"
  }
  if ($lockHeld) { Remove-Item $lockFile -Force -ErrorAction SilentlyContinue }
  $script:result.finishedAt = (Get-Date -Format o)
  $script:result.steps = @($steps)
  try { $script:result | ConvertTo-Json -Depth 6 | Set-Content $resultFile -Encoding utf8 } catch { }
  Write-Log 'upgrade: done'
  # One-shot task: it has done its job whether or not it succeeded, and a leftover task that
  # upgrades again on the next logon would be a trap.
  if ($SelfTask) { $null = schtasks /delete /tn $SelfTask /f 2>&1 }
}
