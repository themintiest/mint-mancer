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
#if !FileExists(Payload + "\python\python.exe")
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
Compression=lzma2/ultra64
SolidCompression=yes
LZMAUseSeparateProcess=yes
OutputDir=dist
OutputBaseFilename=MintMancer-Setup

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "vietnamese"; MessagesFile: "languages\Vietnamese.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
; The bundled Python is replaced as a whole, so that no file of an earlier one stays.
Type: filesandordirs; Name: "{app}\engine\python"

[Files]
Source: "{#AppBuild}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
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
