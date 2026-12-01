# @tool name: sbp-cutover-web-host
# @tool desc: One-shot cutover: orphan web host -> supervised host
# @tool when: When the web host still runs from a deleted or moved install
# @tool cmd: powershell -File scripts/cutover-web-host.ps1 -Port 3080
# @tool kind: deploy
# One-shot cutover: replace the orphan host started from the deleted D: copy with the
# supervised host on E:, and drop Workspace records whose directory no longer exists.
#
# Why this is a scheduled task and not something a session runs: the web host is the parent
# of every tool process a session spawns, and the app puts its children in a job object. A
# script started from inside the host dies with it, halfway through -- which is exactly the
# state this script exists to get out of. Task Scheduler is independent of that job object.
#
# What it does, in order, logging every step to ~/.soulbridge/web-cutover.log:
#   1. stop the DshWebHost task and kill whatever still listens on the port
#   2. delete Workspace records whose path no longer exists (backup written first)
#   3. start the task again -- its action is now web-host-hidden.vbs, i.e. the supervisor
#   4. wait for a token URL, verify it answers like a live token, publish the shortcut
#   5. unregister this one-shot task
#
# ASCII only on purpose: Windows PowerShell 5.1 reads a BOM-less file as ANSI, so non-ASCII
# text in here would come out mangled (that has already corrupted files in this repo once).

param(
  [int]$Port = 3080,
  [int]$WaitSeconds = 180,
  [int]$SelfDeleteAfterSeconds = 5
)

$ErrorActionPreference = 'Continue'
$homeDir = Join-Path $env:USERPROFILE '.soulbridge'
$logPath = Join-Path $homeDir 'web-cutover.log'
$hostLog = Join-Path $homeDir 'web-host.log'
$urlFile = Join-Path $homeDir 'web-url.txt'
$shortcut = Join-Path $homeDir 'DSH-Web.url'
$state = Join-Path $env:USERPROFILE '.dsh\storages\workspace.json'

function L([string]$m) {
  try { Add-Content -Path $logPath -Value ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'), $m) -Encoding utf8 } catch { }
}

# A token line proves a host printed it; only the endpoint proves one is serving it.
function Test-TokenUrl([string]$candidate) {
  $ok = @(200, 302, 303)
  try {
    $request = [System.Net.HttpWebRequest]::Create($candidate)
    $request.AllowAutoRedirect = $false
    $request.Timeout = 8000
    $request.Method = 'GET'
    $response = $request.GetResponse()
    $code = [int]$response.StatusCode
    $response.Close()
    return ($ok -contains $code)
  } catch [System.Net.WebException] {
    if ($_.Exception.Response) { return ($ok -contains [int]$_.Exception.Response.StatusCode) }
    return $false
  } catch {
    return $false
  }
}

L '=== cutover start ==='

# 1. stop the task, then kill whatever still owns the port
try { Stop-ScheduledTask -TaskName 'DshWebHost' -ErrorAction SilentlyContinue } catch { L ('stop task failed: ' + $_.Exception.Message) }
$deadline = (Get-Date).AddSeconds(25)
while ($true) {
  $ids = @()
  foreach ($conn in @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) {
    if ($conn.OwningProcess -gt 0) { $ids += [int]$conn.OwningProcess }
  }
  foreach ($proc in @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)) {
    if ($proc.CommandLine -and $proc.CommandLine -match "--port\s+$Port(\s|$)") { $ids += [int]$proc.ProcessId }
  }
  $ids = @($ids | Sort-Object -Unique)
  if ($ids.Count -eq 0) { break }
  if ((Get-Date) -gt $deadline) {
    foreach ($pidToKill in $ids) {
      L ('killing pid ' + $pidToKill + ' that outlived the task stop')
      Stop-Process -Id $pidToKill -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 3
    break
  }
  Start-Sleep -Milliseconds 500
}
L 'port is free'

# 2. workspace records pointing at a directory that no longer exists
try {
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $doc = [System.IO.File]::ReadAllText($state, $utf8) | ConvertFrom-Json
  $removed = @()
  foreach ($id in @($doc.global.workspaceIds)) {
    $ws = $doc.tables.workspaces.$id
    if (-not $ws) { continue }
    if (Test-Path $ws.path) { continue }
    $removed += ('{0} ({1})' -f $ws.path, $ws.title)
    $doc.tables.workspaces.PSObject.Properties.Remove($id)
  }
  $kept = @()
  foreach ($candidate in @($doc.global.workspaceIds)) {
    if ($doc.tables.workspaces.PSObject.Properties.Name -contains $candidate) { $kept += $candidate }
  }
  if ($removed.Count -gt 0) {
    $backup = '{0}.bak-{1}' -f $state, (Get-Date -Format 'yyyyMMdd-HHmmss')
    Copy-Item $state $backup -Force
    $doc.global.workspaceIds = @($kept)
    [System.IO.File]::WriteAllText($state, ($doc | ConvertTo-Json -Depth 20), $utf8)
    L ('removed workspace records: ' + ($removed -join '; ') + ' | backup ' + $backup + ' | remaining ' + $kept.Count)
  } else {
    L ('no workspace record removed; all ' + $kept.Count + ' paths exist')
  }
} catch {
  L ('workspace cleanup failed: ' + $_.Exception.Message)
}

# 3. start the supervisor through the task
$before = @(Get-Content $hostLog -ErrorAction SilentlyContinue).Count
try {
  Start-ScheduledTask -TaskName 'DshWebHost'
  L 'task started (action: web-host-hidden.vbs -> supervisor)'
} catch {
  L ('start task failed: ' + $_.Exception.Message)
}

# 4. wait for a fresh token line and prove it authenticates before publishing it
$url = $null
for ($waited = 0; $waited -lt $WaitSeconds; $waited += 3) {
  Start-Sleep -Seconds 3
  $lines = @(Get-Content $hostLog -ErrorAction SilentlyContinue)
  if ($lines.Count -le $before) { continue }
  $fresh = @($lines[$before..($lines.Count - 1)] | Where-Object { $_ -match "dsh web: (http://127\.0\.0\.1:$Port/\?token=[A-Za-z0-9_\-]+)" })
  if ($fresh.Count -eq 0) { continue }
  $matched = [regex]::Match($fresh[-1], "dsh web: (http://127\.0\.0\.1:$Port/\?token=[A-Za-z0-9_\-]+)")
  if (-not $matched.Success) { continue }
  $candidate = $matched.Groups[1].Value
  if (Test-TokenUrl $candidate) { $url = $candidate; break }
  L ('token printed but not authenticating yet: ' + $candidate)
}

if ($url) {
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($urlFile, $url, $utf8)
  [System.IO.File]::WriteAllText($shortcut, "[InternetShortcut]`r`nURL=$url`r`n", $utf8)
  L ('READY - verified and published ' + $url)
} else {
  L ('NOT READY - no authenticating token within ' + $WaitSeconds + 's; check web-supervisor.log')
}

# 5. this task exists for one run only
Start-Sleep -Seconds $SelfDeleteAfterSeconds
try {
  Unregister-ScheduledTask -TaskName 'DshWebCutover' -Confirm:$false -ErrorAction Stop
  L 'cutover task unregistered'
} catch {
  L ('could not unregister the cutover task: ' + $_.Exception.Message)
}
L '=== cutover end ==='
