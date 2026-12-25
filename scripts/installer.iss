; Inno Setup 6 script for Versailles (Windows x64, per-user install).
; Built via scripts\package-windows.ps1.

#ifndef MyAppVersion
  #define MyAppVersion "0.2.0"
#endif
#ifndef StageDir
  #define StageDir "..\.build\dist\Versailles"
#endif
#ifndef OutDir
  #define OutDir "..\.build\dist"
#endif
#ifndef RepoRoot
  #define RepoRoot ".."
#endif

#define MyAppName "Versailles"
#define MyAppPublisher "Versailles"
#define MyAppURL "https://github.com/graseeel/Versailles"
#define MyAppExeName "Versailles.exe"

[Setup]
AppId={{9F4C2D8E-4E7B-4B9E-A5C7-7D4F12B3E109}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
AppUpdatesURL={#MyAppURL}/releases
AppMutex=Local\VersaillesWinAppSingleInstance
DefaultDirName={localappdata}\Programs\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutDir}
OutputBaseFilename=Versailles-Setup-{#MyAppVersion}
SetupIconFile={#RepoRoot}\Resources\AppIcon\AppIcon.ico
UninstallDisplayIcon={app}\AppIcon.ico
UninstallDisplayName={#MyAppName}
LicenseFile={#RepoRoot}\LICENSE
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[CustomMessages]
brazilianportuguese.AutoStartTask=Iniciar o Versailles automaticamente com o Windows
english.AutoStartTask=Start Versailles automatically with Windows
brazilianportuguese.LaunchAfterInstall=Iniciar o Versailles
english.LaunchAfterInstall=Launch Versailles

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "autostart"; Description: "{cm:AutoStartTask}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\AppIcon.ico"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\AppIcon.ico"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "{#MyAppName}"; ValueData: """{app}\{#MyAppExeName}"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchAfterInstall}"; Flags: nowait postinstall skipifsilent
