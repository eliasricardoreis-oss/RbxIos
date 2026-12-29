@echo off
cd /d "%~dp0"
py psmove_teste.py %* || python psmove_teste.py %*
if errorlevel 1 pause
