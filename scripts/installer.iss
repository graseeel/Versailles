; Inno Setup 6 script for Versailles (Windows x64, per-user install).
; Built via scripts\package-windows.ps1. Proved on a real desktop by scripts\tests\installer-windows.ps1.
;
; Command line, besides what Inno Setup has:
;   Setup      /reopen=1   with /VERYSILENT: open the app at the end even if it had already left.
;   Uninstall  /erase=1    with /VERYSILENT: also delete the voices, the settings and the keys.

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
#ifndef MyCompression
  #define MyCompression "lzma2/max"
#endif
; Windows 10 1709: the program imports UiaRaiseNotificationEvent and GetUserDefaultGeoName outright, so on an older one it does not
; even open. The Swift runtime beside it asks for less (1607).
#ifndef MyMinVersion
  #define MyMinVersion "10.0.16299"
#endif
; The program is x64: x64 PCs, and Windows 11 on ARM, which runs it emulated.
#ifndef MyArchitectures
  #define MyArchitectures "x64compatible"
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
VersionInfoVersion={#MyAppVersion}
; No AppMutex: it stops at the very beginning to ask the person to close an app that has no window. [Code] closes it.
DefaultDirName={localappdata}\Programs\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
MinVersion={#MyMinVersion}
ArchitecturesAllowed={#MyArchitectures}
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutDir}
OutputBaseFilename=Versailles-Setup-{#MyAppVersion}
SetupIconFile={#RepoRoot}\Resources\AppIcon\AppIcon.ico
UninstallDisplayIcon={app}\AppIcon.ico
UninstallDisplayName={#MyAppName}
Compression={#MyCompression}
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no
; The language of Windows, as the app itself. Asked only when it is neither of the two.
ShowLanguageDialog=auto
UsePreviousLanguage=no

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Messages]
; Over the question about the data: Inno Setup's own says only "Uninstall".
brazilianportuguese.UninstallAppTitle=Desinstalar o Versailles
english.UninstallAppTitle=Uninstall Versailles
; A computer that cannot run it is told what it takes. Inno Setup says this one sentence whether the version of Windows or the
; processor is what is wrong, so it names both.
brazilianportuguese.WindowsVersionNotSupported=O Versailles precisa do Windows 10 versão 1709 ou mais novo, em um computador com processador Intel ou AMD de 64 bits. Com processador ARM, precisa do Windows 11.
english.WindowsVersionNotSupported=Versailles needs Windows 10 version 1709 or later, on a PC with a 64-bit Intel or AMD processor. With an ARM processor, it needs Windows 11.

[CustomMessages]
brazilianportuguese.AutoStartTask=Iniciar o Versailles automaticamente com o Windows
english.AutoStartTask=Start Versailles automatically with Windows
brazilianportuguese.LaunchAfterInstall=Iniciar o Versailles
english.LaunchAfterInstall=Launch Versailles
brazilianportuguese.ClosesToUpdate=O Versailles vai fechar para atualizar e pode ser aberto de novo no fim.
english.ClosesToUpdate=Versailles will close to update and can be opened again at the end.
brazilianportuguese.StillOpen=O Versailles está aberto e não fechou sozinho. Clique com o botão direito no ícone dele, perto do relógio, escolha Sair do Versailles e tente de novo.
english.StillOpen=Versailles is open and did not close by itself. Right-click its icon by the clock, choose Quit Versailles and try again.
brazilianportuguese.EraseQuestion=Apagar também os seus dados?
english.EraseQuestion=Delete your data too?
brazilianportuguese.EraseWhat=As vozes baixadas, as configurações e as chaves dos provedores ainda estão neste computador (%1).
english.EraseWhat=The downloaded voices, the settings and the provider keys are still on this computer (%1).
brazilianportuguese.KeepData=&Manter os meus dados%nVoltam a valer se você instalar o Versailles de novo.
english.KeepData=&Keep my data%nIt will be back if you install Versailles again.
brazilianportuguese.EraseData=&Apagar tudo%nNão dá para desfazer.
english.EraseData=&Delete everything%nThis can't be undone.
brazilianportuguese.KeysLeft=Não deu para apagar as chaves dos provedores. Elas estão no Gerenciador de Credenciais do Windows, em Credenciais Genéricas, com nomes que começam com dev.versailles.secrets.
english.KeysLeft=The provider keys could not be deleted. They are in the Windows Credential Manager, under Generic Credentials, with names that begin with dev.versailles.secrets.
brazilianportuguese.FilesLeft=Não deu para apagar tudo. O que sobrou está em:%n%1
english.FilesLeft=Not everything could be deleted. What is left is in:%n%1

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "autostart"; Description: "{cm:AutoStartTask}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

; An update keeps what the person did since: the icon they threw away and the start they turned off do not come back.
[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\AppIcon.ico"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\AppIcon.ico"; Tasks: desktopicon; Check: IsFirstOrHasDesktopIcon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "{#MyAppName}"; ValueData: """{app}\{#MyAppExeName}"" --quiet"; Flags: uninsdeletevalue; Tasks: autostart; Check: IsFirstOrStartsWithWindows

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchAfterInstall}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\{#MyAppExeName}"; Parameters: "--quiet"; Flags: nowait skipifnotsilent; Check: ComesBackAlone

[Code]
const
  { As in Sources/VersaillesWindows/WindowsLaunch.swift. }
  RunningMutex = 'Local\VersaillesWinAppSingleInstance';
  RunningWindow = 'VersaillesTray';
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  RunSwitchKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';
  WM_CLOSE = $0010;
  PROCESS_TERMINATE = $0001;
  SYNCHRONIZE = $00100000;

var
  ClosedTheApp, Installed, ErasesData: Boolean;

function GetWindowThreadProcessId(Wnd: HWND; var ProcessId: DWORD): DWORD;
  external 'GetWindowThreadProcessId@user32.dll stdcall';
function OpenProcess(Access: DWORD; Inherits: BOOL; ProcessId: DWORD): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function WaitForSingleObject(Handle: THandle; Milliseconds: DWORD): DWORD;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function TerminateProcess(Process: THandle; ExitCode: UINT): BOOL;
  external 'TerminateProcess@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';
function RegisterWindowMessage(Name: String): UINT;
  external 'RegisterWindowMessageW@user32.dll stdcall';

{ True once no Versailles is open here. It is asked to leave as by its own "Quit", which ends what is going on and gives
  the volume back; one that does not answer is ended. Waiting for the process, not for its window, is what lets go of
  the files. }
function AppHasLeft: Boolean;
var
  Wnd: HWND;
  ProcessId: DWORD;
  Process: THandle;
  Tries: Integer;
begin
  Result := False;
  for Tries := 1 to 20 do begin
    Result := not CheckForMutexes(RunningMutex);
    if Result then Exit;
    Wnd := FindWindowByClassName(RunningWindow);
    if (Wnd = 0) or (GetWindowThreadProcessId(Wnd, ProcessId) = 0) then
      { Still opening, or already leaving. }
      Sleep(250)
    else begin
      Process := OpenProcess(SYNCHRONIZE or PROCESS_TERMINATE, False, ProcessId);
      { Opened as administrator: only the person can close it. }
      if Process = 0 then Exit;
      PostMessage(Wnd, RegisterWindowMessage('Versailles.Close'), 0, 0);
      if WaitForSingleObject(Process, 6000) <> 0 then begin
        Log('The app did not leave when asked. Ending it.');
        TerminateProcess(Process, 1);
        WaitForSingleObject(Process, 3000);
      end;
      CloseHandle(Process);
    end;
  end;
end;

{ ---- Setup ---- }

function IsUpdate: Boolean;
begin
  Result := WizardForm.PrevAppDir <> '';
end;

function IsFirstOrHasDesktopIcon: Boolean;
begin
  Result := not IsUpdate or FileExists(ExpandConstant('{autodesktop}\{#MyAppName}.lnk'));
end;

function IsFirstOrStartsWithWindows: Boolean;
begin
  Result := not IsUpdate or RegValueExists(HKCU, RunKey, '{#MyAppName}');
end;

function ComesBackAlone: Boolean;
begin
  Result := ClosedTheApp or (ExpandConstant('{param:reopen|}') = '1');
end;

{ The defaults are already right: install goes straight to the page with "Install". An update does not ask again either. }
function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := (PageID = wpWelcome) or (PageID = wpLicense) or (PageID = wpSelectDir)
    or (PageID = wpSelectProgramGroup) or (PageID = wpSelectTasks);
end;

function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo, MemoTypeInfo, MemoComponentsInfo, MemoGroupInfo, MemoTasksInfo: String): String;
begin
  if CheckForMutexes(RunningMutex) then
    Result := CustomMessage('ClosesToUpdate')
  else begin
    Result := MemoDirInfo;
    if (MemoTasksInfo <> '') and not IsUpdate then
      Result := Result + NewLine + NewLine + MemoTasksInfo;
  end;
end;

{ Only here, after "Install": until then the person may still give up, and the app goes on. }
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  WasOpen: Boolean;
begin
  Result := '';
  WasOpen := CheckForMutexes(RunningMutex);
  if not AppHasLeft then
    Result := CustomMessage('StillOpen')
  else begin
    if WasOpen then ClosedTheApp := True;
    { A package without a report address must not keep the previous version's: the new files only overwrite what they bring. }
    DeleteFile(ExpandConstant('{app}\report_url.txt'));
  end;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  { This is the first page: there is no "Back" to click. }
  if CurPageID = wpReady then
    WizardForm.ReadyLabel.Caption := SetupMessage(msgReadyLabel2b);
  { Stopped halfway, an update would leave files of two versions, and neither opens. It takes seconds. }
  if (CurPageID = wpInstalling) and IsUpdate then
    WizardForm.CancelButton.Enabled := False;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then Installed := True;
end;

{ Nothing was installed after all: what was open comes back. }
procedure DeinitializeSetup;
var
  Code: Integer;
begin
  if ClosedTheApp and not Installed then
    Exec(ExpandConstant('{app}\{#MyAppExeName}'), '--quiet', '', SW_SHOWNORMAL, ewNoWait, Code);
end;

{ ---- Uninstall ---- }

{ Where the app keeps voices and settings: `WindowsVoiceModels.root`, `ConfigurationStore` and `UserDefaults`. }
function DataFolder: String;
begin
  Result := ExpandConstant('{localappdata}\{#MyAppName}');
end;

function PreferencesFile: String;
begin
  Result := ExpandConstant('{localappdata}\{#MyAppExeName}.plist');
end;

function SizeOf(Folder: String): Int64;
var
  Found: TFindRec;
  High: Int64;
begin
  Result := 0;
  if not FindFirst(Folder + '\*', Found) then Exit;
  try
    repeat
      if (Found.Name = '.') or (Found.Name = '..') then Continue;
      if Found.Attributes and FILE_ATTRIBUTE_DIRECTORY <> 0 then
        Result := Result + SizeOf(Folder + '\' + Found.Name)
      else begin
        High := Found.SizeHigh;
        Result := Result + High * 65536 * 65536 + Found.SizeLow;
      end;
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

{ The size as the app gives it for the voices: millions of bytes. }
function SizeText(Bytes: Int64): String;
begin
  if Bytes >= 1000000 then Result := Format('%d MB', [Bytes div 1000000])
  else Result := Format('%d KB', [Bytes div 1000 + 1]);
end;

{ After a single line break, Windows shows the rest of a choice as its note. With the pair of characters a line stays empty. }
function Choice(Name: String): String;
begin
  Result := CustomMessage(Name);
  StringChangeEx(Result, #13, '', True);
end;

function AsksToErase: Boolean;
begin
  Result := False;
  if not DirExists(DataFolder) and not FileExists(PreferencesFile) then Exit;
  if UninstallSilent then
    Result := ExpandConstant('{param:erase|}') = '1'
  else
    case TaskDialogMsgBox(CustomMessage('EraseQuestion'), FmtMessage(CustomMessage('EraseWhat'), [SizeText(SizeOf(DataFolder))]),
                          mbConfirmation, MB_YESNOCANCEL, [Choice('KeepData'), Choice('EraseData')], 0) of
      IDNO: Result := True;
      IDCANCEL: Abort;
    end;
end;

{ Only the app knows which are its own, so it does it, while it is still here. }
procedure ForgetKeys;
var
  Code: Integer;
begin
  if not Exec(ExpandConstant('{app}\{#MyAppExeName}'), '--forget-keys', '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then begin
    Log(Format('The keys were not deleted (%d).', [Code]));
    SuppressibleMsgBox(CustomMessage('KeysLeft'), mbError, MB_OK, IDOK);
  end;
end;

procedure EraseFiles;
begin
  if DirExists(DataFolder) and not DelTree(DataFolder, True, True, True) then
    SuppressibleMsgBox(FmtMessage(CustomMessage('FilesLeft'), [DataFolder]), mbError, MB_OK, IDOK);
  DeleteFile(PreferencesFile);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  case CurUninstallStep of
    { After "are you sure?", before anything is gone. }
    usAppMutexCheck: begin
      ErasesData := AsksToErase;
      while not AppHasLeft do
        if SuppressibleMsgBox(CustomMessage('StillOpen'), mbError, MB_RETRYCANCEL, IDCANCEL) <> IDRETRY then Abort;
    end;
    usUninstall:
      if ErasesData then ForgetKeys;
    usPostUninstall: begin
      { The start with Windows can also be turned on inside the app, where this program does not see it. }
      RegDeleteValue(HKCU, RunKey, '{#MyAppName}');
      RegDeleteValue(HKCU, RunSwitchKey, '{#MyAppName}');
      if ErasesData then EraseFiles;
    end;
  end;
end;
