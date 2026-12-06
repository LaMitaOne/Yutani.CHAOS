unit uMain;

interface

uses
  System.SysUtils, System.Types, System.Classes, System.UITypes, System.IOUtils,
  System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Layouts,
  FMX.Dialogs,
  Yutani.Chaos.Skia.GPU;

type
  TMainForm = class(TForm)
  private
    FChaos: TSkChaos;
    FToolbar: TLayout;
    FStyleButton: TButton;
    FTouchButton: TButton;
    FLoadButton: TButton;
    FSpawnButton: TButton;
    FInfoLabel: TLabel;
    FTimer: TTimer;
    FSized: Boolean;
    procedure StyleButtonClick(Sender: TObject);
    procedure TouchButtonClick(Sender: TObject);
    procedure LoadButtonClick(Sender: TObject);
    procedure SpawnButtonClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    function EnsureDemoMesh: string;
  public
    constructor Create(AOwner: TComponent); override;
  end;

var
  MainForm: TMainForm;

implementation

const
  HOLO_STYLE_NAMES: array[0..7] of string = (
    'Hologram', 'Android Circuit', 'Cyber Matrix', 'Blueprint',
    'Solid', 'Darkmode', 'Cartoon', 'Biomech Scales');

  TOUCH_STYLE_NAMES: array[0..3] of string = (
    'Forcefield', 'Glow', 'ColorFade', 'Ripple');

function ObjFloat(V: Single): string;
begin
  Result := StringReplace(Format('%.5f', [V]), ',', '.', []);
end;

procedure WriteObjSphere(SB: TStringBuilder; const AName: string;
  CX, CY, CZ, RX, RY, RZ: Single; Rings, Sectors: Integer;
  var VertexBase: Integer);
var
  I, J, A, B, C, D: Integer;
  Phi, Theta, Sp, Cp, St, Ct: Single;
  X, Y, Z, NX, NY, NZ, InvLen: Single;
begin
  SB.AppendLine(Format('o %s', [AName]));
  for I := 0 to Rings do
  begin
    Phi := Pi * I / Rings;
    Sp := Sin(Phi);
    Cp := Cos(Phi);
    for J := 0 to Sectors do
    begin
      Theta := 2 * Pi * J / Sectors;
      St := Sin(Theta);
      Ct := Cos(Theta);
      X := CX + RX * Sp * Ct;
      Y := CY + RY * Cp;
      Z := CZ + RZ * Sp * St;
      NX := (X - CX) / (RX * RX);
      NY := (Y - CY) / (RY * RY);
      NZ := (Z - CZ) / (RZ * RZ);
      InvLen := 1.0 / Max(Sqrt(Sqr(NX) + Sqr(NY) + Sqr(NZ)), 1e-9);
      SB.AppendLine(Format('v %s %s %s', [ObjFloat(X), ObjFloat(Y), ObjFloat(Z)]));
      SB.AppendLine(Format('vn %s %s %s',
        [ObjFloat(NX * InvLen), ObjFloat(NY * InvLen), ObjFloat(NZ * InvLen)]));
    end;
  end;
  for I := 0 to Rings - 1 do
    for J := 0 to Sectors - 1 do
    begin
      A := VertexBase + I * (Sectors + 1) + J + 1;
      B := A + 1;
      C := A + (Sectors + 1);
      D := C + 1;
      SB.AppendLine(Format('f %d//%d %d//%d %d//%d', [A, A, B, B, C, C]));
      SB.AppendLine(Format('f %d//%d %d//%d %d//%d', [A, A, C, C, D, D]));
    end;
  Inc(VertexBase, (Rings + 1) * (Sectors + 1));
end;

function TMainForm.EnsureDemoMesh: string;
var
  SB: TStringBuilder;
  VertexBase: Integer;
  FileName: string;
begin
  FileName := TPath.Combine(TPath.GetTempPath, 'ChaosDemoHead.obj');
  if FileExists(FileName) then
    Exit(FileName);
  SB := TStringBuilder.Create(4 * 1024 * 1024);
  try
    SB.AppendLine('# Yutani CHAOS demo hologram - procedural head + eyes');
    VertexBase := 0;
    WriteObjSphere(SB, 'Head', 0.0, 0.0, 0.0, 0.75, 1.0, 0.85, 110, 140, VertexBase);
    WriteObjSphere(SB, 'EyeLeft', -0.30, 0.14, 0.70, 0.14, 0.14, 0.14, 28, 36, VertexBase);
    WriteObjSphere(SB, 'EyeRight', 0.30, 0.14, 0.70, 0.14, 0.14, 0.14, 28, 36, VertexBase);
    TFile.WriteAllText(FileName, SB.ToString, TEncoding.ASCII);
  finally
    SB.Free;
  end;
  Result := FileName;
end;

constructor TMainForm.Create(AOwner: TComponent);
var
  LDefaultMesh: string;
begin
  inherited CreateNew(AOwner);
  Caption := 'Yutani CHAOS - Hologram Engine (WGL 4.3 / GLES 3.1)';
  Fill.Kind := TBrushKind.Solid;
  Fill.Color := TAlphaColors.Black;
  Width := 640;
  Height := 720;

  FToolbar := TLayout.Create(Self);
  FToolbar.Align := TAlignLayout.Top;
  FToolbar.Height := 44;
  FToolbar.Parent := Self;

  FStyleButton := TButton.Create(Self);
  FStyleButton.Parent := FToolbar;
  FStyleButton.Align := TAlignLayout.Left;
  FStyleButton.Width := 155;
  FStyleButton.Margins.Right := 4;
  FStyleButton.OnClick := StyleButtonClick;
  FStyleButton.Text := 'Style: Hologram';

  FTouchButton := TButton.Create(Self);
  FTouchButton.Parent := FToolbar;
  FTouchButton.Align := TAlignLayout.Left;
  FTouchButton.Width := 145;
  FTouchButton.Margins.Right := 4;
  FTouchButton.OnClick := TouchButtonClick;
  FTouchButton.Text := 'Touch: Forcefield';

  FLoadButton := TButton.Create(Self);
  FLoadButton.Parent := FToolbar;
  FLoadButton.Align := TAlignLayout.Left;
  FLoadButton.Width := 120;
  FLoadButton.Margins.Right := 4;
  FLoadButton.OnClick := LoadButtonClick;
  FLoadButton.Text := 'Load Mesh...';

  FSpawnButton := TButton.Create(Self);
  FSpawnButton.Parent := FToolbar;
  FSpawnButton.Align := TAlignLayout.Client;
  FSpawnButton.OnClick := SpawnButtonClick;
  FSpawnButton.Text := 'Despawn';

  FInfoLabel := TLabel.Create(Self);
  FInfoLabel.Parent := Self;
  FInfoLabel.Align := TAlignLayout.Bottom;
  FInfoLabel.Height := 58;
  FInfoLabel.Padding.Left := 8;
  FInfoLabel.Padding.Right := 8;
  FInfoLabel.StyledSettings := FInfoLabel.StyledSettings - [TStyledSetting.FontColor];
  FInfoLabel.TextSettings.FontColor := TAlphaColors.Silver;
  FInfoLabel.TextSettings.WordWrap := True;
  FInfoLabel.Text := 'initializing GL context...';

  FChaos := TSkChaos.Create(Self);
  FChaos.Parent := Self;
  FChaos.Align := TAlignLayout.Client;
  FChaos.MouseFollow := True;
  FChaos.TouchEffectsEnabled := True;

  LDefaultMesh := TPath.Combine(TPath.GetDocumentsPath, 'anime_head_base_mesh.glb');
  if not FileExists(LDefaultMesh) then
  begin
    try
      var ResStream := TResourceStream.Create(HInstance, 'ANIME_HEAD_GLB', RT_RCDATA);
      try
        ResStream.SaveToFile(LDefaultMesh);
      finally
        ResStream.Free;
      end;
    except
      on E: Exception do
        FInfoLabel.Text := 'res extract failed: ' + E.Message;
    end;
  end;

  if not FileExists(LDefaultMesh) then
    LDefaultMesh := FChaos.AutoMeshFile;
  if LDefaultMesh = '' then
    LDefaultMesh := EnsureDemoMesh;

  try
    FChaos.LoadMeshFile(LDefaultMesh, 220.0, 1, Integer(FChaos.ParticleBudget));
  except
    on E: Exception do
      FInfoLabel.Text := 'mesh load failed: ' + E.Message;
  end;

  FChaos.Active := True;
  FChaos.Spawn;

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 500;
  FTimer.OnTimer := TimerTick;
  FTimer.Enabled := True;
end;

procedure TMainForm.LoadButtonClick(Sender: TObject);
{$IFDEF MSWINDOWS}
var
  Dlg: TOpenDialog;
begin
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Filter := '3D Meshes (*.glb;*.obj)|*.glb;*.obj';
    if Dlg.Execute then
    begin
      FChaos.LoadMeshFile(Dlg.FileName, 220.0, 1, Integer(FChaos.ParticleBudget));
      FChaos.Spawn;
      FSpawnButton.Text := 'Despawn';
    end;
  finally
    Dlg.Free;
  end;
end;
{$ELSE}
begin
  FChaos.LoadMeshFile(EnsureDemoMesh, 220.0, 1, Integer(FChaos.ParticleBudget));
end;
{$ENDIF}

procedure TMainForm.StyleButtonClick(Sender: TObject);
var
  Next: Integer;
begin
  Next := (Ord(FChaos.HoloStyle) + 1) mod Length(HOLO_STYLE_NAMES);
  FChaos.HoloStyle := THoloStyle(Next);
  FStyleButton.Text := 'Style: ' + HOLO_STYLE_NAMES[Next];
end;

procedure TMainForm.TouchButtonClick(Sender: TObject);
var
  Next: Integer;
begin
  Next := (Ord(FChaos.TouchEffectStyle) + 1) mod Length(TOUCH_STYLE_NAMES);
  FChaos.TouchEffectStyle := TChaosTouchEffectStyle(Next);
  FTouchButton.Text := 'Touch: ' + TOUCH_STYLE_NAMES[Next];
end;

procedure TMainForm.SpawnButtonClick(Sender: TObject);
begin
  if (FChaos.State = csIdle) or (FChaos.State = csFading) or (FChaos.State = csFinished) then
  begin
    FChaos.Spawn;
    FSpawnButton.Text := 'Despawn';
  end
  else
  begin
    FChaos.Despawn;
    FSpawnButton.Text := 'Spawn';
  end;
end;

procedure TMainForm.TimerTick(Sender: TObject);
begin
if (not FSized) and (FChaos.Width > 0) and (FChaos.Height > 0) then
begin
  FSized := True;
  FChaos.SetAvatarSize(Min(FChaos.Width, 360));
end;

  FInfoLabel.Height := 220;
  FInfoLabel.Text := Format('Pts: %d / %d | %d FPS%s%s',
    [Integer(FChaos.ParticleCount), Integer(FChaos.ParticleBudget),
     FChaos.RealFPS, sLineBreak, FChaos.GetDebugLogText]);
end;



end.

