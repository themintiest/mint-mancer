; The MintMancer installer: the App, its bundled Python with the Engine, and the default
; Packages pre-installed into %LOCALAPPDATA%\MintMancer\packages. Per-user, with no admin
; prompt. Build it with Inno Setup 6.5.2 or newer, after the App's release build and
; build_payload.py; see README.md.

#define AppBuild "..\app\build\windows\x64\runner\Release"
#define Payload "build\payload"
#define AppExe "mintmancer.exe"
#if !FileExists(AppBuild + "\" + AppExe)
  #error The App's release build is missing: run `flutter build windows --release` in app/
#endif
#if !FileExists(Payload + "\python\python.exe") || !FileExists(Payload + "\app\vcruntime140.dll")
  #error The payload is missing: run build_payload.py
#endif
#define AppVersion GetStringFileInfo(AppBuild + "\" + AppExe, "ProductVersion")
#define AppData "{localappdata}\MintMancer"

[Setup]
AppId={{2D1FF363-B597-4C74-B415-4AAA4718D513}
AppName=MintMancer
AppVersion={#AppVersion}
AppVerName=MintMancer {#AppVersion}
AppPublisher=The MintMancer contributors
VersionInfoVersion={#GetVersionNumbersString(AppBuild + "\" + AppExe)}
; Per-user: {autopf} is %LOCALAPPDATA%\Programs.
PrivilegesRequired=lowest
DefaultDirName={autopf}\MintMancer
DisableDirPage=yes
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Held by the running App (app/windows/runner/main.cpp): Setup and Uninstall wait until
; it is closed.
AppMutex=MintMancer.App
SetupIconFile=..\app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
WizardStyle=modern
; Drawn from app/assets/logo/mintmancer-app-icon.svg, one image per display scale: 100%,
; 150%, 200% and 250%. The large one is on the last page, the small one on the others.
WizardImageFile=images\wizard-large-*.png
WizardSmallImageFile=images\wizard-small-*.png
Compression=lzma2/ultra64
SolidCompression=yes
LZMAUseSeparateProcess=yes
OutputDir=dist
OutputBaseFilename=MintMancer-Setup

[Languages]
; The license page asks the user to accept terms for Microsoft's Visual C++ runtime files
; only, never the GPL. UTF-8 with a byte order mark. Silent installs skip the page.
Name: "english"; MessagesFile: "compiler:Default.isl"; LicenseFile: "terms\vc-runtime-english.txt"
Name: "vietnamese"; MessagesFile: "languages\Vietnamese.isl"; LicenseFile: "terms\vc-runtime-vietnamese.txt"

[CustomMessages]
english.PythonInUse=Setup can't replace MintMancer's bundled Python in %1. Close any program that uses it, then run Setup again.
vietnamese.PythonInUse=Trình cài đặt không thể thay thế Python đi kèm của MintMancer trong %1. Hãy đóng mọi chương trình đang dùng thư mục này rồi chạy lại trình cài đặt.

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#AppBuild}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
; The Visual C++ runtime the App imports, next to mintmancer.exe.
Source: "{#Payload}\app\*"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\python\*"; DestDir: "{app}\engine\python"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Payload}\packages\*"; DestDir: "{#AppData}\packages"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\MintMancer"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\MintMancer"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,MintMancer}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; The App's data, except its settings file. A log in the temporary folder, used when
; %LOCALAPPDATA% is unusable, is left alone.
Type: filesandordirs; Name: "{#AppData}\packages"
Type: filesandordirs; Name: "{#AppData}\installing"
Type: filesandordirs; Name: "{#AppData}\downloads"
Type: filesandordirs; Name: "{#AppData}\logs"
Type: filesandordirs; Name: "{#AppData}\work"
Type: files; Name: "{#AppData}\catalog-accepted.json"
; The bundled Python, with anything written into it after Setup.
Type: filesandordirs; Name: "{app}\engine"

[Code]
// The bundled Python is replaced as a whole, so that no file of an earlier one stays. The
// earlier one is moved aside before the files are copied and deleted once Setup has
// finished; when Setup is cancelled or fails, it is moved back. Inno Setup's rollback
// doesn't restore what [InstallDelete] deletes.
var
  PythonDir, OldPythonDir: String;
  MovedAside, Installed: Boolean;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  // Called again when the wizard goes back from the Preparing page: python.old is then
  // this Setup's own copy, to keep.
  if MovedAside then
    Exit;
  PythonDir := ExpandConstant('{app}\engine\python');
  OldPythonDir := PythonDir + '.old';
  // Left by an earlier Setup that couldn't delete it.
  if DirExists(OldPythonDir) and not DelTree(OldPythonDir, True, True, True) then
    Result := FmtMessage(CustomMessage('PythonInUse'), [OldPythonDir])
  else if DirExists(PythonDir) then
  begin
    MovedAside := RenameFile(PythonDir, OldPythonDir);
    if not MovedAside then
      Result := FmtMessage(CustomMessage('PythonInUse'), [PythonDir]);
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
  begin
    Installed := True;
    if DirExists(OldPythonDir) then
      DelTree(OldPythonDir, True, True, True);
  end;
end;

procedure DeinitializeSetup();
begin
  if MovedAside and not Installed then
  begin
    if DirExists(PythonDir) then
      DelTree(PythonDir, True, True, True);
    RenameFile(OldPythonDir, PythonDir);
  end;
end;
