@echo off
rem Remove this checkout's vm-* skill links from the user's skill folders.
rem Bypasses the execution policy for this run only.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0unregister-skills.ps1"
exit /b %ERRORLEVEL%
