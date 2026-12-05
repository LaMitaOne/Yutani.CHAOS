unit Yutani.Webcam;
{$POINTERMATH ON}
{==============================================================================*
 *  Yutani C.H.A.O.S. - Zero-Dependency Windows Webcam Module
 *------------------------------------------------------------------------------
 *  Module : Yutani.Webcam
 *  Type   : Local webcam access + real-time face tracking + snapshot encoder
 *  Author : Lara Miriam Tamy Reschke / LamitaOne
 *------------------------------------------------------------------------------
 *  Description:
 *  ZERO external dependencies: no DLLs ship with the app, no third-party
 *  units - the module talks to the plain Win32 Video-for-Windows capture
 *  stack that every Windows ships (avicap32.dll / WM_CAP_* messages) with
 *  its own import declaration. The capture window is a HIDDEN 1x1 top-level
 *  window (WS_POPUP, never WS_VISIBLE) living on a dedicated worker thread
 *  with its own message pump, so the VFW driver keeps streaming frames
 *  (capSetCallbackOnFrame / WM_CAP_SET_CALLBACK_FRAME) while the FMX main
 *  thread stays untouched. Preview is switched on purely to keep the frame
 *  callback fed - nothing is ever painted, the window is 1x1 and invisible.
 *
 *  Local real-time face tracking (FaceFollowEnabled) analyses every incoming
 *  frame downscaled to 160x120 in PURE Delphi: fast YCbCr skin detection
 *  (77 <= Cb <= 127 and 133 <= Cr <= 173, full-range BT.601 fixed point)
 *  fused with a motion-weighted centroid ("Hautton- + Bewegungs-Schwerpunkt"
 *  - moving skin pixels weigh 3x, so a moving face dominates a busy static
 *  background), hysteresis on the skin-pixel count, and an EMA filter for
 *  smooth positions. Public state: HasFace, FaceNormX / FaceNormY
 *  (-1.0 .. +1.0, X horizontally MIRRORED like a mirror: the user moving to
 *  their own left reads FaceNormX < 0) and MotionDelta (0..1, EMA-smoothed
 *  fraction of pixels whose luma changed).
 *
 *  On-demand snapshots (CaptureFrameBase64) return the NEWEST full-resolution
 *  frame as 'data:image/jpeg;base64,...' (JPEG quality 75 through
 *  TBitmapSurface + TBitmapCodecManager, proportional downscale to
 *  AMaxWidth). If the camera is not running it is started for exactly one
 *  frame and stopped right after - the webcam LED only blinks for the
 *  snapshot. Start / Stop are thread-safe (TCriticalSection on the shared
 *  state, a second lock serializing the device open/close handshake) and
 *  Stop always disconnects the driver and destroys the capture window, so
 *  the device is cleanly released for other applications.
 *==============================================================================}

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Classes,
  System.SyncObjs, System.Math, System.NetEncoding, System.UITypes,
  FMX.Graphics, FMX.Surfaces;

const
  { ---- Video for Windows (vfw.h) ------------------------------------------
    Declared HERE (Winapi.Windows does not carry the AVICAP range) - that is
    the whole point of "zero dependency": avicap32.dll is loaded by the
    Windows loader through the external declaration below, no shipping DLL,
    no VFW translation unit. Values verified against vfw.h
    (WM_CAP_START = WM_USER). }
  WM_CAP_START = WM_USER;
  WM_CAP_SET_CALLBACK_STATUS = WM_CAP_START + 3;   { driver status text }
  WM_CAP_SET_CALLBACK_FRAME = WM_CAP_START + 5;    { per-frame callback }
  WM_CAP_DRIVER_CONNECT = WM_CAP_START + 10;       { bind capture driver }
  WM_CAP_DRIVER_DISCONNECT = WM_CAP_START + 11;    { release the device }
  WM_CAP_GET_VIDEOFORMAT = WM_CAP_START + 44;      { query BITMAPINFOHEADER }
  WM_CAP_SET_VIDEOFORMAT = WM_CAP_START + 45;
  WM_CAP_SET_PREVIEW = WM_CAP_START + 50;          { keep frames flowing }
  WM_CAP_SET_PREVIEWRATE = WM_CAP_START + 52;      { ms between frames }
  WM_CAP_SET_SCALE = WM_CAP_START + 53;
  WM_CAP_GET_STATUS = WM_CAP_START + 54;
  WM_CAP_GRAB_FRAME_NOSTOP = WM_CAP_START + 61;    { force one frame now }

  { avicap32 window property carrying the TYutaniWebcam owner pointer so the
    static stdcall callbacks can find their object. Window PROPERTIES (not
    GWLP_USERDATA - avicap owns that slot) are app-private by definition. }
  YUTANI_CAM_PROP = 'YutaniWebcamOwner';
  { Worker-thread commands (thread messages, hwnd = 0). }
  YW_CMD_START = WM_APP + $60;
  YW_CMD_STOP = WM_APP + $61;
  YW_CMD_QUIT = WM_APP + $62;
  { Analysis grid - every frame is downscaled to 160x120 before the pure
    Delphi skin/motion pass (spec); 19200 pixels cost well under 0.5 ms. }
  CAM_ANA_W = 160;
  CAM_ANA_H = 120;
  { Face-pixel hysteresis (of 19200 analysis pixels): a blob needs ~1.8% skin
    pixels to count as a face and drops out below ~1.3%, so noise at the
    threshold never flickers HasFace. }
  CAM_SKIN_ON = 350;
  CAM_SKIN_OFF = 250;
  { A blob covering > ~55% of the frame is a wall / lamp, not a face. }
  CAM_SKIN_MAX = 11000;
  { Moving-skin pixels needed before the motion centroid takes over from the
    plain skin centroid. }
  CAM_MOVING_MIN = 80;
  { Per-pixel luma difference that counts as "moving". }
  CAM_MOTION_LUMA = 14;
  { EMA factors: position 0.30 per analysis frame (~15 fps -> ~0.25 s time
    constant), motion 0.35. A jump larger than 0.5 (normalized) after a
    reacquisition snaps instead of sweeping - a lost-and-found face should
    not glide across the whole room. }
  CAM_EMA_POS = 0.30;
  CAM_EMA_MOTION = 0.35;
  CAM_SNAP_DIST = 0.5;
  { Default JPEG quality for the snapshot encoder (spec: 75). }
  CAM_JPEG_QUALITY = 75;

type
  { vfw.h VIDEOHDR - the buffer description handed to the frame callback. }
  PVCapVideoHdr = ^TCapVideoHdr;

  TCapVideoHdr = record
    lpData: PByte;                { pointer to the locked data buffer }
    dwBufferLength: DWORD;        { length of the data buffer }
    dwBytesUsed: DWORD;           { bytes actually used }
    dwTimeCaptured: DWORD;        { milliseconds from start of stream }
    dwUser: NativeUInt;           { user-specific data (DWORD_PTR) }
    dwFlags: DWORD;               { VHDR_DONE ... }
    dwReserved: array[0..3] of NativeUInt;
  end;
  { Forward - the worker needs the owner pointer. }
  TYutaniWebcam = class;
  { ---- Worker thread ------------------------------------------------------
    Owns the hidden 1x1 avicap capture window AND its message pump. VFW is a
    message-driven API: the capture window only streams while its creating
    thread pumps messages, hence the dedicated thread instead of borrowing
    the FMX main loop. Commands arrive as thread messages (PostThreadMessage)
    from any caller thread; the handshake back happens through FCmdDoneEvent
    on the webcam. }
  TYutaniCamWorker = class(TThread)
  private
    FOwner: TYutaniWebcam;
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TYutaniWebcam);
  end;
  {$SCOPEDENUMS OFF}
  TYutaniWebcam = class(TObject)
  private
    { ---- locks / events ----------------------------------------------------
      FLock guards EVERY shared field below (callback thread writes, render
      thread / main thread / capture threads read - each hold is < 1 ms).
      FStartLock serializes the whole Start/Stop device handshake so two
      threads can never open the driver twice. Lock order is strictly
      FStartLock -> FLock, never the reverse (the frame callback takes FLock
      alone), so no deadlock is possible. }
    FLock: TCriticalSection;
    FStartLock: TCriticalSection;
    FWorkerReadyEvent: TEvent;    { worker's message queue exists }
    FCmdDoneEvent: TEvent;       { Start/Stop command finished }
    { ---- worker-thread-owned (no lock) -------------------------------------- }
    FCapWnd: HWND;                { hidden 1x1 capture window }
    FFormatInfo: TBytes;          { BITMAPINFOHEADER of the stream }
    { ---- shared state (FLock) ---------------------------------------------- }
    FWorker: TYutaniCamWorker;
    FRunning: Boolean;
    FShutdown: Boolean;
    FActiveCaptures: Integer;     { in-flight capture sessions (destructor) }
    FCmdResult: Boolean;          { handshake result (event = barrier) }
    FFaceFollowEnabled: Boolean;
    FFrameW, FFrameH: Integer;    { native stream format }
    FFrameStride: Integer;        { DWORD-aligned bytes per row }
    FFrameBytesPP: Integer;       { 3 or 4 }
    FFrameBottomUp: Boolean;      { biHeight > 0 }
    FFrameCount: Integer;
    FLastFrame: TBytes;           { newest full frame (native res) }
    FPrevLuma: TBytes;            { CAM_ANA_W*CAM_ANA_H luma history }
    FHasFace: Boolean;
    FFaceNormX, FFaceNormY: Single;
    FMotionDelta: Single;
    FRawX, FRawY: Double;         { pre-EMA centroid (normalized) }
    FFaceEverSeen: Boolean;       { EMA warm-up / snap decision }
    FLastStatus: string;          { driver status text (diagnostics) }
    FFourCC: Cardinal;
    { Property accessors (all FLock-guarded). }
    function GetRunning: Boolean;
    function GetFaceFollowEnabled: Boolean;
    procedure SetFaceFollowEnabled(const Value: Boolean);
    function GetHasFace: Boolean;
    function GetFaceNormX: Single;
    function GetFaceNormY: Single;
    function GetMotionDelta: Single;
    function GetLastStatus: string;
    { Worker-side command bodies (called ON the worker thread from its
      message pump): create/connect or disconnect/destroy the capture
      window, then signal FCmdDoneEvent. }
    procedure WorkerStartCommand(ADeviceIndex: Integer);
    procedure WorkerStopCommand;
    { Raw VFW driver open - returns False when the device index does not
      connect, the format is unsupported (only plain 24/32-bpp BI_RGB is
      handled, which is what VFW preview negotiates) or the window cannot
      be created. On failure everything opened so far is torn down again. }
    function DoConnectDevice(ADeviceIndex: Integer): Boolean;
    { Per-frame entry from the static callback (worker thread): copies the
      native frame, runs the 160x120 analysis, updates the tracking state. }
    procedure HandleFrame(VHdr: PVCapVideoHdr);
    { Pure-Delphi 160x120 analysis: skin mask + weighted centroids + luma
      motion -> HasFace / FaceNormX / FaceNormY / MotionDelta. }
    procedure RunFaceAnalysis;
    { Resolve the analysis row Y (0..CAM_ANA_H-1) to the source row pointer
      inside FLastFrame (nearest sampling, orientation-aware). }
    function AnalysisRow(ARow: Integer): PByte;
    { Raw frame -> TBitmap -> TBitmapSurface -> TBitmapCodecManager JPEG
      (quality CAM_JPEG_QUALITY) -> base64 data URL. Runs on the CALLING
      thread; '' on any failure so callers degrade to a plain-text request. }
    class function EncodeFrameJpegBase64(const AFrame: TBytes; AW, AH, AStride, ABytesPP: Integer; ABottomUp: Boolean; AMaxWidth: Integer): string;
    { Tear the worker down (post quit, join, free) - caller holds FStartLock. }
    procedure FreeWorker;
  public
    { Creates the locks/events; no device is touched until Start. }
    constructor Create;
    destructor Destroy; override;

    { ---- device control (thread-safe) -------------------------------------- }
    { Opens capture device ADeviceIndex (0 = first camera). Idempotent: True
      immediately when already running. The worker thread + hidden 1x1
      window + frame callback + preview stream spin up on demand; False
      leaves no half-open state behind. }
    function Start(ADeviceIndex: Integer = 0): Boolean;
    { Disconnects the driver, destroys the capture window, joins and frees
      the worker thread - the camera device is cleanly released (other
      applications can open it right away). Safe to call when not running. }
    procedure Stop;
    { Marks a capture SESSION (brackets FActiveCaptures, checks FShutdown).
      Used by long-lived background capture loops (auto-watch) so Destroy
      can wait for them before releasing the object. False = shutting down. }
    function BeginSession: Boolean;
    procedure EndSession;
    { Flags shutdown and waits (max AMaxWaitMs) until every session /
      capture finished. Call before freeing from a non-owner context. }
    procedure ShutdownAndWait(AMaxWaitMs: Cardinal = 4500);

    { ---- on-demand snapshot ------------------------------------------------- }
    { Returns the NEWEST webcam frame as 'data:image/jpeg;base64,...'
      (JPEG quality 75, proportionally downscaled to AMaxWidth pixels wide).
      When the camera is not running it is started for exactly one frame
      and stopped again - a pure on-demand call makes the webcam LED blink
      for the snapshot and nothing else. '' on any failure (no camera,
      unsupported format, encoder error) - callers then send plain text. }
    function CaptureFrameBase64(AMaxWidth: Integer = 640): string;

    { ---- tracking state ------------------------------------------------------ }
    { Single-lock combined read for per-frame consumers (the avatar's render
      thread): Result = camera running; AHasFace/AFollowEnabled/ANorm* are
      the current tracking snapshot, AMotionDelta the smoothed scene change.
      False leaves the out params zeroed. }
    function FaceSnapshot(out AHasFace, AFollowEnabled: Boolean; out ANormX, ANormY, AMotionDelta: Single): Boolean;

    { True while the capture device is open and streaming. }
    property Running: Boolean read GetRunning;
    { Local face-follow master switch - gates ONLY the local tracking
      analysis result (HasFace / FaceNorm*), never the frame delivery. }
    property FaceFollowEnabled: Boolean read GetFaceFollowEnabled write SetFaceFollowEnabled;
    { Face present in the current frame (hysteresis-filtered). }
    property HasFace: Boolean read GetHasFace;
    { Smoothed face position, -1.0 .. +1.0. X is MIRRORED like a mirror: the
      user moving to their own left gives FaceNormX < 0 (so an avatar
      looking "at" that value naturally turns left with the user). Y: +1 =
      face at the top frame edge, -1 = bottom. }
    property FaceNormX: Single read GetFaceNormX;
    property FaceNormY: Single read GetFaceNormY;
    { EMA-smoothed fraction (0..1) of analysis pixels whose luma changed
      since the previous frame - a cheap "something moved in the room"
      signal for the auto-watch quota saver. }
    property MotionDelta: Single read GetMotionDelta;
    { Frames delivered since the last Start (diagnostics). }
    property FrameCount: Integer read FFrameCount;
    { Last VFW driver status text (connect errors, "device in use", ...). }
    property LastStatus: string read GetLastStatus;
  end;
{ Raw VFW import - the ONLY OS touch point of this unit (zero extra DLLs:
  avicap32.dll is a Windows system component resolved by the loader). }
function capCreateCaptureWindowA(lpszWindowName: PAnsiChar; dwStyle: DWORD; x, y, nWidth, nHeight: Integer; hwndParent: HWND; nID: Integer): HWND; stdcall; external 'avicap32.dll' name 'capCreateCaptureWindowA';

implementation
{ ---- static VFW callbacks ---------------------------------------------------
  vfw.h prototypes are LRESULT (CALLBACK*)(HWND, LPVIDEOHDR) /
  (HWND, int, LPCSTR) - stdcall. The owner is recovered from the window
  property YUTANI_CAM_PROP (set right after window creation). }

function YutaniCapFrameCallback(Wnd: HWND; VHdr: PVCapVideoHdr): LRESULT; stdcall;
var
  Cam: TYutaniWebcam;
begin
  Result := 0;
  Cam := TYutaniWebcam(GetProp(Wnd, YUTANI_CAM_PROP));
  if (Cam <> nil) and (VHdr <> nil) and (VHdr^.lpData <> nil) then
    Cam.HandleFrame(VHdr);
end;

function YutaniCapStatusCallback(Wnd: HWND; nID: Integer; lpsz: PAnsiChar): LRESULT; stdcall;
var
  Cam: TYutaniWebcam;
  S: string;
begin
  Result := 0;
  Cam := TYutaniWebcam(GetProp(Wnd, YUTANI_CAM_PROP));
  if (Cam <> nil) and (lpsz <> nil) then
  begin
    S := string(AnsiString(lpsz));
    Cam.FLock.Enter;
    try
      Cam.FLastStatus := S + ' (id ' + IntToStr(nID) + ')';
    finally
      Cam.FLock.Leave;
    end;
  end;
end;
{==============================================================================
  Worker thread
==============================================================================}
constructor TYutaniCamWorker.Create(AOwner: TYutaniWebcam);
begin
  FOwner := AOwner;
  FreeOnTerminate := False;
  inherited Create(False);
end;

procedure TYutaniCamWorker.Execute;
var
  Msg: TMsg;
begin
  { Force the message queue into existence BEFORE anything can post to this
    thread - PostThreadMessage fails with an invalid-thread error until the
    queue exists. The owner waits for the ready event before posting. }
  PeekMessage(Msg, 0, 0, 0, PM_NOREMOVE);
  if FOwner <> nil then
    FOwner.FWorkerReadyEvent.SetEvent;
  { Classic pump: thread messages (hwnd = 0) carry our commands, window
    messages (the capture window) dispatch into avicap's own wndproc - the
    preview timer and driver notifications live there. }
  while not Terminated do
  begin
    if PeekMessage(Msg, 0, 0, 0, PM_REMOVE) then
    begin
      if Msg.hwnd = 0 then
      begin
        case Msg.message of
          WM_QUIT:
            Break;
          YW_CMD_START:
            if FOwner <> nil then
              FOwner.WorkerStartCommand(Integer(Msg.wParam));
          YW_CMD_STOP:
            if FOwner <> nil then
              FOwner.WorkerStopCommand;
          YW_CMD_QUIT:
            Break;
        end;
      end
      else
        DispatchMessage(Msg);
    end
    else
      WaitMessage;
  end;
  { Safety net: a quit without an explicit Stop still releases the device -
    Stop's own path is idempotent (FCapWnd = 0 after the first run). }
  if (FOwner <> nil) and (FOwner.FCapWnd <> 0) then
    FOwner.WorkerStopCommand;
end;
{==============================================================================
  TYutaniWebcam
==============================================================================}
constructor TYutaniWebcam.Create;
begin
  inherited;
  FLock := TCriticalSection.Create;
  FStartLock := TCriticalSection.Create;
  { Manual-reset events: one waiter per command, ResetEvent before use. }
  FWorkerReadyEvent := TEvent.Create(nil, True, False, '');
  FCmdDoneEvent := TEvent.Create(nil, True, False, '');
  FCapWnd := 0;
  FWorker := nil;
  FRunning := False;
  FShutdown := False;
  FActiveCaptures := 0;
  FCmdResult := False;
  FFaceFollowEnabled := False;
  FFrameW := 0;
  FFrameH := 0;
  FFrameStride := 0;
  FFrameBytesPP := 0;
  FFrameBottomUp := True;
  FFrameCount := 0;
  SetLength(FPrevLuma, CAM_ANA_W * CAM_ANA_H);
  FillChar(FPrevLuma[0], Length(FPrevLuma), 0);
  FHasFace := False;
  FFaceNormX := 0;
  FFaceNormY := 0;
  FMotionDelta := 0;
  FRawX := 0;
  FRawY := 0;
  FFaceEverSeen := False;
  FLastStatus := 'idle';
end;

destructor TYutaniWebcam.Destroy;
begin
  { Flag shutdown FIRST so in-flight capture sessions bail out of their
    wait loops, wait for them, then release the device and join the worker
    before anything is freed. }
  ShutdownAndWait(4500);
  Stop;
  FWorkerReadyEvent.Free;
  FWorkerReadyEvent := nil;
  FCmdDoneEvent.Free;
  FCmdDoneEvent := nil;
  FStartLock.Free;
  FStartLock := nil;
  FLock.Free;
  FLock := nil;
  inherited;
end;
{ ---- guarded property accessors ------------------------------------------- }
function TYutaniWebcam.GetRunning: Boolean;
begin
  FLock.Enter;
  try
    Result := FRunning;
  finally
    FLock.Leave;
  end;
end;

function TYutaniWebcam.GetFaceFollowEnabled: Boolean;
begin
  FLock.Enter;
  try
    Result := FFaceFollowEnabled;
  finally
    FLock.Leave;
  end;
end;

procedure TYutaniWebcam.SetFaceFollowEnabled(const Value: Boolean);
begin
  FLock.Enter;
  try
    FFaceFollowEnabled := Value;
  finally
    FLock.Leave;
  end;
end;

function TYutaniWebcam.GetHasFace: Boolean;
begin
  FLock.Enter;
  try
    Result := FHasFace;
  finally
    FLock.Leave;
  end;
end;

function TYutaniWebcam.GetFaceNormX: Single;
begin
  FLock.Enter;
  try
    Result := FFaceNormX;
  finally
    FLock.Leave;
  end;
end;

function TYutaniWebcam.GetFaceNormY: Single;
begin
  FLock.Enter;
  try
    Result := FFaceNormY;
  finally
    FLock.Leave;
  end;
end;

function TYutaniWebcam.GetMotionDelta: Single;
begin
  FLock.Enter;
  try
    Result := FMotionDelta;
  finally
    FLock.Leave;
  end;
end;

function TYutaniWebcam.GetLastStatus: string;
begin
  FLock.Enter;
  try
    Result := FLastStatus;
  finally
    FLock.Leave;
  end;
end;

function TYutaniWebcam.FaceSnapshot(out AHasFace, AFollowEnabled: Boolean; out ANormX, ANormY, AMotionDelta: Single): Boolean;
begin
  Result := False;
  AHasFace := False;
  AFollowEnabled := False;
  ANormX := 0;
  ANormY := 0;
  AMotionDelta := 0;
  FLock.Enter;
  try
    if not FRunning then
      Exit;
    Result := True;
    AHasFace := FHasFace;
    AFollowEnabled := FFaceFollowEnabled;
    ANormX := FFaceNormX;
    ANormY := FFaceNormY;
    AMotionDelta := FMotionDelta;
  finally
    FLock.Leave;
  end;
end;
{ ---- session bracketing (background capture loops) ------------------------ }
function TYutaniWebcam.BeginSession: Boolean;
begin
  FLock.Enter;
  try
    if FShutdown then
      Exit(False);
    Inc(FActiveCaptures);
    Result := True;
  finally
    FLock.Leave;
  end;
end;

procedure TYutaniWebcam.EndSession;
begin
  FLock.Enter;
  try
    Dec(FActiveCaptures);
  finally
    FLock.Leave;
  end;
end;

procedure TYutaniWebcam.ShutdownAndWait(AMaxWaitMs: Cardinal);
var
  StartT: Cardinal;
  Pending: Integer;
begin
  FLock.Enter;
  try
    FShutdown := True;
  finally
    FLock.Leave;
  end;
  StartT := GetTickCount;
  repeat
    FLock.Enter;
    try
      Pending := FActiveCaptures;
    finally
      FLock.Leave;
    end;
    if Pending <= 0 then
      Break;
    Sleep(15);
  until (GetTickCount - StartT) > AMaxWaitMs;
end;
{ ---- Start / Stop ---------------------------------------------------------- }
function TYutaniWebcam.Start(ADeviceIndex: Integer): Boolean;
begin
  Result := False;
  { The whole handshake is serialized; the shared-state lock is only taken
    for SHORT sections inside (never held across a wait - the frame callback
    fires on the worker while the driver connects and must not block). }
  FStartLock.Enter;
  try
    FLock.Enter;
    try
      if FShutdown then
        Exit;
      if FRunning then
        Exit(True);
    finally
      FLock.Leave;
    end;

    FWorkerReadyEvent.ResetEvent;
    FCmdDoneEvent.ResetEvent;
    FWorker := TYutaniCamWorker.Create(Self);
    if FWorkerReadyEvent.WaitFor(4000) <> wrSignaled then
    begin
      FreeWorker;
      Exit;
    end;
    FCmdDoneEvent.ResetEvent;
    if not PostThreadMessage(FWorker.ThreadID, YW_CMD_START, WPARAM(ADeviceIndex), 0) then
    begin
      FreeWorker;
      Exit;
    end;
    if FCmdDoneEvent.WaitFor(8000) <> wrSignaled then
    begin
      { Driver open hung (rare: some odd OEM drivers) - drop the thread. }
      FLock.Enter;
      try
        FLastStatus := 'start timeout - driver did not answer';
      finally
        FLock.Leave;
      end;
      FreeWorker;
      Exit;
    end;
    FLock.Enter;
    try
      FRunning := FCmdResult;
      Result := FCmdResult;
      if not Result then
        FLastStatus := 'driver open failed: ' + FLastStatus;
    finally
      FLock.Leave;
    end;
    if not Result then
      FreeWorker;
  finally
    FStartLock.Leave;
  end;
end;

procedure TYutaniWebcam.Stop;
begin
  FStartLock.Enter;
  try
    FLock.Enter;
    try
      if (not FRunning) and (FWorker = nil) then
        Exit;
    finally
      FLock.Leave;
    end;
    { Tell the worker to disconnect + destroy the capture window; the event
      confirms the DEVICE IS RELEASED before we join the thread. }
    if FWorker <> nil then
    begin
      FCmdDoneEvent.ResetEvent;
      if PostThreadMessage(FWorker.ThreadID, YW_CMD_STOP, 0, 0) then
        FCmdDoneEvent.WaitFor(5000);
    end;
    FreeWorker;
    FLock.Enter;
    try
      FRunning := False;
      FHasFace := False;
      FMotionDelta := 0;
      FFaceEverSeen := False;
      FFaceNormX := 0;
      FFaceNormY := 0;
      { Drop the cached frame so a stopped camera does not serve stale
        pixels to the next on-demand snapshot (it restarts and waits for a
        FRESH frame anyway) and the buffer memory is released. }
      FLastFrame := nil;
      SetLength(FPrevLuma, CAM_ANA_W * CAM_ANA_H);
      FillChar(FPrevLuma[0], Length(FPrevLuma), 0);
    finally
      FLock.Leave;
    end;
  finally
    FStartLock.Leave;
  end;
end;

procedure TYutaniWebcam.FreeWorker;
begin
  { Caller holds FStartLock. The worker may already be gone (Create failed
    or the ready event timed out) - tolerate both. }
  if FWorker = nil then
    Exit;
  PostThreadMessage(FWorker.ThreadID, YW_CMD_QUIT, 0, 0);
  FWorker.WaitFor;
  FreeAndNil(FWorker);
  FLock.Enter;
  try
    FRunning := False;
  finally
    FLock.Leave;
  end;
end;
{ ---- worker-side command bodies ------------------------------------------- }
function TYutaniWebcam.DoConnectDevice(ADeviceIndex: Integer): Boolean;
var
  Wnd: HWND;
  Size: Integer;
  BI: PBitmapInfoHeader;
  W, H, BPP, Stride: Integer;
  BottomUp: Boolean;
  FourCC: Cardinal;
  Unsupported: string;
begin
  Result := False;
  if FCapWnd <> 0 then
    Exit(True);
  { Hidden 1x1 top-level popup window: never visible, no taskbar entry, no
    parent - avicap only needs it as a message target. WS_POPUP (not
    WS_CHILD with parent 0, which AVICap rejects). }
  Wnd := capCreateCaptureWindowA('YutaniCam', WS_POPUP, 0, 0, 1, 1, 0, 0);
  if Wnd = 0 then
  begin
    FLock.Enter;
    try
      FLastStatus := 'capCreateCaptureWindow failed';
    finally
      FLock.Leave;
    end;
    Exit;
  end;
  SetProp(Wnd, YUTANI_CAM_PROP, THandle(Self));
  try
    if SendMessage(Wnd, WM_CAP_DRIVER_CONNECT, ADeviceIndex, 0) = 0 then
    begin
      FLock.Enter;
      try
        FLastStatus := 'driver connect failed (device index ' + IntToStr(ADeviceIndex) + ')';
      finally
        FLock.Leave;
      end;
      Exit;
    end;
    { Query the negotiated stream format. Modern UVC laptop cameras often
      default to YUY2 or MJPG over VFW; try switching to 24-bit BI_RGB
      first, and fall back to native YUY2/MJPG decoding if the driver keeps
      its native pixel format. }
    Size := Integer(SendMessage(Wnd, WM_CAP_GET_VIDEOFORMAT, 0, 0));
    if Size < SizeOf(TBitmapInfoHeader) then
    begin
      FLock.Enter;
      try
        FLastStatus := 'driver reported no video format';
      finally
        FLock.Leave;
      end;
      Exit;
    end;
    SetLength(FFormatInfo, Size);
    if SendMessage(Wnd, WM_CAP_GET_VIDEOFORMAT, Size, LPARAM(@FFormatInfo[0])) = 0 then
    begin
      FLock.Enter;
      try
        FLastStatus := 'video format query failed';
      finally
        FLock.Leave;
      end;
      Exit;
    end;
    BI := PBitmapInfoHeader(@FFormatInfo[0]);
    if (BI^.biCompression <> BI_RGB) or not ((BI^.biBitCount = 24) or (BI^.biBitCount = 32)) then
    begin
      if (BI^.biWidth < 16) or (BI^.biWidth > 4096) then
        BI^.biWidth := 640;
      if (Abs(BI^.biHeight) < 16) or (Abs(BI^.biHeight) > 4096) then
        BI^.biHeight := 480
      else
        BI^.biHeight := Abs(BI^.biHeight);
      BI^.biSize := SizeOf(TBitmapInfoHeader);
      BI^.biPlanes := 1;
      BI^.biBitCount := 24;
      BI^.biCompression := BI_RGB;
      BI^.biSizeImage := ((BI^.biWidth * 24 + 31) div 32) * 4 * BI^.biHeight;
      SendMessage(Wnd, WM_CAP_SET_VIDEOFORMAT, SizeOf(TBitmapInfoHeader), LPARAM(BI));
      Size := Integer(SendMessage(Wnd, WM_CAP_GET_VIDEOFORMAT, 0, 0));
      if Size >= SizeOf(TBitmapInfoHeader) then
      begin
        SetLength(FFormatInfo, Size);
        SendMessage(Wnd, WM_CAP_GET_VIDEOFORMAT, Size, LPARAM(@FFormatInfo[0]));
        BI := PBitmapInfoHeader(@FFormatInfo[0]);
      end;
    end;
    FourCC := BI^.biCompression;
    W := BI^.biWidth;
    H := BI^.biHeight;
    BPP := BI^.biBitCount;
    BottomUp := (FourCC = BI_RGB) and (H > 0);
    H := Abs(H);
    Unsupported := '';
    if (FourCC <> BI_RGB) and (FourCC <> $32595559) { YUY2 } and (FourCC <> $47504A4D) { MJPG } then
      Unsupported := Format('unsupported video format (0x%.8x)', [FourCC])
    else if (FourCC = BI_RGB) and not ((BPP = 24) or (BPP = 32)) then
      Unsupported := 'unsupported bit depth ' + IntToStr(BPP)
    else if (W < 16) or (H < 16) or (W > 4096) or (H > 4096) then
      Unsupported := 'implausible frame size ' + IntToStr(W) + 'x' + IntToStr(H);
    if Unsupported <> '' then
    begin
      FLock.Enter;
      try
        FLastStatus := Unsupported;
      finally
        FLock.Leave;
      end;
      Exit;
    end;
    if FourCC = BI_RGB then
    begin
      Stride := ((W * BPP + 31) div 32) * 4;
    end
    else
    begin
      { YUY2 and MJPG are decoded into top-down 24-bit BGR inside OnFrameCallback }
      BPP := 24;
      Stride := W * 3;
    end;
    { Frame + status callbacks first, then the stream: WM_CAP_GRAB_FRAME_NOSTOP
      right after the callback installation forces ONE immediate frame, so
      the on-demand snapshot path has pixels within the driver's connect
      time instead of waiting for the first preview tick. }
    SendMessage(Wnd, WM_CAP_SET_CALLBACK_STATUS, 0, LPARAM(@YutaniCapStatusCallback));
    SendMessage(Wnd, WM_CAP_SET_CALLBACK_FRAME, 0, LPARAM(@YutaniCapFrameCallback));
    { Keep the stream alive through preview (the frame callback is fed by
      the preview path; the 1x1 hidden window never paints anything). 66 ms
      ~ 15 fps - plenty for smooth EMA face tracking at ~0.25 s constant. }
    SendMessage(Wnd, WM_CAP_SET_SCALE, 0, 0);
    SendMessage(Wnd, WM_CAP_SET_PREVIEWRATE, 66, 0);
    SendMessage(Wnd, WM_CAP_SET_PREVIEW, 1, 0);
    SendMessage(Wnd, WM_CAP_GRAB_FRAME_NOSTOP, 0, 0);
    FCapWnd := Wnd;
    FLock.Enter;
    try
      FFourCC := FourCC;
      FFrameW := W;
      FFrameH := H;
      FFrameStride := Stride;
      FFrameBytesPP := BPP div 8;
      FFrameBottomUp := BottomUp;
      FFrameCount := 0;
      FLastFrame := nil;
      FHasFace := False;
      FMotionDelta := 0;
      FFaceEverSeen := False;
      SetLength(FPrevLuma, CAM_ANA_W * CAM_ANA_H);
      FillChar(FPrevLuma[0], Length(FPrevLuma), 0);
      FLastStatus := 'streaming ' + IntToStr(W) + 'x' + IntToStr(H) + ' ' + IntToStr(BPP) + 'bpp';
    finally
      FLock.Leave;
    end;
    Result := True;
  finally
    if not Result then
    begin
      { Leave NO half-open state: callbacks off, driver disconnected, window
        and property gone - the device stays usable for other applications. }
      SendMessage(Wnd, WM_CAP_SET_CALLBACK_FRAME, 0, 0);
      SendMessage(Wnd, WM_CAP_SET_CALLBACK_STATUS, 0, 0);
      SendMessage(Wnd, WM_CAP_DRIVER_DISCONNECT, 0, 0);
      RemoveProp(Wnd, YUTANI_CAM_PROP);
      DestroyWindow(Wnd);
    end;
  end;
end;


procedure TYutaniWebcam.WorkerStartCommand(ADeviceIndex: Integer);
begin
  { Worker thread context (command from the pump loop). }
  FCmdResult := DoConnectDevice(ADeviceIndex);
  FCmdDoneEvent.SetEvent;
end;

procedure TYutaniWebcam.WorkerStopCommand;
begin
  { Worker thread context. Preview off -> callback uninstalled -> driver
    disconnected -> window destroyed: the exact teardown order VFW expects,
    and the frame callback can no longer fire once we are past line two. }
  if FCapWnd <> 0 then
  begin
    SendMessage(FCapWnd, WM_CAP_SET_PREVIEW, 0, 0);
    SendMessage(FCapWnd, WM_CAP_SET_CALLBACK_FRAME, 0, 0);
    SendMessage(FCapWnd, WM_CAP_SET_CALLBACK_STATUS, 0, 0);
    SendMessage(FCapWnd, WM_CAP_DRIVER_DISCONNECT, 0, 0);
    RemoveProp(FCapWnd, YUTANI_CAM_PROP);
    DestroyWindow(FCapWnd);
    FCapWnd := 0;
    FLock.Enter;
    try
      FLastStatus := 'stopped';
    finally
      FLock.Leave;
    end;
  end;
  FCmdDoneEvent.SetEvent;
end;
{ ---- frame ingestion + analysis -------------------------------------------- }

procedure TYutaniWebcam.HandleFrame(VHdr: PVCapVideoHdr);
var
  Needed, UsedLen, W, H, Stride, X, Y, Y0, U, Y1, V, C, D, E, R, G, B: Integer;
  Src, Dst: PByte;
  Mem: TMemoryStream;
  Surf: TBitmapSurface;
  SrcPixel: PAlphaColorRec;
begin
  if (VHdr = nil) or (VHdr^.lpData = nil) then
    Exit;
  FLock.Enter;
  try
    if FShutdown or (FFrameW <= 0) or (FFrameH <= 0) then
      Exit;
    W := FFrameW;
    H := FFrameH;
    UsedLen := Integer(VHdr^.dwBytesUsed);
    if UsedLen <= 0 then
      UsedLen := Integer(VHdr^.dwBufferLength);
    if FFourCC = BI_RGB then
    begin
      Needed := FFrameStride * H;
      if UsedLen < Needed then
        Exit;
      if Length(FLastFrame) < Needed then
        SetLength(FLastFrame, Needed);
      Move(VHdr^.lpData^, FLastFrame[0], Needed);
      Inc(FFrameCount);
      RunFaceAnalysis;
    end
    else if FFourCC = $32595559 { YUY2 } then
    begin
      Needed := W * H * 2;
      if UsedLen < Needed then
        Exit;
      Stride := W * 3;
      if Length(FLastFrame) < Stride * H then
        SetLength(FLastFrame, Stride * H);
      Src := VHdr^.lpData;
      for Y := 0 to H - 1 do
      begin
        Dst := @FLastFrame[Y * Stride];
        X := 0;
        while X + 1 < W do
        begin
          { YUY2 packs two horizontal pixels into 4 bytes: Y0, U, Y1, V }
          Y0 := Src[0];
          U  := Src[1];
          Y1 := Src[2];
          V  := Src[3];
          Inc(Src, 4);
          D := U - 128;
          E := V - 128;
          { Pixel 0 -> BGR24 }
          C := Y0 - 16;
          R := (298 * C + 409 * E + 128) shr 8;
          G := (298 * C - 100 * D - 208 * E + 128) shr 8;
          B := (298 * C + 516 * D + 128) shr 8;
          Dst[0] := Byte(EnsureRange(B, 0, 255));
          Dst[1] := Byte(EnsureRange(G, 0, 255));
          Dst[2] := Byte(EnsureRange(R, 0, 255));
          Inc(Dst, 3);
          { Pixel 1 -> BGR24 }
          C := Y1 - 16;
          R := (298 * C + 409 * E + 128) shr 8;
          G := (298 * C - 100 * D - 208 * E + 128) shr 8;
          B := (298 * C + 516 * D + 128) shr 8;
          Dst[0] := Byte(EnsureRange(B, 0, 255));
          Dst[1] := Byte(EnsureRange(G, 0, 255));
          Dst[2] := Byte(EnsureRange(R, 0, 255));
          Inc(Dst, 3);
          Inc(X, 2);
        end;
      end;
      Inc(FFrameCount);
      RunFaceAnalysis;
    end
    else if FFourCC = $47504A4D { MJPG } then
    begin
      if UsedLen <= 0 then
        Exit;
      Mem := TMemoryStream.Create;
      Surf := TBitmapSurface.Create;
      try
        Mem.WriteBuffer(VHdr^.lpData^, UsedLen);
        Mem.Position := 0;
        if TBitmapCodecManager.LoadFromStream(Mem, Surf) and (Surf.Width > 0) and (Surf.Height > 0) then
        begin
          Stride := W * 3;
          if Length(FLastFrame) < Stride * H then
            SetLength(FLastFrame, Stride * H);
          for Y := 0 to Min(H, Surf.Height) - 1 do
          begin
            SrcPixel := PAlphaColorRec(Surf.Scanline[Y]);
            Dst := @FLastFrame[Y * Stride];
            for X := 0 to Min(W, Surf.Width) - 1 do
            begin
              Dst[0] := SrcPixel^.B;
              Dst[1] := SrcPixel^.G;
              Dst[2] := SrcPixel^.R;
              Inc(SrcPixel);
              Inc(Dst, 3);
            end;
          end;
          Inc(FFrameCount);
          RunFaceAnalysis;
        end;
      finally
        Surf.Free;
        Mem.Free;
      end;
    end;
  finally
    FLock.Leave;
  end;
end;

function TYutaniWebcam.AnalysisRow(ARow: Integer): PByte;
var
  SY: Integer;
begin
  { Analysis row -> source row, nearest sampling, orientation-aware. The
    bottom-up DIF (biHeight > 0) stores row 0 LAST, so a positive Y in our
    top-down analysis grid reads from the bottom of the buffer. }
  SY := (ARow * FFrameH) div CAM_ANA_H;
  if FFrameBottomUp then
    SY := FFrameH - 1 - SY;
  Result := @FLastFrame[SY * FFrameStride];
end;

procedure TYutaniWebcam.RunFaceAnalysis;
var
  X, Y, R, G, B: Integer;
  Luma, D, W: Integer;
  Cb, Cr: Integer;
  P: PByte;
  Row: PByte;
  Idx: Integer;
  Changed, SkinCount, MovCount, TotalW: Integer;
  SumXW, SumYW, SumXM, SumYM: Int64;
  MinX, MinY, MaxX, MaxY: Integer;
  BW, BH: Integer;
  AspectOK: Boolean;
  RawMotion: Double;
  CX, CY: Double;
  NewX, NewY: Double;
begin
  { Pure Delphi, ~19200 iterations: BT.601 fixed-point YCbCr (full range),
    the specified skin box 77<=Cb<=127 / 133<=Cr<=173, motion-weighted
    centroid (moving skin pixels weigh 3), hysteresis blob acceptance and
    the EMA smoothing. Everything runs inside FLock (callback thread); the
    whole pass is well under 1 ms so the render-thread snapshot reads never
    wait measurably. }
  Changed := 0;
  SkinCount := 0;
  MovCount := 0;
  TotalW := 0;
  SumXW := 0;
  SumYW := 0;
  SumXM := 0;
  SumYM := 0;
  MinX := MaxInt;
  MinY := MaxInt;
  MaxX := -1;
  MaxY := -1;
  Row := nil;
  for Y := 0 to CAM_ANA_H - 1 do
  begin
    Row := AnalysisRow(Y);
    for X := 0 to CAM_ANA_W - 1 do
    begin
      P := Row;
      Inc(P, X * FFrameBytesPP);
      B := P[0];
      G := P[1];
      R := P[2];
      { Full-range BT.601, 8.8 fixed point with div (shr would break on
        negative intermediates). }
      Luma := (66 * R + 129 * G + 25 * B + 128) div 256;
      Cb := (-38 * R - 74 * G + 112 * B + 32768) div 256;
      Cr := (112 * R - 94 * G - 18 * B + 32768) div 256;
      Idx := Y * CAM_ANA_W + X;
      D := Abs(Luma - Integer(FPrevLuma[Idx]));
      FPrevLuma[Idx] := Byte(Luma);
      if D > CAM_MOTION_LUMA then
        Inc(Changed);
      if (Cb >= 77) and (Cb <= 127) and (Cr >= 133) and (Cr <= 173) then
      begin
        Inc(SkinCount);
        if X < MinX then
          MinX := X;
        if X > MaxX then
          MaxX := X;
        if Y < MinY then
          MinY := Y;
        if Y > MaxY then
          MaxY := Y;
        if D > CAM_MOTION_LUMA then
        begin
          { Motion-weighted centroid: the MOVING skin region is the live
            face/hand; weighting it 3x keeps a person who walks through a
            skin-toned static background anchored to the person. }
          Inc(MovCount);
          Inc(SumXM, X);
          Inc(SumYM, Y);
          W := 3;
        end
        else
          W := 1;
        Inc(TotalW, W);
        Inc(SumXW, X * W);
        Inc(SumYW, Y * W);
      end;
    end;
  end;

  { Scene change: EMA over the changed-pixel fraction. A still room sits
    near 0.00x, someone entering the frame pushes it to ~0.02-0.15. }
  RawMotion := Changed / Double(CAM_ANA_W * CAM_ANA_H);
  FMotionDelta := FMotionDelta + (RawMotion - FMotionDelta) * CAM_EMA_MOTION;

  { Blob acceptance with hysteresis + loose sanity: the skin bounding box
    must be roughly face-ish (not a 1-pixel sliver, not the whole wall) and
    the blob must not dominate the frame. }
  if (MaxX >= MinX) and (MaxY >= MinY) then
  begin
    BW := MaxX - MinX + 1;
    BH := MaxY - MinY + 1;
    AspectOK := (BW * 3 >= BH) and (BH * 3 >= BW);
  end
  else
  begin
    BW := 0;
    BH := 0;
    AspectOK := False;
  end;

  if not FHasFace then
  begin
    if (SkinCount >= CAM_SKIN_ON) and (SkinCount <= CAM_SKIN_MAX) and AspectOK then
      FHasFace := True;
  end
  else if (SkinCount < CAM_SKIN_OFF) or (SkinCount > CAM_SKIN_MAX * 2) then
    FHasFace := False;

  if FHasFace and (TotalW > 0) then
  begin
    { Prefer the moving-skin centroid while it is significant - that is the
      "Bewegungs-Schwerpunkt"; a perfectly still face falls back to the
      weighted skin centroid. }
    if MovCount >= CAM_MOVING_MIN then
    begin
      CX := SumXM / MovCount;
      CY := SumYM / MovCount;
    end
    else
    begin
      CX := SumXW / TotalW;
      CY := SumYW / TotalW;
    end;
    { Normalized -1..+1, X MIRRORED (mirror semantics: the user's own left
      reads negative), Y with +1 at the TOP frame edge. }
    NewX := -((CX / CAM_ANA_W) * 2.0 - 1.0);
    NewY := 1.0 - 2.0 * (CY / CAM_ANA_H);
    if (not FFaceEverSeen) or (Abs(NewX - FRawX) > CAM_SNAP_DIST) or (Abs(NewY - FRawY) > CAM_SNAP_DIST) then
    begin
      { First fix or a jump after a lost face: snap, do not sweep. }
      FRawX := NewX;
      FRawY := NewY;
    end
    else
    begin
      FRawX := FRawX + (NewX - FRawX) * CAM_EMA_POS;
      FRawY := FRawY + (NewY - FRawY) * CAM_EMA_POS;
    end;
    FFaceEverSeen := True;
    FFaceNormX := EnsureRange(FRawX, -1.0, 1.0);
    FFaceNormY := EnsureRange(FRawY, -1.0, 1.0);
  end;
end;
{ ---- snapshot --------------------------------------------------------------- }
function TYutaniWebcam.CaptureFrameBase64(AMaxWidth: Integer): string;
var
  WasRunning: Boolean;
  Frame: TBytes;
  W, H, Stride, BytesPP: Integer;
  BottomUp: Boolean;
  StartTick: Cardinal;
  BaseCount: Integer;
  Got: Boolean;
begin
  Result := '';
  if AMaxWidth < 160 then
    AMaxWidth := 160;

  if not BeginSession then
    Exit;
  try
    FLock.Enter;
    try
      if FShutdown then
        Exit;
      WasRunning := FRunning;
      BaseCount := FFrameCount;
      W := FFrameW;
      H := FFrameH;
      Stride := FFrameStride;
      BytesPP := FFrameBytesPP;
      BottomUp := FFrameBottomUp;
    finally
      FLock.Leave;
    end;

    { Pure on-demand: start the camera, wait for exactly ONE fresh frame,
      stop again - the LED only lights for the snapshot. }
    if not WasRunning then
    begin
      if not Start(0) then
        Exit;
      StartTick := GetTickCount;
      repeat
        Sleep(20);
        FLock.Enter;
        try
          Got := FFrameCount > BaseCount;
        finally
          FLock.Leave;
        end;
      until Got or (GetTickCount - StartTick > 3500);
    end;

    { Copy the NEWEST full-resolution frame under the lock, then encode
      outside it (encoding is the slow part - 640 px JPEG ~ 30-80 ms). }
    FLock.Enter;
    try
      if (FFrameCount > 0) and (Length(FLastFrame) >= FFrameStride * FFrameH) then
      begin
        Frame := Copy(FLastFrame, 0, Length(FLastFrame));
        W := FFrameW;
        H := FFrameH;
        Stride := FFrameStride;
        BytesPP := FFrameBytesPP;
        BottomUp := FFrameBottomUp;
      end
      else
        Frame := nil;
    finally
      FLock.Leave;
    end;

    if not WasRunning then
      Stop;

    if (Frame <> nil) and (W > 0) and (H > 0) then
      Result := EncodeFrameJpegBase64(Frame, W, H, Stride, BytesPP, BottomUp, AMaxWidth);
  finally
    EndSession;
  end;
end;

class function TYutaniWebcam.EncodeFrameJpegBase64(const AFrame: TBytes; AW, AH, AStride, ABytesPP: Integer; ABottomUp: Boolean; AMaxWidth: Integer): string;
var
  DstW, DstH: Integer;
  X, Y, SY: Integer;
  P: PByte;
  SrcRow: PByte;
  DstRow: PCardinal;
  Bmp: FMX.Graphics.TBitmap;
  M: FMX.Graphics.TBitmapData;
  Surface: TBitmapSurface;
  Stream: TMemoryStream;
  Params: TBitmapCodecSaveParams;
begin
  Result := '';
  try
    { Proportional downscale - never upscale (a 320x240 camera stays 320). }
    DstW := AW;
    DstH := AH;
    if DstW > AMaxWidth then
    begin
      DstW := AMaxWidth;
      DstH := Max(1, Round(AH * (AMaxWidth / AW)));
    end;

    { VFW DIB [B,G,R,(X)] rows -> FMX TBitmap through Map (the same staging
      path the app's screen capture uses). Cardinal pixels are $AARRGGBB
      TAlphaColor values, alpha forced opaque - JPEG has no alpha anyway. }
    Bmp := FMX.Graphics.TBitmap.Create(DstW, DstH);
    try
      if not Bmp.Map(TMapAccess.Write, M) then
        Exit;
      try
        for Y := 0 to DstH - 1 do
        begin
          SY := (Y * AH) div DstH;
          if ABottomUp then
            SY := AH - 1 - SY;
          SrcRow := @AFrame[SY * AStride];
          DstRow := PCardinal(PByte(M.Data) + Y * M.Pitch);
          for X := 0 to DstW - 1 do
          begin
            P := SrcRow;
            Inc(P, ((X * AW) div DstW) * ABytesPP);
            DstRow^ := Cardinal($FF000000) or (Cardinal(P[2]) shl 16) or (Cardinal(P[1]) shl 8) or Cardinal(P[0]);
            Inc(DstRow);
          end;
        end;
      finally
        Bmp.Unmap(M);
      end;

      { TBitmapSurface + TBitmapCodecManager, JPEG quality 75 - the spec's
        encode path. The record is passed BY POINTER (PBitmapCodecSaveParams,
        the codec manager's documented parameter type). }
      Surface := TBitmapSurface.Create;
      try
        Surface.Assign(Bmp);
        Stream := TMemoryStream.Create;
        try
          FillChar(Params, SizeOf(Params), 0);
          Params.Quality := CAM_JPEG_QUALITY;
          if not TBitmapCodecManager.SaveToStream(Stream, Surface, '.jpg', @Params) then
            Exit;
          if Stream.Size = 0 then
            Exit;
          Result := 'data:image/jpeg;base64,' + TNetEncoding.Base64.EncodeBytesToString(Stream.Memory, Stream.Size);
        finally
          Stream.Free;
        end;
      finally
        Surface.Free;
      end;
    finally
      Bmp.Free;
    end;
  except
    { Encoder trouble must never take the caller down - '' degrades to a
      plain-text AI request. }
    Result := '';
  end;
end;

end.

