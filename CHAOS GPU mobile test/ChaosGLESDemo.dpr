program ChaosGLESDemo;

{==============================================================================*
 *  ChaosGLESDemo - v0.53 cross-platform minimal demo
 *------------------------------------------------------------------------------
 *  Yutani C.H.A.O.S. hologram engine on ONE codebase:
 *    Windows       : Desktop OpenGL 4.3 Core (WGL, hidden offscreen window)
 *    Android/Linux : OpenGL ES 3.1 (headless EGL + Pbuffer, libEGL.so /
 *                    libGLESv2.so, eglGetProcAddress)
 *
 *  Demo scope (deliberately WITHOUT Vosk / PiperTTS / TinySoundFont /
 *  SedaiAudio / AI client): TSkChaos + Yutani.MeshLoader only. Any .glb/.obj
 *  placed beside the executable is loaded automatically (TSkChaos's own
 *  asset probe); without one, a procedural standard hologram head is
 *  generated as an .obj in the temp folder and loaded through the very same
 *  loader. Style switching, spawn/despawn, the four touch effects and the
 *  gaze / force-field interaction run on both platforms.
 *
 *  Build:
 *    - Open ChaosGLESDemo.dproj (created by the IDE when you open this .dpr)
 *      and add the Android 64-bit / Android 32-bit target in Project Manager.
 *    - Requires Skia4Delphi (bundled with RAD Studio 12; GetIt for 10.x/11.x).
 *    - All units (uMain, Yutani.Chaos.Skia.GPU, uSkiaCustomThreadedBase,
 *      Yutani.MeshLoader) live in this folder - add it to the search path.
 *==============================================================================}

{$R 'ChaosAssets.res' 'ChaosAssets.rc'}

uses
  System.Skia,
  FMX.Types,
  FMX.Forms,
  FMX.Skia,
  uMain in 'uMain.pas' {MainForm};

{$R *.res}

begin
  {$IFDEF DEBUG}
  ReportMemoryLeaksOnShutdown := True;
  {$ENDIF}
  { Skia as the FMX canvas: TSkChaos descends from TSkCustomControl (the same
    FMX.Skia family TSkPaintBox uses) and brings its own threaded offscreen
    rendering, so the demo needs no further Skia setup. }
  GlobalUseSkia := True;
  Application.Initialize;
  Application.Title := 'Chaos GLES Demo';
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
