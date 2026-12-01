@echo off
REM @tool name: sbp-web-host
REM @tool desc: Launch the bundled dsh web host on the fixed port
REM @tool when: Started by the supervisor; never run by hand
REM @tool cmd: scripts\web-host.cmd
REM @tool kind: ops
rem The web host itself. Started (hidden) by web-host-supervisor.ps1, which keeps it alive and
rem republishes its token URL; the scheduled task's action is web-host-hidden.vbs, never this
rem file directly -- a task whose action is cmd shows a console, and closing that window ends
rem the action (0xC000013A) while the host runs on as an orphan.
rem Output is appended here and read back by the restart script and the supervisor.
"C:\Users\DELL\AppData\Local\Programs\DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd" --profile web --host 127.0.0.1 --port 3080 --no-open >> "%USERPROFILE%\.soulbridge\web-host.log" 2>&1
