@echo off
rem Build Versailles on Windows (MSVC target).
rem vcvars64 sets INCLUDE/LIB for MSVC + Windows SDK; SDKROOT points Swift at
rem its bundled Windows SDK overlay. Both are session-local to this script.
setlocal
set "VCVARS="
if exist "%ProgramFiles(x86)%\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=%ProgramFiles(x86)%\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
if not defined VCVARS if exist "%ProgramFiles%\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=%ProgramFiles%\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat"
if not defined VCVARS if exist "%ProgramFiles%\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=%ProgramFiles%\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat"
if not defined VCVARS if exist "%ProgramFiles%\Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=%ProgramFiles%\Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat"
if not defined VCVARS if exist "%ProgramFiles%\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=%ProgramFiles%\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
if not defined VCVARS (
  echo vcvars64.bat not found - install Visual Studio 2022 Build Tools ^(C++ workload^).
  exit /b 1
)
call "%VCVARS%" >nul
rem Discover the installed Swift toolchain/SDK instead of hardcoding a version.
rem (for /d only expands a wildcard in the final component, so iterate the
rem version level and append the rest.)
rem CI images (swift-actions/setup-swift) have no %LOCALAPPDATA% toolchain
rem tree: swift.exe is already on PATH and SDKROOT is already set, so skip
rem discovery entirely and use the environment as-is.
set "USE_PATH_SWIFT="
if not exist "%LOCALAPPDATA%\Programs\Swift\Toolchains" (
  where swift.exe >nul 2>nul
  if not errorlevel 1 if defined SDKROOT set "USE_PATH_SWIFT=1"
)
if defined USE_PATH_SWIFT goto :swift_ready
set "SWIFT_BIN="
for /d %%V in ("%LOCALAPPDATA%\Programs\Swift\Toolchains\*") do if exist "%%V\usr\bin\swift.exe" set "SWIFT_BIN=%%V\usr\bin"
set "SWIFT_RT="
for /d %%V in ("%LOCALAPPDATA%\Programs\Swift\Runtimes\*") do if exist "%%V\usr\bin\Foundation.dll" set "SWIFT_RT=%%V\usr\bin"
set "SDKROOT="
for /d %%V in ("%LOCALAPPDATA%\Programs\Swift\Platforms\*") do if exist "%%V\Windows.platform\Developer\SDKs\Windows.sdk" set "SDKROOT=%%V\Windows.platform\Developer\SDKs\Windows.sdk\"
if not defined SWIFT_BIN (
  echo Swift toolchain not found under %LOCALAPPDATA%\Programs\Swift\Toolchains - install it with: winget install --id Swift.Toolchain
  exit /b 1
)
if not defined SWIFT_RT (
  echo Swift runtimes not found under %LOCALAPPDATA%\Programs\Swift\Runtimes
  exit /b 1
)
if not defined SDKROOT (
  echo Swift Windows SDK not found under %LOCALAPPDATA%\Programs\Swift\Platforms
  exit /b 1
)
set "PATH=%SWIFT_BIN%;%SWIFT_RT%;%PATH%"
:swift_ready
pushd "%~dp0.."
echo CD=%CD%
echo swift %*
swift %*
set RC=%ERRORLEVEL%
popd
endlocal & exit /b %RC%
