@echo off
set CODEX_HOME=U:\Codex
set GIT_CONFIG_GLOBAL=U:\Git\.gitconfig
set GIT_SSH_COMMAND=C:/Core/apps/ssh/ssh.exe -F U:/SSH/config
for %%i in (Projects Zed Git Codex SSH Chromium Config Downloads) do if not exist U:\%%i mkdir U:\%%i
set XDG_CONFIG_HOME=U:\Config
if not exist U:\Git\.gitconfig C:\Core\apps\git\cmd\git.exe config --global core.pager cat
if not exist U:\Config\nushell mkdir U:\Config\nushell
if not exist U:\Config\nushell\config.nu copy C:\Core\config.nu U:\Config\nushell
if not exist U:\Zed\config mkdir U:\Zed\config
for %%i in (settings.json keymap.json) do if not exist U:\Zed\config\%%i copy C:\Core\apps\defaults\%%i U:\Zed\config
if not exist U:\SSH\config copy C:\Core\apps\defaults\ssh_config U:\SSH\config
cd /d U:\Projects
C:\Core\shell\shell.exe > U:\shell.log 2>&1
C:\Core\nu.exe
