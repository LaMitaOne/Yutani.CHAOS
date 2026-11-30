unit Unit1;

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, Winapi.Windows,
  Winapi.Messages, Winapi.DwmApi, FMX.Platform.Win, FMX.Types, FMX.Controls,
  FMX.Forms, FMX.Graphics, FMX.Skia, System.Skia, FMX.Utils, System.Math,
  Yutani.Chaos.Skia.GPU, uControls, uSidebar;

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
    procedure OnHighlighterDraw(ASender: TObject; const ACanvas: ISkCanvas; const ADest: TRectF; const AOpacity: Single);
    procedure SetupDwmPreview;
    procedure SendIconicThumbnail(Wnd: HWND; AMaxWidth, AMaxHeight: Integer);
    procedure SendIconicLivePreview(Wnd: HWND);
    function CaptureAvatarBitmap(AWidth, AHeight: Integer): HBITMAP;
  public
  end;

var
  Form1: TForm1;

implementation
{$R *.fmx}

const
  YUTANI_ORIGPROC_PROP = 'YutaniOrigProc';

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
    FChaos.Position.X := ClientWidth - 236 - 20;
    FChaos.Position.Y := ClientHeight - 252 - 50;
    FChaos.Width := 236;
    FChaos.Height := 252;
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
  {  - Director Sidebar: the panel's Settings button opens Form2
    through this hook; a stored SidebarOpen=1 restores the panel right at
    startup (ShowDirectorSideBar creates it lazily on first use). }
  OnDirectorSideBarSettings := OnSideBarSettings;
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

procedure TForm1.OnHighlighterDraw(ASender: TObject; const ACanvas: ISkCanvas; const ADest: TRectF; const AOpacity: Single);
var
  Cur: TPoint;
begin
  if (FChaos = nil) or (not FChaos.HighlighterBusy) then
    Exit;
  if not GetCursorPos(Cur) then
    Cur := Point(-16000, -16000);
  FChaos.RenderHighlighterOverlay(ACanvas, 1 / 60, Cur.X, Cur.Y, True);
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
  end
  else if FHighlightHost.Visible then
    FHighlightHost.Visible := False;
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

procedure TForm1.FormDestroy(Sender: TObject);
begin
  FShuttingDown := True;
  GChaos := nil;
  RemoveTopmostHook;
  if FHighlightTick <> nil then
  begin
    FHighlightTick.Enabled := False;
    FHighlightTick.Free;
    FHighlightTick := nil;
  end;
  FHighlightHost := nil;
  if Form2 <> nil then
    Form2.SaveSettingsIfBuilt;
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

