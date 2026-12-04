unit Yutani.SystemSenses;
{==============================================================================*
 *  Yutani C.H.A.O.S. - System Senses (Subsumption Architecture)
 *------------------------------------------------------------------------------
 *  Module : Yutani.SystemSenses
 *  Type   : Standalone system/hardware perception stack (no threads, no GUI)
 *  Author : Lara Miriam Tamy Reschke / LamitaOne
 *------------------------------------------------------------------------------
 *  Description:
 *  A three-layer subsumption-style "senses" stack for the avatar, polled
 *  cyclically from the existing render loop:
 *
 *    Layer 0 - Survival Reflexes (every ~2 s, local immediate reactions):
 *      * Power status (GetSystemPowerStatus): AC vs battery, percent and a
 *        BATTERY_CRITICAL reflex at <= 10 % on battery.
 *      * RAM / CPU load (GlobalMemoryStatusEx + GetSystemTimes deltas):
 *        HIGH_LOAD when free RAM < 800 MB or CPU > 92 % for more than 5 s.
 *
 *    Layer 1 - Environmental & System Instincts:
 *      * Hardware classification ("Alte Kruecke vs. High-End"): CPU model
 *        from the registry, core count, total RAM, OS build, uptime, screen
 *        resolution, combined with the GPU capabilities (renderer, tier,
 *        compute score) into an honest class ("potato/legacy laptop",
 *        "mid-range PC", "high-end workstation").
 *      * Fullscreen detection (SHQueryUserNotificationState): QUNS_BUSY,
 *        QUNS_RUNNING_D3D_FULL_SCREEN and QUNS_PRESENTATION_MODE mark the
 *        user as busy (the avatar host may dim / calm the hologram).
 *      * Process watchdog (~10 s, CreateToolhelp32Snapshot): known dev /
 *        3D tools (bds.exe, blender.exe, obs64.exe, Code.exe, ollama.exe)
 *        plus suspicious processes running straight out of %TEMP%
 *        (SUSPICIOUS_TEMP_EXE:<name>).
 *      * Startup hygiene (once at first poll): free space on C:\, OneDrive
 *        folder redirection and a software-OpenGL renderer (gtFallback).
 *
 *    Layer 2 - Compact AI context summary (BuildAiContextSnapshot):
 *      one token-sparing line the AI client appends to the system prompt,
 *      so the model knows what kind of box it lives on and may comment on
 *      hardware, uptime, running tools - and unusual times of day.
 *
 *  Threading model: NO background thread. Poll(...) is called from the
 *  caller's existing loop (the avatar's render thread); internal interval
 *  timers (GetTickCount64 based) make each frame cost practically 0 % CPU.
 *  BuildAiContextSnapshot / property getters may be called from any thread -
 *  every field access is serialized through TMonitor on FLock.
 *
 *  Zero external dependencies beyond: Winapi.Windows, Winapi.ShellAPI,
 *  Winapi.TlHelp32, System.SysUtils, System.Classes, Yutani.GPUInfo.
 *  API entry points that older Winapi translations may lack are declared
 *  locally (unique Yutani* names) so no Delphi version conflict can arise.
 *==============================================================================}

interface

uses
  Winapi.Windows, Winapi.ShellAPI, Winapi.TlHelp32, System.SysUtils,
  System.Classes, Yutani.GPUInfo;

const
  { ---- Layer 0 / Layer 1 poll intervals (ms) -------------------------------
    Power / RAM / CPU run on a 2 s cadence, the fullscreen state on 5 s and
    the process watchdog on 10 s - everything else (the hardware cache and
    the startup hygiene) runs exactly once, at the first Poll call. }
  SYSSENSE_INTERVAL_POWER_MS = 2000;
  SYSSENSE_INTERVAL_FULLSCREEN_MS = 5000;
  SYSSENSE_INTERVAL_PROCESSES_MS = 10000;

  { Reflex thresholds: critical battery at/below 10 % on battery power;
    HIGH_LOAD when free RAM drops under 800 MB or the CPU stays above 92 %
    for more than 5 seconds; LOAD_NORMAL fires again after 10 calm seconds. }
  SYSSENSE_BATTERY_CRITICAL_PCT = 10;
  SYSSENSE_RAM_FLOOR_MB = 800;
  SYSSENSE_CPU_CEILING_PCT = 92;
  SYSSENSE_CPU_HIGH_FOR_MS = 5000;
  SYSSENSE_LOAD_CALM_FOR_MS = 10000;

  { Known dev / 3D background tools the process watchdog reports to the
    snapshot; the display name is what the AI sees, the exe name is what
    the snapshot lists in brackets. }
  SYSSENSE_TOOL_EXES: array[0..4] of string = ('bds.exe', 'blender.exe',
    'obs64.exe', 'Code.exe', 'ollama.exe');
  SYSSENSE_TOOL_NAMES: array[0..4] of string = ('Delphi IDE', 'Blender',
    'OBS', 'VS Code', 'Ollama (local LLM)');

type
  { Reflected user-notification states we treat as "user is busy / in
    fullscreen" (QUNS_BUSY, QUNS_RUNNING_D3D_FULL_SCREEN,
    QUNS_PRESENTATION_MODE). Declared locally with unique member names so
    the unit compiles against every Winapi.ShellAPI translation.
    $Z4 forces the 4-byte storage the Windows API writes - a default
    1-byte Delphi enum would corrupt memory through the out parameter. }
{$Z4}
  TYutaniNotificationState = (
    yqunsNotPresent = 1,
    yqunsBusy = 2,
    yqunsRunningD3dFullScreen = 3,
    yqunsPresentationMode = 4,
    yqunsAcceptsNotifications = 5,
    yqunsQuietTime = 6,
    yqunsApp = 7);
{$Z1}

  { Local WinAPI record / function declarations for entry points whose
    Winapi.Windows translations vary between Delphi versions. The records
    match the SDK layouts exactly (verified against Microsoft Learn). }
  TYutaniPowerStatus = packed record
    ACLineStatus: Byte;
    BatteryFlag: Byte;
    BatteryLifePercent: Byte;
    Reserved1: Byte;
    BatteryLifeTime: DWORD;
    BatteryFullLifeTime: DWORD;
  end;

  TYutaniMemoryStatusEx = packed record
    dwLength: DWORD;
    dwMemoryLoad: DWORD;
    ullTotalPhys: UInt64;
    ullAvailPhys: UInt64;
    ullTotalPageFile: UInt64;
    ullAvailPageFile: UInt64;
    ullTotalVirtual: UInt64;
    ullAvailVirtual: UInt64;
    ullAvailExtendedVirtual: UInt64;
  end;

function YutaniGetSystemPowerStatus(var lpSystemPowerStatus: TYutaniPowerStatus): BOOL; stdcall; external 'kernel32.dll' name 'GetSystemPowerStatus';
function YutaniGlobalMemoryStatusEx(var lpBuffer: TYutaniMemoryStatusEx): BOOL; stdcall; external 'kernel32.dll' name 'GlobalMemoryStatusEx';
function YutaniGetSystemTimes(var lpIdleTime, lpKernelTime, lpUserTime: TFileTime): BOOL; stdcall; external 'kernel32.dll' name 'GetSystemTimes';
function YutaniQueryFullProcessImageNameW(hProcess: THandle; dwFlags: DWORD; lpExeName: PWideChar; var dwSize: DWORD): BOOL; stdcall; external 'kernel32.dll' name 'QueryFullProcessImageNameW';
function YutaniGetDiskFreeSpaceExW(lpDirectoryName: PWideChar; var lpFreeBytesAvailableToCaller, lpTotalNumberOfBytes, lpTotalNumberOfFreeBytes: UInt64): BOOL; stdcall; external 'kernel32.dll' name 'GetDiskFreeSpaceExW';
function YutaniSHQueryUserNotificationState(out pqunsState: TYutaniNotificationState): HResult; stdcall; external 'shell32.dll' name 'SHQueryUserNotificationState';

const
  { OpenProcess right for QueryFullProcessImageNameW (WinBase.h; not present
    in every Winapi.Windows translation). }
  PROCESS_QUERY_LIMITED_INFORMATION_Y = $1000;

type
  { Event fired when the mouse has been touching the avatar (see
    TSkChaos.OnAvatarTouched): 'eye' when the cursor rested in the eye
    zone, 'face' for the rest of the hologram. }
  TAvatarTouchZone = (tzFace, tzEye);

  TYutaniSystemSenses = class(TObject)
  private
    { Serializes every field access between the render thread (Poll) and any
      other thread (BuildAiContextSnapshot / property getters). }
    FLock: TObject;
    { Pending reflex events (queue): Poll hands out one per call. }
    FEvents: TStringList;
    { Interval bookkeeping (GetTickCount64 ms; 0 = stale -> fire at once). }
    FNextPowerPollMS: UInt64;
    FNextFullscreenPollMS: UInt64;
    FNextProcessPollMS: UInt64;
    FHardwareCached: Boolean;
    { ---- Layer 0 state ---------------------------------------------------- }
    FOnBattery: Boolean;
    FBatteryPercent: Integer;          { 0..100, -1 unknown }
    FBatteryCriticalLatched: Boolean;  { one shot until recovery }
    FHighLoadActive: Boolean;
    FHighLoadCalmSinceMS: UInt64;      { 0 = not calm }
    FCpuHighSinceMS: UInt64;           { 0 = CPU not above ceiling }
    FCpuUsagePct: Integer;
    FFreeRamMB: UInt64;
    FTotalRamMB: UInt64;
    FPrevIdle, FPrevKernel, FPrevUser: TFileTime;
    FCpuPrevValid: Boolean;
    { ---- Layer 1 state ---------------------------------------------------- }
    FUserInFullscreen: Boolean;
    FCpuName: string;
    FCores: Integer;
    FOSBuild: string;
    FOSDisplay: string;
    FScreenWidth, FScreenHeight: Integer;
    FGpuRenderer: string;
    { GPU tier exactly as Yutani.GPUInfo classifies it: TGPUQualityTier =
      (gtFallback, gtLowIGPU, gtMidIGPU, gtDedicatedGPU) - the field keeps
      the detected tier so the snapshot can name it without re-reading the
      (immutable after init) caps record. }
    FGpuTier: TGPUQualityTier;
    { BenchmarkTimeMs from the GPUInfo micro-benchmark (ms for 10x 262K
      compute dispatches; -1 = never run). Kept in the Double form the
      record declares, not re-rounded to an Integer score. }
    FGpuComputeScoreMS: Double;
    FHardwareClass: string;
    FHardwareNote: string;
    FActiveTools: string;              { 'Delphi IDE (bds.exe), OBS' }
    FSuspiciousReports: TStringList;  { names already reported this session }
    { ---- Startup hygiene -------------------------------------------------- }
    FDiskFreeGB: Double;
    FOneDriveRedirect: Boolean;
    FSoftwareRenderer: Boolean;
    { Enqueues a reflex event (caller holds FLock). }
    procedure EnqueueEventLocked(const AEvent: string);
    { Layer 0 samplers - all guarded by FLock. }
    procedure SamplePowerLocked(ANowMS: UInt64);
    procedure SampleMemoryCpuLocked(ANowMS: UInt64);
    { Layer 1 samplers - all guarded by FLock. }
    procedure SampleFullscreenLocked;
    procedure SampleProcessesLocked;
    { One-shot hardware detection + startup hygiene (guarded by FLock). }
    procedure DetectHardwareLocked(const AGpuCaps: TGPUCapabilities);
    procedure StartupHygieneLocked(const AGpuCaps: TGPUCapabilities);
    { Formatted uptime in hours/minutes from the raw tick count. }
    function UptimeTextLocked: string;
    { Guarded getters for the public properties. }
    function GetBatteryPercent: Integer;
    function GetCpuUsagePct: Integer;
    function GetFreeRamGB: Double;
    function GetTotalRamGB: Double;
    function GetActiveTools: string;
    function GetHardwareClass: string;
    function GetHardwareNote: string;
    function GetCpuName: string;
  public
    constructor Create;
    destructor Destroy; override;

    { ---- the one and only entry point of the subsumption stack --------------
      Call cyclically from the existing loop (the avatar's render thread):
      internal interval timers decide which layer samples this frame, so a
      call costs practically nothing. Returns True (and the short reflex
      name in AReflexEvent, e.g. 'BATTERY_CRITICAL', 'HIGH_LOAD',
      'SUSPICIOUS_TEMP_EXE:foo.exe', 'ON_BATTERY', 'POWER_AC',
      'LOAD_NORMAL') whenever a STATE CHANGE happened - at most one event
      per call, further queued events surface on the following calls. }
    function Poll(const AGpuCaps: TGPUCapabilities; out AReflexEvent: string): Boolean;

    { ---- Layer 2: compact context summary for the AI ------------------------
      One token-sparing single line (plus the HardwareNote) describing the
      machine, load, power, screen, time of day, active tools and fullscreen
      state. Thread-safe; refresh cheap enough for every system prompt. }
    function BuildAiContextSnapshot(const AGpuCaps: TGPUCapabilities): string;

    { True while SHQueryUserNotificationState reports a busy / D3D fullscreen
      / presentation mode state - the host may dim or calm the avatar. }
    property IsUserInFullscreen: Boolean read FUserInFullscreen;
    { Live Layer 0 values (guarded getters, safe from any thread). }
    property OnBattery: Boolean read FOnBattery;
    property BatteryPercent: Integer read GetBatteryPercent;
    property CpuUsagePct: Integer read GetCpuUsagePct;
    property FreeRamGB: Double read GetFreeRamGB;
    property TotalRamGB: Double read GetTotalRamGB;
    property ActiveTools: string read GetActiveTools;
    property HardwareClass: string read GetHardwareClass;
    property HardwareNote: string read GetHardwareNote;
    property CpuName: string read GetCpuName;
  end;

{ Standalone helper (also usable without the class): classifies the local
  time of day exactly as the snapshot shows it:
  00:00-04:59 'late night / insomnia hours', 05:00-07:59 'very early
  morning', 08:00-11:59 'morning', 12:00-17:59 'afternoon',
  18:00-21:59 'evening', 22:00-23:59 'night'. }
function YutaniTimeOfDayText(out AHour: Integer): string;

{ Weekday in English ('Tuesday') - the AI prompt language; SysUtils'
  LongDayNames would follow the OS locale instead. }
function YutaniWeekdayName(ADate: TDateTime): string;

{ Short tier label for a TGPUQualityTier exactly as Yutani.GPUInfo names
  its classes ('Fallback', 'Low iGPU', 'Mid iGPU', 'Dedicated GPU') - the
  one-line summary the AI snapshot prints as '(Tier: ...)'. The long
  wording (with the parenthetical explanation) lives in the caps record's
  own TierName field, which is not always at hand at the call sites that
  only kept the enum. }
function YutaniGpuTierName(ATier: TGPUQualityTier): string;

implementation

const
  { English weekday names for the snapshot (index = DayOfWeek - 1). }
  YUTANI_DAY_NAMES: array[1..7] of string = ('Sunday', 'Monday', 'Tuesday',
    'Wednesday', 'Thursday', 'Friday', 'Saturday');

  { Character hints per hardware class (spec wording preserved). }
  NOTE_POTATO = 'legacy/slow potato PC (feel free to playfully tease or roast the user about still using this old toaster on startup greeting)';
  NOTE_HIGHEND = 'high-end GPU machine (plenty of compute power to flex)';
  NOTE_MIDRANGE = 'mid-range PC (decent, reliable machine - nothing to roast, but you may acknowledge it)';

{ ---------------------------------------------------------------------------- }
{ small helpers                                                                 }
{ ---------------------------------------------------------------------------- }

function FileTimeToUInt64(const FT: TFileTime): UInt64;
begin
  { TFileTime is dwLowDateTime / dwHighDateTime - little endian, so the
    64-bit value is simply high shl 32 or low. }
  Result := (UInt64(FT.dwHighDateTime) shl 32) or UInt64(FT.dwLowDateTime);
end;

function YutaniWeekdayName(ADate: TDateTime): string;
begin
  Result := YUTANI_DAY_NAMES[DayOfWeek(ADate)];
end;

function YutaniGpuTierName(ATier: TGPUQualityTier): string;
begin
  { Short labels aligned with the TGPUQualityTier order Yutani.GPUInfo
    declares (gtFallback, gtLowIGPU, gtMidIGPU, gtDedicatedGPU); the
    case-based form (no array indexed by the enum) keeps it robust even
    if GPUInfo later grows more members. }
  case ATier of
    gtFallback:
      Result := 'Fallback';
    gtLowIGPU:
      Result := 'Low iGPU';
    gtMidIGPU:
      Result := 'Mid iGPU';
    gtDedicatedGPU:
      Result := 'Dedicated GPU';
  else
    Result := 'Unknown';
  end;
end;

function YutaniTimeOfDayText(out AHour: Integer): string;
var
  Hour, Min, Sec, MSec: Word;
begin
  { HourOf lives in System.DateUtils - decoded locally instead so the unit
    keeps exactly the uses list from the specification. }
  DecodeTime(Now, Hour, Min, Sec, MSec);
  AHour := Hour;
  case AHour of
    0..4: Result := 'late night / insomnia hours';
    5..7: Result := 'very early morning';
    8..11: Result := 'morning';
    12..17: Result := 'afternoon';
    18..21: Result := 'evening';
  else
    Result := 'night';
  end;
end;

{ Registry string read (REG_SZ / REG_EXPAND_SZ) through the plain WinAPI -
  System.Win.Registry is deliberately NOT pulled in (zero-dependency rule).
  KEY_WOW64_64KEY keeps HKLM SOFTWARE reads on the native view. }
function YutaniRegReadString(ARoot: HKEY; const ASubKey, AValueName: string): string;
var
  Key: HKEY;
  Typ, Size: DWORD;
  Buf: array[0..1023] of WideChar;
begin
  Result := '';
  if RegOpenKeyExW(ARoot, PWideChar(ASubKey), 0, KEY_QUERY_VALUE or KEY_WOW64_64KEY, Key) <> ERROR_SUCCESS then
    Exit;
  try
    Size := SizeOf(Buf);
    Typ := 0;
    FillChar(Buf, SizeOf(Buf), 0);
    if (RegQueryValueExW(Key, PWideChar(AValueName), nil, @Typ, @Buf, @Size) = ERROR_SUCCESS)
      and ((Typ = REG_SZ) or (Typ = REG_EXPAND_SZ)) then
      Result := PWideChar(@Buf);
  finally
    RegCloseKey(Key);
  end;
end;

{ ---------------------------------------------------------------------------- }
{ TYutaniSystemSenses                                                            }
{ ---------------------------------------------------------------------------- }

constructor TYutaniSystemSenses.Create;
var
  NowMS: UInt64;
begin
  inherited Create;
  FLock := TObject.Create;
  FEvents := TStringList.Create;
  FSuspiciousReports := TStringList.Create;
  NowMS := UInt64(GetTickCount64);
  { First poll fires every layer immediately (the markers sit one interval
    in the past), afterwards the intervals pace the work. }
  FNextPowerPollMS := NowMS;
  FNextFullscreenPollMS := NowMS;
  FNextProcessPollMS := NowMS;
  FHardwareCached := False;
  { Neutral start state until the first samples land. }
  FOnBattery := False;
  FBatteryPercent := -1;
  FBatteryCriticalLatched := False;
  FHighLoadActive := False;
  FHighLoadCalmSinceMS := 0;
  FCpuHighSinceMS := 0;
  FCpuUsagePct := 0;
  FFreeRamMB := 0;
  FTotalRamMB := 0;
  FCpuPrevValid := False;
  FillChar(FPrevIdle, SizeOf(FPrevIdle), 0);
  FillChar(FPrevKernel, SizeOf(FPrevKernel), 0);
  FillChar(FPrevUser, SizeOf(FPrevUser), 0);
  FUserInFullscreen := False;
  FCores := 0;
  FOSBuild := '';
  FOSDisplay := '';
  FScreenWidth := 0;
  FScreenHeight := 0;
  { gtFallback is the lowest real TGPUQualityTier value (= the GPUInfo
    'no GL 4.3 compute / software renderer' bucket) and therefore the
    correct pre-detection default: before the first Poll the hardware is
    simply not classified yet. }
  FGpuTier := gtFallback;
  FGpuComputeScoreMS := -1;
  FActiveTools := '';
  FDiskFreeGB := -1;
  FOneDriveRedirect := False;
  FSoftwareRenderer := False;
end;

destructor TYutaniSystemSenses.Destroy;
begin
  TMonitor.Enter(FLock);
  try
    FEvents.Free;
    FSuspiciousReports.Free;
    FEvents := nil;
    FSuspiciousReports := nil;
  finally
    TMonitor.Exit(FLock);
  end;
  FLock.Free;
  inherited Destroy;
end;

procedure TYutaniSystemSenses.EnqueueEventLocked(const AEvent: string);
begin
  if (FEvents = nil) or (AEvent = '') then
    Exit;
  FEvents.Add(AEvent);
end;

{ ---- Layer 0 ------------------------------------------------------------------ }

procedure TYutaniSystemSenses.SamplePowerLocked(ANowMS: UInt64);
var
  PS: TYutaniPowerStatus;
  WasOnBattery: Boolean;
  Pct: Integer;
begin
  { GetSystemPowerStatus is cheap and always available; ACLineStatus 0 =
    offline (battery), 1 = AC; BatteryLifePercent 255 = unknown. The
    transitions fire as reflex events exactly once per state change. }
  FillChar(PS, SizeOf(PS), 0);
  if not YutaniGetSystemPowerStatus(PS) then
    Exit;
  WasOnBattery := FOnBattery;
  FOnBattery := PS.ACLineStatus = 0;
  if PS.BatteryLifePercent <= 100 then
    Pct := PS.BatteryLifePercent
  else
    Pct := -1;
  FBatteryPercent := Pct;
  if FOnBattery <> WasOnBattery then
  begin
    if FOnBattery then
      EnqueueEventLocked('ON_BATTERY')
    else
      EnqueueEventLocked('POWER_AC');
  end;
  { Critical battery: latches once at <= 10 % on battery and re-arms only
    after the battery recovers above 20 % or the charger returns. }
  if FOnBattery and (Pct >= 0) and (Pct <= SYSSENSE_BATTERY_CRITICAL_PCT) then
  begin
    if not FBatteryCriticalLatched then
    begin
      FBatteryCriticalLatched := True;
      EnqueueEventLocked('BATTERY_CRITICAL');
    end;
  end
  else if (not FOnBattery) or (Pct > SYSSENSE_BATTERY_CRITICAL_PCT + 10) then
    FBatteryCriticalLatched := False;
end;

procedure TYutaniSystemSenses.SampleMemoryCpuLocked(ANowMS: UInt64);
var
  MS: TYutaniMemoryStatusEx;
  Idle, Kernel, User: TFileTime;
  DIdle, DKernel, DUser, Busy, Total: UInt64;
  Usage: Integer;
  RamLow: Boolean;
begin
  { RAM snapshot: free / total physical in MB (GB formatting happens in the
    summary builder). }
  FillChar(MS, SizeOf(MS), 0);
  MS.dwLength := SizeOf(MS);
  if YutaniGlobalMemoryStatusEx(MS) then
  begin
    FFreeRamMB := MS.ullAvailPhys div (1024 * 1024);
    FTotalRamMB := MS.ullTotalPhys div (1024 * 1024);
  end;
  { CPU usage: GetSystemTimes delta between two polls. Kernel time INCLUDES
    idle time, so busy = (Kernel - Idle) + User and the base is
    Kernel + User. First sample only primes the baseline (no percentage). }
  if not YutaniGetSystemTimes(Idle, Kernel, User) then
    Exit;
  if FCpuPrevValid then
  begin
    DIdle := FileTimeToUInt64(Idle) - FileTimeToUInt64(FPrevIdle);
    DKernel := FileTimeToUInt64(Kernel) - FileTimeToUInt64(FPrevKernel);
    DUser := FileTimeToUInt64(User) - FileTimeToUInt64(FPrevUser);
    if DKernel > DIdle then
    begin
      Busy := (DKernel - DIdle) + DUser;
      Total := DKernel + DUser;
      if Total > 0 then
      begin
        Usage := Integer((Busy * 100) div Total);
        if Usage < 0 then
          Usage := 0;
        if Usage > 100 then
          Usage := 100;
        FCpuUsagePct := Usage;
      end;
    end;
  end;
  FPrevIdle := Idle;
  FPrevKernel := Kernel;
  FPrevUser := User;
  FCpuPrevValid := True;

  { HIGH_LOAD subsumption: RAM under the floor fires immediately; CPU above
    the ceiling must persist for > SYSSENSE_CPU_HIGH_FOR_MS. The active state
    clears (LOAD_NORMAL) after SYSSENSE_LOAD_CALM_FOR_MS of calm values. }
  RamLow := (FFreeRamMB > 0) and (FFreeRamMB < SYSSENSE_RAM_FLOOR_MB);
  if FCpuUsagePct > SYSSENSE_CPU_CEILING_PCT then
  begin
    if FCpuHighSinceMS = 0 then
      FCpuHighSinceMS := ANowMS;
    FHighLoadCalmSinceMS := 0;
  end
  else
  begin
    FCpuHighSinceMS := 0;
    if FHighLoadCalmSinceMS = 0 then
      FHighLoadCalmSinceMS := ANowMS;
  end;
  if (not FHighLoadActive) and
     (RamLow or ((FCpuHighSinceMS > 0) and (ANowMS - FCpuHighSinceMS > SYSSENSE_CPU_HIGH_FOR_MS))) then
  begin
    FHighLoadActive := True;
    EnqueueEventLocked('HIGH_LOAD');
  end
  else if FHighLoadActive and (not RamLow) and (FCpuUsagePct <= SYSSENSE_CPU_CEILING_PCT)
    and (FHighLoadCalmSinceMS > 0) and (ANowMS - FHighLoadCalmSinceMS > SYSSENSE_LOAD_CALM_FOR_MS) then
  begin
    FHighLoadActive := False;
    FHighLoadCalmSinceMS := 0;
    EnqueueEventLocked('LOAD_NORMAL');
  end;
end;

{ ---- Layer 1 ------------------------------------------------------------------ }

procedure TYutaniSystemSenses.SampleFullscreenLocked;
var
  State: TYutaniNotificationState;
  Busy: Boolean;
begin
  { QUNS_BUSY / QUNS_RUNNING_D3D_FULL_SCREEN / QUNS_PRESENTATION_MODE all
    mean "user is occupied" - a signal the host can use to dim or calm the
    avatar. Everything else (including a failed call) leaves the flag. }
  if Failed(YutaniSHQueryUserNotificationState(State)) then
    Exit;
  Busy := (State = yqunsBusy) or (State = yqunsRunningD3dFullScreen)
    or (State = yqunsPresentationMode);
  FUserInFullscreen := Busy;
end;

procedure TYutaniSystemSenses.SampleProcessesLocked;
var
  Snap: THandle;
  Entry: TProcessEntry32W;
  Res: BOOL;
  ExeName, Path: string;
  I: Integer;
  Lower: string;
  Tools: TStringList;
  Proc: THandle;
  Buf: array[0..MAX_PATH] of WideChar;
  Size: DWORD;
  TempPrefix: string;
begin
  { Process watchdog: one snapshot walk every ~10 s.
    1) known dev / 3D tools -> FActiveTools ('Delphi IDE (bds.exe), OBS'),
    2) processes whose image runs straight out of %TEMP% ->
       SUSPICIOUS_TEMP_EXE:<name> (reported once per name per session - a
       long-running offender must not spam the reflex queue).
    The full image path comes from OpenProcess +
    QueryFullProcessImageNameW; SYSTEM processes deny the right and are
    skipped - a temp-dweller runs under the user account anyway. }
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if Snap = INVALID_HANDLE_VALUE then
    Exit;
  Tools := TStringList.Create;
  try
    FillChar(Entry, SizeOf(Entry), 0);
    Entry.dwSize := SizeOf(Entry);
    Res := Process32FirstW(Snap, Entry);
    while Res do
    begin
      ExeName := Entry.szExeFile;
      if (ExeName <> '') and (not SameText(ExeName, ExtractFileName(ParamStr(0)))) then
      begin
        Lower := LowerCase(ExeName);
        for I := Low(SYSSENSE_TOOL_EXES) to High(SYSSENSE_TOOL_EXES) do
          if Lower = LowerCase(SYSSENSE_TOOL_EXES[I]) then
          begin
            if Tools.IndexOf(SYSSENSE_TOOL_NAMES[I] + ' (' + ExeName + ')') < 0 then
              Tools.Add(SYSSENSE_TOOL_NAMES[I] + ' (' + ExeName + ')');
            Break;
          end;
        { Suspicious %TEMP% check only for processes we can open. }
        Proc := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION_Y, False, Entry.th32ProcessID);
        if Proc <> 0 then
        try
          Size := Length(Buf);
          FillChar(Buf, SizeOf(Buf), 0);
          if YutaniQueryFullProcessImageNameW(Proc, 0, @Buf[0], Size) then
          begin
            SetString(Path, PWideChar(@Buf[0]), Size);
            TempPrefix := LowerCase(IncludeTrailingPathDelimiter(GetEnvironmentVariable('TEMP')));
            if (TempPrefix <> '\') and (TempPrefix <> '') and
               (Pos(TempPrefix, LowerCase(Path)) = 1) then
            begin
              if FSuspiciousReports.IndexOf(Lower) < 0 then
              begin
                FSuspiciousReports.Add(Lower);
                EnqueueEventLocked('SUSPICIOUS_TEMP_EXE:' + ExeName);
              end;
            end;
          end;
        finally
          CloseHandle(Proc);
        end;
      end;
      Res := Process32NextW(Snap, Entry);
    end;
    FActiveTools := Tools.CommaText;
  finally
    Tools.Free;
    CloseHandle(Snap);
  end;
end;

procedure TYutaniSystemSenses.DetectHardwareLocked(const AGpuCaps: TGPUCapabilities);
var
  SI: TSystemInfo;
  Cores, RamGB100: Integer;
  RamGB, Score: Double;
begin
  { CPU model string: HKLM\HARDWARE\DESCRIPTION\System\CentralProcessor\0
    \ProcessorNameString (the one and only authoritative local source - no
    WMI, no external tools). }
  FCpuName := Trim(YutaniRegReadString(HKEY_LOCAL_MACHINE,
    'HARDWARE\DESCRIPTION\System\CentralProcessor\0', 'ProcessorNameString'));
  if FCpuName = '' then
    FCpuName := 'Unknown CPU';
  FillChar(SI, SizeOf(SI), 0);
  GetSystemInfo(SI);
  FCores := Integer(SI.dwNumberOfProcessors);
  { OS build: CurrentBuildNumber (+ DisplayVersion since Win10 20H2, e.g.
    'Win 11 23H2 (build 22631)'). }
  FOSBuild := YutaniRegReadString(HKEY_LOCAL_MACHINE,
    'SOFTWARE\Microsoft\Windows NT\CurrentVersion', 'CurrentBuildNumber');
  FOSDisplay := YutaniRegReadString(HKEY_LOCAL_MACHINE,
    'SOFTWARE\Microsoft\Windows NT\CurrentVersion', 'DisplayVersion');
  FScreenWidth := GetSystemMetrics(SM_CXSCREEN);
  FScreenHeight := GetSystemMetrics(SM_CYSCREEN);
  { Total RAM in GB with one decimal resolution. }
  RamGB100 := Integer((FTotalRamMB * 100 + 512) div 1024);
  RamGB := RamGB100 / 100;
  FGpuRenderer := AGpuCaps.Renderer;
  FGpuTier := AGpuCaps.QualityTier;
  FGpuComputeScoreMS := AGpuCaps.BenchmarkTimeMs;
  { Honest classification: GPU tier first (the renderer string is the most
    reliable signal), then CPU cores / RAM as sanity floors. A 'High' tier
    with a 2-core / 4 GB host is still no workstation - and a potato GPU on
    a 16 GB machine stays a potato. The tier ladder mirrors the real
    TGPUQualityTier order: gtFallback = software / no-compute potato,
    gtLowIGPU = weak iGPU, gtMidIGPU = balanced, gtDedicatedGPU = fast. }
  Cores := FCores;
  Score := 0;
  if FGpuTier = gtFallback then
    Score := Score - 4
  else if FGpuTier = gtLowIGPU then
    Score := Score - 2
  else if FGpuTier = gtDedicatedGPU then
    Score := Score + 3;
  if Cores >= 8 then
    Score := Score + 1
  else if Cores <= 2 then
    Score := Score - 1;
  if RamGB >= 16 then
    Score := Score + 1
  else if RamGB < 4 then
    Score := Score - 1;
  if Score <= -2 then
    FHardwareClass := 'potato/legacy (slow) PC - honestly, an old toaster'
  else if Score >= 3 then
    FHardwareClass := 'high-end workstation'
  else
    FHardwareClass := 'mid-range PC';
  { Character hint per class (spec wording preserved verbatim). }
  if (FGpuTier = gtFallback) or (FGpuTier = gtLowIGPU) or (Score <= -2) then
    FHardwareNote := NOTE_POTATO
  else if FGpuTier = gtDedicatedGPU then
    FHardwareNote := NOTE_HIGHEND
  else
    FHardwareNote := NOTE_MIDRANGE;
end;

procedure TYutaniSystemSenses.StartupHygieneLocked(const AGpuCaps: TGPUCapabilities);
var
  FreeAvail, Total, TotalFree: UInt64;
  Desktop: string;
begin
  { One-shot startup diagnostics - they only feed the AI snapshot, never a
    reflex: free space on C:\, OneDrive folder redirection in the user
    profile and whether the GPU detection landed on a software renderer
    (gtFallback / IsSoftwareAdapter = llvmpipe / GDI class - worth a dry
    remark). }
  if YutaniGetDiskFreeSpaceExW('C:\', FreeAvail, Total, TotalFree) then
    FDiskFreeGB := Round((TotalFree / (1024.0 * 1024.0 * 1024.0)) * 10) / 10
  else
    FDiskFreeGB := -1;
  Desktop := YutaniRegReadString(HKEY_CURRENT_USER,
    'Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders', 'Desktop');
  FOneDriveRedirect := Pos('OneDrive', Desktop) > 0;
  FSoftwareRenderer := (AGpuCaps.QualityTier = gtFallback) or AGpuCaps.IsSoftwareAdapter;
end;

function TYutaniSystemSenses.UptimeTextLocked: string;
var
  UpMS: UInt64;
  H, M: Integer;
begin
  UpMS := UInt64(GetTickCount64);
  H := Integer(UpMS div 3600000);
  M := Integer((UpMS mod 3600000) div 60000);
  if H > 0 then
    Result := Format('%dh %dm', [H, M])
  else
    Result := Format('%dm', [M]);
end;

{ ---- public entry points ------------------------------------------------------- }

function TYutaniSystemSenses.Poll(const AGpuCaps: TGPUCapabilities; out AReflexEvent: string): Boolean;
var
  NowMS: UInt64;
begin
  Result := False;
  AReflexEvent := '';
  NowMS := UInt64(GetTickCount64);
  TMonitor.Enter(FLock);
  try
    if not FHardwareCached then
    begin
      { The total RAM the classifier needs comes from the Layer 0 sampler -
        prime it once here so DetectHardwareLocked sees a real value. }
      SampleMemoryCpuLocked(NowMS);
      DetectHardwareLocked(AGpuCaps);
      StartupHygieneLocked(AGpuCaps);
      FHardwareCached := True;
    end;
    if (NowMS - FNextPowerPollMS) >= SYSSENSE_INTERVAL_POWER_MS then
    begin
      FNextPowerPollMS := NowMS;
      SamplePowerLocked(NowMS);
      SampleMemoryCpuLocked(NowMS);
    end;
    if (NowMS - FNextFullscreenPollMS) >= SYSSENSE_INTERVAL_FULLSCREEN_MS then
    begin
      FNextFullscreenPollMS := NowMS;
      SampleFullscreenLocked;
    end;
    if (NowMS - FNextProcessPollMS) >= SYSSENSE_INTERVAL_PROCESSES_MS then
    begin
      FNextProcessPollMS := NowMS;
      SampleProcessesLocked;
    end;
    if (FEvents <> nil) and (FEvents.Count > 0) then
    begin
      AReflexEvent := FEvents[0];
      FEvents.Delete(0);
      Result := True;
    end;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniSystemSenses.BuildAiContextSnapshot(const AGpuCaps: TGPUCapabilities): string;
var
  Cpu, Renderer, TierName, HWClass, HWNote, OS, Up, Tools: string;
  RamGB, FreeGB: Double;
  Pct, H, CpuPct: Integer;
  OnBat, FS: Boolean;
  Power, TimeTxt, ScreenTxt, Extra: string;
  Build, Display: string;
  DiskGB: Double;
  OneDrive, SoftGL: Boolean;
begin
  TMonitor.Enter(FLock);
  try
    { Copy everything under the lock, format after the release - the string
      building (Format calls) must not extend the critical section. NOTE:
      every value is copied from the FIELD here (never from the guarded
      properties - their TMonitor.Enter would re-enter on the same thread
      and, worse, read half a second later than this snapshot). }
    Cpu := FCpuName;
    Renderer := FGpuRenderer;
    if Renderer = '' then
      Renderer := AGpuCaps.Renderer;
    { Tier name: GPUInfo already formats it ('Fallback (CPU / Software /
      No GL 4.3 Compute)', 'Dedicated / High-Speed GPU', ...) - take the
      detected field, fall back to the caps record's TierName when the
      one-shot detection has not cached a tier yet (constructor default
      gtFallback with an empty renderer means 'not classified'). }
    TierName := YutaniGpuTierName(FGpuTier);
    if (FGpuTier = gtFallback) and (AGpuCaps.QualityTier <> gtFallback) then
      TierName := AGpuCaps.TierName;
    HWClass := FHardwareClass;
    HWNote := FHardwareNote;
    Build := FOSBuild;
    Display := FOSDisplay;
    if FTotalRamMB > 0 then
      RamGB := FTotalRamMB / 1024
    else
      RamGB := 0;
    FreeGB := FFreeRamMB / 1024;
    Pct := FBatteryPercent;
    OnBat := FOnBattery;
    FS := FUserInFullscreen;
    Tools := FActiveTools;
    CpuPct := FCpuUsagePct;
    ScreenTxt := Format('%dx%d', [FScreenWidth, FScreenHeight]);
    DiskGB := FDiskFreeGB;
    OneDrive := FOneDriveRedirect;
    SoftGL := FSoftwareRenderer;
    Up := UptimeTextLocked;
  finally
    TMonitor.Exit(FLock);
  end;

  if OnBat then
  begin
    if Pct >= 0 then
      Power := Format('Battery %d%%', [Pct])
    else
      Power := 'Battery (level unknown)';
  end
  else
    Power := 'AC power';

  TimeTxt := YutaniTimeOfDayText(H);
  { TimeTxt is never '' (the case covers 0..23), the guard keeps the
    snapshot safe against a future gap in the classification anyway. }
  if TimeTxt = '' then
    TimeTxt := 'unknown time of day';
  if (Build <> '') and (Display <> '') then
    OS := 'Win ' + Display + ' (build ' + Build + ')'
  else if Build <> '' then
    OS := 'Windows build ' + Build
  else
    OS := 'Windows';

  Extra := '';
  if DiskGB >= 0 then
    Extra := Extra + Format(', C: %.1fGB free', [DiskGB]);
  if OneDrive then
    Extra := Extra + ', OneDrive folder redirect';
  if SoftGL then
    Extra := Extra + ', SOFTWARE GL renderer (!)';
  if Extra <> '' then
    Extra := ' | Startup:' + Extra;

  Result := '[SYSTEM_SENSES] Hardware: ' + Cpu + ', ' +
    Format('%.0f', [RamGB]) + 'GB RAM, ' + Renderer +
    ' (Tier: ' + TierName + ' -> ' + HWClass + ')' +
    ' | OS: ' + OS + ', uptime ' + Up +
    ' | Load: CPU ' + IntToStr(CpuPct) + '%, Free RAM ' +
    Format('%.1f', [FreeGB]) + 'GB' +
    ' | Power: ' + Power +
    ' | Screen: ' + ScreenTxt +
    ' | Time: ' + FormatDateTime('hh:nn', Now) + ' (' + YutaniWeekdayName(Now) + ', ' + TimeTxt + ')' +
    ' | Active tools: ' + Tools +
    ' | Fullscreen: ' + LowerCase(BoolToStr(FS, True)) +
    Extra +
    ' | HardwareNote: "' + HWNote + '"';
end;

{ ---- guarded getters ---------------------------------------------------------- }

function TYutaniSystemSenses.GetBatteryPercent: Integer;
begin
  TMonitor.Enter(FLock);
  try
    Result := FBatteryPercent;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniSystemSenses.GetCpuUsagePct: Integer;
begin
  TMonitor.Enter(FLock);
  try
    Result := FCpuUsagePct;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniSystemSenses.GetFreeRamGB: Double;
begin
  TMonitor.Enter(FLock);
  try
    Result := FFreeRamMB / 1024;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniSystemSenses.GetTotalRamGB: Double;
begin
  TMonitor.Enter(FLock);
  try
    Result := FTotalRamMB / 1024;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniSystemSenses.GetActiveTools: string;
begin
  TMonitor.Enter(FLock);
  try
    Result := FActiveTools;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniSystemSenses.GetHardwareClass: string;
begin
  TMonitor.Enter(FLock);
  try
    Result := FHardwareClass;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniSystemSenses.GetHardwareNote: string;
begin
  TMonitor.Enter(FLock);
  try
    Result := FHardwareNote;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniSystemSenses.GetCpuName: string;
begin
  TMonitor.Enter(FLock);
  try
    Result := FCpuName;
  finally
    TMonitor.Exit(FLock);
  end;
end;

end.
