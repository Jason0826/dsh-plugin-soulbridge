# @tool name: sbp-verify-web-token
# @tool desc: Check restart-web's token helpers on a live host and log
# @tool when: When restart-web starts or stops publishing a token URL
# @tool cmd: powershell -File scripts/check-web-token.ps1
# @tool kind: verify
# Verify what restart-web.ps1 now relies on, against the real host and the real log.
# The functions are lifted out of the script by AST, so this tests the shipped code rather
# than a copy of it.
$script = 'E:\git-workspace\repos\dsh-plugin-soulbridge\scripts\restart-web.ps1'
$log = Join-Path $env:USERPROFILE '.soulbridge\web-host.log'
$Port = 3080

$errs = $null; $tokens = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$errs)
if ($errs.Count -gt 0) { throw "parse errors in $script : $($errs[0].Message)" }

foreach ($name in @('Test-TokenUrl', 'Find-ServingUrl')) {
  $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
  if (-not $fn) { throw "$name not found in the script" }
  . ([scriptblock]::Create($fn.Extent.Text))
}

$pass = 0; $fail = 0
function Check($name, $actual, $expected) {
  if ("$actual" -eq "$expected") { $script:pass++; "PASS  $name  ($actual)" }
  else { $script:fail++; "FAIL  $name  got=$actual want=$expected" }
}

$serving = 'http://127.0.0.1:3080/?token=3TAHX23ojgT6dw3WOmy9PlYI9VEbJOON5fdMVRGbm4I'
$dead    = 'http://127.0.0.1:3080/?token=p27vseH7R8wKQXyB6eF7bylm1jkG1owvfF7tDN6xdc0'
$nothing = 'http://127.0.0.1:3999/?token=abc'

Check 'serving token accepted' (Test-TokenUrl $serving) $true
Check 'dead token rejected'     (Test-TokenUrl $dead)    $false
Check 'closed port rejected'    (Test-TokenUrl $nothing) $false

$lines = @(Get-Content $log -ErrorAction SilentlyContinue)
"INFO  log lines: $($lines.Count)"
$recovered = Find-ServingUrl $lines
Check 'recovery found a working url'      ([bool]$recovered) $true
Check 'recovery picked the serving token' ($recovered -match '3TAHX23ojgT6dw3WOmy9PlYI9VEbJOON5fdMVRGbm4I') $true

# An explicit dead-token tail must not be accepted: probe a log made only of the dead token.
Check 'dead-only log yields nothing' ([bool](Find-ServingUrl @("dsh web: $dead"))) $false

""
"RESULT  pass=$pass fail=$fail"
if ($fail -gt 0) { exit 1 }
