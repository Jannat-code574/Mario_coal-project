@echo off
nasm -f bin mario.asm -o mario.com
if errorlevel 1 goto end
echo Built MARIO.COM
:end
