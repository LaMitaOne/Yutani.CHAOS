unit Unit1;

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, Winapi.Windows,
  Winapi.Messages, Winapi.DwmApi, System.NetEncoding, FMX.Platform.Win, FMX.Types,
  FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Skia, System.Skia, FMX.Surfaces,
  System.Math, Yutani.Chaos.Skia.GPU, Yutani.AI.Client, uControls, uSidebar,
  Yutani.Webcam;

type
  TForm1 = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormShow(Sender: TObject);
  private
    FChaos: TSkChaos;
    FWndProcHook: Pointer;
    FHookedWnd: HWND;
    FShuttingDown: Boolean;
    FHighlightHost: TSkPaintBox;
    FHighlightTick: TTimer;
    FDwmEnabled: Boolean;
    FAutoCamWatchTimer: TTimer;
    FCamWatchCountdown: Integer;
    FLastWatchInterval: Integer;
    FLastWatchEnabled: Boolean;
    procedure InstallTopmostHook;
    procedure RemoveTopmostHook;
    procedure HighlightTick(Sender: TObject);
    procedure OnHighlighterWake(Sender: TObject);
    { - [open_controls] hook from the avatar: creates Form2 on first
      use, then shows / foregrounds the settings panel. Runs on the main
      thread (the AI client queues the command tags there). }
    procedure OnOpenControlsRequest(Sender: TObject);
    { - Director Sidebar (uSidebar): the sidebar's Settings button
      fires this hook (uSidebar must not reference uControls directly - the
      reverse uses would be a cycle), landing in the same create-or-front
      routine as the avatar's [open_controls] command. }
    procedure OnSideBarSettings(Sender: TObject);
    {   - Paket 5 - vision requests from the sidebar (Screen button /
      keyword-triggered turns): captures the primary monitor fresh and
      hands text + screenshot to the avatar's AI client
      (SendPromptWithScreenshot). Hook signature without TObject - the
      sidebar calls it with the text only. }
    procedure OnSideBarVision(const AUserText: string);
    {   - Webcam vision requests from the sidebar (Cam button): captures one
      fresh WEBCAM frame (the camera starts for the snapshot and stops right
      after - the LED blinks only for the picture) and hands text + image to
      the avatar's AI client (SendPromptWithScreenshot). Same hook pattern
      as OnSideBarVision; the capture runs on a background thread because a
      cold driver open can take 1-3 s. }
    procedure OnSideBarCam(const AUserText: string);
    {   - Auto AI Cam Glance: one-second countdown timer on the host. While
      the avatar's AutoCamWatchEnabled is on, it fires every
      AutoCamWatchIntervalSec seconds (15..300, default 60) and sends a
      webcam snapshot as an [internal event] ONLY when the webcam reported
      real room motion (MotionDelta) - quota saver, the AI is not pinged
      over a static scene. The probe/capture runs on a background thread;
      the send itself is queued back to the main thread like every AI
      request. FCamWatchCountdown / FLastWatch* track the countdown so a
      live interval change (controls panel spin box) re-arms within one
      tick; the unit-level CamWatchBusy flag (implementation section)
      blocks overlapping probes. }
    procedure CamWatchTick(Sender: TObject);
    procedure StartAutoCamWatchTimer;
    {   - Paket B - avatar touch poke: the render thread counted the
      cursor resting on the hologram (zone 'eye' = poked in the eye,
      'face' = stroked / touched) for ADurationSec seconds. Fires on the
      MAIN thread (queued); forwards to the AI as an internal event so
      C.H.A.O.S. may spontaneously react mid-poke - a [shake] / [alert]
      and a dry line about being poked in the eye. Only sends while the
      AI is enabled AND configured; otherwise the poke stays local. }
    procedure OnAvatarTouched(Sender: TObject; const AZoneName: string; ADurationSec: Double);
    procedure OnHighlighterDraw(ASender: TObject; const ACanvas: ISkCanvas; const ADest: TRectF; const AOpacity: Single);
    procedure SetupDwmPreview;
    procedure SendIconicThumbnail(Wnd: HWND; AMaxWidth, AMaxHeight: Integer);
    procedure SendIconicLivePreview(Wnd: HWND);
    function CaptureAvatarBitmap(AWidth, AHeight: Integer): HBITMAP;
    {   - Paket 5 - screen capture for on-demand vision: grabs the primary
      monitor via GetDC(0) + BitBlt, downscales proportionally to at most
      AMaxWidth (default 1280) pixels wide, encodes as JPEG (quality 75)
      and returns the whole thing as an OpenAI-compatible
      'data:image/jpeg;base64,...' URL. '' on any failure - callers then
      simply send plain text. Runs on the CALLING thread; the sidebar /
      keyword triggers call it right before handing the result to the AI
      client, so the pixels are at most a few hundred ms old. }
    function CaptureScreenBase64(AMaxWidth: Integer =1920): string;
  public
  end;

var
  Form1: TForm1;

implementation
{$R *.fmx}

const
  YUTANI_ORIGPROC_PROP = 'YutaniOrigProc';

var
  {   - Auto-cam-glance overlap guard, deliberately UNIT-level (not a form
    field): the background probe thread writes it from its finally block,
    and a form field would dangle once the form is destroyed mid-probe.
    Plain Boolean, benign race (worst case one extra probe cycle). }
  CamWatchBusy: Boolean = False;

function YutaniTopmostHookProc(Wnd: HWND; Msg: UINT; WParam: WParam; LParam: LParam): LRESULT; stdcall;
var
  OrigProc: FARPROC;
  PPos: ^TWindowPos;
begin
  if (Form1 <> nil) and (not Form1.FShuttingDown) then
  begin
    case Msg of
      WM_DWMSENDICONICTHUMBNAIL:
        if Form1.FDwmEnabled then
        begin
          Form1.SendIconicThumbnail(Wnd, LoWord(WParam), HiWord(WParam));
          Exit(0);
        end;
      WM_DWMSENDICONICLIVEPREVIEWBITMAP:
        if Form1.FDwmEnabled then
        begin
          Form1.SendIconicLivePreview(Wnd);
          Exit(0);
        end;
    end;
  end;

  if ((Form1 <> nil) and Form1.FShuttingDown) or (Msg = WM_DESTROY) or (Msg = WM_NCDESTROY) then
  begin
    OrigProc := Pointer(GetPropW(Wnd, YUTANI_ORIGPROC_PROP));
    if OrigProc <> nil then
      Result := CallWindowProc(OrigProc, Wnd, Msg, WParam, LParam)
    else
      Result := DefWindowProc(Wnd, Msg, WParam, LParam);
    Exit;
  end;

  OrigProc := FARPROC(GetPropW(Wnd, YUTANI_ORIGPROC_PROP));
  if OrigProc = nil then
    OrigProc := FARPROC(GetWindowLongPtr(Wnd, GWLP_WNDPROC));

  if (Form1 <> nil) and (Form1.FChaos <> nil) and Form1.FChaos.StayOnTop then
  begin
    case Msg of
      WM_WINDOWPOSCHANGING:
        begin
          PPos := Pointer(LParam);
          if (PPos^.flags and SWP_NOZORDER) = 0 then
            PPos^.hwndInsertAfter := HWND_TOPMOST;
        end;
      WM_DISPLAYCHANGE, WM_ACTIVATEAPP:
        begin
          SetWindowPos(Wnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE);
        end;
    end;
  end;

  Result := CallWindowProc(OrigProc, Wnd, Msg, WParam, LParam);
end;

procedure TForm1.InstallTopmostHook;
var
  Wnd: HWND;
  PrevProc: Pointer;
begin
  if FWndProcHook <> nil then
    Exit;
  if not (Self.Handle <> nil) then
    Exit;
  Wnd := WindowHandleToPlatform(Self.Handle).Wnd;
  if (Wnd = 0) or (GetWindowLongPtr(Wnd, GWLP_WNDPROC) = 0) then
    Exit;
  FHookedWnd := Wnd;
  SetPropW(Wnd, YUTANI_ORIGPROC_PROP, THandle(GetWindowLongPtr(Wnd, GWLP_WNDPROC)));
  PrevProc := Pointer(SetWindowLongPtr(Wnd, GWLP_WNDPROC, NativeInt(@YutaniTopmostHookProc)));
  if PrevProc = nil then
  begin
    RemovePropW(Wnd, YUTANI_ORIGPROC_PROP);
    FHookedWnd := 0;
    Exit;
  end;
  FWndProcHook := PrevProc;
end;

procedure TForm1.RemoveTopmostHook;
begin
  if FWndProcHook = nil then
    Exit;
  if (FHookedWnd <> 0) and IsWindow(FHookedWnd) then
  begin
    if Pointer(GetWindowLongPtr(FHookedWnd, GWLP_WNDPROC)) = @YutaniTopmostHookProc then
      SetWindowLongPtr(FHookedWnd, GWLP_WNDPROC, NativeInt(FWndProcHook));
    RemovePropW(FHookedWnd, YUTANI_ORIGPROC_PROP);
  end;
  FWndProcHook := nil;
  FHookedWnd := 0;
end;

procedure TForm1.FormCreate(Sender: TObject);
var
  Wnd: HWND;
begin
  Wnd := WindowHandleToPlatform(Self.Handle).Wnd;
  SetWindowLong(Wnd, GWL_EXSTYLE, GetWindowLong(Wnd, GWL_EXSTYLE) or WS_EX_TRANSPARENT);

  Caption := 'Yutani CHAOS';
  BorderStyle := TFmxFormBorderStyle.None;
  Transparency := True;
  Fill.Color := TAlphaColorRec.Null;

  ClientWidth := Round(Screen.Size.Width);
  ClientHeight := Round(Screen.Size.Height);
  Left := 0;
  Top := 0;
  Position := TFormPosition.Designed;
  FChaos := TSkChaos.Create(Self);
  FChaos.Parent := Self;
  if not FChaos.StartupPresetLoaded then
  begin
    FChaos.Width := 236;
    FChaos.Height := 252;
    FChaos.Position.X := ClientWidth - FChaos.Width - 20;
    FChaos.Position.Y := ClientHeight - FChaos.Height - 50;
  end
  else
  begin
    { Bounds-Check: falls Preset zu gro� oder au�erhalb des Screens liegt }
    if (FChaos.Width < 80) or (FChaos.Width > ClientWidth - 20) then
      FChaos.Width := Min(236, Max(80, ClientWidth - 20));
    if (FChaos.Height < 80) or (FChaos.Height > ClientHeight - 20) then
      FChaos.Height := Min(252, Max(80, ClientHeight - 20));
    if (FChaos.Position.X < 0) or (FChaos.Position.X + FChaos.Width > ClientWidth) then
      FChaos.Position.X := EnsureRange(FChaos.Position.X, 10, Max(10, ClientWidth - FChaos.Width - 20));
    if (FChaos.Position.Y < 0) or (FChaos.Position.Y + FChaos.Height > ClientHeight) then
      FChaos.Position.Y := EnsureRange(FChaos.Position.Y, 10, Max(10, ClientHeight - FChaos.Height - 50));
  end;


  FChaos.Active := True;
  GChaos := FChaos;
  FChaos.MouseFollow := True;
  FChaos.StayOnTop := True;
  if not FChaos.DragMode then
    FChaos.ClickThrough := True;

  FHighlightHost := TSkPaintBox.Create(Self);
  FHighlightHost.Parent := Self;
  FHighlightHost.SetBounds(0, 0, ClientWidth, ClientHeight);
  FHighlightHost.HitTest := False;
  FHighlightHost.Visible := False;
  FHighlightHost.OnDraw := OnHighlighterDraw;
  FHighlightHost.BringToFront;
  FChaos.SetHighlighterBounds(ClientWidth, ClientHeight);

  FHighlightTick := TTimer.Create(Self);
  FHighlightTick.Interval := 16;
  FHighlightTick.OnTimer := HighlightTick;
  FHighlightTick.Enabled := True;
  FChaos.OnHighlighterWake := OnHighlighterWake;
  {  - [open_controls]: the avatar fires this hook instead of
    referencing Form2 directly (uControls already uses the GPU unit - a
    direct reference would be a uses cycle). }
  FChaos.OnOpenControls := OnOpenControlsRequest;
  {   - Paket B: avatar touch poke -> AI internal event ('eye' poke /
    'face' stroking); the render thread queues the trigger, this handler
    forwards it (see OnAvatarTouched). The startup greeting (2.5 s after
    the first frame, once per process) runs INSIDE TSkChaos
    (PollSystemSenses latches FStartupGreeted) - nothing to wire here,
    the avatar handles its own greeting through SendAiEvent. }
  FChaos.OnAvatarTouched := OnAvatarTouched;
  {   - Fix: Form2 gets created INVISIBLY right at startup (no .Show).
    FormCreate of TForm2 reads ai.ini (LoadAiSettings / LoadAiPresets)
    and scans the Vosk / Piper model folders, so the sidebar's AI / STT /
    TTS toggles work immediately - previously they silently did nothing
    until the user had opened the Controls window once (the settings
    form's Create ran the load pass and only THEN did the toggles find
    BaseUrl / model paths). Visible stays False; [open_controls] / the
    sidebar's Settings button still .Show it on demand. }
  if Form2 = nil then
    Form2 := TForm2.Create(Self);
  {  - Director Sidebar: the panel's Settings button opens Form2
    through this hook; a stored SidebarOpen=1 restores the panel right at
    startup (ShowDirectorSideBar creates it lazily on first use). }
  OnDirectorSideBarSettings := OnSideBarSettings;
  {   - Paket 5: the sidebar's Screen button / vision keywords land in
    OnSideBarVision - the capture helper (CaptureScreenBase64) lives HERE
    on TForm1, so the hook pattern from the settings hook repeats: the
    host captures the primary monitor fresh and pushes text + image into
    the AI client through SendPromptWithScreenshot. }
  OnDirectorSideBarVision := OnSideBarVision;
  {   - Webcam vision: the sidebar's Cam button lands in OnSideBarCam - the
    snapshot helper lives on the avatar's zero-dependency webcam module
    (FChaos.Webcam.CaptureFrameBase64), so this hook only marshals text
    and hands the multimodal request to the AI client. }
  OnDirectorSideBarCam := OnSideBarCam;
  {   - Auto AI Cam Glance countdown (interval / enable state come from the
    avatar's AutoCamWatch* properties, persisted by the controls panel in
    ai.ini [Webcam]). }
  StartAutoCamWatchTimer;
  if DirectorSideBarOpenStored then
    ShowDirectorSideBar;

  Self.OnShow := FormShow;
end;

procedure TForm1.OnOpenControlsRequest(Sender: TObject);
begin
  { Settings panel entry for the AI's [open_controls] command: create the
    panel lazily on first use (Unit1 owns the Form2 var through uControls),
    then show it or push an already-visible one back to the front. }
  if Form2 = nil then
    Form2 := TForm2.Create(Self);
  if not Form2.Visible then
    Form2.Show
  else
    Form2.BringToFront;
end;

procedure TForm1.OnSideBarSettings(Sender: TObject);
begin
  { - Director Sidebar's Settings button: identical create-or-front
    routine as [open_controls], so both entry points behave the same. }
  if Form2 = nil then
    Form2 := TForm2.Create(Self);
  if not Form2.Visible then
    Form2.Show
  else
    Form2.BringToFront;
end;

procedure TForm1.OnSideBarVision(const AUserText: string);
var
  Img: string;
begin
  {   - Paket 5: the sidebar asked for screen vision. Capture the primary
    monitor RIGHT NOW (the pixels are at most a few hundred ms old when
    the request leaves), then route through the avatar: EnsureAIClient
    picks the configured endpoint up and SendPromptWithScreenshot builds
    the multimodal turn (text part + image_url part). A failed capture
    ('' return) degrades to the plain AskAI path - the question is still
    answered, just without eyes. The AI-gating (AiEnabled) sits inside
    AskAI / the client exactly as for every chat turn. }
  if (FChaos = nil) or (Trim(AUserText) = '') then
    Exit;
  { Client on demand - the invisible Form2 startup pass normally loaded a
    configured endpoint, but a first-run machine (or AI-never-opened) may
    still sit on an empty client; AskAI creates one on demand, the vision
    path mirrors that through EnsureAIClient with the last-saved values. }
  if FChaos.AIClient = nil then
    FChaos.EnsureAIClient('', '', '', '');
  if FChaos.AIClient = nil then
    Exit;
  Img := CaptureScreenBase64(1920);
  if Img <> '' then
    FChaos.AIClient.SendPromptWithScreenshot(AUserText, Img)
  else
    FChaos.AskAI(AUserText);
end;

procedure TForm1.OnSideBarCam(const AUserText: string);
var
  Chaos: TSkChaos;
  Cam: TYutaniWebcam;
begin
  {   - the sidebar's Cam button asked for a webcam look. The capture (start
    -> one fresh frame -> stop; up to ~3.5 s on a cold driver) must not
    freeze the UI, so it runs on an anonymous thread; the multimodal send
    is queued back to the MAIN thread (the AI client marshals its events
    there anyway). The closures only touch LOCALLY captured references and
    the GChaos global - never form fields - so a shutdown cannot fire the
    request into a half-destroyed form (GChaos is nil'ed in FormDestroy
    before the avatar dies). A failed capture ('' - no camera, driver
    locked, encoder error) degrades to the plain AskAI path exactly like
    a failed screen capture does. }
  if (FChaos = nil) or (Trim(AUserText) = '') then
    Exit;
  if FChaos.AIClient = nil then
    FChaos.EnsureAIClient('', '', '', '');
  if FChaos.AIClient = nil then
    Exit;
  Chaos := FChaos;
  Cam := Chaos.Webcam;
  FChaos.AppendDebugLog('Sidebar cam glance: "' + Copy(Trim(AUserText), 1, 90) + '"');
  TThread.CreateAnonymousThread(
    procedure
    var
      Img: string;
    begin
      if Cam <> nil then
        Img := Cam.CaptureFrameBase64(640)
      else
        Img := '';
      TThread.Queue(nil,
        procedure
        begin
          if Application.Terminated or (GChaos = nil) or (GChaos.AIClient = nil) then
            Exit;
          if Img <> '' then
            GChaos.AIClient.SendPromptWithScreenshot(AUserText, Img)
          else
            GChaos.AskAI(AUserText);
        end);
    end).Start;
end;

procedure TForm1.StartAutoCamWatchTimer;
begin
  { One-second heartbeat; CamWatchTick decides everything else (enable
    state, countdown, interval re-arm). Cheap enough to always run. }
  if FAutoCamWatchTimer <> nil then
    Exit;
  FAutoCamWatchTimer := TTimer.Create(Self);
  FAutoCamWatchTimer.Interval := 1000;
  FAutoCamWatchTimer.OnTimer := CamWatchTick;
  FAutoCamWatchTimer.Enabled := True;
  FCamWatchCountdown := 0;
  FLastWatchInterval := 0;
  FLastWatchEnabled := False;
  CamWatchBusy := False;
end;

procedure TForm1.CamWatchTick(Sender: TObject);
const
  { Motion threshold (EMA-smoothed changed-pixel fraction): ~1.2% of the
    160x120 analysis pixels moving counts as "genuine change in the room" -
    below that (webcam noise, compression shimmer) the glance is skipped
    and the API quota stays untouched. }
  MOTION_SEND_MIN = 0.012;
  { How long a cold camera gets to deliver motion frames before the probe
    gives up (driver open + a few preview frames). }
  PROBE_MS = 900;
var
  Chaos: TSkChaos;
  Cam: TYutaniWebcam;
begin
  if (FChaos = nil) or (FChaos.Webcam = nil) or FShuttingDown then
    Exit;

  { Enabled / interval bookkeeping: a live change through the controls
    panel re-arms the countdown within one tick; switching ON waits the
    first FULL interval instead of glancing immediately. }
  if FChaos.AutoCamWatchEnabled <> FLastWatchEnabled then
  begin
    FLastWatchEnabled := FChaos.AutoCamWatchEnabled;
    if FLastWatchEnabled then
      FCamWatchCountdown := Max(15, FChaos.AutoCamWatchIntervalSec)
    else
      FCamWatchCountdown := 0;
  end;
  if not FChaos.AutoCamWatchEnabled then
    Exit;
  if FChaos.AutoCamWatchIntervalSec <> FLastWatchInterval then
  begin
    FLastWatchInterval := FChaos.AutoCamWatchIntervalSec;
    FCamWatchCountdown := Max(15, FLastWatchInterval);
  end;

  if FCamWatchCountdown > 0 then
  begin
    Dec(FCamWatchCountdown);
    if FCamWatchCountdown > 0 then
      Exit;
  end;
  { Re-arm FIRST: a slow probe must not stack ticks (plus the unit-level
    CamWatchBusy flag guards the rare case of a probe still running when
    the next one is due - it is written by the background thread, so it
    lives OUTSIDE the form to survive a shutdown). }
  FCamWatchCountdown := Max(15, FChaos.AutoCamWatchIntervalSec);

  { AI gate: no endpoint / LLM off -> nothing to send, the probe would be
    wasted work. }
  if (not FChaos.AiEnabled) or (FChaos.AIClient = nil) then
  begin
    if FChaos.AIClient = nil then
      FChaos.EnsureAIClient('', '', '', '');
    if FChaos.AIClient = nil then
      Exit;
  end;
  if not FChaos.AIClient.IsConfigured then
    Exit;
  if CamWatchBusy then
    Exit;
  CamWatchBusy := True;

  { Capture the references on the MAIN thread; the thread body below only
    touches these locals + the unit-level flag - never form fields. }
  Chaos := FChaos;
  Cam := Chaos.Webcam;
  TThread.CreateAnonymousThread(
    procedure
    var
      WasRunning: Boolean;
      Motion: Single;
      Img: string;
      T0: Cardinal;
      SendIt: Boolean;
    begin
      try
        if Cam = nil then
          Exit;
        { Session bracket: the avatar's destructor waits for this block
          before releasing the webcam, so the camera work below can never
          race a freed module. }
        if not Cam.BeginSession then
          Exit;
        try
          WasRunning := Cam.Running;
          if not WasRunning then
          begin
            { Cold glance: open the camera briefly (~1 s) purely to MEASURE
              motion - the LED blinks for the probe, and no API quota is
              spent unless something actually moved. }
            if not Cam.Start(0) then
              Exit;
            T0 := GetTickCount;
            repeat
              Sleep(50);
            until (Cam.FrameCount >= 3) or (GetTickCount - T0 > PROBE_MS);
          end;
          Motion := Cam.MotionDelta;
          SendIt := Motion >= MOTION_SEND_MIN;
          if SendIt then
            Img := Cam.CaptureFrameBase64(640)
          else
            Img := '';
          if not WasRunning then
            Cam.Stop;
        finally
          Cam.EndSession;
        end;
        if Img = '' then
          Exit;
        TThread.Queue(nil,
          procedure
          begin
            if Application.Terminated or (GChaos = nil) or (GChaos.AIClient = nil) then
              Exit;
            if (not GChaos.AiEnabled) or (not GChaos.AIClient.IsConfigured) then
              Exit;
            GChaos.AppendDebugLog(Format('Auto cam glance: motion %.3f >= %.3f, sending webcam snapshot', [Motion, MOTION_SEND_MIN]));
            GChaos.AIClient.SendPromptWithScreenshot(
              '[internal event] Periodic webcam glance: the auto-watch timer captured a fresh webcam frame because motion was detected in the room. ' +
              'Look at the attached image and react briefly in character (max 2 sentences) if you notice anything new or noteworthy; ' +
              'if the scene is essentially unchanged, reply with just [neutral] and a very short dry line.',
              Img);
          end);
      finally
        { Unit-level (NOT a form field): written from this thread, read by
          the timer on the main thread - a plain Boolean with a benign
          race, and it survives a shutdown without dangling Self. }
        CamWatchBusy := False;
      end;
    end).Start;
end;

procedure TForm1.OnAvatarTouched(Sender: TObject; const AZoneName: string; ADurationSec: Double);
var
  Ev: string;
begin
  {   - Paket B: the avatar's touch poke arrived on the main thread
    (the render thread queued it after the cursor rested on the
    hologram long enough). The zone wording matches the specification
    ('eye' -> poking the eye, 'face' -> touching / stroking the hologram
    face), the duration reads in seconds with one decimal. The event
    goes to the AI as an internal sensor reading - the avatar's own
    SendAiEvent (inside TSkChaos) already refreshes the senses context,
    so we route through the avatar's public bridge instead of talking
    to FAIClient directly: one place gates on Enabled + IsConfigured,
    one place logs. AZoneName 'eye' also gets a small local gesture
    ([shake]/[nod]-class PURE head reaction) even with the AI disabled,
    so the avatar always ACKNOWLEDGES being poked - deliberately NOT
    [alert]: that tag switches EmotionMode := emAlert with the red alarm
    colour, and a mouse poke must never flip the whole avatar mood. }
  if (FChaos = nil) then
    Exit;
  if SameText(AZoneName, 'eye') then
    Ev := Format('The user has been poking your eye with the mouse cursor for %.1f seconds. React in character (annoyed / sarcastic is fine), keep it short.', [ADurationSec])
  else
    Ev := Format('The user has been touching / stroking your hologram face with the mouse for %.1f seconds. React briefly in character.', [ADurationSec]);
  { Local reflex independent of the AI: a poked eye SHAKES (pure head
    movement, no mode / colour switch), a stroked face tilts - the avatar
    reacts physically even offline without touching EmotionMode. }
  if SameText(AZoneName, 'eye') then
    FChaos.HandleAICommandTag('shake')
  else
    FChaos.HandleAICommandTag('tilt');
  { AI path: gated on Enabled + IsConfigured inside SendAiEvent; while
    the AI is off the poke still got its physical reaction above. }
  FChaos.SendAiEvent(Ev);
end;

procedure TForm1.OnHighlighterDraw(ASender: TObject; const ACanvas: ISkCanvas; const ADest: TRectF; const AOpacity: Single);
var
  Cur: TPoint;
  Pt: TPointF;
begin
  if (FChaos = nil) or (not FChaos.HighlighterBusy) then
    Exit;
  if GetCursorPos(Cur) then
  begin
    { Convert physical screen coordinates (GetCursorPos) into logical FMX form coordinates }
    Pt := ScreenToClient(PointF(Cur.X, Cur.Y));
    FChaos.RenderHighlighterOverlay(ACanvas, 1 / 60, Pt.X, Pt.Y, True);
  end
  else
    FChaos.RenderHighlighterOverlay(ACanvas, 1 / 60, -16000, -16000, True);
end;

procedure TForm1.HighlightTick(Sender: TObject);
begin
  if (FChaos = nil) or (FHighlightHost = nil) then
    Exit;
  if FChaos.HighlighterBusy then
  begin
    if not FHighlightHost.Visible then
    begin
      FHighlightHost.Visible := True;
      FHighlightHost.BringToFront;
    end;
    FHighlightHost.Redraw;
    { Force layered transparent FMX form repaint so the trail renders every frame }
    Self.Invalidate;
  end
  else if FHighlightHost.Visible then
  begin
    FHighlightHost.Visible := False;
    Self.Invalidate;
  end;
end;


procedure TForm1.OnHighlighterWake(Sender: TObject);
begin
  if FHighlightHost = nil then
    Exit;
  if not FHighlightHost.Visible then
  begin
    FHighlightHost.Visible := True;
    FHighlightHost.BringToFront;
  end;
  FHighlightHost.Redraw;
  if FHighlightTick <> nil then
    FHighlightTick.Enabled := True;
end;

procedure TForm1.SetupDwmPreview;
var
  Wnd: HWND;
  Attr: Integer;
begin
  Wnd := WindowHandleToPlatform(Self.Handle).Wnd;
  if Wnd = 0 then
    Exit;
  Attr := 1;
  FDwmEnabled := Succeeded(DwmSetWindowAttribute(Wnd, DWMWA_FORCE_ICONIC_REPRESENTATION, @Attr, SizeOf(Attr)));
  if FDwmEnabled then
  begin
    Attr := 1;
    DwmSetWindowAttribute(Wnd, DWMWA_HAS_ICONIC_BITMAP, @Attr, SizeOf(Attr));
  end;
end;

procedure TForm1.SendIconicThumbnail(Wnd: HWND; AMaxWidth, AMaxHeight: Integer);
var
  Bmp: HBITMAP;
begin
  if (FChaos = nil) or (AMaxWidth <= 0) or (AMaxHeight <= 0) then
    Exit;
  if AMaxWidth > AMaxHeight then
    AMaxWidth := AMaxHeight;
  Bmp := CaptureAvatarBitmap(AMaxWidth, AMaxHeight);
  if Bmp = 0 then
    Exit;
  try
    DwmSetIconicThumbnail(Wnd, Bmp, 0);
  finally
    DeleteObject(Bmp);
  end;
end;

procedure TForm1.SendIconicLivePreview(Wnd: HWND);
var
  Bmp: HBITMAP;
begin
  if FChaos = nil then
    Exit;
  Bmp := CaptureAvatarBitmap(Round(FChaos.Width), Round(FChaos.Height));
  if Bmp = 0 then
    Exit;
  try
    DwmSetIconicLivePreviewBitmap(Wnd, Bmp, nil, 0);
  finally
    DeleteObject(Bmp);
  end;
end;

function TForm1.CaptureAvatarBitmap(AWidth, AHeight: Integer): HBITMAP;
const
  BACKDROP: Cardinal = $FF1C1310;
var
  Img: FMX.Graphics.TBitmap;
  M: FMX.Graphics.TBitmapData;
  X, Y, OffX, OffY, SrcX, SrcY: Integer;
  SrcRow, DstRow: PCardinal;
  BI: TBitmapInfo;
  DC: HDC;
  BitsPtr: Pointer;
begin
  Result := 0;
  if (FChaos = nil) or (AWidth <= 0) or (AHeight <= 0) then
    Exit;
  Img := FChaos.MakeScreenshot;
  if Img = nil then
    Exit;
  try
    if not Img.Map(TMapAccess.Read, M) then
    begin
      Result := 0;
      Exit;
    end;
    try
      FillChar(BI, SizeOf(BI), 0);
      BI.bmiHeader.biSize := SizeOf(TBitmapInfoHeader);
      BI.bmiHeader.biWidth := AWidth;
      BI.bmiHeader.biHeight := -AHeight;
      BI.bmiHeader.biPlanes := 1;
      BI.bmiHeader.biBitCount := 32;
      BI.bmiHeader.biCompression := BI_RGB;
      DC := GetDC(0);
      try
        Result := CreateDIBSection(DC, BI, DIB_RGB_COLORS, BitsPtr, 0, 0);
      finally
        ReleaseDC(0, DC);
      end;
      if (Result = 0) or (BitsPtr = nil) then
        Exit;

      OffX := (AWidth - Img.Width) div 2;
      OffY := (AHeight - Img.Height) div 2;
      for Y := 0 to AHeight - 1 do
      begin
        DstRow := PCardinal(PByte(BitsPtr) + Y * AWidth * 4);
        SrcY := Y - OffY;
        if (SrcY >= 0) and (SrcY < Img.Height) then
          SrcRow := PCardinal(PByte(M.Data) + SrcY * M.Pitch)
        else
          SrcRow := nil;
        for X := 0 to AWidth - 1 do
        begin
          SrcX := X - OffX;
          if (SrcRow <> nil) and (SrcX >= 0) and (SrcX < Img.Width) then
            DstRow^ := PCardinal(PByte(SrcRow) + SrcX * 4)^
          else
            DstRow^ := BACKDROP;
          Inc(DstRow);
        end;
      end;
    finally
      Img.Unmap(M);
    end;
  finally
    Img.Free;
  end;
end;

function TForm1.CaptureScreenBase64(AMaxWidth: Integer): string;
var
  ScreenW, ScreenH: Integer;
  SrcDC, MemDC: HDC;
  SrcBmp, OldBmp: HBITMAP;
  BI: TBitmapInfo;
  BitsPtr: Pointer;
  Surf: TBitmapSurface;
  DstW, DstH, X, Y: Integer;
  SrcRow, DstRow: PCardinal;
  Stream: TMemoryStream;
  Params: TBitmapCodecSaveParams;
begin
  {   - Paket 5: WinAPI screen grab -> FMX TBitmap -> JPEG(75) ->
    base64 data URL. GetDC(0) addresses the primary monitor's whole
    desktop (the union area would need per-monitor handling); BitBlt
    copies it into a 32-bpp DIB section we own, the pixels are scaled
    into a TBitmap with a plain nearest-pixel loop (no GDI stretch -
    keeps colour conversion in OUR hands: TBitmap.SaveToFile encodes
    JPEG through the FMX codec at the quality set below). '' on ANY
    failure: the caller degrades to a plain-text request. }
  Result := '';
  if AMaxWidth < 160 then
    AMaxWidth := 160;
  ScreenW := GetSystemMetrics(SM_CXSCREEN);
  ScreenH := GetSystemMetrics(SM_CYSCREEN);
  if (ScreenW <= 0) or (ScreenH <= 0) then
    Exit;

  FillChar(BI, SizeOf(BI), 0);
  BI.bmiHeader.biSize := SizeOf(TBitmapInfoHeader);
  BI.bmiHeader.biWidth := ScreenW;
  BI.bmiHeader.biHeight := -ScreenH;
  BI.bmiHeader.biPlanes := 1;
  BI.bmiHeader.biBitCount := 32;
  BI.bmiHeader.biCompression := BI_RGB;

  SrcDC := GetDC(0);
  MemDC := 0;
  SrcBmp := 0;
  BitsPtr := nil;
  try
    if SrcDC = 0 then
      Exit;
    MemDC := CreateCompatibleDC(SrcDC);
    if MemDC = 0 then
      Exit;
    SrcBmp := CreateDIBSection(MemDC, BI, DIB_RGB_COLORS, BitsPtr, 0, 0);
    if (SrcBmp = 0) or (BitsPtr = nil) then
      Exit;
    OldBmp := SelectObject(MemDC, SrcBmp);
    try
      if not BitBlt(MemDC, 0, 0, ScreenW, ScreenH, SrcDC, 0, 0, SRCCOPY) then
        Exit;
    finally
      SelectObject(MemDC, OldBmp);
    end;

    DstW := ScreenW;
    DstH := ScreenH;
    if DstW > AMaxWidth then
    begin
      DstW := AMaxWidth;
      DstH := Max(1, Round(ScreenH * (AMaxWidth / ScreenW)));
    end;

    Surf := TBitmapSurface.Create;
    try
      Surf.SetSize(DstW, DstH, TPixelFormat.BGRA);
      for Y := 0 to DstH - 1 do
      begin
        SrcRow := PCardinal(PByte(BitsPtr) + ((Y * ScreenH) div DstH) * ScreenW * 4);
        DstRow := PCardinal(Surf.Scanline[Y]);
        for X := 0 to DstW - 1 do
        begin
          DstRow^ := PCardinal(PByte(SrcRow) + ((X * ScreenW) div DstW) * 4)^ or $FF000000;
          Inc(DstRow);
        end;
      end;

      Stream := TMemoryStream.Create;
      try
        Params.Quality := 75;
        if (not TBitmapCodecManager.SaveToStream(Stream, Surf, '.jpg', @Params)) or (Stream.Size = 0) then
          Exit;
        Result := 'data:image/jpeg;base64,' +
          TNetEncoding.Base64.EncodeBytesToString(Stream.Memory, Stream.Size);
      finally
        Stream.Free;
      end;
    finally
      Surf.Free;
    end;
  finally
    if SrcBmp <> 0 then
      DeleteObject(SrcBmp);
    if MemDC <> 0 then
      DeleteDC(MemDC);
    ReleaseDC(0, SrcDC);
  end;
end;

procedure TForm1.FormDestroy(Sender: TObject);
begin
  FShuttingDown := True;
  GChaos := nil;
  RemoveTopmostHook;
  {   - Auto AI Cam Glance: stop the countdown BEFORE the avatar dies - a
    tick during teardown would probe a half-destroyed webcam. The form owns
    the timer (Create(Self)), so freeing it here is enough. }
  if FAutoCamWatchTimer <> nil then
  begin
    FAutoCamWatchTimer.Enabled := False;
    FAutoCamWatchTimer.Free;
    FAutoCamWatchTimer := nil;
  end;
  if FHighlightTick <> nil then
  begin
    FHighlightTick.Enabled := False;
    FHighlightTick.Free;
    FHighlightTick := nil;
  end;
  FHighlightHost := nil;
  if Form2 <> nil then
    Form2.SaveSettingsIfBuilt;

  { Head preset flush on the way down: the active head's visual / mesh
    state (style slots, per-part colours, rotation, placement) lives in
    its own preset INI, so it is written here while the avatar still
    exists - the same save the per-change handlers and the panel's close
    path already perform. A read-only preset folder must never block
    quitting, hence the guard. }
  if FChaos <> nil then
  begin
    try
      FChaos.SaveCurrentMeshPreset;
    except
    end;
  end;
  { - Director Sidebar: persist geometry / mode / open flag and free
    the panel while its controls are still intact (the avatar may already
    be gone - the sidebar's poll tolerates that). }
  ShutDownDirectorSideBar;
  if FChaos <> nil then
    FChaos.Active := False;
  FChaos := nil;
end;

procedure TForm1.FormShow(Sender: TObject);
begin
  if Assigned(FChaos) then
    FChaos.ApplyClickThrough;
  if FWndProcHook <> nil then
    RemoveTopmostHook;
  InstallTopmostHook;
  SetupDwmPreview;
end;

end.

