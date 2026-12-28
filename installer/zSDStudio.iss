; zSD Studio 2.1 - Windows installer (Inno Setup 7, per-user install, no admin required).
; Build with scripts\build_installer.ps1 (stages CPU / Vulkan / CUDA runtime separately).
; Usage:
;   ISCC.exe /DStageDir=<stage> /DOutputDir=<out> /DMyAppVersion=2.1.3 /DVariantName=CPU installer\zSDStudio.iss
#ifndef StageDir
  #define StageDir "..\dist\stage-cpu"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif
#ifndef MyAppVersion
  #define MyAppVersion "2.1.3"
#endif
#ifndef VariantName
  #define VariantName "CPU"
#endif

#define MyAppName "zSD Studio"
#define MyAppPublisher "PassByYou888"
#define MyAppURL "https://zpascal.net/project.html?id=zsdcpp-lf"
#define MyAppExeName "zSDStudio.exe"

[Setup]
AppId={{7C4A5D72-3E9B-4F1A-9D83-6B2F1E4C8A55}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion} ({#VariantName})
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL=https://github.com/PassByYou888/zSDCPP-LF
AppUpdatesURL={#MyAppURL}
VersionInfoVersion={#MyAppVersion}.0
VersionInfoDescription={#MyAppName} {#MyAppVersion} {#VariantName} 安装程序
VersionInfoCompany={#MyAppPublisher}
VersionInfoProductName={#MyAppName}
DefaultDirName={autopf}\zSD Studio
DefaultGroupName=zSD Studio
DisableProgramGroupPage=yes
DisableDirPage=no
PrivilegesRequired=lowest
OutputDir={#OutputDir}
OutputBaseFilename=zSDStudio-Setup-{#MyAppVersion}-{#VariantName}
Compression=lzma2/normal
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
UninstallDisplayName=zSD Studio {#MyAppVersion} ({#VariantName})
UninstallDisplayIcon={app}\assets\zstudio.ico
SetupIconFile={#StageDir}\assets\zstudio.ico
CloseApplications=yes
SetupLogging=yes
UsePreviousAppDir=yes
UsePreviousGroup=yes
UsePreviousTasks=yes
AppComments=stable-diffusion.cpp 的 LingoFuse / Pascal 桌面工具体系，内置 {#VariantName} 运行时；安装包不含任何模型权重，首次生成前在「模型中心」按需从 PassByYou888 ModelScope 下载，也可自行放入兼容 stable-diffusion.cpp 的第三方模型。

[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "创建 zSD Studio 桌面快捷方式"; GroupDescription: "附加任务："; Flags: checkedonce

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Dirs]
Name: "{app}\models"; Flags: uninsneveruninstall

[Icons]
Name: "{group}\zSD Studio"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"; IconFilename: "{app}\assets\zstudio.ico"
Name: "{group}\zSD Studio 命令行工具说明"; Filename: "{app}\docs\INSTALL_WINDOWS.md"; IconFilename: "{app}\assets\zstudio.ico"
Name: "{group}\卸载 zSD Studio"; Filename: "{uninstallexe}"
Name: "{autodesktop}\zSD Studio"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"; IconFilename: "{app}\assets\zstudio.ico"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"; Description: "立即启动 zSD Studio（在模型中心按需下载模型）"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: files; Name: "{app}\zsd_lf_service.log"
Type: files; Name: "{app}\zsd_variant.txt"
Type: dirifempty; Name: "{app}\models"
Type: dirifempty; Name: "{app}"

[Code]
function InitializeSetup(): Boolean;
begin
  Result := True;
end;