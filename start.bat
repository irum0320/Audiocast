@echo off
if exist "%~dp0MyAudioCast.exe" (
    start "" "%~dp0MyAudioCast.exe" %*
) else if exist "%~dp0rust-backend\target\release\myaudiocast.exe" (
    start "" "%~dp0rust-backend\target\release\myaudiocast.exe" %*
) else (
    echo [Error] MyAudioCast.exe not found.
    pause
)
