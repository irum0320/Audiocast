@echo off
cd /d "%~dp0"
if exist "%~dp0rust-backend\target\release\myaudiocast.exe" (
    "%~dp0rust-backend\target\release\myaudiocast.exe" %*
) else (
    echo [Error] myaudiocast.exe not found at rust-backend\target\release\myaudiocast.exe
    echo Run: cd rust-backend ^&^& cargo build --release
)
pause
