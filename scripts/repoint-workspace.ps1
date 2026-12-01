# @tool name: sbp-repoint-workspace
# @tool desc: Move one DSH Workspace record to its real folder
# @tool when: When a session opens the wrong folder for an existing project
# @tool cmd: powershell -File scripts/repoint-workspace.ps1 -OldPath <path>
# @tool kind: deploy
# Move one Workspace record in DSH's registry to the directory that actually holds its files,
# then put the web host back up with a verified token URL.
#
# Why this cannot be done from inside a session: the web host keeps the registry in memory and
# rewrites storages\workspace.json wholesale whenever workspace state changes. A file edited
# while the host runs survives only until the next such write -- measured 2026-11-25/26: the
# Ref record was pointed at E:\...\Ref, and 24h later the file was back to the old path with
# the console showing "D:\Media\Ref" again. So the edit must happen while no host exists, and
# only Task Scheduler can guarantee that, because the host is the parent of every session.
#
# Why the junction: sessions created before the move recorded their own working directory
# inside their session files, and those records cannot be rewritten. Pointing the registry at
# the new location fixes new sessions; a directory junction at the old path keeps the old
# sessions from opening an empty folder. Nothing else in the system reads that path.
#
# ASCII only on purpose: Windows PowerShell 5.1 reads a BOM-less file as ANSI, so any non-ASCII
# text here would come out mangled. The target path is discovered instead of written down for
# the same reason (this particular target contains a CJK directory name).
#
# Log: ~/.soulbridge/workspace-repoint.log
param(
  [int]$Port = 3080,
  # Unattended one-shots start with a delay so the reply that scheduled them is delivered first.
  [int]$DelaySeconds = 0,
  # The record to move. ASCII, so it is safe to pass on a task command line.
  [string]$OldPath = 'D:\Media\Ref',
  # Empty means: discover it as the single <dir>\Ref under E:\. Give an explicit value to pin it.
  [string]$TargetPath = '',
  [int]$WaitSeconds = 180,
  [string]$TaskName = 'DshWebHost',
  [string]$HeartbeatTask = 'DshWebHeartbeat',
  [string]$SelfTask = 'DshWorkspaceRepoint'
)

$ErrorActionPreference = 'Continue'
$homeDir = Join-Path $env:USERPROFILE '.soulbridge'
New-Item -ItemType Directory -Force -Path $homeDir | Out-Null
$logPath = Join-Path $homeDir 'workspace-repoint.log'
$hostLog = Join-Path $homeDir 'web-host.log'
$urlFile = Join-Path $homeDir 'web-url.txt'
$shortcut = Join-Path $homeDir 'DSH-Web.url'
$state = Join-Path $env:USERPROFILE '.dsh\storages\workspace.json'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function L([string]$m) {
  try { Add-Content -Path $logPath -Value ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'), $m) -Encoding utf8 } catch { }
}

# A printed token proves only that some host once printed it; only an authenticated response
# proves one is serving that token right now.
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

# Anything that would bring the host back while the registry is being rewritten. The supervisor
# restarts a host it sees exit within ~5s, and the heartbeat task starts the host when the port
# is not listening -- either one would put a live host back in the middle of the edit.
function Get-OwnerPids {
  $ids = @()
  foreach ($conn in @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) {
    if ($conn.OwningProcess -gt 0) { $ids += [int]$conn.OwningProcess }
  }
  $pattern = "--port\s+$Port(\s|$)"
  foreach ($proc in @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)) {
    $cmd = $proc.CommandLine
    if (-not $cmd) { continue }
    if ($cmd -match $pattern) { $ids += [int]$proc.ProcessId; continue }
    if ($cmd -match 'supervisor\.ps1') { $ids += [int]$proc.ProcessId; continue }
    if ($cmd -match 'web-host-hidden\.vbs') { $ids += [int]$proc.ProcessId; continue }
    if ($cmd -match 'web-host\.cmd') { $ids += [int]$proc.ProcessId }
  }
  return $ids | Select-Object -Unique
}

L '=== repoint start ==='
L ('pid ' + $PID + ' | old=' + $OldPath + ' | target=' + $TargetPath)

if ($DelaySeconds -gt 0) {
  L ('waiting ' + $DelaySeconds + 's')
  Start-Sleep -Seconds $DelaySeconds
}

# --- 1. resolve the target before touching anything ---------------------------------------
if (-not $TargetPath) {
  $cands = @()
  foreach ($dir in @(Get-ChildItem -LiteralPath 'E:\' -Directory -Force -ErrorAction SilentlyContinue)) {
    $child = Join-Path $dir.FullName 'Ref'
    if (Test-Path -LiteralPath $child -PathType Container) { $cands += $child }
  }
  if ($cands.Count -ne 1) {
    L ('ABORT - expected exactly one <dir>\Ref under E:\, found ' + $cands.Count + ': ' + ($cands -join ' ; '))
    exit 11
  }
  $TargetPath = $cands[0]
}
if (-not (Test-Path -LiteralPath $TargetPath -PathType Container)) {
  L ('ABORT - target does not exist: ' + $TargetPath)
  exit 12
}
$fileCount = @(Get-ChildItem -LiteralPath $TargetPath -File -Force -ErrorAction SilentlyContinue).Count
L ('target resolved: ' + $TargetPath + ' (' + $fileCount + ' files at top level)')
if ($fileCount -eq 0) {
  L 'WARN - target has no files at top level; continuing anyway'
}

# --- 2. quiet the things that would resurrect the host -------------------------------------
$heartbeatWas = $null
try {
  $hb = Get-ScheduledTask -TaskName $HeartbeatTask -ErrorAction Stop
  $heartbeatWas = $hb.State
  if ($hb.State -ne 'Disabled') {
    Disable-ScheduledTask -TaskName $HeartbeatTask -ErrorAction Stop | Out-Null
    L ('heartbeat disabled (was ' + $heartbeatWas + ')')
  }
} catch {
  L ('heartbeat not disabled: ' + $_.Exception.Message)
}

$hostStarted = $false
try {
  # --- 3. stop the host, the supervisor and a stray launcher, then wait for the port ------
  $before = @(Get-Content $hostLog -ErrorAction SilentlyContinue).Count
  try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue } catch { }
  $deadline = (Get-Date).AddSeconds(25)
  while ($true) {
    $ids = @(Get-OwnerPids)
    if ($ids.Count -eq 0) { break }
    if ((Get-Date) -gt $deadline) {
      foreach ($target in $ids) {
        L ('killing pid ' + $target + ' that outlived the task stop')
        Stop-Process -Id $target -Force -ErrorAction SilentlyContinue
      }
      Start-Sleep -Seconds 2
      break
    }
    Start-Sleep -Milliseconds 400
  }
  $left = @(Get-OwnerPids)
  L ('host down | leftover owners: ' + $left.Count)

  # --- 4. rewrite the registry record while nothing can rewrite it ------------------------
  $editOk = $false
  try {
    $doc = [System.IO.File]::ReadAllText($state, $utf8NoBom) | ConvertFrom-Json
    $hit = @()
    foreach ($id in @($doc.global.workspaceIds)) {
      $ws = $doc.tables.workspaces.$id
      if (-not $ws) { continue }
      if ($ws.path -ne $OldPath) { continue }
      $hit += [pscustomobject]@{ Id = $id; Title = $ws.title; Old = $ws.path }
    }
    if ($hit.Count -ne 1) {
      L ('edit skipped - expected 1 record at ' + $OldPath + ', found ' + $hit.Count)
    } else {
      $backup = '{0}.bak-{1}' -f $state, (Get-Date -Format 'yyyyMMdd-HHmmss')
      Copy-Item $state $backup -Force
      $doc.tables.workspaces.($hit[0].Id).path = $TargetPath
      $doc.tables.workspaces.($hit[0].Id).updatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
      [System.IO.File]::WriteAllText($state, ($doc | ConvertTo-Json -Depth 20), $utf8NoBom)
      $check = [System.IO.File]::ReadAllText($state, $utf8NoBom) | ConvertFrom-Json
      $now = $check.tables.workspaces.($hit[0].Id).path
      if ($now -eq $TargetPath) {
        $editOk = $true
        L ('registry updated: ' + $hit[0].Title + ' ' + $OldPath + ' -> ' + $TargetPath + ' | backup ' + $backup)
      } else {
        L ('edit did not stick: file still says ' + $now + ' | backup ' + $backup)
      }
    }
  } catch {
    L ('registry edit failed: ' + $_.Exception.Message)
  }

  # --- 5. keep pre-move sessions usable: old path becomes a junction to the new one -------
  # Their working directory is recorded inside their own session files and cannot be edited,
  # so the old path has to resolve to real content for as long as those sessions exist.
  try {
    $item = Get-Item -LiteralPath $OldPath -Force -ErrorAction SilentlyContinue
    if ($item -and $item.LinkType -eq 'Junction') {
      L ('junction already present at ' + $OldPath + ' -> ' + ($item.Target -join ','))
    } elseif ($item) {
      $leftover = @(Get-ChildItem -LiteralPath $OldPath -Force -ErrorAction SilentlyContinue)
      if ($leftover.Count -gt 0) {
        L ('junction skipped - ' + $OldPath + ' still holds ' + $leftover.Count + ' items; left untouched')
      } else {
        Remove-Item -LiteralPath $OldPath -Force -Recurse -ErrorAction Stop
        $null = cmd /c mklink /J "$OldPath" "$TargetPath" 2>&1
        $made = Get-Item -LiteralPath $OldPath -Force -ErrorAction SilentlyContinue
        if ($made -and $made.LinkType -eq 'Junction') {
          $seen = @(Get-ChildItem -LiteralPath $OldPath -Force -ErrorAction SilentlyContinue).Count
          L ('junction created: ' + $OldPath + ' -> ' + $TargetPath + ' (' + $seen + ' items visible)')
        } else {
          L 'junction not created'
        }
      }
    } else {
      $null = cmd /c mklink /J "$OldPath" "$TargetPath" 2>&1
      L ('old path absent; junction created -> ' + $TargetPath)
    }
  } catch {
    L ('junction failed (non-fatal): ' + $_.Exception.Message)
  }
} catch {
  L ('FAILED before restart: ' + $_.Exception.Message)
} finally {
  # --- 6. always put the host back up, whatever happened above ---------------------------
  try {
    Start-ScheduledTask -TaskName $TaskName
    $hostStarted = $true
    L ('task started (' + $TaskName + ')')
  } catch {
    L ('start task failed: ' + $_.Exception.Message)
  }
  if ($heartbeatWas -and $heartbeatWas -ne 'Disabled') {
    try {
      Enable-ScheduledTask -TaskName $HeartbeatTask -ErrorAction Stop | Out-Null
      L ('heartbeat re-enabled (was ' + $heartbeatWas + ')')
    } catch {
      L ('COULD NOT RE-ENABLE HEARTBEAT: ' + $_.Exception.Message)
    }
  }
}

# --- 7. hand back a token URL that actually answers --------------------------------------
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
  [System.IO.File]::WriteAllText($urlFile, $url, $utf8NoBom)
  [System.IO.File]::WriteAllText($shortcut, "[InternetShortcut]`r`nURL=$url`r`n", $utf8NoBom)
  L ('READY - published ' + $url + ' | registry edit ok: ' + $editOk)
} else {
  L ('NOT READY - no authenticating token within ' + $WaitSeconds + 's; check web-supervisor.log')
}

Start-Sleep -Seconds 5
try {
  Unregister-ScheduledTask -TaskName $SelfTask -Confirm:$false -ErrorAction Stop
  L 'one-shot task unregistered'
} catch {
  L ('could not unregister ' + $SelfTask + ': ' + $_.Exception.Message)
}
L '=== repoint end ==='
