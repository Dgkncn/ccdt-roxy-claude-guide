@echo off
chcp 65001 >nul
title Step 3 - RoxyBrowser Fingerprint Window Setup
powershell -ExecutionPolicy Bypass -File "%~dp003-roxy-claude-auth.ps1"
echo.
pause
