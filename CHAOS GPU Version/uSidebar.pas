unit uSidebar;

{ Director Sidebar: a slim, freely scalable, dockable #34352D
  darkmode direction panel for the C.H.A.O.S. avatar.

  Window shell:
  - Borderless (BorderStyle None), transparent, StayOnTop top-level form whose
    whole surface is ONE full-client TRectangle (FBackRect, XRadius/YRadius 14,
    fill $FF34352D, 1px $FF4A4C41 edge) - real rounded corners, no system
    frame, no title bar.
  - 8-direction window resizing AND drag-to-move run directly through
    FBackRect.OnMouseMove / OnMouseDown (NO extra resize grips): the outer
    6 px band picks the cursor + WM_SYSCOMMAND sizing code ($F001..$F008,
    minimum 260 x 170 px), the inner area starts the native move loop
    ($F012). The modal SendMessage returns when the loop ends, so docking is
    evaluated right after the mouse is released.
  - TChaosSidebarMode (smFloating / smLeft / smRight / smTop / smBottom):
    dropping the window within ~24 px of a monitor edge docks it there
    (animated, auto-hide capable), dropping it anywhere else leaves it as a
    free-floating scalable dark dock.

  Darkmode: EVERY control is an own dark TRectangle / TCircle + TLabel pair
  ($FF262721 surfaces, $FF3F4137 hover, #00C8B4 teal accent, #ECEEE8 text);
  TEdit / TMemo get their style 'background' resource recolored to $FF262721
  at runtime, and the Mode / Emotion / AI Preset / Screen / Dock / render
  style selectors are own dark popup panels - no stock FMX control anywhere.

  Sidebar state persists in ai.ini ([Sidebar] SidebarMonitor / SidebarMode /
  SidebarLeft / SidebarTop / SidebarWidth / SidebarHeight / SidebarPinned /
  SidebarOpen). uAppTray gets a "Director Sidebar" tray entry, uControls a
  matching button and Unit1 wires startup / shutdown; this unit intentionally
  does NOT use uControls (uControls uses uSidebar for its button - the
  reverse reference would be a uses cycle), it locates the avatar through the
  same form-walk FindChaos performs and opens the settings panel through the
  OnDirectorSideBarSettings hook Unit1 installs. }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.IniFiles,
  System.Math, System.Generics.Collections, Winapi.Windows, Winapi.Messages,
  FMX.Platform, FMX.Platform.Win, FMX.Types, FMX.Controls, FMX.Forms,
  FMX.Graphics, FMX.Objects, FMX.StdCtrls, FMX.Edit, FMX.ListBox, FMX.Memo,
  Yutani.Chaos.Skia.GPU, Yutani.AI.Client, Yutani.Webcam;

type
  { Where the sidebar sits: free-floating or docked to one of the four edges
    of its monitor (docked modes carry the auto-hide behaviour). }
  TChaosSidebarMode = (smFloating, smLeft, smRight, smTop, smBottom);

  { One row of the dark popup selector (Caption shown, Tag passed back). }
  TSideBarPopupItem = record
    Caption: string;
    Tag: Integer;
  end;

  TDirectorSideBarForm = class(TForm)
  private
    { The live avatar, located through the same form walk uControls.FindChaos
      performs (uSidebar must NOT use uControls - uControls uses uSidebar for
      its Director Sidebar button, the reverse reference would be a cycle). }
    FChaos: TSkChaos;
    FChaosChecked: Boolean;
    { Shell ---------------------------------------------------------------- }
    FBackRect: TRectangle;
    FMode: TChaosSidebarMode;
    FPinned: Boolean;
    FMonitorIndex: Integer;
    { Saved geometry - the resize result is BOTH the float size and the dock
      size, exactly as specified. }
    FSaveLeft, FSaveTop, FSaveWidth, FSaveHeight: Single;
    { Top bar: Dock/Float selector, Screen selector, smart Spawn/Despawn on
      the left; THREE round mini buttons on the right - Settings (blue),
      Pin (teal/grey), Close (red). }
    FDockBtn: TRectangle;
    FScreenBtn: TRectangle;
    FSpawnBtn: TRectangle;
    FSettingsBtn: TCircle;
    FSettingsDot: TCircle;
    FPinBtn: TCircle;
    FPinDot: TCircle;
    FCloseBtn: TCircle;
    FCloseDot: TCircle;
    { AI & chat area. }
    FPresetBtn: TRectangle;
    FChatMemo: TMemo;
    FInputEdit: TEdit;
    FModeBtn: TRectangle;
    FSendBtn: TRectangle;
    FStopBtn: TRectangle;
    FStatusLbl: TLabel;
    { compact toggle BAR (row 3, next to Mode): AI / STT / TTS as
      small dark BUTTONS whose SetBtnActive state carries the on/off look
      (teal outline + brighter surface when on). AI = LLM master switch
      (Ch.AiEnabled), STT = Ch.VoiceSttEnabled, TTS = Ch.VoiceTtsEnabled;
      every toggle persists to the SAME ai.ini keys ([AI] Enabled, [Voice]
      SttEnabled / TtsEnabled) the settings panel round-trips, so both UIs
      store one truth. The row is EXTENSIBLE - one more MakeBtn + one
      ButtonClick case arm + one Relayout position adds Auto-Dim / Phantom /
      Tracking later. }
    FAiBtn: TRectangle;
    FSttBtn: TRectangle;
    FTtsBtn: TRectangle;
    { Mimic / direction area. }
    FEmotionBtn: TRectangle;
    { Render style selector sharing the Emotion button's row: one more
      dark button (FStyleBtn) whose popup lists the eight holo styles in
      Ord(THoloStyle) order; a pick routes through the avatar's
      slot-aware style switch (per-style appearance from the active head
      preset, persisted to the head preset INI). The caption mirrors the
      live style through RefreshStyleCaption - the same dark-button
      pattern as FEmotionBtn, no styled combo left. }
    FStyleBtn: TRectangle;
    FNodBtn: TRectangle;
    FShakeBtn: TRectangle;
    FTiltBtn: TRectangle;
    FGlitchBtn: TRectangle;
    FLookUserBtn: TRectangle;
    FLookScreenBtn: TRectangle;
    { quick avatar positioning: one compact button (popup with
      Bottom-Left / Bottom-Center / Bottom-Right / Screen Center /
      Top-Left / Top-Right) that snaps the C.H.A.O.S. host window - and
      with it the avatar - to the named spot of its monitor. }
    FPosBtn: TRectangle;
    {   - webcam face-follow toggle, DIRECTLY beside the Speaker button:
    'Follow: Off' / 'Follow: On' - flips the avatar's
    Webcam.FaceFollowEnabled, opens/closes the camera and persists the
    state to the SAME ai.ini [Webcam] FaceFollow key the settings panel's
    checkbox uses. Caption + teal SetBtnActive look sync through
    RefreshFollowCaption / UpdateToggleBoxes (poll-driven, so a panel-side
    toggle shows up here within 400 ms too). }
    FFollowBtn: TRectangle;
    {  Piper speaker selection for multi-speaker voices: one
      compact button whose popup lists every speaker id the loaded .onnx
      offers (VoiceSpeakerCount, capped at 20 rows) and routes the pick
      straight into Ch.VoiceSpeakerId. Caption shows the live id. }
    FSpeakerBtn: TRectangle;
    {   screen vision trigger: compact button next to Send -
    sends the current input (or the default "describe my screen" prompt)
    together with a FRESH screenshot to the AI (multimodal request through
    the host's vision hook). }
    FVisionBtn: TRectangle;
    {   - Webcam vision trigger: compact button DIRECTLY beside Screen -
    sends the current input (or the default "look into the webcam" prompt)
    together with one fresh WEBCAM snapshot to the AI. The camera is opened
    for exactly that picture (on-demand start/stop inside the host's
    webcam module), so this never keeps the LED lit. Routes through the
    OnDirectorSideBarCam hook - same cycle-free pattern as the Screen
    button's vision hook. }
    FCamBtn: TRectangle;
    {   - clipboard send trigger: compact 'Clip' button DIRECTLY beside Cam
    in the send / vision row - reads the clipboard text (IFMXClipboard
    service), prepends the input edit's text as an instruction when it is
    non-empty (UserPrompt + CRLF + ClipText) and sends the combined turn
    through the avatar's AskAI / DoSend path. Empty clipboard AND empty
    input logs a hint instead of sending nothing. }
    FClipBtn: TRectangle;
    { Own dark popup selector shared by Dock / Screen / Mode / Emotion /
      AI Preset. FPopupKind routes the row click, FPopupActiveTag marks the
      currently selected row with the teal accent. }
    FPopup: TRectangle;
    FPopupRows: TList<TRectangle>;
    FPopupItems: TList<TSideBarPopupItem>;
    FPopupKind: Integer;
    FPopupActiveTag: Integer;
    { Chat send mode: 0 = Direct Speak, 1 = Ask AI (Voice), 2 = Ask AI
      (Silent). }
    FAskMode: Integer;
    { Dark backdrops behind the styled memo / edit (their stock style
      paints light) - repositioned in Relayout together with the controls
      they frame. }
    FMemoBg: TRectangle;
    FEditBg: TRectangle;
    { Silent ask bookkeeping: TTS is switched off for the request and
      restored when the answer text arrives (or after 30 s). }
    FSilentAsk: Boolean;
    {   reentrancy guards. FInitializing suppresses SideBarResize /
      Relayout work while CreateSideBar / InitShell still set up geometry
      (the FMX resize chain fires inside ClientWidth / Left / Top
      assignments); FInRelayout blocks recursive Relayout entries (e.g. a
      style ApplyStyleLookup triggering a resize pass). Together they kill
      the TListHelper.InternalDoDelete8 stack overflow: that one came from
      the z-order manipulation 'ABg.Index := AControl.Index' inside
      FitBackdrop, which is now set ONCE at creation (DarkenStyledControl)
      and never touched again during Relayout. }
    FInitializing: Boolean;
    FInRelayout: Boolean;
    FSilentSince: Cardinal;
    FSilentPrevTts: Boolean;
    { Polling (400 ms): spawn button caption, voice status label + chat
      mirror, silent-ask restore, monitor self-healing, auto-hide checks and
      the dark-style retry for the memo / edit. }
    FPollTimer: TTimer;
    FLastStatus: string;
    FLastAIStatus: string;
    FStylesDarkened: Boolean;
    { Slide animation (EaseInOutCubic, ~280 ms) for dock / undock and the
      auto-hide in/out travel. }
    FAnimTimer: TTimer;
    FAnimFrom: TPointF;
    FAnimTo: TPointF;
    FAnimStart: Cardinal;
    FAnimActive: Boolean;
    FAnimDone: TProc;
    { Single-shot buffer so the "done" callback can nil FAnimDone BEFORE
      invoking it (the callback may start the next slide immediately). }
    FAnimCallback: TProc;
    {   v0.7 - avatar relocation bookkeeping (Despawn -> move ->
      Respawn): while the avatar plays its despawn scanline the pending
      target sits in FMoveX / FMoveY (FMoveSpot mirrors the popup row
      for logging). The avatar's OnDespawnComplete event drains the
      flag the moment csFinished lands; the 400 ms poll is the fallback
      (event unwired externally, avatar replaced mid-despawn) and
      FMoveSince (GetTickCount) feeds the 5 s safety timeout so a stuck
      request can never linger forever. }
    FMovePending: Boolean;
    FMoveSpot: Integer;
    FMoveX, FMoveY: Single;
    FMoveSince: Cardinal;
    { Auto-hide state (docked + FPinned = False only). }
    FAutoHidden: Boolean;
    FVerticalLayout: Boolean;
    { Shell helpers. }
    function SideBarHwnd: HWND;
    function EdgeAt(AX, AY: Single): Integer;
    procedure BackRectMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure BackRectMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure EvaluateDockAfterMove;
    { Monitor / self-healing. }
    function MonitorRect(AIndex: Integer): TRectF;
    function PrimaryMonitorIndex: Integer;
    function MonitorUnderWindow: Integer;
    procedure ValidateMonitorSetup;
    procedure MoveToMonitor(AIndex: Integer);
    { Dock geometry + animation + auto-hide. }
    function DockTargetPos: TPointF;
    function AutoHidePos: TPointF;
    procedure SetMode(AMode: TChaosSidebarMode; AAnimate: Boolean);
    procedure AnimateTo(const ATarget: TPointF; ADone: TProc);
    procedure AnimTick(Sender: TObject);
    procedure UpdateAutoHide;
    { Control factory + dark styling. }
    function MakeBtn(const ACaption: string; ATag: Integer; AOnClick: TNotifyEvent): TRectangle;
    procedure MakeBtnLabel(ARect: TRectangle; const ACaption: string);
    procedure BtnMouseEnter(Sender: TObject);
    procedure BtnMouseLeave(Sender: TObject);
    procedure CloseBtnMouseEnter(Sender: TObject);
    procedure CloseBtnMouseLeave(Sender: TObject);
    {   settings dot hover: blue -> light blue. }
    procedure SettingsBtnMouseEnter(Sender: TObject);
    procedure SettingsBtnMouseLeave(Sender: TObject);
    procedure SetBtnCaption(ARect: TRectangle; const ACaption: string);
    {   teal "on" state for the AI / STT / TTS toggle buttons. }
    procedure SetBtnActive(ARect: TRectangle; AActive: Boolean);
    function DarkenStyledControl(AControl: TControl): TRectangle;
    { Keeps one dark backdrop flush around its control during Relayout. }
    procedure FitBackdrop(ABg: TRectangle; AControl: TControl);
    {   100% dark: forces the styled control through its style
      chain (ApplyStyleLookup, TStyledControl-only) and then HIDES every
      background-ish style object ('background', 'content' and any child
      TShape / TRectangle) via Opacity 0 + Visible False - that works even
      when the resource is a plain TControl and no TShape, and it lets our
      own dark FMemoBg / FEditBg backdrops show through immediately. The
      inner text ('text' / 'prompt') is recolored to CL_TEXT so the writing
      stays readable before and after every resize. }
    procedure DarkenOneStyledControl(AControl: TControl);
    { Same treatment from the OnApplyStyleLookup event: FMX re-applies the
      stock style after a resize / DPI change and would resurrect the white
      surfaces - this hook re-hides them the moment that happens. }
    procedure StyledControlApplyStyle(Sender: TObject);
    procedure DarkenStyledControls;
    { Layout. }
    procedure Relayout;
    procedure SideBarResize(Sender: TObject);
    { Popup selector. }
    procedure ShowPopup(AKind: Integer; const AItems: TArray<TSideBarPopupItem>; AActiveTag: Integer; AAnchor: TControl);
    procedure ClosePopup;
    procedure PopupRowClick(Sender: TObject);
    { Shared click routing (Tag identifies the button). }
    procedure ButtonClick(Sender: TObject);
    procedure InputKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
    { Feature handlers. }
    procedure DoSend;
    procedure DoStop;
    procedure ToggleMic;
    procedure ToggleVoice;
    {   vision send: routes the Screen button's text through
      the OnDirectorSideBarVision hook (fresh screenshot + multimodal AI
      request, all host-side); DoSend falls back to plain AskAI when no
      host hooked up. The keyword detector (WantsScreenVision) runs in
      DoSend, so BOTH entry points (button + typed/spoken keywords) land
      here. }
    procedure DoVisionSend(const AText: string);
    {   - Webcam vision send: routes the Cam button's text through the
      OnDirectorSideBarCam hook (one on-demand webcam snapshot + multimodal
      AI request, all host-side); falls back to the plain AskAI path when
      no host is wired. The cam-phrase keywords ("schau mich an", ...)
      are detected centrally inside TSkChaos.AskAI, so the typed/spoken
      path needs no detector of its own here. }
    procedure DoCamSend(const AText: string);
    {   - clipboard send: reads the clipboard text, combines it with the
    input edit's text (non-empty -> instruction line above the payload)
    and sends the turn to the AI through DoSend's ask-mode routing. }
    procedure DoClipSend;
    {   - webcam face-follow toggle (Follow button, beside Speaker): flips
      Webcam.FaceFollowEnabled on the avatar, opens/closes the camera
      (async on ON - a cold driver open takes 0.5-2 s and must not freeze
      the sidebar) and persists the state to ai.ini [Webcam] FaceFollow -
      the exact key the settings panel's checkbox reads, so both UIs stay
      in sync. }
    procedure DoToggleFollow;
    {   - caption sync for the Follow button ('Follow: Off' / 'Follow: On')
      from the avatar's live Webcam.FaceFollowEnabled; called from the
      poll and after the toggle so panel-side changes land here too. }
    procedure RefreshFollowCaption;
    {   True when the text asks for a look at the screen
      ('schau mal', 'look at my screen', 'what's on my screen', 'klick
      auf', 'click on' ...) - DoSend attaches a screenshot to exactly
      those chat turns. }
    function WantsScreenVision(const AText: string): Boolean;
    { Syncs the AI / STT / TTS toggle buttons from the live avatar
      (poll / show): on = teal outline + bright surface. }
    procedure UpdateToggleBoxes;
    { Writes the avatar's AI / STT / TTS master switch state to ai.ini
      ([AI] Enabled, [Voice] SttEnabled / TtsEnabled) - the same keys the
      settings panel round-trips, so both UIs store one truth. }
    procedure PersistAiToggles;
    {   v0.7 - avatar relocation (Despawn -> move -> Respawn): the
      OnDespawnComplete handler the avatar calls on the main thread, and
      the shared executor that sets the parked position and re-Spawns
      (also used by the poll fallback). }
    procedure AvatarDespawnComplete(Sender: TObject);
    procedure ExecutePendingAvatarMove(Ch: TSkChaos);
    {   snaps the avatar control to one of the six standard spots
      of its host window (which spans the whole monitor): bottom-left /
      bottom-center / bottom-right / screen center / top-left / top-right.
      Tag 0..5, matching PosItems. A visible avatar dissolves first and
      re-forms at the new spot; an already-dissolved one moves + spawns
      directly. }
    procedure MoveAvatarTo(ASpot: Integer);
    procedure RefreshPresetCaption;
    procedure RefreshSpawnCaption;
    procedure RefreshEmotionCaption;
    { Caption sync for the render style button (poll / show driven). }
    procedure RefreshStyleCaption;
    {   syncs the Speaker button caption with the avatar's live
      VoiceSpeakerId / VoiceSpeakerCount ('Speaker 0/1' for single-speaker
      voices, 'Speaker 2/5' for multi-speaker ones). }
    procedure RefreshSpeakerCaption;
    { Chat history mirror: appends one line (AI or user), trims to 60. }
    procedure AppendChat(const ALine: string; AIsAI: Boolean);
    { True when the current window aspect is portrait (narrow). }
    procedure PollTick(Sender: TObject);
    { Avatar locator with re-scan (the avatar is created by Unit1 before the
      first ShowDirectorSideBar, but a nil result is retried every poll). }
    function Chaos: TSkChaos;
    { Builds every control (called once from the class factory). }
    procedure BuildControls;
    { Startup pass: persisted state, monitor validation, first placement. }
    procedure InitShell;
    { Reads the persisted [Sidebar] block from ai.ini (monitor, mode, float
      position, size, pin state) into the fields. }
    procedure LoadState;
    procedure DoFormShow(Sender: TObject);
    procedure DoDestroy(Sender: TObject);
    { Persists the sidebar geometry + mode. AClosed = True stores the open
      flag as 0 (the close button / toggle path). }
    procedure SaveState(AClosed: Boolean = False);
  public
    { Class factory: creates the form WITHOUT the FMX designer constructor
      chain (CreateNew keeps .fmx streaming away), then runs the shell setup.
      Called by ShowDirectorSideBar. }
    constructor CreateSideBar(AOwner: TComponent);
    destructor Destroy; override;
  end;

var
  GDirectorSideBar: TDirectorSideBarForm = nil;
  { Wired by Unit1: the sidebar's Settings button opens the main control
    panel (Form2). uSidebar must not reference uControls directly (uControls
    already uses uSidebar for its Director Sidebar button - the reverse
    reference would be a uses cycle), so the host installs this hook. }
  OnDirectorSideBarSettings: TNotifyEvent = nil;
  {   vision hook, wired by Unit1: hands the sidebar's
    Screen button / keyword-triggered chat turns to the host, which
    captures the primary monitor (CaptureScreenBase64) and pushes the
    text + image into the AI client's SendPromptWithScreenshot. Same
    cycle-avoidance reason as the settings hook: the capture helper
    lives on TForm1, and uSidebar must not reference Unit1. Signature:
    (const AUserText: string) - the host builds the screenshot itself
    (FRESH pixels at send time, never a cached one). }
  OnDirectorSideBarVision: procedure(const AUserText: string) of object = nil;
  {   - Webcam vision hook, wired by Unit1: hands the sidebar's Cam button
    turns to the host, which takes ONE on-demand webcam snapshot (the
    module starts the camera for the picture and stops right after - the
    LED only blinks) and pushes text + image into the AI client's
    SendPromptWithScreenshot. Same cycle-avoidance reason as the hooks
    above: the capture lives on the avatar's webcam module, and uSidebar
    must not reference Unit1. Signature mirrors OnDirectorSideBarVision. }
  OnDirectorSideBarCam: procedure(const AUserText: string) of object = nil;

{ Creates (first call) and shows the Director Sidebar; persists Open = 1. }
procedure ShowDirectorSideBar;
{ Tray / panel entry point: shows a hidden sidebar, hides a visible one. }

procedure ToggleDirectorSideBar;
{ True when ai.ini remembers the sidebar as open - Unit1 restores it on
  startup with this check. }

function DirectorSideBarOpenStored: Boolean;
{ Shutdown path for Unit1.FormDestroy: flush state and free the form. }

procedure ShutDownDirectorSideBar;

implementation

const
  { ---- palette -----------------------------------------------------------
    Background #34352D, 1px edge #4A4C41, button surface #262721, hover
    #3F4137, teal accent #00C8B4, text #ECEEE8, pin-off grey #7E8276, close
    red #E04F5F (hover #FF5E6E). TAlphaColor layout is $AABBGGRR. }
  CL_BACK = $FF34352D;
  CL_EDGE = $FF4A4C41;
  CL_BTN = $FF262721;
  CL_BTN_HOT = $FF3F4137;
  CL_TEAL = $FF00C8B4;
  CL_TEXT = $FFECEEE8;
  CL_PIN_GREY = $FF7E8276;
  CL_CLOSE_RED = $FFE04F5F;
  CL_CLOSE_RED_HOT = $FF5E6E;
  {   v0.7 - text-selection highlight for FChatMemo / FInputEdit: the
    stock FMX SelectionFill is tuned for the light style and vanishes on
    the dark surfaces; this translucent blue reads clearly on both
    #262721 button surfaces and the dark backdrops (TAlphaColor layout
    is $AABBGGRR). }
  CL_SELECT = $6618B8FF;
  {   settings mini button (round, top right): blue #3897F0, hover
    #58ACFF (TAlphaColor layout is $AABBGGRR). }
  CL_SETTINGS_BLUE = $FFF09738;
  CL_SETTINGS_BLUE_HOT = $FFFFAC58;

  { Geometry: 6 px resize band, 24 px edge-dock snap distance, 4 px visible
    strip while auto-hidden, minimum window 260 x 170, slide duration. }
  EDGE_BAND = 6;
  DOCK_SNAP = 24;
  AUTOHIDE_STRIP = 4;
  MIN_W = 260;
  MIN_H = 170;
  ANIM_MS = 800;
  DEF_W = 320;
  {   portrait budget (all controls stacked): top bar 44 + status
    row 30 + toggle row 32 + preset 32 + memo + fixed tail 238 = H, so the
    Avatar Pos row always ends flush at H - 10. DEF_H 640 gives the memo a
    comfortable 264 px; below H ~ 436 the memo clamps to its 60 px minimum
    and the stack overflows rather than leaving a gap. Landscape docks the
    whole mimic block right - see Relayout. }
  DEF_H = 640;

  { WM_SYSCOMMAND sizing codes (the classic $F001..$F008 family) plus the
    native move loop. }
  SC_EDGE_LEFT = $F001;
  SC_EDGE_RIGHT = $F002;
  SC_EDGE_TOP = $F003;
  SC_EDGE_TOPLEFT = $F004;
  SC_EDGE_TOPRIGHT = $F005;
  SC_EDGE_BOTTOM = $F006;
  SC_EDGE_BOTTOMLEFT = $F007;
  SC_EDGE_BOTTOMRIGHT = $F008;
  SC_DRAG_MOVE = $F012;

  { Edge codes returned by EdgeAt (0 = interior). }
  EK_NONE = 0;
  EK_LEFT = 1;
  EK_RIGHT = 2;
  EK_TOP = 3;
  EK_BOTTOM = 4;
  EK_TOPLEFT = 5;
  EK_TOPRIGHT = 6;
  EK_BOTTOMLEFT = 7;
  EK_BOTTOMRIGHT = 8;

  { Button tags for the shared ButtonClick router. }
  TAG_DOCK = 1;
  TAG_SCREEN = 2;
  TAG_SPAWN = 3;
  TAG_SETTINGS = 4;
  TAG_PRESET = 7;
  TAG_MODE = 8;
  TAG_SEND = 9;
  TAG_STOP = 10;
  {   toggle bar click routing (the old checkbox tags 20-22 and
    the Mic / Voice tags 11 / 12 retired with their controls). }
  TAG_AI = 20;
  TAG_STT = 21;
  TAG_TTS = 22;
  {   quick avatar positioning popup. }
  TAG_POS = 23;
  TAG_EMOTION = 13;
  TAG_NOD = 14;
  TAG_SHAKE = 15;
  TAG_TILT = 16;
  TAG_GLITCH = 17;
  TAG_LOOKUSER = 18;
  TAG_LOOKSCREEN = 19;
  {  Piper speaker selector button. }
  TAG_SPEAKER = 24;
  {   Screen-vision send button (Screen/Vision row): fires
    DoVisionSend with the input text or the default describe prompt. }
  TAG_VISION = 25;
  {   - webcam vision button (Cam, directly beside Screen): fires
    DoCamSend with the input text or the default webcam prompt. }
  TAG_CAM = 26;
  {   - webcam face-follow toggle (Follow, directly beside Speaker):
    fires DoToggleFollow. }
  TAG_FOLLOW = 27;
  {   - clipboard send button (Clip, directly beside Cam in the send /
    vision row): reads the system clipboard's text through the FMX
    clipboard service, combines it with the input edit's text (when
    non-empty, as an instruction line above the clipboard payload) and
    sends the combined turn to the AI - one click turns a copied log /
    error / article into an avatar question. }
  TAG_CLIPBOARD = 28;
  {  render style selector button (beside Emotion in the mimic block):
    opens the PK_STYLE popup with the eight holo styles, the pick routes
    through the avatar's slot-aware SwitchHoloStyle - one more dark button
    instead of the stock light-painting TComboBox it replaces. }
  TAG_STYLE = 29;

  { Popup kinds. }
  PK_DOCK = 0;
  PK_SCREEN = 1;
  PK_MODE = 2;
  PK_EMOTION = 3;
  PK_PRESET = 4;
  {   avatar quick positioning rows. }
  PK_POS = 5;
  {  Piper speaker rows (Tag = speaker id). }
  PK_SPEAKER = 6;
  {  render style rows (Tag = Ord(THoloStyle), 0..7). }
  PK_STYLE = 7;

  { ai.ini section + key names (persistent sidebar configuration). }
  SB_SECTION = 'Sidebar';
  KB_MONITOR = 'SidebarMonitor';
  KB_MODE = 'SidebarMode';
  KB_LEFT = 'SidebarLeft';
  KB_TOP = 'SidebarTop';
  KB_WIDTH = 'SidebarWidth';
  KB_HEIGHT = 'SidebarHeight';
  KB_PINNED = 'SidebarPinned';
  KB_OPEN = 'SidebarOpen';

  {   - webcam face-follow persistence: the SAME section + key the settings
    panel's SaveAiSettings/LoadAiSettings use (uControls), so the sidebar's
    Follow button and the panel's checkbox are two views of one stored
    truth. DoToggleFollow writes it directly (TMemIniFile + UpdateFile,
    exactly like SaveState below). }
  WB_SECTION = 'Webcam';
  WB_FACEFOLLOW = 'FaceFollow';

  {   - AI / voice master switch persistence: the SAME [AI] Enabled /
    [Voice] SttEnabled / [Voice] TtsEnabled keys the settings panel's
    LoadAiSettings / SaveAiSettings round-trip, so the sidebar's toggle
    buttons and the panel's checkboxes are two views of one stored
    truth. PersistAiToggles writes them directly (TMemIniFile +
    UpdateFile, exactly like SaveState / DoToggleFollow). }
  AIC_SECTION = 'AI';
  AIC_ENABLED = 'Enabled';
  VOICE_SECTION = 'Voice';
  VOICE_STT_ENABLED = 'SttEnabled';
  VOICE_TTS_ENABLED = 'TtsEnabled';

{ ---------------------------------------------------------------------------- }
{ Helpers                                                                       }
{ ---------------------------------------------------------------------------- }

function EaseInOutCubic(AT: Single): Single;
begin
  { Standard ease-in-out cubic: slow start, fast middle, soft landing - the
    curve the ~280 ms dock slide uses. }
  if AT < 0.5 then
    Result := 4 * AT * AT * AT
  else
    Result := 1 - Power(-2 * AT + 2, 3) / 2;
end;

{ Popup item helper: builds one TSideBarPopupItem inline (open array
  constructor argument). }
function Item(const ACaption: string; ATag: Integer): TSideBarPopupItem;
begin
  Result.Caption := ACaption;
  Result.Tag := ATag;
end;

{ Static popup lists (Delphi has no array-of-record literals, so each
  selector has one builder function returning a TArray<TSideBarPopupItem>). }
function DockItems: TArray<TSideBarPopupItem>;
begin
  SetLength(Result, 5);
  Result[0] := Item('Float', 0);
  Result[1] := Item('Dock: Left', 1);
  Result[2] := Item('Dock: Right', 2);
  Result[3] := Item('Dock: Top', 3);
  Result[4] := Item('Dock: Bottom', 4);
end;

function ModeItems: TArray<TSideBarPopupItem>;
begin
  SetLength(Result, 3);
  Result[0] := Item('Direct Speak', 0);
  Result[1] := Item('Ask AI (Voice)', 1);
  Result[2] := Item('Ask AI (Silent)', 2);
end;

function EmotionItems: TArray<TSideBarPopupItem>;
begin
  SetLength(Result, 4);
  Result[0] := Item('Neutral', 0);
  Result[1] := Item('Thinking', 1);
  Result[2] := Item('Happy', 2);
  Result[3] := Item('Alert', 3);
end;

{  render style rows: the eight holo styles in Ord(THoloStyle)
  order - the pick routes through the avatar's slot-aware style switch
  (per-style appearance from the active head preset, persisted to the
  head preset INI), exactly the list the old TComboBox offered. }
function StyleItems: TArray<TSideBarPopupItem>;
begin
  SetLength(Result, 8);
  Result[0] := Item('Hologram', 0);
  Result[1] := Item('Android Circuit', 1);
  Result[2] := Item('Cyber Matrix', 2);
  Result[3] := Item('Blueprint', 3);
  Result[4] := Item('Solid', 4);
  Result[5] := Item('Darkmode', 5);
  Result[6] := Item('Cartoon', 6);
  Result[7] := Item('Biomech Scales', 7);
end;

{   quick avatar positioning: the six standard spots. Tags match
  the case arms in MoveAvatarTo. }
function PosItems: TArray<TSideBarPopupItem>;
begin
  SetLength(Result, 6);
  Result[0] := Item('Bottom-Left', 0);
  Result[1] := Item('Bottom-Center', 1);
  Result[2] := Item('Bottom-Right', 2);
  Result[3] := Item('Screen Center', 3);
  Result[4] := Item('Top-Left', 4);
  Result[5] := Item('Top-Right', 5);
end;

{ Monitor enumeration WITHOUT a GChaos dependency: the avatar's own
  DisplayInfo needs a live TSkChaos, but the sidebar must also work before
  one exists. This reads the FMX Screen display list (TRectF bounds) into
  the same TChaosDisplayInfo shape (TRect bounds) the tray menu shows -
  System.Types' Rect() round-converts each edge. }
function ChaosDisplayInfoAt(AIndex: Integer): TChaosDisplayInfo;
begin
  Result.Bounds := TRect.Empty;
  Result.Primary := False;
  if (AIndex >= 0) and (AIndex < Screen.DisplayCount) then
  begin
    Result.Bounds := Screen.Displays[AIndex].BoundsRect.Round;
    Result.Primary := Screen.Displays[AIndex].Primary;
  end
  else if Screen.DisplayCount > 0 then
  begin
    Result.Bounds := Screen.Displays[0].BoundsRect.Round;
    Result.Primary := Screen.Displays[0].Primary;
  end;
end;

function SideBarIniPath: string;
begin
  { The SAME ai.ini the AI client and the settings panel use (beside the
    EXE), so the sidebar state travels with the application config. }
  Result := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + 'ai.ini';
end;

function DirectorSideBarOpenStored: Boolean;
var
  Ini: TMemIniFile;
begin
  Ini := TMemIniFile.Create(SideBarIniPath);
  try
    Result := Ini.ReadBool(SB_SECTION, KB_OPEN, False);
  finally
    Ini.Free;
  end;
end;

{ ---------------------------------------------------------------------------- }
{ TDirectorSideBarForm - shell                                                  }
{ ---------------------------------------------------------------------------- }

{ Caption helpers - declared BEFORE the class methods because SetMode (the
  dock button) already calls ModeCaption; unit routines must precede their
  first use or carry a forward declaration. }
function ModeCaption(AMode: TChaosSidebarMode): string;
begin
  case AMode of
    smLeft:
      Result := 'Dock: Left';
    smRight:
      Result := 'Dock: Right';
    smTop:
      Result := 'Dock: Top';
    smBottom:
      Result := 'Dock: Bottom';
  else
    Result := 'Float';
  end;
end;

function EmotionCaption(AEmotion: Integer): string;
begin
  case AEmotion of
    1:
      Result := 'Thinking';
    2:
      Result := 'Happy';
    3:
      Result := 'Alert';
  else
    Result := 'Neutral';
  end;
end;

{  render style caption: the button text mirrors the active holo style
  (Ord(THoloStyle) 0..7; anything out of range falls back to 'Hologram',
  the style the old combo's ItemIndex 0 stood for). }
function StyleCaption(AStyle: Integer): string;
begin
  case AStyle of
    1:
      Result := 'Android Circuit';
    2:
      Result := 'Cyber Matrix';
    3:
      Result := 'Blueprint';
    4:
      Result := 'Solid';
    5:
      Result := 'Darkmode';
    6:
      Result := 'Cartoon';
    7:
      Result := 'Biomech Scales';
  else
    Result := 'Hologram';
  end;
end;

function AskModeCaption(AMode: Integer): string;
begin
  case AMode of
    0:
      Result := 'Mode: Direct Speak';
    2:
      Result := 'Mode: Ask AI (Silent)';
  else
    Result := 'Mode: Ask AI (Voice)';
  end;
end;

function TDirectorSideBarForm.SideBarHwnd: HWND;
begin
  Result := FmxHandleToHWND(Handle);
end;

function TDirectorSideBarForm.Chaos: TSkChaos;
var
  I: Integer;

  { Depth-first walk for a TSkChaos anywhere below ARoot (children first,
    then every owned component - the avatar sits on Form1 either way). }

  function Walk(ARoot: TFMXObject): TSkChaos;
  var
    J: Integer;
    Kid: TFMXObject;
  begin
    Result := nil;
    if ARoot = nil then
      Exit;
    if ARoot is TSkChaos then
      Exit(TSkChaos(ARoot));
    for J := 0 to ARoot.ChildrenCount - 1 do
    begin
      Kid := ARoot.Children[J];
      Result := Walk(Kid);
      if Result <> nil then
        Exit;
    end;
  end;

begin
  { GChaos (uControls) is not referenced here on purpose - see the unit
    header. Screen-wide form walk instead, re-tried while nil because the
    avatar may spawn after the sidebar was created. }
  if (FChaos = nil) and (not FChaosChecked) then
  begin
    for I := 0 to Screen.FormCount - 1 do
    begin
      FChaos := Walk(Screen.Forms[I]);
      if FChaos <> nil then
        Break;
    end;
    FChaosChecked := FChaos <> nil;
    { FChaosChecked stays False while nothing was found so the next poll
      retries - the avatar can appear later; once found the walk never runs
      again (the avatar lives for the whole session). }
  end;
  Result := FChaos;
end;

constructor TDirectorSideBarForm.CreateSideBar(AOwner: TComponent);
begin
  inherited CreateNew(AOwner);
  { Frameless dark shell: no caption, no system border, layered window with
    the rounded TRectangle as the only visible surface. }
  Caption := 'Yutani Director Sidebar';
  BorderStyle := TFmxFormBorderStyle.None;
  Transparency := True;
  FormStyle := TFormStyle.StayOnTop;
  Position := TFormPosition.Designed;
  Fill.Color := TAlphaColorRec.Null;
  FMode := smFloating;
  FPinned := True;
  FMonitorIndex := 0;
  FSaveWidth := DEF_W;
  FSaveHeight := DEF_H;
  FSaveLeft := 0;
  FSaveTop := 0;
  FAskMode := 1;
  {   resize storm shield: everything until the end of InitShell is
    setup, the resize chain it triggers must not re-run Relayout /
    re-dock geometry on half-built state. }
  FInitializing := True;
  FPopupRows := TList<TRectangle>.Create;
  FPopupItems := TList<TSideBarPopupItem>.Create;
  OnResize := SideBarResize;
  OnDestroy := DoDestroy;
  OnShow := DoFormShow;
  BuildControls;
  InitShell;
end;

destructor TDirectorSideBarForm.Destroy;
begin
  FPopupRows.Free;
  FPopupItems.Free;
  inherited;
end;

procedure TDirectorSideBarForm.InitShell;
begin
  LoadState;
  ValidateMonitorSetup;
  { First placement: docked modes go straight to their dock slot (which
    now restores the stored position ALONG the edge), floating to the
    stored point (ValidateMonitorSetup already pulled both onto a live
    monitor). Left/Top are Integer in FMX - Round() converts. }
  if FMode = smFloating then
    SetBounds(Round(FSaveLeft), Round(FSaveTop), Round(FSaveWidth), Round(FSaveHeight))
  else
    SetBounds(Round(DockTargetPos.X), Round(DockTargetPos.Y), Round(FSaveWidth), Round(FSaveHeight));

  FInitializing := False;
  Relayout;
end;

function TDirectorSideBarForm.EdgeAt(AX, AY: Single): Integer;
var
  L, R, T, B: Boolean;
begin
  { Pure hit classification against the outer 6 px band of FBackRect (which
    spans the whole client area, so client coordinates ARE rect-relative).
    Corners win over edges so the diagonal cursors appear in the 6 x 6
    corners; anything inner returns EK_NONE (drag / default cursor). }
  L := AX < EDGE_BAND;
  R := AX > Width - EDGE_BAND;
  T := AY < EDGE_BAND;
  B := AY > Height - EDGE_BAND;
  if T and L then
    Exit(EK_TOPLEFT);
  if T and R then
    Exit(EK_TOPRIGHT);
  if B and L then
    Exit(EK_BOTTOMLEFT);
  if B and R then
    Exit(EK_BOTTOMRIGHT);
  if L then
    Exit(EK_LEFT);
  if R then
    Exit(EK_RIGHT);
  if T then
    Exit(EK_TOP);
  if B then
    Exit(EK_BOTTOM);
  Result := EK_NONE;
end;

procedure TDirectorSideBarForm.BackRectMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
begin
  { Dynamic cursor from the edge band - crDefault in the interior. The
    cursor constants are the FMX TCursor members crSizeNWSE / crSizeNESW /
    crSizeWE / crSizeNS. }
  case EdgeAt(X, Y) of
    EK_LEFT, EK_RIGHT:
      FBackRect.Cursor := crSizeWE;
    EK_TOP, EK_BOTTOM:
      FBackRect.Cursor := crSizeNS;
    EK_TOPLEFT, EK_BOTTOMRIGHT:
      FBackRect.Cursor := crSizeNWSE;
    EK_TOPRIGHT, EK_BOTTOMLEFT:
      FBackRect.Cursor := crSizeNESW;
  else
    FBackRect.Cursor := crDefault;
  end;
end;

procedure TDirectorSideBarForm.BackRectMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  Edge, SysCmd: Integer;
begin
  if Button <> TMouseButton.mbLeft then
    Exit;
  { Left button: edge band starts the matching 8-direction resize loop,
    the interior starts the native move loop. Both run INSIDE SendMessage,
    so the call returns exactly when the user releases the button - the
    docking evaluation happens right after, with the final geometry. }
  Edge := EdgeAt(X, Y);
  case Edge of
    EK_LEFT:
      SysCmd := SC_EDGE_LEFT;
    EK_RIGHT:
      SysCmd := SC_EDGE_RIGHT;
    EK_TOP:
      SysCmd := SC_EDGE_TOP;
    EK_BOTTOM:
      SysCmd := SC_EDGE_BOTTOM;
    EK_TOPLEFT:
      SysCmd := SC_EDGE_TOPLEFT;
    EK_TOPRIGHT:
      SysCmd := SC_EDGE_TOPRIGHT;
    EK_BOTTOMLEFT:
      SysCmd := SC_EDGE_BOTTOMLEFT;
    EK_BOTTOMRIGHT:
      SysCmd := SC_EDGE_BOTTOMRIGHT;
  else
    SysCmd := SC_DRAG_MOVE;
  end;
  ReleaseCapture;
  SendMessage(SideBarHwnd, WM_SYSCOMMAND, SysCmd, 0);
  { Loop ended (button released). Whatever happened: normalize the size to
    the 260 x 170 minimum FIRST, then re-evaluate mode / monitor / bounds. }
  var Mon := MonitorRect(MonitorUnderWindow);
  if (Mon.Width <= 0) or (Mon.Height <= 0) then
    Mon := MonitorRect(FMonitorIndex);
  var MaxW := Max(MIN_W, Mon.Width * (2.0 / 3.0));
  var MaxH := Max(MIN_H, Mon.Height * (2.0 / 3.0));
  if (Width < MIN_W) or (Width > MaxW) then
    Width := Round(EnsureRange(Width, MIN_W, MaxW));
  if (Height < MIN_H) or (Height > MaxH) then
    Height := Round(EnsureRange(Height, MIN_H, MaxH));
  FSaveWidth := Width;
  FSaveHeight := Height;
  EvaluateDockAfterMove;

end;

procedure TDirectorSideBarForm.EvaluateDockAfterMove;
var
  Mon: TRectF;
  NewMode: TChaosSidebarMode;
  MonIdx: Integer;
begin
  { Which monitor does the window centre sit on NOW? The dock decision is
    made against that monitor's work area edges (24 px snap band). }
  MonIdx := MonitorUnderWindow;
  if MonIdx < 0 then
    MonIdx := FMonitorIndex;
  FMonitorIndex := MonIdx;
  Mon := MonitorRect(MonIdx);
  NewMode := smFloating;
  if Left <= Mon.Left + DOCK_SNAP then
    NewMode := smLeft
  else if Left + Width >= Mon.Right - DOCK_SNAP then
    NewMode := smRight
  else if Top <= Mon.Top + DOCK_SNAP then
    NewMode := smTop
  else if Top + Height >= Mon.Bottom - DOCK_SNAP then
    NewMode := smBottom;
  if NewMode <> FMode then
    SetMode(NewMode, True)
  else if FMode <> smFloating then
  begin
    { Same mode: re-fit into the (possibly resized) dock slot - which
      keeps the position along the edge. }
    Left := Round(DockTargetPos.X);
    Top := Round(DockTargetPos.Y);
  end
  else
  begin
    { Floating: clamp into the monitor work area (all Single math, rounded
      once at the end). }
    FSaveLeft := Min(Max(Left, Mon.Left), Mon.Right - Width);
    FSaveTop := Min(Max(Top, Mon.Top), Mon.Bottom - Height);
    Left := Round(FSaveLeft);
    Top := Round(FSaveTop);
  end;
  SaveState;
end;

function TDirectorSideBarForm.MonitorRect(AIndex: Integer): TRectF;
begin
  { Virtual desktop bounds of monitor AIndex (physical px), or an empty rect
    for a dead index. Screen.DisplayCount / Displays refresh on every read,
    so unplugged monitors disappear from the list immediately. }
  Result := TRectF.Empty;
  if (AIndex >= 0) and (AIndex < Screen.DisplayCount) then
    Result := TRectF.Create(Screen.Displays[AIndex].BoundsRect);
end;

function TDirectorSideBarForm.PrimaryMonitorIndex: Integer;
var
  I: Integer;
begin
  { First match wins; the fallback 0 keeps a single-head setup stable even
    when no Primary flag is set (paranoia - Windows always sets one). }
  Result := 0;
  for I := 0 to Screen.DisplayCount - 1 do
    if Screen.Displays[I].Primary then
      Exit(I);
end;

function TDirectorSideBarForm.MonitorUnderWindow: Integer;
var
  I: Integer;
  R: TRectF;
  CX, CY: Single;
begin
  { Index of the monitor containing the window CENTRE (ties resolve to the
    first hit), -1 when the centre left the virtual desktop entirely. }
  Result := -1;
  CX := Left + Width / 2;
  CY := Top + Height / 2;
  for I := 0 to Screen.DisplayCount - 1 do
  begin
    R := Screen.Displays[I].BoundsRect;
    if (CX >= R.Left) and (CX < R.Right) and (CY >= R.Top) and (CY < R.Bottom) then
      Exit(I);
  end;
end;

procedure TDirectorSideBarForm.ValidateMonitorSetup;
var
  Mon: TRectF;
begin
  { Self-healing pass (startup and every poll tick - the poll IS the
    WM_DISPLAYCHANGE watchdog, checking Screen.Displays live): the stored
    monitor must still exist, a floating position must still be inside it
    (fully), and a docked window must still land on visible ground. Anything
    dead falls back to the PRIMARY display with a sane default position -
    the sidebar never ends up outside the visible desktop. }
  if (FMonitorIndex < 0) or (FMonitorIndex >= Screen.DisplayCount) then
  begin
    FMonitorIndex := PrimaryMonitorIndex;
    if FMode = smFloating then
    begin
      Mon := MonitorRect(FMonitorIndex);
      FSaveLeft := Mon.Left + 80;
      FSaveTop := Mon.Top + 80;
    end;
  end
  else
  begin
    Mon := MonitorRect(FMonitorIndex);
    if FMode = smFloating then
    begin
      if (FSaveLeft < Mon.Left - Width) or (FSaveLeft > Mon.Right - 40) or (FSaveTop < Mon.Top - Height) or (FSaveTop > Mon.Bottom - 40) then
      begin
        FSaveLeft := Mon.Left + 80;
        FSaveTop := Mon.Top + 80;
      end;
    end;
  end;
  Mon := MonitorRect(FMonitorIndex);
  if (Mon.Width > 0) and (Mon.Height > 0) then
  begin
    FSaveWidth := EnsureRange(FSaveWidth, MIN_W, Max(MIN_W, Mon.Width * (2.0 / 3.0)));
    FSaveHeight := EnsureRange(FSaveHeight, MIN_H, Max(MIN_H, Mon.Height * (2.0 / 3.0)));
  end
  else
  begin
    FSaveWidth := Max(FSaveWidth, MIN_W);
    FSaveHeight := Max(FSaveHeight, MIN_H);
  end;
end;

procedure TDirectorSideBarForm.MoveToMonitor(AIndex: Integer);
var
  Mon: TRectF;
begin
  { Screen popup pick: remember the target, clamp / re-place onto it. A
    floating window keeps its size and lands at a proportional spot on the
    new monitor; docked modes re-fit into the new monitor's edge slot. }
  if (AIndex < 0) or (AIndex >= Screen.DisplayCount) then
    Exit;
  Mon := MonitorRect(FMonitorIndex);
  FMonitorIndex := AIndex;
  if FMode = smFloating then
  begin
    FSaveLeft := MonitorRect(AIndex).Left + 80;
    FSaveTop := MonitorRect(AIndex).Top + 80;
    Left := Round(FSaveLeft);
    Top := Round(FSaveTop);
  end
  else
  begin
    Left := Round(DockTargetPos.X);
    Top := Round(DockTargetPos.Y);
  end;
  SaveState;
end;

function TDirectorSideBarForm.DockTargetPos: TPointF;
var
  Mon: TRectF;
begin
  {   free edge docking WITHOUT the centering lock: a side-docked
    window keeps the height it was dropped at (FSaveTop clamped into the
    monitor), a top/bottom-docked window keeps its horizontal spot
    (FSaveLeft clamped). Only the dock coordinate itself is forced flush
    to the edge; the OTHER axis is exactly where the user left the window,
    so it slides in and out at that height / position. The docked SIZE is
    still the saved size (the resize result doubles as the dock
    dimension). }
  Mon := MonitorRect(FMonitorIndex);
  case FMode of
    smLeft:
      Result := TPointF.Create(Mon.Left, Min(Max(FSaveTop, Mon.Top), Mon.Bottom - Height));
    smRight:
      Result := TPointF.Create(Mon.Right - Width, Min(Max(FSaveTop, Mon.Top), Mon.Bottom - Height));
    smTop:
      Result := TPointF.Create(Min(Max(FSaveLeft, Mon.Left), Mon.Right - Width), Mon.Top);
    smBottom:
      Result := TPointF.Create(Min(Max(FSaveLeft, Mon.Left), Mon.Right - Width), Mon.Bottom - Height);
  else
    Result := TPointF.Create(FSaveLeft, FSaveTop);
  end;
end;

function TDirectorSideBarForm.AutoHidePos: TPointF;
var
  Mon: TRectF;
begin
  { Parked position: only a 4 px strip peeks out so the user can grab the
    window and pull it back. Docked modes only - smFloating never hides. }
  Mon := MonitorRect(FMonitorIndex);
  case FMode of
    smLeft:
      Result := TPointF.Create(Mon.Left - Width + AUTOHIDE_STRIP, Top);
    smRight:
      Result := TPointF.Create(Mon.Right - AUTOHIDE_STRIP, Top);
    smTop:
      Result := TPointF.Create(Left, Mon.Top - Height + AUTOHIDE_STRIP);
    smBottom:
      Result := TPointF.Create(Left, Mon.Bottom - AUTOHIDE_STRIP);
  else
    Result := TPointF.Create(Left, Top);
  end;
end;

procedure TDirectorSideBarForm.SetMode(AMode: TChaosSidebarMode; AAnimate: Boolean);
var
  Target: TPointF;
begin
  if AMode = FMode then
    Exit;
  FMode := AMode;
  FAutoHidden := False;
  SetBtnCaption(FDockBtn, ModeCaption(FMode));
  if FMode = smFloating then
  begin
    { Undock: the window stays exactly where it was dropped - a free,
      freely scalable dark dock in the middle of the screen. }
    FSaveLeft := Left;
    FSaveTop := Top;
    if AAnimate then
      AnimateTo(TPointF.Create(Left, Top), nil);
  end
  else
  begin
    {   remember WHERE along the edge the user dropped the window
      BEFORE docking, so DockTargetPos keeps that spot: the current window
      position clamped into the monitor is the best guess for "where along
      the edge" in every case (drag-drop as well as the dock popup). }
    FSaveLeft := Min(Max(Left, MonitorRect(FMonitorIndex).Left), MonitorRect(FMonitorIndex).Right - Width);
    FSaveTop := Min(Max(Top, MonitorRect(FMonitorIndex).Top), MonitorRect(FMonitorIndex).Bottom - Height);
    Target := DockTargetPos;
    if AAnimate then
      AnimateTo(Target, nil)
    else
    begin
      Left := Round(Target.X);
      Top := Round(Target.Y);
    end;
    if not FPinned then
      UpdateAutoHide;
  end;
  SaveState;
end;

procedure TDirectorSideBarForm.AnimateTo(const ATarget: TPointF; ADone: TProc);
begin
  { 280 ms ease-in-out cubic slide. The timer runs at ~60 Hz; every tick
    interpolates Left / Top from the captured start point. ADone fires once
    when the target is reached (used to re-check auto-hide afterwards). }
  FAnimFrom := TPointF.Create(Left, Top);
  FAnimTo := ATarget;
  FAnimStart := GetTickCount;
  FAnimDone := ADone;
  FAnimActive := True;
  FAnimTimer.Enabled := True;
end;

procedure TDirectorSideBarForm.AnimTick(Sender: TObject);
var
  T: Single;
begin
  if not FAnimActive then
  begin
    FAnimTimer.Enabled := False;
    Exit;
  end;
  T := Min((GetTickCount - FAnimStart) / ANIM_MS, 1.0);
  Left := Round(FAnimFrom.X + (FAnimTo.X - FAnimFrom.X) * EaseInOutCubic(T));
  Top := Round(FAnimFrom.Y + (FAnimTo.Y - FAnimFrom.Y) * EaseInOutCubic(T));
  if T >= 1.0 then
  begin
    FAnimActive := False;
    FAnimTimer.Enabled := False;
    if Assigned(FAnimDone) then
    begin
      { Nil the field first: the callback may start the NEXT slide. }
      FAnimCallback := FAnimDone;
      FAnimDone := nil;
      FAnimCallback;
    end;
  end;
end;

procedure TDirectorSideBarForm.UpdateAutoHide;
var
  Cur: TPoint;
  R: TRect;
begin
  { Auto-hide logic (docked + unpinned only): the window slides out to the
    4 px strip when the cursor is far from it, and slides back in when the
    cursor touches the strip / window. Runs from the 400 ms poll - cheap
    enough and flicker-free thanks to the eased slide. }
  if (FMode = smFloating) or FPinned or (not Visible) or FAnimActive then
    Exit;
  if not GetCursorPos(Cur) then
    Exit;
  R := Rect(Round(Left), Round(Top), Round(Left + Width), Round(Top + Height));
  { Grab zone: the window itself plus 24 px around it (InflateRect takes
    the DX and DY deltas separately). }
  InflateRect(R, DOCK_SNAP, DOCK_SNAP);
  if PtInRect(R, Cur) then
  begin
    if FAutoHidden then
    begin
      FAutoHidden := False;
      AnimateTo(DockTargetPos, nil);
    end;
  end
  else if (not FAutoHidden) then
  begin
    FAutoHidden := True;
    AnimateTo(AutoHidePos, nil);
  end;
end;

function TDirectorSideBarForm.MakeBtn(const ACaption: string; ATag: Integer; AOnClick: TNotifyEvent): TRectangle;
begin
  { Dark button factory: TRectangle surface ($FF262721, 1 px $FF4A4C41 edge,
    8 px corners) + centered TLabel (#ECEEE8) - no stock FMX button. Tag
    carries the button identity, OnClick routes through ButtonClick. }
  Result := TRectangle.Create(Self);
  Result.Parent := FBackRect;
  Result.HitTest := True;
  Result.Fill.Color := CL_BTN;
  Result.Stroke.Kind := TBrushKind.Solid;
  Result.Stroke.Color := CL_EDGE;
  Result.Stroke.Thickness := 1;
  Result.XRadius := 8;
  Result.YRadius := 8;
  Result.Tag := ATag;
  Result.OnClick := AOnClick;
  Result.OnMouseEnter := BtnMouseEnter;
  Result.OnMouseLeave := BtnMouseLeave;
  Result.Cursor := crHandPoint;
  MakeBtnLabel(Result, ACaption);
end;

procedure TDirectorSideBarForm.MakeBtnLabel(ARect: TRectangle; const ACaption: string);
var
  L: TLabel;
begin
  L := TLabel.Create(ARect);
  L.Parent := ARect;
  L.Align := TAlignLayout.Client;
  L.Text := ACaption;
  L.HitTest := False;
  { FMX TLabel: alignment + color go through TextSettings (StyledSettings
    must be cleared first or the style overwrites them). }
  L.StyledSettings := [];
  L.TextSettings.HorzAlign := TTextAlign.Center;
  L.TextSettings.VertAlign := TTextAlign.Center;
  L.TextSettings.FontColor := CL_TEXT;
end;

procedure TDirectorSideBarForm.SetBtnCaption(ARect: TRectangle; const ACaption: string);
var
  I: Integer;
begin
  { Caption swap through the child label (index 0 - the label is the only
    child the factory adds). }
  if (ARect = nil) or (ARect.ChildrenCount = 0) then
    Exit;
  for I := 0 to ARect.ChildrenCount - 1 do
    if ARect.Children[I] is TLabel then
    begin
      (ARect.Children[I] as TLabel).Text := ACaption;
      Exit;
    end;
end;

procedure TDirectorSideBarForm.SetBtnActive(ARect: TRectangle; AActive: Boolean);
begin
  {   teal accent for the "on" state of the AI / STT / TTS toggle
    buttons: the surface brightens and the outline flips to teal, exactly
    the affordance the old Mic / Voice buttons carried. }
  if ARect = nil then
    Exit;
  if AActive then
  begin
    ARect.Fill.Color := CL_BTN_HOT;
    ARect.Stroke.Color := CL_TEAL;
  end
  else
  begin
    ARect.Fill.Color := CL_BTN;
    ARect.Stroke.Color := CL_EDGE;
  end;
end;

procedure TDirectorSideBarForm.UpdateToggleBoxes;
var
  Ch: TSkChaos;
begin
  { Mirrors the live avatar into the three toggle buttons (nil avatar =
    all off - they re-sync on the next poll once the avatar exists).
    The Follow button joins the same cadence: teal = face-follow on, so a
    panel-side checkbox toggle (or the ai.ini restore at startup) shows up
    here within one poll tick even though it was flipped elsewhere. }
  Ch := Chaos;
  SetBtnActive(FAiBtn, (Ch <> nil) and Ch.AiEnabled);
  SetBtnActive(FSttBtn, (Ch <> nil) and Ch.VoiceSttEnabled);
  SetBtnActive(FTtsBtn, (Ch <> nil) and Ch.VoiceTtsEnabled);
  SetBtnActive(FFollowBtn, (Ch <> nil) and (Ch.Webcam <> nil) and Ch.Webcam.FaceFollowEnabled);
end;

procedure TDirectorSideBarForm.PersistAiToggles;
var
  Ch: TSkChaos;
  Ini: TMemIniFile;
begin
  { ai.ini FIRST: a crash right after a toggle click must still restore the
    chosen state on the next start. TMemIniFile + UpdateFile, exactly like
    SaveState / DoToggleFollow - the SAME [AI] Enabled / [Voice]
    SttEnabled / [Voice] TtsEnabled keys the settings panel's
    LoadAiSettings / SaveAiSettings round-trip, so both UIs read one
    truth (the panel's open checkboxes follow through their 400 ms status
    poll). All writes run on the main thread (click here, panel handlers
    there), so the read-modify-write cycles never interleave. }
  Ch := Chaos;
  if Ch = nil then
    Exit;
  Ini := TMemIniFile.Create(SideBarIniPath);
  try
    Ini.WriteBool(AIC_SECTION, AIC_ENABLED, Ch.AiEnabled);
    Ini.WriteBool(VOICE_SECTION, VOICE_STT_ENABLED, Ch.VoiceSttEnabled);
    { While a silent ask holds the TTS side muted, the persisted value is
      the reserved pre-mute state - that mute is a transient per-request
      reservation, not a settings change. }
    if FSilentAsk then
      Ini.WriteBool(VOICE_SECTION, VOICE_TTS_ENABLED, FSilentPrevTts)
    else
      Ini.WriteBool(VOICE_SECTION, VOICE_TTS_ENABLED, Ch.VoiceTtsEnabled);
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
end;

procedure TDirectorSideBarForm.BtnMouseEnter(Sender: TObject);
begin
  if (Sender is TRectangle) and (TRectangle(Sender).Fill.Color = CL_BTN) then
    TRectangle(Sender).Fill.Color := CL_BTN_HOT;
end;

procedure TDirectorSideBarForm.BtnMouseLeave(Sender: TObject);
begin
  if (Sender is TRectangle) and (TRectangle(Sender).Fill.Color = CL_BTN_HOT) then
    TRectangle(Sender).Fill.Color := CL_BTN;
end;

procedure TDirectorSideBarForm.CloseBtnMouseEnter(Sender: TObject);
begin
  if FCloseDot <> nil then
    FCloseDot.Fill.Color := CL_CLOSE_RED_HOT;
end;

procedure TDirectorSideBarForm.CloseBtnMouseLeave(Sender: TObject);
begin
  if FCloseDot <> nil then
    FCloseDot.Fill.Color := CL_CLOSE_RED;
end;

procedure TDirectorSideBarForm.SettingsBtnMouseEnter(Sender: TObject);
begin
  if FSettingsDot <> nil then
    FSettingsDot.Fill.Color := CL_SETTINGS_BLUE_HOT;
end;

procedure TDirectorSideBarForm.SettingsBtnMouseLeave(Sender: TObject);
begin
  if FSettingsDot <> nil then
    FSettingsDot.Fill.Color := CL_SETTINGS_BLUE;
end;

function TDirectorSideBarForm.DarkenStyledControl(AControl: TControl): TRectangle;
begin
  { TMemo / TEdit keep the STOCK styled control look unless recolored. The
    reliable trick on every FMX build: text colors go through TextSettings
    directly, and a dark TRectangle sits BEHIND the control (inserted at
    the control's own child index) so the visible frame reads dark even
    when the style's own 'background' object stays light. }
  Result := nil;
  if AControl = nil then
    Exit;
  if AControl is TMemo then
  begin
    TMemo(AControl).StyledSettings := [];
    TMemo(AControl).TextSettings.FontColor := CL_TEXT;
  end
  else if AControl is TEdit then
  begin
    TEdit(AControl).StyledSettings := [];
    TEdit(AControl).TextSettings.FontColor := CL_TEXT;
  end;
  Result := TRectangle.Create(Self);
  Result.Parent := AControl.Parent;
  Result.Fill.Color := CL_BTN;
  Result.Stroke.Kind := TBrushKind.Solid;
  Result.Stroke.Color := CL_EDGE;
  Result.Stroke.Thickness := 1;
  Result.XRadius := 6;
  Result.YRadius := 6;
  Result.HitTest := False;
  { Inserted at the control's own index: the backdrop lands directly BELOW
    the framed control in the z-order (FMX has no send-to-back API). }
  Result.Index := AControl.Index;
end;

procedure TDirectorSideBarForm.FitBackdrop(ABg: TRectangle; AControl: TControl);
begin
  { Keeps one backdrop flush around its control (called from Relayout).
      NO z-order work here: 'ABg.Index := AControl.Index' ran inside
    every Relayout -> SideBarResize pass, and FMX's Children list
    re-indexing (TListHelper.InternalDoDelete8) re-triggered resize /
    realign recursively until the stack died. The backdrop index is set
    ONCE at creation (DarkenStyledControl) and stays valid - backdrops
    never need to move in z, only in x / y / w / h. }
  if (ABg = nil) or (AControl = nil) then
    Exit;
  ABg.Position.X := AControl.Position.X - 1;
  ABg.Position.Y := AControl.Position.Y - 1;
  ABg.Width := AControl.Width + 2;
  ABg.Height := AControl.Height + 2;
end;

procedure TDirectorSideBarForm.DarkenOneStyledControl(AControl: TControl);

  {   v0.7 - memo selection guard: True for style objects whose name
    (component name OR StyleName) marks them as part of the
    text-selection visuals ('selection', 'SelectionRect', ...).
    HideTree keeps those VISIBLE (only the white surfaces die) so the
    bright SelectionFill actually shows through instead of being
    opacity-0'd together with the backgrounds. A match that never
    occurs is simply a no-op - nothing else in the memo / edit styles
    is named / styled 'select*'. }
  function IsSelectionObject(ARes: TFmxObject): Boolean;
  var
    N: string;
  begin
    Result := False;
    if ARes = nil then
      Exit;
    N := LowerCase(ARes.Name + ' ' + ARes.StyleName);
    Result := Pos('select', N) > 0;
  end;

  procedure HideTree(ARes: TFmxObject);
  var
    J: Integer;
  begin
    if ARes = nil then
      Exit;
    if (ARes is TControl) and (not IsSelectionObject(ARes)) then
    begin
      TControl(ARes).Opacity := 0;
      TControl(ARes).Visible := False;
    end;
    for J := 0 to ARes.ChildrenCount - 1 do
      HideTree(ARes.Children[J]);
  end;

  procedure PaintText(ARes: TFmxObject; AColor: TAlphaColor);
  var
    J: Integer;
    TextSett: ITextSettings;
  begin
    if ARes = nil then
      Exit;
    if ARes is TText then
    begin
      TText(ARes).Color := AColor;
      TText(ARes).Opacity := 1;
    end;
    if Supports(ARes, ITextSettings, TextSett) then
    begin
      TextSett.StyledSettings := [];
      TextSett.TextSettings.FontColor := AColor;
    end;
    for J := 0 to ARes.ChildrenCount - 1 do
      PaintText(ARes.Children[J], AColor);
  end;

var
  Obj: TFmxObject;
  IsEdit: Boolean;
  TextSett: ITextSettings;
begin
  if AControl = nil then
    Exit;

  if AControl is TStyledControl then
    TStyledControl(AControl).ApplyStyleLookup;

  IsEdit := AControl = FInputEdit;

  { 1) Kill the white surfaces }
  Obj := AControl.FindStyleResource('background');
  if Obj <> nil then
    HideTree(Obj);
  if not IsEdit then
  begin
    Obj := AControl.FindStyleResource('content');
    if Obj <> nil then
      HideTree(Obj);
  end;


  { 2) Keep the TEXT alive but recolor it }
  Obj := AControl.FindStyleResource('text');
  if Obj <> nil then
    PaintText(Obj, CL_TEXT);
  Obj := AControl.FindStyleResource('prompt');
  if (Obj <> nil) and IsEdit then
    PaintText(Obj, CL_PIN_GREY);

  { 3) Belt and braces: our own TextSettings }
  if Supports(AControl, ITextSettings, TextSett) then
  begin
    TextSett.StyledSettings := [];
    TextSett.TextSettings.FontColor := CL_TEXT;
  end;

  { 4)   v0.7 - selection fill: FMX (re)applies the stock style on every
    style lookup / resize / DPI change and drags the memo / edit
    selection colour back to its light-style default (near-invisible on
    the dark backdrop) - re-stamp the bright blue here so the text
    selection survives every style round-trip. }
  if AControl = FChatMemo then
  begin
    FChatMemo.SelectionFill.Kind := TBrushKind.Solid;
    FChatMemo.SelectionFill.Color := CL_SELECT;
  end
  else if AControl = FInputEdit then
  begin
    FInputEdit.SelectionFill.Kind := TBrushKind.Solid;
    FInputEdit.SelectionFill.Color := CL_SELECT;
  end;

end;

procedure TDirectorSideBarForm.StyledControlApplyStyle(Sender: TObject);
begin
  { Fires every time FMX re-applies the stock style (first show, resize,
    DPI change) - the white surfaces come back with it, so the pass runs
    again immediately. }
  if (Sender <> nil) and (Sender is TControl) then
    DarkenOneStyledControl(TControl(Sender));
end;

procedure TDirectorSideBarForm.DarkenStyledControls;
begin
  { Second pass AFTER the form is shown (style objects exist then): both
    styled controls get their style chain forced and EVERY background-ish
    style object recolored to CL_BTN - the memo / edit inner surfaces are
    then 100% dark on the Windows FMX style. The backdrops from
    DarkenStyledControl frame them from behind. The retry flag only latches
    once at least one 'background' resource was actually found (before the
    first show they do not exist yet, so the poll simply tries again). }
  if FStylesDarkened then
    Exit;
  if not Visible then
    Exit;
  if FChatMemo <> nil then
    DarkenOneStyledControl(FChatMemo);
  if FInputEdit <> nil then
    DarkenOneStyledControl(FInputEdit);
  if (FChatMemo <> nil) and (FChatMemo.FindStyleResource('background') <> nil) and (FInputEdit <> nil) and (FInputEdit.FindStyleResource('background') <> nil) then
    FStylesDarkened := True;
end;

procedure TDirectorSideBarForm.BuildControls;
begin
  { ---- shell ----------------------------------------------------------- }
  FBackRect := TRectangle.Create(Self);
  FBackRect.Parent := Self;
  FBackRect.Align := TAlignLayout.Client;
  FBackRect.Fill.Color := CL_BACK;
  FBackRect.Stroke.Kind := TBrushKind.Solid;
  FBackRect.Stroke.Color := CL_EDGE;
  FBackRect.Stroke.Thickness := 1;
  FBackRect.XRadius := 14;
  FBackRect.YRadius := 14;
  { 8-direction resize + drag run directly on the background rectangle. }
  FBackRect.OnMouseMove := BackRectMouseMove;
  FBackRect.OnMouseDown := BackRectMouseDown;
  FBackRect.Cursor := crDefault;
  FBackRect.HitTest := True;

  { ---- top bar --------------------------------------------------------- }
  { Left: Float / Screen / Spawn-Despawn. Right: THREE round 22 px mini
    buttons - Settings (blue dot) -> Pin (teal/grey dot) -> Close (red dot).
    The old wide rectangular Settings button is gone; TAG_SETTINGS still
    routes through ButtonClick. }
  FDockBtn := MakeBtn('Float', TAG_DOCK, ButtonClick);
  FScreenBtn := MakeBtn('Monitor', TAG_SCREEN, ButtonClick);
  FSpawnBtn := MakeBtn('Spawn', TAG_SPAWN, ButtonClick);

  { Round settings mini button (top right, LEFT of pin + close): dark 22 px
    ring with a small blue #3897F0 dot (hover #58ACFF) - opens the main
    control panel through the OnDirectorSideBarSettings hook. }
  FSettingsBtn := TCircle.Create(Self);
  FSettingsBtn.Parent := FBackRect;
  FSettingsBtn.Width := 22;
  FSettingsBtn.Height := 22;
  FSettingsBtn.Fill.Color := CL_BTN;
  FSettingsBtn.Stroke.Kind := TBrushKind.Solid;
  FSettingsBtn.Stroke.Color := CL_EDGE;
  FSettingsBtn.Stroke.Thickness := 1;
  FSettingsBtn.OnClick := ButtonClick;
  FSettingsBtn.Tag := TAG_SETTINGS;
  FSettingsBtn.Cursor := crHandPoint;
  FSettingsBtn.OnMouseEnter := SettingsBtnMouseEnter;
  FSettingsBtn.OnMouseLeave := SettingsBtnMouseLeave;
  FSettingsDot := TCircle.Create(FSettingsBtn);
  FSettingsDot.Parent := FSettingsBtn;
  FSettingsDot.Align := TAlignLayout.Center;
  FSettingsDot.Width := 9;
  FSettingsDot.Height := 9;
  FSettingsDot.Fill.Color := CL_SETTINGS_BLUE;
  FSettingsDot.Stroke.Kind := TBrushKind.None;
  FSettingsDot.HitTest := False;

  { Round pin button (top right): dark 22 px ring + 9 px dot - grey when
    auto-hide is armed (unpinned), teal when pinned. }
  FPinBtn := TCircle.Create(Self);
  FPinBtn.Parent := FBackRect;
  FPinBtn.Width := 22;
  FPinBtn.Height := 22;
  FPinBtn.Fill.Color := CL_BTN;
  FPinBtn.Stroke.Kind := TBrushKind.Solid;
  FPinBtn.Stroke.Color := CL_EDGE;
  FPinBtn.Stroke.Thickness := 1;
  FPinBtn.OnClick := ButtonClick;
  FPinBtn.Tag := 5;
  FPinBtn.Cursor := crHandPoint;
  FPinDot := TCircle.Create(FPinBtn);
  FPinDot.Parent := FPinBtn;
  FPinDot.Align := TAlignLayout.Center;
  FPinDot.Width := 9;
  FPinDot.Height := 9;
  FPinDot.Fill.Color := CL_TEAL;
  FPinDot.Stroke.Kind := TBrushKind.None;
  FPinDot.HitTest := False;

  { Round close button right beside the pin: dark 22 px ring with a small
    red dot (hover #FF5E6E) - hides the sidebar and stores Open = 0. }
  FCloseBtn := TCircle.Create(Self);
  FCloseBtn.Parent := FBackRect;
  FCloseBtn.Width := 22;
  FCloseBtn.Height := 22;
  FCloseBtn.Fill.Color := CL_BTN;
  FCloseBtn.Stroke.Kind := TBrushKind.Solid;
  FCloseBtn.Stroke.Color := CL_EDGE;
  FCloseBtn.Stroke.Thickness := 1;
  FCloseBtn.OnClick := ButtonClick;
  FCloseBtn.Tag := 6;
  FCloseBtn.Cursor := crHandPoint;
  FCloseBtn.OnMouseEnter := CloseBtnMouseEnter;
  FCloseBtn.OnMouseLeave := CloseBtnMouseLeave;
  FCloseDot := TCircle.Create(FCloseBtn);
  FCloseDot.Parent := FCloseBtn;
  FCloseDot.Align := TAlignLayout.Center;
  FCloseDot.Width := 10;
  FCloseDot.Height := 10;
  FCloseDot.Fill.Color := CL_CLOSE_RED;
  FCloseDot.Stroke.Kind := TBrushKind.None;
  FCloseDot.HitTest := False;

  { ---- AI & chat ------------------------------------------------------- }
  FPresetBtn := MakeBtn('AI Preset', TAG_PRESET, ButtonClick);
  FChatMemo := TMemo.Create(Self);
  FChatMemo.Parent := FBackRect;
  FChatMemo.ReadOnly := True;
  FChatMemo.WordWrap := True;
  FChatMemo.StyledSettings := [];
  FChatMemo.TextSettings.FontColor := CL_TEXT;
  FChatMemo.TextSettings.Font.Size := 11;
  FChatMemo.CanFocus := False;
  FChatMemo.HitTest := True;
  FInputEdit := TEdit.Create(Self);
  FInputEdit.Parent := FBackRect;
  FInputEdit.StyledSettings := [];
  FInputEdit.TextSettings.FontColor := CL_TEXT;
  FInputEdit.TextSettings.Font.Size := 11;
  FInputEdit.TextPrompt := 'Message C.H.A.O.S...';
  FInputEdit.OnKeyDown := InputKeyDown;
  {   v0.7 - visible text selection: both text controls get an explicit
    bright SelectionFill - the stock colour is calibrated for the light
    style and a selection over the darkened memo / edit is practically
    invisible. DarkenOneStyledControl re-stamps this after every style
    (re)apply so FMX can never drag it back to the washed-out default. }
  FChatMemo.SelectionFill.Kind := TBrushKind.Solid;
  FChatMemo.SelectionFill.Color := CL_SELECT;
  FInputEdit.SelectionFill.Kind := TBrushKind.Solid;
  FInputEdit.SelectionFill.Color := CL_SELECT;
  {   re-darken the moment FMX (re)applies the stock style: the
    white 'background' / 'content' objects return on every style apply,
    and this hook hides them again in the same breath. }
  FInputEdit.OnApplyStyleLookup := StyledControlApplyStyle;
  FChatMemo.OnApplyStyleLookup := StyledControlApplyStyle;
  FModeBtn := MakeBtn(AskModeCaption(FAskMode), TAG_MODE, ButtonClick);
  FSendBtn := MakeBtn('Send', TAG_SEND, ButtonClick);
  FStopBtn := MakeBtn('Stop', TAG_STOP, ButtonClick);
  {   screen vision trigger right of Stop: sends the current
    input (or the default describe prompt) WITH a fresh screenshot. }
  FVisionBtn := MakeBtn('Screen', TAG_VISION, ButtonClick);
  {   - webcam vision trigger DIRECTLY beside Screen: one compact 'Cam'
    button; the row splits four ways in Relayout (Send / Screen / Cam /
    Stop). }
  FCamBtn := MakeBtn('Cam', TAG_CAM, ButtonClick);
  {   - clipboard trigger DIRECTLY beside Cam: one compact 'Clip' button;
    the send / vision row splits five ways in Relayout (Send / Screen /
    Cam / Clip / Stop). }
  FClipBtn := MakeBtn('Clip', TAG_CLIPBOARD, ButtonClick);
  FStatusLbl := TLabel.Create(Self);
  FStatusLbl.Parent := FBackRect;
  FStatusLbl.Text := 'Status: Idle';
  FStatusLbl.StyledSettings := [];
  FStatusLbl.TextSettings.FontColor := CL_PIN_GREY;
  FStatusLbl.TextSettings.Font.Size := 10;

  {   compact toggle BAR (row 3, beside the Mode button): AI (LLM
    master switch), STT (mic), TTS (voice) as small dark buttons whose
    SetBtnActive state shows on/off. Extend later (Auto-Dim / Phantom /
    Tracking) with one more MakeBtn + one ButtonClick arm + one Relayout
    position. }
  FAiBtn := MakeBtn('AI', TAG_AI, ButtonClick);
  FSttBtn := MakeBtn('STT', TAG_STT, ButtonClick);
  FTtsBtn := MakeBtn('TTS', TAG_TTS, ButtonClick);

  { ---- mimic / direction ----------------------------------------------- }
  FEmotionBtn := MakeBtn('Emotion: Neutral', TAG_EMOTION, ButtonClick);
  {  render style selector (beside the Emotion button): one more dark
    button whose popup lists the eight holo styles in Ord(THoloStyle)
    order - the SAME MakeBtn / ShowPopup / PopupRowClick pattern as the
    Emotion button, so the selector reads as part of the dark shell with
    NO stock styled control and no extra backdrop to keep flush. The
    caption starts at 'Hologram' (ItemIndex 0 of the old combo) and syncs
    live through RefreshStyleCaption. }
  FStyleBtn := MakeBtn('Hologram', TAG_STYLE, ButtonClick);
  FNodBtn := MakeBtn('Nod', TAG_NOD, ButtonClick);
  FShakeBtn := MakeBtn('Shake', TAG_SHAKE, ButtonClick);
  FTiltBtn := MakeBtn('Tilt', TAG_TILT, ButtonClick);
  FGlitchBtn := MakeBtn('Glitch', TAG_GLITCH, ButtonClick);
  FLookUserBtn := MakeBtn('Look User', TAG_LOOKUSER, ButtonClick);
  FLookScreenBtn := MakeBtn('Look Screen', TAG_LOOKSCREEN, ButtonClick);
  {   quick avatar positioning (bottom of the mimic block): popup
    with the six standard spots of the avatar's monitor. }
  FPosBtn := MakeBtn('Avatar Pos', TAG_POS, ButtonClick);
  {  Piper speaker selection (bottom of the mimic block,
    under Avatar Pos): popup with the loaded voice's speaker ids, the
    pick routes into Ch.VoiceSpeakerId live. Caption syncs through the
    poll (RefreshSpeakerCaption). }
  FSpeakerBtn := MakeBtn('Speaker 0', TAG_SPEAKER, ButtonClick);
  {   - webcam face-follow toggle DIRECTLY beside the Speaker button:
  'Follow: Off' / 'Follow: On' caption (RefreshFollowCaption) plus the
  teal SetBtnActive look (UpdateToggleBoxes); the row splits in half in
  Relayout. }
  FFollowBtn := MakeBtn('Follow: Off', TAG_FOLLOW, ButtonClick);

  { ---- dark popup selector --------------------------------------------- }
  FPopup := TRectangle.Create(Self);
  FPopup.Parent := FBackRect;
  FPopup.Visible := False;
  FPopup.Fill.Color := CL_BTN;
  FPopup.Stroke.Kind := TBrushKind.Solid;
  FPopup.Stroke.Color := CL_EDGE;
  FPopup.Stroke.Thickness := 1;
  FPopup.XRadius := 10;
  FPopup.YRadius := 10;
  FPopup.Tag := 9999;

  { ---- timers ---------------------------------------------------------- }
  FPollTimer := TTimer.Create(Self);
  FPollTimer.Interval := 400;
  FPollTimer.OnTimer := PollTick;
  FPollTimer.Enabled := True;

  FAnimTimer := TTimer.Create(Self);
  FAnimTimer.Interval := 16;
  FAnimTimer.OnTimer := AnimTick;
  FAnimTimer.Enabled := False;

  {   v0.7 - the old FGlitchTimer (JitterAmount spike / restore) is
    retired: the Glitch button now drives TSkChaos.TriggerGlitch, whose
    uGlitch shader uniform decays on the avatar's own render thread -
    no main-thread timer juggling left. }

  { Dark backdrops for memo + edit (behind them, same rounded dark look),
    repositioned by Relayout through FitBackdrop. }
  FMemoBg := DarkenStyledControl(FChatMemo);
  FEditBg := DarkenStyledControl(FInputEdit);

  RefreshSpawnCaption;
  RefreshPresetCaption;
  RefreshSpeakerCaption;
  {   - webcam Follow caption starts consistent with the avatar's restored
  ai.ini state (CreateSideBar runs after Unit1 created the avatar, so the
  first pass already reads 'Follow: On' when face follow was persisted).
  The teal SetBtnActive look joins through UpdateToggleBoxes below. }
  RefreshFollowCaption;
  SetBtnCaption(FDockBtn, ModeCaption(FMode));
  SetBtnCaption(FModeBtn, AskModeCaption(FAskMode));
  SetBtnCaption(FEmotionBtn, EmotionCaption(0));
  UpdateToggleBoxes;
  RefreshStyleCaption;
end;

procedure TDirectorSideBarForm.ShowPopup(AKind: Integer; const AItems: TArray<TSideBarPopupItem>; AActiveTag: Integer; AAnchor: TControl);
var
  I: Integer;
  Row: TRectangle;
  L: TLabel;
  W: Single;
begin
  { Own dark dropdown: rows are dark TRectangles with teal left marker on
    the active entry, laid out below / above the anchor button. The popup
    lives INSIDE the form (borderless window), so it can never leave the
    rounded surface and needs no extra OS window. }
  ClosePopup;
  FPopupKind := AKind;
  FPopupActiveTag := AActiveTag;
  FPopupItems.Clear;
  { Width: the longest caption + padding, at least the anchor width. }
  W := AAnchor.Width;
  for I := 0 to High(AItems) do
    W := Max(W, Length(AItems[I].Caption) * 6.4 + 44);
  W := Min(W, Width - 24);
  FPopup.Width := W;
  FPopup.Height := (High(AItems) + 1) * 30 + 8;
  { Position: below the anchor, but flip above when it would overflow the
    form bottom; clamp horizontally into the form. }
  FPopup.Position.X := Min(Max(AAnchor.Position.X, 10), Width - W - 10);
  if AAnchor.Position.Y + AAnchor.Height + FPopup.Height < Height - 8 then
    FPopup.Position.Y := AAnchor.Position.Y + AAnchor.Height + 4
  else
    FPopup.Position.Y := Max(AAnchor.Position.Y - FPopup.Height - 4, 8);
  for I := 0 to High(AItems) do
  begin
    FPopupItems.Add(AItems[I]);
    Row := TRectangle.Create(Self);
    Row.Parent := FPopup;
    Row.Position.X := 4;
    Row.Position.Y := 4 + I * 30;
    Row.Width := W - 8;
    Row.Height := 28;
    Row.Fill.Color := CL_BTN;
    Row.Stroke.Kind := TBrushKind.None;
    Row.XRadius := 6;
    Row.YRadius := 6;
    Row.Tag := I;
    Row.OnClick := PopupRowClick;
    Row.OnMouseEnter := BtnMouseEnter;
    Row.OnMouseLeave := BtnMouseLeave;
    Row.Cursor := crHandPoint;
    if AItems[I].Tag = AActiveTag then
    begin
      { Active row: dark fill with a teal outline marker. }
      Row.Stroke.Kind := TBrushKind.Solid;
      Row.Stroke.Color := CL_TEAL;
      Row.Stroke.Thickness := 1;
    end;
    L := TLabel.Create(Row);
    L.Parent := Row;
    L.Align := TAlignLayout.Client;
    L.Margins.Left := 12;
    L.Text := AItems[I].Caption;
    L.HitTest := False;
    L.StyledSettings := [];
    L.TextSettings.HorzAlign := TTextAlign.Leading;
    L.TextSettings.VertAlign := TTextAlign.Center;
    if AItems[I].Tag = AActiveTag then
      L.TextSettings.FontColor := CL_TEAL
    else
      L.TextSettings.FontColor := CL_TEXT;
    FPopupRows.Add(Row);
  end;
  FPopup.Visible := True;
  FPopup.BringToFront;
end;

procedure TDirectorSideBarForm.ClosePopup;
var
  I: Integer;
  OldRows: TArray<TRectangle>;
begin
  { Drops every row (rows are owned by the form, freeing them removes them
    from the popup) and hides the panel. }
  if FPopup <> nil then
  begin
    SetLength(OldRows, FPopupRows.Count);
    for I := 0 to FPopupRows.Count - 1 do
    begin
      OldRows[I] := FPopupRows[I];
      OldRows[I].Visible := False;
      OldRows[I].HitTest := False;
      OldRows[I].Parent := nil;
    end;
    FPopupRows.Clear;
    FPopupItems.Clear;
    FPopup.Visible := False;

    if Length(OldRows) > 0 then
      TThread.ForceQueue(nil,
        procedure
        var
          J: Integer;
        begin
          for J := 0 to High(OldRows) do
            OldRows[J].Free;
        end);
  end;
end;

procedure TDirectorSideBarForm.PopupRowClick(Sender: TObject);
var
  Idx: Integer;
  Item: TSideBarPopupItem;
  Ch: TSkChaos;
  Preset: TYutaniAiPreset;
begin
  if not (Sender is TRectangle) then
    Exit;
  Idx := TRectangle(Sender).Tag;
  if (Idx < 0) or (Idx >= FPopupItems.Count) then
    Exit;
  Item := FPopupItems[Idx];
  ClosePopup;
  case FPopupKind of
    PK_DOCK:
      if Item.Tag = 0 then
        SetMode(smFloating, True)
      else if Item.Tag = 1 then
        SetMode(smLeft, True)
      else if Item.Tag = 2 then
        SetMode(smRight, True)
      else if Item.Tag = 3 then
        SetMode(smTop, True)
      else if Item.Tag = 4 then
        SetMode(smBottom, True);
    PK_SCREEN:
      MoveToMonitor(Item.Tag);
    PK_MODE:
      begin
        FAskMode := Item.Tag;
        SetBtnCaption(FModeBtn, AskModeCaption(FAskMode));
      end;
    PK_EMOTION:
      begin
        Ch := Chaos;
        if (Ch <> nil) and (Item.Tag >= 0) and (Item.Tag <= 3) then
          Ch.EmotionMode := TEmotionMode(Item.Tag);
        SetBtnCaption(FEmotionBtn, EmotionCaption(Item.Tag));
      end;
    PK_POS:
      if (Item.Tag >= 0) and (Item.Tag <= 5) then
        MoveAvatarTo(Item.Tag);
    {  Piper speaker pick: Tag IS the speaker id; the write
      through Ch.VoiceSpeakerId forwards live to the running pipeline, so
      the next utterance speaks with the new persona (no rebuild). }
    PK_SPEAKER:
      begin
        Ch := Chaos;
        if (Ch <> nil) and (Item.Tag >= 0) then
        begin
          Ch.VoiceSpeakerId := Item.Tag;
          AppendChat(Format('Piper speaker -> %d', [Item.Tag]), False);
          RefreshSpeakerCaption;
        end;
      end;
    {  render style pick: the avatar's slot-aware switch snapshots the
      live look into the outgoing style's in-memory slot, switches the
      shader style, applies the target style's per-style appearance from
      the active head preset and persists everything to the head preset INI
      (never ai.ini) - the SAME SwitchHoloStyle(., True) path the old
      combo's OnChange drove. The button caption follows immediately; the
      poll's RefreshStyleCaption keeps it honest anyway. }
    PK_STYLE:
      begin
        Ch := Chaos;
        if (Ch <> nil) and (Item.Tag >= 0) and (Item.Tag <= 7) then
          Ch.SwitchHoloStyle(THoloStyle(Item.Tag), True);
        SetBtnCaption(FStyleBtn, StyleCaption(Item.Tag));
      end;
    PK_PRESET:
      begin
        Ch := Chaos;
        if (Ch <> nil) and (Ch.AIClient <> nil) then
        begin
          { The ring index rides in Tag - the same ActivatePreset path the
            settings panel's combo uses (ai.ini follows immediately, the
            preset engine itself stays untouched). }
          if Ch.AIClient.ActivatePreset(Item.Tag) then
          begin
            Ch.AIClient.SavePresets(SideBarIniPath);
            Preset := Ch.AIClient.GetPreset(Item.Tag);
            AppendChat('AI preset -> ' + Preset.Name, False);
          end;
        end;
        RefreshPresetCaption;
      end;
  end;
end;

procedure TDirectorSideBarForm.ButtonClick(Sender: TObject);
var
  Tag: Integer;
  Ch: TSkChaos;
  I, Cnt: Integer;
  { MUST be the SAME type as ShowPopup's parameter - 'array of ...' as a
    local is an open array, which is not assignment-compatible with
    TArray<TSideBarPopupItem> in Delphi. }
  Items: TArray<TSideBarPopupItem>;
  Info: TChaosDisplayInfo;
  P: TYutaniAiPreset;
  { Monitor extent cache for the Screen popup captions. }
  MW, MH: Integer;
begin
  if not (Sender is TControl) then
    Exit;
  Tag := TControl(Sender).Tag;
  { A click on any button closes an open popup first (the second click on
    the opener falls through to its normal action). }
  if (FPopup <> nil) and FPopup.Visible and (Tag <> 9999) then
  begin
    ClosePopup;
    Exit;
  end;
  Ch := Chaos;
  case Tag of
    TAG_DOCK:
      ShowPopup(PK_DOCK, DockItems, Ord(FMode), FDockBtn);
    TAG_SCREEN:
      begin
        Cnt := Screen.DisplayCount;
        SetLength(Items, Cnt);
        for I := 0 to Cnt - 1 do
        begin
          Info := ChaosDisplayInfoAt(I);
          {   TRect has its own Width / Height properties; the
            System.Types.Width() helper trick is gone (it resolved
            ambiguously in D12/13). The qualification through the record
            keeps the form's own Width / Height out of the way. }
          MW := Info.Bounds.Width;
          MH := Info.Bounds.Height;
          if Info.Primary then
            Items[I] := Item(Format('Monitor %d (%dx%d - Primary)', [I + 1, MW, MH]), I)
          else
            Items[I] := Item(Format('Monitor %d (%dx%d)', [I + 1, MW, MH]), I);
        end;
        if Cnt > 0 then
          ShowPopup(PK_SCREEN, Items, FMonitorIndex, FScreenBtn);
      end;
    TAG_SPAWN:
      if Ch <> nil then
      begin
        { Smart toggle: depends on the live avatar state (csFinished =
          dissolved -> Spawn, anything else -> Despawn). }
        if Ch.State = csFinished then
          Ch.Spawn
        else
          Ch.Despawn;
        RefreshSpawnCaption;
      end;
    TAG_SETTINGS:
      if Assigned(OnDirectorSideBarSettings) then
        OnDirectorSideBarSettings(Self);
    5: { pin toggle }
      begin
        FPinned := not FPinned;
        if FPinned then
          FPinDot.Fill.Color := CL_TEAL
        else
          FPinDot.Fill.Color := CL_PIN_GREY;
        { Unpinning a docked window arms auto-hide immediately; pinning
          pulls it back fully visible. }
        if FMode <> smFloating then
        begin
          if FPinned then
          begin
            FAutoHidden := False;
            AnimateTo(DockTargetPos, nil);
          end;
          UpdateAutoHide;
        end;
        SaveState;
      end;
    6: { close }
      begin
        ClosePopup;
        Hide;
        SaveState(True);
      end;
    TAG_PRESET:
      begin
        { Compact list of the stored presets (Tag carries the ring index,
          exactly like the settings panel's combo rows). }
        if (Ch <> nil) and (Ch.AIClient <> nil) then
        begin
          SetLength(Items, Ch.AIClient.PresetCount);
          Cnt := 0;
          for I := 0 to Ch.AIClient.PresetCount - 1 do
          begin
            P := Ch.AIClient.GetPreset(I);
            if P.Model <> '' then
              Items[Cnt] := Item(P.Name + ' - ' + P.Model, I)
            else
              Items[Cnt] := Item(P.Name, I);
            Inc(Cnt);
          end;
          SetLength(Items, Cnt);
          if Cnt > 0 then
            ShowPopup(PK_PRESET, Items, Ch.AIClient.ActivePresetIndex, FPresetBtn);
        end;
      end;
    TAG_MODE:
      ShowPopup(PK_MODE, ModeItems, FAskMode, FModeBtn);
    TAG_SEND:
      DoSend;
    TAG_STOP:
      DoStop;
    TAG_VISION:
      begin
        {   Screen button - the input edit's text (or the
          default describe prompt when empty) goes out WITH a fresh
          screenshot. The chat mirror + input clearing happen inside
          DoVisionSend so both paths (button + keyword) behave alike. }
        if Trim(FInputEdit.Text) <> '' then
          DoVisionSend(Trim(FInputEdit.Text))
        else
          DoVisionSend('Describe what is on my screen right now.');
      end;
    TAG_CAM:
      begin
        {   - Cam button: the input edit's text (or the default webcam
          prompt when empty) goes out WITH one fresh webcam snapshot. The
          chat mirror + input clearing happen inside DoCamSend so button
          and future keyword paths behave alike. }
        if Trim(FInputEdit.Text) <> '' then
          DoCamSend(Trim(FInputEdit.Text))
        else
          DoCamSend('Look into the webcam and tell me what you see.');
      end;
    TAG_CLIPBOARD:
      DoClipSend;
    TAG_POS:
      ShowPopup(PK_POS, PosItems, -1, FPosBtn);
    {  Piper speaker selection: popup rows 0..
      VoiceSpeakerCount-1 (capped at 20 so the popup fits), Tag carries
      the speaker id; the pick routes into Ch.VoiceSpeakerId live. }
    TAG_SPEAKER:
      begin
        if Ch <> nil then
        begin
          SetLength(Items, Min(Ch.VoiceSpeakerCount, 20));
          Cnt := 0;
          for I := 0 to Min(Ch.VoiceSpeakerCount, 20) - 1 do
          begin
            if I = Ch.VoiceSpeakerId then
              Items[Cnt] := Item(Format('Speaker %d (active)', [I]), I)
            else
              Items[Cnt] := Item(Format('Speaker %d', [I]), I);
            Inc(Cnt);
          end;
          if Cnt > 1 then
            ShowPopup(PK_SPEAKER, Items, Ch.VoiceSpeakerId, FSpeakerBtn)
          else if Cnt = 1 then
            AppendChat('Voice has only 1 speaker (id 0)', True);
        end;
      end;
    TAG_AI:
      begin
        if Ch <> nil then
          Ch.AiEnabled := not Ch.AiEnabled;
        PersistAiToggles;
        UpdateToggleBoxes;
      end;
    TAG_STT:
      begin
        ToggleMic;
        UpdateToggleBoxes;
      end;
    TAG_TTS:
      begin
        ToggleVoice;
        UpdateToggleBoxes;
      end;
    TAG_EMOTION:
      if Ch <> nil then
        ShowPopup(PK_EMOTION, EmotionItems, Ord(Ch.EmotionMode), FEmotionBtn);
    {  render style selector: the SAME dark popup pattern as Emotion -
      rows carry Ord(THoloStyle) as Tag, the active style gets the teal
      accent, the pick runs the avatar's slot-aware SwitchHoloStyle. }
    TAG_STYLE:
      if Ch <> nil then
        ShowPopup(PK_STYLE, StyleItems, Ord(Ch.HoloStyle), FStyleBtn);
    TAG_NOD:
      if Ch <> nil then
        Ch.HandleAICommandTag('nod');
    TAG_SHAKE:
      if Ch <> nil then
        Ch.HandleAICommandTag('shake');
    TAG_TILT:
      if Ch <> nil then
        Ch.HandleAICommandTag('tilt');
    {   v0.7 - the REAL glitch: the avatar's TriggerGlitch arms the
      uGlitch shader uniform (horizontal scanline slice jumps, accent
      flicker, particle spikes) which decays over 0.45 s on the render
      thread. Pure uniform path - no JitterAmount spike, no
      main-thread timer anymore. }
    TAG_GLITCH:
      if Ch <> nil then
        Ch.TriggerGlitch(0.45);
    TAG_LOOKUSER:
      if Ch <> nil then
      begin
        { Look User = release any gaze override and re-enable the cursor
          tracking, so the avatar follows the person again. }
        Ch.HandleAICommandTag('look_user');
        Ch.MouseFollow := True;
      end;
    TAG_LOOKSCREEN:
      if Ch <> nil then
      begin
        { Look Screen: mouse tracking pauses and the avatar's own free
          scanning takes over (v0.7): the gaze wanders the full screen
          radius - wide swings, quick "there, there and there" saccade
          series and calm rest pauses - instead of chasing the cursor.
          SetMouseFollow hands over from the current gaze position
          without a snap. Look User re-enables the cursor tracking. }
        Ch.HandleAICommandTag('look_user');
        Ch.MouseFollow := False;
      end;
    TAG_FOLLOW:
      begin
        {   - webcam face-follow toggle: everything (flag, camera, ai.ini,
          caption + active look) lives in DoToggleFollow - the visual sync
          runs there too, so the button arm stays one line like the other
          toggles. }
        DoToggleFollow;
      end;
  end;
end;

procedure TDirectorSideBarForm.InputKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
begin
  { Enter sends immediately (same pattern as the panel's ask edit). }
  if Key = vkReturn then
  begin
    Key := 0;
    DoSend;
  end;
end;

procedure TDirectorSideBarForm.DoSend;
var
  Ch: TSkChaos;
  Txt: string;
begin
  Txt := Trim(FInputEdit.Text);
  if Txt = '' then
    Exit;
  FInputEdit.Text := '';
  Ch := Chaos;
  if Ch = nil then
    Exit;
  AppendChat('You: ' + Txt, False);
  {   keyword trigger - phrases like 'schau mal', 'look at my
    screen', 'what's on my screen', 'klick auf' / 'click on' automatically
    get a FRESH screenshot attached, exactly like the Screen button but
    without pressing it. Detection BEFORE the ask-mode branch so every
    mode (voice / silent / speak) benefits. Falls back to the plain path
    when no host hook is wired (or the capture failed - the hook decides
    and reports through the status line). }
  if WantsScreenVision(Txt) then
  begin
    DoVisionSend(Txt);
    Exit;
  end;
  case FAskMode of
    0:
      Ch.SpeakVoice(Txt);
  else
    begin
      { Ask AI (Voice) is the plain AskAI path; Ask AI (Silent) mutes the
        TTS side for THIS exchange: TtsEnabled goes off, the answer text
        still arrives (and lands in the chat mirror), then the poll
        restores the previous TTS state once the status settles. }
      if (FAskMode = 2) and (not FSilentAsk) then
      begin
        FSilentAsk := True;
        FSilentSince := GetTickCount;
        FSilentPrevTts := Ch.VoiceTtsEnabled;
        Ch.VoiceTtsEnabled := False;
      end;
      Ch.AskAI(Txt);
    end;
  end;
end;

procedure TDirectorSideBarForm.DoVisionSend(const AText: string);
var
  Txt: string;
begin
  {   chat turn WITH a screenshot. The input edit is consumed
    here (both the Screen button and the keyword path in DoSend land
    here), the turn lands in the chat mirror, then the OnDirectorSideBar
    vision hook hands text to the HOST: Unit1 captures the primary
    monitor right now (CaptureScreenBase64 - pixels are at most a few
    hundred ms old) and pushes text + image into the AI client's
    SendPromptWithScreenshot. No hook (Unit1 not wired / hostless run):
    fall back to the plain AskAI path so the question is at least
    answered, with a hint in the chat mirror. }
  Txt := Trim(AText);
  if Txt = '' then
    Txt := 'Describe what is on my screen right now.';
  if Trim(FInputEdit.Text) = Txt then
    FInputEdit.Text := '';
  AppendChat('You: ' + Txt, False);
  if Assigned(OnDirectorSideBarVision) then
    OnDirectorSideBarVision(Txt)
  else
  begin
    AppendChat('Vision not available (host not wired) - sending text only.', True);
    if Chaos <> nil then
      Chaos.AskAI(Txt);
  end;
end;

function TDirectorSideBarForm.WantsScreenVision(const AText: string): Boolean;
const
  {   screen-vision keyword list. Kept as a const array (not
    inline Pos chains) so the next phrase is one line. Substring match on
    the lower-cased text - STT output and typed chat are both plain
    prose, and a word-boundary check would miss 'screen?' or 'mal,...'. }
  KEYWORDS: array[0..8] of string = ('schau mal', 'guck mal', 'sieh dir das an', 'look at my screen', 'look at the screen', 'what''s on my screen', 'what is on my screen', 'klick auf', 'click on');
var
  XLow: string;
  I: Integer;
begin
  XLow := LowerCase(AText);
  for I := Low(KEYWORDS) to High(KEYWORDS) do
    if Pos(KEYWORDS[I], XLow) > 0 then
      Exit(True);
  Result := False;
end;

procedure TDirectorSideBarForm.DoCamSend(const AText: string);
var
  Txt: string;
begin
  {   - webcam vision turn: mirrors DoVisionSend one-to-one, only the
  camera differs. The input edit is consumed here, the turn lands in the
  chat mirror, then the OnDirectorSideBarCam hook hands the text to the
  HOST: the avatar's zero-dependency webcam module takes exactly one
  snapshot (on-demand start -> frame -> stop, the LED blinks for the
  picture only) and the host pushes text + image into the AI client's
  SendPromptWithScreenshot. No hook (hostless run / Unit1 not wired):
  fall back to the plain AskAI path so the question is at least answered,
  with a hint in the chat mirror. }
  Txt := Trim(AText);
  if Txt = '' then
    Txt := 'Look into the webcam and tell me what you see.';
  if Trim(FInputEdit.Text) = Txt then
    FInputEdit.Text := '';
  AppendChat('You: ' + Txt, False);
  if Assigned(OnDirectorSideBarCam) then
    OnDirectorSideBarCam(Txt)
  else
  begin
    AppendChat('Webcam not available (host not wired) - sending text only.', True);
    if Chaos <> nil then
      Chaos.AskAI(Txt);
  end;
end;

procedure TDirectorSideBarForm.DoClipSend;
var
  ClipText, UserPrompt: string;
  Svc: IFMXClipboardService;
begin
  {   - clipboard send: reads the SYSTEM clipboard through the FMX
  platform service (TPlatformServices.Current.SupportsPlatformService -
  nil-safe on platforms without one), combines it with the input edit's
  text and sends the turn through the same ask-mode routing DoSend uses.
  Combination rule (exactly as specified):
    * input non-empty -> UserPrompt + CRLF + ClipText (the input is the
      instruction, the clipboard is the payload),
    * input empty    -> ClipText alone.
  Empty clipboard logs a hint (and still sends the instruction alone when
  the user typed one - a 'Clip' press after typing a question is just an
  unusual Send). The input edit is consumed like every other send path,
  the combined turn lands in the chat mirror first. }
  ClipText := '';
  if TPlatformServices.Current.SupportsPlatformService(IFMXClipboardService, Svc) then
    ClipText := Svc.GetClipboard.ToString;
  ClipText := Trim(ClipText);
  UserPrompt := Trim(FInputEdit.Text);
  if (ClipText = '') and (UserPrompt = '') then
  begin
    AppendChat('Clipboard is empty - nothing to send.', True);
    Exit;
  end;
  if (UserPrompt <> '') and (ClipText <> '') then
    UserPrompt := UserPrompt + #13#10 + ClipText
  else if ClipText <> '' then
    UserPrompt := ClipText;
  { Consume the input line and mirror the turn, mirroring DoSend's flow
    minus its keyword detectors (a clipboard payload should never trigger
    the screen-vision phrase net by accident). }
  FInputEdit.Text := '';
  AppendChat('You: ' + Copy(UserPrompt, 1, 300), False);
  if Chaos <> nil then
    Chaos.AskAI(UserPrompt)
  else
    AppendChat('Avatar not available - clipboard text not sent.', True);
end;

procedure TDirectorSideBarForm.DoStop;
var
  Ch: TSkChaos;
begin
  Ch := Chaos;
  if Ch <> nil then
    Ch.StopSpeaking;
end;

procedure TDirectorSideBarForm.ToggleMic;
var
  Ch: TSkChaos;
begin
  { STT checkbox path (was the Mic button): flips the capture + Vosk side
    and spins up the pipeline on demand. }
  Ch := Chaos;
  if Ch = nil then
    Exit;
  Ch.VoiceSttEnabled := not Ch.VoiceSttEnabled;
  if Ch.VoiceSttEnabled and (Ch.VoicePipeline = nil) then
    Ch.ActivatePendingVoiceAsync;
  PersistAiToggles;
  UpdateToggleBoxes;
end;

procedure TDirectorSideBarForm.ToggleVoice;
var
  Ch: TSkChaos;
begin
  { TTS checkbox path (was the Voice button): flips the Piper side, spins up
    the pipeline on demand and voids any silent-ask reservation. }
  Ch := Chaos;
  if Ch = nil then
    Exit;
  Ch.VoiceTtsEnabled := not Ch.VoiceTtsEnabled;
  if Ch.VoiceTtsEnabled and (Ch.VoicePipeline = nil) then
    Ch.ActivatePendingVoiceAsync;
  { The silent-ask reservation is void once the user flips TTS by hand. }
  FSilentAsk := False;
  PersistAiToggles;
  UpdateToggleBoxes;
end;

procedure TDirectorSideBarForm.DoToggleFollow;
var
  Ch: TSkChaos;
  Cam: TYutaniWebcam;
  NewState: Boolean;
  Ini: TMemIniFile;
begin
  {   - webcam face-follow master switch, sidebar-side. Mirrors the settings
  panel's 'Webcam Face Follow (Local)' checkbox exactly: the flag lands on
  the avatar FIRST (the render thread's gaze layer reads it through the
  tracking snapshot every frame), then the camera - ON opens the device on
  a background thread (a cold driver open takes 0.5-2 s, the sidebar must
  not freeze; the BeginSession bracket lets the avatar's destructor wait
  for the open), OFF stops it right here so the webcam LED goes dark the
  moment the button flips back. Finally the state persists to the SAME
  ai.ini [Webcam] FaceFollow key the panel uses, so both UIs show one
  truth on the next panel open (the panel's open checkbox follows through
  its 400 ms status-poll sync - see uControls.OnFpsTimer). }
  Ch := Chaos;
  if Ch = nil then
    Exit;
  Cam := Ch.Webcam;
  if Cam = nil then
    Exit;
  NewState := not Cam.FaceFollowEnabled;
  Cam.FaceFollowEnabled := NewState;

  {   ai.ini FIRST: a crash right after the toggle must still restore the
  chosen state on the next start. TMemIniFile + UpdateFile, exactly like
  SaveState - the panel's LoadAiSettings reads the same key. All writes
  run on the main thread (click here, panel handlers there), so the
  read-modify-write cycles never interleave. }
  Ini := TMemIniFile.Create(SideBarIniPath);
  try
    Ini.WriteBool(WB_SECTION, WB_FACEFOLLOW, NewState);
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;

  if NewState then
  begin
    Ch.AppendDebugLog('Sidebar Follow ON - webcam face follow enabled');
    {   async camera open: a start failure (camera busy / absent) only
      lands in the debug log - the button stays ON and a retry is one
      click, exactly like the panel's checkbox behaviour. }
    if not Cam.Running then
      TThread.CreateAnonymousThread(
        procedure
        begin
          if not Cam.BeginSession then
            Exit;
          try
            if (not Cam.Running) and Cam.FaceFollowEnabled then
            begin
              if Cam.Start(0) then
                Ch.AppendDebugLog('Sidebar Follow: camera started, tracking at 160x120')
              else
                Ch.AppendDebugLog('Sidebar Follow: camera start failed - ' + Cam.LastStatus);
            end;
          finally
            Cam.EndSession;
          end;
        end).Start;
  end
  else
  begin
    {   OFF stops synchronously: Stop is a fast handshake (preview off,
      driver disconnect, window destroy, worker join - the event waits
      only guard pathological driver hangs), and the LED must be visibly
      dark when the caption flips. The auto-glance timer re-opens the
      camera on demand at its next interval. }
    Cam.Stop;
    Ch.AppendDebugLog('Sidebar Follow OFF - camera stopped');
  end;
  UpdateToggleBoxes;
  RefreshFollowCaption;
end;

procedure TDirectorSideBarForm.RefreshFollowCaption;
var
  Ch: TSkChaos;
begin
  {   - 'Follow: On' / 'Follow: Off' from the avatar's live
  Webcam.FaceFollowEnabled. Called from the poll (so a panel-side checkbox
  toggle shows up here within one 400 ms tick) and right after the button
  flip; the teal active look rides along through UpdateToggleBoxes. }
  Ch := Chaos;
  if (Ch <> nil) and (Ch.Webcam <> nil) and Ch.Webcam.FaceFollowEnabled then
    SetBtnCaption(FFollowBtn, 'Follow: On')
  else
    SetBtnCaption(FFollowBtn, 'Follow: Off');
end;

procedure TDirectorSideBarForm.MoveAvatarTo(ASpot: Integer);
var
  Ch: TSkChaos;
  Host: TForm;
  NewX, NewY: Single;
  Margin: Single;
begin
  { The avatar's host window fills its whole monitor (Unit1 sizes Form1 to
    Screen.Size), so positioning the AVATAR inside its parent is exactly
    "put C.H.A.O.S. at that spot of its monitor". The same 20 / 50 px inset
    Unit1's startup placement uses keeps the figure clear of the edges,
    and ClampIntoParent-style EnsureRange math makes the result safe on any
    monitor size. Runs on the main thread (ButtonClick), so FMX property
    writes are fine.
      v0.7 - Despawn -> move -> Respawn: a VISIBLE avatar (csActive /
    csForming) dissolves first via its scanline animation; the target is
    parked (FMove*) and the avatar's OnDespawnComplete event - fired on
    the main thread by the csFinished transition - sets the position and
    re-Spawns at the new spot. An ALREADY dissolved avatar (csFinished)
    moves + spawns directly; csFading (a despawn already running, e.g.
    from the Spawn/Despawn button) just re-targets the parked move and
    lets the running animation finish (Despawn no-ops in that state).
    All non-blocking: no wait loop, the poll carries a fallback. }
  Ch := Chaos;
  if Ch = nil then
    Exit;
  Host := nil;
  if Ch.Parent is TForm then
    Host := TForm(Ch.Parent)
  else if Ch.Parent is TControl then
    Host := TControl(Ch.Parent).Owner as TForm;
  if Host = nil then
    Exit;
  Margin := 20;
  NewX := (Host.ClientWidth - Ch.Width) / 2;
  NewY := (Host.ClientHeight - Ch.Height) / 2;
  case ASpot of
    0:
      begin
        NewX := Margin;
        NewY := Host.ClientHeight - Ch.Height - 50;
      end;
    1:
      begin
        NewX := (Host.ClientWidth - Ch.Width) / 2;
        NewY := Host.ClientHeight - Ch.Height - 50;
      end;
    2:
      begin
        NewX := Host.ClientWidth - Ch.Width - Margin;
        NewY := Host.ClientHeight - Ch.Height - 50;
      end;
    3:
      begin
        NewX := (Host.ClientWidth - Ch.Width) / 2;
        NewY := (Host.ClientHeight - Ch.Height) / 2;
      end;
    4:
      begin
        NewX := Margin;
        NewY := 50;
      end;
    5:
      begin
        NewX := Host.ClientWidth - Ch.Width - Margin;
        NewY := 50;
      end;
  end;
  NewX := EnsureRange(NewX, 0, Max(Host.ClientWidth - Ch.Width, 0));
  NewY := EnsureRange(NewY, 0, Max(Host.ClientHeight - Ch.Height, 0));
  if Ch.State = csFinished then
  begin
    { Already dissolved: place + re-form immediately - the same direct
      path the old code took for every state. }
    Ch.Position.X := NewX;
    Ch.Position.Y := NewY;
    Ch.Spawn;
    RefreshSpawnCaption;
  end
  else
  begin
    { csActive / csForming / csFading: park the target, wire the event
      and dissolve (a no-op while already fading). The handler unwires
      itself after the move so a later manual Despawn cannot re-fire a
      stale relocation. }
    FMovePending := True;
    FMoveSpot := ASpot;
    FMoveX := NewX;
    FMoveY := NewY;
    FMoveSince := GetTickCount;
    Ch.OnDespawnComplete := AvatarDespawnComplete;
    Ch.Despawn;
    RefreshSpawnCaption;
  end;
end;

procedure TDirectorSideBarForm.AvatarDespawnComplete(Sender: TObject);
var
  Ch: TSkChaos;
begin
  {   v0.7 - the avatar finished its despawn scanline (the event fires
  on the main thread, queued by the render thread's csFinished
  transition): run the parked move + respawn, then unwire the handler so
  a later manual Despawn never re-fires a stale relocation. Guard
  against a torn-down form / avatar the same way the poll does. }
  if (csDestroying in ComponentState) or (not (Sender is TSkChaos)) then
    Exit;
  Ch := TSkChaos(Sender);
  Ch.OnDespawnComplete := nil;
  ExecutePendingAvatarMove(Ch);
end;

procedure TDirectorSideBarForm.ExecutePendingAvatarMove(Ch: TSkChaos);
begin
  {   v0.7 - shared executor (event + poll fallback): sets the parked
  position and re-Spawns the avatar. Position writes and Spawn run on
  the main thread exactly like MoveAvatarTo's direct path; the spawn
  caption follows so the smart Spawn/Despawn toggle stays truthful. }
  if (not FMovePending) or (Ch = nil) then
    Exit;
  Ch.Position.X := FMoveX;
  Ch.Position.Y := FMoveY;
  Ch.Spawn;
  FMovePending := False;
  RefreshSpawnCaption;
end;

procedure TDirectorSideBarForm.Relayout;
var
  Vert: Boolean;
  W, H, X, Y: Single;
begin
  {  responsive relayout - the whole control concept lives up top
    now: row 1 = Float (wide) / Screen / Spawn + the three round dots;
    row 2 = the status label across the full width; row 3 = the toggle bar
    AI / STT / TTS / Mode. Below that: AI Preset, the FLEXIBLE chat memo,
    the input line and Send / Stop. The mimic block (Emotion ... Avatar
    Pos) closes the window flush 10 px above the bottom. Landscape moves
    the mimic block into a right column and also ends flush at H - 10. }
  if FBackRect = nil then
    Exit;
  {   reentrancy guard: a style apply or nested resize pass must
    not re-enter this routine (the guard made the old .Index z-order
    shuffle in FitBackdrop stack-overflow; even without that, relayouting
    half-updated geometry only flickers). }
  if FInRelayout then
    Exit;
  FInRelayout := True;
  try
    Vert := Width < 460;
    FVerticalLayout := Vert;
    W := FBackRect.Width;
    H := FBackRect.Height;
    { ---- row 1: top bar --------------------------------------------------
      Left: Float (104 px wide - 'Dock: Bottom' fits completely) / Screen
      / Spawn-Despawn. Right: the three round 22 px mini buttons - Settings
      (blue) at W - 84, Pin (teal/grey) at W - 56, Close (red) at W - 28.
      Wide tops keep all three text buttons in row 1; narrow tops wrap
      Spawn below so nothing ever overlaps the circles. }
    FDockBtn.SetBounds(10, 10, 104, 26);
    FScreenBtn.SetBounds(118, 10, 74, 26);
    if W >= 400 then
    begin
      FSpawnBtn.SetBounds(196, 10, 92, 26);
      Y := 44;
    end
    else
    begin
      FSpawnBtn.SetBounds(10, 42, 92, 26);
      Y := 76;
    end;
    FSettingsBtn.Position.Point := TPointF.Create(W - 84, 12);
    FPinBtn.Position.Point := TPointF.Create(W - 56, 12);
    FCloseBtn.Position.Point := TPointF.Create(W - 28, 12);
    X := 10;
    if Vert then
    begin
      { ---- portrait: the vertical flow ----------------------------------
        Row 2: status label across the full width. Row 3: AI / STT / TTS
        (compact toggles) + Mode. Then preset, the FLEXIBLE chat memo,
        input, Send / Stop, and the mimic block ending flush at H - 10.
        Fixed tail below the memo bottom = 238 (see the memo formula), so
        the Avatar Pos row lands exactly at H - 10. }
      FStatusLbl.SetBounds(X, Y + 8, W - 20, 18);
      FStatusLbl.WordWrap := False;
      Y := Y + 30;
      { Toggle bar: three compact toggles share 55 % of the width, the
        Mode button takes the remaining 45 % (its caption carries the full
        'Mode: Ask AI (Voice)' text). }
      FAiBtn.SetBounds(X, Y, (W - 26) * 0.18, 26);
      FSttBtn.SetBounds(X + (W - 26) * 0.18 + 3, Y, (W - 26) * 0.18, 26);
      FTtsBtn.SetBounds(X + (W - 26) * 0.36 + 6, Y, (W - 26) * 0.19, 26);
      FModeBtn.SetBounds(X + (W - 26) * 0.55 + 6, Y, (W - 26) * 0.45 - 6, 26);
      Y := Y + 32;
      FPresetBtn.SetBounds(X, Y, W - 20, 26);
      Y := Y + 32;
      { Fixed tail below the memo: 6 (gap) + 30 (input) + 6 + 26
        (send/stop) + 6 + 26 + 6 + 26 + 6 + 26 + 6 + 26 (four mimic rows)
        + 6 + 26 (Avatar Pos) + 6 + 26 (Speaker) + 10 (bottom) = 270. }
      FChatMemo.SetBounds(X, Y, W - 20, Max(H - Y - 270, 60));
      Y := Y + FChatMemo.Height + 6;
      FInputEdit.SetBounds(X, Y, W - 20, 30);
      Y := Y + 36;
      {   portrait send row gets the Screen button as the
        second (narrow) button and the Cam button DIRECTLY beside it; the
        Clip button squeezes in beside Cam. The 32% / 18% / 13% / 13% /
        24% split keeps 'Send' and 'Stop' readable on narrow panels while
        'Screen', 'Cam' and 'Clip' stay wide enough for their captions
        (the three-letter buttons only need their word + one px padding). }
      FSendBtn.SetBounds(X, Y, (W - 26) * 0.32, 26);
      FVisionBtn.SetBounds(X + (W - 26) * 0.32 + 3, Y, (W - 26) * 0.18 - 4, 26);
      FCamBtn.SetBounds(X + (W - 26) * 0.50 + 3, Y, (W - 26) * 0.13 - 4, 26);
      FClipBtn.SetBounds(X + (W - 26) * 0.63 + 3, Y, (W - 26) * 0.13 - 4, 26);
      FStopBtn.SetBounds(X + (W - 26) * 0.76 + 3, Y, (W - 26) * 0.24 - 3, 26);
      Y := Y + 32;
      { Mimic block: six rows, the last one (Avatar Pos) flush at H - 10.
        The Emotion selector shares its row with the render style button:
        the available width splits in half with a small gap, exactly like
        the two-button mimic rows below. }
      FEmotionBtn.SetBounds(X, Y, (W - 26) * 0.5, 26);
      FStyleBtn.SetBounds(X + (W - 20) * 0.5 + 3, Y, (W - 26) * 0.5 - 3, 26);
      Y := Y + 32;
      FNodBtn.SetBounds(X, Y, (W - 26) * 0.5, 26);
      FShakeBtn.SetBounds(X + (W - 20) * 0.5 + 3, Y, (W - 26) * 0.5 - 3, 26);
      Y := Y + 32;
      FTiltBtn.SetBounds(X, Y, (W - 26) * 0.5, 26);
      FGlitchBtn.SetBounds(X + (W - 20) * 0.5 + 3, Y, (W - 26) * 0.5 - 3, 26);
      Y := Y + 32;
      FLookUserBtn.SetBounds(X, Y, (W - 26) * 0.5, 26);
      FLookScreenBtn.SetBounds(X + (W - 20) * 0.5 + 3, Y, (W - 26) * 0.5 - 3, 26);
      Y := Y + 32;
      FPosBtn.SetBounds(X, Y, W - 20, 26);
      Y := Y + 32;
      {  Piper speaker row closes the portrait stack flush at
        H - 10; the memo formula above reserves the tail through its 238.
        The webcam Follow toggle sits DIRECTLY beside it - the row splits
        in half exactly like the mimic two-button rows. }
      FSpeakerBtn.SetBounds(X, Y, (W - 26) * 0.5, 26);
      FFollowBtn.SetBounds(X + (W - 20) * 0.5 + 3, Y, (W - 26) * 0.5 - 3, 26);
    end
    else
    begin
      { ---- landscape: chat left, everything else right -----------------
        Left column: preset, FLEXIBLE memo, input, Send / Screen / Stop
        ending flush at H - 10. Right column, TOP FIRST: the status label
        (Fix 6 - it used to fall into the empty bottom right corner and
        was effectively invisible; now it sits directly ABOVE the toggle
        bar exactly like in portrait), then the toggle bar, the mimic
        block, and the speaker row. }
      FPresetBtn.SetBounds(X, Y, W * 0.55 - 14, 26);
      { Memo bottom edge lands at H - 78 (6 gap + 30 input + 6 + 26 send
        row + 10 bottom margin = 78), so Send / Screen / Stop close the
        window flush at H - 10. }
      FChatMemo.SetBounds(X, Y + 32, W * 0.55 - 14, Max(H - Y - 110, 60));
      FInputEdit.SetBounds(X, H - 72, W * 0.55 - 14, 30);
      {  webcam: the Screen button squeezes between Send and
        Stop, the compact Cam button DIRECTLY beside Screen and Clip beside
        Cam - the send row splits 32% / 18% / 13% / 13% / 24% so 'Send' and
        'Stop' stay readable and the three compact triggers keep their
        captions. }
      FSendBtn.SetBounds(X, H - 36, (W * 0.55 - 26) * 0.32, 26);
      FVisionBtn.SetBounds(X + (W * 0.55 - 26) * 0.32 + 3, H - 36, (W * 0.55 - 26) * 0.18 - 4, 26);
      FCamBtn.SetBounds(X + (W * 0.55 - 26) * 0.50 + 3, H - 36, (W * 0.55 - 26) * 0.13 - 4, 26);
      FClipBtn.SetBounds(X + (W * 0.55 - 26) * 0.63 + 3, H - 36, (W * 0.55 - 26) * 0.13 - 4, 26);
      FStopBtn.SetBounds(X + (W * 0.55 - 26) * 0.76 + 6, H - 36, (W * 0.55 - 26) * 0.24 - 6, 26);
      X := W * 0.55 + 6;
      {   status label at the TOP of the right column, full
        column width, ~22 px - same prominent spot as the portrait
        layout's row 2, one glance for the live voice / AI state. }
      FStatusLbl.SetBounds(X, Y, W - X - 10, 22);
      FStatusLbl.WordWrap := False;
      Y := Y + 28;
      { Toggle bar row right below the status label. }
      FAiBtn.SetBounds(X, Y, (W - X - 16) * 0.2, 26);
      FSttBtn.SetBounds(X + (W - X - 16) * 0.2 + 2, Y, (W - X - 16) * 0.2, 26);
      FTtsBtn.SetBounds(X + (W - X - 16) * 0.4 + 4, Y, (W - X - 16) * 0.2, 26);
      FModeBtn.SetBounds(X + (W - X - 16) * 0.6 + 6, Y, (W - X - 16) * 0.4 - 6, 26);
      FEmotionBtn.SetBounds(X, Y + 32, (W - X - 16) * 0.5, 26);
      FStyleBtn.SetBounds(X + (W - X - 10) * 0.5 + 3, Y + 32, (W - X - 16) * 0.5, 26);
      FNodBtn.SetBounds(X, Y + 64, (W - X - 16) * 0.5, 26);
      FShakeBtn.SetBounds(X + (W - X - 10) * 0.5 + 3, Y + 64, (W - X - 16) * 0.5, 26);
      FTiltBtn.SetBounds(X, Y + 96, (W - X - 16) * 0.5, 26);
      FGlitchBtn.SetBounds(X + (W - X - 10) * 0.5 + 3, Y + 96, (W - X - 16) * 0.5, 26);
      FLookUserBtn.SetBounds(X, Y + 128, (W - X - 16) * 0.5, 26);
      FLookScreenBtn.SetBounds(X + (W - X - 10) * 0.5 + 3, Y + 128, (W - X - 16) * 0.5, 26);
      FPosBtn.SetBounds(X, Y + 160, W - X - 10, 26);
      {  Piper speaker row right below Avatar Pos in the
        landscape right column; the webcam Follow toggle fills the second
        half of that row, matching the mimic two-button split. }
      FSpeakerBtn.SetBounds(X, Y + 192, (W - X - 16) * 0.5, 26);
      FFollowBtn.SetBounds(X + (W - X - 10) * 0.5 + 3, Y + 192, (W - X - 16) * 0.5, 26);
    end;
    { Dark backdrops follow their controls (NO z-order work - see
      FitBackdrop). The render style button needs none: it is a plain
      MakeBtn rectangle, already part of the dark shell. }
    FitBackdrop(FMemoBg, FChatMemo);
    FitBackdrop(FEditBg, FInputEdit);
    { Popup closes on relayout - its anchor may have moved. }
    ClosePopup;
  finally
    FInRelayout := False;
  end;
end;

procedure TDirectorSideBarForm.SideBarResize(Sender: TObject);
var
  Targ: TPointF;
  NewL, NewT: Integer;
begin
  if (csDestroying in ComponentState) or FInitializing or FInRelayout then
    Exit;

  FSaveWidth := Width;
  FSaveHeight := Height;
  Relayout;

  if FMode <> smFloating then
  begin
    Targ := DockTargetPos;
    NewL := Round(Targ.X);
    NewT := Round(Targ.Y);
    if (Left <> NewL) or (Top <> NewT) then
    begin
      FInRelayout := True;
      try
        Left := NewL;
        Top := NewT;
      finally
        FInRelayout := False;
      end;
    end;
  end;
end;

procedure TDirectorSideBarForm.RefreshEmotionCaption;
var
  Ch: TSkChaos;
begin
  Ch := Chaos;
  if Ch <> nil then
    SetBtnCaption(FEmotionBtn, EmotionCaption(Ord(Ch.EmotionMode)))
  else
    SetBtnCaption(FEmotionBtn, EmotionCaption(0));
end;

procedure TDirectorSideBarForm.RefreshStyleCaption;
var
  Ch: TSkChaos;
begin
  { Caption mirrors the live HoloStyle: startup, head preset loads and
    style changes made through the controls panel land here within one
    poll tick. A plain caption write cannot push the value back into the
    avatar (the switch only runs on an actual popup pick), so no
    OnChange disconnect dance is needed anymore. }
  if FStyleBtn = nil then
    Exit;
  Ch := Chaos;
  if Ch = nil then
    Exit;
  SetBtnCaption(FStyleBtn, StyleCaption(Ord(Ch.HoloStyle)));
end;

procedure TDirectorSideBarForm.RefreshSpawnCaption;
var
  Ch: TSkChaos;
begin
  { Smart Spawn/Despawn: the caption follows the live avatar state. }
  Ch := Chaos;
  if (Ch <> nil) and (Ch.State = csFinished) then
    SetBtnCaption(FSpawnBtn, 'Spawn')
  else
    SetBtnCaption(FSpawnBtn, 'Despawn');
end;

procedure TDirectorSideBarForm.RefreshSpeakerCaption;
var
  Ch: TSkChaos;
begin
  {   mirrors the avatar's live Piper speaker selection into
    the button caption - 'Speaker 0/1' for the single-speaker default,
    'Speaker 2/5' style once a multi-speaker voice is loaded. Called from
    the poll (a later voice load / live pick lands here) and right after
    the popup pick. }
  Ch := Chaos;
  if (Ch <> nil) and (Ch.VoiceSpeakerCount > 1) then
    SetBtnCaption(FSpeakerBtn, Format('Speaker %d/%d', [Ch.VoiceSpeakerId, Ch.VoiceSpeakerCount]))
  else if Ch <> nil then
    SetBtnCaption(FSpeakerBtn, Format('Speaker %d', [Ch.VoiceSpeakerId]))
  else
    SetBtnCaption(FSpeakerBtn, 'Speaker 0');
end;

procedure TDirectorSideBarForm.RefreshPresetCaption;
var
  Ch: TSkChaos;
  P: TYutaniAiPreset;
begin
  { AI Preset button shows the ACTIVE provider ('Groq', 'Gemini', ...) -
    the same ring the settings panel's combo drives. }
  Ch := Chaos;
  if (Ch <> nil) and (Ch.AIClient <> nil) and (Ch.AIClient.ActivePresetIndex >= 0) then
  begin
    P := Ch.AIClient.GetPreset(Ch.AIClient.ActivePresetIndex);
    SetBtnCaption(FPresetBtn, Copy(P.Name, 1, 18));
  end
  else
    SetBtnCaption(FPresetBtn, 'AI Preset');
end;

procedure TDirectorSideBarForm.AppendChat(const ALine: string; AIsAI: Boolean);
begin
  { Chat history mirror: user lines plain, AI lines prefixed. Kept to the
    last ~60 lines so the memo cannot grow unbounded. }
  if FChatMemo = nil then
    Exit;
  FChatMemo.Lines.Add(ALine);
  while FChatMemo.Lines.Count > 60 do
    FChatMemo.Lines.Delete(0);
  {   GoToTextEnd scrolls the history to the bottom WITHOUT any
    TCaretPosition construction, so FMX.Text is not pulled in through the
    back door. }
  FChatMemo.GoToTextEnd;
end;

procedure TDirectorSideBarForm.PollTick(Sender: TObject);
var
  Ch: TSkChaos;
  St: string;
begin
  if csDestroying in ComponentState then
    Exit;
  Ch := Chaos;
  { 0)   v0.7 - pending avatar move (Despawn -> move -> Respawn): the
     poll is the FALLBACK next to the avatar's OnDespawnComplete event -
     it catches a completed despawn whose event was unwired externally
     and drains the request once csFinished is visible. A nil avatar
     (shut down mid-despawn) or a 5 s timeout (stuck state machine)
     simply drops the pending flag. }
  if FMovePending then
  begin
    if Ch = nil then
      FMovePending := False
    else if Ch.State = csFinished then
    begin
      Ch.OnDespawnComplete := nil;
      ExecutePendingAvatarMove(Ch);
    end
    else if GetTickCount - FMoveSince > 5000 then
      FMovePending := False;
  end;
  { 1) Monitor self-healing: WM_DISPLAYCHANGE may be missed (no hooked
     wndproc here), so the poll re-validates the stored monitor + position
     against the LIVE Screen.Displays every tick. A healed floating
     position is applied to the LIVE window immediately so the sidebar
     NEVER stays outside the visible desktop. }
  if (FMode = smFloating) and (not FAnimActive) then
  begin
    if (Left < MonitorRect(FMonitorIndex).Left - Width) or (Left > MonitorRect(FMonitorIndex).Right - 40) or (Top < MonitorRect(FMonitorIndex).Top - Height) or (Top > MonitorRect(FMonitorIndex).Bottom - 40) then
    begin
      ValidateMonitorSetup;
      Left := Round(FSaveLeft);
      Top := Round(FSaveTop);
    end;
  end
  else if FMode <> smFloating then
  begin
    { Docked: a vanished monitor re-fits the slot on the primary. }
    if (FMonitorIndex < 0) or (FMonitorIndex >= Screen.DisplayCount) then
    begin
      FMonitorIndex := PrimaryMonitorIndex;
      Left := Round(DockTargetPos.X);
      Top := Round(DockTargetPos.Y);
    end;
  end;
  { 2) Auto-hide check (docked + unpinned). }
  UpdateAutoHide;
  { 3) Spawn caption + toggle checkboxes follow the live avatar. }
  RefreshSpawnCaption;
  UpdateToggleBoxes;
  {   speaker caption tracks the live id / count (a voice load
    finishing in the background or a pick made elsewhere shows up here). }
  RefreshSpeakerCaption;
  {   - webcam Follow caption tracks the live face-follow flag (the button
    was flipped here, in the settings panel, or restored from ai.ini at
    startup - all three land in the same caption + SetBtnActive look). }
  RefreshFollowCaption;
  { 4) Status label + chat mirror: the avatar publishes every state change
     through VoiceStatusText; AI answers arrive there as 'AI: ...'. }
  if Ch <> nil then
  begin
    St := Ch.VoiceStatusText;
    if St <> FLastStatus then
    begin
      FLastStatus := St;
      FStatusLbl.Text := 'Status: ' + St;
      if Pos('AI: ', St) = 1 then
      begin
        if St <> FLastAIStatus then
        begin
          FLastAIStatus := St;
          AppendChat(Copy(St, 5, MaxInt), True);
          { Silent ask finished: restore the TTS state that was muted for
            the request. }
          if FSilentAsk then
          begin
            FSilentAsk := False;
            Ch.VoiceTtsEnabled := FSilentPrevTts;
            UpdateToggleBoxes;
          end;
        end;
      end
      else if Pos('Fallback: ', St) = 1 then
        AppendChat(Copy(St, 11, MaxInt), True)
      else
        FLastAIStatus := '';
    end;
    { Silent-ask timeout: never leave TTS muted longer than 30 s. }
    if FSilentAsk and (GetTickCount - FSilentSince > 30000) then
    begin
      FSilentAsk := False;
      Ch.VoiceTtsEnabled := FSilentPrevTts;
      UpdateToggleBoxes;
    end;
  end;
  { 5) Style darkening retry (style objects exist only after the first
     show) + preset caption sync (an automatic 429 failover may switch
     providers while the sidebar is open). }
  DarkenStyledControls;
  RefreshPresetCaption;
  { Render style button follows external style switches (controls panel,
    head preset loads, startup restore) within one poll tick. }
  RefreshStyleCaption;
end;

procedure TDirectorSideBarForm.LoadState;
var
  Ini: TMemIniFile;
  M: Integer;
begin
  Ini := TMemIniFile.Create(SideBarIniPath);
  try
    M := Ini.ReadInteger(SB_SECTION, KB_MONITOR, 0);
    if (M >= 0) and (M < Screen.DisplayCount) then
      FMonitorIndex := M
    else
      FMonitorIndex := PrimaryMonitorIndex;
    FMode := TChaosSidebarMode(Ini.ReadInteger(SB_SECTION, KB_MODE, 0));

  //  FMode := smFloating;   //atm crashing else

    if (Ord(FMode) < 0) or (Ord(FMode) > 4) then
      FMode := smFloating;
    FSaveLeft := Ini.ReadFloat(SB_SECTION, KB_LEFT, MonitorRect(FMonitorIndex).Left + 80);
    FSaveTop := Ini.ReadFloat(SB_SECTION, KB_TOP, MonitorRect(FMonitorIndex).Top + 80);
    FSaveWidth := Max(Ini.ReadFloat(SB_SECTION, KB_WIDTH, DEF_W), MIN_W);
    FSaveHeight := Max(Ini.ReadFloat(SB_SECTION, KB_HEIGHT, DEF_H), MIN_H);
    FPinned := Ini.ReadBool(SB_SECTION, KB_PINNED, True);
  finally
    Ini.Free;
  end;
  if FPinned then
    FPinDot.Fill.Color := CL_TEAL
  else
    FPinDot.Fill.Color := CL_PIN_GREY;
end;

procedure TDirectorSideBarForm.SaveState(AClosed: Boolean);
var
  Ini: TMemIniFile;
begin
  { Persists the FULL sidebar configuration: monitor, mode, float position,
    size (also the dock size), pin state and the open flag. The geometry is
    captured from the LIVE window so a QuitAfterDespawn shutdown stores
    exactly what the user sees. }
  Ini := TMemIniFile.Create(SideBarIniPath);
  try
    {   the free coordinates are stored in EVERY mode: while docked
      they carry the position ALONG the edge (FSaveTop for left / right,
      FSaveLeft for top / bottom), so the next session docks right back to
      the same spot. Floating still refreshes both from the live window. }
    if FMode = smFloating then
    begin
      FSaveLeft := Left;
      FSaveTop := Top;
    end
    else if FMode in [smLeft, smRight] then
      FSaveTop := Top
    else
      FSaveLeft := Left;
    Ini.WriteInteger(SB_SECTION, KB_MONITOR, FMonitorIndex);
    Ini.WriteInteger(SB_SECTION, KB_MODE, Ord(FMode));
    Ini.WriteFloat(SB_SECTION, KB_LEFT, FSaveLeft);
    Ini.WriteFloat(SB_SECTION, KB_TOP, FSaveTop);
    Ini.WriteFloat(SB_SECTION, KB_WIDTH, FSaveWidth);
    Ini.WriteFloat(SB_SECTION, KB_HEIGHT, FSaveHeight);
    Ini.WriteBool(SB_SECTION, KB_PINNED, FPinned);
    Ini.WriteBool(SB_SECTION, KB_OPEN, (not AClosed) and Visible);
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
end;

procedure TDirectorSideBarForm.DoFormShow(Sender: TObject);
begin
  { the FIRST show applies the stock style; the hook below plus
    this explicit pass hide the white surfaces in the same breath, so the
    memo / edit are dark from the very first visible frame. }
  DarkenOneStyledControl(FChatMemo);
  DarkenOneStyledControl(FInputEdit);
  DarkenStyledControls;
  { dock caption fix on show: a sidebar RESTORED as docked from ai.ini
    starts with the 'Float' caption BuildControls stamped on it (SetMode's
    caption refresh only runs for interactive dock changes) - this pass
    re-derives BOTH captions from the live state, so a docked restore shows
    'Dock: Left' / 'Dock: Right' instead of a lying 'Float'. The Mode
    button gets the same treatment for symmetry: its caption was built from
    the pre-INI FAskMode default, while LoadState already read the stored
    mode - one refresh covers both. }
  SetBtnCaption(FDockBtn, ModeCaption(FMode));
  SetBtnCaption(FModeBtn, AskModeCaption(FAskMode));
  RefreshSpawnCaption;
  RefreshPresetCaption;
  RefreshEmotionCaption;
  RefreshStyleCaption;
  UpdateToggleBoxes;
end;

procedure TDirectorSideBarForm.DoDestroy(Sender: TObject);
var
  Ch: TSkChaos;
begin
  if FPollTimer <> nil then
    FPollTimer.Enabled := False;
  if FAnimTimer <> nil then
    FAnimTimer.Enabled := False;
  {   v0.7 - unwire the despawn hook while BOTH sides still live: the
    avatar may outlive this form (Unit1 frees it after
    ShutDownDirectorSideBar), and its queued OnDespawnComplete would
    otherwise call into freed memory. }
  Ch := Chaos;
  if (Ch <> nil) and (not (csDestroying in Ch.ComponentState)) then
    Ch.OnDespawnComplete := nil;
  if GDirectorSideBar = Self then
    GDirectorSideBar := nil;
end;

{ ---------------------------------------------------------------------------- }
{ Unit entry points                                                             }
{ ---------------------------------------------------------------------------- }

procedure ShowDirectorSideBar;
begin
  if GDirectorSideBar = nil then
    GDirectorSideBar := TDirectorSideBarForm.CreateSideBar(Application);
  if not GDirectorSideBar.Visible then
  begin
    GDirectorSideBar.FInitializing := True;
    try
      GDirectorSideBar.Show;
    finally
      GDirectorSideBar.FInitializing := False;
    end;
    GDirectorSideBar.Relayout;
  end;
  GDirectorSideBar.BringToFront;
  GDirectorSideBar.SaveState;
end;

procedure ToggleDirectorSideBar;
begin
  if (GDirectorSideBar <> nil) and GDirectorSideBar.Visible then
  begin
    GDirectorSideBar.Hide;
    GDirectorSideBar.SaveState(True);
  end
  else
    ShowDirectorSideBar;
end;

procedure ShutDownDirectorSideBar;
begin
  if GDirectorSideBar <> nil then
  begin
    { Flush the state while the form is still alive (the Destroy path would
      read freed controls), then free it. }
    GDirectorSideBar.SaveState;
    FreeAndNil(GDirectorSideBar);
  end;
end;

end.

