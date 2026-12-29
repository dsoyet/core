@echo off
if not exist U:\ goto maintenance
C:\Core\user.exe > C:\Core\user.log 2>&1
:maintenance
echo Administrator maintenance console. See C:\Core\user.log
C:\Core\nu.exe
