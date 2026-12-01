# @tool name: sbp-test-watchdog
# @tool desc: Kill the host once, time how fast the supervisor recovers
# @tool when: After changing the supervisor, to prove recovery really works
# @tool cmd: powershell -File scripts/test-watchdog.ps1
# @tool kind: hist
# One-shot watchdog test: kill the running host and prove the supervisor brings it back.
#
# Why a scheduled task: the host is the parent of every process a session spawns and the app
# puts its children in a job object, so anything started from inside it dies at the moment it
# kills the host -- before it can observe the recovery. Task Scheduler is outside that job.
#
# What it records in ~/.soulbridge/web-watchdog-test.log:
#   - the pid it killed and when
#   - how long until a new process listened on the port, and that process's start time
#   - whether the republished URL authenticates (a restart mints a new token)
#
# ASCII only: Windows PowerShell 5.1 decodes a BOM-less file as ANSI, so non-ASCII here would
# arrive mangled.

param(
  [int]$Port = 3080,
  [int]$RecoverSeconds = 90,
  [int]$SelfDeleteAfterSeconds = 5
)

$ErrorActionPreference = 'Continue'
$homeDir = Join-Path $env:USERPROFILE '.soulbridge'
$logPath = Join-Path $homeDir 'web-watchdog-test.log'
$urlFile = Join-Path $homeDir 'web-url.txt'
$supervisorLog = Join-Path $homeDir 'web-supervisor.log'

function L([string]$m) {
  try { Add-Content -Path $logPath -Value ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss.fff'), $m) -Encoding utf8 } catch { }
}

function Get-ListenerPid {
  $conns = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
  foreach ($conn in $conns) { if ($conn.OwningProcess -gt 0) { return [int]$conn.OwningProcess } }
  return 0
}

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

L '=== watchdog test start ==='
$oldPid = Get-ListenerPid
if ($oldPid -eq 0) {
  L 'no listener on the port; nothing to kill, test inconclusive'
  Start-Sleep -Seconds $SelfDeleteAfterSeconds
  try { Unregister-ScheduledTask -TaskName 'DshWatchdogTest' -Confirm:$false -ErrorAction Stop } catch { }
  exit 0
}
$oldStart = (Get-Process -Id $oldPid -ErrorAction SilentlyContinue).StartTime
$supervisorBefore = @(Get-Content $supervisorLog -ErrorAction SilentlyContinue).Count
L ('killing host pid ' + $oldPid + ' (started ' + $oldStart + ')')

$killedAt = Get-Date
Stop-Process -Id $oldPid -Force -ErrorAction SilentlyContinue

$recoveredAt = $null
$newPid = 0
$deadline = $killedAt.AddSeconds($RecoverSeconds)
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Milliseconds 500
  $candidate = Get-ListenerPid
  if ($candidate -gt 0 -and $candidate -ne $oldPid) { $newPid = $candidate; $recoveredAt = Get-Date; break }
}

if ($newPid -eq 0) {
  L ('NOT RECOVERED within ' + $RecoverSeconds + 's -- the supervisor did not restart the host')
} else {
  $seconds = [math]::Round(($recoveredAt - $killedAt).TotalSeconds, 1)
  $newStart = (Get-Process -Id $newPid -ErrorAction SilentlyContinue).StartTime
  L ('recovered after ' + $seconds + 's: new pid ' + $newPid + ' started ' + $newStart)
}

# A restart mints a new token, so the URL file must have been rewritten and must authenticate.
Start-Sleep -Seconds 6
$url = ''
if (Test-Path $urlFile) { $url = (Get-Content $urlFile).Trim() }
if ($url) {
  $httpOk = Test-TokenUrl $url
  L ('published url: ' + $url + ' -> authenticates: ' + $httpOk)
} else {
  L 'no url file after the restart'
}

L '--- supervisor log since the kill ---'
foreach ($line in @(Get-Content $supervisorLog -ErrorAction SilentlyContinue | Select-Object -Skip $supervisorBefore)) { L ('  ' + $line) }
L '=== watchdog test end ==='

Start-Sleep -Seconds $SelfDeleteAfterSeconds
try {
  Unregister-ScheduledTask -TaskName 'DshWatchdogTest' -Confirm:$false -ErrorAction Stop
  L 'test task unregistered'
} catch {
  L ('could not unregister the test task: ' + $_.Exception.Message)
}
