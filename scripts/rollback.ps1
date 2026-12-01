# @tool name: sbp-rollback-install
# @tool desc: Undo a plugin install: junction, bundle entry, backup
# @tool when: When a plugin install broke the app and must be undone
# @tool cmd: powershell -File scripts/rollback.ps1
# @tool kind: deploy
# Roll back the plugin install: remove the junction, drop the bundle entry, and
# optionally restore a package.json backup.
# Usage: powershell -File rollback.ps1 [-RestoreBackup <package.json.bak-...>]
param(
  # Resolved from the user profile: .dsh is a junction, so its real drive may be any disk.
  [string]$Profile = (Join-Path $env:USERPROFILE '.dsh\profiles\desktop'),
  [string]$Package = 'dsh-plugin-soulbridge',
  [string]$RestoreBackup
)

$ErrorActionPreference = 'Stop'
$link = Join-Path $Profile "node_modules\$Package"
$manifest = Join-Path $Profile 'package.json'

if (Test-Path $link) {
  (Get-Item $link).Delete()
  "removed junction: $link"
} else {
  "junction not present: $link"
}

if ($RestoreBackup) {
  if (-not (Test-Path $RestoreBackup)) { throw "backup not found: $RestoreBackup" }
  Copy-Item $RestoreBackup $manifest -Force
  "restored manifest from $RestoreBackup"
} else {
  $json = Get-Content $manifest -Raw -Encoding utf8 | ConvertFrom-Json
  $json.dsh.profile.bundles = @($json.dsh.profile.bundles | Where-Object { $_ -ne $Package })
  $json | ConvertTo-Json -Depth 10 | Set-Content $manifest -Encoding utf8
  "removed '$Package' from dsh.profile.bundles"
}

"done. restart DSH to take effect."
