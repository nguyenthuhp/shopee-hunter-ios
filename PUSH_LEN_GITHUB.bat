@echo off
chcp 65001 >nul
title Push ShopeeHunterRootHide to GitHub Actions
cd /d "%~dp0"
echo [GIT] Dang day code len https://github.com/nguyenthuhp/shopee-hunter-ios.git ...
git push -u origin main
if %ERRORLEVEL% EQU 0 (
  echo.
  echo [THANH CONG] Mo tab Actions de tai file .deb sau ~60 giay!
  start "" "https://github.com/nguyenthuhp/shopee-hunter-ios/actions"
) else (
  echo.
  echo [LOI] Kiem tra ban da tao repo ten "shopee-hunter-ios" tren GitHub chua!
)
pause
