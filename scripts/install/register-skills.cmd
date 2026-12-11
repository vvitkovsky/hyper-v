@echo off
rem Link this checkout's vm-* skills into the user's skill folders; pass -Remove
rem to take the links away. Bypasses the execution policy for this run only.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0register-skills.ps1" %*
exit /b %ERRORLEVEL%
