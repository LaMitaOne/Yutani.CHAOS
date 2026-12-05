unit uAppTray;

{ Windows notification-area (tray) icon with a popup menu for the Yutani
  Chaos avatar.

  - Right-click opens a menu: a "Mode" submenu with the seven HoloStyle
    modes (five classic looks plus Darkmode and Cartoon), "Show controls"
    to surface Form2, and "Exit" to quit.
  - Left-click shows the controls form directly.

  FMX has no built-in TTrayIcon, so this wraps the Win32 Shell_NotifyIcon API
  directly. The hidden top-level tool window (WS_EX_TOOLWINDOW - no taskbar
  entry, never visible) it creates is pumped by the FMX main message loop
  (TPlatformWin dispatches every queued message), so the tray callback arrives
  on the UI thread and the menu can touch GChaos / Form2 safely.

  Auto-created in the unit's initialization section - just add uAppTray to the
  uses clause, no manual Create/Free in Unit1 needed. GChaos is auto-located
  via uControls.FindChaos when a menu command fires. }

interface

uses
  System.SysUtils, Winapi.Windows, Winapi.Messages, Winapi.ShellAPI, FMX.Forms;

type
  TAppTray = class
  private
    FWnd: HWND;
    FIcon: HICON;
    FAdded: Boolean;
    FTrayMsg: Cardinal;
    procedure HandleMessage(var Msg: TMessage);
    procedure ShowMenu(X, Y: Integer);
    procedure DoCommand(Cmd: Integer);
  public
    constructor Create;
    destructor Destroy; override;
  end;

var
  GTray: TAppTray = nil;

implementation

uses
  uControls, Yutani.Chaos.Skia.GPU, uSidebar;

const
  TRAYWND_CLASS = 'YutaniChaosTrayWnd';
  IDM_MODE_HOLOGRAM = 1001;
  IDM_MODE_CIRCUIT = 1002;
  IDM_MODE_CYBER = 1003;
  IDM_MODE_BLUEPRINT = 1004;
  IDM_MODE_SOLID = 1005;
  { the two late HoloStyle members (Ord 5 / 6, matching the
    shader branches 5 / 6 in HOLO_PARTICLE_SRC) join the mode submenu so
    the tray reaches the full style list the controls panel offers. }
  IDM_MODE_DARKMODE = 1006;
  IDM_MODE_CARTOON = 1007;
  IDM_MODE_BIOMECH = 1008;
  IDM_CONTROLS = 1010;
  {   - Director Sidebar: toggles the dockable darkmode direction
    panel (uSidebar). 1020 keeps clear of the 10xx block and the 2000+
    monitor range. }
  IDM_SIDEBAR = 1020;
  IDM_EXIT = 1011;
  IDM_SPAWN = 1012;
  IDM_DESPAWN = 1013;
  IDM_MOUSEFOLLOW = 1014;
  IDM_STAYONTOP = 1015;
  IDM_CLICKTHROUGH = 1016;
  IDM_DRAGMODE = 1017;
  IDM_AUTODIM = 1018;
  { Dynamic "Send to Screen" entries: IDM_MONITOR_BASE + display index.
    2000 leaves ample room above the fixed 10xx commands. }
  IDM_MONITOR_BASE = 2000;

function TrayWndProc(hWnd: hWnd; Msg: UINT; wParam: wParam; lParam: lParam): LRESULT; stdcall;
var
  Tray: TAppTray;
  M: TMessage;
begin
  Tray := TAppTray(Pointer(GetWindowLongPtr(hWnd, GWLP_USERDATA)));
  if Assigned(Tray) then
  begin
    M.Msg := Msg;
    M.WParam := wParam;
    M.LParam := lParam;
    M.Result := 0;
    Tray.HandleMessage(M);
    Exit(M.Result);
  end;
  Result := DefWindowProc(hWnd, Msg, wParam, lParam);
end;

constructor TAppTray.Create;
var
  WCE: TWndClassExW;
  NID: NOTIFYICONDATAW;
  Tip: string;
begin
  FTrayMsg := RegisterWindowMessageW('YutaniChaosTrayCallback');

  FillChar(WCE, SizeOf(WCE), 0);
  WCE.cbSize := SizeOf(WCE);
  WCE.lpfnWndProc := @TrayWndProc;
  WCE.hInstance := HInstance;
  WCE.lpszClassName := TRAYWND_CLASS;
  RegisterClassExW(WCE);

  { Hidden top-level tool window (no taskbar entry, never visible) hosts the
    tray callback. A message-only window can miss callbacks on some shells;
    a real hidden tool window is the reliable tray host. }
  FWnd := CreateWindowExW(WS_EX_TOOLWINDOW, TRAYWND_CLASS, '', WS_POPUP, 0, 0, 0, 0, 0, 0, HInstance, nil);
  if FWnd <> 0 then
    SetWindowLongPtr(FWnd, GWLP_USERDATA, NativeInt(Self));

  { Prefer the application's own icon resource; fall back to the system
    generic application icon if the project has no MAINICON. }
  FIcon := LoadIconW(HInstance, 'MAINICON');
  if FIcon = 0 then
    FIcon := LoadIconW(0, IDI_APPLICATION);

  FillChar(NID, SizeOf(NID), 0);
  NID.cbSize := SizeOf(NID);
  NID.Wnd := FWnd;
  NID.uID := 1;
  NID.uFlags := NIF_ICON or NIF_MESSAGE or NIF_TIP;
  NID.uCallbackMessage := FTrayMsg;
  NID.hIcon := FIcon;
  Tip := 'Yutani Chaos';
  StrLCopy(@NID.szTip[0], PWideChar(Tip), High(NID.szTip));
  FAdded := Shell_NotifyIconW(NIM_ADD, @NID);
end;

destructor TAppTray.Destroy;
var
  NID: NOTIFYICONDATAW;
begin
  if FAdded then
  begin
    FillChar(NID, SizeOf(NID), 0);
    NID.cbSize := SizeOf(NID);
    NID.Wnd := FWnd;
    NID.uID := 1;
    Shell_NotifyIconW(NIM_DELETE, @NID);
    FAdded := False;
  end;
  if (FIcon <> 0) then
    DestroyIcon(FIcon);
  if FWnd <> 0 then
    DestroyWindow(FWnd);
  inherited;
end;

procedure TAppTray.HandleMessage(var Msg: TMessage);
var
  Pt: TPoint;
begin
  if Msg.Msg = FTrayMsg then
  begin
    case Msg.LParam of
      WM_RBUTTONUP:
        begin
          GetCursorPos(Pt);
          ShowMenu(Pt.X, Pt.Y);
        end;
      WM_LBUTTONUP:
        begin
          if not Assigned(Form2) then
            Form2 := TForm2.Create(Application);
          Form2.Show;
        end;
    end;
    Msg.Result := 0;
    Exit;
  end;
  Msg.Result := DefWindowProc(FWnd, Msg.Msg, Msg.WParam, Msg.LParam);
end;

function MenuCheck(on: Boolean): Cardinal;
begin
  if on then
    Result := MF_CHECKED
  else
    Result := 0;
end;

procedure TAppTray.ShowMenu(X, Y: Integer);
var
  hXMenu, hSub, hMon: HMENU;
  Cmd, I, Cnt, CurMon: Integer;
  Info: TChaosDisplayInfo;
begin
  hXMenu := CreatePopupMenu;
  hSub := CreatePopupMenu;
  AppendMenuW(hSub, MF_STRING or MenuCheck(Assigned(GChaos) and (GChaos.HoloStyle = hsHologram)), IDM_MODE_HOLOGRAM, PChar('Hologram'));
  AppendMenuW(hSub, MF_STRING or MenuCheck(Assigned(GChaos) and (GChaos.HoloStyle = hsAndroidCircuit)), IDM_MODE_CIRCUIT, PChar('Android Circuit'));
  AppendMenuW(hSub, MF_STRING or MenuCheck(Assigned(GChaos) and (GChaos.HoloStyle = hsCyberMatrix)), IDM_MODE_CYBER, PChar('Cyber Matrix'));
  AppendMenuW(hSub, MF_STRING or MenuCheck(Assigned(GChaos) and (GChaos.HoloStyle = hsBlueprint)), IDM_MODE_BLUEPRINT, PChar('Blueprint'));
  AppendMenuW(hSub, MF_STRING or MenuCheck(Assigned(GChaos) and (GChaos.HoloStyle = hsSolid)), IDM_MODE_SOLID, PChar('Solid'));
  AppendMenuW(hSub, MF_STRING or MenuCheck(Assigned(GChaos) and (GChaos.HoloStyle = hsDarkmode)), IDM_MODE_DARKMODE, PChar('Darkmode'));
  AppendMenuW(hSub, MF_STRING or MenuCheck(Assigned(GChaos) and (GChaos.HoloStyle = hsCartoon)), IDM_MODE_CARTOON, PChar('Cartoon'));
  AppendMenuW(hSub, MF_STRING or MenuCheck(Assigned(GChaos) and (GChaos.HoloStyle = hsBiomechScales)), IDM_MODE_BIOMECH, PChar('Biomech Scales'));

  AppendMenuW(hXMenu, MF_POPUP or MF_STRING, hSub, PChar('Mode'));
  AppendMenuW(hXMenu, MF_STRING, IDM_CONTROLS, PChar('Show controls'));
  AppendMenuW(hXMenu, MF_STRING or MenuCheck(Assigned(GDirectorSideBar) and GDirectorSideBar.Visible), IDM_SIDEBAR, PChar('Director Sidebar'));
  AppendMenuW(hXMenu, MF_SEPARATOR, 0, nil);
  AppendMenuW(hXMenu, MF_STRING, IDM_SPAWN, PChar('Spawn'));
  AppendMenuW(hXMenu, MF_STRING, IDM_DESPAWN, PChar('Despawn'));
  AppendMenuW(hXMenu, MF_SEPARATOR, 0, nil);
  AppendMenuW(hXMenu, MF_STRING or MenuCheck(Assigned(GChaos) and GChaos.MouseFollow), IDM_MOUSEFOLLOW, PChar('Mouse follow'));
  AppendMenuW(hXMenu, MF_STRING or MenuCheck(Assigned(GChaos) and GChaos.StayOnTop), IDM_STAYONTOP, PChar('Stay on top'));
  AppendMenuW(hXMenu, MF_STRING or MenuCheck(Assigned(GChaos) and GChaos.ClickThrough), IDM_CLICKTHROUGH, PChar('Click-through'));
  AppendMenuW(hXMenu, MF_STRING or MenuCheck(Assigned(GChaos) and GChaos.DragMode), IDM_DRAGMODE, PChar('Draggable'));
  AppendMenuW(hXMenu, MF_STRING or MenuCheck(Assigned(GChaos) and GChaos.AutoDimOnHover), IDM_AUTODIM, PChar('Auto-dim'));
  { Send to Screen submenu: built live on every right-click, so a beamer
    plugged in since the last click appears immediately. MF_CHECKED marks
    the monitor the overlay window currently sits on. hMon is only
    created when a display exists - a never-attached popup handle would
    not be freed by the closing DestroyMenu(hXMenu). }
  if Assigned(GChaos) then
    Cnt := GChaos.DisplayCount
  else
    Cnt := 0;
  if Cnt > 0 then
  begin
    hMon := CreatePopupMenu;
    CurMon := GChaos.CurrentDisplayIndex;
    for I := 0 to Cnt - 1 do
    begin
      Info := GChaos.DisplayInfo(I);
      if Info.Primary then
        AppendMenuW(hMon, MF_STRING or MenuCheck(I = CurMon), IDM_MONITOR_BASE + I, PChar(Format('Monitor %d (%dx%d - Primary)', [I + 1, Info.Bounds.Width, Info.Bounds.Height])))
      else
        AppendMenuW(hMon, MF_STRING or MenuCheck(I = CurMon), IDM_MONITOR_BASE + I, PChar(Format('Monitor %d (%dx%d)', [I + 1, Info.Bounds.Width, Info.Bounds.Height])));
    end;
    AppendMenuW(hXMenu, MF_POPUP or MF_STRING, hMon, PChar('Send to Screen'));
  end;
  AppendMenuW(hXMenu, MF_SEPARATOR, 0, nil);
  AppendMenuW(hXMenu, MF_STRING, IDM_EXIT, PChar('Exit'));
  { SetForegroundWindow + a trailing WM_NULL is the documented workaround so
    the popup closes when the user clicks elsewhere (a NOTIFYICONDATA quirk). }
  SetForegroundWindow(FWnd);
  Cmd := Integer(TrackPopupMenu(hXMenu, TPM_RIGHTBUTTON or TPM_RETURNCMD, X, Y, 0, FWnd, nil));
  PostMessage(FWnd, WM_NULL, 0, 0);
  DestroyMenu(hXMenu);
  if Cmd <> 0 then
    DoCommand(Cmd);
end;

procedure TAppTray.DoCommand(Cmd: Integer);
begin
  if not Assigned(GChaos) then
    GChaos := FindChaos;
  { Dynamic monitor commands sit above the fixed command range: dispatch
    them before the case so the index simply is Cmd - IDM_MONITOR_BASE.
    SendToDisplay moves + exactly fits the overlay window onto that
    monitor (DPI-safe) and re-anchors the avatar. }
  if Cmd >= IDM_MONITOR_BASE then
  begin
    if Assigned(GChaos) then
      GChaos.SendToDisplay(Cmd - IDM_MONITOR_BASE);
    Exit;
  end;
  case Cmd of
    IDM_MODE_HOLOGRAM:
      if Assigned(GChaos) then
        GChaos.HoloStyle := hsHologram;
    IDM_MODE_CIRCUIT:
      if Assigned(GChaos) then
        GChaos.HoloStyle := hsAndroidCircuit;
    IDM_MODE_CYBER:
      if Assigned(GChaos) then
        GChaos.HoloStyle := hsCyberMatrix;
    IDM_MODE_BLUEPRINT:
      if Assigned(GChaos) then
        GChaos.HoloStyle := hsBlueprint;
    IDM_MODE_SOLID:
      if Assigned(GChaos) then
        GChaos.HoloStyle := hsSolid;
    { the two late style members ride the same
      property-set path; SetHoloStyle is uniform-only, so switching from
      the tray is as live as from the panel combo. }
    IDM_MODE_DARKMODE:
      if Assigned(GChaos) then
        GChaos.HoloStyle := hsDarkmode;
    IDM_MODE_CARTOON:
      if Assigned(GChaos) then
        GChaos.HoloStyle := hsCartoon;
    IDM_MODE_BIOMECH:
      if Assigned(GChaos) then
        GChaos.HoloStyle := hsBiomechScales;

    IDM_CONTROLS:
      begin
        if not Assigned(Form2) then
          Form2 := TForm2.Create(Application);
        Form2.Show;
      end;
    {   - Director Sidebar: show / hide the direction panel through the
      unit entry point (creates it on first use and persists SidebarOpen). }
    IDM_SIDEBAR:
      ToggleDirectorSideBar;
    IDM_SPAWN:
      if Assigned(GChaos) then
        GChaos.Spawn;
    IDM_DESPAWN:
      if Assigned(GChaos) then
        GChaos.Despawn;
    IDM_MOUSEFOLLOW:
      if Assigned(GChaos) then
        GChaos.MouseFollow := not GChaos.MouseFollow;
    IDM_STAYONTOP:
      if Assigned(GChaos) then
        GChaos.StayOnTop := not GChaos.StayOnTop;
    IDM_CLICKTHROUGH:
      if Assigned(GChaos) then
        GChaos.ClickThrough := not GChaos.ClickThrough;
    IDM_DRAGMODE:
      if Assigned(GChaos) then
        GChaos.DragMode := not GChaos.DragMode;
    IDM_AUTODIM:
      if Assigned(GChaos) then
        GChaos.AutoDimOnHover := not GChaos.AutoDimOnHover;

    { Exit plays the despawn animation first, then quits once it completes
      (see TSkChaos.QuitAfterDespawn / the csFading state machine). }
        IDM_EXIT:
      if Assigned(GChaos) then
        GChaos.QuitAfterDespawn
      else
        Application.Terminate;
  end;
end;

initialization
{ Auto-create the tray icon as soon as the unit loads, so just adding uAppTray
  to the uses clause is enough - no manual GTray := TAppTray.Create needed. }
  GTray := TAppTray.Create;


finalization
  FreeAndNil(GTray);

end.

