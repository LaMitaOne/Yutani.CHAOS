unit Yutani.Chaos.Skia.GPU;
{==============================================================================*
 *  Yutani C.H.A.O.S. Skia GPU v0.54 - Holographic AI Desktop Overlay
 *------------------------------------------------------------------------------
 *  Module : Yutani.Chaos.Skia.GPU
 *  Type   : GPU-Accelerated Holographic AI Interface & Desktop Canvas
 *  Author : Lara Miriam Tamy Reschke / LamitaOne
 *------------------------------------------------------------------------------
 *  Description:
 *  This unit renders a dynamic, holographic AI avatar ("Chaos") and free-form
 *  desktop projections using an OpenGL 4.3 Compute Shader pipeline. Particle
 *  spring physics, interactive 3D cursor force-field displacement/swirl,
 *  3D perspective projection with anatomical neck-pivot or rigid head tracking,
 *  depth-based volumetric shading, and soft radial glow splatting are executed
 *  entirely on the GPU via SSBOs and coherent image load/store operations.
 *  Supports procedural faces, 3D meshes (.glb/.obj) with sub-mesh filtering,
 *  per-part colour tints, an independent inner-core / brain mesh layer with
 *  instant SSBO offset/scale updates, five distinct shader styles (Hologram,
 *  Android Circuit, Cyber Matrix, Blueprint, Solid), automatic or custom eye
 *  sub-mesh dim-blinking with randomized intervals and double-blinks, idle
 *  breathing & saccadic micro-glances, jaw-hinge mouth animation with speech-
 *  energy glow, and photo-to-particle targets.
 *
 *  Composited via Skia onto a transparent, click-through FireMonkey layered
 *  window with auto-dim on cursor hover, interactive mouse dragging, live
 *  avatar resizing, a decoupled fullscreen Skia screen highlighter with
 *  DirtyRect clipping, full formation/dissolve states (0% load when despawned),
 *  and adaptive FPS. Complete per-head setups (mesh pair, orientation, style,
 *  appearance, behavior toggles, overlay placement, per-part tints and
 *  visibility) serialize to INI presets with automatic per-mesh restoration,
 *  auto-save on exit, and startup session continuation via last.ini.
 *==============================================================================}

interface

uses
  {$IFDEF MSWINDOWS}
  Winapi.Windows, Winapi.ShellAPI, Winapi.WinSock2,
  {$ENDIF}
  System.SysUtils, System.Types, System.Classes, System.Math, System.Math.Vectors, System.UITypes,
  System.SyncObjs, System.IniFiles, System.IOUtils, System.Generics.Collections,
  System.Threading, System.StrUtils, System.JSON, System.Diagnostics,
  FMX.Types, FMX.Controls,
  FMX.Graphics, FMX.Forms,
  {$IFDEF MSWINDOWS}
  FMX.Platform.Win,
  {$ENDIF}
  FMX.Skia, System.Skia,
  uSkiaCustomThreadedBase, Yutani.MeshLoader
  {$IFDEF MSWINDOWS}
  , uSkiaAliveHighlighter, Yutani.PhotoTo3D, Yutani.AI.Client,
  Yutani.Audio.Pipeline, Yutani.GPUInfo, Yutani.SystemSenses, Yutani.Webcam,
  OpenRGB.Client
  {$ELSE}
  , Posix.Dlfcn
  {$ENDIF};

const
  CHAOS_WIDTH = 236;
  CHAOS_HEIGHT = 252;
  { Raised to 2,000,000: the budget slider in the panel now reaches up to
    the full 2 M limit (SSBO alloc follows PARTICLE_MAX, so the GPU-side
    pool simply grows; the tier recommendation logic is untouched). }
  PARTICLE_MAX = 2000000;
  DEFAULT_PARTICLE_BUDGET = 250000;
  { Mesh++ attachments: default particle budget per attachment mesh (the
    sunglasses / earrings / implant class of props samples far fewer points
    than a full head, so a fresh attachment starts well below the inner
    core's 40k cap and the shell keeps the larger share of the pool). }
  ATTACHMENT_DEFAULT_BUDGET = 25000;
  {   v0.53 - Mobile particle budget: phones / tablets get a reduced default
    so the compute dispatch, the SSBO upload and the per-particle splat loop
    all stay inside the thermal + memory envelope of a GLES 3.1 class GPU.
    Desktop (WGL) keeps the unchanged 250k default - only the non-Windows
    builds scale down. }
  MOBILE_PARTICLE_BUDGET = 120000;
  { Hard SSBO pool cap for the non-Windows builds: the desktop pool
    reserves PARTICLE_MAX (2M * 64 B = 128 MB), far too much for a phone
    heap / GPU allocation. 400k * 64 B = 25.6 MB keeps headroom above the
    mobile default while staying allocation-friendly. SetParticleBudget
    clamps writes against this on the non-Windows builds. }
  MOBILE_PARTICLE_MAX = 400000;
  {   - 64-byte particle stride: the .glb texture upgrade grew the SSBO
    struct by a fourth 16-byte word (color/flags/pad0/pad1 + colPacked/
    pad2/pad3 after the 36 bytes of position/velocity/target floats), so
    the std430 array stride is an exact multiple of 16 now - both the
    GLSL declaration and TParticleCPU keep this same layout, and
    SSBO_PARTICLE_SIZE must match SizeOf(TParticleCPU) byte for byte. }
  SSBO_PARTICLE_SIZE = 64;
  DEPTH_MAP_STEP = 10;
  { Kill switch for the zero-copy persistent-mapped readback. Defaults to
    False: several AMD OpenGL drivers (e.g. Vega iGPU on Windows) do not
    honour GL_MAP_COHERENT_BIT on GL_PIXEL_PACK_BUFFER - the DMA engine of
    glGetTexImage writes past the CPU cache, so the CPU reads stale/unmapped
    memory (red pixel mush) while the GPU is still writing. The classic
    map/copy fallback then runs (~238 KB, ~0.02 ms) and is still zero-allocation
    per frame because FSkiaImages[0] caches FPixelBuffer. Set to True to
    re-enable the persistent path on drivers known to behave. }
  USE_PERSISTENT_PBO_READBACK = False;
{$IFDEF MSWINDOWS}
  WGL_CONTEXT_MAJOR_VERSION_ARB = $2091;
  WGL_CONTEXT_MINOR_VERSION_ARB = $2092;
  WGL_CONTEXT_PROFILE_MASK_ARB = $9126;
  WGL_CONTEXT_CORE_PROFILE_BIT_ARB = $00000001;
{$ENDIF}
  GL_COMPUTE_SHADER = $91B9;
  GL_SHADER_STORAGE_BUFFER = $90D2;
  GL_SHADER_STORAGE_BARRIER_BIT = $00002000;
  GL_R32UI = $8236;
  GL_RED_INTEGER = $8D94;
  GL_SHADER_IMAGE_ACCESS_BARRIER_BIT = $00000020;
  GL_TEXTURE_2D = $0DE1;
  GL_TEXTURE_MIN_FILTER = $2801;
  GL_TEXTURE_MAG_FILTER = $2800;
  GL_TEXTURE_WRAP_S = $2802;
  GL_TEXTURE_WRAP_T = $2803;
  GL_CLAMP_TO_EDGE = $812F;
  GL_NEAREST = $2600;
  GL_RGBA8 = $8058;
  GL_BGRA = $80E1;
  GL_UNSIGNED_BYTE = $1401;
  GL_COMPILE_STATUS = $8B81;
  GL_LINK_STATUS = $8B82;
  GL_INFO_LOG_LENGTH = $8B84;
  GL_READ_ONLY = $88B8;
  GL_WRITE_ONLY = $88B9;
  GL_READ_WRITE = $88BA;
  GL_PIXEL_PACK_BUFFER = $88EB;
  GL_STREAM_READ = $88E1;
  GL_MAP_READ_BIT = $0001;
  { glBufferStorage flags for the persistent-mapped readback PBO. }
  GL_MAP_PERSISTENT_BIT = $0040;
  GL_MAP_COHERENT_BIT = $0080;
  GL_DYNAMIC_COPY = $88EA;
  {   v0.53 - cross-platform additions: FBO-based texture readback (GLES 3.1
    has no glGetTexImage) and the runtime version probe via glGetString. }
  GL_RGBA = $1907;
  GL_VERSION = $1F00;
  GL_RENDERER = $1F01;
  GL_FRAMEBUFFER = $8D40;
  GL_COLOR_ATTACHMENT0 = $8CE0;
  {$IFNDEF MSWINDOWS}
  { Headless EGL constants for the Android / Linux offscreen context - the
    exact recipe uDataSetGLESFilter.pas uses, kept in sync here. }
  EGL_SURFACE_TYPE = $3033;
  EGL_PBUFFER_BIT = $0001;
  EGL_RENDERABLE_TYPE = $3040;
  EGL_OPENGL_ES3_BIT = $0004;
  EGL_NONE = $3038;
  EGL_RED_SIZE = $3024;
  EGL_GREEN_SIZE = $3025;
  EGL_BLUE_SIZE = $3026;
  EGL_ALPHA_SIZE = $3028;
  EGL_CONTEXT_CLIENT_VERSION = $3098;
  EGL_CONTEXT_MINOR_VERSION = $30FB;
  EGL_WIDTH = $3057;
  EGL_HEIGHT = $3056;
  EGL_DEFAULT_DISPLAY: Pointer = nil;
  EGL_NO_SURFACE: Pointer = nil;
  EGL_NO_CONTEXT: Pointer = nil;
  {$ENDIF}
{$IFDEF MSWINDOWS}
  { Monitor enumeration (value not exposed by Winapi.Windows): the
    primary flag of MONITORINFOEX.dwFlags. The SetWindowPos flags
    (SWP_NOSIZE / SWP_NOZORDER / SWP_NOACTIVATE) come from
    Winapi.Windows, which the unit already uses. }
  MONITORINFOF_PRIMARY = $00000001;
  {   - known-folder GUIDs for the [open_app:<name>] start-menu
    search (Winapi.ShellAPI does not export the Knownfolders.h constants):
    FOLDERID_Programs = %APPDATA%\Microsoft\Windows\Start Menu\Programs,
    FOLDERID_CommonPrograms = %ALLUSERSPROFILE%\Microsoft\Windows\Start
    Menu\Programs. GUIDs verified against Microsoft Learn
    (learn.microsoft.com/windows/win32/shell/knownfolderid). }
  FOLDERID_Programs: TGUID = '{A77F5D77-2E2B-44C3-A6A2-ABA601054A51}';
  FOLDERID_CommonPrograms: TGUID = '{0139D44E-6AFE-49F2-8690-3DAFCAE6FFB8}';
{$ENDIF}
  { Visual style identifiers sent to the holo shader as uHoloStyle; the
    values must stay in sync with Ord(THoloStyle). }
  HOLO_STYLE_HOLOGRAM = 0;
  HOLO_STYLE_CIRCUIT = 1;
  HOLO_STYLE_CYBER = 2;
  HOLO_STYLE_BLUEPRINT = 3;
  HOLO_STYLE_SOLID = 4;
  { Flag bit marking the inner brain-core layer of the volumetric style.
    The low nibble of Flags still carries the body-region id used for
    contour / circuit placement (1 head, 2 torso/neck, 3 arms, 4 legs). }
  PARTICLE_FLAG_INNER_CORE = $00000100;
  { Flag bit marking eye geometry (eyeball / sclera / iris meshes whose name
    contains "eye" but not "lash" / "brow"). The holo shader dims particles
    carrying this flag with uEyeOpeness so a blink reads as a smooth
    holographic fade instead of a geometric lid displacement. }
  PARTICLE_FLAG_EYE = $00000200;
  PARTICLE_FLAG_ATTACHMENT = $00000400;

  { Auto-dim on mouseover: alpha multiplier the avatar eases to while the
    cursor hovers its screen rect (0.22 keeps the avatar visible but easy
    to see through), and the interpolation speed in 1/s units. }
  AUTO_DIM_ALPHA = 0.22;
  AUTO_DIM_SPEED = 8.0;
  {   - MRX Player remote control over UDP: the exact protocol port the MRX
    player listens on, and the two targets every command packet goes to -
    loopback (same PC, the player running alongside this avatar) plus the
    classic 192.168.0.x home-network broadcast so a player on another box
    hears it too. Sending NEVER binds port 1777 (that is the player's bind),
    so the helper coexists with a running player on the same machine. }
{$IFDEF MSWINDOWS}
  MRX_UDP_PORT = 1777;
  MRX_UDP_HOST_LOCAL = '127.0.0.1';
  MRX_UDP_HOST_BROADCAST = '192.168.0.255';
{$ENDIF}
  { Cross-platform pointer source: a touch / mouse sample older than this
    (in seconds) counts as "pointer left the control" on the render thread. }
  TOUCH_SAMPLE_TIMEOUT = 0.5;

{   v0.53 - runtime shader translation: rewrites the desktop GLSL 4.30
  header of every compute source (#version 430 core) into the GLSL ES 3.10
  header when the CURRENT context reports itself as OpenGL ES (detected via
  glGetString(GL_VERSION) / Pos('OpenGL ES'), see TSkChaos.DetectIsGLES):
    #version 310 es
    precision highp float;
    precision highp int;
    precision highp image2D;
  The bodies themselves are written strictly enough for BOTH dialects:
  every int/uint/float conversion is an explicit constructor (uint(x),
  int(x), float(x)), the coherent / writeonly image2D uniforms carry
  layout(rgba8, binding = 0), and buffer clears run through the CLEAR_SRC
  compute shader - glClearBufferData / glClearTexImage are never called,
  and the GLES readback uses glMapBufferRange + Move + glUnmapBuffer
  instead of the desktop-only glGetBufferSubData. AIsGLES = False passes
  the source through unchanged (desktop WGL 4.3 core). }
function PrepareShaderForGL(const ASrc: AnsiString; AIsGLES: Boolean): AnsiString;
{$IFDEF MSWINDOWS}
{   - MRX Player remote control: fires one UDP datagram carrying ACmd (the
  exact protocol command, e.g. 'MRPLAY', 'MRSTOP', 'MRSETVOL50',
  'MRSEARCHquery') to 127.0.0.1:1777 AND to 192.168.0.255:1777. Plain
  sendto() on a fresh socket per call - no bind, no connect, no receive -
  which is exactly why it works alongside the running player: the player
  OWNS port 1777 inbound, this side only sends. Zero dependencies beyond
  Winapi.WinSock2: WSAStartup once per process, socket, sendto, close.
  Returns True when at least the loopback datagram left the socket. Never
  raises - an unreachable broadcast is silently skipped (sendto to a
  broadcast address may error on networks that block it; the local one is
  the one that matters). }

function SendMrxUdpCommand(const ACmd: string): Boolean;
{$ENDIF}
{   - Parses an MRX voice / chat trigger ('mrx play', 'mrx stop', 'mrx
  vollbild', 'mrx suche titel', 'mrx lautstärke 40', 'mrx volume 65',
  also with the word mrx at the END or plain 'mrplay' style): returns the
  exact protocol command ('MRPLAY' / 'MRSTOP' / 'MRBACKWARD' / ... /
  'MRSETVOL40' / 'MRSEARCHtitel') or '' when the text contains no MRX
  trigger. Public so the sidebar / typed chat could reuse the same
  German + English phrase list the voice path uses. }

function MrxCommandFromText(const AText: string): string;

type
  TChaosState = (csIdle, csForming, csActive, csFading, csFinished);

  TMouthState = (msClosed, msMin, msMid, msFull);

  TEyeState = (esOpen, esMid, esClosed);

  TEmotionMode = (emNeutral, emThinking, emHappy, emAlert);
  { Switchable material / colour mode for the hologram renderer. The members
    map 1:1 onto the uHoloStyle values the shader branches on:
    hsDarkmode = bioluminescent dark surface with the full HDR glow kept
    for eyes / inner core / speech, hsCartoon = cel-shaded quantized
    lighting with an ink outline at grazing edges, hsBiomechScales =
    darkmode base lighting reshaded into overlapping metallic scale
    plates (Ord 7). }

  THoloStyle = (hsHologram, hsAndroidCircuit, hsCyberMatrix, hsBlueprint, hsSolid, hsDarkmode, hsCartoon, hsBiomechScales);
  { One holo style's tuned appearance: the values a head preset's
    [StylePreset_x] INI section stores and a runtime style switch applies
    onto the live avatar. PrimaryColor is the head colour (FaceColor),
    AccentColor the style's accent colour, EyeColor the eye particles'
    tint, AlertColor the alert-mode accent; the shell shading (Softness /
    RimPower) and the eyes' own glow (EyeBrightness) ride with the style
    the same way. }
  TStylePreset = record
    PrimaryColor, AccentColor, EyeColor, AlertColor: TAlphaColor;
    EyeStyle: Integer;
    EyeSize, EyeAlpha, EyeFrontRatio, EyeBrightness: Single;
    HoloAlpha, GlowIntensity, ParticleSize, Softness, RimPower: Single;
    BrainMaxParticles: Cardinal;
    AutoDim: Boolean;
  end;
  { The full per-head style slot ring: index 0..7 maps 1:1 onto
    Ord(THoloStyle). }
  TStylePresets = array[0..7] of TStylePreset;
  { Selectable touch effect style. The Ord values map 1:1 onto the
    uTouchEffectStyle values the holo shader branches on:
    0 = Forcefield (soft radial push, the original behaviour),
    1 = Glow (no displacement, brightness lift inside the touch radius),
    2 = ColorFade (no displacement, colour blend into TouchEffectColor),
    3 = Ripple (soft concentric sine wave, Z displacement + shimmer). }

  TChaosTouchEffectStyle = (tesForcefield, tesGlow, tesColorFade, tesRipple);
  { Active particle source. The depth-map face is the legacy path; mesh,
    photo and hybrid route through the holo shader. }

  TChaosSource = (srcDepthMap, srcMesh, srcPhoto, srcHybrid);
  { Mesh++ attachment: one extra .glb / .obj mesh (sunglasses, earrings,
    cyber implants, horns, crowns, ...) attached to the head. The loader
    samples its surface into MeshResult.Points; BuildMeshTargets emits them
    as a head-flagged slice of the live cloud so the piece rides the
    neck-pivot gaze tracking and the HeadRot* / gaze rotation exactly like
    the shell, and UpdateAttachmentTargets rewrites the slice's targets
    live when scale / offset / rotation change (no cloud rebuild, no
    forming restart). Name defaults to the file base name; TintColor
    $00000000 means "use the mesh's own sampled colour, else the accent
    colour"; StartIdx / Count mark the slice inside FParticleCPU (written
    by BuildMeshTargets, consumed by the retarget + tint paths). }
  TChaosAttachmentMesh = record
    Name: string;
    FileName: string;
    Enabled: Boolean;
    Scale: Single;
    OffsetX, OffsetY, OffsetZ: Single;
    RotX, RotY, RotZ: Single;
    Budget: Cardinal;
    TintColor: TAlphaColor;
    MeshResult: TMeshLoadResult;
    StartIdx: Integer;
    Count: Integer;
  end;

  TParticleCPU = packed record
    PX, PY, PZ: Single;
    VX, VY, VZ: Single;
    TX, TY, TZ: Single;
    Color: Cardinal;
    Flags: Cardinal;
    Pad0, Pad1: Cardinal;
    {   - .glb texture / material color: the sampled RGBA byte (0 = no
      sample, the holo shader falls back to uFaceColor) written by the
      GLB loader's barycentric UV sampler. Packed after the normal pads
      so the record lands at exactly 64 bytes - the 16-byte std430
      alignment BOTH sides need (GLSL: 9 floats + color/flags/pad0/pad1/
      colPacked/pad2/pad3 = 36 + 7*4 = 64; stride 64 = 4 * 16). }
    ColPacked: Cardinal;
    Pad2, Pad3: Cardinal;
  end;

type
  {   - Paket B - touch poke zones: where the cursor rests on the avatar.
    tzEye = the upper/middle eye band (a "poke in the eye"), tzFace =
    anywhere else on the hologram face / body. }
  TAvatarTouchZone = (tzFace, tzEye);
  {   - Paket B - fired on the MAIN thread (TThread.Queue from the render
    thread's touch accumulation) when the cursor has been resting on the
    avatar long enough to trigger the AI: AZoneName is 'eye' or 'face',
    ADurationSec the unbroken touch duration in seconds. The host wires
    this to FAiClient.SendEvent; unassigned, the pokes stay unreported. }
  TAvatarTouchedEvent = procedure(Sender: TObject; const AZoneName: string; ADurationSec: Double) of object;
  { Physical (device / pixel) bounds of one attached monitor plus its
    primary flag - what SendToDisplay snaps the host window onto. }
  TChaosDisplayInfo = record
    Bounds: TRect;
    Primary: Boolean;
  end;
{$IFDEF MSWINDOWS}
  { MONITORINFOEXW for the EnumDisplayMonitors callback; TChaosDisplayInfo
    is the trimmed public view the panel consumes. }
  TMonitorInfoEx = record
    cbSize: Cardinal;
    rcMonitor: TRect;
    rcWork: TRect;
    dwFlags: Cardinal;
    szDevice: array[0..31] of WideChar;
  end;

  PMonitorInfoEx = ^TMonitorInfoEx;

  TMonitorEnumProc = function(hMonitor: THandle; hdcMonitor: HDC; lprcMonitor: PRect; dwData: NativeInt): LongBool; stdcall;

{$ENDIF}
{$IFDEF MSWINDOWS}
  PFNGLCREATESHADERPROC = function(shaderType: Cardinal): Cardinal; stdcall;

  PFNGLDELETESHADERPROC = procedure(shader: Cardinal); stdcall;

  PFNGLSHADERSOURCEPROC = procedure(shader: Cardinal; count: Integer; str: PPAnsiChar; len: PInteger); stdcall;

  PFNGLCOMPILESHADERPROC = procedure(shader: Cardinal); stdcall;

  PFNGLGETSHADERIVPROC = procedure(shader: Cardinal; pname: Cardinal; params: PInteger); stdcall;

  PFNGLGETSHADERINFOLOGPROC = procedure(shader: Cardinal; bufSize: Integer; length: PInteger; infoLog: PAnsiChar); stdcall;

  PFNGLCREATEPROGRAMPROC = function: Cardinal; stdcall;

  PFNGLATTACHSHADERPROC = procedure(programObj: Cardinal; shader: Cardinal); stdcall;

  PFNGLLINKPROGRAMPROC = procedure(programObj: Cardinal); stdcall;

  PFNGLDELETEPROGRAMPROC = procedure(programObj: Cardinal); stdcall;

  PFNGLGETPROGRAMIVPROC = procedure(programObj: Cardinal; pname: Cardinal; params: PInteger); stdcall;

  PFNGLGETPROGRAMINFOLOGPROC = procedure(programObj: Cardinal; bufSize: Integer; length: PInteger; infoLog: PAnsiChar); stdcall;

  PFNGLUSEPROGRAMPROC = procedure(programObj: Cardinal); stdcall;

  PFNGLGETUNIFORMLOCATIONPROC = function(programObj: Cardinal; name: PAnsiChar): Integer; stdcall;

  PFNGLUNIFORM1FPROC = procedure(location: Integer; v: Single); stdcall;

  PFNGLUNIFORM2FPROC = procedure(location: Integer; x, y: Single); stdcall;

  PFNGLUNIFORM3FPROC = procedure(location: Integer; x, y, z: Single); stdcall;

  PFNGLUNIFORM4FPROC = procedure(location: Integer; x, y, z, w: Single); stdcall;

  PFNGLUNIFORM1IPROC = procedure(location: Integer; v: Integer); stdcall;

  PFNGLUNIFORM1UIPROC = procedure(location: Integer; v: Cardinal); stdcall;

  PFNGLDISPATCHCOMPUTEPROC = procedure(gx, gy, gz: Cardinal); stdcall;

  PFNGLMEMORYBARRIERPROC = procedure(barriers: Cardinal); stdcall;

  PFNGLGENBUFFERSPROC = procedure(n: Integer; buffers: PCardinal); stdcall;

  PFNGLDELETEBUFFERSPROC = procedure(n: Integer; buffers: PCardinal); stdcall;

  PFNGLBINDBUFFERPROC = procedure(target: Cardinal; buffer: Cardinal); stdcall;

  PFNGLBUFFERDATAPROC = procedure(target: Cardinal; size: NativeInt; data: Pointer; usage: Cardinal); stdcall;

  { glBufferStorage (GL 4.4): immutable storage, flags allow persistent mapping. }
  PFNGLBUFFERSTORAGEPROC = procedure(target: Cardinal; size: NativeInt; data: Pointer; flags: Cardinal); stdcall;

  PFNGLBUFFERSUBDATAPROC = procedure(target: Cardinal; offset: NativeInt; size: NativeInt; data: Pointer); stdcall;

  PFNGLBINDBUFFERBASEPROC = procedure(target: Cardinal; index: Cardinal; buffer: Cardinal); stdcall;

  PFNGLMAPBUFFERRANGEPROC = function(target: Cardinal; offset: NativeInt; length: NativeInt; access: Cardinal): Pointer; stdcall;

  PFNGLUNMAPBUFFERPROC = function(target: Cardinal): ByteBool; stdcall;

  PFNGLGENTEXTURESPROC = procedure(n: Integer; textures: PCardinal); stdcall;

  PFNGLDELETETEXTURESPROC = procedure(n: Integer; textures: PCardinal); stdcall;

  PFNGLBINDTEXTUREPROC = procedure(target: Cardinal; texture: Cardinal); stdcall;

  PFNGLTEXPARAMETERIPROC = procedure(target: Cardinal; pname: Cardinal; param: Integer); stdcall;

  PFNGLTEXSTORAGE2DPROC = procedure(target: Cardinal; levels: Integer; internalformat: Cardinal; width, height: Integer); stdcall;

  PFNGLACTIVETEXTUREPROC = procedure(texture: Cardinal); stdcall;

  PFNGLBINDIMAGETEXTUREPROC = procedure(unit_: Cardinal; texture: Cardinal; level: Integer; layered: Cardinal; layer: Integer; access: Cardinal; format: Cardinal); stdcall;

  PFNGLGETTEXIMAGEPROC = procedure(target: Cardinal; level: Integer; format: Cardinal; type_: Cardinal; pixels: Pointer); stdcall;

  {   v0.53 - shared entry points for the runtime version probe and the
    GLES FBO readback; loaded on BOTH platforms (they are core GL 2.0 /
    GL 3.0 / ES 2.0+ / ES 3.0+ functions). }
  PFNGLGETSTRINGPROC = function(name: Cardinal): PAnsiChar; stdcall;

  PFNGLGENFRAMEBUFFERSPROC = procedure(n: Integer; framebuffers: PCardinal); stdcall;

  PFNGLDELETEFRAMEBUFFERSPROC = procedure(n: Integer; framebuffers: PCardinal); stdcall;

  PFNGLBINDFRAMEBUFFERPROC = procedure(target: Cardinal; framebuffer: Cardinal); stdcall;

  PFNGLFRAMEBUFFERTEXTURE2DPROC = procedure(target, attachment, textarget, texture: Cardinal; level: Integer); stdcall;

  PFNGLREADPIXELSPROC = procedure(x, y, width, height: Integer; format, type_: Cardinal; pixels: Pointer); stdcall;

  PFNWGLCREATECONTEXTATTRIBSARBPROC = function(hdc: HDC; shareContext: HGLRC; const attribList: PInteger): HGLRC; stdcall;

function wglCreateContext(hdc: HDC): HGLRC; stdcall; external 'opengl32.dll';

function wglDeleteContext(hglrc: HGLRC): BOOL; stdcall; external 'opengl32.dll';

function wglMakeCurrent(hdc: HDC; hglrc: HGLRC): BOOL; stdcall; external 'opengl32.dll';

function wglGetProcAddress(name: PAnsiChar): Pointer; stdcall; external 'opengl32.dll';
{$ELSE}
  { Android / Linux: the SAME entry-point types, but cdecl - resolved at
    runtime from libEGL.so / libGLESv2.so (+ libGLESv3.so where it exists)
    via eglGetProcAddress with a dlsym fallback, exactly the loader recipe
    of uDataSetGLESFilter.pas. The class fields (Fn*) keep one name on
    both platforms, so every call site in the render pipeline below stays
    byte-identical. }
  PFNGLCREATESHADERPROC = function(shaderType: Cardinal): Cardinal; cdecl;

  PFNGLDELETESHADERPROC = procedure(shader: Cardinal); cdecl;

  PFNGLSHADERSOURCEPROC = procedure(shader: Cardinal; count: Integer; str: PPAnsiChar; len: PInteger); cdecl;

  PFNGLCOMPILESHADERPROC = procedure(shader: Cardinal); cdecl;

  PFNGLGETSHADERIVPROC = procedure(shader: Cardinal; pname: Cardinal; params: PInteger); cdecl;

  PFNGLGETSHADERINFOLOGPROC = procedure(shader: Cardinal; bufSize: Integer; length: PInteger; infoLog: PAnsiChar); cdecl;

  PFNGLCREATEPROGRAMPROC = function: Cardinal; cdecl;

  PFNGLATTACHSHADERPROC = procedure(programObj: Cardinal; shader: Cardinal); cdecl;

  PFNGLLINKPROGRAMPROC = procedure(programObj: Cardinal); cdecl;

  PFNGLDELETEPROGRAMPROC = procedure(programObj: Cardinal); cdecl;

  PFNGLGETPROGRAMIVPROC = procedure(programObj: Cardinal; pname: Cardinal; params: PInteger); cdecl;

  PFNGLGETPROGRAMINFOLOGPROC = procedure(programObj: Cardinal; bufSize: Integer; length: PInteger; infoLog: PAnsiChar); cdecl;

  PFNGLUSEPROGRAMPROC = procedure(programObj: Cardinal); cdecl;

  PFNGLGETUNIFORMLOCATIONPROC = function(programObj: Cardinal; name: PAnsiChar): Integer; cdecl;

  PFNGLUNIFORM1FPROC = procedure(location: Integer; v: Single); cdecl;

  PFNGLUNIFORM2FPROC = procedure(location: Integer; x, y: Single); cdecl;

  PFNGLUNIFORM3FPROC = procedure(location: Integer; x, y, z: Single); cdecl;

  PFNGLUNIFORM4FPROC = procedure(location: Integer; x, y, z, w: Single); cdecl;

  PFNGLUNIFORM1IPROC = procedure(location: Integer; v: Integer); cdecl;

  PFNGLUNIFORM1UIPROC = procedure(location: Integer; v: Cardinal); cdecl;

  PFNGLDISPATCHCOMPUTEPROC = procedure(gx, gy, gz: Cardinal); cdecl;

  PFNGLMEMORYBARRIERPROC = procedure(barriers: Cardinal); cdecl;

  PFNGLGENBUFFERSPROC = procedure(n: Integer; buffers: PCardinal); cdecl;

  PFNGLDELETEBUFFERSPROC = procedure(n: Integer; buffers: PCardinal); cdecl;

  PFNGLBINDBUFFERPROC = procedure(target: Cardinal; buffer: Cardinal); cdecl;

  PFNGLBUFFERDATAPROC = procedure(target: Cardinal; size: NativeInt; data: Pointer; usage: Cardinal); cdecl;

  { GLES 3.1 has no glBufferStorage (that is GL 4.4 / ES 3.2): the field
    exists so the desktop code compiles, stays nil on this branch and the
    classic glMapBufferRange readback path runs instead. }
  PFNGLBUFFERSTORAGEPROC = procedure(target: Cardinal; size: NativeInt; data: Pointer; flags: Cardinal); cdecl;

  PFNGLBUFFERSUBDATAPROC = procedure(target: Cardinal; offset: NativeInt; size: NativeInt; data: Pointer); cdecl;

  PFNGLBINDBUFFERBASEPROC = procedure(target: Cardinal; index: Cardinal; buffer: Cardinal); cdecl;

  PFNGLMAPBUFFERRANGEPROC = function(target: Cardinal; offset: NativeInt; length: NativeInt; access: Cardinal): Pointer; cdecl;

  PFNGLUNMAPBUFFERPROC = function(target: Cardinal): ByteBool; cdecl;

  PFNGLGENTEXTURESPROC = procedure(n: Integer; textures: PCardinal); cdecl;

  PFNGLDELETETEXTURESPROC = procedure(n: Integer; textures: PCardinal); cdecl;

  PFNGLBINDTEXTUREPROC = procedure(target: Cardinal; texture: Cardinal); cdecl;

  PFNGLTEXPARAMETERIPROC = procedure(target: Cardinal; pname: Cardinal; param: Integer); cdecl;

  PFNGLTEXSTORAGE2DPROC = procedure(target: Cardinal; levels: Integer; internalformat: Cardinal; width, height: Integer); cdecl;

  PFNGLACTIVETEXTUREPROC = procedure(texture: Cardinal); cdecl;

  PFNGLBINDIMAGETEXTUREPROC = procedure(unit_: Cardinal; texture: Cardinal; level: Integer; layered: Cardinal; layer: Integer; access: Cardinal; format: Cardinal); cdecl;

  { GLES never calls glGetTexImage (it does not exist there) - kept so the
    shared field list and LoadGLFunctions stay symmetric. }
  PFNGLGETTEXIMAGEPROC = procedure(target: Cardinal; level: Integer; format: Cardinal; type_: Cardinal; pixels: Pointer); cdecl;

  PFNGLGETSTRINGPROC = function(name: Cardinal): PAnsiChar; cdecl;

  PFNGLGENFRAMEBUFFERSPROC = procedure(n: Integer; framebuffers: PCardinal); cdecl;

  PFNGLDELETEFRAMEBUFFERSPROC = procedure(n: Integer; framebuffers: PCardinal); cdecl;

  PFNGLBINDFRAMEBUFFERPROC = procedure(target: Cardinal; framebuffer: Cardinal); cdecl;

  PFNGLFRAMEBUFFERTEXTURE2DPROC = procedure(target, attachment, textarget, texture: Cardinal; level: Integer); cdecl;

  PFNGLREADPIXELSPROC = procedure(x, y, width, height: Integer; format, type_: Cardinal; pixels: Pointer); cdecl;
{$ENDIF}

type
  TSkChaos = class(TSkiaCustomThreadedBase)
  private
    FMouthState: TMouthState;
    FEyeState: TEyeState;
{$IFDEF MSWINDOWS}
    { Windows: classic WGL offscreen context on a hidden dummy window
      (Desktop OpenGL 4.3 Core via wglCreateContextAttribsARB). }
    FDummyWnd: HWND;
    FDummyDC: HDC;
    FGLContext: HGLRC;
{$ELSE}
    { Android / Linux: headless OpenGL ES 3.1 context (eglGetDisplay /
      eglInitialize / eglChooseConfig with EGL_PBUFFER_BIT +
      EGL_OPENGL_ES3_BIT / eglCreatePbufferSurface / eglCreateContext with
      EGL_CONTEXT_CLIENT_VERSION = 3 + EGL_CONTEXT_MINOR_VERSION = 1 /
      eglMakeCurrent) - fully independent of the FMX UI thread, so the
      compute render thread works headless and can never conflict with the
      platform's own surface context. }
    FEGLDisplay: Pointer;
    FEGLSurface: Pointer;
    FEGLContext: Pointer;
{$ENDIF}
    FGLReady: Boolean;
    FGLFailed: Boolean;
  { True once wglMakeCurrent(FDummyDC, FGLContext) has been issued on the
    render thread. RenderEffect always runs on that one thread, so the
    binding is done once at init instead of per frame. }
    FContextBound: Boolean;
    {   v0.53 - runtime GL dialect flag: True while the current context is
      OpenGL ES (detected once via glGetString(GL_VERSION) after context
      creation, see DetectIsGLES). Drives PrepareShaderForGL (the
      #version 310 es header rewrite) and the GLES readback branch
      (FBO + glReadPixels instead of glGetTexImage). }
    FIsGLES: Boolean;
    FOutputTex: Cardinal;
    FPrevTex: Cardinal;
    FParticleSSBO: Cardinal;
    FParticleCount: Cardinal;
    FParticleCPU: TBytes;
    { Set on the UI thread when the particle cloud / count changed and the
      SSBO must be re-uploaded. The actual glBindBuffer / glBufferSubData call
      happens on the render thread in RenderEffect, where FGLContext is
      current. Doing it on the UI thread silently fails because
      wglGetCurrentContext() is 0 there. }
    FSSBODirty: Boolean;
    { Serializes every access to FParticleCPU / FParticleCount / FSSBODirty
      between the UI thread (mesh loads, tint rewrites, budget retunes) and
      the render thread (SSBO upload, forming init). Without it the startup
      mesh build races the first RenderEffect passes and the interleaved
      writes stall the forming animation for a second or two. }
    FDataLock: TCriticalSection;
    FParticleProgram: Cardinal;
    FClearProgram: Cardinal;        // clears output texture per frame
    FLocP_DeltaTime, FLocP_Time, FLocP_Resolution: Integer;
    FLocP_ParticleCount, FLocP_BuildScanY, FLocP_DespawnScanY, FLocP_State: Integer;
    FLocP_ChaosLevel, FLocP_MouthOpen, FLocP_EyeOpeness: Integer;
    FLocP_LookX, FLocP_LookY, FLocP_PivotY, FLocP_EmotionMode: Integer;
    FLocP_AccentColor, FLocP_EyeColor, FLocP_MouthColor, FLocP_FaceColor: Integer;
    FLocP_HighlightRect, FLocP_HighlightPulse: Integer;
    FLocP_MinY, FLocP_MaxY: Integer;
    FLocC_Resolution: Integer;      // clear program uniforms
    FPBOs: array[0..1] of Cardinal;
    { Persistent per-PBO mappings (persistent path only); FPBOMaps[Index]
      belongs to FPBOs[Index]. }
    FPBOMaps: array[0..1] of Pointer;
    FPBOIndex: Integer;
    FPBOHasData: Boolean;
    FPBOSize: NativeInt;
    { One cached ISkImage per readback target. SkImages::RasterFromPixmap
      only *references* the pixels (verified in the sk4d source:
      sk4d_image_make_from_raster calls the sharing factory, no copy), so
      the images stay live on their backing memory. On the persistent path
      (USE_PERSISTENT_PBO_READBACK = True) index I wraps PBO I's mapping
      and RenderEffect draws the image of the finished frame's PBO
      (FPBOIndex xor 1). On the classic path (AMD driver default) index 0
      wraps FPixelBuffer - the staging buffer the fallback System.Move
      fills - so RenderEffect needs no MakeFromRaster allocation per frame
      either. FPixelBuffer must not be SetLength'd/reallocated anywhere
      after EnsureOutputTexture, or the image would point into freed heap. }
    FSkiaImages: array[0..1] of ISkImage;
    { True when the driver exported glBufferStorage (GL 4.4+); enables the
      zero-copy persistent-mapped readback path, otherwise the classic
      map/copy fallback runs. }
    FHasBufferStorage: Boolean;
    FPixelBuffer: TBytes;
    FState: TChaosState;
    FQuitAfterDespawn: Boolean;
    FMouseFollow: Boolean;
    FStayOnTop: Boolean;
  { Master switch for the procedural blink in RenderEffect (default True). }
    FAutoBlink: Boolean;
    { Feature toggles for isolated measurement / disabling, default True.
      TouchEffectsEnabled = False parks the cursor marker outside the
      shader (uMouseLocal = (-9999, -9999)) and stops velocity tracking,
      so the touch effects cost exactly nothing. IdleLifeMotion = False
      zeroes the idle head drift and the saccade offsets, freezing the
      rest pose. NaturalBlinking = False pins FBlinkPhase at 0 and skips
      the blink timer entirely. }
    FTouchEffectsEnabled: Boolean;
    { Modular touch effect: which of the four TChaosTouchEffectStyle
      variants the shader applies inside the cursor's influence radius,
      and the accent colour ColorFade blends into (Glow tints its
      brightness lift toward it as well; Forcefield / Ripple stay
      colour-neutral and purely geometric). }
    FTouchEffectStyle: TChaosTouchEffectStyle;
    FTouchEffectColor: TAlphaColor;
    FIdleLifeMotion: Boolean;
    FClickThrough: Boolean;
    {   v0.7 - gaze model, layer 1 of 3: the cursor ANCHOR in look units.
      While MouseFollow is on it carries the live pointer (±1.2 / ±0.9,
      see RenderEffect); while it is off the wander state machine
      (FWander*) eases it through the full-screen radius -0.90..+0.90 /
      -0.65..+0.65. Renamed from FLookTarget*: the name now says what it
      is (an anchor), not what consumes it. }
    FCursorLookX, FCursorLookY: Single;
    {   - Webcam face-follow blend (render thread): 0..1 weight eased at
      ~2.2/s while the webcam runs, FaceFollowEnabled is on, a face is
      tracked AND the cursor has rested for > 0.35 s ("the mouse is not
      actively moving"); at weight 1 the face anchor owns the cursor
      anchor below. When any of the four conditions drops the weight fades
      back out and the cursor / wander tracking resumes without a snap -
      the same soft crossfade idea as FGazeOverrideActive, but anchored in
      layer 1 so the saccade life keeps riding on top (a continuous
      LookAtNormalized park would freeze it). FFaceTarget* hold the last
      valid face aim so the RELEASE fade mixes from the face position back
      to the fresh cursor / wander value instead of snapping. }
    FFaceFollowBlend: Single;
    FFaceTargetX, FFaceTargetY: Single;
    FCurrentMeshFile: string;
    FCurrentPhotoFile: string;
    { While a preset applies, mesh (re)loads must not trigger the automatic
      per-mesh preset load again - the preset is already being applied and
      the recursion would fight the very state it is restoring. }
    FLoadingPreset: Boolean;
    { True when a preset already restored the overlay placement at start,
      either from last.ini or from the probed mesh's own automatic slot.
      The host form checks this before stamping its default corner
      position over the restored one. }
    FStartupPresetLoaded: Boolean;
    { Placement captured while the control still has no parent (startup
      restore inside the constructor); re-applied, and clamped into the
      host form, from ParentChanged. }
    FHasPendingStartupPlacement: Boolean;
    FPendingStartupPos: TPointF;
    { Attached monitors, refreshed by RefreshDisplays (EnumDisplayMonitors
      walks the WinAPI list in device order; index 0..Count-1 is exactly
      what DisplayInfo / SendToDisplay address). Primary-first ordering
      would reshuffle on every refresh, so the device order stays as-is
      and CurrentDisplayIndex locates the entry geometrically instead. }
    FDisplays: TArray<TChaosDisplayInfo>;
    { Raised by SendToDisplay on the UI thread after the host window
      jumped: RenderEffect (render thread) consumes it right before its
      touch block to park uMouseLocal outside and zero the velocity, so
      no cursor-delta spike fires across the monitor jump. Interlocked
      because it is written UI-side and read/cleared render-side. }
    FTouchResetPending: Integer;
    { Per-part include filter persisted on the avatar so the controls panel
      can toggle parts on/off live and re-load the current source. Empty means
      "load every part that survives the exclude keyword list"; non-empty means
      only meshes whose name contains one of these keywords are emitted. }
    FMeshIncludeNames: TArray<string>;
    { Name of the mesh part to force-flag as the eyes, overriding the
      automatic "eye" name heuristic. Empty or '(Auto)' keeps the automatic
      detection; any other value must match a MeshNames entry exactly. }
    FCustomEyePartName: string;
    FPivotY: Single;
    FNeckPivotRatio: Single;
    FGlobalTime: Double;
    FLastTime: Double;              // for real DeltaTime tracking
    FBuildScanY, FDespawnScanY: Single;
    FMinY, FMaxY: Single;
  { Head bounding box (min/max over all bpHead particles) and its center /
    size derived in BuildMeshTargets / GenerateFaceTargets. They feed the
    uHeadCenter / uHeadSize uniforms so the shader can deform the mouth in
    normalized face coordinates (rel.y: -0.5 = crown, +0.5 = chin)
    without every particle evaluating its own bounds. }
    FHeadMinX, FHeadMaxX, FHeadMinY, FHeadMaxY, FHeadMinZ, FHeadMaxZ: Single;
    FHeadCenter: TPoint3D;
    FHeadSize: TPoint3D;
  { Auto-blink: procedural eye blink driven in RenderEffect. FBlinkTimer
    counts up in seconds; once it passes the current inter-blink pause a
    blink of BlinkDuration seconds runs. FBlinkPhase runs 0..1 through the
    blink (0 = open, 1 = closed) and is applied as a factor onto
    FEyeOpeness so a manually set EyeOpeness still scales correctly.
    Natural irregularity: FNextBlinkDelay is re-rolled after every blink
    (1.8-6.2 s, power-distributed toward shorter pauses; ~18 % of blinks
    chain into a double blink after only 0.14-0.22 s), and the single
    blink length itself varies by +-25 ms around BlinkDuration, so the
    rhythm never reads as a metronome. The old BlinkInterval property is
    gone; old presets carrying the key are simply ignored on load - the
    natural re-roll owns every pause. }
    FBlinkTimer: Double;
    FBlinkPhase: Single;
    FNextBlinkDelay: Single;
    FDoubleBlinkPending: Boolean;
    { Length of the currently running blink (BlinkDuration base varied by
     +-25 ms per blink); starts at the property default until the first
     completed blink re-rolls it. }
    FCurrentBlinkDuration: Single;
    FBlinkDuration: Single;
    FChaosLevel, FMouthOpen, FEyeOpeness: Single;
    FLookX, FLookY: Single;
    { Idle-life state: a resting cursor (or MouseFollow off) must not freeze
      the avatar. FMouseStillTimer counts the seconds the cursor stayed
      within 2 px (mouse sampling jitter tolerance); past 1.4 s FIdleBlend
      crossfades the multi-sinus head drift in.
        v0.7 - the gaze model is now THREE cleanly separated layers:
      (1) the cursor anchor FCursorLookX/Y above, (2) the saccade OFFSET
      layer here - FSaccadeTargetX/Y are the freshly rolled fixation
      targets, FSaccadeX/Y the values eased toward them at 10/s so the
      head (eyes included - they rotate rigidly with it) glides into a
      new fixation instead of snapping within a single frame, and
      FSaccadeBurstLeft paces the 2-3-look mini-bursts while the avatar
      tracks the cursor - and (3) the AI override target FGazeTarget* on
      top. MouseFollow ON: the bursts stay inside a ±0.18 radius around
      the cursor, so the avatar follows the pointer but looks ALIVE
      around it instead of glued to it like a laser dot. MouseFollow
      OFF: the wander state machine (FWander*) drives the anchor through
      wide swings, fast 2-4-look saccade series and rest pauses, while
      this layer keeps small micro-jolts. }
    FSaccadeTimer: Single;
    FSaccadeTargetX, FSaccadeTargetY: Single;
    FSaccadeX, FSaccadeY: Single;
    FSaccadeBurstLeft: Integer;
    {   v0.7 - MouseFollow-off wander ("free scanning") state machine,
      rendered thread side: FWanderMode 0 = slow wide swing across
      quadrants, 1 = fast saccade series, 2 = rest pause;
      FWanderModeTimer counts the current phase down;
      FWanderSaccadeLeft holds the series' remaining looks;
      FWanderSpeed is the phase's chase-rate factor (0.7..1.3 of the
      base 4.5/s for swings, ~2.5..4.0 for the snappy series looks);
      FWanderTargetX/Y is the anchor's chase target inside the
      full-screen radius (-0.90..+0.90 X, -0.65..+0.65 Y). All re-rolled
      from Random like the rest of the idle life. }
    FWanderMode: Integer;
    FWanderModeTimer: Single;
    FWanderSaccadeLeft: Integer;
    FWanderSpeed: Single;
    FWanderTargetX, FWanderTargetY: Single;
    FLastCursorPos: TPoint;
    FMouseStillTimer: Single;
    FIdleBlend: Single;
    { Mouse touch effects: cursor position converted into buffer
      coordinates plus its smoothed velocity, uploaded as uMouseLocal /
      uMouseVel. (-9999, -9999) marks "outside the control" so the shader's
      radius test never fires; the velocity decays while outside. }
    FMouseLocalX, FMouseLocalY: Single;
    FMouseVelX, FMouseVelY: Single;
    FMouseInside: Boolean;
    {   v0.53 - cross-platform pointer source: the last MouseMove /
      MouseDown position in control-local coordinates plus its TStopwatch
      age stamp. Published from the UI thread (PublishTouchSample) and
      polled on the render thread (TouchSample) - plain Single / Int64
      reads, so at worst one frame sees one stale coordinate, the exact
      contract FScreenOrigin already uses. Windows keeps the global
      GetCursorPos sampling (it also works while the overlay window is
      click-through); Android / Linux run purely on these samples. }
    FTouchLocalX, FTouchLocalY: Single;
    FTouchSampleTick: Int64;
    FTouchHasSample: Boolean;
    { Thread-safe screen geometry: the control's top-left in screen
      coordinates plus its size, refreshed by RefreshScreenGeometry on
      the UI thread (every Draw, on ParentChanged, while dragging and on
      avatar resize). The background render thread turns the raw
      GetCursorPos sample into control coordinates with pure subtraction
      against these caches - LocalToScreen / ScreenToLocal walk the FMX
      scene tree and must never run off the UI thread. X and Y are
      written in order, so the worst torn read is one stale coordinate
      for a single frame, corrected by the next refresh. }
    FScreenOrigin: TPoint;
    FControlW, FControlH: Single;
    { Auto-dim: current interpolated alpha multiplier applied on top of
      HoloAlpha. Eases toward AUTO_DIM_ALPHA while the cursor hovers the
      avatar rect and back to 1.0 when it leaves. }
    FCurrentHoverAlphaMul: Single;
    FAutoDimOnHover: Boolean;
    { Highlighter mouse-follow mode: when on, RenderEffect feeds the live
      cursor position (converted into the control's local frame) to the
      highlighter every frame so it keeps stalking the mouse. }
    FHighlightFollowMouse: Boolean;
    { Fired on the UI thread whenever something activates the highlighter
      (HighlightPoint / HighlightRect / enabling HighlightFollowMouse) so
      the full-desktop overlay host can switch itself visible immediately
      instead of waiting for its sleeping render loop to notice. }
    FOnHighlighterWake: TNotifyEvent;
    {   - [open_controls] hook: fires on the main thread when the AI
      asks for the settings panel. The GPU unit cannot reference uControls
      (uses cycle), so the host form wires this to its own create-and-show
      routine for Form2. }
    FOnOpenControls: TNotifyEvent;
    {   v0.7 - despawn-completion hook: fires on the MAIN thread
      (TThread.Queue from the render thread's csFading -> csFinished
      transition) right after the despawn scanline completed - the
      sidebar's Despawn -> move -> Spawn relocation sequencing hangs
      off it instead of polling. }
    FOnDespawnComplete: TNotifyEvent;
    FEmotionMode: TEmotionMode;
    FAccentColor, FEyeColor, FMouthColor, FFaceColor: TAlphaColor;
{$IFDEF MSWINDOWS}
    { Alive highlighter entity (organic light-snake overlay) drawn on top of
      the avatar image in RenderEffect. }
    FHighlighter: TAliveHighlighter;
    FHighlightActive: Boolean;
{$ENDIF}
    FDepthMap: FMX.Graphics.TBitmap;
    FParticleBudget: Cardinal;
    FScaleFactor: Single;
    FnCreateShader: PFNGLCREATESHADERPROC;
    FnDeleteShader: PFNGLDELETESHADERPROC;
    FnShaderSource: PFNGLSHADERSOURCEPROC;
    FnCompileShader: PFNGLCOMPILESHADERPROC;
    FnGetShaderiv: PFNGLGETSHADERIVPROC;
    FnGetShaderInfoLog: PFNGLGETSHADERINFOLOGPROC;
    FnCreateProgram: PFNGLCREATEPROGRAMPROC;
    FnAttachShader: PFNGLATTACHSHADERPROC;
    FnLinkProgram: PFNGLLINKPROGRAMPROC;
    FnDeleteProgram: PFNGLDELETEPROGRAMPROC;
    FnGetProgramiv: PFNGLGETPROGRAMIVPROC;
    FnGetProgramInfoLog: PFNGLGETPROGRAMINFOLOGPROC;
    FnUseProgram: PFNGLUSEPROGRAMPROC;
    FnGetUniformLocation: PFNGLGETUNIFORMLOCATIONPROC;
    FnUniform1f: PFNGLUNIFORM1FPROC;
    FnUniform2f: PFNGLUNIFORM2FPROC;
    FnUniform3f: PFNGLUNIFORM3FPROC;
    FnUniform4f: PFNGLUNIFORM4FPROC;
    FnUniform1i: PFNGLUNIFORM1IPROC;
    FnUniform1ui: PFNGLUNIFORM1UIPROC;
    FnDispatchCompute: PFNGLDISPATCHCOMPUTEPROC;
    FnMemoryBarrier: PFNGLMEMORYBARRIERPROC;
    FnGenBuffers: PFNGLGENBUFFERSPROC;
    FnDeleteBuffers: PFNGLDELETEBUFFERSPROC;
    FnBindBuffer: PFNGLBINDBUFFERPROC;
    FnBufferData: PFNGLBUFFERDATAPROC;
    FnBufferStorage: PFNGLBUFFERSTORAGEPROC;
    FnBufferSubData: PFNGLBUFFERSUBDATAPROC;
    FnBindBufferBase: PFNGLBINDBUFFERBASEPROC;
    FnMapBufferRange: PFNGLMAPBUFFERRANGEPROC;
    FnUnmapBuffer: PFNGLUNMAPBUFFERPROC;
    FnGenTextures: PFNGLGENTEXTURESPROC;
    FnDeleteTextures: PFNGLDELETETEXTURESPROC;
    FnBindTexture: PFNGLBINDTEXTUREPROC;
    FnTexParameteri: PFNGLTEXPARAMETERIPROC;
    FnTexStorage2D: PFNGLTEXSTORAGE2DPROC;
    FnActiveTexture: PFNGLACTIVETEXTUREPROC;
    FnBindImageTexture: PFNGLBINDIMAGETEXTUREPROC;
    FnGetTexImage: PFNGLGETTEXIMAGEPROC;
    {   v0.53 - GLES readback: throwaway framebuffer the RGBA8 image gets
      attached to for glReadPixels (ES 3.1 has no glGetTexImage). 0 = not
      created yet; EnsureOutputTexture creates it once, the per-frame
      readback re-attaches the current FOutputTex. }
    FFBO: Cardinal;
    {   v0.53 - shared cross-platform entry points: version probe and the
      GLES FBO readback (loaded on both platforms; the Windows path simply
      does not call the FBO trio). }
    FnGetString: PFNGLGETSTRINGPROC;
    FnGenFramebuffers: PFNGLGENFRAMEBUFFERSPROC;
    FnDeleteFramebuffers: PFNGLDELETEFRAMEBUFFERSPROC;
    FnBindFramebuffer: PFNGLBINDFRAMEBUFFERPROC;
    FnFramebufferTexture2D: PFNGLFRAMEBUFFERTEXTURE2DPROC;
    FnReadPixels: PFNGLREADPIXELSPROC;
{$IFDEF MSWINDOWS}
    FnCreateContextAttribs: PFNWGLCREATECONTEXTATTRIBSARBPROC;
{$ENDIF}
    { Holographic style + multi-source state }
    FHoloStyle: THoloStyle;
    { In-memory per-style appearance slots, one per holo style (index =
      Ord(THoloStyle)): loaded from / persisted to the active head preset
      INI's [StylePreset_0]..[StylePreset_7] sections; a runtime style
      switch snapshots the live look into the outgoing slot and applies the
      target slot. }
    FStylePresets: TStylePresets;
    { UI hook: fires on the main thread after a runtime style switch or a
      preset load changed HoloStyle / the active style's appearance, so an
      open panel or sidebar can mirror the new state. }
    FOnHoloStyleChanged: TNotifyEvent;
    FSourceType: TChaosSource;
    FStepFilter: Integer;
    FParticleSize: Single;
    FGlowIntensity: Single;
    { Eye brightness multiplier (panel's Mesh tab slider): scales ONLY the
      isEye particles' base intensity in the holo shader, so glowing eyes
      can be tuned 0.1 .. 2.5 without touching the shell / core look. }
    FEyeBrightness: Single;
    { Per-style eye tuning pair: FEyeSize scales the eye splat kernels
      (0.3 .. 3.0, default 1.0) and FEyeAlpha caps the eye particles'
      visibility (0.05 .. 1.0, default 1.0). Uploaded as uEyeSize /
      uEyeAlpha so per-style presets can shape the eyes without any
      rebuild; both multiply only the isEye branch. }
    FEyeSize: Single;
    FEyeAlpha: Single;
    { Independent eye style (0 = follow HoloStyle, 1 = holo glow,
      2 = solid glossy iris, 3 = cyber scanner ring, 4 = hidden): uploaded
      as uEyeStyle; the shader resolves 0 into the active head style so the
      eyes can be combined freely with any shell look. }
    FEyeStyle: Integer;
    { Portion of the eye sphere that stays visible (0.05 .. 1.00): 1.00 keeps
      the whole eyeball, 0.30 only the frontmost 30 percent (normal.z above
      the mixed threshold). Uploaded as uEyeFrontRatio to both the holo and
      the depth program so culled eye particles neither draw nor write
      depth. }
    FEyeFrontRatio: Single;
    { Speech forcefield mouth height in head-local units (-0.25 .. +0.35,
      default 0.09): feeds uSpeechYOffset so the mouth forcefield centre
      can be moved up (bust) or down (full head) per .glb model without
      re-rendering anything. }
    FSpeechYOffset: Single;
    {   - lip-slit forcefield tuning pair beside SpeechYOffset:
      MouthForce (0.0 .. 2.0, default 0.45) scales the vertical lip
      impulse and (capped at 1.0) the spring softening - how HARD the
      lips press apart while speaking. MouthWidth (0.08 .. 0.60, default
      0.24) is the lip slit's horizontal extent: smaller = narrow mouth,
      larger = wide lip slit; the shader divides 0.06 by it so the X
      falloff tightens as the mouth narrows. Both feed the compute
      shader as uMouthForce / uMouthWidth and round-trip through the
      [Face] INI section. }
    FMouthForce: Single;
    FMouthWidth: Single;
    FRimLightStrength: Single;
    FHoloAlpha: Single;
    FJitterAmount: Single;
    {   v0.7 - visible glitch burst: TriggerGlitch arms FGlitchAmount at
      1.0 and the render thread decays it linearly to 0 over
      FGlitchDuration seconds (UpdateGlitch); the value is uploaded as
      uGlitch every holo frame and drives the shader's scanline slice
      jumps / accent flicker / particle spikes. 0 = off (the shader's
      > 0.01 gate then costs nothing). UI-thread writes are plain Single
      assignments, the decay is render-thread only - the same ownership
      split the look override uses. }
    FGlitchAmount: Single;
    FGlitchDuration: Single;
    FInnerCore: Boolean;
    { Custom inner core / brain mesh, loaded independently of the outer
      cloud. BuildMeshTargets appends its points inside the head while
      FInnerCore is on; FInnerPartColors holds per-part tint overrides
      parallel to FInnerMeshResult.MeshNames. }
    FInnerMeshFile: string;
    FInnerMeshResult: TMeshLoadResult;
    FInnerPartColors: TArray<TAlphaColor>;
    FInnerCoreScale: Single;
    FInnerCoreOffsetX: Single;
    FInnerCoreOffsetY: Single;
    FInnerCoreOffsetZ: Single;
    FInnerCoreBudget: Cardinal;
    { Package D - 3D rotation of the two meshes, in DEGREES (-180 .. +180,
      default 0): Sketchfab .glb exports frequently arrive pre-rotated by
      90 / 180 degrees around one axis, so the panel exposes one euler
      triplet per mesh. HeadRot* spins the whole outer cloud around the
      head centre; CoreRot* spins the custom inner core around its own
      placed centre. Setters rotate the live target positions through
      UpdateRotatedTargets (no mesh reload, no re-forming animation). }
    FHeadRotX, FHeadRotY, FHeadRotZ: Single;
    FCoreRotX, FCoreRotY, FCoreRotZ: Single;
    { Slice markers of the custom inner core inside FParticleCPU, written
      by BuildMeshTargets (FInnerCoreCount = 0 while no core is emitted):
      UpdateInnerCoreTargets rewrites exactly this index range when scale
      or offset change, without touching the outer cloud. }
    FInnerCoreStartIdx: Integer;
    FInnerCoreCount: Integer;
    { Mesh++ attachment list: extra .glb / .obj meshes attached to the head
      (see TChaosAttachmentMesh). BuildMeshTargets appends every enabled
      attachment's sampled points as a head-flagged slice after the custom
      core; the slice markers ride on each record so the retarget / tint
      paths rewrite exactly their own range under the data lock. }
    FAttachments: TArray<TChaosAttachmentMesh>;
    { Appearance split between the outer shell and the inner core: glow
      intensity, particle size, glow-kernel softness and rim falloff power.
      The inner set keeps the brain from over-glowing behind the eyes /
      forehead, independent of the shell's tuning. }
    FSoftness: Single;
    FRimPower: Single;
    FInnerGlow: Single;
    FInnerParticleSize: Single;
    FInnerSoftness: Single;
    FInnerRimPower: Single;
    { Offscreen buffer size. Mesh clouds are authored in control-sized world
      units (the loader scales them to Min(Width, Height) * 0.45), so the
      buffer tracks the control: FPendingBuf* carries the requested size,
      FBuf* is the size the GL objects were created with. The swap runs in
      RenderEffect, the only thread with the context current. Depth-map
      sources render through the fixed-resolution legacy pipeline and pin
      the buffer to the default CHAOS dims. }
    FBufW, FBufH: Integer;
    FPendingBufW, FPendingBufH: Integer;
    FBufResizePending: Boolean;
    { Interactive dragging: while DragMode is on, the control takes mouse
      input (click-through temporarily off) and the left button moves it
      inside the parent bounds. FDragStartMouse / FDragStartPos hold the
      grab anchor in parent coordinates. }
    FDragMode: Boolean;
    FDragging: Boolean;
    FDragStartMouse: TPointF;
    FDragStartPos: TPointF;
    FSavedClickThrough: Boolean;
    FDepthProgram: Cardinal;
    FDepthSSBO: Cardinal;
    FDepthSSBOSize: NativeInt;
    FHoloProgram: Cardinal;

    FLocH_DeltaTime, FLocH_Time, FLocH_Resolution: Integer;
    FLocH_ParticleCount, FLocH_State, FLocH_BuildScanY, FLocH_DespawnScanY: Integer;
    FLocH_LookX, FLocH_LookY, FLocH_PivotY: Integer;
    { Mouse touch-force uniforms: uMouseLocal is the cursor in buffer
      coordinates (-9999 = outside), uMouseVel its smoothed velocity in
      buffer pixels per second. uTouchEffectStyle selects which of the
      four touch effects the shader applies, uTouchEffectColor carries
      the accent colour (ColorFade target, Glow tint). }
    FLocH_MouseLocal, FLocH_MouseVel: Integer;
    FLocH_TouchEffectStyle: Integer;
    FLocH_TouchEffectColor: Integer;
    { Locations of the precomputed head-rotation trig endpoint uniforms
      (uTrigY / uTrigX, vec4 each). The CPU computes cos/sin once per frame;
      the shader mixes these endpoints per particle instead of evaluating
      four sin/cos calls inside project3D. }
    FLocH_TrigY, FLocH_TrigX: Integer;
    FLocP_TrigY, FLocP_TrigX: Integer;
    FLocH_HoloStyle, FLocH_ParticleSize, FLocH_GlowIntensity: Integer;
    FLocH_RimLightStrength, FLocH_Alpha, FLocH_Jitter: Integer;
    {   v0.7 - location of the glitch burst strength (uGlitch, 0..1,
      decays over TriggerGlitch's duration; 0 = off). }
    FLocH_Glitch: Integer;
    FLocH_FaceColor, FLocH_AccentColor: Integer;
    { Locations of the facial-animation uniforms: uMouthOpen drives the
      mouth-jaw deformation, uEyeOpeness the eye dim-blink; uHeadCenter /
      uHeadSize (vec4 each, .w unused) define the head-local coordinate
      frame the mouth mask is evaluated in. }
    FLocH_MouthOpen, FLocH_EyeOpeness, FLocH_HeadCenter, FLocH_HeadSize: Integer;
    { Location of uEyeBrightness (the eye-particles' brightness multiplier). }
    FLocH_EyeBrightness: Integer;
    { Per-style eye size / alpha uniforms (uEyeSize / uEyeAlpha). }
    FLocH_EyeSize: Integer;
    FLocH_EyeAlpha: Integer;
    { Eye tint uniform (uEyeColor) for the holo program. }
    FLocH_EyeColor: Integer;
    { Location of uEyeStyle (the independent eye-look selector). }
    FLocH_EyeStyle: Integer;
    { Location of uEyeFrontRatio in the holo program. }
    FLocH_EyeFrontRatio: Integer;
    { Locations of the speech forcefield mouth height and the holo-side
      emotion id (mouth-corner modulation). }
    FLocH_SpeechYOffset, FLocH_EmotionMode: Integer;
    {   - locations of the subtile mood accents: uMoodAccentTint (vec3)
      and uMoodTintStrength (float), uploaded per holo frame from the eased
      CPU-side strength. }
    FLocH_MoodAccentTint, FLocH_MoodTintStrength: Integer;
    {   - locations of the lip-slit forcefield tuning pair
      (uMouthForce / uMouthWidth), uploaded per holo frame like
      uSpeechYOffset. }
    FLocH_MouthForce, FLocH_MouthWidth: Integer;
    { Location of uCustomInnerMesh: 1 while a custom inner-core mesh is
      loaded, 0 for the procedural inner layer. }
    FLocH_CustomInnerMesh: Integer;
    { Locations of the appearance uniforms: uSoftness / uRimPower drive the
      outer shell, uInnerAppearance packs the inner-core counterparts
      (x glow, y size, z softness, w rim power). }
    FLocH_Softness, FLocH_RimPower, FLocH_InnerAppearance: Integer;
    { Mesh / photo source data, kept for morph-target animation }
    FMeshResult: TMeshLoadResult;
    { Per-part tint overrides indexed by GroupTag (parallel to
      FMeshResult.MeshNames). $00000000 means "use the default style /
      face colour"; any other value tints every particle of that part via
      the $FE alpha marker the holo shader detects. }
    FPartColors: TArray<TAlphaColor>;
    FMeshBase: TArray<TMeshParticlePoint>;
    FMeshScale: Single;
    FMeshFlipY: Boolean;
    {   - .glb texture / material sampling (Part B1): parallel to
      FMeshResult.Points, one packed Cardinal RGBA per point (0 = not
      sampled, the shader falls back to uFaceColor). Filled by
      ExtractGlbTextureColors right after the mesh loader ran, from the
      first embedded PNG/JPEG image (barycentric UV interpolation) and /
      or pbrMetallicRoughness.baseColorFactor. Rebuilt together with the
      points on every LoadMeshFile / reload. }
    FMeshPointColors: TArray<Cardinal>;
    FMorphWeights: TArray<Single>;
    FActiveSequence: Integer;
    FAnimTime: Double;
    FAutoMeshFile: string;
{$IFDEF MSWINDOWS}
    { ---- AI + voice pipeline state ----------------------------------------
      The avatar talks to any OpenAI-compatible endpoint through TYutaniAIClient
      and (optionally) runs the full microphone -> Vosk STT -> AI -> Piper TTS
      chain through TYutaniVoicePipeline. Both objects live on the main thread;
      the pipeline's own events marshal into it. }
    FAIClient: TYutaniAIClient;
    FVoicePipeline: TYutaniVoicePipeline;
{$ENDIF}
{$IFDEF MSWINDOWS}
    {   - Zero-dependency webcam module (Yutani.Webcam): hidden 1x1 VFW
      capture window on its own worker thread. FaceFollowEnabled + the
      tracking snapshot drive the render-thread gaze layer
      (UpdateWebcamFaceGaze), CaptureFrameBase64 feeds the multimodal AI
      turns ("look at me" phrases, sidebar Cam button, auto-watch glance).
      Created in the constructor, released in the destructor (Stop is
      thread-safe and joins the worker before anything is freed). }
    FWebcam: TYutaniWebcam;
{$ENDIF}
    {   - Auto AI cam glance state (persisted by the controls panel in
      ai.ini [Webcam]): when AutoCamWatchEnabled is True, the HOST's
      one-second timer (Unit1) counts AutoCamWatchIntervalSec down and
      sends a webcam snapshot as an [internal event] ONLY when the webcam
      reported real room motion (MotionDelta) - API quota saver. Pure
      state storage: the timer lives on the host form. }
    FAutoCamWatchEnabled: Boolean;
    FAutoCamWatchIntervalSec: Integer;
    {   - set at the START of the destructor (before the webcam is shut
      down / freed): the background capture threads of AskAIWithWebcam
      re-check it right before touching FWebcam, shrinking the
      shutdown-race window to a single field read. }
    FWebcamShutdownIssued: Boolean;
    {   - LLM master switch (default True): while False, AskAI drops
      incoming chat requests BEFORE touching the client, so offline demos
      never surface HTTP-429 quota errors. SpeakVoice / Direct Speak stay
      fully functional - the guard only fences the LLM chat path. }
    FAiEnabled: Boolean;
    { Tool permission gates (default True) for the AI-triggerable player /
      synth / RGB-lighting tools; the panel's checkboxes write these and
      EnsureAIClient forwards them into the client's system-prompt tool
      hints. }
    FAllowMrxControl: Boolean;
    FAllowMouseControl: Boolean;
    FAllowSedaiAudio: Boolean;
    FAllowTinySoundFont: Boolean;
    FAllowOpenRGB: Boolean;
    {   - local in-process Llama backend picks (ai.ini [AI] LlamaUseGPU /
      LlamaThreads, defaults True / 4): stored here so the panel and the
      AI client share one truth across client (re)creations -
      EnsureAIClient forwards both onto every TYutaniAIClient it touches,
      and the client reloads its GGUF model when a value changed. }
    FLlamaUseGPU: Boolean;
    FLlamaThreads: Integer;
    {   - configured .sf2 SoundFont behind the [synth:sf2] tags (ai.ini
      [Tools] SoundFontPath, set by the panel's Load SF2 button / the
      startup load): stored here so the pick survives pipeline rebuilds -
      the property setter forwards it to the live pipeline's LoadSoundfont
      (which falls back to 8bitsf.SF2 beside the EXE for invalid paths),
      and SetupVoicePipeline re-applies it right after a pipeline build.
      Empty = the pipeline's own default font. }
    FSynthSoundFontPath: string;
    { Two INDEPENDENT voice toggles (one master switch was too coarse):
      TTS = ma_engine + PiperTTS only, STT = capture device + Vosk only.
      Both off keep the pipeline away entirely - pure text chat. }
    FVoiceTtsEnabled: Boolean;
    FVoiceSttEnabled: Boolean;
    {   - configurable wake word: comma-separated word list ('chaos' by
      default; 'chaos, computer, hey chaos' matches ANY of them), '' disables
      wake-word filtering entirely (every utterance reaches the AI - the
      old behaviour). WakeWordAlways=True demands the word even while the
      avatar is awake; the default False listens directly when awake /
      active (State not in [csFading, csFinished]) and only requires the
      word to wake the despawned / sleeping avatar. Both persisted by the
      panel in ai.ini [Voice] WakeWord / WakeWordAlways and live-writable
      through the properties below. Read on the audio worker thread's
      marshalled handler only, so no lock is needed. }
    FWakeWord: string;
    FWakeWordAlways: Boolean;
    { Deferred wiring: ActivatePendingVoice is called from the controls panel
      after the user saved model paths to the INI; it sets up the pipeline and
      wires its events. Kept public so the panel can call it explicitly. }
    FPendingVoiceActivation: Boolean;
    { Head-gesture spring targets: soft damped impulses on the head rotation
      driven by the AI action tags (nod / shake / tilt / think / alert).
      v0.6.1 - the three explicit emotes fire at 4x the old amplitude, and
      [shake] additionally arms a dedicated damped-sinus oscillator below
      so the head swings left-right-left-right for ~2.75 full cycles
      instead of the single spring dip. }
    FGestureVelX, FGestureVelY: Single;
    FGestureOffsetX, FGestureOffsetY: Single;
    { v0.6.1 - [shake] oscillator: amplitude, elapsed time and total
      duration. Zero amplitude = inactive; UpdateGestureSprings integrates
      it and damps it towards the end so the head lands softly. }
    FShakeOscAmp: Single;
    FShakeOscTime: Double;
    FShakeOscDur: Double;
    {   v0.7 - organic shake character: every [shake] start re-rolls the
      oscillator's frequency (2.1 + Random * 0.8 Hz), the start direction
      (+1 / -1, multiplying BOTH the sinus and the opening kick) and the
      vertical nick share for the FGestureVelY impulse, so no two shakes
      look identical. Amplitude (0.42 + Random * 0.22) and duration
      (0.95 + Random * 0.35 s) re-roll in ApplyHeadGesture. Render-thread
      side like the whole oscillator. }
    FShakeOscFreq: Double;
    FShakeOscDir: Single;
    { ----   - AI autonomy: confirmation engine + look overrides --------
      Generic confirmation engine: a critical / system-near action id plus
      its argument parked until the user repeats one of the explicit
      multi-word phrases ('ja bestätigen', 'yes confirm', ...) or the
      [confirm_yes] control tag arrives. FPendingExpireTick (GetTickCount64
      ms) drops the request after ATimeoutSec seconds so a forgotten
      question never lingers. All three fields live on the main thread
      (HandleSpeechFinal / HandleAIActionTag are marshalled there). }
    FPendingActionId: string;
    FPendingActionArg: string;
    FPendingExpireTick: UInt64;
    { True after a CONFIRMED [close] while the farewell TTS is still
      talking: HandleVoiceTtsEnd flips it back and runs QuitAfterDespawn,
      so Application.Terminate never cuts the speech off mid-sentence. }
    FCloseAfterSpeak: Boolean;
    {   v0.7 - AI gaze override target (layer 3 of the gaze model):
      [look_left] / [look_right] / [look_up] / [look_down] park a
      direction pre-scaled to the strong 2.2 / 1.5 look units (so the
      gesture reads beyond the tracking rail), LookAtNormalized parks a
      precise clamped -1..1 screen-area target that maps 1:1; both hold
      for FGazeOverrideTimer seconds, [look_user] releases immediately.
      FGazeOverrideActive is the 0..1 crossfade the render thread eases
      (attack AND release ~2.5/s, so the override blends in softly and
      fades back to tracking the same way). Writes arrive on the main
      thread - plain Single assignments, atomic like the old
      look-override fields, a torn frame merely softens one blend. }
    FGazeOverrideActive: Single;
    FGazeOverrideTimer: Single;
    FGazeTargetX, FGazeTargetY: Single;
    { Subtile Stimmungs-Akzente: while a mood is active the holo shader tints
      ONLY the eyes, the mouth-slit speech wave and the rim light toward a
      mood colour (uMoodAccentTint) for ~4 seconds; FMoodTintStrength eases
      up on emotion changes and back to 0 after the hold, so the preset
      colours (uFaceColor etc.) stay untouched and calm. Render-thread side
      field, driven from UpdateMoodAccentTint inside RenderEffect. }
    FMoodAccentTint: TAlphaColor;
    FMoodTintStrength: Single;
    FMoodTintTimer: Single;
    FMoodTintTargetStrength: Single;
    { Human-readable voice status for the panel's live label:
      Idle / Listening / Thinking / Speaking / Fallback: <reason>. }
    FVoiceStatusText: string;
    { Last model paths a pipeline was actually built with (set by
      ActivatePendingVoice): re-activation with the SAME paths keeps the
      running pipeline, with changed paths tears it down and rebuilds. }
    FActiveVoskModelDir: string;
    FActivePiperVoice: string;
{$IFDEF MSWINDOWS}
    {   - STT engine pick + whisper settings the NEXT pipeline build uses
      (ai.ini [Voice] SttEngine / WhisperModel / WhisperLanguage /
      WhisperUseGPU, pushed by the panel's Voice tab): sttVosk keeps the
      classic fast streaming recognizer (model DIRECTORY), sttWhisper
      builds TYutaniWhisperSTT from a GGML *.bin model FILE (multilingual,
      punctuation, GPU via Vulkan). Stored on the avatar so the picks
      survive pipeline rebuilds - SetupVoicePipeline forwards them onto
      the pipeline right before Setup. }
    FSttEngine: TSttEngineType;
    FWhisperModelFile: string;
    FWhisperLanguage: string;
    FWhisperUseGPU: Boolean;
    { Last STT configuration a pipeline was actually built with (see
      FActiveVoskModelDir above): the engine type and the whisper settings
      join the same-paths comparison in ActivatePendingVoice, so an engine
      / whisper pick change rebuilds the pipeline exactly like a changed
      model path does. }
    FActiveSttEngine: TSttEngineType;
    FActiveWhisperModelFile: string;
    FActiveWhisperLanguage: string;
    FActiveWhisperUseGPU: Boolean;
{$ENDIF}
    { ----   - Paket B: system senses + avatar touch poke ------------------


   {   FSystemSenses is the subsumption stack (battery / RAM / CPU reflexes,
      hardware class, process watchdog, AI context snapshot), polled from
      RenderEffect on the render thread at the senses' own intervals (the
      object locks itself, several calls cost ~0 % CPU). FSensesContextSec
      paces the SystemContext refresh to every full minute, FStartupGreeted
      makes the one-time startup greeting fire exactly once per PROCESS
      (not per respawn), FStartupGreetAtMS stamps when the greeting may
      run (2.5 s after the first rendered frame - the GL init / forming
      animation gets the CPU to itself first). }

{$IFDEF MSWINDOWS}

    FSystemSenses: TYutaniSystemSenses;
{$ENDIF}
    FSensesContextSec: Double;
    FStartupGreeted: Boolean;
    FStartupGreetAtMS: UInt64;
    {   - Paket B - touch poke accumulation (render thread, beside the
      touch force field): FMouseOverAvatar is True while the cursor rests
      inside the avatar's screen rect AND touch effects are active; the
      unbroken duration is FTouchDurationSec, re-rolled per touch-in;
      FNextTouchTriggerSec is the randomized threshold (2.0 + R * 3.5 s)
      and FTouchCooldownUntilMS the >= 15 s cooldown after a fired event
      so the AI never gets poked-spam. FMouseNormX/Y carry the cursor's
      position relative to the control centre (-1..+1) for the eye-zone
      classification. }
    FMouseOverAvatar: Boolean;
    FTouchDurationSec: Double;
    FNextTouchTriggerSec: Double;
    FTouchCooldownUntilMS: UInt64;
    FMouseNormX: Single;
    FMouseNormY: Single;
    {   - Paket B - the main-thread hook the render thread's touch trigger
      fires (TThread.Queue): the host form wires it to the AI client's
      SendEvent. }
    FOnAvatarTouched: TAvatarTouchedEvent;
    {   - Paket B - pending Piper speaker id: stored for the NEXT pipeline
      build (SetVoiceSpeakerId / VoiceSpeakerId); the live pipeline's own
      SpeakerId property is the authoritative value while one exists. }
    FPendingSpeakerId: Integer;
    { ---- Info / Debug live log ------------------------------------------------
      Ring-buffered, FDebugLogLock-guarded log lines the panel's Info / Debug
      tab shows. AppendDebugLog is called from the render thread (GPU init),
      the audio worker threads (Vosk / piper fallbacks) and the AI client's
      TThread.Queue handlers on the main thread, hence the lock. }
    FDebugLogLock: TObject;
    FDebugLog: TList<string>;
    FDebugLogSerial: Integer;
    FGpuInfoText: string;
    FGpuRecommendedParticles: Integer;
{$IFDEF MSWINDOWS}
    FGpuCaps: TGpuCapabilities;
{$ENDIF}
    { 60-FPS lip-sync: FMouthAutoTarget is what CurrentAmplitude drives the
      mouth toward while the pipeline speaks; it eases back to the manual
      FMouthOpen rest value when the voice goes silent. }
    FMouthAutoTarget: Single;
{$IFDEF MSWINDOWS}
    { AI / voice wiring handlers (main thread). }
    procedure HandleSpeechFinal(Sender: TObject; const AText: string; AIsFinal: Boolean);
    procedure HandleSpeechPartial(Sender: TObject; const AText: string; AIsFinal: Boolean);
    procedure HandleAIThinking(Sender: TObject);
    procedure HandleAIActionTag(Sender: TObject; const ATag: string);
    procedure HandleAIResponse(Sender: TObject; const ASpokenText: string);
    {   - Paket B: render-thread poll of the subsumption stack at its own
      intervals: refreshes the AI client's SystemContext once per minute
      and queues a reflex event (BATTERY_CRITICAL, HIGH_LOAD, ...) to the
      main thread through SendAiEvent when a state change came back. }
    procedure PollSystemSenses(ADeltaTime: Double);
{$ENDIF}
    {   - Paket B: touch poke accumulator (render thread): counts the
      unbroken cursor-on-avatar duration, classifies the eye zone from the
      normalised cursor position and queues OnAvatarTouched to the main
      thread once the randomized trigger threshold is reached (cooldown
      15-20 s). Reset on leaving the avatar. }
    procedure UpdateTouchPoke(ADeltaTime: Double; const ALocal: TPointF; AInsideControl: Boolean);
    { Strips every bracketed action tag ([nod] ... [alert]) from anywhere in
      the text so the TTS never speaks them; ARemoved lists them for the log. }
    function StripActionTags(const AText: string; out ARemoved: string): string;
{$IFDEF MSWINDOWS}
    procedure HandleAIError(Sender: TObject; const AErrorMsg: string);
    procedure HandleVoiceTtsStart(Sender: TObject; const AMsg: string);
    procedure HandleVoiceTtsEnd(Sender: TObject; const AMsg: string);
    procedure HandleVoiceError(Sender: TObject; const AMsg: string);
    procedure HandleVoiceFallback(Sender: TObject; const AMsg: string);
    { Builds the voice pipeline with the INI-saved model paths and wires every
      event. Missing Vosk / piper files degrade gracefully (STT off, SAPI
      fallback) - Setup only raises on a genuinely broken microphone. }
    procedure SetupVoicePipeline(const AVoskModelDir, APiperVoice: string);
{$ENDIF}
{$IFDEF MSWINDOWS}
    { Non-blocking wrapper around ActivatePendingVoice: SetupVoicePipeline
      (the piper ONNX model load is the heavy part, multi-second on big
      voices) runs on a background thread while the avatar keeps forming /
      idling on the render thread; the completion notice is queued to the
      main thread via TThread.Queue so the spawn animation never stutters.
      Serialized through the unit-level VoiceInitLock (see implementation
      var section) so concurrent activations cannot race the Setup call.
      (Declaration lives in the PUBLIC section below - uControls drives
      the async path directly from the AI & Voice / Direct Speak tabs.) }
    { Piper sidecar resolution: tokens.txt / espeak-ng-data / lexicon.txt
      beside the onnx, then beside its parent folder (nested voice layout). }
    procedure ResolvePiperSidecars(const AOnnxPath, AOnnxFolder: string; out ATokens, AEspeak, ALexicon: string);
    function FindFirstOnnxInFolder(const AFolder: string): string;
    { First .onnx directly in the folder or one subfolder level deeper. }
    function FindFirstOnnxNested(const AFolder: string): string;
    procedure UpdateLipSync(ADeltaTime: Double);
{$ENDIF}
    procedure UpdateGestureSprings(ADeltaTime: Double);
    procedure ApplyHeadGesture(const ATag: string);
    {   v0.7 - gaze wander state machine (render thread): advances the
      MouseFollow-off phases (slow wide swing / fast saccade series /
      rest) and eases the cursor anchor FCursorLookX/Y toward the
      wander target at the phase's own speed factor. }
    procedure UpdateWanderGaze(ADeltaTime: Double);
{$IFDEF MSWINDOWS}
    {   - Webcam face-follow gaze layer (render thread): reads the webcam's
      single-lock tracking snapshot once per frame and eases the cursor
      ANCHOR toward the mirrored face position while FaceFollowEnabled,
      a face is tracked and the mouse has rested for > 0.35 s - the
      FaceNormX/Y values use exactly the normalized -1..1 units the
      LookAtNormalized override understands, but ride in layer 1 so the
      saccade / idle life keeps playing on top of the tracked face. The
      4.5/s neck-pivot filter below plus the webcam's own EMA make the
      head follow the user gently. }
    procedure UpdateWebcamFaceGaze(DeltaTime: Double; AMouseIdle: Boolean);
{$ENDIF}
    {   v0.7 - re-rolls the next wander phase: ~40 % wide swings (target
      in the opposite quadrant, 0.7..1.3x chase speed), ~35 % fast
      2-4-look saccade series (0.35..0.85 s spacing, snappy chase),
      ~25 % rest pauses. }
    procedure RollNextWanderMode;
    {   v0.7 - per-frame glitch decay (render thread): eases FGlitchAmount
      linearly from 1.0 to 0 over FGlitchDuration; snaps to 0 below
      0.01 so the shader gate reads exactly "off". }
    procedure UpdateGlitch(ADeltaTime: Double);
{$IFDEF MSWINDOWS}
    { ----   - AI autonomy: confirmation engine, look override, mood ---- }
    { Parks a critical action for confirmation, stamps the expiry tick and
      asks the question through the voice pipeline (main thread). }
    procedure RequestConfirmation(const AActionId, AActionArg, AQuestionText: string; ATimeoutSec: Integer = 15);
    { Checks a spoken / tagged user utterance against the explicit
      multi-word confirmation phrases. Returns True and consumes the pending
      action when the phrase matched. A bare 'ja' / 'yes' NEVER matches. }
    function ConfirmPendingAction(const AUtterance: string): Boolean;
    { Drops the pending action immediately (nein / abbrechen / cancel /
      [confirm_no] or a new request superseding the old one). }
    procedure CancelPendingAction(const AReason: string);
    { Runs the confirmed action by id (main thread, TThread.Queue context):
      'close' terminates after the TTS tail, 'open_app' launches the
      confirmed .lnk through ShellExecute. }
    procedure ExecuteConfirmedAction(const AActionId, AActionArg: string);
    { True while a confirmation request is parked and not yet expired. }
    function HasPendingConfirmation: Boolean;
{$ENDIF}
    { [look_*] command entry: sets the override direction, (re)starts the
      3-second hold; 'look_user' cancels the override so tracking fades
      back in. Main-thread callable (HandleAIActionTag). }
    procedure CommandLookDirection(const ADirection: string);
{$IFDEF MSWINDOWS}
    { Searches the per-user and the common start-menu Programs folders
      (FOLDERID_Programs / FOLDERID_CommonPrograms, recursive) for the
      first .lnk whose file name contains ASearchTerm (case-insensitive).
      Returns '' when nothing matched. }
    function FindStartMenuShortcut(const ASearchTerm: string): string;
    { [open_app:<name>] pipeline: resolve the shortcut, then either park the
      confirmation request (path found) or answer that nothing matched. }
    procedure HandleOpenAppCommand(const ASearchTerm: string);
{$ENDIF}
    { Per-frame mood-accent fade (render thread): eases FMoodTintStrength
      toward FMoodTintTargetStrength and decays the hold timer back to 0. }
    procedure UpdateMoodAccentTint(ADeltaTime: Double);
{$IFDEF MSWINDOWS}
    { Split toggle setters: enabling either side activates the pending
      pipeline setup (the pipeline internally skips the capture device /
      engine per side), disabling stops feeding that side. }
    procedure SetVoiceTtsEnabled(const Value: Boolean);
    procedure SetVoiceSttEnabled(const Value: Boolean);
    {   - Paket B - speaker id / count plumbing for the VoiceSpeakerId and
      VoiceSpeakerCount properties: the id writes through to the live
      pipeline (and the pending value for the next build), the count reads
      the pipeline's num_speakers (1 while no pipeline exists). }
    function GetVoiceSpeakerId: Integer;
    procedure SetVoiceSpeakerId(const Value: Integer);
    function GetVoiceSpeakerCount: Integer;
{$ENDIF}
    procedure UploadTrigUniforms(ALocY, ALocX: Integer);
    { Snapshots the live appearance / eye settings into one in-memory
      per-style slot (index = Ord(THoloStyle)). }
    procedure SaveStylePresetSlot(AIndex: Integer);
    { Applies one in-memory per-style slot onto the live avatar. }
    procedure ApplyStylePresetSlot(AIndex: Integer);
    { Reads one [StylePreset_x] section of a head preset INI into its
      in-memory slot; a missing section keeps the built-in defaults. }
    procedure ReadStylePresetSection(Ini: TMemIniFile; AIndex: Integer);
    { Writes one in-memory per-style slot into a head preset INI section. }
    procedure WriteStylePresetSection(Ini: TMemIniFile; AIndex: Integer);
    procedure SetHoloStyle(const Value: THoloStyle);
    procedure SetStepFilter(const Value: Integer);
    procedure SetParticleSize(const Value: Single);
    procedure SetGlowIntensity(const Value: Single);
    { EyeBrightness setter: clamps 0.1 .. 2.5 (the panel slider range). }
    procedure SetEyeBrightness(const Value: Single);
    { Per-style eye tuning setters: size clamps 0.3 .. 3.0, alpha
      0.05 .. 1.0 - both pure uniforms, no rebuild. }
    procedure SetEyeSize(const Value: Single);
    procedure SetEyeAlpha(const Value: Single);
    { EyeStyle setter: clamps 0 .. 4 (0 = follow HoloStyle). }
    procedure SetEyeStyle(const Value: Integer);
    { EyeFrontRatio setter: clamps 0.05 .. 1.00. }
    procedure SetEyeFrontRatio(const Value: Single);
    { SpeechYOffset setter: clamps -0.25 .. +0.35 (the panel slider range). }
    procedure SetSpeechYOffset(const Value: Single);
    {   - mouth force / width setters: plain clamps, values are pure
      shader uniforms (no rebuild, no retarget - the compute shader reads
      them fresh every frame). }
    procedure SetMouthForce(const Value: Single);
    procedure SetMouthWidth(const Value: Single);
    procedure SetRimLightStrength(const Value: Single);
    procedure SetHoloAlpha(const Value: Single);
    procedure SetJitterAmount(const Value: Single);
    procedure SetSoftness(const Value: Single);
    procedure SetRimPower(const Value: Single);
    procedure SetInnerGlow(const Value: Single);
    procedure SetInnerParticleSize(const Value: Single);
    procedure SetInnerSoftness(const Value: Single);
    procedure SetInnerRimPower(const Value: Single);
    procedure SetInnerCore(const Value: Boolean);
    procedure SetInnerCoreScale(const Value: Single);
    procedure SetInnerCoreOffsetY(const Value: Single);
    procedure SetInnerCoreOffsetX(const Value: Single);
    procedure SetInnerCoreOffsetZ(const Value: Single);
    { Instant retarget of the custom inner core after a scale / offset
      change: rewrites only the TX/TY/TZ of the core slice inside
      FParticleCPU under FDataLock and flags the SSBO dirty, so the live
      cloud morphs to the new placement without a rebuild and without
      restarting the forming animation. No-op unless a custom core mesh
      with points is active. }
    procedure UpdateInnerCoreTargets;
    { Package D - live retarget of BOTH rotation groups: rewrites the outer
      cloud's and the custom core's TX/TY/TZ under the data lock (head:
      rotate around FHeadCenter; core: rotate around its placed centre),
      then flags the SSBO for the deferred upload. The shader's spring
      physics eases every particle to its rotated goal, so the whole
      avatar visibly swings into the new orientation - no mesh reload,
      no forming scanline. }
    procedure UpdateRotatedTargets;
    { Mesh++ - instant retarget of ONE attachment's slice after a live
      transform change (SetAttachmentTransform): rewrites only that
      attachment's TX/TY/TZ inside FParticleCPU under the data lock and
      flags the SSBO for the deferred upload. The chain matches
      BuildMeshTargets' emission exactly: scale the source points, spin
      them by the attachment's own euler around its placed centre
      (head centre + offset), then carry the result rigidly with the
      head euler around FHeadCenter. No cloud rebuild, no forming
      restart - the spring physics eases the piece into place. }
    procedure UpdateAttachmentTargets(AIndex: Integer);
    procedure SetHeadRotX(const Value: Single);
    procedure SetHeadRotY(const Value: Single);
    procedure SetHeadRotZ(const Value: Single);
    procedure SetCoreRotX(const Value: Single);
    procedure SetCoreRotY(const Value: Single);
    procedure SetCoreRotZ(const Value: Single);
    procedure SetInnerCoreBudget(const Value: Cardinal);
    procedure SetParticleBudget(const Value: Cardinal);
    procedure SetNeckPivotRatio(const Value: Single);
    procedure SetMouseFollow(const Value: Boolean);
    { Clamps the auto-cam-glance interval into the spec'd 15..300 s window. }
    procedure SetAutoCamWatchIntervalSec(const Value: Integer);
{$IFDEF MSWINDOWS}
    procedure SetStayOnTop(const Value: Boolean);
    procedure SetClickThrough(const Value: Boolean);
{$ENDIF}
    { Drag session management: enabling drag drops click-through and takes
      the saved value back on disable. }
    procedure SetDragMode(const Value: Boolean);
    { Keeps the control fully inside the parent client area so drags and
      resizes can never strand it half off-screen. }
    procedure ClampIntoParent(var X, Y: Single);
    { Interactive dragging: the left button moves the control by the cursor
      delta, measured in parent coordinates so it maps 1:1 onto Position
      regardless of DPI scaling. }
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Single); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    { Applies a placement that was restored before this control had a
      parent; FMX fires this once Parent is finally assigned. }
    procedure ParentChanged; override;
    function FindOwnerForm: TForm;
{$IFDEF MSWINDOWS}
    procedure ApplyStayOnTop;
{$ENDIF}
    procedure BuildMeshTargets(const APoints: TArray<TMeshParticlePoint>);
    {   - Part B1: .glb texture / material color extraction. Parses the
      .glb container (12-byte header + JSON chunk + BIN chunk), decodes the
      first embedded PNG/JPEG image via TSkImage.MakeFromEncoded +
      ReadPixels into an RGBA byte buffer, reads the
      pbrMetallicRoughness.baseColorFactor of each material and resamples
      every mesh point's color by barycentric interpolation of the
      TEXCOORD_0 UVs into FMeshPointColors (0 = no sample for that
      point). Completely self-contained: the external Yutani.MeshLoader
      unit stays untouched, nothing is taken away when the model has no
      images / UVs / materials. }
    procedure ExtractGlbTextureColors(const AFileName: string);
    { Folds the head min/max fields into FHeadCenter / FHeadSize and clamps
      the size components to >= 1 so the shader's rel = (tgt - center) / size
      division can never blow up on a degenerate (flat) dimension. Called at
      the end of BuildMeshTargets and GenerateFaceTargets. }
    procedure FinalizeHeadBounds;
    procedure DispatchHoloFrame(ADeltaTime, ATime: Double);
    procedure ApplyHoloUniforms(ATime, ADeltaTime: Double);
    procedure AdvanceMorphAnimation(ADeltaTime: Double);
    procedure ApplyCurrentMorph;
    procedure UpdateTargetsFromMesh;
    function ProbeAutoAsset: string;
    function InitOffscreenGL: Boolean;
    procedure LoadGLFunctions;
    function CompileShader(AShaderType: Cardinal; const ASrc: AnsiString): Cardinal;
    function LinkProgram(const AShaders: array of Cardinal): Cardinal;
    procedure InitShaders;
    procedure InitGLResources;
    procedure EnsureOutputTexture(W, H: Integer);
    procedure GenerateFaceTargets;
    procedure UploadSSBO;
    procedure ApplyUniforms(ATime, ADeltaTime: Double);
    procedure DispatchClear;
    procedure DispatchFrame(ADeltaTime, ATime: Double);
    procedure ReadbackToPixelBuffer;
    {   v0.53 - cross-platform helpers: runtime ES dialect probe, the GL
      teardown after the render thread joined (inherited destructor), and
      the touch-sample plumbing between the FMX mouse handlers and the
      render thread. }
    function DetectIsGLES: Boolean;
    procedure CleanupGLContext;
    procedure PublishTouchSample(const AX, AY: Single);
    function TouchSample(out ALocal: TPointF): Boolean;
    procedure ReinitParticlesForForming;
    procedure SetMouthState(const Value: TMouthState);
    procedure SetEyeState(const Value: TEyeState);
    procedure SetEmotionMode(const Value: TEmotionMode);
    procedure SetBlinkDuration(const Value: Single);
    procedure SetNaturalBlinking(const Value: Boolean);
    procedure SetHighlightFollowMouse(const Value: Boolean);
    { UI-thread helper: re-show the control after the csFinished render
      sleep hid it. Called by every path that restarts the forming
      animation (Spawn, mesh / photo / depth-map loads, budget and
      rebuild paths). }
    procedure EnsureVisibleForSpawn;
  protected
    { UI thread only: re-caches FScreenOrigin / FControlW / FControlH
      from the live control geometry so the background render thread can
      convert cursor samples with plain arithmetic. Never call from
      RenderEffect - it runs on the render thread. }
    procedure RefreshScreenGeometry;
{$IFDEF MSWINDOWS}
    { Send-to-monitor plumbing: RefreshDisplays re-reads the WinAPI
      monitor list into FDisplays; AddDisplay appends one entry (called
      by the ChaosEnumDisplaysProc callback through dwData = Self, which
      is safe because the callback only runs while RefreshDisplays is
      on the stack). }
    procedure RefreshDisplays;
    procedure AddDisplay(const AInfo: TMonitorInfoEx);
{$ENDIF}
    procedure Draw(const ACanvas: ISkCanvas; const ADest: TRectF; const AOpacity: Single); override;
    procedure RenderEffect(const ACanvas: ISkCanvas; const ADest: TRectF; const ATime: Double); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure LoadDepthMap(const AFileName: string);
    procedure LoadMeshFile(const AFileName: string; ATargetRadius: Single = 150.0; AStep: Integer = 1; AMaxParticles: Integer = 120000);
{$IFDEF MSWINDOWS}
    procedure LoadPhotoFile(const AFileName: string; ATargetRadius: Single = 130.0; AStep: Integer = 2; AMaxParticles: Integer = 80000);
    procedure LoadHybrid(const AMeshFile, APhotoFile: string);
{$ENDIF}
    { Re-applies the currently loaded source (mesh or photo) with the current
      StepFilter / ParticleBudget / MeshIncludeNames. Used by the controls
      panel so a per-part checkbox toggle or a budget change can re-load the
      same file the user picked without the panel needing to remember the
      path. No-op when no source file is loaded. }
    procedure ReloadCurrentSource;
    { Preset slot of the currently loaded mesh, under <ExeDir>\presets. The
      parent folder name joins the file base name so models that share
      generic file names (scene.glb, head.obj) never overwrite each
      other's presets. Empty while no mesh is loaded. }
    function GetAutoPresetPath: string;
    { True when APartName is the custom eye part: an exact (case-insensitive)
      match, or the picked name appears inside the part name, so a selection
      that only approximates the loaded mesh's naming (e.g. "Eyes" vs.
      "LeftEye_Mesh.001") still lands on the right part. A custom name of
      '' or '(Auto)' never matches - that keeps the automatic eye-name
      heuristic in charge. }
    function MatchesEyePartName(const APartName: string): Boolean;
    { Writes the complete avatar setup (mesh pair, style, animation pacing,
      overlay placement, per-part tints and visibility) to an ini file. }
    procedure SavePresetToFile(const AIniFile: string);
    { Reads a preset ini back onto the avatar. A different MeshFile entry
      loads that mesh first (with the preset's own filters); returns True
      when the file existed and was applied. }
    function LoadPresetFromFile(const AIniFile: string): Boolean;
    { Saves to the per-mesh automatic slot, so re-opening this head
      restores the setup on load. }
    procedure SaveCurrentMeshPreset;
    { Loads the preset last.ini points at, so a start continues the last
      session instead of the demo asset. Returns True when a preset was
      found and applied. }
    function LoadLastStartupPreset: Boolean;
    { True when a preset restored the overlay placement during startup,
      so the host form can skip its default corner positioning. }
    property StartupPresetLoaded: Boolean read FStartupPresetLoaded;
    { Sets a single morph-target weight by name (head_neutral, mouth_open,
      smile, blink, ...). Stops any playing vertex-frame animation so the
      manual weight takes over. }
    procedure SetMorphTargetWeight(const AName: string; AWeight: Single);
    { Plays a loaded vertex-frame sequence (body movement / expression clip). }
    procedure PlayVertexFrame(AIndex: Integer);
    { Re-trigger the spawn (forming) animation from scattered positions. }
    procedure Spawn;
    { Trigger the despawn (fading) animation; particles fall away scanline by
      scanline. }
    procedure Despawn;
    { Play the despawn animation and quit the application once it completes. }
    procedure QuitAfterDespawn;
    { Re-apply the click-through window style to the host form. Call after the
      form's window handle is (re)created: FMX recreates the HWND for
      Transparency / FormStyle changes, which drops the raw WS_EX_TRANSPARENT
      flag this sets, so the style must be re-applied once the handle is stable. }
{$IFDEF MSWINDOWS}
    procedure ApplyClickThrough;
{$ENDIF}
    { Rebuilds the particle cloud from the current source points (flags,
      colours and inner-core placement are baked per build) and restarts
      the forming animation, shared by the inner-core setters, loaders and
      the eye-part override in the controls panel. }
    procedure RebuildTargetCloud;
    { Per-part colour override for the loaded mesh. AIndex indexes MeshNames
      (the same order the controls panel's parts list shows). $00000000 clears
      the override and returns the part to the default style / face colour;
      any other colour tints the part live, without reloading the mesh. }
    procedure SetPartColor(AIndex: Integer; AColor: TAlphaColor);
    { Current override for a part, or $00000000 when the part uses the
      default style / face colour. }
    function GetPartColor(AIndex: Integer): TAlphaColor;
    { Per-part visibility, expressed through the manual include list: hiding
      removes the part's name, showing ensures it is present. The loader
      honours a non-empty list verbatim (auto-exclude bypassed), so this
      reconstructs any per-part setup exactly. Returns True when the list
      changed; visibility itself applies on the next mesh load. }
    function SetPartHidden(AIndex: Integer; AHidden: Boolean): Boolean;
    { True when a mesh name matches the loader's auto-exclude keywords,
      i.e. the part is not visible while the include list is empty. }
    function IsPartAutoExcluded(const AName: string): Boolean;
    { Shared folder for every preset file: <ExeDir>\presets. }
    function GetPresetsFolder: string;
    { Path of the startup index that remembers the most recently saved or
      loaded preset. }
    function GetLastPresetIndexPath: string;
    { Records a preset path as the most recent one so the next start
      restores it. }
    procedure UpdateLastPresetIndex(const AIniFile: string);
    { Loads a standalone .glb/.obj core / brain mesh that renders inside the
      head once InnerCore is on; $FE-marked tints from SetInnerPartColor (or
      the accent colour by default) make it stand out in every style. }
    procedure LoadInnerMeshFile(const AFileName: string);
    { Drops the custom core mesh so the inner layer falls back to the
      procedural inner head points while InnerCore stays on. }
    procedure ClearInnerMesh;
    { ---- Mesh++ attachment system ----------------------------------------
      Extra .glb / .obj meshes (sunglasses, earrings, cyber implants,
      horns, crowns, ...) attached to the head. Every enabled attachment's
      sampled points ride the live particle cloud as a head-flagged slice,
      so they move and rotate automatically with the neck-pivot gaze
      tracking and the HeadRot* orientation; scale / offset / rotation /
      tint / budget retarget or rebuild the affected slice only. All state
      round-trips through the head presets ([Attachments] + [Attachment_i]
      sections). }
    { Number of attachments currently in the list (enabled + disabled). }
    function AttachmentCount: Integer;
    { Copy of one attachment's full state; Default record (all zero / '')
      when AIndex is out of range. }
    function GetAttachment(AIndex: Integer): TChaosAttachmentMesh;
    { Loads AFileName through TYutaniMeshLoader (TargetRadius =
      Min(Width, Height) * 0.45, MaxParticles = the attachment's budget),
      appends it to the list with all-default placement (scale 0.50,
      offsets / rotation 0, tint = mesh / accent colour) and rebuilds the
      particle cloud so the piece appears at once. Returns the new
      attachment's index, or -1 when the file is missing. }
    function AddAttachmentMesh(const AFileName: string): Integer;
    { Removes the attachment at AIndex and rebuilds the cloud (the
      following slices shift, so their StartIdx markers are re-recorded
      by the build). }
    procedure RemoveAttachmentMesh(AIndex: Integer);
    { Drops every attachment and rebuilds the cloud. }
    procedure ClearAttachments;
    { Enables / disables one attachment: a disabled attachment keeps its
      loaded points and placement but emits no particles, so the toggle
      just rebuilds the cloud. }
    procedure SetAttachmentEnabled(AIndex: Integer; AEnabled: Boolean);
    { Retunes one attachment's particle budget: the loader clips the
      stored points at MaxParticles on load, so raising the budget
      re-parses the same file before the cloud rebuild. }
    procedure SetAttachmentBudget(AIndex: Integer; ABudget: Cardinal);
    { Live placement / orientation of one attachment: stores scale, the
      XYZ offset (relative to the head centre) and the XYZ euler in
      degrees, then retargets the slice's TX/TY/TZ instantly through
      UpdateAttachmentTargets - no cloud rebuild, no forming restart,
      the spring physics eases the piece into the new placement. }
    procedure SetAttachmentTransform(AIndex: Integer; AScale, AOffsetX, AOffsetY, AOffsetZ, ARotX, ARotY, ARotZ: Single);
    { Live tint of one attachment: rewrites the slice's particle colours
      directly (a $00000000 tint falls back to the mesh's own sampled
      colour / the accent colour, any other colour carries the $FE alpha
      marker the holo shader detects) and flags the SSBO for upload. }
    procedure SetAttachmentColor(AIndex: Integer; AColor: TAlphaColor);
    { Per-part tint override for the custom inner mesh. AIndex indexes
      InnerMeshNames; $00000000 clears the override back to the accent
      colour. Rewrites the live core particles without a rebuild. }
    procedure SetInnerPartColor(AIndex: Integer; AColor: TAlphaColor);
    { Current inner-mesh part override, or $00000000 for the accent
      colour default. }
    function GetInnerPartColor(AIndex: Integer): TAlphaColor;
    { ---- AI & voice ---------------------------------------------------------
      On-demand AI client creation: configures BaseURL / Model / ApiKey /
      SystemPrompt from the given values ANY time it is called - also with
      both voice toggles off, so pure text chat works without any audio
      stack. The values the panel passes come straight from the AI & Voice
      tab. }
{$IFDEF MSWINDOWS}
    procedure EnsureAIClient(const ABaseURL, AModel, AApiKey, ASystemPrompt: string);
{$ENDIF}
    { Sends AText to the AI (works with or without voice). While the TTS
      toggle is active and the pipeline exists, the response speaks through
      the pipeline; otherwise the status returns to Idle after the
      gestures. }
{$IFDEF MSWINDOWS}
    procedure AskAI(const AText: string);
{$ENDIF}
    {   - configurable wake word helpers (see FWakeWord): SplitWakeWords
      parses the comma list, WakeWordInText is the pure matcher,
      PassesWakeWordGate is the policy gate HandleSpeechFinal applies
      before AskAI (word needed while sleeping / with Always on). }
    function SplitWakeWords(const AValue: string): TArray<string>;
    function WakeWordInText(const AText, AWords: string): Boolean;
    function PassesWakeWordGate(const AText: string): Boolean;
    {   - dispatcher for the [synth:*] audio-tool family (see the pipeline's
      SynthPlay* methods): routes the already-split argument - optionally
      parameterized as [synth:<kind>:<note>:<duration_ms>:<preset>] - into
      the right chime, notes the call in the log and no-ops on missing DLLs.
      Several tags in one answer chain into a melody on the pipeline's
      sequencer. Called from HandleAICommandTag only. }
{$IFDEF MSWINDOWS}
    procedure HandleSynthCommandTag(const AArg: string);
{$ENDIF}
    {   - dispatcher for the [openrgb:*] RGB lighting family (OpenRGB SDK
      client over local TCP, see OpenRGB.Client): color:<RRGGBB>, mood,
      mode:<name> and off. The client is synchronous and blocking, so the
      connection + command sequence runs inside TTask.Run with a
      short-lived client instance per command (WaitForAck off, 800 ms
      timeout) - the UI / render thread never stalls when OpenRGB is not
      running, server restarts never leave a stale socket and every
      failure logs silently instead of crashing or showing a dialog.
      Called from HandleAICommandTag only. }
{$IFDEF MSWINDOWS}
    procedure HandleOpenRGBCommandTag(const AArg: string);
{$ENDIF}
    {   - stores the .sf2 SoundFont pick and forwards it to the live
      pipeline's LoadSoundfont (thread-safe; falls back to 8bitsf.SF2 beside
      the EXE when the path is invalid); a later pipeline build re-applies
      the stored value in SetupVoicePipeline. See FSynthSoundFontPath. }
{$IFDEF MSWINDOWS}
    procedure SetSynthSoundFontPath(const AValue: string);
{$ENDIF}
    {   - Webcam vision trigger detection ("schau mich an", "guck mich an",
      "sieh mich an", "look at me", "who am i", "wie sehe ich aus", ...):
      True for chat / voice turns that want the user SEEN. AskAI routes
      exactly those turns through AskAIWithWebcam instead of the plain
      text request. Public so the sidebar / panel could screen their own
      text against the same phrase list. }
{$IFDEF MSWINDOWS}
    function WantsWebcamVision(const AText: string): Boolean;
{$ENDIF}
    {   - On-demand webcam vision turn: captures one webcam frame in the
      background (the camera starts for the snapshot and stops right
      after - pure on-demand blinks the LED only for the picture) and
      sends text + image through the AI client's SendPromptWithScreenshot
      on the MAIN thread. A failed capture ('') degrades to the plain
      AskAsync request, so the question is still answered without eyes. }
{$IFDEF MSWINDOWS}
    procedure AskAIWithWebcam(const AText: string);
{$ENDIF}
    { Live voice / AI state for the panel's status label (Idle / Listening /
    Thinking / Speaking / Fallback: ...). }
    property VoiceStatusText: string read FVoiceStatusText;
    { ---- Info / Debug live log (panel's Info / Debug tab) ---------------
      Thread-safe append with a [HH:NN:SS] timestamp; the panel polls
      GetDebugLogText through its FPS timer and only re-reads when
      DebugLogSerial changed, so scrolling / marking inside the memo works
      undisturbed. KeepDebugLog may drop the buffer after copying. }
    procedure AppendDebugLog(const AMsg: string);
    function GetDebugLogText: string;
    { Empties the ring buffer (panel's Clear Log button); the serial bump
      tells the polling tab the next read is due. }
    procedure ClearDebugLog;
    { Monotonic line counter - bump on every append so the panel can detect
      "new text arrived" without comparing the whole blob. }
    property DebugLogSerial: Integer read FDebugLogSerial;
    { GPU detection snapshot filled once after InitOffscreenGL (the panel's
      GPU & SYSTEM INFO section reads it live). }
    property GpuInfoText: string read FGpuInfoText;
    { Package D - Second-Life-style "Prims Used" statistics line for the
      Info / Debug tab: objects (outer mesh + custom core, if loaded),
      vertex and triangle counts of the loaded meshes, and the live
      particle count against the configured budget cap. Formatted as
      'Objects: 2 | Verts: 48.2k | Tris: 91.4k | Particles: 350k / 2.0M'.
      Verts / Tris read the loader results' raw counts (0 when no mesh /
      photo-depth source is active), Particles the live GPU count. }
    function PrimsUsedText: string;
{$IFDEF MSWINDOWS}
    { Raw GPU renderer string (first line of GpuInfoText) for the panel's
      live GPU-stats preset: the spoken demo line names the ACTUAL detected
      GPU instead of a placeholder. }
    property GpuRendererName: string read FGpuCaps.Renderer;
{$ENDIF}
    { GPU-recommended particle budget (GpuInfoText's companion value);
      0 while no detection ran or the benchmark failed. }
    property GpuRecommendedParticles: Integer read FGpuRecommendedParticles;
{$IFDEF MSWINDOWS}
    { Split toggles + pipeline access for the controls panel. }
    property VoiceTtsEnabled: Boolean read FVoiceTtsEnabled write SetVoiceTtsEnabled;
    property VoiceSttEnabled: Boolean read FVoiceSttEnabled write SetVoiceSttEnabled;
{$ENDIF}
    {   - configurable wake word (see the field block above): the panel's
      Voice tab writes the live list / always-flag through these; the
      audio-thread handler reads them after each marshalled final result. }
    property WakeWord: string read FWakeWord write FWakeWord;
    property WakeWordAlways: Boolean read FWakeWordAlways write FWakeWordAlways;
{$IFDEF MSWINDOWS}
    property VoicePipeline: TYutaniVoicePipeline read FVoicePipeline;
    property AIClient: TYutaniAIClient read FAIClient;
    {   - The zero-dependency webcam module (local face tracking + on-demand
      snapshots). Exposed for the controls panel (Face Follow checkbox,
      Test Cam Snap button, auto-glance flags) and the host form (sidebar
      Cam hook, auto-watch timer). The render thread only reads the
      single-lock FaceSnapshot - all methods are thread-safe. }
    property Webcam: TYutaniWebcam read FWebcam;
{$ENDIF}
    {   - Auto AI Cam Glance master switch + interval (seconds, clamped
      15..300 on write, default 60): stored here so the panel and the
      host timer share one truth; Unit1's one-second countdown timer
      reads both and sends the webcam glance only on detected motion. }
    property AutoCamWatchEnabled: Boolean read FAutoCamWatchEnabled write FAutoCamWatchEnabled;
    property AutoCamWatchIntervalSec: Integer read FAutoCamWatchIntervalSec write SetAutoCamWatchIntervalSec;
{$IFDEF MSWINDOWS}
    {   - Paket B - Piper speaker selection, forwarded to the live voice
      pipeline (multi-speaker VITS voices): writes are clamped to the
      model's num_speakers and stored for the NEXT pipeline build, reads
      fall back to the stored value while no pipeline exists. The panel's
      Speaker ID spinner / the sidebar popup drive this live. }
    property VoiceSpeakerId: Integer read GetVoiceSpeakerId write SetVoiceSpeakerId;
    {   - Paket B - speaker count of the loaded piper voice (from its
      .onnx.json sidecar, default 1) - the panel clamps its Speaker ID
      spinner against this. }
    property VoiceSpeakerCount: Integer read GetVoiceSpeakerCount;
    {   - STT engine + whisper settings for the NEXT pipeline build (the
      panel pushes the ai.ini [Voice] picks here before
      ActivatePendingVoiceAsync): sttVosk = fast streaming Vosk recognizer,
      sttWhisper = offline whisper.cpp (multilingual + punctuation, GPU
      via Vulkan). WhisperModelFile is the GGML *.bin model FILE path,
      consumed only in the sttWhisper mode (Vosk keeps its model
      directory); WhisperLanguage is an ISO code or 'auto' (detect per
      decode); WhisperUseGPU lets whisper.cpp enable its GPU backends at
      model load. All four ride into ActivatePendingVoice's rebuild
      comparison, so a changed pick tears down and rebuilds cleanly. }
    property SttEngine: TSttEngineType read FSttEngine write FSttEngine;
    property WhisperModelFile: string read FWhisperModelFile write FWhisperModelFile;
    property WhisperLanguage: string read FWhisperLanguage write FWhisperLanguage;
    property WhisperUseGPU: Boolean read FWhisperUseGPU write FWhisperUseGPU;
  {$ENDIF}
    {   - LLM master switch: False makes AskAI ignore incoming chat
      requests (offline demos without HTTP-429 quota noise); voice /
      direct speak are unaffected. Mirrors the panel's "Enable AI (LLM
      Chat)" checkbox, persisted in ai.ini [AI] Enabled. }
    property AiEnabled: Boolean read FAiEnabled write FAiEnabled default True;
    { Tool permission gates (default True): [mrx:*] tags and the 'mrx ...'
      direct trigger need AllowMrxControl; [synth:*] kinds other than sf2
      need AllowSedaiAudio; [synth:sf2] needs AllowTinySoundFont; [openrgb:*]
      tags need AllowOpenRGB. A disabled tool logs and drops the command,
      and the client's system prompt teaches a tool's tags only while it is
      allowed. }
    property AllowMrxControl: Boolean read FAllowMrxControl write FAllowMrxControl default True;
    property AllowMouseControl: Boolean read FAllowMouseControl write FAllowMouseControl default True;

    property AllowSedaiAudio: Boolean read FAllowSedaiAudio write FAllowSedaiAudio default True;
    property AllowTinySoundFont: Boolean read FAllowTinySoundFont write FAllowTinySoundFont default True;
    property AllowOpenRGB: Boolean read FAllowOpenRGB write FAllowOpenRGB default True;
    {   - local in-process Llama backend picks (see FLlamaUseGPU): stored
      values the panel persists in ai.ini [AI]; EnsureAIClient forwards
      them onto the AI client so the local://llama path loads its GGUF
      model with these settings. }
    property LlamaUseGPU: Boolean read FLlamaUseGPU write FLlamaUseGPU default True;
    property LlamaThreads: Integer read FLlamaThreads write FLlamaThreads default 4;
{$IFDEF MSWINDOWS}
    {   - the .sf2 SoundFont behind the [synth:sf2] tags (see FSynthSoundFontPath
      above): writes forward to the live pipeline's LoadSoundfont immediately;
      while no pipeline exists the value rides along and SetupVoicePipeline
      applies it after the build. Empty = the pipeline's own default font. }
    property SynthSoundFontPath: string read FSynthSoundFontPath write SetSynthSoundFontPath;
    {   - Paket B - the subsumption stack (Layer 0-2 system senses).
      Read-only for the host: polling happens automatically inside
      RenderEffect; the host may call BuildAiContextSnapshot / read the
      properties (IsUserInFullscreen, BatteryPercent, ...) any time. }
    property SystemSenses: TYutaniSystemSenses read FSystemSenses;
{$ENDIF}
    {   - Paket B - main-thread hook fired when the cursor has been
      resting on the avatar long enough (zone 'eye' or 'face', duration in
      seconds). Wire to FAiClient.SendEvent; unassigned stays silent. }
    property OnAvatarTouched: TAvatarTouchedEvent read FOnAvatarTouched write FOnAvatarTouched;
    { Explicit pipeline activation entry point for the panel: sets the
      pending flag and immediately tries SetupVoicePipeline with the given
      model paths (empty strings fall back to what the INI last stored),
      so toggling the master switch takes effect without an app restart.
      Public because uControls drives it from the AI & Voice tab. }
{$IFDEF MSWINDOWS}
    procedure ActivatePendingVoice(const AVoskModelDir: string = ''; const APiperVoice: string = '');
{$ENDIF}
    { Non-blocking wrapper around ActivatePendingVoice: SetupVoicePipeline
      (the piper ONNX model load is the heavy part, multi-second on big
      voices) runs on a background thread while the avatar keeps forming /
      idling on the render thread; the completion notice is queued to the
      main thread via TThread.Queue so the spawn animation never stutters.
      Serialized through the unit-level VoiceInitLock (see implementation
      var section) so concurrent activations cannot race the Setup call.
      Public (moved from private): uControls drives this async activation
      directly, e.g. when the Direct Speak tab warms the voice up before
      the first Speak press. }
{$IFDEF MSWINDOWS}
    procedure ActivatePendingVoiceAsync(const AVoskModelDir: string = ''; const APiperVoice: string = '');
{$ENDIF}
    { Makes the avatar say something through the piper/SAPI voice; no-op
      while no pipeline exists. }
{$IFDEF MSWINDOWS}
    procedure SpeakVoice(const AText: string);
{$ENDIF}
    { Package D - Stop: asks the voice pipeline to halt the current
      speech and resets the speaking status + mouth. Public for the
      Direct Speak tab's Stop button. }
{$IFDEF MSWINDOWS}
    procedure StopSpeaking;
{$ENDIF}
{$IFDEF MSWINDOWS}
    { ----   - AI autonomy & desktop actions (public) ------------------
      RequestConfirmation parks a critical action and asks the multi-word
      confirmation question; ConfirmPendingAction validates the answer
      phrase, CancelPendingAction aborts. Public so the tray menu / panel
      could route their own destructive commands through the same engine. }
    property PendingActionId: string read FPendingActionId;
    { Full dispatcher for the AI control tags: gesture tags route into
      ApplyHeadGesture, [look_*] into the gaze override, lifecycle tags
      ([despawn]/[spawn]/[sleep]/[wake]/[close]/[open_controls]) and
      [open_app:<name>] into their handlers, [confirm_yes]/[confirm_no]
      into the confirmation engine. Called from HandleAIActionTag (main
      thread, TThread.Queue context) and tolerant to unknown tags. }
    procedure HandleAICommandTag(const ATag: string);
    {   - Paket 5 - [click: x, y] handler: parses the AI's normalized
      0..1000 target, aims the gaze (LookAtNormalized) and launches the
      human-Bezier cursor glide on a background thread. Main thread part
      of the two-step click pipeline. }
    procedure HandleClickCommand(const AArg: string);
    {   - Paket 5 - background thread body for the cursor glide: moves
      the mouse pointer along a slightly curved quadratic Bezier from the
      current position to (ATargetX/ATargetY) over ~AMoveMs with micro
      jitter and ease-out deceleration, then fires the physical left
      click. Runs OUTSIDE the main thread - SetCursorPos / mouse_event
      are plain WinAPI calls, safe without FMX. }
    procedure RunBezierCursorGlide(ATargetX, ATargetY: Integer; AMoveMs: Integer = 500);
    {   - Paket B - internal event sender (MAIN thread): forwards
      AEventText to the AI client as SendEvent (the '[internal event] '
      turn), gated on AiEnabled AND IsConfigured, and refreshes the senses
      context first so the model sees the CURRENT snapshot. Public because
      Unit1's OnAvatarTouched routes its poke text through this ONE gated
      path (AI off -> the event is simply logged and dropped). }
    procedure SendAiEvent(const AEventText: string; AWake: Boolean = False);
    {   - Paket B - one-time startup greeting (2.5 s after the first
      frame, once per PROCESS - FStartupGreeted latches): asks the AI for
      a short in-character hello with a witty remark on the
      [SYSTEM_SENSES] hardware / uptime / unusual time of day. Public so
      the host could trigger it manually (e.g. a tray entry). }
    procedure SendStartupGreeting;
{$ENDIF}
    {   v0.7 - visible glitch burst: arms the uGlitch shader uniform at
      full strength; horizontal scanline slice jumps, accent-colour /
      brightness strobe and single-particle spikes decay over
      ADurationSec seconds. Pure uniform path - no rebuild, no forming
      restart - and safe from the UI thread (the render thread owns the
      decay, Single writes are assignment-atomic). The sidebar's Glitch
      button routes here. }
    procedure TriggerGlitch(ADurationSec: Single = 0.45);
    {   v0.7 - AI gaze target: parks a normalized screen-area target
      (Clamp -1.0 .. 1.0, mapped 1:1 into look units - unlike [look_*]
      which pre-scales its directions to 2.2 / 1.5 so the gesture reads)
      and holds it for ADurationSec seconds while the render thread's
      FGazeOverrideActive crossfade eases it in / back out. The next AI
      step will route a [look_at:x,y] tag straight into this entry
      point. Callable from the UI thread like the command tags. }
    procedure LookAtNormalized(AX, AY: Single; ADurationSec: Single = 2.5);
    property State: TChaosState read FState;
    {   v0.53 - True while the live GL context is OpenGL ES (Android /
      Linux headless EGL); False on the desktop WGL 4.3 core path. }
    property IsGLES: Boolean read FIsGLES;
    property MouthState: TMouthState read FMouthState write SetMouthState;
    property EyeState: TEyeState read FEyeState write SetEyeState;
    property FaceColor: TAlphaColor read FFaceColor write FFaceColor;
    property EyeColor: TAlphaColor read FEyeColor write FEyeColor;
    property MouthColor: TAlphaColor read FMouthColor write FMouthColor;
    property AccentColor: TAlphaColor read FAccentColor write FAccentColor;
    property MouthOpen: Single read FMouthOpen write FMouthOpen;
    property EyeOpeness: Single read FEyeOpeness write FEyeOpeness;
    { Procedural auto-blink on top of the manual EyeOpeness state; the blink
      factor multiplies FEyeOpeness, so both stay controllable. }
    property AutoBlink: Boolean read FAutoBlink write FAutoBlink default True;
    { Natural blinking (rename of the legacy AutoBlink flag, same
      semantics): False pins the eyes open and skips the blink timer. }
    property NaturalBlinking: Boolean read FAutoBlink write SetNaturalBlinking default True;
    { Touch effects (soft force field / glow / colour fade / ripple in
      the holo shader), default on. Renamed from MouseForceField - the
      toggle now gates all four TChaosTouchEffectStyle variants. }
    property TouchEffectsEnabled: Boolean read FTouchEffectsEnabled write FTouchEffectsEnabled default True;
    { Which touch effect runs while the cursor is over the control. }
    property TouchEffectStyle: TChaosTouchEffectStyle read FTouchEffectStyle write FTouchEffectStyle default tesForcefield;
    { Accent colour of the ColorFade / Glow touch effects. }
    property TouchEffectColor: TAlphaColor read FTouchEffectColor write FTouchEffectColor;
    { Idle breathing drift + micro-saccades while the cursor rests. }
    property IdleLifeMotion: Boolean read FIdleLifeMotion write FIdleLifeMotion default True;
    { Auto-blink timing: blink length in seconds (default 0.38), inside
      the natural 100-400 ms range of human reflex blinking. The pause
      rhythm is fully automatic (see FNextBlinkDelay). }
    property BlinkDuration: Single read FBlinkDuration write SetBlinkDuration;
    property EmotionMode: TEmotionMode read FEmotionMode write SetEmotionMode;
{$IFDEF MSWINDOWS}
    property HighlightActive: Boolean read FHighlightActive write FHighlightActive;
    { Alive-highlighter overlay control: send the entity to a screen point
      or rectangle (it flies there and orbits), or dismiss it with its exit
      animation. The entity itself is drawn by a full-desktop overlay
      control through RenderHighlighterOverlay, tinted with AccentColor. }
    procedure HighlightPoint(AX, AY: Single);
    procedure HighlightRect(const ARect: TRectF);
    procedure DismissHighlight;
    { True while the alive highlighter entity is on (or leaving) the
      desktop: a full-screen overlay control uses this to skip its render
      loop work entirely when there is nothing to draw. }
    function HighlighterBusy: Boolean;
    { Publishes the highlighter's wall model to the full-desktop overlay
      control: bounds mirror the overlay's client size (the whole screen),
      not this avatar control's small rect, so the entity can travel
      across the entire desktop instead of being clipped to the avatar. }
    procedure SetHighlighterBounds(AWidth, AHeight: Single);
    { Advances mouse-follow (cursor already converted into the overlay's
      coordinate frame by the caller), steps the entity's logic and draws
      it onto the overlay canvas. Runs on the overlay's render thread with
      that frame's delta time; call every frame while HighlighterBusy (or
      HighlightFollowMouse) is True. }
    procedure RenderHighlighterOverlay(const ACanvas: ISkCanvas; ADeltaTime: Single; AMouseX, AMouseY: Single; AHasMouse: Boolean);
    { Union of the highlighter entity's current and previous footprint,
      clamped to the screen bounds - lets the overlay host clip its
      canvas so only the ~entity-sized region is rasterized instead of
      the entire desktop. Empty rect while the entity is idle. }
    function HighlighterDirtyRect: TRect;
{$ENDIF}
    property ParticleBudget: Cardinal read FParticleBudget write SetParticleBudget;
    { Live count of particles currently on the GPU (clamped by the budget):
      read-only snapshot for the panel's GPU-stats preset - "three hundred
      fifty thousand GPU particles" demos read the REAL number instead of a
      hard-coded marketing figure. }
    property ParticleCount: Cardinal read FParticleCount;
    { Switchable visual style and live tuning knobs. }
    property HoloStyle: THoloStyle read FHoloStyle write SetHoloStyle;
    { Runtime style switch: snapshots the live look into the outgoing
      style's in-memory slot, switches the shader style and (with
      AApplyAppearance) applies the target style's slot, then persists
      the whole setup to the active head preset INI (never ai.ini).
      OnHoloStyleChanged fires afterwards. }
    procedure SwitchHoloStyle(AStyle: THoloStyle; AApplyAppearance: Boolean = True);
    { Snapshots the live look into the ACTIVE style's in-memory slot and
      persists it (with all sibling slots) to the active head preset INI -
      the panel's Save Style button path. }
    procedure SaveActiveStylePreset;
    { UI hook: fires on the main thread whenever HoloStyle / the active
      style's appearance changed through a runtime switch or a preset
      load. }
    property OnHoloStyleChanged: TNotifyEvent read FOnHoloStyleChanged write FOnHoloStyleChanged;
    property SourceType: TChaosSource read FSourceType;
    property StepFilter: Integer read FStepFilter write SetStepFilter;
    property ParticleSize: Single read FParticleSize write SetParticleSize;
    property GlowIntensity: Single read FGlowIntensity write SetGlowIntensity;
    { Eye brightness (0.1 .. 2.5, default 1.0): multiplies the isEye
      particles' intensity in the holo shader via uEyeBrightness. }
    property EyeBrightness: Single read FEyeBrightness write SetEyeBrightness;
    { Per-style eye size (0.3 .. 3.0, default 1.0): multiplies the isEye
      splat kernels via uEyeSize, so style presets can tune the perceived
      eye size live without touching the shell's particle size. }
    property EyeSize: Single read FEyeSize write SetEyeSize;
    { Per-style eye alpha (0.05 .. 1.0, default 1.0): caps the isEye
      splats' visibility via uEyeAlpha (blink / state fades still apply
      below it), so a preset can soften the eyes for a given style. }
    property EyeAlpha: Single read FEyeAlpha write SetEyeAlpha;
    { Independent eye style (default 0 = follow HoloStyle): 1 = holo glow,
      2 = solid glossy iris with small radius, 3 = cyber scanner ring,
      4 = off / hidden. Uploaded as uEyeStyle every holo frame, so a solid
      or darkmode head can carry cyber-ring or solid-iris eyes. }
    property EyeStyle: Integer read FEyeStyle write SetEyeStyle default 0;
    { Portion of the eye sphere kept visible (0.05 .. 1.00, default 1.00):
      1.00 draws the complete eyeball, smaller values clip away the rear
      part (normal.z below the threshold) in both the holo and the depth
      pass, so the hidden share neither occludes nor glows through. }
    property EyeFrontRatio: Single read FEyeFrontRatio write SetEyeFrontRatio;
    { Speech forcefield mouth height (head-local, -0.25 .. +0.35, default
      0.09): the mouth forcefield centre's Y in the holo shader via
      uSpeechYOffset - tune per .glb model (head vs. bust). }
    property SpeechYOffset: Single read FSpeechYOffset write SetSpeechYOffset;
    {   - lip-slit forcefield tuning: impulse strength (0.0 .. 2.0,
      default 0.45) and lip-slit width (0.08 .. 0.60, default 0.24). Pure
      uniforms - changes take effect on the next frame without any
      rebuild; both persist in the [Face] INI section. }
    property MouthForce: Single read FMouthForce write SetMouthForce;
    property MouthWidth: Single read FMouthWidth write SetMouthWidth;
    property RimLightStrength: Single read FRimLightStrength write SetRimLightStrength;
    property HoloAlpha: Single read FHoloAlpha write SetHoloAlpha;
    property JitterAmount: Single read FJitterAmount write SetJitterAmount;
    { Outer-shell appearance: softness widens the glow-kernel falloff and
      rim power sharpens the rim edge highlight (2.0 reproduces the default
      squared falloff). }
    property Softness: Single read FSoftness write SetSoftness;
    property RimPower: Single read FRimPower write SetRimPower;
    { Inner-core appearance: the brain keeps its own glow, particle size,
      softness and rim power so it never over-glows behind the eyes /
      forehead, whatever the shell's tuning. }
    property InnerGlow: Single read FInnerGlow write SetInnerGlow;
    property InnerParticleSize: Single read FInnerParticleSize write SetInnerParticleSize;
    property InnerSoftness: Single read FInnerSoftness write SetInnerSoftness;
    property InnerRimPower: Single read FInnerRimPower write SetInnerRimPower;
    { Toggles the inner brain-core layer: with a custom inner mesh loaded
      its points form the layer, otherwise every third head particle
      (~33%) becomes a procedural inner core. Off by default for a clean
      shell surface. }
    property InnerCore: Boolean read FInnerCore write SetInnerCore default False;
    { Custom core mesh placement and density. Scale shrinks the loaded
      points around the head centre, OffsetY shifts them vertically so a
      brain sits inside the cranium, Budget caps how many core points are
      emitted. Scale / OffsetY retarget the live core slice instantly
      (UpdateInnerCoreTargets rewrites only TX/TY/TZ + flags the deferred
      SSBO upload - no cloud rebuild, no forming restart; the procedural
      inner layer ignores both knobs, its 0.55 shrink lives in the
      shader), Budget still needs the re-parse rebuild. }
    property InnerCoreScale: Single read FInnerCoreScale write SetInnerCoreScale;
    property InnerCoreOffsetY: Single read FInnerCoreOffsetY write SetInnerCoreOffsetY;
    { 3-axis core placement: the X / Z counterparts of InnerCoreOffsetY
      (clamped -80 .. +80, default 0). All three axes retarget the live
      core slice instantly through UpdateInnerCoreTargets and co-rotate
      with HeadRot* through UpdateRotatedTargets, so the brain can sit
      anywhere inside (or pushed out of) the cranium. }
    property InnerCoreOffsetX: Single read FInnerCoreOffsetX write SetInnerCoreOffsetX;
    property InnerCoreOffsetZ: Single read FInnerCoreOffsetZ write SetInnerCoreOffsetZ;
    property InnerCoreBudget: Cardinal read FInnerCoreBudget write SetInnerCoreBudget;
    { Package D - 3D rotation per mesh, degrees (-180 .. +180, default 0):
      HeadRot* spins the whole outer cloud around the head centre,
      CoreRot* the custom inner core around its placed centre. Sketchfab
      .glb exports that arrive pre-rotated by 90 / 180 degrees get
      straightened with these without re-exporting the model. Changes
      retarget the live SSBO instantly (UpdateRotatedTargets) and
      round-trip through the heads/*.ini presets ([Mesh] section). }
    property HeadRotX: Single read FHeadRotX write SetHeadRotX;
    property HeadRotY: Single read FHeadRotY write SetHeadRotY;
    property HeadRotZ: Single read FHeadRotZ write SetHeadRotZ;
    property CoreRotX: Single read FCoreRotX write SetCoreRotX;
    property CoreRotY: Single read FCoreRotY write SetCoreRotY;
    property CoreRotZ: Single read FCoreRotZ write SetCoreRotZ;
    { Avatar smoothly turns its gaze toward the mouse cursor. }
    property MouseFollow: Boolean read FMouseFollow write SetMouseFollow default False;
    { Neck pivot as a fraction of the mesh Y range (0 = top, 1 = bottom);
      head particles above the pivot rotate toward the cursor, shoulders
      below stay. Auto-set to 0.33 on build, tunable live. }
    property NeckPivotRatio: Single read FNeckPivotRatio write SetNeckPivotRatio;
{$IFDEF MSWINDOWS}
    { Keep the host window above all other top-level windows. }
    property StayOnTop: Boolean read FStayOnTop write SetStayOnTop default False;
    { Let mouse clicks pass through the host window to what is behind. }
    property ClickThrough: Boolean read FClickThrough write SetClickThrough default False;
{$ENDIF}
    { Interactive dragging: the left button moves the avatar inside its
      parent. Enabling temporarily drops click-through so the control
      actually receives mouse input; disabling restores it. }
    property DragMode: Boolean read FDragMode write SetDragMode default False;
    { Live resizing: keeps the default 252 / 236 aspect, anchors the bottom
      centre inside the parent and, for mesh sources, re-fits the particle
      clouds and the offscreen buffer to the new size. }
    procedure SetAvatarSize(AWidth: Single);
{$IFDEF MSWINDOWS}
    { ---- Send to Monitor ------------------------------------------------
      DisplayCount / DisplayInfo enumerate the currently attached
      monitors (list refreshed on every call, hot-plug safe): Index
      0..Count-1, physical pixel Bounds, Primary flag. CurrentDisplayIndex
      returns the index whose bounds contain the host window's centre
      right now, or -1 when it sits on no attached monitor.
      SendToDisplay snaps the host window onto the target monitor's full
      BoundsRect in a per-monitor-DPI-safe order: pure position move
      first (WM_DPICHANGED arrives while the old size is still valid),
      then the exact target width / height, then a geometry refresh +
      repaint so the render buffer and the cursor conversion follow
      immediately. }
    function DisplayCount: Integer;
    function DisplayInfo(AIndex: Integer): TChaosDisplayInfo;
    function CurrentDisplayIndex: Integer;
    procedure SendToDisplay(AIndex: Integer);
{$ENDIF}
    property AutoMeshFile: string read FAutoMeshFile;
    { Per-part include filter. Pass the mesh-name keywords (e.g. ['head','torso','arm_l','leg_l'])
      to load only those parts on the next LoadMeshFile call; pass nil to clear
      the filter and load every surviving part. The controls panel toggles this
      live and reloads the current mesh so the user sees the result immediately. }
    property MeshIncludeNames: TArray<string> read FMeshIncludeNames write FMeshIncludeNames;
    { Names of every mesh/group the most recent mesh load saw - exposed so the
      controls panel can build the per-part checkbox list after a mesh loads
      without having to re-parse the file itself. Returns the same list the
      MeshLoader wrote to FMeshResult.MeshNames. Empty for photo/depth sources. }
    property MeshNames: TArray<string> read FMeshResult.MeshNames;
    { Names of the groups inside the custom inner core mesh, in the order the
      loader wrote them - drives the per-part colour list of the Inner Core
      tab. Empty while no core mesh is loaded. }
    property InnerMeshNames: TArray<string> read FInnerMeshResult.MeshNames;
    { Forces the mesh part with this exact name to carry PARTICLE_FLAG_EYE,
      overriding the automatic eye-name heuristic in BuildMeshTargets. Set to
      '' or '(Auto)' to return to the automatic detection; changes apply on
      the next rebuild of the particle cloud. }
    property CustomEyePartName: string read FCustomEyePartName write FCustomEyePartName;
    { Alive highlighter: when True, the full-desktop overlay converts the
      live cursor position into its own frame every frame and keeps the
      highlighter stalking it, without re-triggering the spawn so the tail
      stays fluid. }
    property HighlightFollowMouse: Boolean read FHighlightFollowMouse write SetHighlightFollowMouse;
    { UI hook for the full-desktop overlay host: fires on the UI thread
      whenever the highlighter is activated (highlight send or follow
      toggle), letting the host un-hide its sleeping control at once. }
    property OnHighlighterWake: TNotifyEvent read FOnHighlighterWake write FOnHighlighterWake;
    {   - UI hook for [open_controls]: fires on the main thread when
      the AI asks for the settings panel; the host form (Unit1) wires
      this to create / show / foreground Form2. }
    property OnOpenControls: TNotifyEvent read FOnOpenControls write FOnOpenControls;
    {   v0.7 - UI hook: fires on the main thread when the despawn
      animation completed (the csFading -> csFinished transition), right
      after the control hid itself. The sidebar's MoveAvatarTo sequences
      Despawn -> move -> Spawn through it, non-blocking. }
    property OnDespawnComplete: TNotifyEvent read FOnDespawnComplete write FOnDespawnComplete;
    { Auto-dim on mouseover: eases the avatar's alpha multiplier toward
      AUTO_DIM_ALPHA while the cursor is over the control's screen rect and
      back to full when it leaves. Works through GetCursorPos, so it also
      fires while the window is click-through (WS_EX_TRANSPARENT). }
    property AutoDimOnHover: Boolean read FAutoDimOnHover write FAutoDimOnHover;
  end;

const
  { Tuned default presets for the eight holo styles - used when a head
    preset INI carries no [StylePreset_x] section, and as the read
    fallbacks so a partially stored section still applies sensible
    values. The colours are $AARRGGBB. }
  STYLE_PRESET_DEFAULTS: TStylePresets = (
    { 0 Hologram: classic cyan / teal hologram look. }
    (
    PrimaryColor: $FF19C8E6;
    AccentColor: $FF00E5FF;
    EyeColor: $FF66F5FF;
    AlertColor: $FFFF4040;
    EyeStyle: 0;
    EyeSize: 1.0;
    EyeAlpha: 1.0;
    EyeFrontRatio: 1.0;
    EyeBrightness: 1.0;
    HoloAlpha: 0.85;
    GlowIntensity: 1.0;
    ParticleSize: 1.0;
    Softness: 0.40;
    RimPower: 2.0;
    BrainMaxParticles: 40000;
    AutoDim: True
  ),
    { 1 Android Circuit: emerald traces on a steel-tinted shell. }
    (
    PrimaryColor: $FF7FA6A0;
    AccentColor: $FF20E070;
    EyeColor: $FF9CFFC0;
    AlertColor: $FFFF6A33;
    EyeStyle: 0;
    EyeSize: 1.0;
    EyeAlpha: 1.0;
    EyeFrontRatio: 1.0;
    EyeBrightness: 1.0;
    HoloAlpha: 0.85;
    GlowIntensity: 1.0;
    ParticleSize: 1.0;
    Softness: 0.40;
    RimPower: 2.0;
    BrainMaxParticles: 40000;
    AutoDim: True
  ),
    { 2 Cyber Matrix: green-on-black code rain look. }
    (
    PrimaryColor: $FF1B5E20;
    AccentColor: $FF39FF14;
    EyeColor: $FFB9FFB9;
    AlertColor: $FFFF4040;
    EyeStyle: 0;
    EyeSize: 1.0;
    EyeAlpha: 1.0;
    EyeFrontRatio: 1.0;
    EyeBrightness: 1.0;
    HoloAlpha: 0.85;
    GlowIntensity: 1.0;
    ParticleSize: 1.0;
    Softness: 0.40;
    RimPower: 2.0;
    BrainMaxParticles: 40000;
    AutoDim: True
  ),
    { 3 Blueprint: drafting-blue shell with white contour ink. }
    (
    PrimaryColor: $FF2B5D8C;
    AccentColor: $FFDDEBF7;
    EyeColor: $FF9FD4F5;
    AlertColor: $FFFF6A33;
    EyeStyle: 0;
    EyeSize: 1.0;
    EyeAlpha: 1.0;
    EyeFrontRatio: 1.0;
    EyeBrightness: 1.0;
    HoloAlpha: 0.85;
    GlowIntensity: 1.0;
    ParticleSize: 1.0;
    Softness: 0.40;
    RimPower: 2.0;
    BrainMaxParticles: 40000;
    AutoDim: True
  ),
    { 4 Solid: warm terracotta sculpture with soft ivory light. }
    (
    PrimaryColor: $FFC9A272;
    AccentColor: $FFEEE4D0;
    EyeColor: $FF8C6A4A;
    AlertColor: $FFB03A2E;
    EyeStyle: 2;
    EyeSize: 1.0;
    EyeAlpha: 1.0;
    EyeFrontRatio: 0.6;
    EyeBrightness: 1.0;
    HoloAlpha: 1.0;
    GlowIntensity: 1.0;
    ParticleSize: 1.2;
    Softness: 0.40;
    RimPower: 2.0;
    BrainMaxParticles: 40000;
    AutoDim: False
  ),
    { 5 Darkmode: obsidian shell, violet accent, sapphire eyes. }
    (
    PrimaryColor: $FF120A1E;
    AccentColor: $FF7A5CFF;
    EyeColor: $FF2F7CFF;
    AlertColor: $FFFF4040;
    EyeStyle: 2;
    EyeSize: 1.1;
    EyeAlpha: 1.0;
    EyeFrontRatio: 0.55;
    EyeBrightness: 1.0;
    HoloAlpha: 1.0;
    GlowIntensity: 0.9;
    ParticleSize: 1.3;
    Softness: 0.40;
    RimPower: 2.0;
    BrainMaxParticles: 40000;
    AutoDim: False
  ),
    { 6 Cartoon: bold comic colours with a bright yellow highlight. }
    (
    PrimaryColor: $FFFFE082;
    AccentColor: $FFEF5350;
    EyeColor: $FF212121;
    AlertColor: $FFE53935;
    EyeStyle: 0;
    EyeSize: 1.2;
    EyeAlpha: 1.0;
    EyeFrontRatio: 1.0;
    EyeBrightness: 1.0;
    HoloAlpha: 1.0;
    GlowIntensity: 1.2;
    ParticleSize: 1.4;
    Softness: 0.40;
    RimPower: 2.0;
    BrainMaxParticles: 40000;
    AutoDim: False
  ),
    { 7 Biomech Scales: bronze / emerald biomech with dark gold contrast. }
    (
    PrimaryColor: $FF8A6A3B;
    AccentColor: $FF2FA36B;
    EyeColor: $FFD9B45B;
    AlertColor: $FFFF4040;
    EyeStyle: 2;
    EyeSize: 1.1;
    EyeAlpha: 1.0;
    EyeFrontRatio: 0.6;
    EyeBrightness: 1.0;
    HoloAlpha: 1.0;
    GlowIntensity: 0.9;
    ParticleSize: 1.3;
    Softness: 0.40;
    RimPower: 2.0;
    BrainMaxParticles: 40000;
    AutoDim: False
  ));

implementation
{ ---- Background voice-init serializer (unit-level, deliberately OUTSIDE
  TSkChaos) ---------------------------------------------------------------
  ActivatePendingVoiceAsync runs the piper ONNX load on a TTask thread while
  the destructor may tear the avatar down at any moment. A class-member
  lock object would be freed under the task's feet (dangling monitor);
  these two globals live for the whole process instead, so Enter/Exit
  pairs always complete on a valid object. VoiceInitShuttingDown is the
  destructor's handshake flag: set under the lock, checked by the task
  right after it acquires the lock. }

var
  VoiceInitLock: TObject = nil;
  VoiceInitShuttingDown: Boolean = False;
{$IFDEF MSWINDOWS}
  {   - MRX UDP state: WSAStartup runs ONCE per process (the first command
    lazily brings the socket layer up), failures latch so a dead WinSock
    never retries on every command. }
  MrxWsaStarted: Boolean = False;
  MrxWsaFailed: Boolean = False;
{$ENDIF}
{$IFNDEF MSWINDOWS}
{==============================================================================
  Headless EGL loader (Android / Linux) - v0.53
  ----------------------------------------------------------------------------
  Mirrors uDataSetGLESFilter.pas: libEGL.so / libGLESv2.so (plus
  libGLESv3.so where a driver ships it) are dlopen'ed once per process and
  ref-counted across TSkChaos instances; the EGL entry points come from
  dlsym, every GLES 3.1 entry point through eglGetProcAddress with a dlsym
  fallback. The render thread owns the resulting Pbuffer context
  exclusively - the FMX UI thread never needs a GL context of its own, so
  the headless context cannot conflict with the platform window surface.
==============================================================================}
type
  TEglGetDisplayFn = function(nativeDisplay: Pointer): Pointer; cdecl;
  TEglInitializeFn = function(dpy: Pointer; major, minor: PInteger): LongBool; cdecl;
  TEglChooseConfigFn = function(dpy: Pointer; const attribs: PInteger; configs: PPointer; configSize: Integer; numConfig: PInteger): LongBool; cdecl;
  TEglCreatePbufferSurfaceFn = function(dpy: Pointer; config: Pointer; const attribs: PInteger): Pointer; cdecl;
  TeGlCreateContextFn = function(dpy: Pointer; config: Pointer; shareContext: Pointer; const attribs: PInteger): Pointer; cdecl;
  TEglMakeCurrentFn = function(dpy: Pointer; draw, read, ctx: Pointer): LongBool; cdecl;
  TEglGetProcAddressFn = function(const procname: PAnsiChar): Pointer; cdecl;
  TEglDestroyContextFn = function(dpy: Pointer; ctx: Pointer): LongBool; cdecl;
  TEglDestroySurfaceFn = function(dpy: Pointer; surface: Pointer): LongBool; cdecl;
  TEglTerminateFn = function(dpy: Pointer): LongBool; cdecl;

var
  GEglLib: THandle = 0;
  GGlesLib: THandle = 0;
  GEglUsers: Integer = 0;
  FnEglGetDisplay: TEglGetDisplayFn;
  FnEglInitialize: TEglInitializeFn;
  FnEglChooseConfig: TEglChooseConfigFn;
  FnEglCreatePbufferSurface: TEglCreatePbufferSurfaceFn;
  FnEglCreateContext: TeGlCreateContextFn;
  FnEglMakeCurrent: TEglMakeCurrentFn;
  FnEglGetProcAddress: TEglGetProcAddressFn;
  FnEglDestroyContext: TEglDestroyContextFn;
  FnEglDestroySurface: TEglDestroySurfaceFn;
  FnEglTerminate: TEglTerminateFn;

{ One entry-point resolver for the whole GLES side: eglGetProcAddress first
  (covers every extension + core function on Android), dlsym on the
  libGLESv2 handle as the fallback (desktop Linux stacks). }
function GLESLoadProc(const AName: AnsiString): Pointer;
begin
  Result := nil;
  if Assigned(FnEglGetProcAddress) then
    Result := FnEglGetProcAddress(PAnsiChar(AName));
  if (Result = nil) and (GGlesLib <> 0) then
    Result := dlsym(GGlesLib, PAnsiChar(AName));
end;

{ dlopen + dlsym the EGL side once per process; ref-counted so several
  avatars (and their teardowns) share one library handle pair. }
procedure EglEnsureLoaded;
begin
  Inc(GEglUsers);
  if GEglLib <> 0 then
    Exit;
  GEglLib := dlopen('libEGL.so', RTLD_NOW or RTLD_GLOBAL);
  if GEglLib = 0 then
    GEglLib := dlopen('libEGL.so.1', RTLD_NOW or RTLD_GLOBAL);
  GGlesLib := dlopen('libGLESv2.so', RTLD_NOW or RTLD_GLOBAL);
  if GGlesLib = 0 then
    GGlesLib := dlopen('libGLESv2.so.2', RTLD_NOW or RTLD_GLOBAL);
  if GGlesLib = 0 then
    GGlesLib := dlopen('libGLESv3.so', RTLD_NOW or RTLD_GLOBAL);
  if (GEglLib = 0) or (GGlesLib = 0) then
    raise Exception.Create('libEGL / libGLESv2 could not be loaded (headless GLES unavailable).');
  @FnEglGetDisplay := dlsym(GEglLib, 'eglGetDisplay');
  @FnEglInitialize := dlsym(GEglLib, 'eglInitialize');
  @FnEglChooseConfig := dlsym(GEglLib, 'eglChooseConfig');
  @FnEglCreatePbufferSurface := dlsym(GEglLib, 'eglCreatePbufferSurface');
  @FnEglCreateContext := dlsym(GEglLib, 'eglCreateContext');
  @FnEglMakeCurrent := dlsym(GEglLib, 'eglMakeCurrent');
  @FnEglGetProcAddress := dlsym(GEglLib, 'eglGetProcAddress');
  @FnEglDestroyContext := dlsym(GEglLib, 'eglDestroyContext');
  @FnEglDestroySurface := dlsym(GEglLib, 'eglDestroySurface');
  @FnEglTerminate := dlsym(GEglLib, 'eglTerminate');
  if not Assigned(FnEglGetProcAddress) then
    raise Exception.Create('eglGetProcAddress missing.');
end;

{ Drop the reference; the LAST user closes the libraries. }
procedure EglRelease;
begin
  if GEglUsers > 0 then
    Dec(GEglUsers);
  if (GEglUsers = 0) and (GEglLib <> 0) then
  begin
    dlclose(GEglLib);
    if GGlesLib <> 0 then
      dlclose(GGlesLib);
    GEglLib := 0;
    GGlesLib := 0;
    FnEglGetDisplay := nil;
    FnEglInitialize := nil;
    FnEglChooseConfig := nil;
    FnEglCreatePbufferSurface := nil;
    FnEglCreateContext := nil;
    FnEglMakeCurrent := nil;
    FnEglGetProcAddress := nil;
    FnEglDestroyContext := nil;
    FnEglDestroySurface := nil;
    FnEglTerminate := nil;
  end;
end;

{ RGBA -> BGRA in-place swap (one 32-bit mask pass): the GLES readback
  arrives as GL_RGBA (ES has no guaranteed BGRA pack format), while the
  cached Skia image wraps a BGRA8888 pixmap on every platform. }
procedure SwizzleRGBAToBGRA(APixels: Pointer; AByteCount: NativeInt);
var
  W: PLongWord;
  V: LongWord;
begin
  if (APixels = nil) or (AByteCount < 4) then
    Exit;
  W := PLongWord(APixels);
  while AByteCount >= 4 do
  begin
    V := W^;
    W^ := (V and $FF00FF00) or ((V and $000000FF) shl 16) or ((V and $00FF0000) shr 16);
    Inc(W);
    Dec(AByteCount, 4);
  end;
end;
{$ENDIF}


{$IFDEF MSWINDOWS}
function SendMrxUdpCommand(const ACmd: string): Boolean;
var
  WsaData: TWSAData;
  Sock: TSocket;
  AddrLocal, AddrBcast: TSockAddrIn;
  BufA: AnsiString;
  NLocal: Integer;
  { setsockopt needs a typed option buffer: Winapi.WinSock2 declares the
    optval parameter as var Integer-compatible pointer, so a literal '1'
    string (old WinShoe idiom) fails dcc64's type check (E2008). Passing
    the address of a real Integer with SizeOf is the form the modern
    translation compiles cleanly. }
  OptVal: Integer;
begin
  { Zero-dependency UDP send: one datagram with the exact protocol string
    to loopback first (same-PC player), then to the 192.168.0.255 broadcast
    (player on another home-network box). Fresh socket per call, SO_BROADCAST
    for the second datagram, no bind anywhere - the MRX player owns port 1777
    inbound on its side, this helper is a pure sender and can therefore run
    alongside the player on the SAME machine. Errors on the broadcast leg
    (networks blocking 255-addresses) do not fail the call when loopback
    went out. }
  Result := False;
  if Trim(ACmd) = '' then
    Exit;
  if MrxWsaFailed then
    Exit;
  if not MrxWsaStarted then
  begin
    FillChar(WsaData, SizeOf(WsaData), 0);
    if WSAStartup($0202, WsaData) <> 0 then
    begin
      MrxWsaFailed := True;
      Exit;
    end;
    MrxWsaStarted := True;
  end;
  { Ansi buffer: the protocol is plain ASCII commands ('MRPLAY', ...),
    a WideChar sendto would double the bytes. }
  BufA := AnsiString(ACmd);
  Sock := socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
  if Sock = INVALID_SOCKET then
    Exit;
  try
    FillChar(AddrLocal, SizeOf(AddrLocal), 0);
    AddrLocal.sin_family := AF_INET;
    AddrLocal.sin_port := htons(MRX_UDP_PORT);
    AddrLocal.sin_addr.S_addr := inet_addr(MRX_UDP_HOST_LOCAL);
    NLocal := sendto(Sock, BufA[1], Length(BufA), 0, PSockAddr(@AddrLocal), SizeOf(AddrLocal));
    Result := (NLocal = Length(BufA));
    { Broadcast leg: enable it on this socket, aim at 192.168.0.255. A
      refused / unroutable broadcast (different subnet) is logged as a
      soft miss - the loopback datagram already did the same-PC job. }
    try
      AddrBcast := AddrLocal;
      AddrBcast.sin_addr.S_addr := inet_addr(MRX_UDP_HOST_BROADCAST);
      OptVal := 1;
      if setsockopt(Sock, SOL_SOCKET, SO_BROADCAST, PAnsiChar(@OptVal), SizeOf(OptVal)) = 0 then
        sendto(Sock, BufA[1], Length(BufA), 0, PSockAddr(@AddrBcast), SizeOf(AddrBcast));
    except
      { setsockopt / sendto are plain integer returns and never raise; this
        net only guards a hypothetical WinSock translation quirk. }
    end;
  finally
    closesocket(Sock);
  end;
end;
{$ENDIF}

function MrxCommandFromText(const AText: string): string;
var
  Low: string;
  { Extracts the trailing 0..100 integer after AVolumeWord ('lautstärke 40'
  / 'volume 65'); '' when the word is missing or the number is invalid. }

  function VolumeAfter(const AVolumeWord: string): string;
  var
    P: Integer;
    NumTxt: string;
    Val: Integer;
  begin
    Result := '';
    P := Pos(AVolumeWord, Low);
    if P = 0 then
      Exit;
    NumTxt := Trim(Copy(Low, P + Length(AVolumeWord), MaxInt));
    if (NumTxt = '') or (not TryStrToInt(NumTxt, Val)) then
      Exit;
    if (Val < 0) or (Val > 100) then
      Exit;
    Result := 'MRSETVOL' + IntToStr(Val);
  end;
  { Extracts the search term after ASearchWord ('suche', 'search', 'finde',
  'find') -> 'MRSEARCH<term>'; '' when nothing follows the word. }

  function SearchAfter(const ASearchWord: string): string;
  var
    P: Integer;
    Term: string;
  begin
    Result := '';
    P := Pos(ASearchWord, Low);
    if P = 0 then
      Exit;
    Term := Trim(Copy(Low, P + Length(ASearchWord), MaxInt));
    if Term = '' then
      Exit;
    Result := 'MRSEARCH' + Term;
  end;

begin
  { Direct German / English voice & chat triggers. The trigger word 'mrx'
  (or 'mrx player') must appear; the mapped command follows it (or precedes
  it - 'spiel was auf mrx' style also matches because every probe is a plain
  substring test on the lower-cased text, exactly like the webcam phrase
  detector). Returns the EXACT protocol command, '' when no trigger hit. }
  Result := '';
  Low := LowerCase(Trim(AText));
  if Pos('mrx', Low) = 0 then
    Exit;
  { Transport / playback verbs. }
  if Pos('play', Low) > 0 then
    Exit('MRPLAY');
  if Pos('stop', Low) > 0 then
    Exit('MRSTOP');
  if (Pos('back', Low) > 0) or (Pos('zuruck', Low) > 0) or (Pos('rück', Low) > 0) then
    Exit('MRBACKWARD');
  if (Pos('forward', Low) > 0) or (Pos('vor', Low) > 0) or (Pos('vorwärts', Low) > 0) then
    Exit('MRFORWARD');
  if (Pos('fullscreen', Low) > 0) or (Pos('vollbild', Low) > 0) or (Pos('vollbildschirm', Low) > 0) then
    Exit('MRFULLSCREEN');
  { Volume first needs the number parse, then falls through to nothing when
    the word is there but the value is malformed. }
  Result := VolumeAfter('lautstärke');
  if Result = '' then
    Result := VolumeAfter('volume');
  if Result <> '' then
    Exit;
  { Search: German 'suche <titel>' / English 'search <term>' / 'finde'. }
  Result := SearchAfter('suche ');
  if Result = '' then
    Result := SearchAfter('search ');
  if Result = '' then
    Result := SearchAfter('finde ');
  if Result = '' then
    Result := SearchAfter('find ');
end;
{$IFDEF MSWINDOWS}
{ ----   - SHGetKnownFolderPath import ------------------------------------
  Shell32 exports it since Vista, but the older Winapi.ShellAPI translation
  units do not declare it (the newer ones gate the declaration behind
  Winapi.ShlObj, which this unit deliberately does not pull in). Declaring
  the external here (stdcall, Shell32.dll, unicode entry point) is safe on
  every supported Windows and avoids the unit dependency. CoTaskMemFree
  (Winapi.Ole2 / Winapi.ActiveX) is likewise declared locally to free the
  PWSTR the shell allocates - SHGetKnownFolderPath's contract demands it
  on BOTH the success and the failure path. }

function SHGetKnownFolderPath(const rfid: TGUID; dwFlags: DWORD; hToken: THandle; out ppszPath: PWideChar): HResult; stdcall; external 'Shell32.dll' name 'SHGetKnownFolderPath';

procedure CoTaskMemFree(pv: Pointer); stdcall; external 'Ole32.dll' name 'CoTaskMemFree';
{$ENDIF}

const
  { PARTICLE_SRC: per-particle update + single-pixel premultiplied splat.
    Each invocation advances one particle (spring toward target, gravity
    fall while despawning) and splats a core+glow kernel into uOutput.
    Compositing keeps rgb <= a so the transparent desktop window never
    floods alpha.
    State machine mirrors the CPU build-up:
      uState=0 Forming:  particle visible only when tgt.y <= uBuildScanY.
      uState=1 Active:   hover drift around target.
      uState=2 Fading:   despawn scanline triggers gravity-fall.
      uState=3 Finished: dispatch returns immediately - overlay stays empty. }
  PARTICLE_SRC: AnsiString =
    // GLSL 4.30 compute shader - one work item per particle.
    '#version 430 core'#10 + 'layout(local_size_x = 256) in;'#10 +
    // Particle pool in a std430 SSBO; uOutput is the RGBA8 splat target.
    'struct Particle {'#10 +
    '  float px, py, pz;'#10 +
    '  float vx, vy, vz;'#10 +
    '  float tx, ty, tz;'#10 +
    '  uint  color;'#10 +
    '  uint  flags;'#10 +
    '  uint  pad0, pad1;'#10 +
    '  uint  colPacked;'#10 +
    '  uint  pad2, pad3;'#10 +
    '};'#10 +
    'layout(std430, binding = 0) buffer SSBO { Particle P[]; };'#10 +
    {$IFDEF MSWINDOWS}
    'layout(rgba8, binding = 0) coherent uniform image2D uOutput;'#10 +
    {$ELSE}
    'layout(rgba8, binding = 0) readonly  uniform highp image2D uInput;'#10 +
    'layout(rgba8, binding = 1) writeonly uniform highp image2D uOutput;'#10 +
    {$ENDIF}
    ''#10 +

    // CPU uniforms: timing, resolution, state machine, look/pivot, palette.
    'uniform float uDeltaTime;'#10 + 'uniform float uTime;'#10 + 'uniform vec2  uResolution;'#10 + 'uniform uint  uParticleCount;'#10 + 'uniform float uBuildScanY;'#10 + 'uniform float uDespawnScanY;'#10 + 'uniform int   uState;'#10 + 'uniform float uChaosLevel;'#10 + 'uniform float uMouthOpen;'#10 + 'uniform float uEyeOpeness;'#10 + 'uniform float uLookX;'#10 + 'uniform float uLookY;'#10 + 'uniform float uPivotY;'#10 + 'uniform int   uEmotionMode;'#10 + 'uniform vec4  uFaceColor;'#10 + 'uniform vec4  uEyeColor;'#10 + 'uniform vec4  uMouthColor;'#10 + 'uniform vec4  uAccentColor;'#10 +
    // uTrigY/uTrigX: cos/sin of the neck-pivot rotation at the smoothstep
    // weight endpoints (head w=1, shoulders w=0) - precomputed on the CPU so
    // project3D costs zero trig per particle.
    'uniform vec4  uTrigY;'#10 + 'uniform vec4  uTrigX;'#10 + ''#10 +
    // project3D - rotate the head around the neck pivot (uPivotY) toward the
    // cursor with mild perspective; smoothstep fades rotation below the pivot
    // so the shoulders stay still.
    'vec2 project3D(vec3 p) {'#10 + '  float pivotY = uPivotY;'#10 + '  float w = (uPivotY <= -9000.0) ? 1.0 : (1.0 - smoothstep(pivotY - 14.0, pivotY + 18.0, p.y));'#10 + '  if (uPivotY <= -9000.0) pivotY = 0.0;'#10 + '  float cy = mix(uTrigY.z, uTrigY.x, w);'#10 + '  float sy = mix(uTrigY.w, uTrigY.y, w);'#10 + '  float cx = mix(1.0, uTrigX.x, w);'#10 + '  float sx = mix(0.0, uTrigX.y, w);'#10 + '  float py = p.y - pivotY;'#10 + '  float x1 = p.x * cy - p.z * sy;'#10 + '  float z1 = p.x * sy + p.z * cy;'#10 + '  float y1 = py * cx - z1 * sx;'#10 + '  float z2 = py * sx + z1 * cx;'#10 + '  float persp = 1.0 + (z2 * 0.0022);'#10 + '  return vec2(x1 * persp, (y1 + pivotY) * persp + 15.0);'#10 + '}'#10 + ''#10 +
    // toScreenFloat - offset projected coords to pixel space (viewport-center origin).
    'vec2 toScreenFloat(vec2 p2) {'#10 + '  return vec2(p2.x + uResolution.x * 0.5,'#10 + '              p2.y + uResolution.y * 0.5);'#10 + '}'#10 + ''#10 +
    // rand - cheap deterministic hash for per-particle randomness.
    'float rand(float s) {'#10 + '  return fract(sin(s * 12.9898) * 43758.5453);'#10 + '}'#10 + ''#10 +
    // main - one particle per invocation.
    'void main() {'#10 +
    // csFinished: overlay stays empty, bail before any work.
    '  if (uState == 3) return;'#10 + '  uint idx = gl_GlobalInvocationID.y * (gl_NumWorkGroups.x * 256u) + gl_GlobalInvocationID.x;'#10 + '  if (idx >= uParticleCount) return;'#10 + '  float dt = clamp(uDeltaTime, 0.0, 0.033);'#10 + '  uint flags = P[idx].flags;'#10 + '  vec3 pos = vec3(P[idx].px, P[idx].py, P[idx].pz);'#10 + '  vec3 vel = vec3(P[idx].vx, P[idx].vy, P[idx].vz);'#10 + '  vec3 tgt = vec3(P[idx].tx, P[idx].ty, P[idx].tz);'#10 + '  bool visible = true;'#10 + '  bool falling = false;'#10 +
    // State machine: 0 = forming (reveal up to build scanline),
    // 2 = fading (drop below despawn scanline).
    '  if (uState == 0) {'#10 + '    if (tgt.y > uBuildScanY) visible = false;'#10 + '  } else if (uState == 2) {'#10 + '    if (pos.y <= uDespawnScanY) {'#10 + '      if (vel.y < 1.0) vel.y = 240.0 + 140.0 * rand(float(idx));'#10 + '      falling = true;'#10 + '    }'#10 + '  }'#10 +
    // Falling: gravity carries the particle down and out of the viewport.
    '  if (falling) {'#10 + '    vel.y += 700.0 * dt;'#10 + '    pos += vel * dt;'#10 +
    // Otherwise spring toward target; add hover drift while active.
    '  } else if (visible) {'#10 + '    vec3 d = tgt - pos;'#10 + '    float stiff = 220.0;'#10 + '    float damp = 18.0;'#10 + '    vel += (d * stiff - vel * damp) * dt;'#10 + '    pos += vel * dt;'#10 + '    if (uState == 1) {'#10 + '      vec3 hover = vec3(sin(uTime * 1.3 + float(idx) * 0.37),'#10 + '                        cos(uTime * 1.1 + float(idx) * 0.53), 0.0) * 0.4;'#10 + '      pos += hover * dt;'#10 + '    }'#10 + '  }'#10 +
    // Write back position and velocity.
    '  P[idx].px = pos.x; P[idx].py = pos.y; P[idx].pz = pos.z;'#10 + '  P[idx].vx = vel.x; P[idx].vy = vel.y; P[idx].vz = vel.z;'#10 + '  if (!visible) return;'#10 + ''#10 + '  // Thin out eye and mouth rings so individual light points emerge'#10 + '  if ((flags == 2u || flags == 3u || flags == 4u) && ((idx % 2u) != 0u)) return;'#10 + ''#10 + '  vec2 p2 = project3D(pos);'#10 + '  vec2 center = toScreenFloat(p2);'#10 + '  ivec2 basePx = ivec2(round(center));'#10 + '  int resX = int(uResolution.x);'#10 + '  int resY = int(uResolution.y);'#10 + '  if (basePx.x < -5 || basePx.x >= resX + 5 ||'#10 + '      basePx.y < -5 || basePx.y >= resY + 5) return;'#10 + ''#10 +
    // Depth and radial fade drive particle size and brightness.
    '  float rawDepth = clamp(pos.z / 110.0, 0.0, 1.0);'#10 + '  float depth = rawDepth * rawDepth;'#10 + '  float radialFade = clamp(1.0 - length(pos.xy) * 0.0045, 0.35, 1.0);'#10 + ''#10 + '  vec4 col;'#10 + '  float typeBoost = 1.0;'#10 + '  float coreRadius = mix(0.75, 1.35, depth);'#10 + '  float glowRadius = mix(2.2, 3.8, depth);'#10 + ''#10 +
    // Per-type color and glow sizing: eyes and mouth smaller and brighter than face.
    '  if (flags == 2u || flags == 3u) {'#10 + '    col = uEyeColor;'#10 + '    typeBoost = 0.90;'#10 + '    depth = 0.78;'#10 + '    coreRadius = 0.95;'#10 + '    glowRadius = 2.8;'#10 + '  } else if (flags == 4u) {'#10 + '    col = uMouthColor;'#10 + '    typeBoost = 0.90;'#10 + '    depth = 0.75;'#10 + '    coreRadius = 0.90;'#10 + '    glowRadius = 2.6;'#10 + '  } else {'#10 + '    col = uFaceColor;'#10 + '    typeBoost = 1.0;'#10 + '  }'#10 + ''#10 +
    // Flicker and base intensity; fade out smoothly while falling so nothing is cut off.
    '  float flick = 0.90 + 0.10 * sin(uTime * 14.0 + float(idx) * 1.31);'#10 + '  float baseIntensity = mix(0.14, 1.05, depth) * radialFade * flick * typeBoost;'#10 + '  if (falling) baseIntensity *= clamp(1.0 - (pos.y - 60.0) / 90.0, 0.0, 1.0);'#10 + ''#10 +
    // Splat a core+glow kernel into uOutput with premultiplied-alpha compositing.
    '  float coreR2 = coreRadius * coreRadius;'#10 + '  float glowR2 = glowRadius * glowRadius;'#10 + '  float glowDenom = glowR2 * 0.4;'#10 + '  for (int dy = -4; dy <= 4; ++dy) {'#10 + '    for (int dx = -4; dx <= 4; ++dx) {'#10 + '      ivec2 px = basePx + ivec2(dx, dy);'#10 + '      if (px.x < 0 || px.x >= resX || px.y < 0 || px.y >= resY) continue;'#10 + '      vec2 d2v = vec2(px) + 0.5 - center;'#10 + '      float dist2 = dot(d2v, d2v);'#10 + '      if (dist2 > glowR2) continue;'#10 +
    '      float core = exp(-dist2 / coreR2);'#10 + '      float glow = exp(-dist2 / glowDenom) * 0.35;'#10 + '      float a = clamp((core + glow) * baseIntensity, 0.0, 1.0);'#10 + '      if (a <= 0.004) continue;'#10 + '      // Strict premultiplied alpha (rgb <= a) for clean desktop transparency'#10 + '      vec4 src = vec4(col.rgb * a, a);'#10 +
    {$IFDEF MSWINDOWS}
    '      vec4 dst = imageLoad(uOutput, px);'#10 +
    {$ELSE}
    '      vec4 dst = imageLoad(uInput, px);'#10 +
    {$ENDIF}
    '      float outA = clamp(max(dst.a, src.a) + min(dst.a, src.a) * 0.25, 0.0, 1.0);'#10 + '      vec3 outRGB = clamp(max(dst.rgb, src.rgb) + min(dst.rgb, src.rgb) * 0.25, 0.0, outA);'#10 + '      imageStore(uOutput, px, vec4(outRGB, outA));'#10 + '    }'#10 + '  }'#10 + '}';
  CLEAR_SRC: AnsiString =
    // CLEAR_SRC - zero out uOutput (one 16x16 tile per invocation).
    '#version 430 core'#10 + 'layout(local_size_x = 16, local_size_y = 16) in;'#10 + 'layout(rgba8, binding = 0) writeonly uniform image2D uOutput;'#10 + 'uniform vec2 uResolution;'#10 + 'void main() {'#10 + '  ivec2 px = ivec2(gl_GlobalInvocationID.xy);'#10 + '  if (px.x >= int(uResolution.x) || px.y >= int(uResolution.y)) return;'#10 + '  imageStore(uOutput, px, vec4(0.0));'#10 + '}';

  //---------------------------------

  HOLO_DEPTH_SRC: AnsiString = '#version 430 core'#10 + 'layout(local_size_x = 256) in;'#10 + 'struct Particle {'#10 + '  float px, py, pz;'#10 + '  float vx, vy, vz;'#10 + '  float tx, ty, tz;'#10 + '  uint  color;'#10 + '  uint  flags;'#10 + '  uint  pad0, pad1;'#10 + '  uint  colPacked;'#10 + '  uint  pad2, pad3;'#10 + '};'#10 + 'layout(std430, binding = 0) readonly buffer SSBO { Particle P[]; };'#10 + 'layout(std430, binding = 4) buffer DepthBuf { uint uDepth[]; };'#10 + 'uniform vec2  uResolution;'#10
    + 'uniform uint  uParticleCount;'#10 + 'uniform int   uState;'#10 + 'uniform float uBuildScanY;'#10 + 'uniform float uPivotY;'#10 + 'uniform int   uHoloStyle;'#10 + 'uniform int   uEyeStyle;'#10 + 'uniform float uEyeFrontRatio;'#10 + 'uniform vec4  uTrigY;'#10 + 'uniform vec4  uTrigX;'#10 +
    // decodeNormal - unpack two 16-bit normal components stored in the pad
    // words; needed here for the eye-sphere clip (front-facing test).
    'vec3 decodeNormal(uint pad0, uint pad1) {'#10 + '  float nx = float(pad0 & 0xFFFFu) / 65535.0 * 2.0 - 1.0;'#10 + '  float ny = float(pad0 >> 16u) / 65535.0 * 2.0 - 1.0;'#10 + '  float nz = float(pad1 & 0xFFFFu) / 65535.0 * 2.0 - 1.0;'#10 + '  vec3 n = vec3(nx, ny, nz);'#10 + '  if (dot(n, n) < 0.0001) return vec3(0.0, 0.0, 1.0);'#10 + '  return normalize(n);'#10 + '}'#10 + 'vec2 project3DDepth(vec3 p, out float outViewZ) {'#10 + '  float pivotY = uPivotY;'#10 +
    '  float w = (uPivotY <= -9000.0) ? 1.0 : (1.0 - smoothstep(pivotY - 14.0, pivotY + 18.0, p.y));'#10 + '  if (uPivotY <= -9000.0) pivotY = 0.0;'#10 + '  float cy = mix(uTrigY.z, uTrigY.x, w);'#10 + '  float sy = mix(uTrigY.w, uTrigY.y, w);'#10 + '  float cx = mix(1.0, uTrigX.x, w);'#10 + '  float sx = mix(0.0, uTrigX.y, w);'#10 + '  float py = p.y - pivotY;'#10 + '  float x1 = p.x * cy - p.z * sy;'#10 + '  float z1 = p.x * sy + p.z * cy;'#10 + '  float y1 = py * cx - z1 * sx;'#10 +
    '  float z2 = py * sx + z1 * cx;'#10 + '  outViewZ = -z2;'#10 + '  float persp = 1.0 + (z2 * 0.0022);'#10 + '  return vec2(x1 * persp, (y1 + pivotY) * persp + 15.0);'#10 + '}'#10 + 'void main() {'#10 + '  if (uState == 3) return;'#10 + '  if (uHoloStyle != 4 && uHoloStyle != 5 && uHoloStyle != 6 && uHoloStyle != 7) return;'#10 + '  uint idx = gl_GlobalInvocationID.y * (gl_NumWorkGroups.x * 256u) + gl_GlobalInvocationID.x;'#10 + '  if (idx >= uParticleCount) return;'#10 + '  uint flags = P[idx].flags;'#10 + '  bool innerCore = (flags & 0x100u) != 0u;'#10 + '  bool isEye = (flags & 0x200u) != 0u;'#10 + '  bool isAttachment = (flags & 0x400u) != 0u;'#10  +
    // Hidden eyes (uEyeStyle 4) must not write their depth either - the
    // frontmost-Z buffer would keep stale occluder values that punch
    // holes into the visible skin once the eye splats are gone.
    '  if (isEye && uEyeStyle == 4) return;'#10 +
    // Eye-sphere clip: uEyeFrontRatio shrinks the visible share of each
    // eyeball; rear particles (normal.z below the mixed cutoff) must not
    // write depth either, or they would occlude skin the holo pass draws.
    '  if (isEye) {'#10 + '    float minFrontZ = mix(1.0, -1.0, clamp(uEyeFrontRatio, 0.05, 1.0));'#10 + '    if (decodeNormal(P[idx].pad0, P[idx].pad1).z < minFrontZ) return;'#10 + '  }'#10 + '  if (innerCore && (uHoloStyle == 4 || uHoloStyle == 5 || uHoloStyle == 6)) return;'#10 +
'  if (innerCore) return;'#10 + '  vec3 pos = vec3(P[idx].px, P[idx].py, P[idx].pz);'#10 + '  vec3 tgt = vec3(P[idx].tx, P[idx].ty, P[idx].tz);'#10 + '  if (uState == 0 && tgt.y > uBuildScanY) return;'#10 + '  float viewZ = 0.0;'#10 + '  vec2 p2 = project3DDepth(pos, viewZ);'#10 + '  vec2 center = vec2(p2.x + uResolution.x * 0.5, p2.y + uResolution.y * 0.5);'#10 + '  int resX = int(uResolution.x);'#10 + '  int resY = int(uResolution.y);'#10 + '  ivec2 basePx = ivec2(round(center));'#10 + '  if (basePx.x < -8 || basePx.x >= resX + 8 || basePx.y < -8 || basePx.y >= resY + 8) return;'#10 + '  uint depthU32 = uint(clamp((viewZ + 2000.0) * 256.0, 0.0, 4294967000.0));'#10 +
    // Biomech scales: a deterministic index-based layer step on the depth key
    // makes overlapping discs resolve shingle-like (front layer wins).
  '  if (uHoloStyle == 7 && !isEye) {'#10 + '    uint scaleLayer = (idx * 7u) % 3u;'#10 + '    depthU32 += scaleLayer * 22u;'#10 + '  }'#10 + '  if (isEye) {'#10 + '    depthU32 += 80u;'#10 + '    for (int dy = -1; dy <= 1; ++dy) {'#10 + '      for (int dx = -1; dx <= 1; ++dx) {'#10 + '        ivec2 px = basePx + ivec2(dx, dy);'#10 + '        if (px.x >= 0 && px.x < resX && px.y >= 0 && px.y < resY) {'#10 + '          atomicMin(uDepth[px.y * resX + px.x], depthU32);'#10 + '        }'#10 + '      }'#10 + '    }'#10 + '  } else {'#10 + '    for (int dy = -3; dy <= 3; ++dy) {'#10 + '      for (int dx = -3; dx <= 3; ++dx) {'#10 + '        if (dx * dx + dy * dy > 10) continue;'#10 +
'        ivec2 px = basePx + ivec2(dx, dy);'#10 + '        if (px.x >= 0 && px.x < resX && px.y >= 0 && px.y < resY) {'#10 + '          atomicMin(uDepth[px.y * resX + px.x], depthU32);'#10 + '        }'#10 + '      }'#10 + '    }'#10 + '  }'#10 +
'}';
  HOLO_PARTICLE_SRC: AnsiString =
    // GLSL 4.30 compute shader - holo-style renderer, one work item per particle.
    '#version 430 core'#10 + 'layout(local_size_x = 256) in;'#10 +
    // Particle pool in a std430 SSBO; uDepth holds Pass 1 frontmost Z; uOutput is the RGBA8 splat target.
    'struct Particle {'#10 + '  float px, py, pz;'#10 + '  float vx, vy, vz;'#10 + '  float tx, ty, tz;'#10 + '  uint  color;'#10 + '  uint  flags;'#10 + '  uint  pad0, pad1;'#10 + '  uint  colPacked;'#10 + '  uint  pad2, pad3;'#10 + '};'#10 + 'layout(std430, binding = 0) buffer SSBO { Particle P[]; };'#10 + 'layout(std430, binding = 4) buffer DepthBuf { uint uDepth[]; };'#10 +
    {$IFDEF MSWINDOWS}
    'layout(rgba8, binding = 0) coherent uniform image2D uOutput;'#10 +
    {$ELSE}
    'layout(rgba8, binding = 0) readonly  uniform highp image2D uInput;'#10 +
    'layout(rgba8, binding = 1) writeonly uniform highp image2D uOutput;'#10 +
    {$ENDIF}
    ''#10 +

    // CPU uniforms: timing, resolution, state machine, look/pivot, style, palette.
    'uniform float uDeltaTime;'#10 + 'uniform float uTime;'#10 + 'uniform vec2  uResolution;'#10 + 'uniform uint  uParticleCount;'#10 + 'uniform int   uState;'#10 + 'uniform float uBuildScanY;'#10 + 'uniform float uDespawnScanY;'#10 + 'uniform float uLookX;'#10 + 'uniform float uLookY;'#10 + 'uniform float uPivotY;'#10 + 'uniform int   uHoloStyle;'#10 + 'uniform float uParticleSize;'#10 + 'uniform float uGlowIntensity;'#10 + 'uniform float uRimLightStrength;'#10 + 'uniform float uAlpha;'#10 + 'uniform float uJitter;'#10 + 'uniform int   uEyeStyle;'#10 + 'uniform float uEyeFrontRatio;'#10 +
    // Glitch burst strength (0 = off, 1 = full): while it decays
    // the shader tears the cloud into horizontal scanline bands that jump
    // sideways, rides an accent-colour / brightness strobe and spikes
    // random particles; at 0 the gate below costs nothing.
    'uniform float uGlitch;'#10 + 'uniform vec4  uFaceColor;'#10 + 'uniform vec4  uAccentColor;'#10 +
    // Eye tint for the holo program (eye particles blend toward it).
    'uniform vec4  uEyeColor;'#10 +
    // Touch force field: uMouseLocal is the cursor in buffer coordinates,
    // (-9999, -9999) while it is outside the control so the radius test
    // below never fires; uMouseVel is its smoothed velocity in buffer
    // pixels per second, driving the carry-along swirl.
    'uniform vec2  uMouseLocal;'#10 + 'uniform vec2  uMouseVel;'#10 +
    // Touch effect selection + accent colour: uTouchEffectStyle picks the
    // variant applied inside the cursor's smoothstep influence radius
    // (0 = Forcefield, 1 = Glow, 2 = ColorFade, 3 = Ripple);
    // uTouchEffectColor is the ColorFade blend target / Glow tint.
    'uniform int   uTouchEffectStyle;'#10 + 'uniform vec3  uTouchEffectColor;'#10 + ''#10 +
    // uTrigY/uTrigX: cos/sin of the neck-pivot rotation at the smoothstep
    // weight endpoints (head w=1, shoulders w=0) - precomputed on the CPU so
    // project3D costs zero trig per particle.
    'uniform vec4  uTrigY;'#10 + 'uniform vec4  uTrigX;'#10 + ''#10 +
    // Facial animation: uMouthOpen drives the jaw deformation and
    // uEyeOpeness the eye dim-blink, both evaluated in the head-local
    // coordinate frame (center + size, .w unused). uCustomInnerMesh is 1
    // while a custom inner-core mesh is loaded - its points already carry
    // the exact scale / offset placement, so only the procedural fallback
    // layer shrinks toward the head centre.
    'uniform float uMouthOpen;'#10 + 'uniform float uEyeOpeness;'#10 + 'uniform vec4  uHeadCenter;'#10 + 'uniform vec4  uHeadSize;'#10 + 'uniform int   uCustomInnerMesh;'#10 +
    // uEyeBrightness scales the eye particles' intensity after the blink
    // dim (0.1 .. 2.5, default 1.0), so the eyes can glow independent of
    // the shell / core look. uEyeSize scales the eye splat kernels
    // (0.3 .. 3.0, default 1.0) so a per-style preset can tune the
    // perceived eye size without a rebuild.
    'uniform float uEyeBrightness;'#10 + 'uniform float uEyeSize;'#10 + 'uniform float uEyeAlpha;'#10 +
    // uSpeechYOffset moves the speech forcefield's mouth centre up / down
    // in head-local Y (-0.25 .. +0.35, default 0.09) - per-model fit for
    // full head vs. bust .glb meshes. uEmotionMode mirrors the particle
    // shader's emotion id so the mouth corners can smile / tighten / skew.
    'uniform float uSpeechYOffset;'#10 + 'uniform int   uEmotionMode;'#10 +
    // Subtile mood accents: while a mood is active the CPU eases
    // uMoodTintStrength up to ~0.55 for about four seconds and back to 0.
    // The tint touches ONLY the eyes (isEye), the mouth-slit speech wave
    // and the rim light - uFaceColor and every style branch stay exactly
    // as they were, so the preset colours remain calm.
    'uniform vec3  uMoodAccentTint;'#10 + 'uniform float uMoodTintStrength;'#10 + ''#10 +
    // Lip-slit forcefield tuning pair: uMouthForce (0.0 .. 2.0,
    // default 0.45) scales the vertical lip impulse (and, capped at 1.0,
    // the return-spring softening); uMouthWidth (0.08 .. 0.60, default
    // 0.24) is the lip slit's horizontal extent - the mDiff X term divides
    // 0.06 by it, so a smaller value narrows the mouth (steeper X
    // falloff), a larger one widens the lip slit.
    'uniform float uMouthForce;'#10 + 'uniform float uMouthWidth;'#10 + ''#10 +
    // Appearance uniforms: uSoftness widens the glow-kernel falloff and
    // uRimPower sharpens the rim edge highlight for the outer shell;
    // uInnerAppearance packs the inner-core counterparts (x glow, y size,
    // z softness, w rim power) so the brain keeps its own look.
    'uniform float uSoftness;'#10 + 'uniform float uRimPower;'#10 + 'uniform vec4  uInnerAppearance;'#10 + ''#10 +
    // project3D - rotate the head around the neck pivot (uPivotY) toward the
    // cursor with mild perspective; smoothstep fades rotation below the pivot.
    'vec2 project3D(vec3 p) {'#10 + '  float pivotY = uPivotY;'#10 + '  float w = (uPivotY <= -9000.0) ? 1.0 : (1.0 - smoothstep(pivotY - 14.0, pivotY + 18.0, p.y));'#10 + '  if (uPivotY <= -9000.0) pivotY = 0.0;'#10 + '  float cy = mix(uTrigY.z, uTrigY.x, w);'#10 + '  float sy = mix(uTrigY.w, uTrigY.y, w);'#10 + '  float cx = mix(1.0, uTrigX.x, w);'#10 + '  float sx = mix(0.0, uTrigX.y, w);'#10 + '  float py = p.y - pivotY;'#10 + '  float x1 = p.x * cy - p.z * sy;'#10 + '  float z1 = p.x * sy + p.z * cy;'#10 + '  float y1 = py * cx - z1 * sx;'#10 + '  float z2 = py * sx + z1 * cx;'#10 + '  float persp = 1.0 + (z2 * 0.0022);'#10 + '  return vec2(x1 * persp, (y1 + pivotY) * persp + 15.0);'#10 + '}'#10 +
    // project3DDepth - rotate around the neck pivot and return screen-relative xy plus rotated z2.
    'vec3 project3DDepth(vec3 p) {'#10 + '  float pivotY = uPivotY;'#10 + '  float w = (uPivotY <= -9000.0) ? 1.0 : (1.0 - smoothstep(pivotY - 14.0, pivotY + 18.0, p.y));'#10 + '  if (uPivotY <= -9000.0) pivotY = 0.0;'#10 + '  float cy = mix(uTrigY.z, uTrigY.x, w);'#10 + '  float sy = mix(uTrigY.w, uTrigY.y, w);'#10 + '  float cx = mix(1.0, uTrigX.x, w);'#10 + '  float sx = mix(0.0, uTrigX.y, w);'#10 + '  float py = p.y - pivotY;'#10 + '  float x1 = p.x * cy - p.z * sy;'#10 + '  float z1 = p.x * sy + p.z * cy;'#10 + '  float y1 = py * cx - z1 * sx;'#10 + '  float z2 = py * sx + z1 * cx;'#10 + '  float persp = 1.0 + (z2 * 0.0022);'#10 + '  return vec3(x1 * persp, (y1 + pivotY) * persp + 15.0, z2);'#10 + '}'#10 +
    // headRotMat - the neck-pivot rotation of project3D/project3DDepth packed
    // into a 3x3 matrix (column-major X-then-Y euler, smoothstep weight from
    // the given world Y). Applied to a decoded object normal it carries the
    // surface orientation into world space, so lighting evaluated against it
    // stays fixed in the room while the head turns.
    'mat3 headRotMat(float worldY) {'#10 + '  float w = (uPivotY <= -9000.0) ? 1.0 : (1.0 - smoothstep(uPivotY - 14.0, uPivotY + 18.0, worldY));'#10 + '  float cy = mix(uTrigY.z, uTrigY.x, w);'#10 + '  float sy = mix(uTrigY.w, uTrigY.y, w);'#10 + '  float cx = mix(1.0, uTrigX.x, w);'#10 + '  float sx = mix(0.0, uTrigX.y, w);'#10 + '  return mat3(cy, -sy * sx, sy * cx, 0.0, cx, sx, -sy, -cy * sx, cy * cx);'#10 + '}'#10 +
    // toScreenFloat - offset projected coords to pixel space.
    'vec2 toScreenFloat(vec2 p2) {'#10 + '  return vec2(p2.x + uResolution.x * 0.5, p2.y + uResolution.y * 0.5);'#10 + '}'#10 +
    // rand - cheap deterministic hash.
    'float rand(float s) { return fract(sin(s * 12.9898) * 43758.5453); }'#10 +
    // decodeNormal - unpack two 16-bit normal components stored in the pad words.
    'vec3 decodeNormal(uint pad0, uint pad1) {'#10 + '  float nx = float(pad0 & 0xFFFFu) / 65535.0 * 2.0 - 1.0;'#10 + '  float ny = float(pad0 >> 16u) / 65535.0 * 2.0 - 1.0;'#10 + '  float nz = float(pad1 & 0xFFFFu) / 65535.0 * 2.0 - 1.0;'#10 + '  vec3 n = vec3(nx, ny, nz);'#10 + '  if (dot(n, n) < 0.0001) return vec3(0.0, 0.0, 1.0);'#10 + '  return normalize(n);'#10 + '}'#10 +
    // unpackColor - RGB from the packed color word (photo style reads vertex color).
    'vec4 unpackColor(uint c) {'#10 + '  float r = float((c >> 16u) & 0xFFu) / 255.0;'#10 + '  float g = float((c >> 8u)  & 0xFFu) / 255.0;'#10 + '  float b = float(c & 0xFFu) / 255.0;'#10 + '  return vec4(r, g, b, 1.0);'#10 + '}'#10 +
    // main - one particle per invocation.
    'void main() {'#10 +
    // csFinished: overlay stays empty, bail before any work.
  '  if (uState == 3) return;'#10 + '  uint idx = gl_GlobalInvocationID.y * (gl_NumWorkGroups.x * 256u) + gl_GlobalInvocationID.x;'#10 + '  if (idx >= uParticleCount) return;'#10 + '  float dt = clamp(uDeltaTime, 0.0, 0.033);'#10 + '  uint flags = P[idx].flags;'#10 + '  uint region = flags & 0xFu;'#10 + '  bool innerCore = (flags & 0x100u) != 0u;'#10 + '  bool isEye = (flags & 0x200u) != 0u;'#10 + '  bool isAttachment = (flags & 0x400u) != 0u;'#10 + '  int activeEyeStyle = (uEyeStyle == 0) ? uHoloStyle : uEyeStyle;'#10 + ''#10 + '  vec3 pos = vec3(P[idx].px, P[idx].py, P[idx].pz);'#10 + '  vec3 vel = vec3(P[idx].vx, P[idx].vy, P[idx].vz);'#10 + '  vec3 tgt = vec3(P[idx].tx, P[idx].ty, P[idx].tz);'#10 +
    // Facial deformation (region 1 = head, front side only so the back of
    // the head never moves): normalized face coords rel = (tgt - center) /
    // size; +Y points down and +Z toward the viewer, so y: -0.5 = crown,
    // +0.5 = chin; x: 0 = nose axis.
    // Mouth: a true lip split at rel.y ~ 0.21. The upper lip stays put and
    // lifts only a hair, while the lower lip and chin rotate down and back
    // around a hinge behind the upper lip, so the lips genuinely part
    // instead of the whole chin shifting down. rel / mouthSlit stay zero
    // outside the front head so the speech glow after the block is inert
    // for other regions. Eye particles are never displaced geometrically -
    // the blink dims PARTICLE_FLAG_EYE particles further below instead.
    '  vec3 rel = vec3(0.0);'#10 + '  float mouthSlit = 0.0;'#10 +
    // Speech-forcefield state shared between the facial block above (which
    // fills it, front head only) and the spring section below (which
    // consumes it): mForce = radial influence (0 outside the lip slit /
    // silent mouth), mDir = the scaled centre offset, mCenter = the
    // world-space slit centre - both live in main()'s scope because the
    // spring block's lipDir test reads mCenter.y after the facial block
    // closed (upper lip pushes up, lower lip pushes down).
    '  float mForce = 0.0;'#10 + '  vec2 mDir = vec2(0.0, 0.0);'#10 + '  vec2 mCenter = vec2(0.0, 0.0);'#10 + '  if (region == 1u && tgt.z > uHeadCenter.z) {'#10 + '    rel = (tgt - uHeadCenter.xyz) / uHeadSize.xyz;'#10 + '    float mouthY = uSpeechYOffset;'#10 + '    float subChinCutoff = 1.0 - smoothstep(mouthY + 0.08, mouthY + 0.15, rel.y);'#10 +
    '    float upperLipMask = smoothstep(mouthY - 0.05, mouthY - 0.01, rel.y) * (1.0 - smoothstep(mouthY, mouthY + 0.015, rel.y)) * (1.0 - smoothstep(0.16, 0.21, abs(rel.x)));'#10 + '    tgt.y -= uMouthOpen * 0.008 * uHeadSize.y * upperLipMask;'#10 + '    float lowerLipMask = smoothstep(mouthY + 0.002, mouthY + 0.025, rel.y) * (1.0 - smoothstep(0.20, 0.34, abs(rel.x))) * subChinCutoff;'#10 + '    float chinMask = smoothstep(mouthY + 0.025, mouthY + 0.09, rel.y) * (1.0 - smoothstep(0.24, 0.38, abs(rel.x))) * subChinCutoff;'#10
    + '    float jawWeight = max(lowerLipMask, chinMask * 0.65) * subChinCutoff;'#10 + '    vec3 jawPivot = vec3(uHeadCenter.x, uHeadCenter.y + (mouthY - 0.14) * uHeadSize.y, uHeadCenter.z - 0.18 * uHeadSize.z);'#10 + '    float jawAngle = uMouthOpen * 0.022 * jawWeight;'#10 + '    vec3 dj = tgt - jawPivot;'#10 + '    float ca = cos(jawAngle);'#10 + '    float sa = sin(jawAngle);'#10 + '    tgt.y = jawPivot.y + dj.y * ca + dj.z * sa;'#10 + '    tgt.z = jawPivot.z - dj.y * sa + dj.z * ca;'#10 +
    '    tgt.x -= (tgt.x - uHeadCenter.x) * uMouthOpen * 0.06 * lowerLipMask;'#10 + '    mouthSlit = smoothstep(mouthY - 0.04, mouthY - 0.005, rel.y) * (1.0 - smoothstep(mouthY + 0.005, mouthY + 0.045, rel.y)) * (1.0 - smoothstep(0.12, 0.21, abs(rel.x))) * subChinCutoff;'#10 +
    // Lip-slit forcefield (no jaw ballooning): an ultra-thin, flat field
    // sitting directly on the lip slit. The radius (0.013 + 0.026 * open)
    // is limited to the slit so cheeks and jaw get zero displacement.
    '    if (uMouthOpen > 0.01) {'#10 + '      mCenter = vec2(uHeadCenter.x + sin(uTime * 7.3) * 0.015 * uHeadSize.x, uHeadCenter.y + (uSpeechYOffset + cos(uTime * 11.1) * 0.005) * uHeadSize.y);'#10 +
    // uMouthWidth drives the X falloff: 0.06 / width scales horizontally so
    // narrowing the mouth tightens the field and widening opens the slit.
    '      vec2 mDiff = vec2((tgt.x - mCenter.x) * (0.06 / max(uMouthWidth, 0.05)), tgt.y - mCenter.y);'#10 + '      float mDist = length(mDiff);'#10 + '      float mRadius = (0.013 + uMouthOpen * 0.026) * uHeadSize.y;'#10 + '      float mFalloff = smoothstep(mRadius, 0.0, mDist);'#10 + '      mForce = mFalloff;'#10 + '      mDir = mDiff;'#10 + '    }'#10 +
    // Emotion-dependent mouth corners: a narrow band just outside the lips
    // lets the face read an expression while silent. Neutral lifts the
    // corners, Alert tightens them, Thinking skews asymmetrically.
    '    if (abs(rel.x) > 0.10 && abs(rel.y - uSpeechYOffset) < 0.05) {'#10 + '      if (uEmotionMode == 0) {'#10 + '        tgt.y -= 0.012 * uHeadSize.y * smoothstep(0.10, 0.24, abs(rel.x));'#10 + '      } else if (uEmotionMode == 3) {'#10 + '        tgt.y += 0.012 * uHeadSize.y * smoothstep(0.10, 0.24, abs(rel.x));'#10 + '      } else if (uEmotionMode == 1) {'#10 + '        tgt.y -= 0.010 * uHeadSize.y * smoothstep(0.10, 0.24, abs(rel.x)) * sign(rel.x);'#10 + '      }'#10 + '    }'#10 + '  }'#10 + ''#10 +
    // Speech energy: while the mouth is open, a multi-frequency voice wave
    // runs across the parting lips for a voice-modulation glow in the aperture.
    '  float speech = 0.0;'#10 + '  if (uMouthOpen > 0.02)'#10 + '    speech = mouthSlit * uMouthOpen * (0.5 + 0.5 * sin(uTime * 34.0 + rel.x * 26.0) * cos(uTime * 19.0 - rel.x * 14.0));'#10 +
    // Speech-forcefield energy: displaced lip-slit particles glow at the
    // slit level so the forcefield reads as sound pressure radiating from the lips.
    '  speech = max(speech, mForce * uMouthOpen * 1.15);'#10 + ''#10 +
    // Procedural inner-core points hug the head centre (0.55 shrink); a
    // custom core mesh keeps its own scale / offset placement.
    '  if (innerCore && uCustomInnerMesh == 0) tgt *= 0.55;'#10 + ''#10 + '  bool visible = true;'#10 + '  bool falling = false;'#10 +
    // Single shared projection: p2 / center / viewZ are computed once per particle
    // and reused across touch forces, depth test, and pixel splatting.
    '  vec2 p2 = vec2(0.0);'#10 + '  vec2 center = vec2(0.0);'#10 + '  float viewZ = 0.0;'#10 +
    // Touch effect state shared by the style dispatch in the spring
    // branch below and the colour / glow consumers in the splat section
    // further down.
    '  float touchInfluence = 0.0;'#10 + '  float touchDist = 0.0;'#10 + '  vec2  touchDir = vec2(0.0, 1.0);'#10 + '  float touchGlow = 0.0;'#10 + '  float touchRippleGlow = 0.0;'#10 +
    // State machine: 0 = forming (reveal up to build scanline), 2 = fading (drop below despawn scanline).
    '  if (uState == 0) { if (tgt.y > uBuildScanY) visible = false; } else if (uState == 2) { if (pos.y <= uDespawnScanY) { if (vel.y < 1.0) vel.y = 240.0 + 140.0 * rand(float(idx)); falling = true; } }'#10 +
    // Falling: gravity carries the particle down and out of the viewport.
    '  if (falling) {'#10 + '    vel.y += 700.0 * dt;'#10 + '    pos += vel * dt;'#10 + '    vec3 proj = project3DDepth(pos);'#10 + '    p2 = proj.xy;'#10 + '    viewZ = -proj.z;'#10 + '    center = toScreenFloat(p2);'#10 +
    // Otherwise spring toward target; add hover drift and per-style jitter.
    '  } else if (visible) {'#10 + '    vec3 d = tgt - pos;'#10 + '    float stiff = 220.0;'#10 + '    float damp = 18.0;'#10 +
    // Shared screen projection used for cursor touch force and splat placement.
    '    vec3 proj = project3DDepth(pos);'#10 + '    p2 = proj.xy;'#10 + '    viewZ = -proj.z;'#10 + '    center = toScreenFloat(p2);'#10 +
    // Touch effects: distance to cursor and smoothstep influence envelope
    // drive Forcefield (0), Glow (1), ColorFade (2), or Ripple (3).
    '    if (uState <= 1) {'#10 + '      if (uMouseLocal.x > -9000.0) {'#10 + '        vec2 diff = center - uMouseLocal;'#10 + '        float dist = length(diff);'#10 + '        float radius = 58.0;'#10 + '        if (dist > 0.001) {'#10 + '          touchInfluence = smoothstep(radius, 0.0, dist);'#10 + '          if (touchInfluence > 0.0) {'#10 + '            touchDist = dist;'#10 + '            touchDir = diff / dist;'#10 +
    // Style 0 (Forcefield): soft radial push, carry-along swirl, Z-dent, and yielding spring.
    '            if (uTouchEffectStyle == 0) {'#10 + '              float falloff = pow(max(1.0 - dist / radius, 0.0), 1.5);'#10 + '              stiff *= (1.0 - 0.88 * falloff);'#10 + '              damp *= (1.0 - 0.55 * falloff);'#10 + '              vel.xy += touchDir * falloff * 1800.0 * dt;'#10 + '              vel.xy += uMouseVel * falloff * 3.5 * dt;'#10 + '              vel.z += falloff * 320.0 * dt;'#10 +
    // Style 3 (Ripple): organically warped harmonic wave around the cursor.
    '            } else if (uTouchEffectStyle == 3) {'#10 + '              float angle = atan(diff.y, diff.x);'#10 + '              float warp = sin(angle * 3.0 + uTime * 2.3) * 4.5 + cos(angle * 5.0 - uTime * 1.7) * 2.5;'#10 + '              float wave = sin((dist + warp) * 0.25 - uTime * 7.2);'#10 + '              float ring = wave * touchInfluence;'#10 + '              stiff *= (1.0 - 0.65 * touchInfluence);'#10 + '              damp  *= (1.0 - 0.35 * touchInfluence);'#10 + '              vel.xy += touchDir * ring * 1150.0 * dt;'#10 + '              vel.z  += ring * 850.0 * dt;'#10 + '              touchRippleGlow = (0.5 + 0.5 * wave) * touchInfluence;'#10 + '            }'#10 + '          }'#10 +
    // Styles 1 (Glow) and 2 (ColorFade) leave position and velocity untouched.
    '        }'#10 + '      }'#10 + '    }'#10 + '    touchGlow = (uTouchEffectStyle == 1) ? touchInfluence : 0.0;'#10 +
    // Lip-slit forcefield physics: yield return spring and push lips vertically apart.
    '    if (uState <= 1 && mForce > 0.0) {'#10 +
    // uMouthForce scales spring softening (capped at 1.0) and vertical lip impulse.
    '      stiff *= (1.0 - 0.90 * mForce * min(uMouthForce, 1.0));'#10 + '      float lipDir = (tgt.y >= mCenter.y) ? 1.0 : -1.0;'#10 + '      vel.y += lipDir * mForce * uMouthOpen * 3400.0 * uMouthForce * dt;'#10 + '    }'#10 + '    vel += (d * stiff - vel * damp) * dt;'#10 + '    pos += vel * dt;'#10 + '    if (uState == 1) {'#10 + '      vec3 hover = vec3(sin(uTime * 1.3 + float(idx) * 0.37),'#10 + '                        cos(uTime * 1.1 + float(idx) * 0.53), 0.0) * 0.4;'#10 +
    '      pos += hover * dt;'#10 + '    }'#10 + '    pos += vec3(rand(float(idx) + uTime) - 0.5,'#10 + '                rand(float(idx) * 1.7 + uTime) - 0.5,'#10 + '                rand(float(idx) * 2.3 + uTime) - 0.5) * uJitter;'#10 + '    if (uHoloStyle == 2) {'#10 + '      pos += vec3(rand(float(idx) * 0.5 + uTime * 0.7) - 0.5,'#10 + '                  rand(float(idx) * 0.9 + uTime * 0.5) - 0.5, 0.0) * 0.9;'#10 + '    }'#10 + '  }'#10 +
    // Write back position and velocity.
    '  P[idx].px = pos.x; P[idx].py = pos.y; P[idx].pz = pos.z;'#10 + '  P[idx].vx = vel.x; P[idx].vy = vel.y; P[idx].vz = vel.z;'#10 + '  if (!visible) return;'#10 + ''#10 +
    // Glitch burst: tear the cloud into horizontal scanline bands and strobe particles.
    '  float glitchFlick = 0.0;'#10 + '  float glitchSpike = 0.0;'#10 + '  if (uGlitch > 0.01) {'#10 + '    float band = floor(tgt.y * 0.14 + floor(uTime * 28.0));'#10 + '    center.x += (rand(band * 1.37 + 11.0) * 2.0 - 1.0) * mix(18.0, 40.0, rand(band * 2.91 + 7.0)) * uGlitch;'#10 + '    glitchFlick = 0.5 + 0.5 * sin(uTime * 47.0 + band * 3.1);'#10 + '    glitchSpike = step(0.985, rand(float(idx) * 3.7 + floor(uTime * 28.0)));'#10 + '  }'#10 + ''#10 +
    // Decode normal, compute fixed-point depth key matching Pass 1, and cull outside viewport.
    '  vec3 normal = decodeNormal(P[idx].pad0, P[idx].pad1);'#10 +
    // Eye-sphere clip: uEyeFrontRatio keeps only the front share of each
    // eyeball; rear particles (normal.z below the mixed cutoff) are dropped
    // here so they neither splat nor fight the depth buffer. The physics
    // write-back above has already run, so culled eyes keep animating.
    '  if (isEye) {'#10 + '    float minFrontZ = mix(1.0, -1.0, clamp(uEyeFrontRatio, 0.05, 1.0));'#10 + '    if (normal.z < minFrontZ) return;'#10 + '  }'#10 +
    // uEyeAlpha carries the per-style preset's eye alpha; the usual
    // fade-out factors below it (state machine, fall, blink dim) reduce
    // visibility further, so eyes vanish with the avatar, never before.
    // Solid Iris (activeEyeStyle == 2) skips the blink dim here: it blinks
    // via col.rgb darkening in the eye-style dispatch below, so the opaque
    // solid-styles splat keeps full coverage while the eye closes.
    '  float eyeAlpha = uEyeAlpha;'#10 + '  if (uState == 0) eyeAlpha *= smoothstep(uBuildScanY + 60.0, uBuildScanY - 30.0, pos.y);'#10 + '  if (uState == 2) eyeAlpha *= smoothstep(uDespawnScanY - 40.0, uDespawnScanY + 30.0, pos.y);'#10 + '  if (falling) eyeAlpha *= clamp(1.0 - (pos.y - 60.0) / 90.0, 0.0, 1.0);'#10 + '  if (isEye && activeEyeStyle != 2) eyeAlpha *= mix(0.28, 1.0, clamp(uEyeOpeness, 0.0, 1.0));'#10 + '  if (isEye && eyeAlpha <= 0.004) return;'#10 + '  ivec2 basePx = ivec2(round(center));'#10 +
    '  int resX = int(uResolution.x);'#10 + '  int resY = int(uResolution.y);'#10 + '  if (basePx.x < -9 || basePx.x >= resX + 9 ||'#10 + '      basePx.y < -9 || basePx.y >= resY + 9) return;'#10 + ''#10 + '  uint depthU32 = uint(clamp((viewZ + 2000.0) * 256.0, 0.0, 4294967000.0));'#10 + '  if (isEye) depthU32 += 80u;'#10 + '  float rawDepth = clamp(pos.z / 110.0, 0.0, 1.0);'#10 + '  float depth = rawDepth * rawDepth;'#10 + ''#10 +
    // Rim light from the surface normal; facing fades the body, rim highlights edges.
    '  float rim = clamp(1.0 - abs(normal.z), 0.0, 1.0);'#10 + '  rim = pow(rim, innerCore ? uInnerAppearance.w : uRimPower) * uRimLightStrength;'#10 + '  float facing = clamp(normal.z * 0.5 + 0.5, 0.0, 1.0);'#10 + ''#10 +
    // Styles 4-7 shade a lit surface, so they need the normal in world
    // space: headRotMat applies the same neck-pivot rotation the particle
    // positions go through, which keeps the light fixed in the room and lets
    // the specular highlight travel across the head as it turns. rimN is the
    // rim term rebuilt from that rotated normal for the same styles; all
    // other styles keep the object-space rim / facing terms exactly as before.
    '  vec3 N = normal;'#10 + '  float rimN = rim;'#10 + '  if (uHoloStyle == 4 || uHoloStyle == 5 || uHoloStyle == 6 || uHoloStyle == 7) {'#10 + '    N = normalize(headRotMat(pos.y) * normal);'#10 + '    rimN = pow(clamp(1.0 - abs(N.z), 0.0, 1.0), innerCore ? uInnerAppearance.w : uRimPower) * uRimLightStrength;'#10 + '  }'#10 + ''#10 +
    // Core/glow radius scales with particle count so coverage stays even.
    '  float density = float(uParticleCount);'#10 + '  float coreRadius, glowRadius;'#10 + '  if (density < 5000.0) {'#10 + '    float t = clamp(density / 5000.0, 0.0, 1.0);'#10 + '    coreRadius = mix(2.5, 1.6, t);'#10 + '    glowRadius = mix(9.0, 7.0, t);'#10 + '  } else if (density > 50000.0) {'#10 + '    float t = clamp((density - 50000.0) / 200000.0, 0.0, 1.0);'#10 + '    coreRadius = mix(1.2, 0.6, t);'#10 + '    glowRadius = mix(4.0, 1.0, t);'#10 + '  } else {'#10 + '    coreRadius = 1.2;'#10 + '    glowRadius = 4.0;'#10 + '  }'#10 +
    // Inner-core particles scale their kernels with uInnerAppearance.y so
    // the brain keeps a denser look independent of the shell size knob.
    '  float sizeScale = innerCore ? uInnerAppearance.y : uParticleSize;'#10 +
    // Eye particles scale their kernels with uEyeSize, so per-style
    // presets can tune the perceived eye size; the shell keeps
    // uParticleSize so the head look stays untouched.
    '  if (isEye) sizeScale *= uEyeSize;'#10 + '  coreRadius *= sizeScale;'#10 + '  glowRadius *= sizeScale;'#10 +
    // Solid / Darkmode / Cartoon / Biomech scales: larger kernels on skin merge into a closed
    // surface, while eyes keep their crisp particle size so pupil and iris
    // detail stays sharp. The eye kernels additionally shrink hard so the
    // eye glow cannot bleed out over the eyelids onto the skin.
    '  if ((uHoloStyle == 4 || uHoloStyle == 5 || uHoloStyle == 6 || uHoloStyle == 7) && !isEye) { coreRadius *= 1.45; glowRadius *= 1.35; }'#10 + '  int ir = int(ceil(glowRadius));'#10 + '  if ((uHoloStyle == 4 || uHoloStyle == 5 || uHoloStyle == 6 || uHoloStyle == 7) && isEye) { glowRadius *= (activeEyeStyle == 2) ? 0.85 : 0.45; ir = min(ir, (activeEyeStyle == 2) ? 3 : 2); }'#10 +
    '  if (isEye && activeEyeStyle == 2) { coreRadius *= 1.25; glowRadius *= 0.85; ir = min(ir, 3); }'#10 + '  if (ir < 1) ir = 1;'#10 + '  if (ir > 24) ir = 24; '#10 + ''#10 +
        // Base colour shared by every style: $FE marks a per-part/core tint, $FF
    // marks photo vertex colours, and $FD in colPacked marks a .glb texture/material sample.
    '  vec4 col = uFaceColor;'#10 + '  if (P[idx].color != 0xFFFFFFFFu) {'#10 + '    uint colMark = (P[idx].color >> 24u) & 0xFFu;'#10 + '    if (colMark == 0xFEu || colMark == 0xFFu)'#10 + '      col = unpackColor(P[idx].color);'#10 + '  }'#10 + '  vec4 texel = vec4(0.0);'#10 + '  if (((P[idx].colPacked >> 24u) & 0xFFu) == 0xFDu)'#10 + '    texel = unpackColor(P[idx].colPacked);'#10 +
    // Subtile mood accents: tint only eye particles, mouth-slit speech wave, and rim light.
    '  float moodTint = 0.0;'#10 + '  if (uMoodTintStrength > 0.001) {'#10 + '    if (isEye)'#10 + '      moodTint = uMoodTintStrength;'#10 + '    else if (speech > 0.001)'#10 + '      moodTint = uMoodTintStrength * clamp(speech, 0.0, 1.0);'#10 + '  }'#10 + '  if (moodTint > 0.0)'#10 + '    col.rgb = mix(col.rgb, uMoodAccentTint, moodTint);'#10 + ''#10 +
    // Touch effects on colour: Style 2 (ColorFade) blends toward TouchEffectColor, Style 1 (Glow) tints lightly.
    '  if (touchInfluence > 0.0) {'#10 + '    if (uTouchEffectStyle == 2)'#10 + '      col.rgb = mix(col.rgb, uTouchEffectColor, touchInfluence);'#10 + '    else if (uTouchEffectStyle == 1)'#10 + '      col.rgb = mix(col.rgb, uTouchEffectColor, 0.35 * touchInfluence);'#10 + '  }'#10 + ''#10 +
    // Flicker, inner-core pulse, eye dim-blink, and speech shimmer.
    '  float flick = 0.90 + 0.10 * sin(uTime * 14.0 + float(idx) * 1.31);'#10 +
    // Solid / Darkmode / Cartoon / Biomech scales dampen scanline flicker on skin for a cohesive shaded surface.
    '  if ((uHoloStyle == 4 || uHoloStyle == 5 || uHoloStyle == 6 || uHoloStyle == 7) && !isEye) flick = mix(flick, 1.0, 0.85);'#10 + '  float pulse = innerCore ? (0.6 + 0.4 * sin(uTime * 6.0 + float(idx) * 0.21)) : 1.0;'#10 + ''#10 +
    // Touch reaction weights for the body branches: Darkmode (5) and
    // Biomech scales (7) fully rebuild col.rgb in the shell path below,
    // which would discard the ColorFade / Glow blend applied above (eyes
    // keep theirs). Re-applying the same blend on these weights after the
    // style dispatch restores the touch response for the head, so it
    // glows and fades exactly like the eyes while the cursor is on it.
    '  float touchFade2 = (uTouchEffectStyle == 2) ? touchInfluence : 0.0;'#10 + '  float touchGlow2 = (uTouchEffectStyle == 1) ? 0.35 * touchInfluence : 0.0;'#10 + '  if (isEye) { touchFade2 = 0.0; touchGlow2 = 0.0; }'#10 + ''#10 + '  float baseIntensity = mix(0.14, 1.05, depth) * facing * flick * (innerCore ? uInnerAppearance.x : uGlowIntensity);'#10 + '  if (isEye) baseIntensity *= mix(0.28, 1.0, clamp(uEyeOpeness, 0.0, 1.0));'#10 + '  if (isEye) baseIntensity *= uEyeBrightness; baseIntensity += 0.30 * speech;'#10 + ''#10 +
    // Style-specific surface modulation on top of the shared base.
    // Hologram: subtle horizontal scanlines plus a soft rim-light edge.
    '  if (uHoloStyle == 0) {'#10 + '    col.rgb *= 0.82 + 0.18 * sin(tgt.y * 0.9 - uTime * 4.0);'#10 + '    baseIntensity += rim * 0.35;'#10 + '  } else if (uHoloStyle == 1 && !isEye) {'#10 +
    // Android circuit: Manhattan + 45-degree trace grid with travelling accent pulses.
    '    vec2 gp = tgt.xy * 0.14 + vec2(tgt.z * 0.06, -tgt.z * 0.06);'#10 + '    float trace = min(abs(fract(gp.x) - 0.5), abs(fract(gp.y) - 0.5));'#10 + '    float diag = abs(fract(gp.x + gp.y) - 0.5);'#10 + '    float lineMask = 1.0 - smoothstep(0.03, 0.07, min(trace, diag));'#10 + '    float via = 1.0 - smoothstep(0.08, 0.14, length(fract(gp) - 0.5));'#10 + '    float pulseWave = smoothstep(0.65, 1.0, sin(uTime * 4.5 - (tgt.y * 0.12 + abs(tgt.x) * 0.10)));'#10 + '    float circuit = max(lineMask, via);'#10 + '    col.rgb = mix(col.rgb, uAccentColor.rgb, circuit * 0.65);'#10 + '    baseIntensity += circuit * (0.35 + 0.85 * pulseWave);'#10 + '  } else if (uHoloStyle == 2) {'#10 +
    // Cyber matrix: quantized vertical column streams with bright leading heads.
    '    float colId = floor(tgt.x * 0.35);'#10 + '    float stream = fract(tgt.y * 0.04 - uTime * (0.8 + 0.6 * fract(sin(colId * 91.7) * 43758.5)) + fract(sin(colId * 17.3) * 12345.6));'#10 + '    float head = smoothstep(0.75, 1.0, stream);'#10 + '    col.rgb = mix(col.rgb, uAccentColor.rgb, head);'#10 + '    baseIntensity += head * 0.5;'#10 + '  } else if (uHoloStyle == 3) {'#10 +
    // Blueprint: topographic contour rings along Y and Z with rim highlights.
    '    float ringY = 1.0 - smoothstep(0.04, 0.10, abs(fract(tgt.y * 0.18) - 0.5));'#10 + '    float ringZ = 1.0 - smoothstep(0.04, 0.10, abs(fract(tgt.z * 0.18) - 0.5));'#10 + '    float grid = max(ringY, ringZ);'#10 + '    float contour = max(grid, rim * 0.9);'#10 + '    baseIntensity *= mix(0.35, 1.0, contour);'#10 + '    col.rgb = mix(col.rgb, uAccentColor.rgb, contour * 0.85);'#10 + '  } else if (uHoloStyle == 4) {'#10 +
    // Solid - Textured Sculpture: 3-point lighting on non-eye surfaces; eyes keep their procedural/textured detail.
    '    if (!isEye) {'#10 + '      vec3 albedo = (texel.a > 0.5) ? texel.rgb : col.rgb;'#10 + '      vec3 keyDir   = normalize(vec3(-0.35, 0.75, 0.55));'#10 + '      vec3 fillDir  = normalize(vec3( 0.40, 0.15, 0.80));'#10 + '      vec3 backDir  = normalize(vec3( 0.30, 0.55, -0.75));'#10 + '      vec3 viewDir  = vec3(0.0, 0.0, 1.0);'#10 + '      float ndl = clamp(dot(N, keyDir), 0.0, 1.0) * 0.62 +'#10 + '                  clamp(dot(N, fillDir), 0.0, 1.0) * 0.28 +'#10 +
    '                  clamp(dot(N, backDir), 0.0, 1.0) * 0.10;'#10 + '      vec3 halfV = normalize(keyDir + viewDir);'#10 + '      float spec = pow(max(dot(N, halfV), 0.0), 24.0) * 0.35;'#10 + '      float fres = pow(1.0 - clamp(dot(N, viewDir), 0.0, 1.0), 3.0) * 0.30;'#10 + '      col.rgb = albedo * (0.30 + 0.85 * ndl) + spec + fres * uAccentColor.rgb;'#10 + '      col.rgb = mix(col.rgb, uTouchEffectColor, touchFade2 + touchGlow2);'#10 + '      baseIntensity *= (0.55 + 0.55 * ndl);'#10 + '      baseIntensity += rimN * 0.28;'#10 + '    } else {'#10 + '      if (texel.a > 0.5) col.rgb = mix(texel.rgb, uMoodAccentTint, moodTint);'#10 + '      baseIntensity += rim * 0.25;'#10 + '    }'#10 + '  } else if (uHoloStyle == 5) {'#10 +
    // Darkmode - Black Obsidian: polished dark shell with speculars and accent contour rim;
    // eyes, inner core, and speech energy keep full HDR glow while the Z-buffer resolves occlusion.
    '    if (!isEye && !innerCore && !isAttachment) {'#10 + '      vec3 obsidian = vec3(0.03, 0.035, 0.055);'#10 + '      float frontZ = clamp(N.z, 0.0, 1.0);'#10 + '      float frontRim = smoothstep(0.12, 0.72, frontZ) * (1.0 - smoothstep(0.68, 0.98, frontZ));'#10 + '      float outerEdge = pow(rimN, 2.4);'#10 + '      vec3 frontKeyDir = normalize(vec3(0.12, -0.32, 0.94));'#10 + '      float spec = pow(max(dot(N, frontKeyDir), 0.0), 26.0);'#10 + '      float ndlFront = clamp(dot(N, vec3(0.0, -0.22, 0.97)), 0.0, 1.0);'#10 +
    '      col.rgb = obsidian * (0.20 + 0.80 * ndlFront);'#10 + '      col.rgb += spec * mix(vec3(0.85, 0.92, 1.0), uAccentColor.rgb, 0.35);'#10 + '      col.rgb += (frontRim * 0.95 + outerEdge * 0.22) * uAccentColor.rgb * uRimLightStrength;'#10 + '      col.rgb = mix(col.rgb, uTouchEffectColor, touchFade2 + touchGlow2);'#10 + '      baseIntensity = mix(0.25, 1.0, ndlFront) + frontRim * 0.65 * uRimLightStrength + touchGlow2 * 1.4;'#10 + '    } else {'#10 + '      if (isEye && texel.a > 0.5) col.rgb = mix(texel.rgb, uMoodAccentTint, moodTint);'#10 + '      baseIntensity += rim * 0.25;'#10 + '    }'#10 + '  } else if (uHoloStyle == 6) {'#10 +
    // Cartoon - true cel shading on non-eye surfaces: the lighting terms are
    // evaluated on the world-space normal N, so the bands stay anchored in
    // the room while the head turns. ndotl is quantized into three discrete
    // bands (shadow / mid / highlight); the half-vector specular is kept as
    // one hard-edged spot; the outline is driven by the rotated normal's
    // view component (N.z < 0.28 marks grazing surfaces), so nose, chin,
    // lips and eye sockets each get their dark contour exactly where the
    // surface turns away from the camera.
    '    if (!isEye) {'#10 + '      vec3 albedo = (texel.a > 0.5) ? texel.rgb : col.rgb;'#10 + '      vec3 lightDir = normalize(vec3(-0.3, 0.65, 0.7));'#10 + '      float ndotl = clamp(dot(N, lightDir), 0.0, 1.0);'#10 + '      vec3 halfV = normalize(lightDir + vec3(0.0, 0.0, 1.0));'#10 + '      float spec = step(0.955, pow(max(dot(N, halfV), 0.0), 64.0));'#10 + '      vec3 toon = (ndotl > 0.62) ? vec3(1.18) : ((ndotl > 0.38) ? vec3(0.82) : vec3(0.45));'#10 + '      col.rgb = albedo * toon + spec * 0.55;'#10
    + '      col.rgb = mix(col.rgb, uTouchEffectColor, touchFade2 + touchGlow2);'#10 + '      baseIntensity *= mix(0.42, 1.12, toon.x);'#10 + '      if (N.z < 0.16 && N.y > -0.35) {'#10 + '        col.rgb = vec3(0.02, 0.02, 0.04);'#10 + '        baseIntensity *= 1.25;'#10 + '      }'#10 + '    } else {'#10 + '      if (texel.a > 0.5) col.rgb = mix(texel.rgb, uMoodAccentTint, moodTint);'#10 + '      baseIntensity += rim * 0.25;'#10 + '    }'#10 + '  } else if (uHoloStyle == 7) {'#10 +
    // Biomech scales - the darkmode lighting base without the flat specular:
    // the specular runs per pixel on the tilted scale normal inside the splat
    // loop below, where the local disc coordinates exist; the layer tint and
    // the dark rim seam are applied there as well. Eyes / inner core / speech
    // keep the darkmode HDR glow while the Z-buffer resolves the shingles.
    '    if (!isEye && !innerCore) {'#10 +
    // Shell tint: the user's head/primary colour over a deep obsidian
    // shadow instead of a fixed dark base, so the scale ground tone
    // follows the preset's primary colour while keeping the deep
    // obsidian contrast under the rim lighting.
    '      vec3 obsidian = mix(vec3(0.03, 0.035, 0.055), uFaceColor.rgb, 0.35) * vec3(0.5);'#10 + '      float frontZ = clamp(N.z, 0.0, 1.0);'#10 + '      float frontRim = smoothstep(0.12, 0.72, frontZ) * (1.0 - smoothstep(0.68, 0.98, frontZ));'#10 + '      float outerEdge = pow(rimN, 2.4);'#10 + '      float ndlFront = clamp(dot(N, vec3(0.0, -0.22, 0.97)), 0.0, 1.0);'#10 + '      col.rgb = obsidian * (0.20 + 0.80 * ndlFront);'#10 +
    '      col.rgb += (frontRim * 0.95 + outerEdge * 0.22) * uAccentColor.rgb * uRimLightStrength;'#10 + '      col.rgb = mix(col.rgb, uTouchEffectColor, touchFade2 + touchGlow2);'#10 + '      baseIntensity = mix(0.25, 1.0, ndlFront) + frontRim * 0.65 * uRimLightStrength + touchGlow2 * 1.4;'#10 + '    } else {'#10 + '      if (isEye && texel.a > 0.5) col.rgb = mix(texel.rgb, uMoodAccentTint, moodTint);'#10 + '      baseIntensity += rim * 0.25;'#10 + '    }'#10 + '  } else {'#10 +
    // Fallback style: plain rim edge boost.
    '    baseIntensity += rim * 0.3;'#10 + '  }'#10 + ''#10 +
    // Mood accent on silhouette rim light (excluding eyes and speech particles).
    '  if (uMoodTintStrength > 0.001 && !isEye && speech <= 0.001) {'#10 + '    float rimTint = uMoodTintStrength * clamp(rim, 0.0, 1.0);'#10 + '    if (rimTint > 0.0)'#10 + '      col.rgb = mix(col.rgb, uMoodAccentTint, rimTint);'#10 + '  }'#10 + ''#10 +
    // Glitch colour strobe and single-particle spikes.
    '  if (uGlitch > 0.01) {'#10 + '    col.rgb = mix(col.rgb, uAccentColor.rgb, 0.45 * uGlitch * glitchFlick);'#10 + '    baseIntensity *= 1.0 + 1.3 * uGlitch * glitchFlick;'#10 + '    baseIntensity += glitchSpike * 2.4 * uGlitch;'#10 + '  }'#10 + ''#10 +
    // Independent eye-style dispatch (uEyeStyle): activeEyeStyle resolves the
    // follow mode (0) onto the active head style, an explicit 1..4 overrides
    // the head look - 1 holo glow, 2 solid glossy iris, 3 cyber scanner ring,
    // 4 hidden. The branches run only on an explicit override so every head
    // style keeps its native eye treatment while following; they sit after
    // the glitch strobe (a spike cannot resurrect hidden eyes) and before the
    // shared pulse / uAlpha attenuation below.
    '  if (isEye && uEyeStyle != 0) {'#10 + '    if (activeEyeStyle == 4) {'#10 + '      return;'#10 + '    } else if (activeEyeStyle == 1) {'#10 + '      col.rgb = mix(col.rgb, uAccentColor.rgb, 0.55);'#10 + '      baseIntensity = max(baseIntensity, 1.15 * uEyeBrightness * mix(0.28, 1.0, clamp(uEyeOpeness, 0.0, 1.0)));'#10 +
     '    } else if (activeEyeStyle == 2) {'#10 + '      vec3 irisBase = (texel.a > 0.5) ? texel.rgb : col.rgb;'#10 + '      float eyeEdge = smoothstep(0.18, 0.65, max(N.z, 0.0));'#10 +
    '      float irisSpec = pow(max(N.z, 0.0), 22.0);'#10 + '      col.rgb = irisBase * (0.25 + 0.65 * eyeEdge) + vec3(0.9, 0.95, 1.0) * irisSpec * 0.32;'#10 +
    // Solid Iris blinks by darkening col.rgb instead of cutting eyeAlpha,
    // so the opaque solid-styles splat below keeps full coverage and a
    // closing eye reads as a dark lid rather than a see-through iris.
    '      col.rgb *= mix(0.08, 1.0, clamp(uEyeOpeness, 0.0, 1.0));'#10 + '      baseIntensity = (0.22 + 0.78 * eyeEdge) * uEyeBrightness * mix(0.28, 1.0, clamp(uEyeOpeness, 0.0, 1.0));'#10 +
    '    } else if (activeEyeStyle == 3) {'#10 + '      float frontMask = smoothstep(0.0, 0.25, normal.z);'#10 + '      float ringR = length(normal.xy);'#10 + '      float ang = atan(normal.y, normal.x);'#10 + '      float seg = 0.65 + 0.35 * sin(ang * 6.0 + uTime * 2.5);'#10 + '      float outerRing = smoothstep(0.26, 0.32, ringR) * (1.0 - smoothstep(0.42, 0.48, ringR));'#10 + '      float innerDot = 1.0 - smoothstep(0.08, 0.14, ringR);'#10 + '      float ringMask = clamp((outerRing * seg + innerDot) * frontMask, 0.0, 1.0);'#10 + '      col.rgb = mix(vec3(0.03, 0.05, 0.08), uEyeColor.rgb * 1.35, ringMask);'#10 + '      baseIntensity = mix(0.18, 1.35 * uEyeBrightness, ringMask);'#10 + '    }'#10 + '  }'#10 + ''#10 + '  baseIntensity *= pulse * uAlpha;'#10 +
    // Touch brightness modulation (Glow / Ripple).
  '  baseIntensity *= 1.0 + 1.4 * touchGlow + 0.35 * touchRippleGlow;'#10 + '  if (falling) baseIntensity *= clamp(1.0 - (pos.y - 60.0) / 90.0, 0.0, 1.0);'#10 + ''#10 + '  depthU32 = uint(clamp((viewZ + 2000.0) * 256.0, 0.0, 4294967000.0));'#10 + '  if (isEye) depthU32 += 80u;'#10 +
    // Biomech scales: the splat key repeats the pass-1 layer offset so the
    // shingle winner resolves identically in both passes.
  '  if (uHoloStyle == 7 && !isEye) depthU32 += ((idx * 7u) % 3u) * 22u;'#10 + '  float coreR2 = coreRadius * coreRadius;'#10 + '  float glowR2 = glowRadius * glowRadius;'#10 + '  float glowDenom = glowR2 * (innerCore ? uInnerAppearance.z : uSoftness);'#10 + '  vec4 src = vec4(0.0);'#10 + '  vec4 dst = vec4(0.0);'#10 + '  float outA = 0.0;'#10 + '  vec3 outRGB = vec3(0.0);'#10 + '  for (int dy = -ir; dy <= ir; ++dy) {'#10 + '    for (int dx = -ir; dx <= ir; ++dx) {'#10 +
  '      ivec2 px = basePx + ivec2(dx, dy);'#10 + '      if (px.x < 0 || px.x >= resX || px.y < 0 || px.y >= resY) continue;'#10 + '      vec2 d2v = vec2(px) + 0.5 - center;'#10 + '      float dist2 = dot(d2v, d2v);'#10 + '      if (dist2 > glowR2) continue;'#10 + '      float core = exp(-dist2 / coreR2);'#10 + '      float glow = exp(-dist2 / glowDenom) * 0.35;'#10 + '      float a = 0.0;'#10 + '      if (uHoloStyle == 4 || uHoloStyle == 5 || uHoloStyle == 6 || uHoloStyle == 7) {'#10 + '        if (baseIntensity <= 0.01) continue;'#10 + '        uint frontDepth = uDepth[px.y * resX + px.x];'#10 + '        if (isEye) {'#10 + '          if (activeEyeStyle == 2 || activeEyeStyle == 3) {'#10 + '            if (frontDepth > 0u && frontDepth < 4294967295u && depthU32 > frontDepth + 420u) continue;'#10 +
    // Solid Iris splats opaquely in the solid styles: the depth check
    // tolerates +120u so an outer cornea shell cannot clip away the iris /
    // pupil shell behind it, the coverage goes straight from splatCov to
    // alpha (uAlpha only - a blink darkens col.rgb above instead of
    // thinning the splat), the colour keeps a vec3(0.025) floor so black
    // pupils stay faintly visible, and the blend is a premultiplied
    // alpha-over. Every other eye style keeps the existing path below.
    '            float splatCov = smoothstep(0.01, 0.22, core);'#10 + '            a = clamp(splatCov * uAlpha, 0.0, 1.0);'#10 + '            if (a <= 0.004) continue;'#10 + '            src = vec4(clamp(max(col.rgb * uEyeBrightness + vec3(0.28, 0.34, 0.42) * max(uEyeBrightness - 1.0, 0.0), vec3(0.025)), 0.0, 1.0) * a, a);'#10 +
    {$IFDEF MSWINDOWS}
    '            dst = imageLoad(uOutput, px);'#10 +
    {$ELSE}
    '            dst = imageLoad(uInput, px);'#10 +
    {$ENDIF}
    '            outA = clamp(dst.a + src.a * (1.0 - dst.a), 0.0, 1.0);'#10 + '            outRGB = clamp(dst.rgb + src.rgb * (1.0 - dst.a), 0.0, outA);'#10 + '          } else {'#10 +
    '          if (frontDepth > 0u && frontDepth < 4294967295u && depthU32 > frontDepth + 420u) continue;'#10 + '          a = clamp((core + glow * 0.4) * baseIntensity * 0.65, 0.0, 1.0);'#10 + '          a = min(a, eyeAlpha);'#10 + '          if (a <= 0.004) continue;'#10 + '          src = vec4(col.rgb * a, a);'#10 +
    {$IFDEF MSWINDOWS}
    '          dst = imageLoad(uOutput, px);'#10 +
    {$ELSE}
    '          dst = imageLoad(uInput, px);'#10 +
    {$ENDIF}
    '          outA = clamp(max(dst.a, src.a) + min(dst.a, src.a) * 0.25, 0.0, 1.0);'#10 + '          outRGB = clamp(max(dst.rgb, src.rgb) + min(dst.rgb, src.rgb) * 0.25, 0.0, outA);'#10 + '          }'#10 + '        } else {'#10 + '          if (frontDepth == 0u || frontDepth == 4294967295u || depthU32 > frontDepth + 12u) continue;'#10 + '          float splatCov = smoothstep(0.01, 0.25, core);'#10 + '          vec2 uv = vec2(0.0);'#10 + '          float r = 1.0;'#10 +
    // Biomech scale plates span the full glow disc so the dark plate rim
    // stays inside the drawn scale; uv is the local disc coordinate (-1..1).
  '          if (uHoloStyle == 7 && !innerCore) {'#10 + '            uv = d2v / max(glowRadius, 0.0001);'#10 + '            r = length(uv);'#10 + '            splatCov = 1.0 - smoothstep(0.92, 0.995, r);'#10 + '          }'#10 + '          a = clamp(splatCov * min(baseIntensity + 0.75, 1.0), 0.0, 1.0);'#10 + '          if (a <= 0.01) continue;'#10 +
'          if (atomicCompSwap(uDepth[px.y * resX + px.x], frontDepth, 0u) != frontDepth) continue;'#10 +
    // Premultiplied output: uAlpha (manual HoloAlpha * hover auto-dim) scales
    // both the coverage and the colour, so a dimmed avatar composites
    // translucently instead of staying fully opaque. The atomicCompSwap
    // winner still owns the pixel, so nothing behind the front surface
    // shines through.
  '          float finalAlpha = clamp(uAlpha, 0.0, 1.0);'#10 + '          outA = finalAlpha;'#10 +
    // Biomech scale plates: the disc-local uv tilts the world normal into a
    // curved plate; scaleLayer (matching the depth-key offset) picks the
    // gold-bronze contrast (0) or the primary/accent-over-obsidian tint
    // (1 / 2) - the main scale ground follows uFaceColor (the user's head
    // colour) with a deep obsidian shadow, while the bright contrast
    // scales read as dark gold-bronze instead of glaring silver.
    // shoulderMask keeps up-facing shoulder normals from catching the
    // room-fixed specular, and edgeMask darkens the rim into the seam
    // between overlapping plates.
  '          if (uHoloStyle == 7 && !innerCore) {'#10 + '            uint scaleLayer = (idx * 7u) % 3u;'#10 + '            float edgeMask = 1.0 - smoothstep(0.62, 0.98, r);'#10 + '            vec3 scaleN = normalize(N + vec3(uv.x * 0.72, uv.y * 0.72, 0.25));'#10 + '            float shoulderMask = smoothstep(-0.78, -0.55, N.y);'#10 + '            vec3 scaleKeyDir = normalize(vec3(0.12, -0.32, 0.94));'#10 + '            float ndlPlate = clamp(dot(scaleN, vec3(0.0, -0.22, 0.97)), 0.0, 1.0);'#10 +
  '            float plateSpec = pow(max(dot(scaleN, scaleKeyDir), 0.0), 26.0) * shoulderMask;'#10 + '            vec3 plateCol;'#10 + '            vec3 plateObsidian = mix(vec3(0.03, 0.035, 0.055), uFaceColor.rgb, 0.35) * vec3(0.5);'#10 + '            if (scaleLayer == 0u) {'#10 + '              plateCol = mix(col.rgb, vec3(0.72, 0.56, 0.24) * (0.55 + 0.45 * ndlPlate), 0.82);'#10 + '              plateCol += uAccentColor.rgb * 0.08 * (0.5 + 0.5 * sin(uTime * 1.6 + float(idx) * 0.71));'#10 +
  '              plateCol += plateSpec * mix(vec3(0.95, 0.97, 1.0), uAccentColor.rgb, 0.20) * 1.20;'#10 + '            } else {'#10 + '              plateCol = mix(col.rgb, mix(plateObsidian, uAccentColor.rgb, 0.30 + 0.70 * ndlPlate), 0.85);'#10 + '              plateCol += plateSpec * mix(vec3(0.85, 0.92, 1.0), uAccentColor.rgb, 0.35) * 0.85;'#10 + '            }'#10 + '            outRGB = clamp(plateCol * edgeMask, 0.0, 1.0) * finalAlpha;'#10 + '          } else {'#10 + '            outRGB = clamp(col.rgb, 0.0, 1.0) * finalAlpha;'#10 + '          }'#10 + '        }'#10 +
'      } else {'#10 + '        a = clamp((core + glow) * baseIntensity, 0.0, 1.0);'#10 + '        if (a <= 0.004) continue;'#10 + '        src = vec4(col.rgb * a, a);'#10 +
{$IFDEF MSWINDOWS}
'        dst = imageLoad(uOutput, px);'#10 +
{$ELSE}
'        dst = imageLoad(uInput, px);'#10 +
{$ENDIF}
'        outA = clamp(max(dst.a, src.a) + min(dst.a, src.a) * 0.25, 0.0, 1.0);'#10 + '        outRGB = clamp(max(dst.rgb, src.rgb) + min(dst.rgb, src.rgb) * 0.25, 0.0, outA);'#10 + '      }'#10 + '      imageStore(uOutput, px, vec4(outRGB, outA));'#10 + '    }'#10 + '  }'#10 + '}';


//==============================================================================
// Construct / Destroy
//==============================================================================
constructor TSkChaos.Create(AOwner: TComponent);
var
  ExePath, DepthFile: string;
begin
  inherited Create(AOwner);
  Width := CHAOS_WIDTH;
  Height := CHAOS_HEIGHT;
  FState := csIdle;
  FScaleFactor := 0.75;
  FMouthOpen := 0.15;
  FEyeOpeness := 1.0;
  { Auto-blink defaults to on; FBlinkPhase = 0 = eyes open. The first
    inter-blink pause starts at 3.5 s, then FNextBlinkDelay re-rolls
    naturally (1.8-6.2 s, ~18 % double blinks) - the old interval slider
    and its property are gone entirely; preset files still carrying the
    BlinkInterval key are silently ignored. The 0.38 s base duration
    keeps the eased phase curve resolvable even at the 15 FPS idle frame
    rate and varies by +-25 ms per blink. }
  FAutoBlink := True;
  FTouchEffectsEnabled := True;
  FTouchEffectStyle := tesForcefield;
  FTouchEffectColor := $FF00BFFF;
  FIdleLifeMotion := True;
  FBlinkTimer := 0;
  FBlinkPhase := 0;
  FNextBlinkDelay := 3.5;
  FDoubleBlinkPending := False;
  FBlinkDuration := 0.38;
  FCurrentBlinkDuration := 0.38;
  { Idle life: saccade timer starts mid-range so the first micro-jump does
    not fire on frame one; the blend starts at 0 so a forming avatar eases
    into its idle drift instead of snapping. The cursor seed is invalid, so
    the first real sample counts as fresh movement. Mouse force starts
    disabled (outside), velocity at rest.
      v0.7 - the gaze model's fresh fields start inert: no burst running,
    the wander machine parks in a rest pause with a short timer (the
    first free-scanning phase rolls within a second of MouseFollow going
    off) and its target at the centre, the AI override holds nothing. }
  FSaccadeTimer := 1.0 + Random * 1.5;
  FSaccadeTargetX := 0;
  FSaccadeTargetY := 0;
  FSaccadeBurstLeft := 0;
  FWanderMode := 2;
  FWanderModeTimer := 0.6 + Random * 0.8;
  FWanderSaccadeLeft := 0;
  FWanderSpeed := 1.0;
  FWanderTargetX := 0;
  FWanderTargetY := 0;
  FLastCursorPos := Point(-99999, -99999);
  FMouseStillTimer := 0;
  FIdleBlend := 0;
  FMouseLocalX := -9999;
  FMouseLocalY := -9999;
  FMouseVelX := 0;
  FMouseVelY := 0;
  FMouseInside := False;
  { Screen geometry cache: invalid until the first Draw / ParentChanged
    refresh; the render thread's bounds test simply reports "outside"
    for those early frames. }
  FScreenOrigin := Point(0, 0);
  FControlW := 0;
  FControlH := 0;
  { No mesh loaded yet, so there are no per-part colour overrides. }
  FPartColors := nil;
  FEmotionMode := emNeutral;
  FAccentColor := $FF00BFFF;
  FFaceColor := $FF00BFFF;
  FEyeColor := $FF00BFFF;
  FMouthColor := $FF00BFFF;
  FMouthState := msMin;
  FEyeState := esOpen;
{$IFDEF MSWINDOWS}
  FHighlightActive := False;
{$ENDIF}
{$IFDEF MSWINDOWS}
  { Alive highlighter entity for the organic overlay; tinted from the
    accent colour and advanced / drawn by the full-desktop overlay control
    through RenderHighlighterOverlay (this control is too small to host
    it without clipping the entity at its edges). }
  FHighlighter := TAliveHighlighter.Create;
  FHighlighter.Color := FAccentColor;
{$ENDIF}
  {$IFDEF MSWINDOWS}
  FParticleBudget := DEFAULT_PARTICLE_BUDGET;
  {$ELSE}
  {   v0.53 - mobile default: ~120k keeps the GLES 3.1 compute dispatch,
    the SSBO upload and the splat loop inside a phone's thermal envelope
    (MOBILE_PARTICLE_BUDGET); desktop keeps the unchanged 250k default. }
  FParticleBudget := MOBILE_PARTICLE_BUDGET;
  {$ENDIF}
  { uChaosLevel stays wired for the legacy depth-map shader; with no UI
    knob the drift level is fixed at 0 = none. }
  FChaosLevel := 0.0;
  FParticleCount := 0;
  FPBOIndex := 0;
  FPBOHasData := False;
  FGLReady := False;
  FGLFailed := False;
  FDepthMap := nil;
  FLastTime := 0;
  FClearProgram := 0;
  ExePath := ExtractFilePath(ParamStr(0));
  DepthFile := ExePath + 'depthmap.png';
  if FileExists(DepthFile) then
    LoadDepthMap(DepthFile);

  { Holographic style + live-control defaults. Hologram is the baseline
    look for every source; the controls panel switches styles live. }
  FHoloStyle := hsHologram;
  { Per-style appearance slots start from the built-in defaults; the head
    preset load pass (LoadPresetFromFile) overwrites them with the head's
    own [StylePreset_x] sections. }
  FStylePresets := STYLE_PRESET_DEFAULTS;
  FSourceType := srcDepthMap;
  FStepFilter := 1;
  FParticleSize := 1.0;
  FGlowIntensity := 1.0;
  { Eye brightness default 1.0 = neutral (the shader's uEyeBrightness
    multiplier at 1 leaves the blink-dimmed eye intensity unchanged). }
  FEyeBrightness := 1.0;
  { Per-style eye tuning defaults: size 1.0 = neutral, alpha 1.0 = fully
    visible; style presets may override both live. }
  FEyeSize := 1.0;
  FEyeAlpha := 1.0;
  { Eye style default 0 = the eyes follow HoloStyle. }
  FEyeStyle := 0;
  { Full eye sphere visible by default. }
  FEyeFrontRatio := 1.0;
  { Speech forcefield default mouth height 0.09: sits just under the
    0.21 lip split used by the jaw deformation, matching a full head
    .glb; bust models raise it via the panel's Mouth Y slider. }
  FSpeechYOffset := 0.09;
  {   - lip-slit forcefield defaults: 0.45 impulse strength (the
    3400-class push scaled down to a natural lip parting) and 0.24 slit
    width (the 0.06 / width X-scale that matches a human mouth). }
  FMouthForce := 0.45;
  FMouthWidth := 0.24;
  {   - LLM master switch defaults to ON; the panel's Enable AI
    (LLM Chat) checkbox mirrors it into ai.ini [AI] Enabled. }
  FAiEnabled := True;
  FAllowMrxControl := True;
  FAllowMouseControl := True;
  FAllowSedaiAudio := True;
  FAllowTinySoundFont := True;
  FAllowOpenRGB := True;
  { Local in-process Llama backend defaults (see the field block): GPU
    offload on, 4 CPU threads - TYutaniLlama's own constructor defaults. }
  FLlamaUseGPU := True;
  FLlamaThreads := 4;
  FRimLightStrength := 1.0;
  FHoloAlpha := 0.85;
  FJitterAmount := 0.4;
  { Softness 0.40 keeps the legacy glow-kernel falloff fraction and rim
    power 2.0 reproduces the squared falloff, so the outer shell starts
    visually identical to the fixed constants. The inner core starts
    dimmer and denser so the brain reads behind the eyes without
    over-glowing. }
  FSoftness := 0.40;
  FRimPower := 2.0;
  FInnerGlow := 0.55;
  FInnerParticleSize := 1.20;
  FInnerSoftness := 0.45;
  FInnerRimPower := 2.20;
  FHoloProgram := 0;
  FMeshScale := 1.0;
  FMeshFlipY := True;
  FActiveSequence := -1;
  FAnimTime := 0;
  FInnerCore := False;
  { Inner-core defaults: a 0.48-scaled core lifted 12 px toward the crown so
    a brain sits inside the cranium, capped at 40k points so the shell keeps
    the larger share of the combined budget. The X / Z offsets start at 0 -
    the core is centred horizontally and in depth unless the user moves it. }
  FInnerCoreScale := 0.48;
  FInnerCoreOffsetY := -12.0;
  FInnerCoreOffsetX := 0.0;
  FInnerCoreOffsetZ := 0.0;
  FInnerCoreBudget := 40000;
  FInnerCoreStartIdx := 0;
  FInnerCoreCount := 0;
  { Mesh++ attachments start empty; the panel's Mesh++ tab and the preset
    load fill the list. }
  FAttachments := nil;
  { Package D - mesh rotation defaults: 0 degrees on every axis = the
    loader's own orientation. Sketchfab .glb exports that arrive
    pre-rotated get straightened via the Mesh tab sliders instead of a
    re-export. }
  FHeadRotX := 0.0;
  FHeadRotY := 0.0;
  FHeadRotZ := 0.0;
  FCoreRotX := 0.0;
  FCoreRotY := 0.0;
  FCoreRotZ := 0.0;

  { Adaptive idle FPS: 50 FPS while the avatar speaks / animates / morphs,
    dropping to 25 FPS after three seconds of silence. Exposed on the base
    class so it can be fine-tuned at runtime. }
  AdaptiveFPS := True;
  ActiveTargetFPS := 50;
  IdleTargetFPS := 25;
  IdleTimeoutSec := 3.0;
  FNeckPivotRatio := 0.70;
  FContextBound := False;
  { Offscreen buffer starts at the default CHAOS dims; the pending pair
    only diverges once a mesh load / resize requests a different size. }
  FBufW := CHAOS_WIDTH;
  FBufH := CHAOS_HEIGHT;
  FPendingBufW := CHAOS_WIDTH;
  FPendingBufH := CHAOS_HEIGHT;
  FBufResizePending := False;
  { Dragging is off by default: the avatar sits click-through until the
      user asks for interactive placement. }
  FDragMode := False;
  FDragging := False;
  FSavedClickThrough := False;
  FLoadingPreset := False;

  { Startup restore: last.ini remembers the most recently saved or loaded
    preset, and when it still points at an existing file it replaces the
    demo-asset probe entirely, so the saved mesh loads once instead of
    being loaded only to be replaced. A corrupt preset falls back to the
    probe, keeping the app-always-starts guarantee. }
  FStartupPresetLoaded := False;
  FHasPendingStartupPlacement := False;
  { AI / voice defaults: nothing audio is created until the panel activates
    it (both toggles stay False; the pipeline is built on demand). The
    gesture springs start at rest. }
{$IFDEF MSWINDOWS}
  FAIClient := nil;
  FVoicePipeline := nil;
  {   - STT engine defaults: the classic Vosk fast streaming recognizer
    with the whisper settings inert ('auto' language, GPU on for the
    whisper path); the panel pushes the ai.ini [Voice] picks onto these
    before every pipeline activation. }
  FSttEngine := sttVosk;
  FWhisperModelFile := '';
  FWhisperLanguage := 'auto';
  FWhisperUseGPU := True;
  FActiveSttEngine := sttVosk;
  FActiveWhisperModelFile := '';
  FActiveWhisperLanguage := '';
  FActiveWhisperUseGPU := False;
{$ENDIF}
  FVoiceTtsEnabled := False;
  FVoiceSttEnabled := False;
  FPendingVoiceActivation := False;
  FVoiceStatusText := 'Idle';
  {   - configurable wake word: comma-separated list ('chaos' default;
    'chaos, computer, hey chaos' works too), '' disables the filter (every
    utterance reaches the AI). WakeWordAlways forces the word even while
    awake; the default (False) listens directly when the avatar is awake /
    active and only demands the word to WAKE the sleeping states. Both are
    pushed from the panel's Voice tab through ai.ini [Voice]. }
  FWakeWord := 'chaos';
  FWakeWordAlways := False;
{$IFDEF MSWINDOWS}
  {   - webcam: the module itself is cheap (locks + events, no device is
    touched until Start) so it always exists; FaceFollowEnabled /
    AutoCamWatch state arrive from ai.ini through ApplyAiSettingsToChaos /
    the panel toggles. Face-follow blend starts detached (0). }
  FWebcam := TYutaniWebcam.Create;
{$ENDIF}
  FAutoCamWatchEnabled := False;
  FAutoCamWatchIntervalSec := 60;
  FFaceFollowBlend := 0;
  FFaceTargetX := 0;
  FFaceTargetY := 0;
  FWebcamShutdownIssued := False;
  FGestureVelX := 0;
  FGestureVelY := 0;
  FGestureOffsetX := 0;
  FGestureOffsetY := 0;
  FShakeOscAmp := 0;
  FShakeOscTime := 0;
  FShakeOscDur := 0;
  {   v0.7 - organic shake character starts at the old fixed values
    (2.5 Hz, +1 direction); the first real [shake] re-rolls both. }
  FShakeOscFreq := 2.5;
  FShakeOscDir := 1.0;
  {   - confirmation engine + gaze override + mood accents start inert:
    no pending action, gaze fully on the normal tracking, tint strength 0
    keeps the preset colours untouched. }
  FPendingActionId := '';
  FPendingActionArg := '';
  FPendingExpireTick := 0;
  FCloseAfterSpeak := False;
  FGazeOverrideActive := 0;
  FGazeOverrideTimer := 0;
  FGazeTargetX := 0;
  FGazeTargetY := 0;
  {   v0.7 - glitch burst starts disarmed; the default duration matches
    TriggerGlitch's parameter so a zero-length call can never divide by
    zero in UpdateGlitch. }
  FGlitchAmount := 0;
  FGlitchDuration := 0.45;
  FMoodAccentTint := $FF00BFFF;
  FMoodTintStrength := 0;
  FMoodTintTimer := 0;
  FMoodTintTargetStrength := 0;
  FMouthAutoTarget := 0;
  { Eye / hover state: eyes start centred, the hover alpha multiplier starts
    fully visible, both auto-dim and highlighter mouse-follow opt in from
    the UI / presets. }
  FSaccadeX := 0;
  FSaccadeY := 0;
  FCursorLookX := 0;
  FCursorLookY := 0;
  FCurrentHoverAlphaMul := 1.0;
  FAutoDimOnHover := False;
  FHighlightFollowMouse := False;
  FCustomEyePartName := '';
  { Info / Debug live log: guard + ring buffer live for the whole lifetime,
    so even the earliest GL-init log lines survive; GPU detection fills the
    snapshot fields right after InitOffscreenGL (see RenderEffect). }
  FDebugLogLock := TObject.Create;
  FDebugLog := TList<string>.Create;
  FDebugLogSerial := 0;
  FGpuInfoText := '';
  FGpuRecommendedParticles := 0;
  FActiveVoskModelDir := '';
  FActivePiperVoice := '';
{$IFDEF MSWINDOWS}
  {   - Paket B: system senses stack (created here, polled from the render
    thread in RenderEffect; the object owns its interval timers and locks
    itself), touch poke state starts cold (cursor outside, threshold
    pre-rolled so the first touch-in counts toward a fresh random trigger)
    and the pending speaker id starts at the first voice. }
  FSystemSenses := TYutaniSystemSenses.Create;
{$ENDIF}
  FSensesContextSec := 0;
  FStartupGreeted := False;
  FStartupGreetAtMS := 0;
  FMouseOverAvatar := False;
  FTouchDurationSec := 0;
  FNextTouchTriggerSec := 2.0 + Random * 3.5;
  FTouchCooldownUntilMS := 0;
  FMouseNormX := 0;
  FMouseNormY := 0;
  FOnAvatarTouched := nil;
  FPendingSpeakerId := 0;
  AppendDebugLog('TSkChaos created - GL context + GPU detection pending');
  FDataLock := TCriticalSection.Create;
  try
    FStartupPresetLoaded := LoadLastStartupPreset;
  except
    FStartupPresetLoaded := False;
  end;
  if not FStartupPresetLoaded then
  begin
    { Probe the curated demo meshes shipped beside the executable and load the
      first one found. A corrupt or unsupported file falls back silently to
      the depth-map path so the app still starts. }
    FAutoMeshFile := ProbeAutoAsset;
    if FAutoMeshFile <> '' then
    begin
      try
        { Fit the mesh into the actual control size instead of a fixed world
          radius: the avatar control is only 236x252, so a radius of 150 made
          the cloud span ~300 units and the head was clipped at the top. }
        LoadMeshFile(FAutoMeshFile, Min(Width, Height) * 0.45, 1, 120000);
        { The load above auto-applied this mesh's own preset, which also
          restored the overlay placement; the flag keeps the host form
          from stamping its default corner position over that restore. }
        FStartupPresetLoaded := FileExists(GetAutoPresetPath);
      except
        FAutoMeshFile := '';
        FSourceType := srcDepthMap;
      end;
    end;
  end;
end;

destructor TSkChaos.Destroy;
begin
  { Tear the voice pipeline down before the base control dies: it owns audio
    threads whose callbacks must never touch a half-destroyed avatar. The AI
    client is a plain TComponent - freeing it here is enough. }
  { A background piper init may still be INSIDE SetupVoicePipeline while the
    app tears down. Set the unit-level shutdown flag under the SAME lock the
    background init holds: either the task finished before we got the lock
    (pipeline is safe to free below), or it waits and then sees the flag /
    the freed avatar and bails out before touching anything. The lock
    object is UNIT-level (implementation var), so no dangling-monitor risk -
    it outlives every avatar instance. }
  TMonitor.Enter(VoiceInitLock);
  try
    VoiceInitShuttingDown := True;
  finally
    TMonitor.Exit(VoiceInitLock);
  end;
{$IFDEF MSWINDOWS}
  FreeAndNil(FVoicePipeline);
  FreeAndNil(FAIClient);
{$ENDIF}
  {   - webcam first, before the locks below die: ShutdownAndWait flags the
    module, waits for in-flight capture sessions (the background "look at
    me" / auto-glance threads bracket themselves with BeginSession /
    EndSession), Stop disconnects the driver and JOINS the worker thread.
    After this no callback can reference the avatar's webcam any more. }
  FWebcamShutdownIssued := True;
{$IFDEF MSWINDOWS}
  if FWebcam <> nil then
  begin
    FWebcam.ShutdownAndWait(4500);
    FWebcam.Stop;
  end;
  FreeAndNil(FWebcam);
{$ENDIF}
{$IFDEF MSWINDOWS}
  {   - Paket B: the senses stack is a plain TObject with no threads -
    freeing it right after the pipeline / client is safe; a queued
    TThread.Queue callback may still reference Self, but those guards
    (csDestroying) ran before inherited destroyed the component. }
  FreeAndNil(FSystemSenses);
{$ENDIF}
  inherited;
  FreeAndNil(FDepthMap);
  {   v0.53 - GL teardown after the render thread joined (inherited
    destructor -> StopThread -> WaitFor): WGL / EGL symmetric cleanup. }
  CleanupGLContext;
{$IFDEF MSWINDOWS}
  FreeAndNil(FHighlighter);
{$ENDIF}
  FreeAndNil(FDataLock);
  FreeAndNil(FDebugLog);
  FreeAndNil(FDebugLogLock);
end;
{==============================================================================
  Info / Debug live log
==============================================================================}

procedure TSkChaos.AppendDebugLog(const AMsg: string);
const
  MAX_LOG_LINES = 500;
var
  Stamp: string;
begin
  { Thread-safe append with [HH:NN:SS] wall-clock stamp; called from the
    render thread (GL init / GPU detection), the audio stack's worker
    threads (fallbacks) and the AI client's queued handlers (main thread).
    Ring buffer: oldest lines drop beyond MAX_LOG_LINES so a long session
    cannot grow the list unbounded. TMonitor guards FDebugLog + serial. }
  if (FDebugLog = nil) or (FDebugLogLock = nil) then
    Exit;
  Stamp := FormatDateTime('hh:nn:ss', Now);
  TMonitor.Enter(FDebugLogLock);
  try
    FDebugLog.Add('[' + Stamp + '] ' + AMsg);
    while FDebugLog.Count > MAX_LOG_LINES do
      FDebugLog.Delete(0);
    Inc(FDebugLogSerial);
  finally
    TMonitor.Exit(FDebugLogLock);
  end;
end;

function TSkChaos.GetDebugLogText: string;
var
  I: Integer;
  SB: TStringBuilder;
begin
  { Snapshot join of the ring buffer. The panel calls this only when
    DebugLogSerial changed, so the cost stays rare; the builder avoids the
    quadratic string-concat of a naive loop. }
  Result := '';
  if (FDebugLog = nil) or (FDebugLogLock = nil) then
    Exit;
  TMonitor.Enter(FDebugLogLock);
  try
    if FDebugLog.Count = 0 then
      Exit;
    SB := TStringBuilder.Create;
    try
      for I := 0 to FDebugLog.Count - 1 do
      begin
        SB.Append(FDebugLog[I]);
        if I < FDebugLog.Count - 1 then
          SB.Append(sLineBreak);
      end;
      Result := SB.ToString;
    finally
      SB.Free;
    end;
  finally
    TMonitor.Exit(FDebugLogLock);
  end;
end;

procedure TSkChaos.ClearDebugLog;
begin
  { Panel's Clear Log button: drop every line, bump the serial so the
    Info / Debug tab's next timer tick refreshes the memo to empty. }
  if (FDebugLog = nil) or (FDebugLogLock = nil) then
    Exit;
  TMonitor.Enter(FDebugLogLock);
  try
    FDebugLog.Clear;
    Inc(FDebugLogSerial);
  finally
    TMonitor.Exit(FDebugLogLock);
  end;
end;
{==============================================================================
  AI client + voice pipeline integration
==============================================================================}

{$IFDEF MSWINDOWS}
procedure TSkChaos.EnsureAIClient(const ABaseURL, AModel, AApiKey, ASystemPrompt: string);
begin
  { On-demand creation - independent of the voice toggles: pure text chat
    must work while the whole audio stack is off, so the panel calls this
    for every config save, not only when voice is on. }
  if FAIClient = nil then
    FAIClient := TYutaniAIClient.Create(Self);
  if Trim(ABaseURL) <> '' then
    FAIClient.BaseURL := ABaseURL;
  if Trim(AModel) <> '' then
    FAIClient.Model := AModel;
  FAIClient.ApiKey := AApiKey;
  if Trim(ASystemPrompt) <> '' then
    FAIClient.SystemPrompt := ASystemPrompt;
  { Tool permission mirror: the client appends a usage hint for exactly
    the enabled tools, so the model never learns tags it may not fire. }
  FAIClient.AllowMrxControl := FAllowMrxControl;
  FAIClient.AllowMouseControl := FAllowMouseControl;
  FAIClient.AllowSedaiAudio := FAllowSedaiAudio;
  FAIClient.AllowTinySoundFont := FAllowTinySoundFont;
  FAIClient.AllowOpenRGB := FAllowOpenRGB;
  { Local in-process GGUF backend picks onto the client: forwarded on
    EVERY call (also with EnsureAIClient('', '', '', '')), so a fresh or
    recreated client always carries the panel's stored GPU / thread
    settings for the local://llama path - the selective endpoint updates
    above never touch them. }
  FAIClient.LlamaUseGPU := FLlamaUseGPU;
  FAIClient.LlamaThreads := FLlamaThreads;
  { (Re)wire the events: assignments are idempotent, and a client recreated
    after a shutdown needs them again. }
  FAIClient.OnThinking := HandleAIThinking;
  FAIClient.OnActionTag := HandleAIActionTag;
  FAIClient.OnResponse := HandleAIResponse;
  FAIClient.OnError := HandleAIError;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.AskAI(const AText: string);
var
  MrxCmd: string;
begin
  if Trim(AText) = '' then
    Exit;
  {   - LLM master switch: while AiEnabled is False the request is
    dropped BEFORE the client fires, so offline demos never surface
    HTTP-429 quota errors. The log records the gate so a silent chat is
    diagnosable. SpeakVoice / Direct Speak are NOT gated - pure TTS keeps
    working with the LLM off. }
  if not FAiEnabled then
  begin
    AppendDebugLog('AI request ignored (LLM disabled): "' + Copy(Trim(AText), 1, 80) + '"');
    Exit;
  end;
  {   - MRX Player direct trigger (voice AND chat, one place): 'mrx play',
    'mrx stop', 'mrx vollbild', 'mrx suche <titel>', 'mrx lautstärke 40'
    ... fire the matching UDP command straight away and return - no LLM
    round-trip, no quota, instant reaction. The detection is the SAME
    phrase list MrxCommandFromText uses for the [mrx:<command>] tag path,
    so both channels behave identically. Only a hit with a non-empty
    command intercepts; anything else ('was ist mrx?') flows on to the AI
    so questions ABOUT the player are still answered by the model. }
  if Pos('mrx', LowerCase(AText)) > 0 then
  begin
    MrxCmd := MrxCommandFromText(AText);
    if (MrxCmd <> '') and (not FAllowMrxControl) then
    begin
      { Permission gate: the command is dropped and the turn flows on to
        the LLM, which can still answer the request as a chat line. }
      AppendDebugLog('MRX direct trigger ignored (MRX control disabled): ' + MrxCmd);
      MrxCmd := '';
    end;
    if MrxCmd <> '' then
    begin
      AppendDebugLog('MRX direct trigger: ' + MrxCmd);
      if SendMrxUdpCommand(MrxCmd) then
        SpeakVoice('Order transmitted.')
      else
        AppendDebugLog('MRX UDP send failed (WinSock down or unreachable)');
      NotifyActivity;
      Exit;
    end;
  end;
  { The AI is usable without any voice/audio stack: EnsureAIClient creates
    the client on demand with the last-saved endpoint configuration. }
  if FAIClient = nil then
    EnsureAIClient('', '', '', '');
  if FAIClient = nil then
    Exit;
  {   - Webcam vision trigger (voice AND chat, one place): "schau mich an",
    "guck mich an", "sieh mich an", "look at me", "who am i", "wie sehe
    ich aus" ... route the turn through AskAIWithWebcam - the camera takes
    exactly one snapshot (starting/stopping on demand, LED blinks for the
    picture only) and the text goes out together with the image as a
    multimodal SendPromptWithScreenshot request. A failed capture degrades
    to the plain text path inside. }
  if WantsWebcamVision(AText) then
  begin
    AskAIWithWebcam(AText);
    Exit;
  end;
  FVoiceStatusText := 'Thinking';
  AppendDebugLog('AI request: "' + Copy(Trim(AText), 1, 120) + '" (model: ' + FAIClient.Model + ')');
  FAIClient.AskAsync(AText);
  NotifyActivity;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.WantsWebcamVision(const AText: string): Boolean;
const
  {   - on-demand cam phrases (voice + chat trigger, spec list plus the
    natural companions). Substring match on the lower-cased text, exactly
    like the sidebar's screen-vision detector - STT output and typed chat
    are plain prose and a word-boundary check would miss 'an?' or 'mir,'. }
  PHRASES: array[0..9] of string = ('schau mich an', 'guck mich an', 'sieh mich an', 'schau in die kamera', 'guck in die kamera', 'siehst du mich', 'look at me', 'look at the camera', 'who am i', 'wie sehe ich aus');
var
  XLow: string;
  I: Integer;
begin
  XLow := LowerCase(Trim(AText));
  for I := Low(PHRASES) to High(PHRASES) do
    if Pos(PHRASES[I], XLow) > 0 then
      Exit(True);
  Result := False;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.AskAIWithWebcam(const AText: string);
begin
  {   - multimodal webcam turn. The capture (camera start -> one fresh
    frame -> stop, up to ~3.5 s on a cold driver) must never block the
    main thread, so it runs on an anonymous thread; the AI request itself
    is marshalled back through TThread.Queue so the client sees exactly
    the same (main-thread) calling convention as AskAsync turns. The
    queue closure re-reads the GLOBAL avatar (GChaos, nil'ed early in the
    host's FormDestroy) instead of the captured Self, so a shutdown can
    never fire the request into a half-destroyed avatar. }
  AppendDebugLog('AI request routed through webcam vision: "' + Copy(Trim(AText), 1, 90) + '"');
  FVoiceStatusText := 'Cam glance...';
  TThread.CreateAnonymousThread(
    procedure
    var
      Img: string;
    begin
      Img := '';
      if (FWebcam <> nil) and (not FWebcamShutdownIssued) then
        Img := FWebcam.CaptureFrameBase64(640);
      TThread.Queue(nil,
        procedure
        begin
          if FWebcamShutdownIssued or (csDestroying in ComponentState) or Application.Terminated then
            Exit;
          if FAIClient = nil then
            EnsureAIClient('', '', '', '');
          if (FAIClient = nil) or (not FAiEnabled) then
            Exit;
          if Img <> '' then
          begin
            if FSystemSenses <> nil then
              FAIClient.SystemContext := FSystemSenses.BuildAiContextSnapshot(FGpuCaps);
            FVoiceStatusText := 'Thinking';
            FAIClient.SendPromptWithScreenshot(AText, Img);
            NotifyActivity;
          end
          else
          begin
            AppendDebugLog('webcam snapshot failed - falling back to plain text request');
            FVoiceStatusText := 'Thinking';
            FAIClient.AskAsync(AText);
            NotifyActivity;
          end;
        end);
    end).Start;
end;
{$ENDIF}

procedure TSkChaos.SetAutoCamWatchIntervalSec(const Value: Integer);
begin
  { Spec window 15..300 s (default 60); the host's countdown timer picks
    the change up on its next one-second tick. }
  FAutoCamWatchIntervalSec := EnsureRange(Value, 15, 300);
end;

{$IFDEF MSWINDOWS}
procedure TSkChaos.SpeakVoice(const AText: string);
begin
  { Every direct TTS trigger (panel Test-TTS button, Direct Speak, tray menu)
    lands in the debug log - the pipeline's own TtsStart events only report
    playback, not WHO asked for it. }
  if Trim(AText) = '' then
    Exit;
  AppendDebugLog('SpeakVoice: "' + Copy(Trim(AText), 1, 80) + '"');
  { No pipeline yet (voice toggles off / first speak right after startup):
    build one on the background task instead of silently dropping the line.
    The last-activated piper voice paths drive the setup - a fresh
    ActivatePendingVoice would rebuild on those same strings anyway; the
    TTS side flips on for this speak, STT stays as-is (a speak request is
    no reason to open the microphone). The avatar keeps rendering while
    the model loads; the first syllable simply arrives seconds later. }
  if FVoicePipeline = nil then
  begin
    FVoiceTtsEnabled := True;
    ActivatePendingVoiceAsync(FActiveVoskModelDir, FActivePiperVoice);
    Exit;
  end;
  FVoicePipeline.Say(AText);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.StopSpeaking;
begin
  { Package D - Stop button on the Direct Speak tab. ASSUMPTION: the
    pipeline exposes no dedicated Stop in this unit's view, so an empty
    Say('') request is passed as the halt signal - pipelines treat an
    empty text as "nothing new to say" and drop the pending sentence.
    The guaranteed effects regardless of that: the mouth closes
    (uMouthOpen = 0 stops the lip forcefield) and the status resets to
    Idle. If the live pipeline keeps speaking through this, the remedy
    is a Stop method in Yutani.Audio.Pipeline called here - its unit is
    not part of this package's scope.
      - the synth & SoundFont tools (YutaniAudioSynth inside the pipeline
    unit) get their own hard stop here: SynthStopAll drops the pending
    chime schedule and cuts every sedai voice AND every SoundFont note
    (tsf_note_off_all), so a Stop press ends chimes as instantly as speech;
    the waveOut stream stays warm (the render thread parks itself after
    its idle timeout). Safe while no pipeline exists. }
  AppendDebugLog('StopSpeaking');
  if FVoicePipeline <> nil then
    FVoicePipeline.Say('');
  if FVoicePipeline <> nil then
    FVoicePipeline.SynthStopAll;
  FMouthOpen := 0.0;
  FVoiceStatusText := 'Idle';
  NotifyActivity;
end;
{==============================================================================
    - Paket B: system senses, startup greeting, avatar touch poke
==============================================================================}
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SendAiEvent(const AEventText: string; AWake: Boolean);
begin
  {   - Paket B: internal event bridge (MAIN thread - the render thread
    queues every call here through TThread.Queue). Refreshes the senses
    context first so the model answers against the CURRENT snapshot, then
    forwards the text through the client's SendEvent (the '[internal
    event] ' prefix marks the turn as a sensor reading). Gated on the LLM
    master switch and IsConfigured - an unconfigured / disabled setup
    simply swallows the event (logged so a silent greeting is diagnosable).
    AWake=True additionally flags the avatar as busy (thinking status) -
    used by the startup greeting, which the user sees no other UI for. }
  if Trim(AEventText) = '' then
    Exit;
  if (FAIClient = nil) or (not FAiEnabled) or (not FAIClient.IsConfigured) then
  begin
    AppendDebugLog('AI internal event skipped (disabled/unconfigured): "' + Copy(Trim(AEventText), 1, 90) + '"');
    Exit;
  end;
  if FSystemSenses <> nil then
    FAIClient.SystemContext := FSystemSenses.BuildAiContextSnapshot(FGpuCaps);
  if AWake then
    FVoiceStatusText := 'Thinking';
  AppendDebugLog('AI internal event: "' + Copy(Trim(AEventText), 1, 140) + '"');
  FAIClient.SendEvent(AEventText);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SendStartupGreeting;
begin
  {   - Paket B: one-time startup greeting, 2.5 s after the first rendered
    frame (the timer runs out on the render thread; this method is queued
    to the MAIN thread). FStartupGreeted latches once per PROCESS - a
    later Spawn (respawn after a despawn) never re-greets. The wording
    explicitly invites a dry remark on the [SYSTEM_SENSES] hardware /
    uptime AND on unusual times of day (mitten in der Nacht / 5 Uhr
    morgens), exactly as the specification demands. }
  if FStartupGreeted then
    Exit;
  FStartupGreeted := True;
  SendAiEvent('Startup complete. Greet the user briefly in character and ' + 'make a witty, natural remark based on the current [SYSTEM_SENSES] ' + 'hardware specs or uptime. You may also playfully react to unusual ' + 'times of day if the clock shows one (middle of the night / very early ' + 'morning). Keep it short - one spoken sentence plus one witty remark.', True);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.PollSystemSenses(ADeltaTime: Double);
var
  Reflex: string;
  GreetMS: UInt64;
begin
  {   - Paket B: render-thread cadence. The senses object owns its own
    interval timers, so the call itself is cheap; this wrapper only (1)
    refreshes the AI client's SystemContext once per minute, (2) drains
    the reflex event queue (state changes) to the main thread and (3)
    latches the one-shot startup greeting 2.5 s after the first frame.
    Everything AI-facing is queued - no UI / client call happens here. }
  if FSystemSenses = nil then
    Exit;
  FSensesContextSec := FSensesContextSec + ADeltaTime;
  if (FAIClient <> nil) and (FSensesContextSec >= 60.0) then
  begin
    FSensesContextSec := 0;
    FAIClient.SystemContext := FSystemSenses.BuildAiContextSnapshot(FGpuCaps);
  end;
  if FSystemSenses.Poll(FGpuCaps, Reflex) then
  begin
    AppendDebugLog('System sense reflex: ' + Reflex);
    TThread.Queue(nil,
      procedure
      begin
        if not (csDestroying in ComponentState) then
          SendAiEvent('System sensor event: ' + Reflex + '. React briefly in character if it matters; a plain nod is fine for minor blips.');
      end);
  end;
  { Startup greeting: 2.5 s after the first frame the GL init / forming
    animation is done and the avatar is visible - queue the greeting to
    the main thread exactly once. }
  if (not FStartupGreeted) and (FStartupGreetAtMS = 0) then
    FStartupGreetAtMS := UInt64(GetTickCount64) + 5500;
  if (not FStartupGreeted) and (UInt64(GetTickCount64) >= FStartupGreetAtMS) then
  begin
    FStartupGreeted := True;
    TThread.Queue(nil,
      procedure
      begin
        if not (csDestroying in ComponentState) then
          SendStartupGreeting;
      end);
  end;
end;
{$ENDIF}

procedure TSkChaos.UpdateTouchPoke(ADeltaTime: Double; const ALocal: TPointF; AInsideControl: Boolean);
var
  OverAvatar: Boolean;
  RelX, RelY: Double;
  ZoneName: string;
  Duration: Double;
begin
  {   - Paket B: touch poke accumulation (RENDER thread, right beside the
    touch force field sample). "Over the avatar" = the cursor is inside
    the control AND touch effects are active - the same availability the
    shader's force field sees, so the poke feel and the AI trigger share
    one truth. The unbroken duration counts up from the touch-in; leaving
    the avatar resets it to 0 and re-rolls the next randomized trigger
    (2.0 + R * 3.5 s). Once the threshold is reached - and outside the
    >= 15 s cooldown - the zone is classified from the cursor position
    relative to the control centre:
      eye: |RelX| in 0.12..0.48 and RelY in -0.32..-0.05 (upper/middle
           eye band, RelY negative = above the centre),
      face: anything else on the hologram.
    The event is queued to the MAIN thread (OnAvatarTouched), where the
    host forwards it to the AI - never directly from this thread. }
  OverAvatar := AInsideControl and FTouchEffectsEnabled and (FState in [csForming, csActive]);
  if (FControlW > 0) and (FControlH > 0) then
  begin
    FMouseNormX := (ALocal.X - FControlW * 0.5) / (FControlW * 0.5);
    FMouseNormY := (ALocal.Y - FControlH * 0.5) / (FControlH * 0.5);
  end;
  if OverAvatar then
  begin
    if not FMouseOverAvatar then
    begin
      { Fresh touch-in: duration starts at zero, the trigger threshold
        re-rolls (2.0 + R * 3.5 s). }
      FMouseOverAvatar := True;
      FTouchDurationSec := 0;
      FNextTouchTriggerSec := 2.0 + Random * 3.5;
    end;
    FTouchDurationSec := FTouchDurationSec + ADeltaTime;
    if (FTouchDurationSec >= FNextTouchTriggerSec) and (UInt64(TThread.GetTickCount) >= FTouchCooldownUntilMS) then
    begin
      { Classify the zone from the normalised cursor position. }
      RelX := FMouseNormX;
      RelY := FMouseNormY;
      if (Abs(RelX) >= 0.12) and (Abs(RelX) <= 0.48) and (RelY >= -0.32) and (RelY <= -0.05) then
        ZoneName := 'eye'
      else
        ZoneName := 'face';
      Duration := FTouchDurationSec;
      { Cooldown: 15 s + a random 0..5 s (spec: at least 15-20 s) so the
        AI is never poked-spammed while the user plays with the field. }
      FTouchCooldownUntilMS := UInt64(TThread.GetTickCount) + 15000 + UInt64(Trunc(Random * 5.0) * 1000);
      AppendDebugLog(Format('Avatar touched: zone %s, %.1f s', [ZoneName, Duration]));
      TThread.Queue(nil,
        procedure
        begin
          if (not (csDestroying in ComponentState)) and Assigned(FOnAvatarTouched) then
            FOnAvatarTouched(Self, ZoneName, Duration);
        end);
      { The poke is reported: the duration keeps counting (a user who
        keeps poking MAY trigger again after the cooldown), the threshold
        re-rolls so the next trigger needs a fresh random duration. }
      FTouchDurationSec := 0;
      FNextTouchTriggerSec := 2.0 + Random * 3.5;
    end;
  end
  else
  begin
    if FMouseOverAvatar then
    begin
      { Left the avatar: reset and re-roll the next trigger threshold. }
      FMouseOverAvatar := False;
      FTouchDurationSec := 0;
      FNextTouchTriggerSec := 2.0 + Random * 3.5;
    end;
  end;
end;

{$IFDEF MSWINDOWS}
function TSkChaos.GetVoiceSpeakerId: Integer;
begin
  {   - Paket B: live pipeline wins (the worker reads it per utterance);
    the field keeps the last / pending value while no pipeline exists. }
  if FVoicePipeline <> nil then
    Result := FVoicePipeline.SpeakerId
  else
    Result := FPendingSpeakerId;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SetVoiceSpeakerId(const Value: Integer);
var
  Clamped: Integer;
begin
  {   - Paket B: clamp into the loaded model's speaker range (a single-
    speaker voice pins 0), store for the next pipeline build and forward
    LIVE to a running pipeline - the panel spinner / sidebar popup take
    effect with the next utterance, no rebuild needed. }
  Clamped := Value;
  if Clamped < 0 then
    Clamped := 0;
  if (FVoicePipeline <> nil) and (FVoicePipeline.NumSpeakers > 1) and (Clamped > FVoicePipeline.NumSpeakers - 1) then
    Clamped := FVoicePipeline.NumSpeakers - 1;
  FPendingSpeakerId := Clamped;
  if FVoicePipeline <> nil then
    FVoicePipeline.SpeakerId := Clamped;
  AppendDebugLog(Format('Piper speaker id set to %d', [Clamped]));
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.GetVoiceSpeakerCount: Integer;
begin
  {   - Paket B: the live pipeline's num_speakers (from the .onnx.json
    sidecar); 1 while no pipeline exists so the panel's spinner stays
    usable before the first voice load. }
  if FVoicePipeline <> nil then
    Result := FVoicePipeline.NumSpeakers
  else
    Result := 1;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.ActivatePendingVoice(const AVoskModelDir: string = ''; const APiperVoice: string = '');
var
  AVoskModelDirBefore, APiperVoiceBefore: string;
  AWhisperFileBefore: string;
begin
  { Public entry point for the controls panel: mark the intent and try the
    setup right away with the given model paths (empty strings leave STT off
    and TTS on the SAPI fallback - text chat keeps working either way).
    Re-activation with CHANGED paths rebuilds the pipeline cleanly: the old
    pipeline keeps a loaded Vosk model / piper voice that Setup refuses to
    swap (Setup called twice raises), so a fresh instance is the only way a
    new model pick takes effect without an app restart. Same paths (panel
    re-sync at startup) keep the running pipeline untouched. The STT engine
    pick and the whisper settings join the comparison - a switch between
    Vosk and Whisper (or a changed whisper model / language / GPU pick)
    rebuilds exactly like a changed model path. }
  FPendingVoiceActivation := True;
  if FVoicePipeline <> nil then
  begin
    if SameText(FActiveVoskModelDir, AVoskModelDir) and SameText(FActivePiperVoice, APiperVoice) and
       (FActiveSttEngine = FSttEngine) and SameText(FActiveWhisperModelFile, FWhisperModelFile) and
       SameText(FActiveWhisperLanguage, FWhisperLanguage) and (FActiveWhisperUseGPU = FWhisperUseGPU) then
      Exit;
    AVoskModelDirBefore := FActiveVoskModelDir;
    APiperVoiceBefore := FActivePiperVoice;
    AWhisperFileBefore := FActiveWhisperModelFile;
    AppendDebugLog(Format('Voice pipeline re-activation: stt engine %d, vosk "%s" -> "%s", whisper "%s" -> "%s", piper "%s" -> "%s" (rebuilding)', [Ord(FSttEngine), AVoskModelDirBefore, AVoskModelDir, AWhisperFileBefore, FWhisperModelFile, APiperVoiceBefore, APiperVoice]));
    try
      FreeAndNil(FVoicePipeline);
    except
      on E: Exception do
        AppendDebugLog('Old pipeline teardown raised: ' + E.Message);
    end;
  end;
  FActiveVoskModelDir := AVoskModelDir;
  FActivePiperVoice := APiperVoice;
  FActiveSttEngine := FSttEngine;
  FActiveWhisperModelFile := FWhisperModelFile;
  FActiveWhisperLanguage := FWhisperLanguage;
  FActiveWhisperUseGPU := FWhisperUseGPU;
  if FVoiceTtsEnabled or FVoiceSttEnabled then
    SetupVoicePipeline(AVoskModelDir, APiperVoice);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.ActivatePendingVoiceAsync(const AVoskModelDir: string; const APiperVoice: string);
var
  Chaos: TSkChaos;
begin
  { Background init for the heavy part of the voice startup: the piper ONNX
    model load inside SetupVoicePipeline takes multiple seconds on large
    voices, and running that on the main thread froze the forming / spawn
    animation while the hologram appeared. TTask.Run keeps the main thread
    free so TSkChaos keeps rendering; the unit-level lock serializes this
    against a second activation request (user toggles a model pick while
    the first still loads) and against the destructor's shutdown handshake
    (see TSkChaos.Destroy). Everything the Setup touches (pipeline create,
    debug log, status text) is either its own new object or already
    thread-safe (AppendDebugLog locks), and the completion notice is
    marshalled to the main thread through TThread.Queue. }
  Chaos := Self;
  TTask.Run(
    procedure
    begin
      TMonitor.Enter(VoiceInitLock);
      try
        { Shutdown handshake: the destructor set the flag while holding the
          SAME lock, so seeing it here means the avatar is going down (or
          already gone) - bail out instead of building a pipeline that would
          attach its callbacks to a half-destroyed control. }
        if VoiceInitShuttingDown then
          Exit;
        try
          Chaos.ActivatePendingVoice(AVoskModelDir, APiperVoice);
          { Success notice on the MAIN thread (TThread.Queue, async - never
            blocking): the panel's debug log and the status label pick it
            up from there. Queued while the lock is still held so a quick
            follow-up activation cannot interleave its own log lines between
            the setup and this notice. }
          if (Chaos.FVoicePipeline <> nil) then
            TThread.Queue(nil,
              procedure
              begin
                if not Application.Terminated then
                  Chaos.AppendDebugLog('Piper TTS ready');
              end);
        except
          { Never let a background failure bubble into the RTL task wrapper;
            ActivatePendingVoice already catches Setup failures, this net
            catches anything unexpected around it. }
          on E: Exception do
            TThread.Queue(nil,
              procedure
              begin
                if not Application.Terminated then
                  Chaos.AppendDebugLog('Piper TTS background init failed: ' + E.Message);
              end);
        end;
      finally
        TMonitor.Exit(VoiceInitLock);
      end;
    end);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SetSynthSoundFontPath(const AValue: string);
begin
  {   - SF2 pick onto the avatar: ALWAYS store (a later pipeline build
    re-applies it in SetupVoicePipeline), and forward to the live pipeline
    when one exists. LoadSoundfont is thread-safe under the pipeline's synth
    lock and falls back to 8bitsf.SF2 beside the EXE for empty / vanished
    paths, so a stale ai.ini entry can never break the [synth:sf2] tags. }
  FSynthSoundFontPath := AValue;
  if (FVoicePipeline <> nil) and (Trim(AValue) <> '') then
  begin
    if FVoicePipeline.LoadSoundfont(AValue) then
      AppendDebugLog('SoundFont loaded: ' + AValue)
    else
      AppendDebugLog('SoundFont load failed (kept previous font): ' + AValue);
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SetupVoicePipeline(const AVoskModelDir, APiperVoice: string);
var
  PiperModel, PiperTokens, PiperEspeak, PiperLexicon: string;
  SttModel: string;
begin
  { Never raise out of here on missing models: a broken microphone or
    MiniAudio failure raises from Setup and is caught below, but absent
    STT / TTS files only degrade (text chat and SAPI keep working). }
  if FVoicePipeline <> nil then
    Exit;
  { Resolve the piper voice: APiperVoice may be the .onnx file itself or a
    voice folder (tokens.txt / espeak-ng-data sit beside the onnx - possibly
    one or more levels below, sherpa\vits-piper-en_US-lessac-medium\...).
    Empty strings keep TTS on the SAPI fallback. }
  PiperModel := APiperVoice;
  PiperTokens := '';
  PiperEspeak := '';
  PiperLexicon := '';
  if (PiperModel <> '') and FileExists(PiperModel) then
  begin
    { File form: resolve tokens.txt / espeak-ng-data / lexicon.txt in the
      onnx folder first, then in its parent (a single nested level covers
      the sherpa root layout where tokens sit beside the voice subfolder). }
    ResolvePiperSidecars(PiperModel, ExtractFilePath(PiperModel), PiperTokens, PiperEspeak, PiperLexicon);
  end
  else if (PiperModel <> '') and DirectoryExists(PiperModel) then
  begin
    { Folder form: find the first .onnx inside - directly or nested one
      level deeper (sherpa\vits-piper-...\voice.onnx); tokens / espeak /
      lexicon are searched beside the found onnx and up to its parent. }
    PiperModel := FindFirstOnnxNested(APiperVoice);
    if PiperModel <> '' then
      ResolvePiperSidecars(PiperModel, ExtractFilePath(PiperModel), PiperTokens, PiperEspeak, PiperLexicon)
    else
    begin
      { No onnx in the folder tree: leave TTS to the SAPI fallback. }
      PiperTokens := '';
      PiperEspeak := '';
      PiperLexicon := '';
    end;
  end;
  {   - STT model resolution by engine: the whisper engine consumes a GGML
    *.bin model FILE (WhisperModelFile, pushed by the panel from
    ai.ini [Voice] WhisperModel), the Vosk engine keeps the scanned model
    DIRECTORY (AVoskModelDir). An empty result leaves STT inactive and
    degrades exactly like a missing Vosk model. }
  if FSttEngine = sttWhisper then
    SttModel := FWhisperModelFile
  else
    SttModel := AVoskModelDir;
  if FSttEngine = sttWhisper then
  begin
    if SttModel <> '' then
      AppendDebugLog(Format('Voice pipeline setup: whisper model file "%s" (gpu: %d, language: %s)', [SttModel, Ord(FWhisperUseGPU), FWhisperLanguage]))
    else
      AppendDebugLog('Voice pipeline setup: no Whisper model file (STT off)');
  end
  else if AVoskModelDir <> '' then
    AppendDebugLog(Format('Voice pipeline setup: vosk model dir "%s"', [AVoskModelDir]))
  else
    AppendDebugLog('Voice pipeline setup: no Vosk model dir (STT off)');
  if PiperModel <> '' then
    AppendDebugLog(Format('Voice pipeline setup: piper voice "%s" (tokens: %d, espeak-ng-data: %d, lexicon: %d)', [PiperModel, Ord(PiperTokens <> ''), Ord(PiperEspeak <> ''), Ord(PiperLexicon <> '')]))
  else if APiperVoice <> '' then
    AppendDebugLog(Format('Voice pipeline setup: no .onnx found under "%s" - SAPI fallback', [APiperVoice]))
  else
    AppendDebugLog('Voice pipeline setup: no piper voice selected - SAPI fallback');
  try
    FVoicePipeline := TYutaniVoicePipeline.Create;
    FVoicePipeline.AutoReply := False;
    FVoicePipeline.OnHeard := HandleSpeechFinal;
    FVoicePipeline.OnTtsStart := HandleVoiceTtsStart;
    FVoicePipeline.OnTtsEnd := HandleVoiceTtsEnd;
    FVoicePipeline.OnError := HandleVoiceError;
    FVoicePipeline.OnFallback := HandleVoiceFallback;
    { The split toggles flow straight through: TTS-only builds engine + TTS
      (no capture device, no libvosk), STT-only builds capture + Vosk and
      answers arrive as text + gestures. }
    {   - STT engine + whisper settings BEFORE Setup: the engine pick
      decides which recognizer the pipeline builds (sttVosk = fast
      streaming, sttWhisper = whisper.cpp with GPU + language), and the
      whisper settings are consumed right at the model load inside Setup. }
    FVoicePipeline.SttEngine := FSttEngine;
    FVoicePipeline.WhisperLanguage := FWhisperLanguage;
    FVoicePipeline.WhisperUseGPU := FWhisperUseGPU;
    FVoicePipeline.Setup(SttModel, PiperModel, PiperTokens, PiperEspeak, FVoiceTtsEnabled, FVoiceSttEnabled);
    { Setup survived: report which engine combination went live (Vosk status
      comes from the pipeline's own events - the OnFallback handler logs a
      missing model / DLL - so here the success side is all we know). }
    if FVoicePipeline <> nil then
    begin
      if FVoiceSttEnabled and (FSttEngine = sttWhisper) then
      begin
        if SttModel <> '' then
          AppendDebugLog('Whisper STT active: ' + SttModel)
        else
          AppendDebugLog('Whisper STT off (no model file)');
      end
      else if FVoiceSttEnabled and (AVoskModelDir <> '') then
        AppendDebugLog('Vosk STT active: ' + AVoskModelDir)
      else if FVoiceSttEnabled then
        AppendDebugLog('Vosk STT off (no model dir)')
      else
        AppendDebugLog('STT disabled by toggle');
      if FVoiceTtsEnabled then
      begin
        if PiperModel <> '' then
          AppendDebugLog('Piper TTS active: ' + PiperModel)
        else
          AppendDebugLog('Piper TTS on SAPI fallback (no model)');
      end
      else
        AppendDebugLog('TTS disabled by toggle (answers as text + gestures)');
      {   - SF2 SoundFont: apply the configured pick (ai.ini [Tools]
        SoundFontPath / the panel's Load SF2 button) right after the build,
        so [synth:sf2] chimes have their instrument from the very first tag
        on. LoadSoundfont is thread-safe (this may run on the async voice
        task) and falls back to 8bitsf.SF2 beside the EXE when the stored
        path is empty or vanished. }
      if Trim(FSynthSoundFontPath) <> '' then
      begin
        if FVoicePipeline.LoadSoundfont(FSynthSoundFontPath) then
          AppendDebugLog('SoundFont loaded: ' + FSynthSoundFontPath)
        else
          AppendDebugLog('SoundFont load failed (kept previous font): ' + FSynthSoundFontPath);
      end;
    end;
  except
    { A hard audio failure (no microphone / MiniAudio broken) must not take
      the avatar down: drop the pipeline and report why through the status. }
    on E: Exception do
    begin
      FreeAndNil(FVoicePipeline);
      FVoiceStatusText := 'Fallback: ' + E.Message;
      AppendDebugLog('Voice pipeline setup FAILED: ' + E.Message);
    end;
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.ResolvePiperSidecars(const AOnnxPath, AOnnxFolder: string; out ATokens, AEspeak, ALexicon: string);
var
  Base, Cand: string;
  { tokens.txt / espeak-ng-data / lexicon.txt in Base, else ''. }

  procedure CheckBase;
  begin
    Cand := TPath.Combine(Base, 'tokens.txt');
    if FileExists(Cand) then
      ATokens := Cand;
    Cand := TPath.Combine(Base, 'espeak-ng-data');
    if DirectoryExists(Cand) then
      AEspeak := Cand;
    Cand := TPath.Combine(Base, 'lexicon.txt');
    if FileExists(Cand) then
      ALexicon := Cand;
  end;

var
  Parent: string;
begin
  { Sidecar search: the folder that HOLDS the .onnx first, then its parent -
    piper voices unpacked into a subfolder (vits-piper-en_US-lessac-medium\)
    keep tokens.txt / espeak-ng-data either beside the onnx, beside the
    voice folder, or both. Whichever copy exists wins; lexicon.txt is an
    accepted alternative to espeak-ng-data (sherpa-onnx accepts either). }
  ATokens := '';
  AEspeak := '';
  ALexicon := '';
  Base := AOnnxFolder;
  if Base <> '' then
    CheckBase;
  Parent := ExtractFilePath(ExcludeTrailingPathDelimiter(Base));
  if Parent <> '' then
  begin
    { Second pass over the parent only fills values the onnx folder did not
      provide, so the nearest copy always wins. }
    Base := Parent;
    if (ATokens = '') or (AEspeak = '') or (ALexicon = '') then
      CheckBase;
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.FindFirstOnnxNested(const AFolder: string): string;
var
  SR: TSearchRec;
  Sub: string;
begin
  { First .onnx DIRECTLY inside AFolder, else the first .onnx one level
    deeper in any subfolder (sherpa\vits-piper-...\voice.onnx layout).
    ('' when neither exists.) }
  Result := FindFirstOnnxInFolder(AFolder);
  if Result <> '' then
    Exit;
  if (AFolder = '') or (not DirectoryExists(AFolder)) then
    Exit;
  if FindFirst(IncludeTrailingPathDelimiter(AFolder) + '*', faDirectory, SR) = 0 then
  try
    repeat
      if (SR.Name <> '.') and (SR.Name <> '..') then
      begin
        Sub := IncludeTrailingPathDelimiter(AFolder) + SR.Name;
        Result := FindFirstOnnxInFolder(Sub);
        if Result <> '' then
          Exit;
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.FindFirstOnnxInFolder(const AFolder: string): string;
var
  SR: TSearchRec;
begin
  { First .onnx file directly inside AFolder ('' when none exists). }
  Result := '';
  if (AFolder = '') or (not DirectoryExists(AFolder)) then
    Exit;
  if FindFirst(IncludeTrailingPathDelimiter(AFolder) + '*.onnx', faAnyFile, SR) = 0 then
  try
    Result := IncludeTrailingPathDelimiter(AFolder) + SR.Name;
  finally
    FindClose(SR);
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SetVoiceTtsEnabled(const Value: Boolean);
begin
  if FVoiceTtsEnabled = Value then
    Exit;
  FVoiceTtsEnabled := Value;
  { Enabling from the panel: the pipeline is built ONLY from
    ActivatePendingVoice, which hands the REAL model paths over (INI-saved
    or freshly picked). Building an empty ('', '') pipeline here would lock
    TTS onto SAPI before the panel could supply the actual models. The
    pending flag keeps the intent so the panel's ActivatePendingVoice call
    right after the toggle loads exactly the selected piper voice. }
  if FVoiceTtsEnabled then
  begin
    FPendingVoiceActivation := True;
    if FVoiceSttEnabled or (FVoicePipeline <> nil) then
      FVoiceStatusText := 'Listening'
    else
      FVoiceStatusText := 'Voice ready';
  end
  else
    FVoiceStatusText := 'Idle';
  NotifyActivity;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SetVoiceSttEnabled(const Value: Boolean);
begin
  if FVoiceSttEnabled = Value then
    Exit;
  FVoiceSttEnabled := Value;
  { Same deferred wiring as the TTS side: ActivatePendingVoice supplies the
    real Vosk model dir right after the toggle; disabling alone keeps a
    running pipeline (text chat + TTS stay usable) - HandleSpeechFinal is
    additionally gated by FVoiceSttEnabled. }
  if FVoiceSttEnabled then
  begin
    FPendingVoiceActivation := True;
    FVoiceStatusText := 'Listening';
  end
  else
  begin
    if FVoiceTtsEnabled then
      FVoiceStatusText := 'Voice ready'
    else
      FVoiceStatusText := 'Idle';
  end;
  NotifyActivity;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleSpeechPartial(Sender: TObject; const AText: string; AIsFinal: Boolean);
begin
  { Live partial transcription - nothing to drive yet. }
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleSpeechFinal(Sender: TObject; const AText: string; AIsFinal: Boolean);
var
  Low: string;
begin
  { Fired from the recognizer's worker thread (marshalled through the audio
    stack); the pipeline already gates MicLipSyncOnly, so recognized text
    reaching here means the user actually talked TO the avatar. }
  if (not AIsFinal) or (Trim(AText) = '') then
    Exit;
  if (FVoicePipeline <> nil) and FVoicePipeline.MicLipSyncOnly then
    Exit;
  { STT toggle off: the recognizer may still run (pipeline alive for TTS),
    but recognized text must not reach the AI. }
  if not FVoiceSttEnabled then
    Exit;
  AppendDebugLog('Vosk recognized: "' + Copy(Trim(AText), 1, 120) + '"');
  {   - confirmation intercept: while a critical action is parked,
    the utterance is checked against the explicit multi-word confirmation
    phrases FIRST (a match consumes the action and never reaches the LLM -
    the answer is spoken locally, no round-trip, no quota). An explicit
    rejection ('nein' / 'abbrechen' / 'cancel' / 'no' / 'stop') drops the
    request; anything else falls through to the AI, which may still answer
    with [confirm_yes]/[confirm_no] after its own clear-check. A lone
    'ja' / 'yes' deliberately does NOT confirm - see ConfirmPendingAction. }
  if HasPendingConfirmation then
  begin
    if ConfirmPendingAction(AText) then
    begin
      SpeakVoice('Bestaetigt. Ausfuehren.');
      Exit;
    end;
    Low := LowerCase(Trim(AText));
    Low := StringReplace(Low, '!', ' ', [rfReplaceAll]);
    Low := StringReplace(Low, '.', ' ', [rfReplaceAll]);
    Low := StringReplace(Low, ',', ' ', [rfReplaceAll]);
    Low := StringReplace(Low, '?', ' ', [rfReplaceAll]);
    Low := StringReplace(Low, ';', ' ', [rfReplaceAll]);
    Low := StringReplace(Low, ':', ' ', [rfReplaceAll]);
    while Pos('  ', Low) > 0 do
      Delete(Low, Pos('  ', Low), 1);
    Low := Trim(Low);
    if (Low = 'nein') or (Low = 'no') or (Low = 'nein danke') or (Low = 'no thanks') or (Pos('abbrechen', Low) > 0) or (Pos('abbrech', Low) > 0) or (Pos('cancel', Low) > 0) or (Pos('vergiss es', Low) > 0) or (Pos('lass es', Low) > 0) or (Pos('stop', Low) = 1) or (Pos('[confirm_no]', Low) > 0) or (Pos('confirm_no', Low) > 0) then
    begin
      CancelPendingAction('user rejection');
      SpeakVoice('Abgebrochen. Ich bleibe also.');
      Exit;
    end;
  end;
  {   - configurable wake word gate: runs AFTER the confirmation intercept
    (a parked 'close' still needs its explicit yes/no words - those are not
    wake words) and BEFORE AskAI. Rules:
      * WakeWord = ''  -> filter disabled, everything passes (old behaviour).
      * Word required and matched -> if the avatar is sleeping
        (FState in [csFading, csFinished]) Spawn re-forms it first; the text
        still goes to AskAI (the wake word may be part of a sentence like
        'chaos, was ist das?').
      * Word required and NOT matched -> the utterance is ignored silently
        (one debug line) - never an AI round-trip, never a spoken reply. }
  if not PassesWakeWordGate(AText) then
  begin
    AppendDebugLog('Wake word gate: utterance ignored (no configured word in "' + Copy(Trim(AText), 1, 80) + '")');
    Exit;
  end;
  { Matched while sleeping: the word WAKES the avatar (Spawn re-forms the
    hologram) and the utterance still goes to the AI - 'chaos, was ist das?'
    both brings the hologram back AND answers the question. The state check
    happens again here because PassesWakeWordGate is also True for an
    already-awake avatar (no word needed then). }
  if (Trim(FWakeWord) <> '') and (FState in [csFading, csFinished]) then
  begin
    AppendDebugLog('Wake word matched - re-spawning the sleeping avatar');
    Spawn;
  end;
  FVoiceStatusText := 'Thinking';
  AskAI(AText);
end;
{$ENDIF}

function TSkChaos.SplitWakeWords(const AValue: string): TArray<string>;
var
  Parts: TArray<string>;
  I: Integer;
begin
  { Comma-separated list -> trimmed non-empty lower-cased entries. 'chaos,
  computer, hey chaos' becomes ['chaos','computer','hey chaos']; 'chaos'
  becomes ['chaos']; '' becomes an EMPTY array (the caller reads that as
  'filter disabled'). }
  Result := [];
  if Trim(AValue) = '' then
    Exit;
  Parts := AValue.Split([',']);
  for I := 0 to High(Parts) do
    if Trim(Parts[I]) <> '' then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := LowerCase(Trim(Parts[I]));
    end;
end;

function TSkChaos.WakeWordInText(const AText, AWords: string): Boolean;
var
  Words: TArray<string>;
  I: Integer;
  Low: string;
begin
  { True when ANY word of the comma list appears in the text (whole-word,
    case-insensitive, punctuation-tolerant). 'hey chaos' matches
    'hey chaos, wie gehts' but not 'chaosig' - the separators make it a
    word-boundary match. }
  Result := False;
  Low := LowerCase(Trim(AText));
  Low := StringReplace(Low, '!', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, '.', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, ',', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, '?', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, ';', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, ':', ' ', [rfReplaceAll]);
  Words := SplitWakeWords(AWords);
  for I := 0 to High(Words) do
    if (Pos(' ' + Words[I] + ' ', ' ' + Low + ' ') > 0) or (Low = Words[I]) then
      Exit(True);
end;

function TSkChaos.PassesWakeWordGate(const AText: string): Boolean;
var
  NeedsWord: Boolean;
  Matched: Boolean;
begin
  { The whole wake-word policy in one place, so HandleSpeechFinal (and any
    future caller) sees one truth:
      * '' list or SttEnabled off               -> pass (filter disabled).
      * WakeWordAlways=True                     -> word needed in EVERY state.
      * sleeping (csFading / csFinished)        -> word needed to wake up.
      * awake (anything else)                   -> pass, listen directly.
    The MATCH itself (WakeWordInText) is deliberately separated from the
    POLICY (this function), so a caller can reuse the matcher for other text
    channels later. Side effects stay OUT of the matcher: waking (Spawn)
    happens in HandleSpeechFinal only. }
  NeedsWord := (Trim(FWakeWord) <> '') and (FWakeWordAlways or (FState in [csFading, csFinished]));
  if not NeedsWord then
    Exit(True);
  Matched := WakeWordInText(AText, FWakeWord);
  Result := Matched;
end;

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleAIThinking(Sender: TObject);
begin
  { Slight thinking tilt while the request runs. }
  EmotionMode := emThinking;
  FGestureVelY := FGestureVelY - 0.55;
  FVoiceStatusText := 'Thinking';
  AppendDebugLog('AI request sent - waiting for response');
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleAIActionTag(Sender: TObject; const ATag: string);
begin
  AppendDebugLog('AI action tag: ' + ATag);
  {   - the unified dispatcher: gesture tags keep their exact legacy
    path (ApplyHeadGesture), the new control tags ([look_*], lifecycle,
    [open_app:<name>], [confirm_yes]/[confirm_no]) route into their
    handlers. Runs on the main thread - the AI client queues every event
    there before firing. }
  HandleAICommandTag(ATag);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleAIResponse(Sender: TObject; const ASpokenText: string);
var
  Cleaned, RemovedTags: string;
begin
  { Response arrived: strip every action-tag token ([nod], [shake], [tilt],
    [think], [alert], [neutral]) from the text - the model occasionally
    embeds them mid-sentence or at the end despite the prompt - so the TTS
    never reads bracket noise aloud. The tags are pure gesture markers: the
    AI client already fired them as action events (head gesture still runs),
    here they only would pollute the spoken text. }
  Cleaned := StripActionTags(ASpokenText, RemovedTags);
  if RemovedTags <> '' then
    AppendDebugLog('AI action tags filtered from response: ' + RemovedTags);
  { The answer ALWAYS lands in the status text, whether it is spoken or
    not - with the voice stack live the user can read along while the TTS
    talks (the label would otherwise sit at "Speaking" and hide the actual
    words); in text-only mode it is the only channel at all. }
  if Trim(Cleaned) <> '' then
    FVoiceStatusText := 'AI: ' + Trim(Cleaned);
  { Speak the cleaned text when the TTS side is live (the pipeline's
    anti-echo mutes the recognizer while it talks; STT-only setups stay
    text+gesture on purpose - no voice to play). }
  if FVoiceTtsEnabled and (FVoicePipeline <> nil) and (Trim(Cleaned) <> '') then
  begin
    FVoicePipeline.Say(Cleaned);
    AppendDebugLog('AI response (' + IntToStr(Length(Cleaned)) + ' chars) -> speaking');
  end
  else if Trim(Cleaned) <> '' then
    AppendDebugLog('AI response (text-only): ' + Copy(Cleaned, 1, 160))
  else
    FVoiceStatusText := 'Idle';
  NotifyActivity;
end;
{$ENDIF}

function TSkChaos.StripActionTags(const AText: string; out ARemoved: string): string;
var
  I, Start: Integer;
  TagLower: string;
const
  TAG_NAMES: array[0..5] of string = ('neutral', 'nod', 'shake', 'tilt', 'think', 'alert');
begin
  { Remove EVERY bracketed action-tag token from anywhere in the text
    (start / middle / end), collapsing the leftover double spaces. ARemoved
    collects the tags for the debug log. Non-tag brackets ([quote], [1])
    stay untouched - only the six known gesture tags are TTS noise. }
  Result := AText;
  ARemoved := '';
  Start := 0;
  { WHILE loop instead of for-to: the body writes I := Start - 1 after a
    Delete so the scan restarts at the same spot and overlapping tags are
    caught - a for-loop variable cannot be assigned (compiler E2081). }
  I := 1;
  while I <= Length(Result) do
  begin
    if Result[I] = '[' then
      Start := I
    else if (Result[I] = ']') and (Start > 0) then
    begin
      if (I - Start) > 1 then
      begin
        TagLower := LowerCase(Copy(Result, Start + 1, I - Start - 1));
        if (TagLower = 'neutral') or (TagLower = 'nod') or (TagLower = 'shake') or (TagLower = 'tilt') or (TagLower = 'think') or (TagLower = 'alert') then
        begin
          if ARemoved <> '' then
            ARemoved := ARemoved + ', ';
          ARemoved := ARemoved + TagLower;
          Delete(Result, Start, I - Start + 1);
          { Deleting shifts everything left: restart the scan from the same
            position so overlapping tags ('] [nod] [nod]') are caught too. }
          I := Start - 1;
        end;
      end;
      Start := 0;
    end;
    Inc(I);
  end;
  Result := Trim(Result);
  while Pos('  ', Result) > 0 do
    Delete(Result, Pos('  ', Result), 1);
end;

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleAIError(Sender: TObject; const AErrorMsg: string);
begin
  { The exact failure reason stays visible on the panel's status label. }
  FVoiceStatusText := 'Fallback: ' + AErrorMsg;
  AppendDebugLog('AI request error: ' + AErrorMsg);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleVoiceTtsStart(Sender: TObject; const AMsg: string);
begin
  { Debug-log EVERY TTS start: a failure in AttachEngine or SpeakViaSherpa
    otherwise stays invisible (the "logged speaking but nothing audible"
    case - now the log shows whether playback really began). }
  AppendDebugLog('TTS started');
  FVoiceStatusText := 'Speaking';
  NotifyActivity;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleVoiceTtsEnd(Sender: TObject; const AMsg: string);
begin
  AppendDebugLog('TTS finished');
  FVoiceStatusText := 'Idle';
  {   - confirmed [close]: the farewell finished, now the clean exit
    runs (preset save -> despawn scanline -> Application.Terminate from
    the csFinished transition). The queue keeps QuitAfterDespawn on the
    main thread even if a pipeline worker ever fires this event there
    directly. }
  if FCloseAfterSpeak then
  begin
    FCloseAfterSpeak := False;
    AppendDebugLog('Close-after-speak: quitting now');
    TThread.Queue(nil,
      procedure
      begin
        QuitAfterDespawn;
      end);
  end;
  NotifyActivity;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleVoiceError(Sender: TObject; const AMsg: string);
begin
  { EVERY TTS error goes to the debug log too (AttachEngine /
    ma_sound_start failures live here) - the status label alone rotates
    away, the log keeps the reason for diagnosis. }
  AppendDebugLog('TTS error: ' + AMsg);
  FVoiceStatusText := 'Fallback: ' + AMsg;
  NotifyActivity;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleVoiceFallback(Sender: TObject; const AMsg: string);
begin
  FVoiceStatusText := 'Fallback: ' + AMsg;
  AppendDebugLog('Voice fallback: ' + AMsg);
end;
{$ENDIF}

procedure TSkChaos.ApplyHeadGesture(const ATag: string);
var
  LowTag: string;
begin
  { Soft damped spring impulses on the head rotation around the neck pivot
    (FGestureOffset* chase 0, the velocities carry the impulse). Amplitudes
    stay small so the look-at tracking keeps dominating. }
  LowTag := LowerCase(ATag);
  { v0.6.1 - nod / shake / tilt fire at 4x the old impulse (1.1 -> 4.4,
    1.35 -> 5.4, 0.7 -> 2.8): the critically-damped spring turns the extra
    velocity into a proportionally deeper excursion while the settling
    time stays under a second. }
  if LowTag = 'nod' then
  begin
    FGestureVelY := FGestureVelY - 4.4;
    //EmotionMode := emNeutral;
  end
  else if LowTag = 'shake' then
  begin
    { v0.6.1 - the spring alone dies within one dip, so [shake] arms a
      dedicated damped sinus on top. UpdateGestureSprings integrates it.
        v0.7 - organic shake: every start re-rolls the oscillator's whole
      character so no two shakes look identical - frequency 2.1 + r * 0.8
      Hz (2-3 swings either way), amplitude 0.42 + r * 0.22, duration
      0.95 + r * 0.35 s, start direction +1 / -1 (the kick impulse AND
      the sinus share it, so the first swing always matches the kick) -
      plus a light vertical nick share on FGestureVelY (±0.35), because
      a human "no" carries a bit of chin dip while swinging. }
    FShakeOscDir := 1.0;
    if Random < 0.5 then
      FShakeOscDir := -1.0;
    FGestureVelX := FGestureVelX - 5.4 * FShakeOscDir;
    FGestureVelY := FGestureVelY + (Random * 2 - 1) * 0.35;
    FShakeOscFreq := 2.1 + Random * 0.8;
    FShakeOscAmp := 0.42 + Random * 0.22;
    FShakeOscDur := 0.95 + Random * 0.35;
    FShakeOscTime := 0;
   // EmotionMode := emNeutral;
  end
  else if LowTag = 'tilt' then
  begin
    FGestureVelX := FGestureVelX + 2.8;
   // EmotionMode := emNeutral;
  end
  else if LowTag = 'think' then
  begin
    FGestureVelX := FGestureVelX + 0.45;
    FGestureVelY := FGestureVelY - 0.3;
    EmotionMode := emThinking;
  end
  else if LowTag = 'alert' then
  begin
    FGestureVelY := FGestureVelY - 0.9;
    EmotionMode := emAlert;
  end;
  NotifyActivity;
end;
{==============================================================================
    - AI autonomy: confirmation engine, look overrides, desktop actions
==============================================================================}

{$IFDEF MSWINDOWS}
procedure TSkChaos.RequestConfirmation(const AActionId, AActionArg, AQuestionText: string; ATimeoutSec: Integer);
var
  Question: string;
begin
  { Parks a critical action and asks the multi-word confirmation question.
    A new request supersedes any parked one (the old question is void the
    moment a different action is asked for). FPendingExpireTick uses
    GetTickCount64 (ms, monotonic, immune to wall-clock changes); 0 is
    reserved as "nothing pending", hence the +1 guard. Main-thread only
    (HandleAIActionTag / HandleSpeechFinal run marshalled there). }
  if (FPendingActionId <> '') and (not SameText(FPendingActionId, AActionId)) then
    AppendDebugLog('Confirmation superseded: "' + FPendingActionId + '" replaced by "' + AActionId + '"');
  FPendingActionId := AActionId;
  FPendingActionArg := AActionArg;
  FPendingExpireTick := UInt64(GetTickCount64) + UInt64(Max(ATimeoutSec, 1)) * 1000 + 1;
  AppendDebugLog('Confirmation requested: "' + AActionId + '" (expires in ' + IntToStr(Max(ATimeoutSec, 1)) + 's)');
  { The question always carries the confirmation-phrase hint so the user
    knows exactly what to say; the appended phrase matches the words
    ConfirmPendingAction accepts ('ja bestaetigen' class). }
  Question := Trim(AQuestionText);
  if Question = '' then
    Question := 'Soll ich das wirklich tun?';
  Question := Question + ' Sag "ja bestaetigen", wenn ich das wirklich tun soll.';
  SpeakVoice(Question);
  FVoiceStatusText := 'Confirm? ' + AActionId;
  NotifyActivity;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.ConfirmPendingAction(const AUtterance: string): Boolean;
var
  Low: string;
begin
  { Multi-word confirmation ONLY. A bare 'ja' / 'yes' is deliberately
    ignored: Vosk mishears coughs, throat-clearing and background noise
    as short affirmatives far too often, so the engine demands an
    unambiguous two-word phrase (or the [confirm_yes] tag the LLM appends
    after its own clear-check). Returns True and consumes the parked
    action only when a phrase matched AND the request has not expired. }
  Result := False;
  if (FPendingActionId = '') or (FPendingExpireTick = 0) then
    Exit;
  if UInt64(GetTickCount64) > FPendingExpireTick then
  begin
    AppendDebugLog('Confirmation expired: "' + FPendingActionId + '"');
    CancelPendingAction('timeout');
    Exit;
  end;
  Low := LowerCase(Trim(AUtterance));
  if Low = '' then
    Exit;
  { Punctuation noise from the recognizer ('ja bestaetigen!') must not
    break the phrase test, so the separators fold to spaces first. }
  Low := StringReplace(Low, '!', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, '.', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, ',', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, '?', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, ';', ' ', [rfReplaceAll]);
  Low := StringReplace(Low, ':', ' ', [rfReplaceAll]);
  while Pos('  ', Low) > 0 do
    Delete(Low, Pos('  ', Low), 1);
  Low := Trim(Low);
  if (Pos('ja bestätigen', Low) > 0) or (Pos('ja bestaetigen', Low) > 0) or (Pos('ja ausführen', Low) > 0) or (Pos('ja ausfuehren', Low) > 0) or (Pos('ja bitte', Low) > 0) or (Pos('ja sicher', Low) > 0) or (Pos('yes confirm', Low) > 0) or (Pos('yes execute', Low) > 0) or (Pos('confirm action', Low) > 0) or (Pos('[confirm_yes]', Low) > 0) or (Pos('confirm_yes', Low) > 0) then
  begin
    AppendDebugLog('Confirmation accepted: "' + FPendingActionId + '"');
    { Consume FIRST (ExecuteConfirmedAction may re-park a new request),
      then run the action on this (main) thread. }
    Result := True;
    ExecuteConfirmedAction(FPendingActionId, FPendingActionArg);
    FPendingActionId := '';
    FPendingActionArg := '';
    FPendingExpireTick := 0;
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.CancelPendingAction(const AReason: string);
begin
  { Drops the parked action immediately - 'nein' / 'abbrechen' / 'cancel',
    the [confirm_no] tag, the 15-second timeout or a superseding request.
    A no-op when nothing is pending (the common case). }
  if FPendingActionId = '' then
    Exit;
  AppendDebugLog('Confirmation cancelled (' + AReason + '): "' + FPendingActionId + '"');
  FPendingActionId := '';
  FPendingActionArg := '';
  FPendingExpireTick := 0;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.HasPendingConfirmation: Boolean;
begin
  { True while a request is parked AND still inside its window; an expired
    request is dropped on the spot so the flag never lingers stale. }
  Result := (FPendingActionId <> '') and (FPendingExpireTick > 0) and (UInt64(GetTickCount64) <= FPendingExpireTick);
  if (not Result) and (FPendingActionId <> '') and (FPendingExpireTick > 0) then
    CancelPendingAction('timeout');
end;

{$IFDEF MSWINDOWS}
{$ENDIF}
procedure TSkChaos.ExecuteConfirmedAction(const AActionId, AActionArg: string);
var
  LowId: string;
begin
  { Runs the confirmed action by id. Everything here runs on the main
    thread from ConfirmPendingAction (TThread.Queue context), so FMX /
    Application calls are safe. Unknown ids simply log - the engine stays
    generic, future actions plug in as new branches. }
  LowId := LowerCase(Trim(AActionId));
  if LowId = 'close' then
  begin
    { Sarcastic farewell first, THEN the clean quit: FCloseAfterSpeak parks
      the termination until HandleVoiceTtsEnd reports the speech finished,
      so the user hears the full line while the hologram still lives. The
      fallback below (no TTS pipeline / TTS off) quits right away - there
      is no speech left to wait for. QuitAfterDespawn itself saves the
      preset, runs the despawn scanline and terminates from the csFinished
      transition, exactly like the tray menu's exit. }
    SpeakVoice('Na gut. Dann bin ich mal weg. Beeilung beim Neustarten.');
    FVoiceStatusText := 'Closing';
    if (FVoicePipeline <> nil) and FVoiceTtsEnabled then
      FCloseAfterSpeak := True
    else
      TThread.Queue(nil,
        procedure
        begin
          QuitAfterDespawn;
        end);
  end
  else if LowId = 'open_app' then
  begin
    if Trim(AActionArg) <> '' then
    begin
      AppendDebugLog('Confirmed app launch: ' + AActionArg);
      SpeakVoice('Starte ' + ChangeFileExt(ExtractFileName(AActionArg), '') + '.');
      ShellExecute(0, 'open', PChar(AActionArg), nil, nil, SW_SHOWNORMAL);
    end
    else
      AppendDebugLog('Confirmed app launch without a shortcut path - ignored');
  end
  else
    AppendDebugLog('Confirmed action has no handler: "' + AActionId + '"');
end;
{$ENDIF}

procedure TSkChaos.CommandLookDirection(const ADirection: string);
var
  LowDir: string;
begin
  { [look_*] entry (main thread): arms the gaze override target and the
    3-second hold; 'look_user' cancels immediately so the crossfade eases
    back into the mouse / user tracking. The directions are PRE-SCALED
    into look units (X * 2.2, Y * 1.5) so the gesture reads beyond the
    normal ±1.2 / ±0.9 tracking rail - same strength the old
    look-override blend applied, now baked into the target so
    LookAtNormalized's precise 1:1 mapping stays separate. The render
    thread only ever reads FGazeTargetX/Y/Timer/Active - writes here are
    plain Single / assignment-atomic, and a torn frame would merely
    soften one blend. }
  LowDir := LowerCase(Trim(ADirection));
  if LowDir = 'look_user' then
  begin
    FGazeOverrideTimer := 0;
    FGazeTargetX := 0;
    FGazeTargetY := 0;
    AppendDebugLog('Gaze override released - returning to user focus');
  end
  else
  begin
    FGazeOverrideTimer := 3.0;
    if LowDir = 'look_left' then
    begin
      FGazeTargetX := -2.2;
      FGazeTargetY := 0;
    end
    else if LowDir = 'look_right' then
    begin
      FGazeTargetX := 2.2;
      FGazeTargetY := 0;
    end
    else if LowDir = 'look_up' then
    begin
      FGazeTargetX := 0;
      FGazeTargetY := -1.5;
    end
    else if LowDir = 'look_down' then
    begin
      FGazeTargetX := 0;
      FGazeTargetY := 1.5;
    end
    else
      Exit;
    AppendDebugLog('Gaze override: ' + LowDir + ' (3s)');
  end;
  NotifyActivity;
end;

procedure TSkChaos.LookAtNormalized(AX, AY: Single; ADurationSec: Single);
begin
  {   v0.7 - AI gaze target (main thread): parks a normalized
    screen-area coordinate as the override target, clamped into
    -1.0 .. 1.0 exactly as specified, and holds it for ADurationSec
    seconds (2.5 by default). Unlike the [look_*] directions this maps
    1:1 into look units, so the gaze lands ON the requested screen area
    instead of overshooting past it. The render thread's
    FGazeOverrideActive crossfade eases the target in and (after the
    timer) back out into the cursor / wander tracking; writes are plain
    Single assignments on the main thread, atomic like every other
    gaze-override field. The AI's future [look_at:x,y] tag will parse
    its arguments straight into this entry point. }
  FGazeTargetX := EnsureRange(AX, -1.0, 1.0);
  FGazeTargetY := EnsureRange(AY, -1.0, 1.0);
  FGazeOverrideTimer := Max(ADurationSec, 0.1);
  NotifyActivity;
end;

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleClickCommand(const AArg: string);
var
  CommaPos: Integer;
  NormX, NormY, ScreenW, ScreenH: Integer;
  S: string;
  TargetX, TargetY: Integer;
begin
  if (FAIClient <> nil) and (not FAIClient.AllowMouseControl) then
    Exit;
  {   - Paket 5: [click: x, y] target parser. The AI answers with
    normalized coordinates 0..1000 (0,0 = top-left, 1000,1000 =
    bottom-right); this maps them onto the PRIMARY monitor's pixel space
    (TargetX := Round((X / 1000) * Screen.Width)). The gaze locks onto
    the point through LookAtNormalized (converting to its -1..1 range)
    BEFORE the glide starts - the hologram watches the target while the
    cursor travels. The Bezier glide runs on its own anonymous thread;
    the AliveHighlighter picks the moving pointer up automatically and
    paints its glow trail, no extra wiring. }
  S := Trim(StringReplace(AArg, ',', ' ', [rfReplaceAll]));
  CommaPos := Pos(' ', S);
  if CommaPos <= 1 then
  begin
    AppendDebugLog('click: malformed coordinates "' + AArg + '"');
    Exit;
  end;
  if not TryStrToInt(Trim(Copy(S, 1, CommaPos - 1)), NormX) then
  begin
    AppendDebugLog('click: unparsable X in "' + AArg + '"');
    Exit;
  end;
  if not TryStrToInt(Trim(Copy(S, CommaPos + 1, MaxInt)), NormY) then
  begin
    AppendDebugLog('click: unparsable Y in "' + AArg + '"');
    Exit;
  end;
  { Clamp into the 0..1000 model range - a hallucinated 1200 must land
    on the screen edge, not wrap off-screen. }
  NormX := EnsureRange(NormX, 0, 1000);
  NormY := EnsureRange(NormY, 0, 1000);
  ScreenW := GetSystemMetrics(SM_CXSCREEN);
  ScreenH := GetSystemMetrics(SM_CYSCREEN);
  if (ScreenW <= 0) or (ScreenH <= 0) then
    Exit;
  TargetX := Round((NormX / 1000.0) * ScreenW);
  TargetY := Round((NormY / 1000.0) * ScreenH);
  { Gaze first: -1..1 across the screen area, held ~4 s - the avatar
    visibly looks WHERE it is about to click. }
  LookAtNormalized((NormX / 500.0) - 1.0, (NormY / 500.0) - 1.0, 4.0);
  AppendDebugLog(Format('click: norm (%d, %d) -> pixel (%d, %d), starting Bezier glide', [NormX, NormY, TargetX, TargetY]));
  { The glide on a background thread: SetCursorPos / mouse_event are
    plain WinAPI, safe without the FMX main thread. FreeOnTerminate keeps
    the lifetime simple. }
  TThread.CreateAnonymousThread(
    procedure
    begin
      RunBezierCursorGlide(TargetX, TargetY, 500);
    end).Start;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.RunBezierCursorGlide(ATargetX, ATargetY: Integer; AMoveMs: Integer);
var
  StartPt, CtrlPt: TPoint;
  T01, Ease: Double;
  JitterX, JitterY: Double;
  Steps, I: Integer;
  CurX, CurY: Integer;
begin
  {   - Paket 5: human cursor glide. Path = quadratic Bezier through the
    current pointer position, a control point offset perpendicular to
    the start-target line (a slight natural bow, ~12% of the distance)
    and the target. Timing: AMoveMs total, ease-out (fast approach, slow
    landing) plus micro jitter whose amplitude shrinks with the remaining
    distance - the last ~10% look like a hand settling on the button.
    SetCursorPos every step (~2-4 ms cadence at 240 steps) keeps the
    AliveHighlighter fed so it paints its glow trail behind the pointer.
    The click itself: mouse_event LEFTDOWN+LEFTUP at the landing spot. }
  if not GetCursorPos(StartPt) then
    Exit;
  if AMoveMs < 60 then
    AMoveMs := 60;
  { Control point: midpoint of the line, pushed perpendicular by 12% of
    the distance (sign from a fixed seed so the bow varies a bit between
    clicks - 500 ms is too fast for a fancy arc, keep it subtle). }
  CtrlPt.X := (StartPt.X + ATargetX) div 2;
  CtrlPt.Y := (StartPt.Y + ATargetY) div 2;
  JitterX := ATargetX - StartPt.X;
  JitterY := ATargetY - StartPt.Y;
  { Perpendicular offset (dy, -dx)/len * 0.12 * len = 0.12 * (dy, -dx):
    sign flips through a cheap pseudo-random from the tick count. }
  CtrlPt.X := CtrlPt.X + Round(0.12 * JitterY * IfThen((GetTickCount mod 2) = 0, 1.0, -1.0));
  CtrlPt.Y := CtrlPt.Y - Round(0.12 * JitterX * IfThen((GetTickCount mod 2) = 0, 1.0, -1.0));

  Steps := 240;
  for I := 1 to Steps do
  begin
    T01 := I / Steps;
    { Ease-out (quadratic): fast start, gentle landing. }
    Ease := 1.0 - ((1.0 - T01) * (1.0 - T01));
    { Quadratic Bezier: B(t) = (1-t)^2*P0 + 2t(1-t)*P1 + t^2*P2. }
    CurX := Round((1 - Ease) * (1 - Ease) * StartPt.X + 2 * (1 - Ease) * Ease * CtrlPt.X + Ease * Ease * ATargetX);
    CurY := Round((1 - Ease) * (1 - Ease) * StartPt.Y + 2 * (1 - Ease) * Ease * CtrlPt.Y + Ease * Ease * ATargetY);
    { Micro jitter: +-1.5 px early on, shrinking to ~0 at the target -
      a completely straight landing would read as robotic. }
    JitterX := (Random * 3.0 - 1.5) * (1.0 - T01);
    JitterY := (Random * 3.0 - 1.5) * (1.0 - T01);
    SetCursorPos(CurX + Round(JitterX), CurY + Round(JitterY));
    Sleep(AMoveMs div Steps);
  end;
  { Land EXACTLY on the target (the last jitter would otherwise offset
    the click), tiny settle pause, then the physical click. }
  SetCursorPos(ATargetX, ATargetY);
  Sleep(30);
  mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, 0);
  mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, 0);
end;

{$IFDEF MSWINDOWS}
{$ENDIF}
function TSkChaos.FindStartMenuShortcut(const ASearchTerm: string): string;
var
  LowTerm: string;
  UserPrograms, CommonPrograms: PWideChar;

  function SearchFolder(const AFolder: string): string;
  var
    Files: TStringDynArray;
    F: string;
  begin
    { ttAllDirectories recursion over one Programs root; an inaccessible
      subfolder raises inside GetFiles and must not kill the search. The
      containment test is case-insensitive on the FILE NAME (with .lnk
      extension, so 'Notepad++.lnk' still matches 'notepad'). }
    Result := '';
    if (AFolder = '') or (not DirectoryExists(AFolder)) then
      Exit;
    try
      Files := TDirectory.GetFiles(AFolder, '*.lnk', TSearchOption.soAllDirectories);
    except
      Exit;
    end;
    for F in Files do
      if Pos(LowTerm, LowerCase(ExtractFileName(F))) > 0 then
        Exit(F);
  end;

begin
  { Both known-folder roots are resolved live (never hard-coded paths -
    roaming profiles and localized installs move them); the per-user root
    is searched first because a user-installed app is the more specific
    match when the same display name exists twice. CoTaskMemFree returns
    the SHGetKnownFolderPath allocations even on the early-exit paths. }
  Result := '';
  LowTerm := LowerCase(Trim(ASearchTerm));
  if LowTerm = '' then
    Exit;
  UserPrograms := nil;
  CommonPrograms := nil;
  try
    if Succeeded(SHGetKnownFolderPath(FOLDERID_Programs, 0, 0, UserPrograms)) then
    begin
      Result := SearchFolder(UserPrograms);
      if Result <> '' then
        Exit;
    end;
    if Succeeded(SHGetKnownFolderPath(FOLDERID_CommonPrograms, 0, 0, CommonPrograms)) then
      Result := SearchFolder(CommonPrograms);
  finally
    CoTaskMemFree(UserPrograms);
    CoTaskMemFree(CommonPrograms);
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleOpenAppCommand(const ASearchTerm: string);
var
  LnkPath: string;
begin
  { [open_app:<suchbegriff>]: resolve the shortcut over both start-menu
    roots, then park the confirmation ('open_app' carries the .lnk path as
    its argument). No match gets a spoken dead end instead of a silent
    drop - the user asked for a program, they deserve the feedback. }
  if Trim(ASearchTerm) = '' then
  begin
    SpeakVoice('Welches Programm meinst du? Nenn mir einen Suchbegriff.');
    Exit;
  end;
  LnkPath := FindStartMenuShortcut(ASearchTerm);
  if LnkPath = '' then
  begin
    AppendDebugLog('open_app: no shortcut matched "' + ASearchTerm + '"');
    SpeakVoice('Ich finde keine Verknuepfung zu "' + ASearchTerm + '" im Startmenue. Pruefe den Namen.');
    FVoiceStatusText := 'Idle';
    Exit;
  end;
  RequestConfirmation('open_app', LnkPath, 'Ich habe "' + ChangeFileExt(ExtractFileName(LnkPath), '') + '" gefunden. Soll ich es starten?', 15);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleAICommandTag(const ATag: string);
var
  LowTag, Arg: string;
  ColonPos: Integer;
begin
  { Central dispatcher for every control tag the AI client parser fires.
    Gesture tags route into ApplyHeadGesture (unchanged behaviour), the
    [look_*] family into the gaze override, the lifecycle tags into
    Spawn / Despawn / the confirmation engine, [open_app:<name>] into the
    start-menu search. Runs on the main thread (TThread.Queue context of
    HandleAIActionTag), so FMX / Application calls are safe. Unknown tags
    log and vanish - the spoken text is already free of them. }
  LowTag := LowerCase(Trim(ATag));
  if LowTag = '' then
    Exit;
  { Split a parameterized tag once: 'open_app:notepad' -> 'open_app' +
    'notepad'. Only the first colon counts (paths cannot appear here -
    the AI only ever passes a search term). }
  ColonPos := Pos(':', LowTag);
  Arg := '';
  if ColonPos > 0 then
  begin
    Arg := Trim(Copy(LowTag, ColonPos + 1, MaxInt));
    LowTag := Copy(LowTag, 1, ColonPos - 1);
  end;
  { Gesture tags (the mandatory opening family) keep their exact legacy
    semantics - ApplyHeadGesture ignores anything it does not know. }
  if (LowTag = 'neutral') or (LowTag = 'nod') or (LowTag = 'shake') or (LowTag = 'tilt') or (LowTag = 'think') or (LowTag = 'alert') then
  begin
    ApplyHeadGesture(LowTag);
    Exit;
  end;
  if (LowTag = 'look_left') or (LowTag = 'look_right') or (LowTag = 'look_up') or (LowTag = 'look_down') or (LowTag = 'look_user') then
  begin
    CommandLookDirection(LowTag);
    Exit;
  end;
  if (LowTag = 'despawn') or (LowTag = 'sleep') then
  begin
    { Optically dissolve via the scanline despawn; the voice pipeline
      stays alive, so Vosk keeps listening for the wake word and [spawn] /
      [wake] (or the tray menu) brings the hologram back. Despawn itself
      only flips FState to csFading - everything render-thread-side is
      driven by the existing state machine, and the csFinished branch
      parks the render loop in its 0 %-load sleep while the microphone
      keeps running. }
    AppendDebugLog('AI command: despawn (voice stays active)');
    SpeakVoice('Ich verschwinde mal. Ich hoere aber weiter zu.');
    Despawn;
    Exit;
  end;
  if (LowTag = 'spawn') or (LowTag = 'wake') then
  begin
    AppendDebugLog('AI command: spawn');
    Spawn;
    Exit;
  end;
  if LowTag = 'open_controls' then
  begin
    { Settings panel: the GPU unit must NOT reference uControls directly
      (uControls already uses this unit - a uses cycle would break both).
      Instead the FOnOpenControls hook fires; Unit1 / uControls wire it to
      whatever creates-and-shows Form2. Unassigned hook logs and speaks a
      fallback so the command never dies silently. }
    AppendDebugLog('AI command: open_controls');
    if Assigned(FOnOpenControls) then
      FOnOpenControls(Self)
    else
    begin
      AppendDebugLog('open_controls: no OnOpenControls handler wired');
      SpeakVoice('Das Einstellungsfenster ist gerade nicht erreichbar.');
    end;
    Exit;
  end;
  if LowTag = 'close' then
  begin
    { NEVER terminate straight away: the sarcastic question parks the
      'close' action first; only a multi-word confirmation (or the
      [confirm_yes] tag after a clear user yes) runs QuitAfterDespawn,
      which saves the preset, speaks the farewell and terminates cleanly
      after the despawn scanline / the TTS tail. }
    AppendDebugLog('AI command: close - requesting confirmation');
    RequestConfirmation('close', '', 'Bist du sicher, dass du mich wirklich beenden willst? Ohne mich wird das Desktop hier schnell langweilig.', 15);
    Exit;
  end;
  if LowTag = 'open_app' then
  begin
    AppendDebugLog('AI command: open_app "' + Arg + '"');
    HandleOpenAppCommand(Arg);
    Exit;
  end;
  if LowTag = 'click' then
  begin
    {   - Paket 5: [click: x, y] - the vision models' target coordinates
      arrive in Arg ('x, y' normalized 0..1000). HandleClickCommand
      parses, gazes and starts the Bezier glide; unknown / malformed
      arguments log and vanish like every other unknown tag. }
    AppendDebugLog('AI command: click "' + Arg + '"');
    HandleClickCommand(Arg);
    Exit;
  end;
  if LowTag = 'confirm_yes' then
  begin
    { The LLM already asked its own clear-check and heard a distinct yes -
      that counts as the explicit confirmation for the parked action. }
    if not ConfirmPendingAction('[confirm_yes]') then
      AppendDebugLog('confirm_yes ignored: no pending action');
    Exit;
  end;
  if LowTag = 'confirm_no' then
  begin
    if FPendingActionId <> '' then
    begin
      CancelPendingAction('confirm_no');
      SpeakVoice('Abgebrochen. Weise Entscheidung.');
    end;
    Exit;
  end;
  {   - MRX Player remote control: [mrx:<command>] carries the EXACT protocol
    command the model wants ('MRPLAY', 'MRSTOP', 'MRSETVOL40',
    'MRSEARCHpink floyd', ...) - the raw text after the single colon, taken
    verbatim (NOT lower-cased beyond what the dispatcher already did: the
    protocol words are case-tolerant uppercase, and a lower-cased
    'mrplay' is normalized right here). One UDP datagram per tag; the
    helper handles loopback + broadcast and reports through the log. }
  if LowTag = 'mrx' then
  begin
    if not FAllowMrxControl then
    begin
      AppendDebugLog('mrx command ignored (MRX control disabled): "' + Arg + '"');
      Exit;
    end;
    if Arg <> '' then
    begin
      AppendDebugLog('AI command: mrx "' + Arg + '"');
      { Normalize the protocol word to the canonical upper-case form the
        player expects ('mrplay' from a lower-cased tag -> 'MRPLAY'). }
      if SendMrxUdpCommand(UpperCase(Copy(Arg, 1, 8)) + Copy(Arg, 9, MaxInt)) then
        SpeakVoice('Order transmitted.')
      else
        AppendDebugLog('MRX UDP send failed (WinSock down or unreachable)');
    end
    else
      AppendDebugLog('mrx tag without a command - ignored');
    Exit;
  end;
  {   - optional synth & SoundFont tools: [synth:beep|bell|epiano|supersaw|
    pluck|midi:<note>|sf2] - each kind optionally parameterized as
    [synth:<kind>:<note>:<duration_ms>:<preset>] - fire the corresponding
    pipeline chime (sedaiaudio DLL when present, .sf2 SoundFont through
    tinysoundfont.dll for the sf2 kind) through the sequencer, which chains
    several tags into a melody and ends every note after its duration.
    A missing DLL degrades to a logged no-op - the tag itself stays
    valid, so prompts can teach the model the full set without breaking
    deployments without the DLLs. }
  if LowTag = 'synth' then
  begin
    HandleSynthCommandTag(Arg);
    Exit;
  end;
  {   - OpenRGB PC RGB lighting: [openrgb:<command>] - color:<RRGGBB>,
    mood, mode:<name> and off ride into HandleOpenRGBCommandTag, which
    pushes the blocking TCP work onto a background task and keeps the
    main thread responsive. }
  if LowTag = 'openrgb' then
  begin
    HandleOpenRGBCommandTag(Arg);
    Exit;
  end;
  AppendDebugLog('Unknown AI command tag: "' + ATag + '"');
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleSynthCommandTag(const AArg: string);
var
  Parts: TArray<string>;
  Kind: string;
  Note, Duration, Preset: Integer;
  SedaiKind: TYutaniSynthKind;
begin
  {   - dispatcher for the [synth:*] family (Arg already split + lower-cased
    by HandleAICommandTag). Parameterized layout:
    [synth:<kind>[:<note>[:<duration_ms>[:<preset>]]]] - every numeric
    suffix stays optional:
      * sf2    -> SoundFont note through TinySoundFont: [synth:sf2] plays
        the default (note 60, 300 ms, preset 0), [synth:sf2:64:250:5] plays
        note 64 for 250 ms on preset 5. MIDI notes 36..84 sound best,
        durations 120..1000 ms work well.
      * bell / epiano / supersaw / pluck / beep -> SedaiAudio voices with an
        optional MIDI note (converted to Hz inside the pipeline via
        440 * 2^((note-69)/12)) and duration, e.g. [synth:bell:67:400] or
        [synth:supersaw:48:600]; without parameters the voice's own musical
        default register and 450 ms play.
      * midi   -> sedai PlayNote: [synth:midi:60] / [synth:midi:60:400].
    Several tags in one answer play one AFTER another (the pipeline's
    sequencer chains them by their durations), so the AI can play little
    melodies / jingles. Every malformed number logs and drops the tag;
    the pipeline methods clamp note / duration / preset themselves. Runs on
    the main thread (the AI client queues the tag there), the pipeline
    methods handle their own locking. }
  AppendDebugLog('AI command: synth "' + AArg + '"');
  if (FVoicePipeline = nil) or (AArg = '') then
  begin
    if AArg = '' then
      AppendDebugLog('synth tag without a kind - ignored');
    Exit;
  end;
  Parts := AArg.Split([':']);
  Kind := Parts[0];
  { Permission gates: sf2 rides the SoundFont tool, every other kind the
    SedaiAudio synthesizer; a disabled tool logs and drops the tag. }
  if Kind = 'sf2' then
  begin
    if not FAllowTinySoundFont then
    begin
      AppendDebugLog('synth sf2 ignored (TinySoundFont disabled)');
      Exit;
    end;
  end
  else if not FAllowSedaiAudio then
  begin
    AppendDebugLog('synth command ignored (SedaiAudio disabled): "' + AArg + '"');
    Exit;
  end;
  if Kind = 'sf2' then
  begin
    { [synth:sf2[:<note>[:<duration_ms>[:<preset>]]]] - the defaults are
      the pipeline's SynthPlaySf2 signature (60 / 300 / 0). }
    Note := 60;
    Duration := 300;
    Preset := 0;
    if Length(Parts) >= 2 then
      if not TryStrToInt(Parts[1], Note) then
      begin
        AppendDebugLog('synth sf2: malformed note "' + Copy(Parts[1], 1, 20) + '" - ignored');
        Exit;
      end;
    if Length(Parts) >= 3 then
      if not TryStrToInt(Parts[2], Duration) then
      begin
        AppendDebugLog('synth sf2: malformed duration "' + Copy(Parts[2], 1, 20) + '" - ignored');
        Exit;
      end;
    if Length(Parts) >= 4 then
      if not TryStrToInt(Parts[3], Preset) then
      begin
        AppendDebugLog('synth sf2: malformed preset "' + Copy(Parts[3], 1, 20) + '" - ignored');
        Exit;
      end;
    FVoicePipeline.SynthPlaySf2('', Note, Duration, Preset);
  end
  else if (Kind = 'beep') or (Kind = 'bell') or (Kind = 'epiano') or
    (Kind = 'supersaw') or (Kind = 'pluck') then
  begin
    { [synth:<voice>[:<note>[:<duration_ms>]]] - no note = the voice's own
      default register, no duration = 450 ms (both clamped / converted
      inside the pipeline). }
    SedaiKind := skBeep;
    if Kind = 'bell' then
      SedaiKind := skBell
    else if Kind = 'epiano' then
      SedaiKind := skEPiano
    else if Kind = 'supersaw' then
      SedaiKind := skSuperSaw
    else if Kind = 'pluck' then
      SedaiKind := skPluck;
    Note := -1;
    Duration := 450;
    if Length(Parts) >= 2 then
      if not TryStrToInt(Parts[1], Note) then
      begin
        AppendDebugLog('synth ' + Kind + ': malformed note "' + Copy(Parts[1], 1, 20) + '" - ignored');
        Exit;
      end;
    if Length(Parts) >= 3 then
      if not TryStrToInt(Parts[2], Duration) then
      begin
        AppendDebugLog('synth ' + Kind + ': malformed duration "' + Copy(Parts[2], 1, 20) + '" - ignored');
        Exit;
      end;
    FVoicePipeline.SynthPlay(SedaiKind, Duration, Note);
  end
  else if Kind = 'midi' then
  begin
    { [synth:midi:<note>[:<duration_ms>]]: '60' = middle C, 0..127 clamped
      inside the pipeline; a malformed duration keeps the 450 ms default. }
    if (Length(Parts) >= 2) and TryStrToInt(Parts[1], Note) then
    begin
      Duration := 450;
      if Length(Parts) >= 3 then
        if not TryStrToInt(Parts[2], Duration) then
          Duration := 450;
      FVoicePipeline.SynthPlayNote(Note, Duration);
    end
    else
      AppendDebugLog('synth midi: malformed note "' + Copy(AArg, 6, 20) + '" - ignored');
  end
  else
    AppendDebugLog('Unknown synth kind: "' + AArg + '"');
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HandleOpenRGBCommandTag(const AArg: string);
var
  ColonPos, Rgb: Integer;
  Cmd, Sub, Hex: string;
  Emotion: TEmotionMode;
  Accent: TAlphaColor;
begin
  {   - [openrgb:<command>] dispatcher (Arg already split + lower-cased by
    HandleAICommandTag): 'color:<RRGGBB>' (optional '#' prefix), 'mood'
    (EmotionMode -> a fixed color per mood, emNeutral follows the accent
    color), 'mode:<name>' (hardware mode activation) and 'off' (every LED
    black). The OpenRGB client speaks a SYNCHRONOUS blocking TCP protocol
    (127.0.0.1:6742), so the whole connect + command sequence runs inside
    TTask.Run: the main thread only logs and returns, and a missing /
    closed OpenRGB server costs nothing but a short background timeout -
    never a stalled UI or render thread, never a crash or error dialog.
    A short-lived client instance per command keeps the code stale-socket
    free: a server restart is simply reconnected by the next command.
    Everything the task touches is either a captured copy (the Emotion /
    Accent snapshots below, taken on the main thread before the task
    starts) or thread-safe (AppendDebugLog locks). }
  if not FAllowOpenRGB then
  begin
    AppendDebugLog('openrgb command ignored (OpenRGB control disabled): "' + AArg + '"');
    Exit;
  end;
  ColonPos := Pos(':', AArg);
  if ColonPos > 0 then
  begin
    Cmd := Copy(AArg, 1, ColonPos - 1);
    Sub := Copy(AArg, ColonPos + 1, MaxInt);
  end
  else
  begin
    Cmd := AArg;
    Sub := '';
  end;
  { Mood snapshots BEFORE the task starts: reading the render-thread
    fields inside a worker closure would race, and a plain copy is
    exactly what a mood color needs. }
  Emotion := FEmotionMode;
  Accent := FAccentColor;
  AppendDebugLog('AI command: openrgb "' + AArg + '"');
  TTask.Run(
    procedure
    var
      Client: TOpenRGBClient;
      Dev: TOpenRGBDevice;
      Mode: TOpenRGBMode;
      MoodColor: TOpenRGBColor;
      R, G, B: Byte;
      I: Integer;
    begin
      Client := TOpenRGBClient.Create(nil);
      try
        { Fire-and-forget updates: skipping the protocol 6+ ACK wait keeps
          every device update snappy, and the 800 ms timeout bounds the
          whole task while the server is down. }
        Client.WaitForAck := False;
        Client.TimeoutMs := 800;
        try
          Client.Connect('127.0.0.1', 6742);
          if Client.GetAllDevices > 0 then
            for I := 0 to Client.Devices.Count - 1 do
            begin
              Dev := Client.Devices[I];
              if Cmd = 'color' then
              begin
                { '#RRGGBB' / 'RRGGBB': parse and push the same color to
                  every LED. Devices that name their custom mode 'Direct'
                  get it activated, everything else takes the generic
                  SETCUSTOMMODE packet - both enable per-LED colors. A
                  malformed hex logs and skips the device. }
                Hex := StringReplace(Sub, '#', '', [rfReplaceAll]);
                if (Length(Hex) = 6) and TryStrToInt('$' + Hex, Rgb) then
                begin
                  Mode := Dev.FindMode('Direct');
                  if Mode <> nil then
                    Client.ActivateMode(Dev, Mode.Index)
                  else
                    Client.SetCustomMode(Dev);
                  R := Byte((Rgb shr 16) and $FF);
                  G := Byte((Rgb shr 8) and $FF);
                  B := Byte(Rgb and $FF);
                  Client.SetDeviceColor(Dev, TOpenRGBColor.Create(R, G, B));
                end
                else
                  AppendDebugLog('OpenRGB: malformed color "' + Sub + '" - skipped');
              end
              else if Cmd = 'mood' then
              begin
                case Emotion of
                  emAlert: MoodColor := TOpenRGBColor.Create(255, 0, 0);
                  emHappy: MoodColor := TOpenRGBColor.Create(0, 255, 0);
                  emThinking: MoodColor := TOpenRGBColor.Create(128, 0, 255);
                else
                  MoodColor := TOpenRGBColor.FromAlphaColor(Accent);
                end;
                Mode := Dev.FindMode('Direct');
                if Mode <> nil then
                  Client.ActivateMode(Dev, Mode.Index)
                else
                  Client.SetCustomMode(Dev);
                Client.SetDeviceColor(Dev, MoodColor);
              end
              else if Cmd = 'mode' then
              begin
                { Hardware mode activation by name: the device's own mode
                  list is the truth - a missing name logs and skips this
                  device while the others still update. }
                Mode := Dev.FindMode(Sub);
                if Mode <> nil then
                  Client.ActivateMode(Dev, Mode.Index)
                else
                  AppendDebugLog('OpenRGB: device "' + Dev.Name + '" has no mode "' + Sub + '"');
              end
              else if Cmd = 'off' then
                Client.SetDeviceColor(Dev, TOpenRGBColor.Create(0, 0, 0));
            end;
        except
          { Silent inside the task: an unreachable server, a timeout or a
            protocol hiccup only lands in the debug log (the client's
            exception messages already carry the connect details), the
            avatar keeps talking. }
          on E: Exception do
            AppendDebugLog('OpenRGB: ' + E.Message);
        end;
      finally
        Client.Free;
      end;
    end);
end;
{$ENDIF}

procedure TSkChaos.UpdateGestureSprings(ADeltaTime: Double);
begin
  { Critically-damped springs: velocity integrates the impulse, offset
    follows the velocity, both decay back to rest so the head settles. }
  FGestureVelX := FGestureVelX - FGestureOffsetX * 26.0 * ADeltaTime - FGestureVelX * 7.5 * ADeltaTime;
  FGestureVelY := FGestureVelY - FGestureOffsetY * 26.0 * ADeltaTime - FGestureVelY * 7.5 * ADeltaTime;
  FGestureOffsetX := FGestureOffsetX + FGestureVelX * ADeltaTime;
  FGestureOffsetY := FGestureOffsetY + FGestureVelY * ADeltaTime;
  { v0.6.1 - [shake] oscillator: a damped sinus riding on the X offset.
    sin(2*pi*f*t) flips sign every half period; the envelope
    cos(pi*t/(2*dur))^2 eases the first and last quarter of the run so
    the swing starts from rest and lands softly. Runs additive to the
    spring impulse above.
      v0.7 - organic: f, amplitude, duration and the start direction are
    the per-shake re-rolls from ApplyHeadGesture (f = FShakeOscFreq
    2.1..2.9 Hz, dir = FShakeOscDir ±1 flips which side the FIRST
    half-swing opens to - matching the kick impulse), so every [shake]
    reads as its own movement instead of a metronome. }
  if FShakeOscAmp > 0.001 then
  begin
    FShakeOscTime := FShakeOscTime + ADeltaTime;
    if FShakeOscTime >= FShakeOscDur then
    begin
      FShakeOscAmp := 0;
      FShakeOscTime := 0;
    end
    else
      FGestureOffsetX := FGestureOffsetX + FShakeOscAmp * FShakeOscDir * Sin(2 * Pi * FShakeOscFreq * FShakeOscTime) * Sqr(Cos(Pi * FShakeOscTime / (2 * FShakeOscDur)));
  end;
  { v0.6.1 - clamp widened 0.6 -> 1.2: the 4x impulses would otherwise
    saturate at the old rail and flatten the motion. The ±2.5 / ±2.0 look
    clamp downstream still bounds the visible gaze. }
  FGestureOffsetX := EnsureRange(FGestureOffsetX, -1.2, 1.2);
  FGestureOffsetY := EnsureRange(FGestureOffsetY, -1.2, 1.2);
end;

procedure TSkChaos.RollNextWanderMode;
var
  R, MagX, MagY: Single;
begin
  {   v0.7 - re-rolls the next free-scanning phase (render thread,
  called from UpdateWanderGaze when the current phase expired):
  ~40 % slow wide swings, ~35 % fast saccade series, ~25 % rest pauses.
  A swing's target lands in the OPPOSITE quadrant of the current one
  (magnitude 0.35..0.90 in X / 0.25..0.65 in Y), so the avatar performs
  real cross-screen sweeps like bottom-right -> top-left, at 0.7..1.3x
  of the base 4.5/s anchor chase. A series fires 2..4 distinct looks
  ("there, there and there") spaced 0.35..0.85 s at a snappy 2.6..4.0x
  chase so each fixation lands within its spacing. A rest simply parks
  the target for 0.8..2.5 s - the saccade / drift layers keep the eyes
  alive on top. }
  R := Random;
  if R < 0.40 then
  begin
    FWanderMode := 0;
    FWanderModeTimer := 1.2 + Random * 1.2;
    FWanderSpeed := 0.7 + Random * 0.6;
    MagX := 0.35 + Random * 0.55;
    MagY := 0.25 + Random * 0.40;
    if FWanderTargetX >= 0 then
      FWanderTargetX := -MagX
    else
      FWanderTargetX := MagX;
    if FWanderTargetY >= 0 then
      FWanderTargetY := -MagY
    else
      FWanderTargetY := MagY;
  end
  else if R < 0.75 then
  begin
    FWanderMode := 1;
    FWanderSaccadeLeft := 2 + Random(3);
    { The first look gets the full 0.35..0.85 s dwell too, so an N-look
      series really shows N distinct fixations. }
    FWanderModeTimer := 0.35 + Random * 0.50;
    FWanderSpeed := 2.6 + Random * 1.4;
    FWanderTargetX := (Random * 2 - 1) * 0.9;
    FWanderTargetY := (Random * 2 - 1) * 0.65;
  end
  else
  begin
    FWanderMode := 2;
    FWanderModeTimer := 0.8 + Random * 1.7;
    FWanderSpeed := 1.0;
  end;
end;

procedure TSkChaos.UpdateWanderGaze(ADeltaTime: Double);
begin
  {   v0.7 - free scanning (render thread, MouseFollow = False): the
  wander state machine owns the cursor ANCHOR while the pointer is not
  the reference. Phases advance on their timers; a saccade series rolls
  a fresh mid-range look per step (the anchor's fast chase rate turns
  each step into a distinct "look over there"), swings chase their far
  target slowly, rests hold position. The anchor eases toward
  FWanderTarget at (4.5 * FWanderSpeed)/s - the same 4.5/s filter the
  final FLookX chase uses, so speed 0.7..1.3 reads exactly as
  0.7..1.3x head speed. SetMouseFollow seeds FWanderTarget with the
  live anchor on hand-over, so switching modes never snaps the gaze. }
  if FWanderModeTimer > 0 then
    FWanderModeTimer := FWanderModeTimer - ADeltaTime;
  if FWanderModeTimer <= 0 then
  begin
    if FWanderMode = 1 then
    begin
      { Series step: one look less; while looks remain, roll the next
        fixation and its 0.35..0.85 s spacing, then let the phase timer
        re-fire; the last look hands the mix back to RollNextWanderMode. }
      Dec(FWanderSaccadeLeft);
      if FWanderSaccadeLeft > 0 then
      begin
        FWanderModeTimer := 0.35 + Random * 0.50;
        FWanderTargetX := (Random * 2 - 1) * 0.9;
        FWanderTargetY := (Random * 2 - 1) * 0.65;
      end
      else
        RollNextWanderMode;
    end
    else
      RollNextWanderMode;
  end;
  FCursorLookX := FCursorLookX + (FWanderTargetX - FCursorLookX) * EnsureRange(4.5 * FWanderSpeed * ADeltaTime, 0, 1);
  FCursorLookY := FCursorLookY + (FWanderTargetY - FCursorLookY) * EnsureRange(4.5 * FWanderSpeed * ADeltaTime, 0, 1);
  { Keep the anchor inside the full-screen radius whatever a rounded
    chase step produced. }
  FCursorLookX := EnsureRange(FCursorLookX, -0.90, 0.90);
  FCursorLookY := EnsureRange(FCursorLookY, -0.65, 0.65);
end;

{$IFDEF MSWINDOWS}
procedure TSkChaos.UpdateWebcamFaceGaze(DeltaTime: Double; AMouseIdle: Boolean);
var
  HasFace, FollowOn: Boolean;
  NX, NY, Motion: Single;
  Want: Single;
begin
  {   - webcam face-follow blend (render thread). One single-lock snapshot
  read per frame (the webcam's callback thread updates the state under the
  same lock, each hold < 1 ms - no measurable contention at 60 fps). The
  weight rises only while ALL of: camera running, FaceFollowEnabled, face
  tracked, cursor rested > 0.35 s; attack and release both run at 2.2/s,
  so taking and releasing the face anchor read as soft head glides -
  exactly the crossfade behaviour of the AI gaze override, but anchored
  in layer 1 (the saccade life keeps riding on top of the tracked face,
  and an explicit LookAtNormalized/[look_*] override still beats it).
  Mapping: FaceNormX is MIRRORED (mirror semantics - the user's own left
  is negative), which maps 1:1 onto the look rail's left; FaceNormY has
  +1 at the TOP frame edge while positive look-Y aims DOWN, so Y flips.
  Slight amplification (1.1 / 0.85) pushes the gaze visibly toward the
  face edges of the frame; the webcam's own EMA plus the 4.5/s neck-pivot
  filter below keep the motion gentle ("sanft").
  Blend mechanics: the cursor / wander section recomputes the anchor
  EVERY frame before this runs, so the face target is lerp-applied with
  the eased weight BOTH on attack and release (FFaceTarget* keep the last
  valid face aim): at weight 1 the anchor sits on the face, while a
  release (face lost / mouse moved / follow off) fades the mix back to
  the fresh cursor / wander value over ~0.45 s - no snap in either
  direction. MotionDelta rides along in the snapshot read; the auto-watch
  timer polls it through the webcam directly. }
  if (FWebcam = nil) or (not FWebcam.FaceSnapshot(HasFace, FollowOn, NX, NY, Motion)) then
    Want := 0
  else if FollowOn and HasFace and AMouseIdle then
    Want := 1
  else
    Want := 0;
  FFaceFollowBlend := FFaceFollowBlend + (Want - FFaceFollowBlend) * EnsureRange(2.2 * DeltaTime, 0, 1);
  if FFaceFollowBlend < 0.002 then
  begin
    FFaceFollowBlend := 0;
    Exit;
  end;
  if FFaceFollowBlend > 0.998 then
    FFaceFollowBlend := 1;
  if Want = 1 then
  begin
    { A live face refreshes the aim; during the release the stored target
      from the last tracked frame carries the fade-out. }
    FFaceTargetX := EnsureRange(NX * 1.1, -1.2, 1.2);
    FFaceTargetY := EnsureRange(-NY * 0.85, -0.9, 0.9);
  end;
  FCursorLookX := FCursorLookX + (FFaceTargetX - FCursorLookX) * FFaceFollowBlend;
  FCursorLookY := FCursorLookY + (FFaceTargetY - FCursorLookY) * FFaceFollowBlend;
end;
{$ENDIF}

procedure TSkChaos.UpdateGlitch(ADeltaTime: Double);
begin
  {   v0.7 - glitch decay (render thread): FGlitchAmount runs linearly
  from 1.0 to 0 across FGlitchDuration (the value TriggerGlitch armed),
  so the shader tearing / strobe / spikes fade with the effect instead
  of snapping off. A duration guard keeps the division safe (the
  constructor stamps 0.45 as the default), and below 0.01 the amount
  snaps to exact 0 so the shader's > 0.01 gate reads clean "off". }
  if FGlitchAmount <= 0.0 then
    Exit;
  if FGlitchDuration > 0.01 then
    FGlitchAmount := FGlitchAmount - ADeltaTime / FGlitchDuration
  else
    FGlitchAmount := 0.0;
  if FGlitchAmount < 0.01 then
    FGlitchAmount := 0.0
  else if FGlitchAmount > 1.0 then
    FGlitchAmount := 1.0;
end;

{$IFDEF MSWINDOWS}
procedure TSkChaos.UpdateLipSync(ADeltaTime: Double);
var
  Target: Single;
begin
  { 60-FPS mouth driver: while the TTS speaks (or MicLipSyncOnly mirrors the
    creator's live microphone), CurrentAmplitude is the smoothed RMS envelope
    and becomes the mouth target; when the voice goes silent the mouth fades
    back to 0.0 first and the manual MouthOpen track then takes over again. }
  if (FVoicePipeline <> nil) and (FVoicePipeline.IsSpeaking or FVoicePipeline.MicLipSyncOnly) then
    Target := EnsureRange(FVoicePipeline.CurrentAmplitude, 0.0, 1.0)
  else
    Target := -1;  // flag: no live amplitude, fade out and hand back control
  if Target >= 0 then
    FMouthAutoTarget := FMouthAutoTarget + (Target - FMouthAutoTarget) * EnsureRange(14.0 * ADeltaTime, 0, 1)
  else
  begin
    { Silent: decay the auto target to 0 and follow it down, so the mouth
      closes softly instead of freezing at the last spoken value. }
    FMouthAutoTarget := FMouthAutoTarget * (1.0 - EnsureRange(5.0 * ADeltaTime, 0, 1));
    if FMouthAutoTarget <= 0.015 then
    begin
      { Handover complete: the auto driver releases FMouthOpen so the manual
        trackbar owns the mouth again. }
      FMouthAutoTarget := 0.0;
      if FMouthOpen < 0.015 then
        FMouthOpen := 0.0;
    end
    else
      FMouthOpen := FMouthAutoTarget;
  end;
  if Target >= 0 then
  begin
    FMouthOpen := EnsureRange(FMouthAutoTarget, 0.0, 1.0);
    if FMouthOpen > 0.02 then
      NotifyActivity;
  end;
end;
{$ENDIF}

procedure TSkChaos.LoadDepthMap(const AFileName: string);
begin
  FreeAndNil(FDepthMap);
  if not FileExists(AFileName) then
    Exit;
  FDepthMap := FMX.Graphics.TBitmap.Create;
  try
    FDepthMap.LoadFromFile(AFileName);
  except
    FreeAndNil(FDepthMap);
  end;
  { Switching to the depth-map source: rebuild the face targets and restart
    the spawn animation so the old mesh/photo cloud does not bleed through. }
  if Assigned(FDepthMap) then
  begin
    FSourceType := srcDepthMap;
    if FGLReady then
    begin
      GenerateFaceTargets;
      ReinitParticlesForForming;
      FState := csForming;
      FBuildScanY := FMinY;
      FDespawnScanY := FMinY;
      EnsureVisibleForSpawn;
    end;
  end;
end;
//==============================================================================
// GL Setup
//==============================================================================

{$IFDEF MSWINDOWS}
function TSkChaos.InitOffscreenGL: Boolean;
var
  PFD: TPixelFormatDescriptor;
  PixFmt: Integer;
  WndClass: TWndClassW;
  Attribs: array[0..4] of Integer;
  DC: HDC;
begin
  Result := False;
  if FGLReady then
    Exit(True);
  if FGLFailed then
    Exit(False);
  FillChar(WndClass, SizeOf(WndClass), 0);
  WndClass.lpfnWndProc := @DefWindowProcW;
  WndClass.hInstance := HInstance;
  WndClass.lpszClassName := 'ChaosGPUOffscreen';
  RegisterClassW(WndClass);
  FDummyWnd := CreateWindowExW(0, WndClass.lpszClassName, '', WS_POPUP, 0, 0, 16, 16, 0, 0, HInstance, nil);
  if FDummyWnd = 0 then
  begin
    FGLFailed := True;
    Exit;
  end;
  FDummyDC := GetDC(FDummyWnd);
  ZeroMemory(@PFD, SizeOf(PFD));
  PFD.nSize := SizeOf(PFD);
  PFD.nVersion := 1;
  PFD.dwFlags := PFD_DRAW_TO_WINDOW or PFD_SUPPORT_OPENGL or PFD_DOUBLEBUFFER;
  PFD.iPixelType := PFD_TYPE_RGBA;
  PFD.cColorBits := 32;
  PFD.cAlphaBits := 8;
  PixFmt := ChoosePixelFormat(FDummyDC, @PFD);
  if PixFmt = 0 then
  begin
    FGLFailed := True;
    Exit;
  end;
  SetPixelFormat(FDummyDC, PixFmt, @PFD);
  FGLContext := wglCreateContext(FDummyDC);
  if FGLContext = 0 then
  begin
    FGLFailed := True;
    Exit;
  end;
  wglMakeCurrent(FDummyDC, FGLContext);
  LoadGLFunctions;
  if not Assigned(FnCreateContextAttribs) then
  begin
    FGLFailed := True;
    Exit;
  end;
  Attribs[0] := WGL_CONTEXT_MAJOR_VERSION_ARB;
  Attribs[1] := 4;
  Attribs[2] := WGL_CONTEXT_MINOR_VERSION_ARB;
  Attribs[3] := 3;
  Attribs[4] := 0;
  DC := FDummyDC;
  wglMakeCurrent(0, 0);
  wglDeleteContext(FGLContext);
  FGLContext := FnCreateContextAttribs(DC, 0, @Attribs[0]);
  if FGLContext = 0 then
  begin
    FGLFailed := True;
    Exit;
  end;
  wglMakeCurrent(DC, FGLContext);
  { RenderEffect runs on one dedicated render thread; the context stays bound
    there for the component's lifetime, so the per-frame wglMakeCurrent call
    is unnecessary - track it and only rebind if the thread changed. }
  FContextBound := True;
  //renderer on thread 1 and higher
  SetThreadAffinityMask(GetCurrentThread, $03);
  SetThreadPriority(GetCurrentThread, THREAD_PRIORITY_ABOVE_NORMAL);
  {   v0.53 - runtime dialect probe: a desktop 4.3 Core context reports
    plain "4.3.x ..." (no 'OpenGL ES'), so FIsGLES stays False and every
    shader keeps its original #version 430 core header. }
  FIsGLES := DetectIsGLES;
  InitShaders;
  InitGLResources;
  FGLReady := True;
  { GPU detection + 15 ms compute benchmark HERE, while the fresh 4.3
    context is current on this thread (the benchmark dispatches a real
    compute shader, so glGetString / dispatches must run inside the window
    between wglMakeCurrent and the next frame). Any failure leaves the
    snapshot empty - the Info tab then shows the detection as unavailable
    instead of crashing the first frame. }
  try
    FGpuCaps := DetectGPUCapabilities(True);
    FGpuInfoText := FormatGPUReport(FGpuCaps);
    FGpuRecommendedParticles := FGpuCaps.RecommendedParticles;
    AppendDebugLog(Format('GPU detected: %s (tier %s, compute score %.2f ms)', [FGpuCaps.Renderer, FGpuCaps.TierName, FGpuCaps.BenchmarkTimeMs]));
  except
    on E: Exception do
    begin
      FGpuInfoText := 'GPU detection failed: ' + E.Message;
      FGpuRecommendedParticles := 0;
      AppendDebugLog('GPU detection FAILED: ' + E.Message);
    end;
  end;
  Result := True;
end;
{$ELSE}
function TSkChaos.InitOffscreenGL: Boolean;
var
  CfgAttribs: array[0..12] of Integer;
  CtxAttribs: array[0..4] of Integer;
  PbufAttribs: array[0..4] of Integer;
  Cfg: Pointer;
  NumCfg, Major, Minor: Integer;
  Renderer, Version: AnsiString;
begin
  { Android / Linux: headless EGL + Pbuffer OpenGL ES 3.1 context, the
    uDataSetGLESFilter.pas recipe. Runs on the render thread (the only
    thread that ever touches GL), long before the first dispatch, so the
    FMX UI thread and its own surface context stay completely untouched. }
  Result := False;
  if FGLReady then
    Exit(True);
  if FGLFailed then
    Exit(False);
  try
    EglEnsureLoaded;
    FEGLDisplay := FnEglGetDisplay(EGL_DEFAULT_DISPLAY);
    if FEGLDisplay = nil then
      raise Exception.Create('eglGetDisplay failed.');
    if not FnEglInitialize(FEGLDisplay, @Major, @Minor) then
      raise Exception.Create('eglInitialize failed.');

    CfgAttribs[0] := EGL_SURFACE_TYPE;    CfgAttribs[1] := EGL_PBUFFER_BIT;
    CfgAttribs[2] := EGL_RENDERABLE_TYPE; CfgAttribs[3] := EGL_OPENGL_ES3_BIT;
    CfgAttribs[4] := EGL_RED_SIZE;        CfgAttribs[5] := 8;
    CfgAttribs[6] := EGL_GREEN_SIZE;      CfgAttribs[7] := 8;
    CfgAttribs[8] := EGL_BLUE_SIZE;       CfgAttribs[9] := 8;
    CfgAttribs[10] := EGL_ALPHA_SIZE;     CfgAttribs[11] := 8;
    CfgAttribs[12] := EGL_NONE;
    NumCfg := 0;
    Cfg := nil;
    if (not FnEglChooseConfig(FEGLDisplay, @CfgAttribs[0], @Cfg, 1, @NumCfg)) or (NumCfg < 1) then
      raise Exception.Create('eglChooseConfig found no ES3 pbuffer config.');

    PbufAttribs[0] := EGL_WIDTH;  PbufAttribs[1] := 1;
    PbufAttribs[2] := EGL_HEIGHT; PbufAttribs[3] := 1;
    PbufAttribs[4] := EGL_NONE;
    FEGLSurface := FnEglCreatePbufferSurface(FEGLDisplay, Cfg, @PbufAttribs[0]);
    if FEGLSurface = nil then
      raise Exception.Create('eglCreatePbufferSurface failed.');

    { Request OpenGL ES 3.1 (CLIENT_VERSION 3 + MINOR_VERSION 1); drivers
      that reject the minor attribute get a plain 3.0 request - the
      compute support check below still gates everything hard. }
    CtxAttribs[0] := EGL_CONTEXT_CLIENT_VERSION; CtxAttribs[1] := 3;
    CtxAttribs[2] := EGL_CONTEXT_MINOR_VERSION;  CtxAttribs[3] := 1;
    CtxAttribs[4] := EGL_NONE;
    FEGLContext := FnEglCreateContext(FEGLDisplay, Cfg, EGL_NO_CONTEXT, @CtxAttribs[0]);
    if FEGLContext = nil then
    begin
      CtxAttribs[0] := EGL_CONTEXT_CLIENT_VERSION; CtxAttribs[1] := 3;
      CtxAttribs[2] := EGL_NONE;
      FEGLContext := FnEglCreateContext(FEGLDisplay, Cfg, EGL_NO_CONTEXT, @CtxAttribs[0]);
    end;
    if FEGLContext = nil then
      raise Exception.Create('eglCreateContext failed.');
    if not FnEglMakeCurrent(FEGLDisplay, FEGLSurface, FEGLSurface, FEGLContext) then
      raise Exception.Create('eglMakeCurrent failed.');
    FContextBound := True;

    LoadGLFunctions;
    if (not Assigned(FnDispatchCompute)) or (not Assigned(FnBindImageTexture)) then
      raise Exception.Create('OpenGL ES 3.1 compute shaders not available on this device.');
    {$IFDEF ANDROID}
    FIsGLES := True;
    {$ELSE}
    FIsGLES := DetectIsGLES;
    {$ENDIF}
    if not FIsGLES then
      AppendDebugLog('EGL context does not report OpenGL ES - shader headers stay desktop GLSL 4.30');
    InitShaders;
    InitGLResources;
    FGLReady := True;


    { Lightweight GPU snapshot for GLES: renderer + version strings instead
      of the desktop Yutani.GPUInfo benchmark, plus the mobile budget as
      the recommendation. }
    Renderer := '';
    Version := '';
    if Assigned(FnGetString) then
    begin
      Renderer := AnsiString(FnGetString(GL_RENDERER));
      Version := AnsiString(FnGetString(GL_VERSION));
    end;
    FGpuInfoText := string(Renderer) + ' / ' + string(Version);
    FGpuRecommendedParticles := MOBILE_PARTICLE_BUDGET;
    AppendDebugLog('Headless EGL GLES context ready: ' + FGpuInfoText +
      Format(' (EGL %d.%d, budget %d)', [Major, Minor, MOBILE_PARTICLE_BUDGET]));
    Result := True;
  except
    on E: Exception do
    begin
      FGLFailed := True;
      AppendDebugLog('EGL init FAILED: ' + E.Message);
      EglRelease;
      Result := False;
    end;
  end;
end;
{$ENDIF}
{$IFDEF MSWINDOWS}
procedure TSkChaos.LoadGLFunctions;

  function GetProc(const Name: AnsiString): Pointer;
  begin
    Result := wglGetProcAddress(PAnsiChar(Name));
    if (Result = nil) or (NativeUInt(Result) <= 3) or (NativeUInt(Result) = NativeUInt(-1)) then
      Result := GetProcAddress(GetModuleHandle('opengl32.dll'), PAnsiChar(Name));
  end;

begin
  FnCreateShader := GetProc('glCreateShader');
  FnDeleteShader := GetProc('glDeleteShader');
  FnShaderSource := GetProc('glShaderSource');
  FnCompileShader := GetProc('glCompileShader');
  FnGetShaderiv := GetProc('glGetShaderiv');
  FnGetShaderInfoLog := GetProc('glGetShaderInfoLog');
  FnCreateProgram := GetProc('glCreateProgram');
  FnAttachShader := GetProc('glAttachShader');
  FnLinkProgram := GetProc('glLinkProgram');
  FnDeleteProgram := GetProc('glDeleteProgram');
  FnGetProgramiv := GetProc('glGetProgramiv');
  FnGetProgramInfoLog := GetProc('glGetProgramInfoLog');
  FnUseProgram := GetProc('glUseProgram');
  FnGetUniformLocation := GetProc('glGetUniformLocation');
  FnUniform1f := GetProc('glUniform1f');
  FnUniform2f := GetProc('glUniform2f');
  FnUniform3f := GetProc('glUniform3f');
  FnUniform4f := GetProc('glUniform4f');
  FnUniform1i := GetProc('glUniform1i');
  FnUniform1ui := GetProc('glUniform1ui');
  FnDispatchCompute := GetProc('glDispatchCompute');
  FnMemoryBarrier := GetProc('glMemoryBarrier');
  FnGenBuffers := GetProc('glGenBuffers');
  FnDeleteBuffers := GetProc('glDeleteBuffers');
  FnBindBuffer := GetProc('glBindBuffer');
  FnBufferData := GetProc('glBufferData');
  FnBufferSubData := GetProc('glBufferSubData');
  FnBindBufferBase := GetProc('glBindBufferBase');
  FnMapBufferRange := GetProc('glMapBufferRange');
  FnBufferStorage := GetProc('glBufferStorage');
  FnUnmapBuffer := GetProc('glUnmapBuffer');
  FnGenTextures := GetProc('glGenTextures');
  FnDeleteTextures := GetProc('glDeleteTextures');
  FnBindTexture := GetProc('glBindTexture');
  FnTexParameteri := GetProc('glTexParameteri');
  FnTexStorage2D := GetProc('glTexStorage2D');
  FnActiveTexture := GetProc('glActiveTexture');
  FnBindImageTexture := GetProc('glBindImageTexture');
  FnGetTexImage := GetProc('glGetTexImage');
  {   v0.53 - shared cross-platform additions (version probe + GLES FBO
    readback); core functions, present on desktop GL as well. }
  FnGetString := GetProc('glGetString');
  FnGenFramebuffers := GetProc('glGenFramebuffers');
  FnDeleteFramebuffers := GetProc('glDeleteFramebuffers');
  FnBindFramebuffer := GetProc('glBindFramebuffer');
  FnFramebufferTexture2D := GetProc('glFramebufferTexture2D');
  FnReadPixels := GetProc('glReadPixels');
  FnCreateContextAttribs := GetProc('wglCreateContextAttribsARB');
  if not Assigned(FnDispatchCompute) or not Assigned(FnBindImageTexture) then
    raise Exception.Create('OpenGL 4.3 Compute Shaders nicht verfuegbar');
  { glBufferStorage (GL 4.4) drives the zero-copy persistent readback PBO;
     without it (or with USE_PERSISTENT_PBO_READBACK = False) the code falls
     back to the classic map/copy path. }
  FHasBufferStorage := USE_PERSISTENT_PBO_READBACK and Assigned(FnBufferStorage);
end;
{$ELSE}
procedure TSkChaos.LoadGLFunctions;

  function GetProc(const Name: AnsiString): Pointer;
  begin
    Result := GLESLoadProc(Name);
  end;

begin
  FnCreateShader := GetProc('glCreateShader');
  FnDeleteShader := GetProc('glDeleteShader');
  FnShaderSource := GetProc('glShaderSource');
  FnCompileShader := GetProc('glCompileShader');
  FnGetShaderiv := GetProc('glGetShaderiv');
  FnGetShaderInfoLog := GetProc('glGetShaderInfoLog');
  FnCreateProgram := GetProc('glCreateProgram');
  FnAttachShader := GetProc('glAttachShader');
  FnLinkProgram := GetProc('glLinkProgram');
  FnDeleteProgram := GetProc('glDeleteProgram');
  FnGetProgramiv := GetProc('glGetProgramiv');
  FnGetProgramInfoLog := GetProc('glGetProgramInfoLog');
  FnUseProgram := GetProc('glUseProgram');
  FnGetUniformLocation := GetProc('glGetUniformLocation');
  FnUniform1f := GetProc('glUniform1f');
  FnUniform2f := GetProc('glUniform2f');
  FnUniform3f := GetProc('glUniform3f');
  FnUniform4f := GetProc('glUniform4f');
  FnUniform1i := GetProc('glUniform1i');
  FnUniform1ui := GetProc('glUniform1ui');
  FnDispatchCompute := GetProc('glDispatchCompute');
  FnMemoryBarrier := GetProc('glMemoryBarrier');
  FnGenBuffers := GetProc('glGenBuffers');
  FnDeleteBuffers := GetProc('glDeleteBuffers');
  FnBindBuffer := GetProc('glBindBuffer');
  FnBufferData := GetProc('glBufferData');
  FnBufferSubData := GetProc('glBufferSubData');
  FnBindBufferBase := GetProc('glBindBufferBase');
  FnMapBufferRange := GetProc('glMapBufferRange');
  FnBufferStorage := GetProc('glBufferStorage');
  FnUnmapBuffer := GetProc('glUnmapBuffer');
  FnGenTextures := GetProc('glGenTextures');
  FnDeleteTextures := GetProc('glDeleteTextures');
  FnBindTexture := GetProc('glBindTexture');
  FnTexParameteri := GetProc('glTexParameteri');
  FnTexStorage2D := GetProc('glTexStorage2D');
  FnActiveTexture := GetProc('glActiveTexture');
  FnBindImageTexture := GetProc('glBindImageTexture');
  FnGetTexImage := GetProc('glGetTexImage');
  FnGetString := GetProc('glGetString');
  FnGenFramebuffers := GetProc('glGenFramebuffers');
  FnDeleteFramebuffers := GetProc('glDeleteFramebuffers');
  FnBindFramebuffer := GetProc('glBindFramebuffer');
  FnFramebufferTexture2D := GetProc('glFramebufferTexture2D');
  FnReadPixels := GetProc('glReadPixels');
  if not Assigned(FnDispatchCompute) or not Assigned(FnBindImageTexture) then
    raise Exception.Create('OpenGL ES 3.1 Compute Shaders nicht verfuegbar');
  { glBufferStorage is GL 4.4 / ES 3.2 - GLES 3.1 has neither the function
    nor the persistent-mapped readback, so the classic glMapBufferRange +
    System.Move + glUnmapBuffer path below is the ONLY readback here. }
  FHasBufferStorage := False;
end;
{$ENDIF}

{   v0.53 - runtime shader header translation (see the interface comment):
  swaps the leading '#version 430 core' of a compute source for the GLSL ES
  3.10 header and leaves every other line untouched. }
function PrepareShaderForGL(const ASrc: AnsiString; AIsGLES: Boolean): AnsiString;
const
  DESKTOP_HEADER: AnsiString = '#version 430 core';
  ES_HEADER: AnsiString =
    '#version 310 es'#10 +
    'precision highp float;'#10 +
    'precision highp int;'#10 +
    'precision highp image2D;'#10;
var
  P: Integer;
begin
  if not AIsGLES then
    Exit(ASrc);
  P := Pos(DESKTOP_HEADER, ASrc);
  if P > 0 then
    Result := Copy(ASrc, 1, P - 1) + ES_HEADER + Copy(ASrc, P + Length(DESKTOP_HEADER) + 1, MaxInt)
  else
  begin
    { Unexpected header layout: prepend the ES header verbatim and let the
      compiler log report the (then duplicated) version line. }
    Result := ES_HEADER + ASrc;
  end;
end;

{ Runtime dialect probe: True while the current context identifies itself
  as OpenGL ES (glGetString(GL_VERSION) -> 'OpenGL ES 3.1 ...'). Called
  once per context creation on the render thread. }
function TSkChaos.DetectIsGLES: Boolean;
var
  V: AnsiString;
begin
  Result := False;
  if not Assigned(FnGetString) then
    Exit;
  V := AnsiString(FnGetString(GL_VERSION));
  if V = '' then
    Exit;
  Result := Pos(AnsiString('OpenGL ES'), V) > 0;
end;

{ UI thread (MouseDown / MouseMove): store the pointer position in
  control-local coordinates plus its age stamp. Plain field writes - see
  the field comment for the threading contract. }
procedure TSkChaos.PublishTouchSample(const AX, AY: Single);
begin
  FTouchLocalX := AX;
  FTouchLocalY := AY;
  FTouchSampleTick := TStopwatch.GetTimestamp;
  FTouchHasSample := True;
end;

{ Render thread: fresh sample? A finger lift / mouse leave simply stops
  refreshing the stamp, so after TOUCH_SAMPLE_TIMEOUT the pointer counts
  as outside the control (uMouseLocal parks at -9999, hover dim releases). }
function TSkChaos.TouchSample(out ALocal: TPointF): Boolean;
var
  AgeSec: Double;
begin
  Result := False;
  if (not FTouchHasSample) or (FTouchSampleTick = 0) then
    Exit;
  AgeSec := (TStopwatch.GetTimestamp - FTouchSampleTick) / TStopwatch.Frequency;
  if AgeSec > TOUCH_SAMPLE_TIMEOUT then
    Exit;
  ALocal := PointF(FTouchLocalX, FTouchLocalY);
  Result := True;
end;

{   v0.53 - GL teardown, called from the destructor AFTER inherited joined
  the render thread (TSkiaCustomThreadedBase.Destroy -> StopThread ->
  WaitFor), so this is the only thread left holding the context. Windows:
  classic WGL teardown; Android / Linux: EGL release in the
  uDataSetGLESFilter order (delete GL objects while the context is still
  current, then unbind, destroy, terminate, dlclose ref-counted). }
{$IFDEF MSWINDOWS}
procedure TSkChaos.CleanupGLContext;
begin
  if FGLContext <> 0 then
  begin
    wglMakeCurrent(FDummyDC, FGLContext);
    if Assigned(FnDeleteTextures) and (FOutputTex <> 0) then
      FnDeleteTextures(1, @FOutputTex);
    if Assigned(FnDeleteBuffers) then
    begin
      if FParticleSSBO <> 0 then
        FnDeleteBuffers(1, @FParticleSSBO);
      if FDepthSSBO <> 0 then
        FnDeleteBuffers(1, @FDepthSSBO);
      if FPBOs[0] <> 0 then
        FnDeleteBuffers(1, @FPBOs[0]);
      if FPBOs[1] <> 0 then
        FnDeleteBuffers(1, @FPBOs[1]);
    end;
    if Assigned(FnDeleteProgram) then
    begin
      if FParticleProgram <> 0 then
        FnDeleteProgram(FParticleProgram);
      if FClearProgram <> 0 then
        FnDeleteProgram(FClearProgram);
      if FDepthProgram <> 0 then
        FnDeleteProgram(FDepthProgram);
      if FHoloProgram <> 0 then
        FnDeleteProgram(FHoloProgram);
    end;
    wglMakeCurrent(0, 0);
    wglDeleteContext(FGLContext);
    FGLContext := 0;
  end;
  if (FDummyDC <> 0) and (FDummyWnd <> 0) then
    ReleaseDC(FDummyWnd, FDummyDC);
  if FDummyWnd <> 0 then
    DestroyWindow(FDummyWnd);
  FDummyWnd := 0;
  FDummyDC := 0;
  FGLReady := False;
end;
{$ELSE}
procedure TSkChaos.CleanupGLContext;
begin
  if FEGLContext <> nil then
  begin
    { Delete the GL objects while the context is STILL current ... }
    FnEglMakeCurrent(FEGLDisplay, FEGLSurface, FEGLSurface, FEGLContext);
    if Assigned(FnDeleteTextures) and (FOutputTex <> 0) then
      FnDeleteTextures(1, @FOutputTex);
    if Assigned(FnDeleteBuffers) then
    begin
      if FParticleSSBO <> 0 then
        FnDeleteBuffers(1, @FParticleSSBO);
      if FDepthSSBO <> 0 then
        FnDeleteBuffers(1, @FDepthSSBO);
      if FPBOs[0] <> 0 then
        FnDeleteBuffers(1, @FPBOs[0]);
      if FPBOs[1] <> 0 then
        FnDeleteBuffers(1, @FPBOs[1]);
      if FFBO <> 0 then
        FnDeleteFramebuffers(1, @FFBO);
    end;
    if Assigned(FnDeleteProgram) then
    begin
      if FParticleProgram <> 0 then
        FnDeleteProgram(FParticleProgram);
      if FClearProgram <> 0 then
        FnDeleteProgram(FClearProgram);
      if FDepthProgram <> 0 then
        FnDeleteProgram(FDepthProgram);
      if FHoloProgram <> 0 then
        FnDeleteProgram(FHoloProgram);
    end;
    { ... now safe to detach + destroy the context itself. }
    FnEglMakeCurrent(FEGLDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    FnEglDestroyContext(FEGLDisplay, FEGLContext);
    FnEglDestroySurface(FEGLDisplay, FEGLSurface);
    FnEglTerminate(FEGLDisplay);
    FEGLContext := nil;
    FEGLSurface := nil;
    FEGLDisplay := nil;
  end;
  { Drop this instance's library reference (the last one closes the libs). }
  EglRelease;
  FGLReady := False;
end;
{$ENDIF}
function TSkChaos.CompileShader(AShaderType: Cardinal; const ASrc: AnsiString): Cardinal;
var
  SrcPtr: PAnsiChar;
  Len, Status, LogLen: Integer;
  Log: AnsiString;
begin
  Result := FnCreateShader(AShaderType);
  SrcPtr := PAnsiChar(ASrc);
  Len := Length(ASrc);
  FnShaderSource(Result, 1, @SrcPtr, @Len);
  FnCompileShader(Result);
  FnGetShaderiv(Result, GL_COMPILE_STATUS, @Status);
  if Status = 0 then
  begin
    FnGetShaderiv(Result, GL_INFO_LOG_LENGTH, @LogLen);
    SetLength(Log, LogLen);
    if LogLen > 0 then
      FnGetShaderInfoLog(Result, LogLen, nil, PAnsiChar(Log));
    FnDeleteShader(Result);
    raise Exception.Create('Shader compile error: ' + string(Log));
  end;
end;

function TSkChaos.LinkProgram(const AShaders: array of Cardinal): Cardinal;
var
  I, Status, LogLen: Integer;
  Log: AnsiString;
begin
  Result := FnCreateProgram;
  for I := Low(AShaders) to High(AShaders) do
    FnAttachShader(Result, AShaders[I]);
  FnLinkProgram(Result);
  FnGetProgramiv(Result, GL_LINK_STATUS, @Status);
  if Status = 0 then
  begin
    FnGetProgramiv(Result, GL_INFO_LOG_LENGTH, @LogLen);
    SetLength(Log, LogLen);
    if LogLen > 0 then
      FnGetProgramInfoLog(Result, LogLen, nil, PAnsiChar(Log));
    FnDeleteProgram(Result);
    raise Exception.Create('Program link error: ' + string(Log));
  end;
  for I := Low(AShaders) to High(AShaders) do
    FnDeleteShader(AShaders[I]);
end;

procedure TSkChaos.InitShaders;
var
  PS, CS, HS, DS: Cardinal;
begin
  PS := CompileShader(GL_COMPUTE_SHADER, PrepareShaderForGL(PARTICLE_SRC, FIsGLES));
  CS := CompileShader(GL_COMPUTE_SHADER, PrepareShaderForGL(CLEAR_SRC, FIsGLES));
  FParticleProgram := LinkProgram([PS]);
  FClearProgram := LinkProgram([CS]);
  FnUseProgram(FParticleProgram);
  FLocP_DeltaTime := FnGetUniformLocation(FParticleProgram, 'uDeltaTime');
  FLocP_Time := FnGetUniformLocation(FParticleProgram, 'uTime');
  FLocP_Resolution := FnGetUniformLocation(FParticleProgram, 'uResolution');
  FLocP_ParticleCount := FnGetUniformLocation(FParticleProgram, 'uParticleCount');
  FLocP_BuildScanY := FnGetUniformLocation(FParticleProgram, 'uBuildScanY');
  FLocP_DespawnScanY := FnGetUniformLocation(FParticleProgram, 'uDespawnScanY');
  FLocP_State := FnGetUniformLocation(FParticleProgram, 'uState');
  FLocP_ChaosLevel := FnGetUniformLocation(FParticleProgram, 'uChaosLevel');
  FLocP_MouthOpen := FnGetUniformLocation(FParticleProgram, 'uMouthOpen');
  FLocP_EyeOpeness := FnGetUniformLocation(FParticleProgram, 'uEyeOpeness');
  FLocP_LookX := FnGetUniformLocation(FParticleProgram, 'uLookX');
  FLocP_LookY := FnGetUniformLocation(FParticleProgram, 'uLookY');
  FLocP_PivotY := FnGetUniformLocation(FParticleProgram, 'uPivotY');
  FLocP_EmotionMode := FnGetUniformLocation(FParticleProgram, 'uEmotionMode');
  FLocP_FaceColor := FnGetUniformLocation(FParticleProgram, 'uFaceColor');
  FLocP_EyeColor := FnGetUniformLocation(FParticleProgram, 'uEyeColor');
  FLocP_MouthColor := FnGetUniformLocation(FParticleProgram, 'uMouthColor');
  FLocP_AccentColor := FnGetUniformLocation(FParticleProgram, 'uAccentColor');
  FLocP_TrigY := FnGetUniformLocation(FParticleProgram, 'uTrigY');
  FLocP_TrigX := FnGetUniformLocation(FParticleProgram, 'uTrigX');
  FLocP_HighlightRect := FnGetUniformLocation(FParticleProgram, 'uHighlightRect');
  FLocP_HighlightPulse := FnGetUniformLocation(FParticleProgram, 'uHighlightPulse');
  FLocP_MinY := FnGetUniformLocation(FParticleProgram, 'uMinY');
  FLocP_MaxY := FnGetUniformLocation(FParticleProgram, 'uMaxY');
  FnUseProgram(FClearProgram);
  FLocC_Resolution := FnGetUniformLocation(FClearProgram, 'uResolution');
  FnUseProgram(0);
  { Holographic style shader for mesh / photo / hybrid sources. }
  DS := CompileShader(GL_COMPUTE_SHADER, PrepareShaderForGL(HOLO_DEPTH_SRC, FIsGLES));
  FDepthProgram := LinkProgram([DS]);
  HS := CompileShader(GL_COMPUTE_SHADER, PrepareShaderForGL(HOLO_PARTICLE_SRC, FIsGLES));
  FHoloProgram := LinkProgram([HS]);

  FnUseProgram(FHoloProgram);
  FLocH_DeltaTime := FnGetUniformLocation(FHoloProgram, 'uDeltaTime');
  FLocH_Time := FnGetUniformLocation(FHoloProgram, 'uTime');
  FLocH_Resolution := FnGetUniformLocation(FHoloProgram, 'uResolution');
  FLocH_ParticleCount := FnGetUniformLocation(FHoloProgram, 'uParticleCount');
  FLocH_State := FnGetUniformLocation(FHoloProgram, 'uState');
  FLocH_BuildScanY := FnGetUniformLocation(FHoloProgram, 'uBuildScanY');
  FLocH_DespawnScanY := FnGetUniformLocation(FHoloProgram, 'uDespawnScanY');
  FLocH_LookX := FnGetUniformLocation(FHoloProgram, 'uLookX');
  FLocH_LookY := FnGetUniformLocation(FHoloProgram, 'uLookY');
  FLocH_MouseLocal := FnGetUniformLocation(FHoloProgram, 'uMouseLocal');
  FLocH_MouseVel := FnGetUniformLocation(FHoloProgram, 'uMouseVel');
  FLocH_TouchEffectStyle := FnGetUniformLocation(FHoloProgram, 'uTouchEffectStyle');
  FLocH_TouchEffectColor := FnGetUniformLocation(FHoloProgram, 'uTouchEffectColor');
  FLocH_PivotY := FnGetUniformLocation(FHoloProgram, 'uPivotY');
  FLocH_HoloStyle := FnGetUniformLocation(FHoloProgram, 'uHoloStyle');
  FLocH_ParticleSize := FnGetUniformLocation(FHoloProgram, 'uParticleSize');
  FLocH_GlowIntensity := FnGetUniformLocation(FHoloProgram, 'uGlowIntensity');
  FLocH_RimLightStrength := FnGetUniformLocation(FHoloProgram, 'uRimLightStrength');
  FLocH_Alpha := FnGetUniformLocation(FHoloProgram, 'uAlpha');
  FLocH_Jitter := FnGetUniformLocation(FHoloProgram, 'uJitter');
  {   v0.7 - glitch burst strength. }
  FLocH_Glitch := FnGetUniformLocation(FHoloProgram, 'uGlitch');
  FLocH_FaceColor := FnGetUniformLocation(FHoloProgram, 'uFaceColor');
  FLocH_AccentColor := FnGetUniformLocation(FHoloProgram, 'uAccentColor');
  { Facial animation: eyelid / jaw deformation and the head-local frame. }
  FLocH_MouthOpen := FnGetUniformLocation(FHoloProgram, 'uMouthOpen');
  FLocH_EyeOpeness := FnGetUniformLocation(FHoloProgram, 'uEyeOpeness');
  { Eye brightness multiplier (panel slider, 0.1 .. 2.5). }
  FLocH_EyeBrightness := FnGetUniformLocation(FHoloProgram, 'uEyeBrightness');
  { Per-style eye size / alpha (preset knobs, pure uniforms). }
  FLocH_EyeSize := FnGetUniformLocation(FHoloProgram, 'uEyeSize');
  FLocH_EyeAlpha := FnGetUniformLocation(FHoloProgram, 'uEyeAlpha');
  { Eye tint for the holo program. }
  FLocH_EyeColor := FnGetUniformLocation(FHoloProgram, 'uEyeColor');
  { Independent eye-look selector (0 = follow HoloStyle). }
  FLocH_EyeStyle := FnGetUniformLocation(FHoloProgram, 'uEyeStyle');
  { Visible share of the eye sphere in the holo program. }
  FLocH_EyeFrontRatio := FnGetUniformLocation(FHoloProgram, 'uEyeFrontRatio');
  { Speech forcefield mouth height (panel slider) + holo-side emotion id
    for the mouth-corner modulation. }
  FLocH_SpeechYOffset := FnGetUniformLocation(FHoloProgram, 'uSpeechYOffset');
  FLocH_EmotionMode := FnGetUniformLocation(FHoloProgram, 'uEmotionMode');
  {   - subtile mood accents: tint colour + eased strength for the
    eyes / mouth-slit speech wave / rim light. }
  FLocH_MoodAccentTint := FnGetUniformLocation(FHoloProgram, 'uMoodAccentTint');
  FLocH_MoodTintStrength := FnGetUniformLocation(FHoloProgram, 'uMoodTintStrength');
  {   - lip-slit forcefield tuning pair. }
  FLocH_MouthForce := FnGetUniformLocation(FHoloProgram, 'uMouthForce');
  FLocH_MouthWidth := FnGetUniformLocation(FHoloProgram, 'uMouthWidth');
  FLocH_HeadCenter := FnGetUniformLocation(FHoloProgram, 'uHeadCenter');
  FLocH_HeadSize := FnGetUniformLocation(FHoloProgram, 'uHeadSize');
  FLocH_CustomInnerMesh := FnGetUniformLocation(FHoloProgram, 'uCustomInnerMesh');
  FLocH_Softness := FnGetUniformLocation(FHoloProgram, 'uSoftness');
  FLocH_RimPower := FnGetUniformLocation(FHoloProgram, 'uRimPower');
  FLocH_InnerAppearance := FnGetUniformLocation(FHoloProgram, 'uInnerAppearance');
  FLocH_TrigY := FnGetUniformLocation(FHoloProgram, 'uTrigY');
  FLocH_TrigX := FnGetUniformLocation(FHoloProgram, 'uTrigX');
  FnUseProgram(0);
end;

procedure TSkChaos.InitGLResources;
var
  SSBOSize: NativeInt;
begin
  FnGenBuffers(1, @FParticleSSBO);
  {   v0.53 - desktop keeps the full 2M pool; the mobile build caps the
    GPU-side (and CPU mirror) allocation at MOBILE_PARTICLE_MAX * 64 B =
    25.6 MB so a phone never has to carve 128 MB out of its heap / GPU. }
{$IFDEF MSWINDOWS}
  SSBOSize := NativeInt(PARTICLE_MAX) * SSBO_PARTICLE_SIZE;
{$ELSE}
  SSBOSize := NativeInt(MOBILE_PARTICLE_MAX) * SSBO_PARTICLE_SIZE;
{$ENDIF}
  FnBindBuffer(GL_SHADER_STORAGE_BUFFER, FParticleSSBO);
  FnBufferData(GL_SHADER_STORAGE_BUFFER, SSBOSize, nil, GL_DYNAMIC_COPY);
  FnBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  SetLength(FParticleCPU, SSBOSize);
  FillChar(FParticleCPU[0], SSBOSize, 0);
end;

procedure TSkChaos.EnsureOutputTexture(W, H: Integer);
var
  I: Integer;
  ImgInfo: TSkImageInfo;

  procedure SetupTex(Tex: Cardinal);
  begin
    FnBindTexture(GL_TEXTURE_2D, Tex);
    { GL_NEAREST: the texture is read 1:1 via glGetTexImage / image load-store
      and never sampled with filtering, so the filter state stays irrelevant
      and off the driver's sampled-image path. }
    FnTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    FnTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    FnTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    FnTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    FnTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, W, H);
  end;

begin
  { Drop the cached ISkImages first: they reference the old PBO mappings that
    are about to be (re)created, so they must not outlive their buffers. }
  FSkiaImages[0] := nil;
  FSkiaImages[1] := nil;
  FPBOMaps[0] := nil;
  FPBOMaps[1] := nil;
  if FOutputTex <> 0 then
    FnDeleteTextures(1, @FOutputTex);
  FnGenTextures(1, @FOutputTex);
  SetupTex(FOutputTex);

if FPrevTex <> 0 then FnDeleteTextures(1, @FPrevTex);
FnGenTextures(1, @FPrevTex);
SetupTex(FPrevTex);


  {$IFNDEF MSWINDOWS}
  { GLES readback target: the throwaway FBO glReadPixels pulls the image
    through (ES 3.1 has no glGetTexImage). Created once; the per-frame
    readback re-attaches the live FOutputTex, so resizes need no handling. }
  if FFBO = 0 then
    FnGenFramebuffers(1, @FFBO);
  {$ENDIF}
  { FPixelBuffer stays as the zero-initialised staging area of the classic
    readback fallback; the persistent path below does not touch it per frame. }
  SetLength(FPixelBuffer, W * H * 4);
  FillChar(FPixelBuffer[0], Length(FPixelBuffer), 0);
  FPBOSize := W * H * 4;
  ImgInfo := TSkImageInfo.Create(W, H, TSkColorType.BGRA8888, TSkAlphaType.Premul);
  for I := 0 to 1 do
    if FPBOs[I] <> 0 then
      FnDeleteBuffers(1, @FPBOs[I]);
  FnGenBuffers(2, @FPBOs[0]);
  if FHasBufferStorage then
  begin
    { Immutable, persistently mapped PBOs: glBufferStorage with READ+PERSISTENT
      +COHERENT lets the mapping live for the buffer's whole lifetime, so
      readback needs no per-frame map/unmap. Each PBO gets its own cached
      ISkImage wrapping its mapping (RasterFromPixmap only references the
      pixels, it does not copy), so the draw in RenderEffect can pick the
      image of the PBO that holds the finished frame - zero System.Move per
      frame and no wrapper allocation per frame. }
    for I := 0 to 1 do
    begin
      FnBindBuffer(GL_PIXEL_PACK_BUFFER, FPBOs[I]);
      FnBufferStorage(GL_PIXEL_PACK_BUFFER, FPBOSize, nil, GL_MAP_READ_BIT or GL_MAP_PERSISTENT_BIT or GL_MAP_COHERENT_BIT);
      FPBOMaps[I] := FnMapBufferRange(GL_PIXEL_PACK_BUFFER, 0, FPBOSize, GL_MAP_READ_BIT or GL_MAP_PERSISTENT_BIT or GL_MAP_COHERENT_BIT);
      if Assigned(FPBOMaps[I]) then
        FSkiaImages[I] := TSkImage.MakeFromRaster(ImgInfo, PByte(FPBOMaps[I]), W * 4);
    end;
    { If either mapping failed (driver quirk), the zero-copy path would run
      on a nil image - fall back to the classic path instead of showing mush.
      The PBOs already went through glBufferStorage (immutable storage), so
      they must be deleted and re-created before glBufferData can specify
      them again. }
    if (FPBOMaps[0] = nil) or (FPBOMaps[1] = nil) then
    begin
      FSkiaImages[0] := nil;
      FSkiaImages[1] := nil;
      FPBOMaps[0] := nil;
      FPBOMaps[1] := nil;
      FHasBufferStorage := False;
      for I := 0 to 1 do
        FnDeleteBuffers(1, @FPBOs[I]);
      FnGenBuffers(2, @FPBOs[0]);
      for I := 0 to 1 do
      begin
        FnBindBuffer(GL_PIXEL_PACK_BUFFER, FPBOs[I]);
        FnBufferData(GL_PIXEL_PACK_BUFFER, FPBOSize, nil, GL_STREAM_READ);
      end;
    end;
  end
  else
    for I := 0 to 1 do
    begin
      FnBindBuffer(GL_PIXEL_PACK_BUFFER, FPBOs[I]);
      FnBufferData(GL_PIXEL_PACK_BUFFER, FPBOSize, nil, GL_STREAM_READ);
    end;
  FnBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
  { Classic path (FHasBufferStorage = False, the AMD driver default): cache
    one ISkImage on FPixelBuffer - the staging buffer the fallback
    System.Move fills - so RenderEffect needs no MakeFromRaster allocation
    per frame on this path either. FPixelBuffer was (re)allocated above and
    must never be SetLength'd again afterwards, or this image would point
    into freed heap. }
  if not FHasBufferStorage then
    FSkiaImages[0] := TSkImage.MakeFromRaster(ImgInfo, @FPixelBuffer[0], W * 4);
  FPBOIndex := 0;
  FPBOHasData := False;
end;



//==============================================================================
// Face-Targets
//==============================================================================

procedure TSkChaos.GenerateFaceTargets;
var
  X, Y, Step, OffsetY, Idx, BudgetUsed: Integer;
  BitmapData: FMX.Graphics.TBitmapData;
  PixelColor: TAlphaColor;
  R: Byte;
  Helligkeit: Single;
  P: ^TParticleCPU;
  CenterX, CenterY: Single;
  DepthW, DepthH: Integer;

  procedure AddParticle(AFlag: Cardinal; AX, AY, AZ: Single);
  begin
    if BudgetUsed >= Integer(FParticleBudget) then
      Exit;
    P := @FParticleCPU[BudgetUsed * SSBO_PARTICLE_SIZE];
    FillChar(P^, SSBO_PARTICLE_SIZE, 0);
    P.PX := AX;
    P.PY := AY;
    P.PZ := AZ;
    P.TX := AX;
    P.TY := AY;
    P.TZ := AZ;
    P.Color := $FF00BFFF;
    P.Flags := AFlag;
    Inc(BudgetUsed);
  end;

  function GetPixel(X, Y: Integer): TAlphaColor;
  var
    PixPtr: PCardinal;
  begin
    PixPtr := PCardinal(PByte(BitmapData.Data) + (Y * BitmapData.Pitch) + (X * 4));
    Result := PixPtr^;
  end;

begin
  if not Assigned(FDepthMap) then
    Exit;
  if not FDepthMap.Map(TMapAccess.Read, BitmapData) then
    Exit;
  try
    { Same thread-safety as BuildMeshTargets: the face cloud writes the
      shared CPU particle buffer and count. }
    FDataLock.Enter;
    try
      DepthW := FDepthMap.Width;
      DepthH := FDepthMap.Height;
      BudgetUsed := 0;
      CenterX := DepthW / 2;
      CenterY := (DepthH - 28) / 2;
      FMinY := 10000;
      FMaxY := -10000;
    { Every depth-map face pixel is a region-1 (head) particle, so the head
      bounding box is the face's own extent - tracked below alongside FMinY /
      FMaxY and finalized before returning. }
      FHeadMinX := 10000;
      FHeadMaxX := -10000;
      FHeadMinY := 10000;
      FHeadMaxY := -10000;
      FHeadMinZ := 10000;
      FHeadMaxZ := -10000;
      Step := DEPTH_MAP_STEP;
      OffsetY := 28;
      for Y := OffsetY to DepthH - 1 do
      begin
        if ((Y - OffsetY) mod Step) <> 0 then
          Continue;
        for X := 0 to DepthW - 1 do
        begin
          if (X mod Step) <> 0 then
            Continue;
          PixelColor := GetPixel(X, Y);
          R := (PixelColor shr 16) and $FF;
          if R > 5 then
          begin
            Helligkeit := R / 255.0;
            AddParticle(1, (X - CenterX) * FScaleFactor, ((Y - OffsetY) - CenterY) * FScaleFactor, Helligkeit * 112.5);
            if P.PY < FMinY then
              FMinY := P.PY;
            if P.PY > FMaxY then
              FMaxY := P.PY;
          { Face pixels ARE the head region here, so they expand the head
            bounding box on all three axes (Z is the depth-from-brightness). }
            if P.PX < FHeadMinX then
              FHeadMinX := P.PX;
            if P.PX > FHeadMaxX then
              FHeadMaxX := P.PX;
            if P.PY < FHeadMinY then
              FHeadMinY := P.PY;
            if P.PY > FHeadMaxY then
              FHeadMaxY := P.PY;
            if P.PZ < FHeadMinZ then
              FHeadMinZ := P.PZ;
            if P.PZ > FHeadMaxZ then
              FHeadMaxZ := P.PZ;
          end;
        end;
      end;
      for Idx := 0 to 49 do
        AddParticle(2, (-45 + Cos((Idx / 50) * 2 * Pi) * 22), (-50 + Sin((Idx / 50) * 2 * Pi) * 8), 40.0);
      for Idx := 0 to 49 do
        AddParticle(3, (45 + Cos((Idx / 50) * 2 * Pi) * 22), (-50 + Sin((Idx / 50) * 2 * Pi) * 8), 40.0);
      for Idx := 0 to 39 do
        AddParticle(4, Cos((Idx / 40) * 2 * Pi) * 35, (65 + Sin((Idx / 40) * 2 * Pi) * 4), 35.0);
      FPivotY := FMinY + (FMaxY - FMinY) * FNeckPivotRatio;
    { Fold the face extent into the head center / size frame before the
      ornament rings (regions 2-4) below only add non-head particles. }
      FinalizeHeadBounds;
      FParticleCount := BudgetUsed;
    finally
      FDataLock.Leave;
    end;
  finally
    FDepthMap.Unmap(BitmapData);
  end;
end;

procedure TSkChaos.UploadSSBO;
begin
  { Do NOT touch GL here: this runs on the UI thread, where FGLContext is
    not current, so glBindBuffer / glBufferSubData would silently fail.
    Just flag the buffer as dirty; RenderEffect uploads it on the render
    thread where the context is bound. }
  FDataLock.Enter;
  try
    if (FParticleCount = 0) or (Length(FParticleCPU) = 0) then
      Exit;
    FSSBODirty := True;
  finally
    FDataLock.Leave;
  end;
end;

procedure TSkChaos.ReinitParticlesForForming;
var
  I: Integer;
  P: ^TParticleCPU;
begin
  { Runs on either thread: startup loads call it from the UI thread while
    the render thread is already dispatching, Spawn / RenderEffect call it
    from the render thread itself. TCriticalSection is re-entrant on the
    same thread, so nested call chains stay safe. }
  FDataLock.Enter;
  try
    // Scatter every particle to a random start offset near the vertical centre
    // so the forming animation lerps them toward their target (zoom-in effect
    // matching the CPU version's "Pos3D := Target + Random(30)-15, -15+Random(15)").
    for I := 0 to Integer(FParticleCount) - 1 do
    begin
      P := @FParticleCPU[I * SSBO_PARTICLE_SIZE];
      P^.PX := P^.TX + (Random(30) - 15);
      P^.PY := -15 + Random(15);
      P^.PZ := P^.TZ;
      P^.VX := 0;
      P^.VY := 0;
      P^.VZ := 0;
    end;
  finally
    FDataLock.Leave;
  end;
  UploadSSBO;
end;
//==============================================================================
// Uniforms / Dispatch
//==============================================================================

procedure ColorToVec4(C: TAlphaColor; out R, G, B, A: Single);
begin
  R := (C shr 16 and $FF) / 255;
  G := (C shr 8 and $FF) / 255;
  B := (C and $FF) / 255;
  A := (C shr 24 and $FF) / 255;
end;
{ Computes the head-rotation trig endpoint vectors and uploads them as the
  uTrigY / uTrigX uniforms. project3D in the shader mixes between these
  endpoints per particle (linear in the smoothstep weight w), which replaces
  the four per-particle sin/cos evaluations with two mix() calls:
    uTrigY = (cos ry_head, sin ry_head, cos ry_shoulder, sin ry_shoulder)
    uTrigX = (cos rx_head, sin rx_head, 1, 0)
  Head angles: ry = -uLookX * 0.4, rx = -uLookY * 0.25 (full rotation w=1);
  shoulder blend factor wy = 0.15 + 0.85 * 0 = 0.15 (w=0); rx has wx = w = 0
  at the shoulders, so the shoulder x-rotation endpoints are cos(0)=1,
  sin(0)=0. The mixed angle is not exactly the angle-weighted original, but
  the visual deviation is bounded (<1 % at mid weights) and it is exact at
  both ends. Called once per frame on the render thread. }

procedure TSkChaos.UploadTrigUniforms(ALocY, ALocX: Integer);
var
  RotY, RotX, Wy: Single;
begin
  RotY := -FLookX * 0.4;
  RotX := -FLookY * 0.25;
  Wy := 0.15; // 0.15 + 0.85 * 0 - shoulder endpoint of the wy blend
  // ry_head = rotY * 1.0 ; ry_shoulder = rotY * 0.15
  FnUniform4f(ALocY, Cos(RotY), Sin(RotY), Cos(RotY * Wy), Sin(RotY * Wy));
  // rx_head = rotX * 1.0 ; rx_shoulder = rotX * 0.0 -> (1, 0)
  FnUniform4f(ALocX, Cos(RotX), Sin(RotX), 1.0, 0.0);
end;

procedure TSkChaos.ApplyUniforms(ATime, ADeltaTime: Double);
var
  R, G, B, A: Single;
  StateInt, OrdEmo: Integer;
begin
  FnUseProgram(FParticleProgram);
  case FState of
    csForming:
      StateInt := 0;
    csActive:
      StateInt := 1;
    csFading:
      StateInt := 2;
    csFinished:
      StateInt := 3;
  else
    StateInt := 0;
  end;
  FnUniform1f(FLocP_DeltaTime, ADeltaTime);
  FnUniform1f(FLocP_Time, ATime);
  FnUniform2f(FLocP_Resolution, CHAOS_WIDTH, CHAOS_HEIGHT);
  FnUniform1ui(FLocP_ParticleCount, FParticleCount);
  FnUniform1f(FLocP_BuildScanY, FBuildScanY);
  FnUniform1f(FLocP_DespawnScanY, FDespawnScanY);
  FnUniform1i(FLocP_State, StateInt);
  FnUniform1f(FLocP_ChaosLevel, FChaosLevel);
  FnUniform1f(FLocP_MouthOpen, FMouthOpen);
  FnUniform1f(FLocP_EyeOpeness, FEyeOpeness);
  FnUniform1f(FLocP_LookX, FLookX);
  FnUniform1f(FLocP_LookY, FLookY);
  FnUniform1f(FLocP_PivotY, FPivotY);
  UploadTrigUniforms(FLocP_TrigY, FLocP_TrigX);
  OrdEmo := Ord(FEmotionMode);
  FnUniform1i(FLocP_EmotionMode, OrdEmo);
  ColorToVec4(FFaceColor, R, G, B, A);
  FnUniform4f(FLocP_FaceColor, R, G, B, A);
  ColorToVec4(FEyeColor, R, G, B, A);
  FnUniform4f(FLocP_EyeColor, R, G, B, A);
  ColorToVec4(FMouthColor, R, G, B, A);
  FnUniform4f(FLocP_MouthColor, R, G, B, A);
  ColorToVec4(FAccentColor, R, G, B, A);
  FnUniform4f(FLocP_AccentColor, R, G, B, A);
end;

procedure TSkChaos.DispatchClear;
var
  GX, GY: Cardinal;
begin
  FnUseProgram(FClearProgram);
  { The clear grid follows the live buffer size: mesh resizes swap the
    buffer dimensions, and a fixed grid would leave a smearing border. }
  FnUniform2f(FLocC_Resolution, FBufW, FBufH);
  FnBindImageTexture(0, FOutputTex, 0, 0, 0, $88B9, GL_RGBA8); // GL_WRITE_ONLY



  GX := (Cardinal(FBufW) + 15) div 16;
  GY := (Cardinal(FBufH) + 15) div 16;
  FnDispatchCompute(GX, GY, 1);
  FnMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
  FnUseProgram(0);
end;

procedure TSkChaos.DispatchFrame(ADeltaTime, ATime: Double);
var
  TotalGroups, GX, GY: Cardinal;
begin
  FnUseProgram(FParticleProgram);
  ApplyUniforms(ATime, ADeltaTime);
  {$IFDEF MSWINDOWS}
  FnBindImageTexture(0, FOutputTex, 0, 0, 0, GL_READ_WRITE, GL_RGBA8);
  {$ELSE}
  FnBindImageTexture(0, FPrevTex,   0, 0, 0, $88B8, GL_RGBA8); // GL_READ_ONLY (andere Textur!)
  FnBindImageTexture(1, FOutputTex, 0, 0, 0, $88B9, GL_RGBA8); // GL_WRITE_ONLY
  {$ENDIF}


  FnBindBufferBase(GL_SHADER_STORAGE_BUFFER, 0, FParticleSSBO);
  TotalGroups := (FParticleCount + 255) div 256;
  GX := TotalGroups;
  GY := 1;
  if GX > 65535 then
  begin
    GX := 65535;
    GY := (TotalGroups + 65534) div 65535;
  end;
  FnDispatchCompute(GX, GY, 1);
  FnMemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT or GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
  FnUseProgram(0);
end;

procedure TSkChaos.ReadbackToPixelBuffer;
{$IFDEF MSWINDOWS}
var
  ReadPBO, WritePBO: Cardinal;
  Mapped: Pointer;
{$ELSE}
type
  TGlGetErrorFunc = function: Cardinal; cdecl;
var
  PGetErr: TGlGetErrorFunc;
  Err: Cardinal;
{$ENDIF}
begin
{$IFDEF MSWINDOWS}
  if not (FHasBufferStorage and Assigned(FPBOMaps[0]) and Assigned(FPBOMaps[1])) then
  begin
    if FPBOHasData then
    begin
      ReadPBO := FPBOs[FPBOIndex xor 1];
      FnBindBuffer(GL_PIXEL_PACK_BUFFER, ReadPBO);
      Mapped := FnMapBufferRange(GL_PIXEL_PACK_BUFFER, 0, FPBOSize, GL_MAP_READ_BIT);
      if Mapped <> nil then
      begin
        System.Move(Mapped^, Pointer(FPixelBuffer)^, FPBOSize);
        FnUnmapBuffer(GL_PIXEL_PACK_BUFFER);
      end;
      FnBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
    end;
  end;
  WritePBO := FPBOs[FPBOIndex];
  FnBindBuffer(GL_PIXEL_PACK_BUFFER, WritePBO);
  FnBindTexture(GL_TEXTURE_2D, FOutputTex);
  FnGetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, nil);
  FnBindTexture(GL_TEXTURE_2D, 0);
  FnBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
  FPBOIndex := FPBOIndex xor 1;
  FPBOHasData := True;
{$ELSE}
  @PGetErr := GLESLoadProc('glGetError');
  if Assigned(PGetErr) then
  begin
    Err := PGetErr();
    if Err <> 0 then
      AppendDebugLog(Format('Err BEFORE Readback: $%x', [Err]));
  end;
  FnBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
  FnBindFramebuffer($8D40, FFBO);
  FnFramebufferTexture2D($8D40, $8CE0, $0DE1, FOutputTex, 0);
  if Assigned(PGetErr) then
  begin
    Err := PGetErr();
    if Err <> 0 then
      AppendDebugLog(Format('Err at FBO attach: $%x', [Err]));
  end;
  FnReadPixels(0, 0, FBufW, FBufH, $1908, $1401, Pointer(FPixelBuffer));
  if Assigned(PGetErr) then
  begin
    Err := PGetErr();
    if Err <> 0 then
      AppendDebugLog(Format('Err at ReadPixels: $%x (W=%d H=%d Len=%d)',
        [Err, FBufW, FBufH, Length(FPixelBuffer)]));
  end;
  FnBindFramebuffer($8D40, 0);
  SwizzleRGBAToBGRA(Pointer(FPixelBuffer), FPBOSize);
  FPBOHasData := True;
{$ENDIF}
end;





//==============================================================================
// RenderEffect
//==============================================================================

procedure TSkChaos.RenderEffect(const ACanvas: ISkCanvas; const ADest: TRectF; const ATime: Double);
var
  DeltaTime: Double;
  ScanSpeed: Single;
  Cur: TPoint;
  C, TopLeft: TPointF;
  Hover: Boolean;
  TargetMul: Single;
  { Idle life / touch force locals: CurValid gates every cursor consumer
    behind one GetCursorPos sample; Local is that sample in control
    coordinates; IdleTarget / IdleHead* shape the rest-pose drift;
    NewLocal* are the buffer-space cursor coordinates for the force
    field's velocity estimate. }
  CurValid: Boolean;
  local: TPointF;
  IdleTarget: Single;
  IdleHeadX, IdleHeadY: Single;
  NewLocalX, NewLocalY: Single;
  {   v0.7 - saccade weight for the look model below (full 1.0 while
    tracking the cursor so the ±0.18 bursts read as glancing around the
    pointer; the old 0.35 + 0.65 * idle blend while scanning). }
  SaccWeight: Single;
begin
  if not Active then
  begin
    inherited RenderEffect(ACanvas, ADest, ATime);
    Exit;
  end;
  { csFinished short-circuit: the despawn animation is over and the overlay
    must stay empty, so skip the entire clear/particle/blur/readback pipeline
    (and its GL dispatches) completely - GPU load in the hidden state drops
    to exactly zero instead of dispatching an empty frame every tick. The
    control is also hidden outright: an invisible FMX control stops the
    compositor from blending its (empty) layer, so DWM cost drops to zero
    too. Visible flips through TThread.Queue because this runs on the
    render thread; Spawn re-shows it. The Sleep(120) paces this branch to
    ~8 wake-ups per second, so the render thread's CPU share sits near
    0 % while the GL context stays warm for the next Spawn. }
  if FState = csFinished then
  begin
    if Visible then
      TThread.Queue(nil,
        procedure
        begin
          { Re-check on the UI thread: Spawn may have re-started the avatar
            between queueing and delivery, and the form may already be
            tearing down (same guard the base class uses for
            ThreadSafeInvalidate). }
          if (csDestroying in ComponentState) then
            Exit;
          if FState = csFinished then
            Visible := False;
        end);
    Sleep(120);
    Exit;
  end;
  { Guard the whole GL path against a zero-sized buffer: before the first
    resize / mesh load settles, EnsureOutputTexture would try to create a
    0x0 texture and the dispatch grid computation would divide by zero. }
  if (FBufW <= 0) or (FBufH <= 0) or (FPendingBufW <= 0) or (FPendingBufH <= 0) then
    Exit;
  if not FGLReady then
  begin
    {$IFDEF MSWINDOWS}
    wglMakeCurrent(0, 0);
    {$ENDIF}
    if not InitOffscreenGL then
      Exit;
    { First frame: create the buffer at the requested size. It equals the
      default CHAOS dims unless a mesh was loaded into an already resized
      control before the GL context existed. }
    EnsureOutputTexture(FPendingBufW, FPendingBufH);
    FBufW := FPendingBufW;
    FBufH := FPendingBufH;
    FBufResizePending := False;
    if FSourceType = srcDepthMap then
      GenerateFaceTargets
    else
      BuildMeshTargets(FMeshResult.Points);
    UploadSSBO;
    { Anchor DeltaTime on the init frame: ATime is the monotonic clock the
      base thread started long before the context existed, so without this
      the first csForming step would consume a huge (or negative) delta and
      the scanline jumps, which read as the sporadic startup freeze. }
    FLastTime := ATime;
  end;
  { RenderEffect always runs on the same background render thread of
    TSkiaCustomThreadedBase and nothing else ever binds FGLContext, so the
    context stays current from InitOffscreenGL on - no per-frame
    wglMakeCurrent needed. The lazy bind below runs once, on the first
    frame after the context is created. }
  if not FContextBound then
  begin
{$IFDEF MSWINDOWS}
    wglMakeCurrent(FDummyDC, FGLContext);
{$ELSE}
    { EGL: InitOffscreenGL already bound the headless context on this
      render thread and nothing else ever steals it; the defensive rebind
      keeps that invariant explicit (one eglMakeCurrent, first frame only). }
    FnEglMakeCurrent(FEGLDisplay, FEGLSurface, FEGLSurface, FEGLContext);
{$ENDIF}
    FContextBound := True;
  end;
  { Deferred buffer resize (SetAvatarSize / LoadMeshFile on the UI thread):
    GL objects may only be recreated with the context current on this
    thread, so requesters just publish FPendingBuf* and flag. Depth-map
    sources stay pinned to the default dims because the legacy pipeline
    renders at a fixed resolution. }
  if FSourceType = srcDepthMap then
  begin
    FPendingBufW := CHAOS_WIDTH;
    FPendingBufH := CHAOS_HEIGHT;
  end;
  if FBufResizePending or (FPendingBufW <> FBufW) or (FPendingBufH <> FBufH) then
  begin
    EnsureOutputTexture(FPendingBufW, FPendingBufH);
    FBufW := FPendingBufW;
    FBufH := FPendingBufH;
    FBufResizePending := False;
    { The cached images now wrap freshly mapped buffers whose contents are
      undefined, so hold the draw off until the next readback fills them. }
    FPBOHasData := False;
  end;
    // Deferred SSBO upload: UploadSSBO only sets FSSBODirty on the UI thread.
    // The actual GL upload must happen here, while FGLContext is current,
    // otherwise glBufferSubData silently fails and the GPU keeps rendering
    // the initial (anime_head_base_mesh) particle cloud no matter how often the CPU
    // buffer changes.
  FDataLock.Enter;
  try
    if FSSBODirty and (FParticleSSBO <> 0) and (FParticleCount > 0) and (Length(FParticleCPU) > 0) then
    begin
      FnBindBuffer(GL_SHADER_STORAGE_BUFFER, FParticleSSBO);
      FnBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, NativeInt(FParticleCount) * SSBO_PARTICLE_SIZE, @FParticleCPU[0]);
      FnBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
      FSSBODirty := False;
    end;
  finally
    FDataLock.Leave;
  end;

  // Real DeltaTime from the monotonic ATime the base thread passes in.
  if FLastTime = 0 then
    DeltaTime := 1.0 / 60.0
  else
    DeltaTime := ATime - FLastTime;
  FLastTime := ATime;
  if (DeltaTime <= 0) or (DeltaTime > 0.25) then
    DeltaTime := 1.0 / 60.0;

  { Mouse / touch sampling: one pointer sample per frame feeds every
    cursor-driven feature - mouse-follow look target, idle-still detection,
    the saccade / drift idle life below and the touch force field.
    Windows: GetCursorPos works while the window is click-through
    (WS_EX_TRANSPARENT), unlike mouse messages; the screen point is
    converted into the control's local frame with pure subtraction against
    the UI-thread-cached origin (the FMX scene tree behind ScreenToLocal
    must never be walked from this render thread).
    Android / Linux: the UI thread's MouseMove / MouseDown handlers
    publish the pointer through PublishTouchSample; TouchSample reads it
    back here with the freshness window, so finger lifts and leaving the
    control read as "outside" exactly like the desktop cursor does - no
    global cursor query exists there. }
  local := PointF(0, 0);
  Cur := Point(0, 0);
{$IFDEF MSWINDOWS}
  CurValid := GetCursorPos(Cur);
  if CurValid then
  begin
    local.X := Cur.X - FScreenOrigin.X;
    local.Y := Cur.Y - FScreenOrigin.Y;
  end;
{$ELSE}
  CurValid := TouchSample(local);
  if CurValid then
    Cur := Point(FScreenOrigin.X + Trunc(local.X), FScreenOrigin.Y + Trunc(local.Y));
{$ENDIF}
  if CurValid then
  begin
    if (FLastCursorPos.X = -99999) or (Abs(Cur.X - FLastCursorPos.X) > 2) or (Abs(Cur.Y - FLastCursorPos.Y) > 2) then
      FMouseStillTimer := 0
    else
      FMouseStillTimer := FMouseStillTimer + DeltaTime;
    FLastCursorPos := Cur;
  end;
  { Idle crossfade: with mouse-follow off, or once the cursor has rested
    for over 1.4 s, the idle drift / saccade life fades in over half a
    second. Any fresh movement (or re-enabling follow) fades it back out,
    so the idle animation never fights the active tracking. }
  if (not FMouseFollow) or (FMouseStillTimer > 1.4) then
    IdleTarget := 1.0
  else
    IdleTarget := 0.0;
  FIdleBlend := FIdleBlend + (IdleTarget - FIdleBlend) * EnsureRange(2.0 * DeltaTime, 0, 1);

  {   v0.7 - gaze anchor (layer 1): MouseFollow ON keeps the cursor the
    main anchor - the pointer position in look units (±1.2 / ±0.9 around
    the head centre) exactly as before, no easing here (the 4.5/s filter
    below smooths). MouseFollow OFF hands the anchor to the wander state
    machine: wide quadrant swings, fast 2-4-look saccade series and rest
    pauses inside the full-screen radius (-0.90..+0.90 X, -0.65..+0.65 Y)
    replace the old dead "ease back to centre" so the avatar keeps
    scanning the screen on its own. }
  if FMouseFollow then
  begin
    if CurValid and (FControlW > 0) then
    begin
      { Head centre from the cached screen rect - no LocalToScreen here,
        the scene tree is off-limits on the render thread. }
      C := PointF(FScreenOrigin.X + FControlW * 0.5, FScreenOrigin.Y + FControlH * 0.5);
      FCursorLookX := EnsureRange((Cur.X - C.X) / 300, -1.2, 1.2);
      FCursorLookY := EnsureRange((Cur.Y - C.Y) / 300, -0.9, 0.9);
    end;
  end
  else
    UpdateWanderGaze(DeltaTime);

  {   - Webcam face-follow (still layer 1): while the local tracker has a
    face AND the cursor has rested, the mirrored FaceNorm* values blend the
    anchor toward the user - the avatar watches the person in front of the
    camera instead of the pointer. The mouse keeps priority: the weight
    only rises while FMouseStillTimer > 0.35 ("Maus nicht gerade aktiv
    bewegt"), so a moving cursor instantly fades the face anchor out and
    the tracking above takes over again. See UpdateWebcamFaceGaze. }
  {$IFDEF MSWINDOWS}
  {   - Webcam face-follow (Windows-only module) ... render-thread cadence. }
  UpdateWebcamFaceGaze(DeltaTime, FMouseStillTimer > 0.35);
  {$ENDIF}

  {   v0.7 - saccade OFFSET layer (layer 2). MouseFollow ON: lively
    mini-BURSTS around the cursor anchor - 2-3 quick fixations inside the
    ±0.18 radius (±0.12 in Y) spaced 0.10-0.22 s, then a 0.6-1.6 s pause.
    The avatar tracks the pointer but looks alive around it instead of
    sticking to it like a laser dot. MouseFollow OFF: small micro-jolts
    only (the wander anchor owns the big travel); the old 30 % "big
    thinking glance" moved into the wander series. IdleLifeMotion =
    False skips the re-roll entirely and zeroes the targets, so the
    smoothed head pose glides back to the plain anchor. }
  if FIdleLifeMotion then
  begin
    FSaccadeTimer := FSaccadeTimer - DeltaTime;
    if FSaccadeTimer <= 0 then
    begin
      if FMouseFollow then
      begin
        { Burst pacing: a spent burst re-arms with 2-3 looks, each look
          rolls a fresh fixation inside the small radius; the short
          spacing chains the looks, the long pause separates bursts. }
        if FSaccadeBurstLeft <= 0 then
          FSaccadeBurstLeft := 2 + Random(2);
        Dec(FSaccadeBurstLeft);
        FSaccadeTargetX := (Random * 2 - 1) * 0.18;
        FSaccadeTargetY := (Random * 2 - 1) * 0.12;
        if FSaccadeBurstLeft > 0 then
          FSaccadeTimer := 0.10 + Random * 0.12
        else
          FSaccadeTimer := 0.6 + Random * 1.0;
      end
      else
      begin
        FSaccadeTargetX := (Random * 2 - 1) * 0.16;
        FSaccadeTargetY := (Random * 2 - 1) * 0.12;
        FSaccadeTimer := 0.55 + Random * 2.1;
      end;
    end;
  end
  else
  begin
    FSaccadeTargetX := 0;
    FSaccadeTargetY := 0;
  end;

  { Idle head drift: a multi-sinus breathing / floating pattern (two
    incommensurate frequencies per axis) replaces the rigid (0, 0) rest
    pose. FIdleBlend gates it, so the drift only owns the head while the
    cursor rests or follow is off; IdleLifeMotion = False collapses it
    to zero so the rest pose is perfectly still. }
  if FIdleLifeMotion then
  begin
    IdleHeadX := (Sin(ATime * 0.43) * 0.09 + Sin(ATime * 1.13) * 0.035) * FIdleBlend;
    IdleHeadY := (Sin(ATime * 0.31) * 0.06 + Sin(ATime * 0.87) * 0.025) * FIdleBlend;
  end
  else
  begin
    IdleHeadX := 0;
    IdleHeadY := 0;
  end;

  { Saccade smoothing: the rolled targets are chased, not instant jumps -
    FSaccadeX/Y ease toward FSaccadeTarget* at 10/s, so a new fixation
    glides in over roughly a tenth of a second instead of snapping the
    head within a single frame. }
  FSaccadeX := FSaccadeX + (FSaccadeTargetX - FSaccadeX) * EnsureRange(10.0 * DeltaTime, 0, 1);
  FSaccadeY := FSaccadeY + (FSaccadeTargetY - FSaccadeY) * EnsureRange(10.0 * DeltaTime, 0, 1);

  {   v0.7 - AI gaze override (layer 3): while a [look_*] direction or a
    LookAtNormalized target is parked (FGazeOverrideTimer > 0) the
    override owns the gaze for its remaining hold; the timer running out
    (or [look_user]) lets the crossfade FGazeOverrideActive ease back to
    0 and the normal cursor / wander tracking resumes without a snap.
    Attack AND release both run at 2.5/s, so entering and leaving the
    override read as a soft head/gaze glide. The targets already carry
    their final look units ([look_*]: ±2.2 / ±1.5 beyond the tracking
    rail so the gesture reads; LookAtNormalized: clamped -1..1, 1:1), so
    the blend below needs no per-axis scaling. }
  if FGazeOverrideTimer > 0 then
    FGazeOverrideTimer := FGazeOverrideTimer - DeltaTime;
  if FGazeOverrideTimer > 0 then
    FGazeOverrideActive := FGazeOverrideActive + (1.0 - FGazeOverrideActive) * EnsureRange(2.5 * DeltaTime, 0, 1)
  else
    FGazeOverrideActive := FGazeOverrideActive + (0.0 - FGazeOverrideActive) * EnsureRange(2.5 * DeltaTime, 0, 1);
  if FGazeOverrideActive < 0.001 then
  begin
    FGazeOverrideActive := 0;
    FGazeTargetX := 0;
    FGazeTargetY := 0;
  end;

  {   - mood accent fade: advance the ~4-second tint window (render
    thread side; SetEmotionMode only arms it). The glitch decay rides
    along - same render-thread cadence, pure field update. }
  UpdateMoodAccentTint(DeltaTime);
  UpdateGlitch(DeltaTime);

  { Look model: the whole head - eyes rigidly included - rotates toward the
    gaze anchor on the 4.5/s neck-pivot filter (uLookX/uLookY), carrying
    the idle drift and the eased saccade offsets. There is no separate eye
    offset any more: the eye particles used to slide out of their sockets
    when pushed sideways, so they now rotate with the skull and isEye is
    purely the dim-blink flag.
      v0.7 - saccade weight: 1.0 while the cursor is tracked (the small
    ±0.18 bursts are MEANT to read as glancing around the pointer - the
    old 0.35 base would swallow them) and the classic
    0.35 + 0.65 * FIdleBlend blend while resting / scanning. }
  if FMouseFollow then
    SaccWeight := 1.0
  else
    SaccWeight := 0.35 + 0.65 * FIdleBlend;
  FLookX := FLookX + ((FCursorLookX + IdleHeadX + FSaccadeX * SaccWeight) - FLookX) * EnsureRange(4.5 * DeltaTime, 0, 1);
  FLookY := FLookY + ((FCursorLookY + IdleHeadY + FSaccadeY * SaccWeight) - FLookY) * EnsureRange(4.5 * DeltaTime, 0, 1);

  {   - gaze override blend: the AI-commanded target ([look_*] directions
    at ±2.2 / ±1.5, LookAtNormalized's precise screen areas at 1:1)
    replaces the tracking result proportionally to the eased
    FGazeOverrideActive weight. At weight 0 the line is an exact no-op
    (the look model above survives untouched); at weight 1 the gaze
    fully follows the commanded target. The final mix stays inside the
    ±2.5 / ±2.0 clamp the gesture springs already apply below. }
  if FGazeOverrideActive > 0.001 then
  begin
    FLookX := FLookX + (FGazeTargetX - FLookX) * FGazeOverrideActive;
    FLookY := FLookY + (FGazeTargetY - FLookY) * FGazeOverrideActive;
  end;

  { AI head gestures: the gesture springs (impulsed by the AI action tags)
    ride on top of the look model as an additive offset - they never fight
    the tracking because they decay to zero within a second. }
  UpdateGestureSprings(DeltaTime);
  FLookX := EnsureRange(FLookX + FGestureOffsetX * 0.5, -2.5, 2.5);
  FLookY := EnsureRange(FLookY + FGestureOffsetY * 0.5, -2.0, 2.0);

  { 60-FPS lip-sync: while the voice pipeline speaks (or mirrors the live
    microphone in LipSyncOnly mode) the mouth follows the amplitude envelope;
    when silent it eases back to the manual MouthOpen rest value. }
  {$IFDEF MSWINDOWS}
  if FVoicePipeline <> nil then
    UpdateLipSync(DeltaTime);
  {$ENDIF}

  { Send-to-monitor jump: the host window was moved by SendToDisplay on
    the UI thread. Park the touch state outside and zero the velocity
    here on the render thread (the fields below are owned by this
    thread once per frame), so the next cursor sample starts from a calm
    field instead of a delta spike across monitors. }
  if TInterlocked.Exchange(FTouchResetPending, 0) <> 0 then
  begin
    FMouseLocalX := -9999;
    FMouseLocalY := -9999;
    FMouseVelX := 0;
    FMouseVelY := 0;
    FMouseInside := False;
  end;

  { Touch force field: while the cursor is over the control its local
    position is scaled into buffer coordinates and the per-frame screen
    delta feeds a smoothed velocity (buffer px / s, clamped to +-800).
    Outside, the position marker goes to (-9999, -9999) so the shader's
    radius test never fires and the velocity decays exponentially, so a
    re-entering cursor starts from a calm field. TouchEffectsEnabled =
    False takes the same outside path unconditionally - no velocity
    tracking, no per-frame state updates, the shader branch never fires. }
  if FTouchEffectsEnabled and (not FDragging) and CurValid and (local.X >= 0) and (local.Y >= 0) and (local.X < FControlW) and (local.Y < FControlH) then
  begin
    NewLocalX := local.X * (FBufW / Max(FControlW, 1));
    NewLocalY := local.Y * (FBufH / Max(FControlH, 1));
    if FMouseInside then
    begin
      FMouseVelX := FMouseVelX * 0.85 + (NewLocalX - FMouseLocalX) / Max(DeltaTime, 0.001) * 0.15;
      FMouseVelY := FMouseVelY * 0.85 + (NewLocalY - FMouseLocalY) / Max(DeltaTime, 0.001) * 0.15;
      FMouseVelX := EnsureRange(FMouseVelX, -800, 800);
      FMouseVelY := EnsureRange(FMouseVelY, -800, 800);
    end
    else
    begin
      FMouseVelX := 0;
      FMouseVelY := 0;
    end;
    FMouseLocalX := NewLocalX;
    FMouseLocalY := NewLocalY;
    FMouseInside := True;
  end
  else
  begin
    FMouseLocalX := -9999;
    FMouseLocalY := -9999;
    FMouseInside := False;
    FMouseVelX := FMouseVelX * 0.85;
    FMouseVelY := FMouseVelY * 0.85;
  end;

  { Auto-dim on hover: the cursor test runs against the cached screen rect
    (FScreenOrigin + FControlW/H, refreshed on the UI thread), so it keeps
    working while the window is click-through (WS_EX_TRANSPARENT never
    delivers WM_MOUSEMOVE - but GetCursorPos always reports the true
    position) and costs nothing on the render thread.
    FCurrentHoverAlphaMul eases toward AUTO_DIM_ALPHA or back to 1.0 with
    AUTO_DIM_SPEED per second; ApplyHoloUniforms multiplies it onto
    uAlpha. }
  if FAutoDimOnHover then
  begin
    Hover := False;
    if CurValid and (FControlW > 0) then
    begin
      TopLeft := PointF(FScreenOrigin.X, FScreenOrigin.Y);
      Hover := (Cur.X >= TopLeft.X) and (Cur.X <= TopLeft.X + FControlW) and (Cur.Y >= TopLeft.Y) and (Cur.Y <= TopLeft.Y + FControlH);
    end;
    if Hover then
      TargetMul := AUTO_DIM_ALPHA
    else
      TargetMul := 1.0;
    FCurrentHoverAlphaMul := FCurrentHoverAlphaMul + (TargetMul - FCurrentHoverAlphaMul) * EnsureRange(AUTO_DIM_SPEED * DeltaTime, 0, 1);
  end
  else
    FCurrentHoverAlphaMul := 1.0;

  {   - Paket B - system senses poll + avatar touch poke accumulation
    (render thread cadence, both essentially free per frame: the senses
    object's own interval timers gate every expensive sample - process
    snapshot, power status, CPU deltas - while the touch poke only
    compares fields it already computed above). UpdateTouchPoke consumes
    the same cursor sample (CurValid / local) the force field used, so
    pokes and force feel share one truth about "cursor on avatar". }
  {$IFDEF MSWINDOWS}
  PollSystemSenses(DeltaTime);
  {$ENDIF}
  UpdateTouchPoke(DeltaTime, local, CurValid and (local.X >= 0) and (local.Y >= 0) and (local.X < FControlW) and (local.Y < FControlH));

  FGlobalTime := ATime;

  { Procedural auto-blink with a natural rhythm: FBlinkTimer counts up
    through the current pause FNextBlinkDelay, then a blink of slightly
    randomized length runs (BlinkDuration base +- 25 ms). After each blink
    the next pause is re-rolled - 18 % of blinks chain into a double
    blink after only 0.14-0.22 s, the rest pause 1.8-6.2 s with a
    power distribution biased toward shorter gaps, so the rhythm never
    reads as a metronome. FBlinkPhase follows a squared half sine
    (0 -> 1 -> 0): the square eases the fade in and out at both ends of
    the blink instead of snapping. The phase is applied as a factor onto
    FEyeOpeness at upload time (ApplyHoloUniforms), never written back
    into FEyeOpeness itself - the manual EyeState property stays
    authoritative. }
  if FAutoBlink then
  begin
    FBlinkTimer := FBlinkTimer + DeltaTime;
    if FBlinkTimer >= FNextBlinkDelay + FCurrentBlinkDuration then
    begin
      { Completed blink: roll the next pause and the next length. }
      FBlinkTimer := 0;
      if (Random < 0.18) and (not FDoubleBlinkPending) then
      begin
        FDoubleBlinkPending := True;
        FNextBlinkDelay := 0.14 + Random * 0.08;
      end
      else
      begin
        FDoubleBlinkPending := False;
        FNextBlinkDelay := 1.8 + Power(Random, 1.3) * 4.4;
      end;
      FCurrentBlinkDuration := 0.13 + Random * 0.05;
    end;
    if FBlinkTimer >= FNextBlinkDelay then
      FBlinkPhase := Sqr(Sin(Pi * (FBlinkTimer - FNextBlinkDelay) / Max(FCurrentBlinkDuration, 0.02)))
    else
      FBlinkPhase := 0;
  end
  else
    FBlinkPhase := 0;

  // First activation: kick off the forming animation.
  if FState = csIdle then
  begin
    ReinitParticlesForForming;
    FState := csForming;
    FBuildScanY := FMinY;
    FDespawnScanY := FMinY;
  end;

  // Advance the build-up scanline; transition to Active when it passed the
  // lowest particle. Matches CPU BUILD_TIME = 1.5s.
  if FState = csForming then
  begin
    ScanSpeed := (FMaxY - FMinY + 50) / 1.5;
    FBuildScanY := FBuildScanY + ScanSpeed * DeltaTime;
    if FBuildScanY >= FMaxY + 50 then
      FState := csActive;
  end;

  // Despawn scanline advances so particles below it drop with gravity,
  // mirroring the forming reveal; transitions to csFinished when done.
  if FState = csFading then
  begin
    ScanSpeed := (FMaxY - FMinY + 200) / 1.8;
    FDespawnScanY := FDespawnScanY + ScanSpeed * DeltaTime;
    if FDespawnScanY >= FMaxY + 200 then
    begin
      FState := csFinished;
      {   v0.7 - notify the host on the MAIN thread right after the
        scanline completed: the sidebar's Despawn -> move -> Spawn
        relocation waits on this instead of polling. Queued like every
        other render-thread -> UI hop; the re-checks inside guard both
        a Spawn that re-started the avatar between queueing and delivery
        and a form already tearing down. }
      if Assigned(FOnDespawnComplete) then
        TThread.Queue(nil,
          procedure
          begin
            if (not (csDestroying in ComponentState)) and (FState = csFinished) and Assigned(FOnDespawnComplete) then
              FOnDespawnComplete(Self);
          end);
      if FQuitAfterDespawn then
        TThread.Queue(nil,
          procedure
          begin
            Application.Terminate;
          end);
    end;
  end;

  // Per-frame pipeline: clear -> particles -> readback (blur disabled).
  if FSourceType <> srcDepthMap then
    AdvanceMorphAnimation(DeltaTime);
  DispatchClear;
  if FSourceType = srcDepthMap then
    DispatchFrame(DeltaTime, ATime)
  else
    DispatchHoloFrame(DeltaTime, ATime);
  ReadbackToPixelBuffer;

  ACanvas.Clear($00000000);
  { Persistent path (USE_PERSISTENT_PBO_READBACK = True): draw the cached
    ISkImage of the PBO that holds the last finished frame.
    ReadbackToPixelBuffer flipped FPBOIndex right after its glGetTexImage, so
    FPBOIndex xor 1 is the PBO the previous download filled (frame N-1);
    drawing the write PBO's image instead would show the buffer the GPU is
    currently overwriting. Classic path (AMD driver default):
    FSkiaImages[0] wraps FPixelBuffer, the staging buffer the fallback
    System.Move filled with the finished frame - both paths draw without a
    MakeFromRaster allocation per frame. Nearest sampling: source and
    destination are the exact same size, so it is visually identical and
    skips Skia's resampling filter work. TSkSamplingOptions has no Nearest
    class function - Create(Nearest, None) is the no-filter mode. }
  { The offscreen image is drawn buffer-sized (FBufW x FBufH) onto the
    live control rect: 1:1 when the buffer tracks the control (mesh
    sources after a resize) and a stretch for sources whose buffer stays
    at the default dims. Nearest sampling keeps single-pixel particles
    crisp; the 252 / 236 aspect is preserved by construction. }
  if FPBOHasData and Assigned(FSkiaImages[FPBOIndex xor 1]) then
    ACanvas.DrawImageRect(FSkiaImages[FPBOIndex xor 1], RectF(0, 0, FBufW, FBufH), RectF(0, 0, Width, Height), TSkSamplingOptions.Create(TSkFilterMode.Nearest, TSkMipmapMode.None))
  else if FPBOHasData and Assigned(FSkiaImages[0]) then
    ACanvas.DrawImageRect(FSkiaImages[0], RectF(0, 0, FBufW, FBufH), RectF(0, 0, Width, Height), TSkSamplingOptions.Create(TSkFilterMode.Nearest, TSkMipmapMode.None));

  { The alive highlighter is no longer drawn here: TSkChaos is only a small
    avatar-sized control, which clipped the entity to its rect. The desktop
    overlay control on the host form calls RenderHighlighterOverlay every
    frame instead, so the entity can travel across the whole screen. }
end;
//==============================================================================
// Properties
//==============================================================================

procedure TSkChaos.SetMouthState(const Value: TMouthState);
begin
  NotifyActivity;
  FMouthState := Value;
  case Value of
    msClosed:
      FMouthOpen := 0.0;
    msMin:
      FMouthOpen := 0.15;
    msMid:
      FMouthOpen := 0.55;
    msFull:
      FMouthOpen := 1.0;
  end;
end;

procedure TSkChaos.SetEyeState(const Value: TEyeState);
begin
  NotifyActivity;
  FEyeState := Value;
  case Value of
    esOpen:
      FEyeOpeness := 1.0;
    esMid:
      FEyeOpeness := 0.4;
    esClosed:
      FEyeOpeness := 0.05;
  end;
end;

procedure TSkChaos.SetEmotionMode(const Value: TEmotionMode);
begin
  NotifyActivity;
  FEmotionMode := Value;
  case Value of
    emAlert:
      FAccentColor := $FFFF4040;
    emHappy:
      FAccentColor := $FF40FF80;
    emThinking:
      FAccentColor := $FFC040FF;
  else
    FAccentColor := $FF00BFFF;
  end;
  {   - subtile mood accents: every emotion switch (re)arms the
    ~4-second accent window. The tint colour follows the mood (alert =
    warm red/orange, thinking = cool violet/amber, happy = bright
    emerald/cyan, neutral = a soft cyan shimmer); FMoodTintTimer holds
    the window open while UpdateMoodAccentTint eases the strength up and
    back down. The face colour itself stays untouched - only the eyes,
    the mouth-slit speech wave and the rim light pick the tint up in the
    holo shader. Main thread (property setter) or render thread
    (HandleAIActionTag runs queued on main) - both only ever write these
    four fields monotonically per emotion change, and the render thread's
    read of the strength is a torn-read-tolerant Single fade. }
  case Value of
    emAlert:
      FMoodAccentTint := $FFFF6A33;
    emThinking:
      FMoodAccentTint := $FFB070E8;
    emHappy:
      FMoodAccentTint := $FF3CE8B0;
  else
    FMoodAccentTint := $FF7FD8FF;
  end;
  FMoodTintTimer := 4.0;
  FMoodTintTargetStrength := 0.55;
end;

procedure TSkChaos.UpdateMoodAccentTint(ADeltaTime: Double);
begin
  {   - per-frame ease of the mood accent (render thread): while the
    ~4-second window runs the strength chases 0.55 at 3.0/s (fade-in under
    ~0.2 s, reads as a gentle pulse-in), once the window expires it chases
    0 at 1.2/s (fade-out over ~0.5 s, the preset colours return softly).
    The clamp keeps the exponent a valid chase weight for any delta. }
  if FMoodTintTimer > 0 then
    FMoodTintTimer := FMoodTintTimer - ADeltaTime;
  if FMoodTintTimer > 0 then
    FMoodTintStrength := FMoodTintStrength + (FMoodTintTargetStrength - FMoodTintStrength) * EnsureRange(3.0 * ADeltaTime, 0, 1)
  else
    FMoodTintStrength := FMoodTintStrength + (0.0 - FMoodTintStrength) * EnsureRange(1.2 * ADeltaTime, 0, 1);
  if FMoodTintStrength < 0.001 then
    FMoodTintStrength := 0;
end;
{==============================================================================
  Multi-source loaders + holographic style dispatch
==============================================================================}

function ClampNormal16(V: Single): Word;
begin
  { Quantize a signed normal component (-1..1) into an unsigned 16-bit field
    so it packs into the unused Pad0/Pad1 cardinals of TParticleCPU. }
  Result := Word(Round((EnsureRange(V, -1, 1) * 0.5 + 0.5) * 65535));
end;
{ True when a sub-mesh name refers to eye geometry: it contains "eye"
  (Eye_Eye_0, EyeScleraReflect, MeniscusEyeSpec, Eye_L, Eye_R, ...) but
  neither "lash" nor "brow", so eyelashes and eyebrows keep their normal
  rendering and only the eyeball / sclera meshes blink. }

function IsEyeMeshName(const AName: string): Boolean;
var
  LowName: string;
begin
  LowName := AName.ToLower;
  Result := LowName.Contains('eye') and not LowName.Contains('lash') and not LowName.Contains('brow');
end;
{==============================================================================
    Part B1: .glb texture & material color sampling
    Self-contained glTF binary parsing - the external Yutani.MeshLoader unit
    stays untouched. Reads ONLY what the sampling needs (images ->
    bufferView PNG/JPEG, pbrMetallicRoughness.baseColorFactor, TEXCOORD_0)
    and resamples one packed RGBA cardinal per mesh point into
    FMeshPointColors via barycentric UV interpolation.
==============================================================================}

function GlbReadU32(const B: TBytes; Off: Integer): Cardinal; inline;
begin
  { glTF is little-endian; TBytes is byte-indexed so no alignment worry. }
  Result := Cardinal(B[Off]) or (Cardinal(B[Off + 1]) shl 8) or (Cardinal(B[Off + 2]) shl 16) or (Cardinal(B[Off + 3]) shl 24);
end;

function GlbReadU16(const B: TBytes; Off: Integer): Word; inline;
begin
  Result := Word(B[Off]) or (Word(B[Off + 1]) shl 8);
end;

function GlbReadF32(const B: TBytes; Off: Integer): Single; inline;
var
  V: Cardinal;
begin
  V := GlbReadU32(B, Off);
  Move(V, Result, 4);
end;
{ Reads the .glb container and returns the JSON chunk text plus the raw BIN
  chunk bytes ('' / nil when the file is not a .glb or has no BIN chunk). }

procedure GlbSplitContainer(const AFileName: string; out AJson: TBytes; out ABin: TBytes);
var
  B: TBytes;
  Total, ChunkLen, ChunkType, Off: Cardinal;
  GotJson: Boolean;
begin
  AJson := nil;
  ABin := nil;
  if not FileExists(AFileName) then
    Exit;
  try
    B := TFile.ReadAllBytes(AFileName);
  except
    Exit;
  end;
  { Container: magic 'glTF' + version + total length (12 bytes), then typed
    chunks of (length: u32, type: u32, data). The JSON chunk always comes
    first, the optional BIN chunk second. }
  if Length(B) < 20 then
    Exit;
  if (B[0] <> Ord('g')) or (B[1] <> Ord('l')) or (B[2] <> Ord('T')) or (B[3] <> Ord('F')) then
    Exit;
  Total := GlbReadU32(B, 8);
  if (Total = 0) or (Total > Cardinal(Length(B))) then
    Total := Cardinal(Length(B));
  Off := 12;
  GotJson := False;
  while Off + 8 <= Total do
  begin
    ChunkLen := GlbReadU32(B, Off);
    ChunkType := GlbReadU32(B, Off + 4);
    if (Off + 8 + ChunkLen) > Total then
      Break;
    if (ChunkType = $4E4F534A) and not GotJson then
    begin
      { 'JSON' chunk (little-endian 'JSON' + padding spaces, ideally NUL-
        terminated by the writer - trim any trailing control characters). }
      SetLength(AJson, ChunkLen);
      if ChunkLen > 0 then
        Move(B[Off + 8], AJson[0], ChunkLen);
      GotJson := True;
    end
    else if (ChunkType = $004E4F42) and (ABin = nil) then
    begin
      { 'BIN' chunk - the raw buffer the bufferViews slice into. }
      SetLength(ABin, ChunkLen);
      if ChunkLen > 0 then
        Move(B[Off + 8], ABin[0], ChunkLen);
    end;
    Off := Off + 8 + ChunkLen;
  end;
end;

{ Reads accessor[Idx] as a VEC2 float buffer: resolves accessors[Idx] ->
  bufferView -> BIN slice, honours byteStride, fills UVx/UVy (one entry per
  vertex). True when count > 0 and the slice decoded. }
function GlbReadAccessorVec2(const Accessors, BufferViews: TJSONArray; const Bin: TBytes; Idx: Integer; out UVx, UVy: TArray<Single>): Boolean;
var
  Acc, Bv: TJSONObject;
  Count, ByteOff, ByteLen, BvIdx, AccOff, Stride, I: Integer;
begin
  Result := False;
  UVx := nil;
  UVy := nil;
  if (Accessors = nil) or (Idx < 0) or (Idx >= Accessors.Count) then
    Exit;
  if not (Accessors.Items[Idx] is TJSONObject) then
    Exit;
  Acc := Accessors.Items[Idx] as TJSONObject;
  Count := Acc.Values['count'].AsType<Integer>;
  if Count <= 0 then
    Exit;
  BvIdx := Acc.Values['bufferView'].AsType<Integer>;
  if (BvIdx < 0) or (BufferViews = nil) or (BvIdx >= BufferViews.Count) then
    Exit;
  if not (BufferViews.Items[BvIdx] is TJSONObject) then
    Exit;
  Bv := BufferViews.Items[BvIdx] as TJSONObject;
  ByteOff := Bv.Values['byteOffset'].AsType<Integer>;
  ByteLen := Bv.Values['byteLength'].AsType<Integer>;
  { Accessor-level byteOffset shifts inside the bufferView (glTF 2.0). }
  AccOff := ByteOff + Acc.Values['byteOffset'].AsType<Integer>;
  { byteStride default 8 = 2 floats; sparse accessors are not supported. }
  if Bv.Values['byteStride'] <> nil then
    Stride := Bv.Values['byteStride'].AsType<Integer>
  else
    Stride := 8;
  if (Bin = nil) or (Stride < 8) or (AccOff < 0) or (AccOff + Count * Stride > Length(Bin)) then
    Exit;
  SetLength(UVx, Count);
  SetLength(UVy, Count);
  for I := 0 to Count - 1 do
  begin
    UVx[I] := GlbReadF32(Bin, AccOff + I * Stride);
    UVy[I] := GlbReadF32(Bin, AccOff + I * Stride + 4);
  end;
  Result := True;
end;
{ Reads accessor[Idx] as a triangle index list (5123 = u16, 5125 = u32,
  5121 = u8). Indices lands one Integer per triangle corner; empty when the
  accessor is not usable. }

procedure GlbReadAccessorIndices(const Accessors, BufferViews: TJSONArray; const Bin: TBytes; Idx: Integer; out Indices: TArray<Integer>);
var
  Acc, Bv: TJSONObject;
  Count, ByteOff, ByteLen, BvIdx, AccOff, Stride, I: Integer;
  CompType: Integer;
begin
  Indices := nil;
  if (Accessors = nil) or (Idx < 0) or (Idx >= Accessors.Count) then
    Exit;
  if not (Accessors.Items[Idx] is TJSONObject) then
    Exit;
  Acc := Accessors.Items[Idx] as TJSONObject;
  Count := Acc.Values['count'].AsType<Integer>;
  CompType := Acc.Values['componentType'].AsType<Integer>;
  if Count <= 0 then
    Exit;
  BvIdx := Acc.Values['bufferView'].AsType<Integer>;
  if (BvIdx < 0) or (BufferViews = nil) or (BvIdx >= BufferViews.Count) then
    Exit;
  if not (BufferViews.Items[BvIdx] is TJSONObject) then
    Exit;
  Bv := BufferViews.Items[BvIdx] as TJSONObject;
  ByteOff := Bv.Values['byteOffset'].AsType<Integer>;
  ByteLen := Bv.Values['byteLength'].AsType<Integer>;
  AccOff := ByteOff + Acc.Values['byteOffset'].AsType<Integer>;
  if Bv.Values['byteStride'] <> nil then
    Stride := Bv.Values['byteStride'].AsType<Integer>
  else
    Stride := 0;
  case CompType of
    5121:
      begin
        Stride := Max(Stride, 1);
        if (Bin = nil) or (AccOff < 0) or (AccOff + Count * Stride > Length(Bin)) then
          Exit;
        SetLength(Indices, Count);
        for I := 0 to Count - 1 do
          Indices[I] := Integer(Bin[AccOff + I * Stride]);
      end;
    5123:
      begin
        Stride := Max(Stride, 2);
        if (Bin = nil) or (AccOff < 0) or (AccOff + Count * Stride > Length(Bin)) then
          Exit;
        SetLength(Indices, Count);
        for I := 0 to Count - 1 do
          Indices[I] := Integer(GlbReadU16(Bin, AccOff + I * Stride));
      end;
    5125:
      begin
        Stride := Max(Stride, 4);
        if (Bin = nil) or (AccOff < 0) or (AccOff + Count * Stride > Length(Bin)) then
          Exit;
        SetLength(Indices, Count);
        for I := 0 to Count - 1 do
          Indices[I] := Integer(GlbReadU32(Bin, AccOff + I * Stride));
      end;
  end;
end;
{ Samples one triangle's three corner points into FMeshPointColors: each
  corner's point gets the texture color at its own UV (that is exactly the
  barycentric weight of its own corner - weights (1,0,0), (0,1,0), (0,0,1));
  shared vertices accumulate nothing further, so a shared corner is simply
  written by all triangles that own it (the last one wins - identical UV,
  identical color, stable result). glTF UV origin is top-left, v grows
  downward. Falls back to the material's baseColorFactor when no texture
  was decoded. }

procedure GlbSampleTriangleColors(Tri0, Tri1, Tri2: Integer; const UVx, UVy: TArray<Single>; VCount: Integer; const TexRGBA: TArray<Cardinal>; TexW, TexH: Integer; HasFactor: Boolean; FactorColor: Cardinal; var PointColors: TArray<Cardinal>);
var
  Corner, PtIdx, Row, Col: Integer;
  U, V: Single;
begin
  for Corner := 0 to 2 do
  begin
    case Corner of
      0:
        PtIdx := Tri0;
      1:
        PtIdx := Tri1;
    else
      PtIdx := Tri2;
    end;
    if (PtIdx < 0) or (PtIdx >= VCount) or (PtIdx >= Length(PointColors)) then
      Continue;
    if (TexRGBA <> nil) and (TexW > 0) and (TexH > 0) then
    begin
      U := UVx[PtIdx];
      V := UVy[PtIdx];
      Row := EnsureRange(Round(V * (TexH - 1)), 0, TexH - 1);
      Col := EnsureRange(Round(U * (TexW - 1)), 0, TexW - 1);
      PointColors[PtIdx] := TexRGBA[Row * TexW + Col];
    end
    else if HasFactor then
      PointColors[PtIdx] := FactorColor;
  end;
end;

procedure TSkChaos.ExtractGlbTextureColors(const AFileName: string);
var
  Json, Bin: TBytes;
  JsonText: string;
  Doc: TJSONObject;
  BufferViews, Images, Accessors, Meshes, Prims, Materials: TJSONArray;
  BcfArr: TJSONArray;
  Obj: TJSONObject;
  BaseColorFactors: TArray<Cardinal>;
  MatIdxArr: TArray<Integer>;
  TexRGBA: TArray<Cardinal>;
  Enc, Pixels: TBytes;
  R, G, B, A: Byte;
  I, J, K, PrimCount, BufViewIdx, ByteOff, ByteLen: Integer;
  Img: ISkImage;
  ImgInfo: TSkImageInfo;
  UVAccessorIdx, IdxAccessorIdx, CompType, VCount: Integer;
  UVx, UVy: TArray<Single>;
  Indices: TArray<Integer>;
  TexW, TexH, Tri0, Tri1, Tri2, Row, Col: Integer;
  HasFactor: Boolean;
begin
  FMeshPointColors := nil;
  { Only .glb models carry embedded textures; .obj / photo / hybrid sources
    keep 0 (= uFaceColor fallback in the shader) - nothing is taken away. }
  if (Length(FMeshResult.Points) = 0) or (Length(FMeshResult.MeshNames) = 0) then
    Exit;
  if not SameText(TPath.GetExtension(AFileName), '.glb') then
    Exit;
  GlbSplitContainer(AFileName, Json, Bin);
  if Json = nil then
    Exit;
  JsonText := TEncoding.UTF8.GetString(Json);
  Doc := nil;
  try
    Doc := TJSONObject.ParseJSONValue(JsonText) as TJSONObject;
    if Doc = nil then
      Exit;
    BufferViews := nil;
    if Doc.Values['bufferViews'] is TJSONArray then
      BufferViews := Doc.Values['bufferViews'] as TJSONArray;
    Accessors := nil;
    if Doc.Values['accessors'] is TJSONArray then
      Accessors := Doc.Values['accessors'] as TJSONArray;
    if (BufferViews = nil) or (Accessors = nil) then
      Exit;

    { ---- 1. materials[].pbrMetallicRoughness.baseColorFactor ----------------
      vec4 floats (default [1,1,1,1]); packed per material with the $FD
      alpha mark so the shader can tell a sampled material / texture color
      from the $FE per-part tints and $FF photo vertex colors. }
    Materials := nil;
    if Doc.Values['materials'] is TJSONArray then
      Materials := Doc.Values['materials'] as TJSONArray;
    SetLength(BaseColorFactors, Max(1, Materials.Count));
    for I := 0 to Materials.Count - 1 do
    begin
      BaseColorFactors[I] := 0;
      if Materials.Items[I] is TJSONObject then
      begin
        Obj := (Materials.Items[I] as TJSONObject).Values['pbrMetallicRoughness'] as TJSONObject;
        if (Obj <> nil) and (Obj.Values['baseColorFactor'] is TJSONArray) then
        begin
          BcfArr := Obj.Values['baseColorFactor'] as TJSONArray;
          if BcfArr.Count >= 3 then
          begin
            R := Byte(EnsureRange(Round(BcfArr.Items[0].AsType<Single> * 255), 0, 255));
            G := Byte(EnsureRange(Round(BcfArr.Items[1].AsType<Single> * 255), 0, 255));
            B := Byte(EnsureRange(Round(BcfArr.Items[2].AsType<Single> * 255), 0, 255));
            if BcfArr.Count >= 4 then
              A := Byte(EnsureRange(Round(BcfArr.Items[3].AsType<Single> * 255), 0, 255))
            else
              A := 255;
            BaseColorFactors[I] := (Cardinal($FD) shl 24) or (Cardinal(R) shl 16) or (Cardinal(G) shl 8) or Cardinal(B);
          end;
        end;
      end;
    end;

    { ---- 2. first embedded PNG/JPEG -> RGBA pixel buffer --------------------
      images[i].bufferView slices the BIN chunk; Skia decodes the exact
      bytes (progressive JPEG / interlaced PNG included). ReadPixels hands
      back BGRA rows, flipped to packed RGBA cardinals with the $FD mark. }
    TexRGBA := nil;
    TexW := 0;
    TexH := 0;
    Images := nil;
    if Doc.Values['images'] is TJSONArray then
      Images := Doc.Values['images'] as TJSONArray;
    if Images <> nil then
      for I := 0 to Images.Count - 1 do
      begin
        if not (Images.Items[I] is TJSONObject) then
          Continue;
        if (Images.Items[I] as TJSONObject).Values['bufferView'] = nil then
          Continue;
        BufViewIdx := (Images.Items[I] as TJSONObject).Values['bufferView'].AsType<Integer>;
        if (BufferViews = nil) or (BufViewIdx < 0) or (BufViewIdx >= BufferViews.Count) then
          Continue;
        if not (BufferViews.Items[BufViewIdx] is TJSONObject) then
          Continue;
        Obj := BufferViews.Items[BufViewIdx] as TJSONObject;
        ByteOff := Obj.Values['byteOffset'].AsType<Integer>;
        ByteLen := Obj.Values['byteLength'].AsType<Integer>;
        if (Bin = nil) or (ByteOff < 0) or (ByteLen <= 0) or (ByteOff + ByteLen > Length(Bin)) then
          Continue;
        SetLength(Enc, ByteLen);
        System.Move(Bin[ByteOff], Enc[0], ByteLen);
        Img := TSkImage.MakeFromEncoded(Enc);
        if Img = nil then
          Continue;
        TexW := Img.Width;
        TexH := Img.Height;
        if (TexW <= 0) or (TexH <= 0) then
          Continue;
        SetLength(Pixels, TexW * TexH * 4);
        ImgInfo := TSkImageInfo.Create(TexW, TexH, TSkColorType.BGRA8888, TSkAlphaType.Premul);
      { TSkImageInfo is a plain record (no owner to free - the panel-side
        code at InitGLResources uses it exactly this way, without .Free). }
        if not Img.ReadPixels(ImgInfo, @Pixels[0], TexW * 4, 0, 0) then
          Continue;
        SetLength(TexRGBA, TexW * TexH);
        for J := 0 to TexW * TexH - 1 do
        begin
          B := Pixels[J * 4];
          G := Pixels[J * 4 + 1];
          R := Pixels[J * 4 + 2];
          A := Pixels[J * 4 + 3];
          TexRGBA[J] := (Cardinal($FD) shl 24) or (Cardinal(R) shl 16) or (Cardinal(G) shl 8) or Cardinal(B);
        end;
      { First decodable image wins; further images (normal maps etc.) stay
        unread - albedo is what the particle colors need. }
        Break;
      end;

    { ---- 3. TEXCOORD_0 resampling onto the mesh points ---------------------
      Walks the FIRST mesh's primitives (the same mesh the loader emitted
      its per-vertex points from): TEXCOORD_0 accessor floats are read
      through accessors -> bufferView -> BIN, triangles come from the
      indices accessor (5123 u16 / 5125 u32; sequential triples when the
      primitive is non-indexed). Each vertex's point samples the texture at
      its own UV; shared vertices average their neighbouring triangles'
      corner colors - that IS the barycentric interpolation of the
      triangle colors at the shared corner. Points without UV / texture /
      material keep 0 (uFaceColor fallback). }
    Meshes := nil;
    if Doc.Values['meshes'] is TJSONArray then
      Meshes := Doc.Values['meshes'] as TJSONArray;
    if (Meshes = nil) or (Meshes.Count = 0) or not (Meshes.Items[0] is TJSONObject) then
      Exit;
    Prims := nil;
    if (Meshes.Items[0] as TJSONObject).Values['primitives'] is TJSONArray then
      Prims := (Meshes.Items[0] as TJSONObject).Values['primitives'] as TJSONArray;

    if (Prims = nil) or not (Prims is TJSONArray) or (Prims.Count = 0) then
      Exit;
    PrimCount := Prims.Count;
    SetLength(FMeshPointColors, Length(FMeshResult.Points));
    for I := 0 to High(FMeshPointColors) do
      FMeshPointColors[I] := 0;
    SetLength(MatIdxArr, PrimCount);
    for I := 0 to PrimCount - 1 do
    begin
      MatIdxArr[I] := -1;
      if (Prims.Items[I] is TJSONObject) and (Materials <> nil) then
        if (Prims.Items[I] as TJSONObject).Values['material'] <> nil then
          MatIdxArr[I] := (Prims.Items[I] as TJSONObject).Values['material'].AsType<Integer>;
    end;
    for I := 0 to PrimCount - 1 do
    begin
      if not (Prims.Items[I] is TJSONObject) then
        Continue;
      Obj := Prims.Items[I] as TJSONObject;
      { TEXCOORD_0 accessor index from attributes. }
      if not (Obj.Values['attributes'] is TJSONObject) then
        Continue;
      if (Obj.Values['attributes'] as TJSONObject).Values['TEXCOORD_0'] = nil then
        Continue;
      UVAccessorIdx := (Obj.Values['attributes'] as TJSONObject).Values['TEXCOORD_0'].AsType<Integer>;
      if (UVAccessorIdx < 0) or (UVAccessorIdx >= Accessors.Count) then
        Continue;
      if not (Accessors.Items[UVAccessorIdx] is TJSONObject) then
        Continue;
      { VEC2 float accessor: count * 2 floats, bufferView + byteOffset. }
      if (Accessors.Items[UVAccessorIdx] as TJSONObject).Values['type'].AsType<string> <> 'VEC2' then
        Continue;
      CompType := (Accessors.Items[UVAccessorIdx] as TJSONObject).Values['componentType'].AsType<Integer>;
      if CompType <> 5126 then
        Continue;
      VCount := (Accessors.Items[UVAccessorIdx] as TJSONObject).Values['count'].AsType<Integer>;
      if VCount <= 0 then
        Continue;
      if not GlbReadAccessorVec2(Accessors, BufferViews, Bin, UVAccessorIdx, UVx, UVy) then
        Continue;
      { Triangles: indices accessor when present, else sequential triples. }
      SetLength(Indices, 0);
      if (Obj.Values['indices'] <> nil) then
      begin
        IdxAccessorIdx := Obj.Values['indices'].AsType<Integer>;
        if (IdxAccessorIdx >= 0) and (IdxAccessorIdx < Accessors.Count) then
          GlbReadAccessorIndices(Accessors, BufferViews, Bin, IdxAccessorIdx, Indices);
      end;
      HasFactor := (MatIdxArr[I] >= 0) and (MatIdxArr[I] < Length(BaseColorFactors)) and (BaseColorFactors[MatIdxArr[I]] <> 0);
      if Length(Indices) >= 3 then
      begin
        K := 0;
        while K + 2 < Length(Indices) do
        begin
          Tri0 := Indices[K];
          Tri1 := Indices[K + 1];
          Tri2 := Indices[K + 2];
          if (Tri0 >= 0) and (Tri0 < VCount) and (Tri1 >= 0) and (Tri1 < VCount) and (Tri2 >= 0) and (Tri2 < VCount) then
            GlbSampleTriangleColors(Tri0, Tri1, Tri2, UVx, UVy, VCount, TexRGBA, TexW, TexH, HasFactor, BaseColorFactors[MatIdxArr[I]], FMeshPointColors);
          K := K + 3;
        end;
      end
      else
      begin
        { Non-indexed primitive: vertex i = UV i directly. }
        for J := 0 to VCount - 1 do
          if J < Length(FMeshPointColors) then
            if TexRGBA <> nil then
            begin
              Row := EnsureRange(Round(UVy[J] * (TexH - 1)), 0, TexH - 1);
              Col := EnsureRange(Round(UVx[J] * (TexW - 1)), 0, TexW - 1);
              FMeshPointColors[J] := TexRGBA[Row * TexW + Col];
            end
            else if HasFactor then
              FMeshPointColors[J] := BaseColorFactors[MatIdxArr[I]];
      end;
    end;
  finally
    Doc.Free;
  end;
end;

procedure TSkChaos.BuildMeshTargets(const APoints: TArray<TMeshParticlePoint>);
var
  I, BudgetUsed, InnerCap: Integer;
  AttIdx, ACap, BufferCap: Integer;
  P: ^TParticleCPU;
  Pos: TPoint3D;
  Region: Cardinal;
  IsHead, MakeInner, IsEyePart, UseCustomEye: Boolean;
  { Attachment emission: head + attachment euler trig, hoisted out of the
    point loops (same hoisting UpdateRotatedTargets uses). }
  RX, RY, RZ: Single;
  HCX, HCY, HCZ, HSX, HSY, HSZ: Single;
  ACX, ACY, ACZ, ASX, ASY, ASZ: Single;
  OX, OY, OZ, C0X, C0Y, C0Z: Single;
  TX, TY, TZ, WX, WY, WZ: Single;
begin
  UseCustomEye := (FCustomEyePartName <> '') and (FCustomEyePartName <> '(Auto)');
  { The whole build writes FParticleCPU / FParticleCount; keep it atomic
    against the render thread's SSBO upload so a startup build can never
    interleave with a dispatch reading a half-written cloud. }
  FDataLock.Enter;
  try
    BudgetUsed := 0;
    FMinY := 10000;
    FMaxY := -10000;
  { Head bounding box starts empty; only bpHead particles expand it below. }
    FHeadMinX := 10000;
    FHeadMaxX := -10000;
    FHeadMinY := 10000;
    FHeadMaxY := -10000;
    FHeadMinZ := 10000;
    FHeadMaxZ := -10000;
    for I := 0 to High(APoints) do
    begin
      if BudgetUsed >= Integer(FParticleBudget) then
        Break;
      P := @FParticleCPU[BudgetUsed * SSBO_PARTICLE_SIZE];
      FillChar(P^, SSBO_PARTICLE_SIZE, 0);
      Pos := APoints[I].Position;
      P^.PX := Pos.X;
      P^.PY := Pos.Y;
      P^.PZ := Pos.Z;
      P^.TX := Pos.X;
      P^.TY := Pos.Y;
      P^.TZ := Pos.Z;
    { A white colour means the source had no real tint (mesh body); use the
      face colour. Photo / hybrid particles carry their true RGB instead.
      A per-part override set through SetPartColor wins over both and is
      written with the $FE alpha marker the holo shader detects, so it
      survives rebuilds (InnerCore toggle, budget retune, reloads). }
      if (APoints[I].GroupTag < Cardinal(Length(FPartColors))) and (Cardinal(FPartColors[APoints[I].GroupTag]) <> $00000000) then
        P^.Color := (Cardinal(FPartColors[APoints[I].GroupTag]) and $00FFFFFF) or $FE000000
      else if APoints[I].Color = $FFFFFFFF then
        P^.Color := FFaceColor
      else
        P^.Color := APoints[I].Color;
    {   - Part B1: .glb texture / material color, sampled per point by the
      GLB loader pass (0 = none). Written into the dedicated ColPacked slot
      (NOT into Color, so the $FE/$FF marker logic above stays untouched);
      Solid / Darkmode / Cartoon shading unpacks it as the albedo, every
      other style ignores it. }
      if (I < Length(FMeshPointColors)) and (FMeshPointColors[I] <> 0) then
        P^.ColPacked := FMeshPointColors[I]
      else
        P^.ColPacked := 0;
    { Body-region id in the low nibble drives contour / circuit placement. }
      case APoints[I].BodyPart of
        bpHead:
          Region := 1;
        bpNeck, bpTorso:
          Region := 2;
        bpUpperArmLeft, bpUpperArmRight, bpLowerArmLeft, bpLowerArmRight, bpHandLeft, bpHandRight:
          Region := 3;
        bpUpperLegLeft, bpUpperLegRight, bpLowerLegLeft, bpLowerLegRight, bpFootLeft, bpFootRight:
          Region := 4;
      else
        Region := 1;
      end;
      IsHead := APoints[I].BodyPart = bpHead;
    { Eye meshes get PARTICLE_FLAG_EYE so the holo shader can dim them on
      blink. A custom eye part (chosen in the controls panel) wins over the
      automatic name heuristic: exactly the part whose GroupTag maps to
      FCustomEyePartName carries the flag. Only the mesh source maps
      GroupTag -> MeshNames; hybrid / photo points carry no usable name
      mapping, so they stay untagged. }
      if (FSourceType = srcMesh) and (APoints[I].GroupTag < Cardinal(Length(FMeshResult.MeshNames))) then
      begin
        if UseCustomEye then
          IsEyePart := MatchesEyePartName(FMeshResult.MeshNames[APoints[I].GroupTag])
        else
          IsEyePart := IsEyeMeshName(FMeshResult.MeshNames[APoints[I].GroupTag]);
      end
      else
        IsEyePart := False;
    { Expand the head bounding box while walking the points - the mouth
      deformation in the shader needs the head-local coordinate frame. }
      if IsHead then
      begin
        if Pos.X < FHeadMinX then
          FHeadMinX := Pos.X;
        if Pos.X > FHeadMaxX then
          FHeadMaxX := Pos.X;
        if Pos.Y < FHeadMinY then
          FHeadMinY := Pos.Y;
        if Pos.Y > FHeadMaxY then
          FHeadMaxY := Pos.Y;
        if Pos.Z < FHeadMinZ then
          FHeadMinZ := Pos.Z;
        if Pos.Z > FHeadMaxZ then
          FHeadMaxZ := Pos.Z;
      end;
    { Every third head particle becomes an inner brain-core point so the
      volumetric style forms a pulsating inner layer (~33 %). }
      MakeInner := FInnerCore and IsHead and ((I mod 3) = 0);
      P^.Flags := Region;
      if MakeInner then
        P^.Flags := P^.Flags or PARTICLE_FLAG_INNER_CORE;
      if IsEyePart then
        P^.Flags := P^.Flags or PARTICLE_FLAG_EYE;
    { Pack the surface normal into the pad fields for the rim-light shader. }
      P^.Pad0 := Cardinal(ClampNormal16(APoints[I].Normal.X)) or (Cardinal(ClampNormal16(APoints[I].Normal.Y)) shl 16);
      P^.Pad1 := Cardinal(ClampNormal16(APoints[I].Normal.Z));
      if P^.TY < FMinY then
        FMinY := P^.TY;
      if P^.TY > FMaxY then
        FMaxY := P^.TY;
      Inc(BudgetUsed);
    end;
  { Neck pivot: 1/3 down from the top of the target Y range so the head
    rotates toward the cursor while the shoulders stay put. }
    FPivotY := FMinY + (FMaxY - FMinY) * FNeckPivotRatio;
  { Fold the head min/max into the center / size uniforms frame before the
    inner-core emission below places its points around the head centre. }
    FinalizeHeadBounds;
  { Custom inner core / brain mesh: emitted after the outer cloud so the
    shell keeps its own budget, and capped by the remaining PARTICLE_MAX
    room. Each point is scaled around the head centre (FInnerCoreOffsetY
    lifts it toward the crown), flagged region 1 + INNER_CORE so it moves
    with the head / neck pivot, and tinted per part or with the accent
    colour through the $FE marker so the core reads in its own colour in
    every style. Inner points are interior to the head, so they never
    expand the bounds or the scanline range. }
    if FInnerCore and (Length(FInnerMeshResult.Points) > 0) then
    begin
    { Remember where the custom core slice starts and how many points it
      has: UpdateInnerCoreTargets rewrites exactly this range on scale /
      offset changes instead of rebuilding the whole cloud. }
      FInnerCoreStartIdx := BudgetUsed;
      InnerCap := Min(Integer(FInnerCoreBudget), PARTICLE_MAX - BudgetUsed);
      for I := 0 to High(FInnerMeshResult.Points) do
      begin
        if InnerCap <= 0 then
          Break;
        P := @FParticleCPU[BudgetUsed * SSBO_PARTICLE_SIZE];
        FillChar(P^, SSBO_PARTICLE_SIZE, 0);
        Pos := TPoint3D.Create(FInnerMeshResult.Points[I].Position.X * FInnerCoreScale + FHeadCenter.X + FInnerCoreOffsetX, FInnerMeshResult.Points[I].Position.Y * FInnerCoreScale + FHeadCenter.Y + FInnerCoreOffsetY, FInnerMeshResult.Points[I].Position.Z * FInnerCoreScale + FHeadCenter.Z + FInnerCoreOffsetZ);
        P^.PX := Pos.X;
        P^.PY := Pos.Y;
        P^.PZ := Pos.Z;
        P^.TX := Pos.X;
        P^.TY := Pos.Y;
        P^.TZ := Pos.Z;
        if (FInnerMeshResult.Points[I].GroupTag < Cardinal(Length(FInnerPartColors))) and (Cardinal(FInnerPartColors[FInnerMeshResult.Points[I].GroupTag]) <> $00000000) then
          P^.Color := (Cardinal(FInnerPartColors[FInnerMeshResult.Points[I].GroupTag]) and $00FFFFFF) or $FE000000
        else
          P^.Color := (Cardinal(FAccentColor) and $00FFFFFF) or $FE000000;
        P^.Flags := 1 or PARTICLE_FLAG_INNER_CORE;
      { Pack the core surface normal so rim light and solid-style shading
        keep working on the inner layer. }
        P^.Pad0 := Cardinal(ClampNormal16(FInnerMeshResult.Points[I].Normal.X)) or (Cardinal(ClampNormal16(FInnerMeshResult.Points[I].Normal.Y)) shl 16);
        P^.Pad1 := Cardinal(ClampNormal16(FInnerMeshResult.Points[I].Normal.Z));
        Inc(BudgetUsed);
        Dec(InnerCap);
      end;
      FInnerCoreCount := BudgetUsed - FInnerCoreStartIdx;
    end
    else
      FInnerCoreCount := 0;
    { Mesh++ attachments: emitted after the custom core, each as its own
      head-flagged slice of the live cloud. The placement chain matches
      UpdateAttachmentTargets / UpdateRotatedTargets exactly - scale the
      source points, spin them by the attachment's own euler (RotX/Y/Z)
      around its placed centre (head centre + OffsetX/Y/Z), then carry the
      result rigidly with the head euler (HeadRotX/Y/Z) around FHeadCenter -
      so a preset-restored rotation shows up correctly on the very first
      build without an extra retarget pass. Flags = region 1 +
      PARTICLE_FLAG_INNER_CORE make the slice follow the neck-pivot gaze
      rotation with the head and render cleanly in every style without
      being culled as hollow. Disabled or empty attachments record a zero
      Count so the retarget / tint paths skip them. The per-attachment
      budget caps each piece; the whole emission also respects the SSBO
      pool's remaining room (PARTICLE_MAX on desktop, the actual FParticleCPU
      size on the mobile builds). Interior decoration points never expand
      the head bounds or the scanline range. }
    BufferCap := Length(FParticleCPU) div SSBO_PARTICLE_SIZE;
    for AttIdx := 0 to High(FAttachments) do
    begin
      FAttachments[AttIdx].Count := 0;
      if (not FAttachments[AttIdx].Enabled) or (Length(FAttachments[AttIdx].MeshResult.Points) = 0) then
        Continue;
      ACap := Min(Min(Integer(FAttachments[AttIdx].Budget), PARTICLE_MAX - BudgetUsed), BufferCap - BudgetUsed);
      if ACap <= 0 then
        Continue;
    { Remember where this attachment's slice starts and how many points it
      has: UpdateAttachmentTargets / SetAttachmentColor rewrite exactly
      this range instead of touching the rest of the cloud. }
      FAttachments[AttIdx].StartIdx := BudgetUsed;
      RX := DegToRad(FHeadRotX);
      RY := DegToRad(FHeadRotY);
      RZ := DegToRad(FHeadRotZ);
      HCX := Cos(RX);
      HSX := Sin(RX);
      HCY := Cos(RY);
      HSY := Sin(RY);
      HCZ := Cos(RZ);
      HSZ := Sin(RZ);
      RX := DegToRad(FAttachments[AttIdx].RotX);
      RY := DegToRad(FAttachments[AttIdx].RotY);
      RZ := DegToRad(FAttachments[AttIdx].RotZ);
      ACX := Cos(RX);
      ASX := Sin(RX);
      ACY := Cos(RY);
      ASY := Sin(RY);
      ACZ := Cos(RZ);
      ASZ := Sin(RZ);
      OX := FHeadCenter.X;
      OY := FHeadCenter.Y;
      OZ := FHeadCenter.Z;
      C0X := OX + FAttachments[AttIdx].OffsetX;
      C0Y := OY + FAttachments[AttIdx].OffsetY;
      C0Z := OZ + FAttachments[AttIdx].OffsetZ;
      for I := 0 to High(FAttachments[AttIdx].MeshResult.Points) do
      begin
        if ACap <= 0 then
          Break;
        P := @FParticleCPU[BudgetUsed * SSBO_PARTICLE_SIZE];
        FillChar(P^, SSBO_PARTICLE_SIZE, 0);
        { 1) Scaled source point, still relative to the attachment origin. }
        TX := FAttachments[AttIdx].MeshResult.Points[I].Position.X * FAttachments[AttIdx].Scale;
        TY := FAttachments[AttIdx].MeshResult.Points[I].Position.Y * FAttachments[AttIdx].Scale;
        TZ := FAttachments[AttIdx].MeshResult.Points[I].Position.Z * FAttachments[AttIdx].Scale;
        { 2) Attachment's own euler around its placed centre C0 (X -> Y -> Z). }
        WX := TX;
        WY := TY * ACX - TZ * ASX;
        WZ := TY * ASX + TZ * ACX;
        TX := WX * ACY + WZ * ASY;
        TY := WY;
        TZ := -WX * ASY + WZ * ACY;
        WX := TX * ACZ - TY * ASZ;
        WY := TX * ASZ + TY * ACZ;
        TX := WX + C0X;
        TY := WY + C0Y;
        TZ := TZ + C0Z;
        { 3) Head euler around FHeadCenter - identical math to the core's
          co-rotation in UpdateRotatedTargets - carries the placed +
          self-rotated piece rigidly with the skull. }
        TX := TX - OX;
        TY := TY - OY;
        TZ := TZ - OZ;
        WX := TX;
        WY := TY * HCX - TZ * HSX;
        WZ := TY * HSX + TZ * HCX;
        TX := WX * HCY + WZ * HSY;
        TY := WY;
        TZ := -WX * HSY + WZ * HCY;
        WX := TX * HCZ - TY * HSZ;
        WY := TX * HSZ + TY * HCZ;
        TX := WX + OX;
        TY := WY + OY;
        TZ := TZ + OZ;
        P^.PX := TX;
        P^.PY := TY;
        P^.PZ := TZ;
        P^.TX := TX;
        P^.TY := TY;
        P^.TZ := TZ;
        { Tint: a set TintColor wins with the $FE marker the holo shader
          detects; otherwise the mesh's own sampled colour applies, and a
          white (= untinted source) point falls back to the accent colour. }
        if Cardinal(FAttachments[AttIdx].TintColor) <> $00000000 then
          P^.Color := (Cardinal(FAttachments[AttIdx].TintColor) and $00FFFFFF) or $FE000000
        else if FAttachments[AttIdx].MeshResult.Points[I].Color <> $FFFFFFFF then
          P^.Color := FAttachments[AttIdx].MeshResult.Points[I].Color
        else
          P^.Color := (Cardinal(FAccentColor) and $00FFFFFF) or $FE000000;
        P^.Flags := 1 or PARTICLE_FLAG_ATTACHMENT;
        { Pack the attachment surface normal so rim light and solid-style
          shading keep working on the piece. }
        P^.Pad0 := Cardinal(ClampNormal16(FAttachments[AttIdx].MeshResult.Points[I].Normal.X)) or (Cardinal(ClampNormal16(FAttachments[AttIdx].MeshResult.Points[I].Normal.Y)) shl 16);
        P^.Pad1 := Cardinal(ClampNormal16(FAttachments[AttIdx].MeshResult.Points[I].Normal.Z));
        Inc(BudgetUsed);
        Dec(ACap);
      end;
      FAttachments[AttIdx].Count := BudgetUsed - FAttachments[AttIdx].StartIdx;
    end;
    FParticleCount := BudgetUsed;
  finally
    FDataLock.Leave;
  end;
end;

procedure TSkChaos.FinalizeHeadBounds;
begin
  { Degenerate case (no head points at all, e.g. a mesh without bpHead):
    keep the box empty but well-defined so the uniforms still upload. The
    Max(..., 1) clamps below stop a division by ~0 in the shader's
    rel = (tgt - uHeadCenter.xyz) / uHeadSize.xyz. }
  FHeadCenter := TPoint3D.Create((FHeadMinX + FHeadMaxX) * 0.5, (FHeadMinY + FHeadMaxY) * 0.5, (FHeadMinZ + FHeadMaxZ) * 0.5);
  FHeadSize := TPoint3D.Create(Max(1.0, FHeadMaxX - FHeadMinX), Max(1.0, FHeadMaxY - FHeadMinY), Max(1.0, FHeadMaxZ - FHeadMinZ));
end;

procedure TSkChaos.RebuildTargetCloud;
begin
  { Depth-map sources build their cloud in GenerateFaceTargets without
    inner-core support, and an empty point set has nothing to rebuild. }
  if not FGLReady or (FSourceType = srcDepthMap) or (Length(FMeshResult.Points) = 0) then
    Exit;
  BuildMeshTargets(FMeshResult.Points);
  ReinitParticlesForForming;
  FState := csForming;
  FBuildScanY := FMinY;
  FDespawnScanY := FMinY;
  EnsureVisibleForSpawn;
end;

procedure TSkChaos.SetPartColor(AIndex: Integer; AColor: TAlphaColor);
var
  I: Integer;
  Stored: Cardinal;
  P: ^TParticleCPU;
begin
  { FPartColors is parallel to MeshNames, so a valid index requires a loaded
    mesh; photo / hybrid / depth sources have no parts to tint. }
  if (AIndex < 0) or (AIndex >= Length(FPartColors)) then
    Exit;
  FPartColors[AIndex] := AColor;
  { $00000000 means "default": the part falls back to the face / style
    colour, encoded as the plain white the build path maps to FFaceColor.
    Custom colours carry the $FE alpha marker so the holo shader replaces
    uFaceColor with them while ordinary $FF colours keep the uniform. }
  if Cardinal(AColor) = $00000000 then
    Stored := $FFFFFFFF
  else
    Stored := (Cardinal(AColor) and $00FFFFFF) or $FE000000;
  { Rewrite the live particles of that part directly and flag the SSBO
    dirty: the render thread uploads it on its next pass, so the new tint
    appears without reloading the mesh. }
  FDataLock.Enter;
  try
    for I := 0 to Integer(FParticleCount) - 1 do
    begin
      if I > High(FMeshResult.Points) then
        Break;
      if FMeshResult.Points[I].GroupTag = Cardinal(AIndex) then
      begin
        P := @FParticleCPU[I * SSBO_PARTICLE_SIZE];
        P^.Color := Stored;
      end;
    end;
  finally
    FDataLock.Leave;
  end;
  UploadSSBO;
  NotifyActivity;
end;

function TSkChaos.GetPartColor(AIndex: Integer): TAlphaColor;
begin
  if (AIndex < 0) or (AIndex >= Length(FPartColors)) then
    Exit($00000000);
  Result := FPartColors[AIndex];
end;

procedure TSkChaos.ApplyHoloUniforms(ATime, ADeltaTime: Double);
var
  StateInt: Integer;
  R, G, B, A: Single;
begin
  FnUseProgram(FHoloProgram);
  case FState of
    csForming:
      StateInt := 0;
    csActive:
      StateInt := 1;
    csFading:
      StateInt := 2;
    csFinished:
      StateInt := 3;
  else
    StateInt := 0;
  end;
  FnUniform1f(FLocH_DeltaTime, ADeltaTime);
  FnUniform1f(FLocH_Time, ATime);
  { Live buffer size: the world-to-screen centre offset and the bounds
    checks in the shader follow the (possibly resized) buffer. }
  FnUniform2f(FLocH_Resolution, FBufW, FBufH);
  FnUniform1ui(FLocH_ParticleCount, FParticleCount);
  FnUniform1i(FLocH_State, StateInt);
  FnUniform1f(FLocH_BuildScanY, FBuildScanY);
  FnUniform1f(FLocH_DespawnScanY, FDespawnScanY);
  FnUniform1f(FLocH_LookX, FLookX);
  FnUniform1f(FLocH_LookY, FLookY);
  { Touch force field: cursor in buffer space (-9999 = outside, the shader's
    38 px radius test can never match that) plus the smoothed cursor
    velocity for the carry-along swirl. }
  FnUniform2f(FLocH_MouseLocal, FMouseLocalX, FMouseLocalY);
  FnUniform2f(FLocH_MouseVel, FMouseVelX, FMouseVelY);
  { Touch effect variant + accent colour; the colour's alpha byte is
    unused (brightness comes from touchInfluence), so only RGB goes up
    as the vec3 the shader expects. }
  FnUniform1i(FLocH_TouchEffectStyle, Ord(FTouchEffectStyle));
  ColorToVec4(FTouchEffectColor, R, G, B, A);
  FnUniform3f(FLocH_TouchEffectColor, R, G, B);
  FnUniform1f(FLocH_PivotY, FPivotY);
  UploadTrigUniforms(FLocH_TrigY, FLocH_TrigX);
  FnUniform1i(FLocH_HoloStyle, Ord(FHoloStyle));
  FnUniform1f(FLocH_ParticleSize, FParticleSize);
  FnUniform1f(FLocH_GlowIntensity, FGlowIntensity);
  FnUniform1f(FLocH_RimLightStrength, FRimLightStrength);
  { uAlpha carries the manual HoloAlpha multiplied by the hover dim factor:
    the shader has no separate uniform for the auto-dim, so the product
    keeps every style's fade behaviour working unchanged. }
  FnUniform1f(FLocH_Alpha, FHoloAlpha * FCurrentHoverAlphaMul);
  FnUniform1f(FLocH_Jitter, FJitterAmount);
  {   v0.7 - glitch burst strength (0 = off); UpdateGlitch on the render
    thread keeps FGlitchAmount decaying toward 0 after TriggerGlitch. }
  FnUniform1f(FLocH_Glitch, FGlitchAmount);
  ColorToVec4(FFaceColor, R, G, B, A);
  FnUniform4f(FLocH_FaceColor, R, G, B, A);
  ColorToVec4(FAccentColor, R, G, B, A);
  FnUniform4f(FLocH_AccentColor, R, G, B, A);
  { Facial animation: jaw factor, blink-dimmed eye openness and the
    head-local frame. The head center / size already carry the >= 1 clamp
    from FinalizeHeadBounds, so the shader's rel division is safe; .w stays
    0 (vec4 uniforms, unused fourth channel). }
  FnUniform1f(FLocH_MouthOpen, FMouthOpen);
  FnUniform1f(FLocH_EyeOpeness, FEyeOpeness * (1.0 - FBlinkPhase));
  { Eye brightness rides next to the blink dim so both shape the eyes'
    final intensity together. }
  FnUniform1f(FLocH_EyeBrightness, FEyeBrightness);
  { Per-style eye size / alpha: the shader multiplies the isEye splat
    kernels and caps the isEye splats' coverage, so a style preset shapes
    the eyes live without any rebuild. }
  FnUniform1f(FLocH_EyeSize, FEyeSize);
  FnUniform1f(FLocH_EyeAlpha, FEyeAlpha);
  { Eye tint (uEyeColor): eye particles blend toward it in the holo
    program, so the per-style eye colour applies without a rebuild. }
  ColorToVec4(FEyeColor, R, G, B, A);
  FnUniform4f(FLocH_EyeColor, R, G, B, A);
  { Independent eye style: the shader maps 0 onto the active head style
    and applies 1..4 to the eye particles only. }
  FnUniform1i(FLocH_EyeStyle, FEyeStyle);
  { Visible share of the eye sphere in the holo program. }
  FnUniform1f(FLocH_EyeFrontRatio, FEyeFrontRatio);
  { Speech forcefield mouth height + holo-side emotion id (0 neutral,
    1 thinking, 2 happy, 3 alert) for the mouth-corner modulation. }
  FnUniform1f(FLocH_SpeechYOffset, FSpeechYOffset);
  FnUniform1i(FLocH_EmotionMode, Ord(FEmotionMode));
  {   - subtile mood accents: the eased tint strength rides next to
    the emotion id; the tint colour's alpha byte is unused (the amount is
    the strength), so only RGB goes up as the vec3 the shader expects. }
  ColorToVec4(FMoodAccentTint, R, G, B, A);
  FnUniform3f(FLocH_MoodAccentTint, R, G, B);
  FnUniform1f(FLocH_MoodTintStrength, FMoodTintStrength);
  {   - lip-slit forcefield tuning pair: impulse strength and slit
    width, read fresh every frame so slider drags apply instantly. }
  FnUniform1f(FLocH_MouthForce, FMouthForce);
  FnUniform1f(FLocH_MouthWidth, FMouthWidth);
  FnUniform4f(FLocH_HeadCenter, FHeadCenter.X, FHeadCenter.Y, FHeadCenter.Z, 0);
  FnUniform4f(FLocH_HeadSize, Max(1.0, FHeadSize.X), Max(1.0, FHeadSize.Y), Max(1.0, FHeadSize.Z), 0);
  { Custom inner-mesh flag: a loaded core mesh carries its own scale /
    offset placement, so the shader skips the procedural 0.55 centre
    shrink for those particles. }
  FnUniform1i(FLocH_CustomInnerMesh, Integer(Length(FInnerMeshResult.Points) > 0));
  { Appearance split: the outer shell reads uSoftness / uRimPower, the
    inner core reads the packed uInnerAppearance vector. }
  FnUniform1f(FLocH_Softness, FSoftness);
  FnUniform1f(FLocH_RimPower, FRimPower);
  FnUniform4f(FLocH_InnerAppearance, FInnerGlow, FInnerParticleSize, FInnerSoftness, FInnerRimPower);
end;

procedure TSkChaos.DispatchHoloFrame(ADeltaTime, ATime: Double);
var
  TotalGroups, GX, GY: Cardinal;
  NeedDepthSize: NativeInt;
  StateInt: Integer;
  ClearArr: TArray<Cardinal>;
begin
  TotalGroups := (FParticleCount + 255) div 256;
  GX := TotalGroups;
  GY := 1;
  if GX > 65535 then
  begin
    GX := 65535;
    GY := (TotalGroups + 65534) div 65535;
  end;

  if (FDepthProgram <> 0) and (Ord(FHoloStyle) >= 4) and (Ord(FHoloStyle) <= 7) then
  begin
    if FDepthSSBO = 0 then
      FnGenBuffers(1, @FDepthSSBO);
    NeedDepthSize := NativeInt(FBufW) * NativeInt(FBufH) * SizeOf(Cardinal);
    if FDepthSSBOSize <> NeedDepthSize then
      FDepthSSBOSize := NeedDepthSize;

    SetLength(ClearArr, FBufW * FBufH);
    FillChar(ClearArr[0], Length(ClearArr) * SizeOf(Cardinal), $FF);
    FnBindBuffer(GL_SHADER_STORAGE_BUFFER, FDepthSSBO);
    FnBufferData(GL_SHADER_STORAGE_BUFFER, FDepthSSBOSize, @ClearArr[0], GL_DYNAMIC_COPY);

    case FState of
      csForming:
        StateInt := 0;
      csActive:
        StateInt := 1;
      csFading:
        StateInt := 2;
      csFinished:
        StateInt := 3;
    else
      StateInt := 0;
    end;

    FnUseProgram(FDepthProgram);
    FnUniform2f(FnGetUniformLocation(FDepthProgram, 'uResolution'), FBufW, FBufH);
    FnUniform1ui(FnGetUniformLocation(FDepthProgram, 'uParticleCount'), FParticleCount);
    FnUniform1i(FnGetUniformLocation(FDepthProgram, 'uState'), StateInt);
    FnUniform1f(FnGetUniformLocation(FDepthProgram, 'uBuildScanY'), FBuildScanY);
    FnUniform1f(FnGetUniformLocation(FDepthProgram, 'uPivotY'), FPivotY);
    FnUniform1i(FnGetUniformLocation(FDepthProgram, 'uHoloStyle'), Ord(FHoloStyle));
    { Hidden eyes must not write depth, so the depth pass mirrors uEyeStyle. }
    FnUniform1i(FnGetUniformLocation(FDepthProgram, 'uEyeStyle'), FEyeStyle);
    { The depth pass culls the same rear eye share the holo pass skips. }
    FnUniform1f(FnGetUniformLocation(FDepthProgram, 'uEyeFrontRatio'), FEyeFrontRatio);
    UploadTrigUniforms(FnGetUniformLocation(FDepthProgram, 'uTrigY'), FnGetUniformLocation(FDepthProgram, 'uTrigX'));
    FnBindBufferBase(GL_SHADER_STORAGE_BUFFER, 0, FParticleSSBO);
    FnBindBufferBase(GL_SHADER_STORAGE_BUFFER, 4, FDepthSSBO);
    FnDispatchCompute(GX, GY, 1);
    FnMemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT);
  end;

  FnUseProgram(FHoloProgram);
  ApplyHoloUniforms(ATime, ADeltaTime);
  {$IFDEF MSWINDOWS}
  FnBindImageTexture(0, FOutputTex, 0, 0, 0, GL_READ_WRITE, GL_RGBA8);
  {$ELSE}
  FnBindImageTexture(0, FPrevTex,   0, 0, 0, $88B8, GL_RGBA8); // GL_READ_ONLY (andere Textur!)
  FnBindImageTexture(1, FOutputTex, 0, 0, 0, $88B9, GL_RGBA8); // GL_WRITE_ONLY
  {$ENDIF}

  FnBindBufferBase(GL_SHADER_STORAGE_BUFFER, 0, FParticleSSBO);

  if FDepthSSBO <> 0 then
    FnBindBufferBase(GL_SHADER_STORAGE_BUFFER, 4, FDepthSSBO);
  FnDispatchCompute(GX, GY, 1);
  FnMemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT or GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
  FnUseProgram(0);
end;

procedure TSkChaos.ApplyCurrentMorph;
var
  Weights: TArray<Single>;
  I, T: Integer;
  YSign, W: Single;
  D, Acc: TPoint3D;
begin
  if Length(FMeshBase) = 0 then
    Exit;
  if FActiveSequence >= 0 then
    Weights := TYutaniMeshLoader.SampleFrameWeights(FMeshResult.VertexFrames[FActiveSequence], FAnimTime)
  else
    Weights := FMorphWeights;
  { Always reset the working copy to the pristine base before accumulating
    deltas so weights stay stable across calls. }
  for I := 0 to High(FMeshBase) do
    FMeshResult.Points[I].Position := FMeshBase[I].Position;
  if (Length(Weights) = 0) or (Length(FMeshResult.MorphTargets) = 0) then
    Exit;
  if FMeshFlipY then
    YSign := -1
  else
    YSign := 1;
  for T := 0 to High(FMeshResult.MorphTargets) do
  begin
    if T > High(Weights) then
      Break;
    W := Weights[T];
    if W = 0 then
      Continue;
    if Length(FMeshResult.MorphTargets[T].PositionDeltas) <> Length(FMeshBase) then
      Continue;
    for I := 0 to High(FMeshBase) do
    begin
      D := FMeshResult.MorphTargets[T].PositionDeltas[I];
      { Deltas live in raw glTF space; apply the same uniform scale and Y
        flip the base went through so morphing stays aligned. }
      D := TPoint3D.Create(D.X * FMeshScale, D.Y * FMeshScale * YSign, D.Z * FMeshScale);
      Acc := FMeshResult.Points[I].Position;
      FMeshResult.Points[I].Position := TPoint3D.Create(Acc.X + D.X * W, Acc.Y + D.Y * W, Acc.Z + D.Z * W);
    end;
  end;
end;

procedure TSkChaos.UpdateTargetsFromMesh;
var
  I, A, StopIdx: Integer;
  P: ^TParticleCPU;
begin
  if (FParticleCount = 0) or (Length(FMeshResult.Points) = 0) then
    Exit;
  { Mesh++ attachment slices live behind the outer cloud too: a playing
    vertex-frame sequence must stop before the first emitted attachment -
    writing further would smear outer frame data over the piece's
    placement (its targets belong to UpdateAttachmentTargets, not to the
    morph track). The marker exists only while the attachment actually
    emitted particles (Count > 0), so disabled / empty entries never
    shrink the morph range. }
  StopIdx := Integer(FParticleCount);
  for A := 0 to High(FAttachments) do
    if (FAttachments[A].Enabled) and (FAttachments[A].Count > 0) and (FAttachments[A].StartIdx >= 0) and (FAttachments[A].StartIdx < StopIdx) then
      StopIdx := FAttachments[A].StartIdx;
  FDataLock.Enter;
  try
    { The outer cloud and the custom inner core share FParticleCPU: the
      morph sequence only animates outer mesh points, so stop at the core
      slice marker - writing further would smear outer frame data over
      the core's placement (its targets belong to UpdateInnerCoreTargets,
      not to the morph track). }
    for I := 0 to Integer(FParticleCount) - 1 do
    begin
      if (FInnerCoreCount > 0) and (I >= FInnerCoreStartIdx) then
        Break;
      if I >= StopIdx then
        Break;
      if I > High(FMeshResult.Points) then
        Break;
      P := @FParticleCPU[I * SSBO_PARTICLE_SIZE];
      P^.TX := FMeshResult.Points[I].Position.X;
      P^.TY := FMeshResult.Points[I].Position.Y;
      P^.TZ := FMeshResult.Points[I].Position.Z;
    end;
  finally
    FDataLock.Leave;
  end;
  UploadSSBO;
end;

procedure TSkChaos.AdvanceMorphAnimation(ADeltaTime: Double);
begin
  if (FSourceType = srcDepthMap) or (Length(FMeshBase) = 0) then
    Exit;
  if FActiveSequence >= 0 then
  begin
    { Sample the active vertex-frame sequence at the advanced time and push
      the resulting target positions into the SSBO. The spring physics in
      the shader lerps the particles toward these updated targets. }
    FAnimTime := FAnimTime + ADeltaTime;
    NotifyActivity;
    ApplyCurrentMorph;
    UpdateTargetsFromMesh;
  end;
end;

function TSkChaos.ProbeAutoAsset: string;
var
  ExePath: string;
  SR: TSearchRec;
begin
  { Default mesh at first start: anime_head_base_mesh.glb directly next to the
    executable or in its assets/ subfolder. If neither exists, fall back
    to the first .glb / .obj found beside the exe so any demo mesh loads
    regardless of filename; an empty result leaves the avatar in the
    clean waiting state (csIdle, no crash) until the user loads a mesh
    through the panel. }
  Result := '';
  ExePath := ExtractFilePath(ParamStr(0));
  if FileExists(ExePath + 'anime_head_base_mesh.glb') then
    Exit(ExePath + 'anime_head_base_mesh.glb');
  if FileExists(ExePath + 'assets\anime_head_base_mesh.glb') or FileExists(ExePath + 'assets/anime_head_base_mesh.glb') then
    Exit(ExePath + 'assets\anime_head_base_mesh.glb');
  if FindFirst(ExePath + '*.glb', faAnyFile, SR) = 0 then
  try
    Result := ExePath + SR.Name;
  finally
    FindClose(SR);
  end;
  if Result = '' then
    if FindFirst(ExePath + '*.obj', faAnyFile, SR) = 0 then
    try
      Result := ExePath + SR.Name;
    finally
      FindClose(SR);
    end;
end;

procedure TSkChaos.LoadMeshFile(const AFileName: string; ATargetRadius: Single; AStep: Integer; AMaxParticles: Integer);
var
  Opt: TMeshLoadOptions;
  NewResult: TMeshLoadResult;
  I: Integer;
  NewMesh: Boolean;
begin
  { Only a genuinely fresh mesh open re-applies the per-mesh preset; the
    same-file retunes below (part toggles, budget / step changes, resizes)
    must keep the live state they were called to change. }
  NewMesh := not SameText(AFileName, FCurrentMeshFile);
  try
    Opt := TMeshLoadOptions.Default;
    Opt.TargetRadius := ATargetRadius;
    Opt.Step := Max(1, AStep);
    Opt.MaxParticles := AMaxParticles;
    Opt.IncludeNames := FMeshIncludeNames;
    { A custom eye part must survive the loader's auto-exclude keywords
      (cornea / sclera / iris / pupil ...): KeepName re-admits exactly that
      part in automatic mode, while a manual include list already bypasses
      the exclude keywords on its own. The same MatchesEyePartName fallback
      (exact or substring) applies, so a near-miss selection still keeps
      the intended eyeball part alive. }
    if (FCustomEyePartName <> '') and (FCustomEyePartName <> '(Auto)') then
      Opt.KeepName := FCustomEyePartName;
    { Load into a temp first so a corrupt/empty file cannot leave the avatar in
      a half-overwritten state - the old mesh stays live until the new one is
      fully parsed, then we swap atomically. }
    NewResult := TYutaniMeshLoader.LoadFromFile(AFileName, Opt);
    { Per-part colours index into MeshNames. A genuinely new file gets a
      fresh all-default table (the old GroupTag mapping is meaningless for
      it); a same-file reload - part toggle, budget or step retune - keeps
      the overrides so tints survive ReloadCurrentSource. }
    if not SameText(AFileName, FCurrentMeshFile) then
    begin
      SetLength(FPartColors, Length(NewResult.MeshNames));
      for I := 0 to High(FPartColors) do
        FPartColors[I] := $00000000;
    end;
    FCurrentMeshFile := AFileName;
    FMeshResult := NewResult;
    FMeshBase := Copy(FMeshResult.Points);
    {   - Part B1: .glb texture / material sampling. Runs right after the
      loader produced the points (parallel array, one Cardinal per point;
      0 = no sample -> the shader falls back to uFaceColor). .obj files
      leave the array nil - nothing below changes for them. }
    ExtractGlbTextureColors(AFileName);
    FMeshScale := FMeshResult.Scale;
    FMeshFlipY := Opt.FlipY;
    FSourceType := srcMesh;
    { Mesh clouds are authored in control-sized world units, so the
      offscreen buffer follows the control; RenderEffect applies the swap
      with the GL context current. }
    FPendingBufW := Max(Round(Width), 32);
    FPendingBufH := Max(Round(Height), 32);
    if (FPendingBufW <> FBufW) or (FPendingBufH <> FBufH) then
      FBufResizePending := True;
    SetLength(FMorphWeights, Length(FMeshResult.MorphTargets));
    FActiveSequence := -1;
    FAnimTime := 0;
    { Wipe the morph target cache so ApplyCurrentMorph (which the render thread
      re-calls on resume) does not pull stale base/delta arrays sized for the
      previous mesh. Re-applying with the now-empty base is a no-op until the
      buffer is rebuilt below. }
    ApplyCurrentMorph;
    { Force-clear the active particle count before rebuilding so a shorter new
      mesh cannot leak the previous mesh's leftover particles (BuildMeshTargets
      only writes up to Length(Points); anything beyond stayed stale before). }
   // FParticleCount := 0;
    if FGLReady then
    begin
      BuildMeshTargets(FMeshResult.Points);
      { Wipe stale positions and restart the spawn animation so the previous
        mesh/photo cloud cannot bleed through as a morphing mix. }
      ReinitParticlesForForming;
      FState := csForming;
      FBuildScanY := FMinY;
      FDespawnScanY := FMinY;
      EnsureVisibleForSpawn;
    end;
  finally
     //...
  end;
  { Automatic preset restore: a fresh mesh open re-applies the setup saved
    for this head, so re-opening a previously configured avatar brings
    back its colours, inner brain, style and placement. FLoadingPreset
    keeps a preset application itself from re-entering here. }
  if NewMesh and not FLoadingPreset then
    LoadPresetFromFile(GetAutoPresetPath);
  NotifyActivity;
end;

{$IFDEF MSWINDOWS}
procedure TSkChaos.LoadPhotoFile(const AFileName: string; ATargetRadius: Single; AStep: Integer; AMaxParticles: Integer);
var
  Opt: TPhotoLoadOptions;
  Pts: TArray<TMeshParticlePoint>;
  WasActive: Boolean;
begin
  { Same Stop-Clear-Load-Restart sequence as LoadMeshFile: the render thread's
    ApplyCurrentMorph path would otherwise clobber the freshly swapped
    FMeshResult.Points with the stale FMeshBase before the new photo cloud can
    form. Pause, drain one frame, swap, then resume. }
  WasActive := Active;
  if WasActive then
  begin
    Active := False;
    Sleep(20);
  end;
  try
    Opt := TPhotoLoadOptions.Default;
    Opt.TargetRadius := ATargetRadius;
    Opt.Step := Max(1, AStep);
    Opt.MaxParticles := AMaxParticles;
    FCurrentPhotoFile := AFileName;
    Pts := TYutaniPhotoTo3D.LoadFromFile(AFileName, Opt);
    FMeshResult.Points := Pts;
    FMeshResult.MorphTargets := nil;
    FMeshResult.VertexFrames := nil;
    FMeshResult.MeshNames := nil;
    { Photo points carry no GroupTag -> MeshNames mapping, so per-part
      overrides cannot apply; drop them so a stale entry cannot tint the
      whole photo cloud through its default GroupTag of 0. }
    FPartColors := nil;
    FMeshBase := Copy(Pts);
    FMeshScale := 1.0;
    FMeshFlipY := Opt.FlipY;
    FSourceType := srcPhoto;
    SetLength(FMorphWeights, 0);
    FActiveSequence := -1;
    FAnimTime := 0;
    FParticleCount := 0;
    if FGLReady then
    begin
      BuildMeshTargets(Pts);
      ReinitParticlesForForming;
      FState := csForming;
      FBuildScanY := FMinY;
      FDespawnScanY := FMinY;
      EnsureVisibleForSpawn;
    end;
  finally
    if WasActive then
      Active := True;
  end;
  NotifyActivity;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.LoadHybrid(const AMeshFile, APhotoFile: string);
var
  MeshOpt: TMeshLoadOptions;
  PhotoOpt: TPhotoLoadOptions;
  MeshPts, PhotoPts: TArray<TMeshParticlePoint>;
  Base, I: Integer;
  WasActive: Boolean;
begin
  { Same Stop-Clear-Load-Restart guard so the render thread cannot clobber the
    freshly stitched cloud with the previous mesh's base points. }
  WasActive := Active;
  if WasActive then
  begin
    Active := False;
    Sleep(20);
  end;
  try
    MeshOpt := TMeshLoadOptions.Default;
    MeshOpt.TargetRadius := 180.0;
    MeshOpt.Step := 1;
    MeshOpt.MaxParticles := 90000;
    MeshOpt.IncludeNames := FMeshIncludeNames;
    MeshPts := TYutaniMeshLoader.LoadFromFile(AMeshFile, MeshOpt).Points;
    PhotoOpt := TPhotoLoadOptions.Default;
    PhotoOpt.TargetRadius := 90.0;
    PhotoOpt.Step := 2;
    PhotoOpt.MaxParticles := 30000;
    PhotoPts := TYutaniPhotoTo3D.LoadFromFile(APhotoFile, PhotoOpt);
    { Stitch the photo face onto the upper third of the mesh body. }
    Base := Length(MeshPts);
    SetLength(FMeshResult.Points, Base + Length(PhotoPts));
    for I := 0 to Base - 1 do
      FMeshResult.Points[I] := MeshPts[I];
    for I := 0 to High(PhotoPts) do
    begin
      PhotoPts[I].Position := TPoint3D.Create(PhotoPts[I].Position.X, PhotoPts[I].Position.Y - 60.0, PhotoPts[I].Position.Z);
      FMeshResult.Points[Base + I] := PhotoPts[I];
    end;
    FMeshResult.MorphTargets := nil;
    FMeshResult.VertexFrames := nil;
    FMeshResult.MeshNames := nil;
    { Hybrid stitches mesh and photo points without a GroupTag -> name
      mapping, so per-part overrides cannot apply here either. }
    FPartColors := nil;
    FMeshBase := Copy(FMeshResult.Points);
    FMeshScale := 1.0;
    FMeshFlipY := True;
    FSourceType := srcHybrid;
    SetLength(FMorphWeights, 0);
    FActiveSequence := -1;
    FAnimTime := 0;
    FParticleCount := 0;
    if FGLReady then
    begin
      BuildMeshTargets(FMeshResult.Points);
      { Wipe stale positions and restart the spawn animation so the previous
        mesh/photo cloud cannot bleed through as a morphing mix. }
      ReinitParticlesForForming;
      FState := csForming;
      FBuildScanY := FMinY;
      FDespawnScanY := FMinY;
      EnsureVisibleForSpawn;
    end;
  finally
    if WasActive then
      Active := True;
  end;
  NotifyActivity;
end;
{$ENDIF}

procedure TSkChaos.ReloadCurrentSource;
begin
  { Re-loads the user's most recent mesh/photo pick with the current
    StepFilter / ParticleBudget / MeshIncludeNames. Lets the controls panel
    live-toggle body parts (and re-tune the budget) without remembering the
    path itself. A depth-map source has no file-based reload path. }
  if (FSourceType = srcMesh) and (FCurrentMeshFile <> '') then
    LoadMeshFile(FCurrentMeshFile, Min(Width, Height) * 0.45, FStepFilter, FParticleBudget)
  {$IFDEF MSWINDOWS}
  else if (FSourceType = srcPhoto) and (FCurrentPhotoFile <> '') then
    LoadPhotoFile(FCurrentPhotoFile, Min(Width, Height) * 0.45, FStepFilter, FParticleBudget)
  {$ENDIF}
  ;
end;

procedure TSkChaos.SetMorphTargetWeight(const AName: string; AWeight: Single);
var
  Idx: Integer;
begin
  Idx := TYutaniMeshLoader.FindMorphTarget(FMeshResult.MorphTargets, AName);
  if Idx < 0 then
    Exit;
  if Idx > High(FMorphWeights) then
    SetLength(FMorphWeights, Idx + 1);
  FMorphWeights[Idx] := AWeight;
  { Manual control overrides any playing vertex-frame sequence. }
  FActiveSequence := -1;
  ApplyCurrentMorph;
  if FGLReady then
    UpdateTargetsFromMesh;
  NotifyActivity;
end;

procedure TSkChaos.PlayVertexFrame(AIndex: Integer);
begin
  if (AIndex < 0) or (AIndex > High(FMeshResult.VertexFrames)) then
    Exit;
  FActiveSequence := AIndex;
  FAnimTime := 0;
  NotifyActivity;
end;

procedure TSkChaos.SetHoloStyle(const Value: THoloStyle);
begin
  if FHoloStyle <> Value then
  begin
    FHoloStyle := Value;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SaveStylePresetSlot(AIndex: Integer);
begin
  { Snapshot of the live appearance / eye settings, in the shape the
    [StylePreset_x] section stores. AlertColor has no live property of
    its own (the alert mood overrides the accent internally), so the
    current accent colour round-trips it. }
  if (AIndex < 0) or (AIndex > 7) then
    Exit;
  FStylePresets[AIndex].PrimaryColor := FFaceColor;
  FStylePresets[AIndex].AccentColor := FAccentColor;
  FStylePresets[AIndex].EyeColor := FEyeColor;
  FStylePresets[AIndex].AlertColor := FAccentColor;
  FStylePresets[AIndex].EyeStyle := FEyeStyle;
  FStylePresets[AIndex].EyeSize := FEyeSize;
  FStylePresets[AIndex].EyeAlpha := FEyeAlpha;
  FStylePresets[AIndex].EyeFrontRatio := FEyeFrontRatio;
  FStylePresets[AIndex].EyeBrightness := FEyeBrightness;
  FStylePresets[AIndex].HoloAlpha := FHoloAlpha;
  FStylePresets[AIndex].GlowIntensity := FGlowIntensity;
  FStylePresets[AIndex].ParticleSize := FParticleSize;
  FStylePresets[AIndex].Softness := FSoftness;
  FStylePresets[AIndex].RimPower := FRimPower;
  FStylePresets[AIndex].BrainMaxParticles := FInnerCoreBudget;
  FStylePresets[AIndex].AutoDim := FAutoDimOnHover;
end;

procedure TSkChaos.ApplyStylePresetSlot(AIndex: Integer);
var
  P: TStylePreset;
begin
  { Push one per-style slot onto the live avatar: colours first, then the
    eye / alpha tuning - the property setters clamp everything to range. }
  if (AIndex < 0) or (AIndex > 7) then
    Exit;
  P := FStylePresets[AIndex];
  FaceColor := P.PrimaryColor;
  AccentColor := P.AccentColor;
  EyeColor := P.EyeColor;
  MouthColor := P.AccentColor;
  EyeStyle := P.EyeStyle;
  EyeSize := P.EyeSize;
  EyeAlpha := P.EyeAlpha;
  EyeFrontRatio := P.EyeFrontRatio;
  EyeBrightness := P.EyeBrightness;
  HoloAlpha := P.HoloAlpha;
  GlowIntensity := P.GlowIntensity;
  ParticleSize := P.ParticleSize;
  Softness := P.Softness;
  RimPower := P.RimPower;
  InnerCoreBudget := P.BrainMaxParticles;
  AutoDimOnHover := P.AutoDim;
end;

procedure TSkChaos.SwitchHoloStyle(AStyle: THoloStyle; AApplyAppearance: Boolean);
begin
  { Slot-aware runtime switch: the live look lands in the outgoing style's
    in-memory slot, the shader style changes, the target style's slot (or
    the built-in default it resolved to) applies when requested, and the
    whole setup persists to the active head preset INI - the per-style
    look never touches ai.ini. Without a loaded mesh there is no head
    preset file, so the persist pass simply skips (the in-memory slots
    stay valid). }
  if AStyle = FHoloStyle then
    Exit;
  SaveStylePresetSlot(Ord(FHoloStyle));
  HoloStyle := AStyle;
  if AApplyAppearance then
    ApplyStylePresetSlot(Ord(FHoloStyle));
  SaveCurrentMeshPreset;
  if Assigned(FOnHoloStyleChanged) then
    FOnHoloStyleChanged(Self);
end;

procedure TSkChaos.SaveActiveStylePreset;
begin
  { The Save Style path: snapshot the live look into the ACTIVE style's
    slot, then persist every slot through the head preset file. }
  SaveStylePresetSlot(Ord(FHoloStyle));
  SaveCurrentMeshPreset;
end;

procedure TSkChaos.ReadStylePresetSection(Ini: TMemIniFile; AIndex: Integer);
var
  Sec: string;
  I: Integer;

  function ReadColor(const AIdent: string; ADefault: TAlphaColor): TAlphaColor;
  begin
    Result := TAlphaColor(StrToIntDef(Ini.ReadString(Sec, AIdent, '$' + IntToHex(ADefault, 8)), Integer(ADefault)));
  end;

begin
  if (AIndex < 0) or (AIndex > 7) then
    Exit;
  Sec := 'StylePreset_' + IntToStr(AIndex);
  { Start from the built-in default so a missing or partial section still
    holds a tuned look; stored values overwrite whatever exists. }
  FStylePresets[AIndex] := STYLE_PRESET_DEFAULTS[AIndex];
  if not Ini.SectionExists(Sec) then
    Exit;
  FStylePresets[AIndex].PrimaryColor := ReadColor('PrimaryColor', FStylePresets[AIndex].PrimaryColor);
  FStylePresets[AIndex].AccentColor := ReadColor('AccentColor', FStylePresets[AIndex].AccentColor);
  FStylePresets[AIndex].EyeColor := ReadColor('EyeColor', FStylePresets[AIndex].EyeColor);
  FStylePresets[AIndex].AlertColor := ReadColor('AlertColor', FStylePresets[AIndex].AlertColor);
  I := Ini.ReadInteger(Sec, 'EyeStyle', FStylePresets[AIndex].EyeStyle);
  if (I >= 0) and (I <= 4) then
    FStylePresets[AIndex].EyeStyle := I;
  FStylePresets[AIndex].EyeSize := Ini.ReadFloat(Sec, 'EyeSize', FStylePresets[AIndex].EyeSize);
  FStylePresets[AIndex].EyeAlpha := Ini.ReadFloat(Sec, 'EyeAlpha', FStylePresets[AIndex].EyeAlpha);
  FStylePresets[AIndex].EyeFrontRatio := Ini.ReadFloat(Sec, 'EyeFrontRatio', FStylePresets[AIndex].EyeFrontRatio);
  FStylePresets[AIndex].EyeBrightness := Ini.ReadFloat(Sec, 'EyeBrightness', FStylePresets[AIndex].EyeBrightness);
  FStylePresets[AIndex].HoloAlpha := Ini.ReadFloat(Sec, 'HoloAlpha', FStylePresets[AIndex].HoloAlpha);
  FStylePresets[AIndex].GlowIntensity := Ini.ReadFloat(Sec, 'GlowIntensity', FStylePresets[AIndex].GlowIntensity);
  FStylePresets[AIndex].ParticleSize := Ini.ReadFloat(Sec, 'ParticleSize', FStylePresets[AIndex].ParticleSize);
  FStylePresets[AIndex].Softness := Ini.ReadFloat(Sec, 'Softness', FStylePresets[AIndex].Softness);
  FStylePresets[AIndex].RimPower := Ini.ReadFloat(Sec, 'RimPower', FStylePresets[AIndex].RimPower);
  FStylePresets[AIndex].BrainMaxParticles := Cardinal(Ini.ReadInteger(Sec, 'BrainMaxParticles', Integer(FStylePresets[AIndex].BrainMaxParticles)));
  FStylePresets[AIndex].AutoDim := Ini.ReadBool(Sec, 'AutoDim', FStylePresets[AIndex].AutoDim);
end;

procedure TSkChaos.WriteStylePresetSection(Ini: TMemIniFile; AIndex: Integer);
var
  Sec: string;

  procedure WriteColor(const AIdent: string; AColor: TAlphaColor);
  begin
    { Hex $AARRGGBB: readable in any editor and locale-independent, the
      same format the head preset's other colours use. }
    Ini.WriteString(Sec, AIdent, '$' + IntToHex(AColor, 8));
  end;

begin
  if (AIndex < 0) or (AIndex > 7) then
    Exit;
  Sec := 'StylePreset_' + IntToStr(AIndex);
  WriteColor('PrimaryColor', FStylePresets[AIndex].PrimaryColor);
  WriteColor('AccentColor', FStylePresets[AIndex].AccentColor);
  WriteColor('EyeColor', FStylePresets[AIndex].EyeColor);
  WriteColor('AlertColor', FStylePresets[AIndex].AlertColor);
  Ini.WriteInteger(Sec, 'EyeStyle', FStylePresets[AIndex].EyeStyle);
  Ini.WriteFloat(Sec, 'EyeSize', FStylePresets[AIndex].EyeSize);
  Ini.WriteFloat(Sec, 'EyeAlpha', FStylePresets[AIndex].EyeAlpha);
  Ini.WriteFloat(Sec, 'EyeFrontRatio', FStylePresets[AIndex].EyeFrontRatio);
  Ini.WriteFloat(Sec, 'EyeBrightness', FStylePresets[AIndex].EyeBrightness);
  Ini.WriteFloat(Sec, 'HoloAlpha', FStylePresets[AIndex].HoloAlpha);
  Ini.WriteFloat(Sec, 'GlowIntensity', FStylePresets[AIndex].GlowIntensity);
  Ini.WriteFloat(Sec, 'ParticleSize', FStylePresets[AIndex].ParticleSize);
  Ini.WriteFloat(Sec, 'Softness', FStylePresets[AIndex].Softness);
  Ini.WriteFloat(Sec, 'RimPower', FStylePresets[AIndex].RimPower);
  Ini.WriteInteger(Sec, 'BrainMaxParticles', Integer(FStylePresets[AIndex].BrainMaxParticles));
  Ini.WriteBool(Sec, 'AutoDim', FStylePresets[AIndex].AutoDim);
end;

procedure TSkChaos.SetStepFilter(const Value: Integer);
begin
  if FStepFilter <> Value then
  begin
    FStepFilter := Max(1, Value);
    { Live retune: reload the currently loaded source with the updated
      stride. FCurrentMeshFile / FCurrentPhotoFile track what the user
      actually picked via the OpenDialog, so a StepFilter change no longer
      snaps back to the auto-detected demo mesh. }
    if (FSourceType = srcMesh) and (FCurrentMeshFile <> '') then
      LoadMeshFile(FCurrentMeshFile, Min(Width, Height) * 0.45, FStepFilter, FParticleBudget)
    {$IFDEF MSWINDOWS}
    else if (FSourceType = srcPhoto) and (FCurrentPhotoFile <> '') then
      LoadPhotoFile(FCurrentPhotoFile, Min(Width, Height) * 0.45, FStepFilter, FParticleBudget)
    {$ENDIF}
    ;
  end;
end;

procedure TSkChaos.SetParticleSize(const Value: Single);
begin
  if FParticleSize <> Value then
    FParticleSize := EnsureRange(Value, 0.1, 8.0);
end;

procedure TSkChaos.SetGlowIntensity(const Value: Single);
begin
  if FGlowIntensity <> Value then
    FGlowIntensity := EnsureRange(Value, 0.0, 4.0);
end;

procedure TSkChaos.SetEyeBrightness(const Value: Single);
begin
  { Same plain-clamp pattern as the neighbouring appearance setters: the
    shader reads the value once per frame through uEyeBrightness. }
  if FEyeBrightness <> Value then
    FEyeBrightness := EnsureRange(Value, 0.1, 2.5);
end;

procedure TSkChaos.SetEyeSize(const Value: Single);
begin
  if FEyeSize <> Value then
    FEyeSize := EnsureRange(Value, 0.3, 3.0);
end;

procedure TSkChaos.SetEyeAlpha(const Value: Single);
begin
  if FEyeAlpha <> Value then
    FEyeAlpha := EnsureRange(Value, 0.05, 1.0);
end;

procedure TSkChaos.SetEyeStyle(const Value: Integer);
begin
  { Pure uniform (uEyeStyle) - the shader resolves 0 into the active head
    style and applies 1..4 to the eye particles only, no rebuild needed. }
  if FEyeStyle <> Value then
    FEyeStyle := EnsureRange(Value, 0, 4);
end;

procedure TSkChaos.SetEyeFrontRatio(const Value: Single);
begin
  { Pure uniform (uEyeFrontRatio): the shader mixes the normal.z cutoff
    from it, so no rebuild is needed. }
  if FEyeFrontRatio <> Value then
    FEyeFrontRatio := EnsureRange(Value, 0.05, 1.0);
end;

procedure TSkChaos.SetSpeechYOffset(const Value: Single);
begin
  { Mouth height of the speech forcefield in head-local Y units; the
    holo shader reads it through uSpeechYOffset each frame. }
  if FSpeechYOffset <> Value then
    FSpeechYOffset := EnsureRange(Value, -0.25, 0.35);
end;

procedure TSkChaos.SetMouthForce(const Value: Single);
begin
  {   - lip impulse strength (0.0 .. 2.0, default 0.45): pure
    uniform (uMouthForce), no rebuild - the compute shader scales the
    vertical lip impulse (and, capped at 1.0, the spring softening)
    with it every frame. }
  if FMouthForce <> Value then
    FMouthForce := EnsureRange(Value, 0.0, 2.0);
end;

procedure TSkChaos.SetMouthWidth(const Value: Single);
begin
  {   - lip-slit horizontal extent (0.08 .. 0.60, default 0.24):
    uMouthWidth. The shader divides 0.06 by it for mDiff's X scaling, so
    a smaller value narrows the mouth (steeper X falloff), a larger one
    widens the lip slit. Pure uniform - no rebuild on change. }
  if FMouthWidth <> Value then
    FMouthWidth := EnsureRange(Value, 0.08, 0.60);
end;

function TSkChaos.PrimsUsedText: string;

  function CountK(const AValue: Int64): string;
  begin
    { Second-Life-style k-format: 48.2k, 91.4k - one decimal, no trailing
      zero, plain integer below 10k so small meshes stay exact. }
    if AValue >= 10000 then
      Result := FormatFloat('0.0"k"', AValue / 1000.0)
    else
      Result := IntToStr(AValue);
  end;

var
  I: Integer;
  Objects: Integer;
  Verts: Int64;
  Tris: Int64;
begin
  { "Prims Used" line for the Info / Debug tab, in the Second-Life
    viewer's spirit (Objects | Verts | Tris | Particles). Objects counts
    the loaded meshes (outer mesh plus custom inner core when one is
    loaded). Verts is the loader's point count per mesh - the loader
    samples mesh surfaces into points, so this IS the vertex figure the
    pipeline actually consumed. Tris follows the loader's own sampling
    relation (roughly two surface samples per source triangle), which
    keeps the figure honest for particle-sampled meshes instead of
    pretending a full triangle list exists. Particles is the live GPU
    count against the configured budget cap. }
  Objects := 0;
  Verts := 0;
  if Length(FMeshResult.Points) > 0 then
  begin
    Inc(Objects);
    Inc(Verts, Length(FMeshResult.Points));
  end;
  if Length(FInnerMeshResult.Points) > 0 then
  begin
    Inc(Objects);
    Inc(Verts, Length(FInnerMeshResult.Points));
  end;
  { Mesh++ attachments join the readout: every ENABLED attachment counts
    as one object and contributes its sampled point count, so the stats
    line always mirrors what the cloud actually renders (disabled pieces
    emit no particles and stay uncounted). }
  for I := 0 to High(FAttachments) do
    if FAttachments[I].Enabled and (Length(FAttachments[I].MeshResult.Points) > 0) then
    begin
      Inc(Objects);
      Inc(Verts, Length(FAttachments[I].MeshResult.Points));
    end;
  Tris := Verts * 2;
  Result := Format('Objects: %d | Verts: %s | Tris: %s | Particles: %s / %s', [Objects, CountK(Verts), CountK(Tris), CountK(FParticleCount), CountK(FParticleBudget)]);
end;

procedure TSkChaos.SetRimLightStrength(const Value: Single);
begin
  if FRimLightStrength <> Value then
    FRimLightStrength := EnsureRange(Value, 0.0, 4.0);
end;

procedure TSkChaos.SetHoloAlpha(const Value: Single);
begin
  if FHoloAlpha <> Value then
    FHoloAlpha := EnsureRange(Value, 0.0, 1.0);
end;

procedure TSkChaos.SetJitterAmount(const Value: Single);
begin
  if FJitterAmount <> Value then
    FJitterAmount := EnsureRange(Value, 0.0, 2.0);
end;

procedure TSkChaos.TriggerGlitch(ADurationSec: Single = 0.45);
begin
  {   v0.7 - visible glitch burst: arms FGlitchAmount at full strength
  and stamps the decay window (clamped to a sane minimum so UpdateGlitch
  can never divide by a near-zero duration). The render thread decays
  the value linearly to 0 and ApplyHoloUniforms feeds it to the shader
  as uGlitch every frame - bandwise scanline slice jumps, accent-colour
  / brightness strobe and single-particle spikes, all fading with the
  decay. Pure uniform path: no cloud rebuild, no forming restart, no
  particle bookkeeping. Callable from the UI thread (sidebar button,
  future AI [glitch] tag): FGlitchAmount / FGlitchDuration are plain
  Single fields whose UI-thread writes are assignment-atomic, and the
  worst interleave is one frame at the old decay rate. }
  FGlitchDuration := Max(ADurationSec, 0.10);
  FGlitchAmount := 1.0;
  NotifyActivity;
end;

procedure TSkChaos.SetSoftness(const Value: Single);
begin
  if FSoftness <> Value then
    FSoftness := EnsureRange(Value, 0.10, 1.00);
end;

procedure TSkChaos.SetRimPower(const Value: Single);
begin
  if FRimPower <> Value then
    FRimPower := EnsureRange(Value, 0.50, 6.00);
end;

procedure TSkChaos.SetInnerGlow(const Value: Single);
begin
  if FInnerGlow <> Value then
    FInnerGlow := EnsureRange(Value, 0.0, 2.0);
end;

procedure TSkChaos.SetInnerParticleSize(const Value: Single);
begin
  if FInnerParticleSize <> Value then
    FInnerParticleSize := EnsureRange(Value, 0.30, 4.00);
end;

procedure TSkChaos.SetInnerSoftness(const Value: Single);
begin
  if FInnerSoftness <> Value then
    FInnerSoftness := EnsureRange(Value, 0.10, 1.00);
end;

procedure TSkChaos.SetInnerRimPower(const Value: Single);
begin
  if FInnerRimPower <> Value then
    FInnerRimPower := EnsureRange(Value, 0.50, 6.00);
end;

procedure TSkChaos.SetBlinkDuration(const Value: Single);
begin
  { The blink phase divides by the duration, so keep it off zero; the
    lower bound also keeps a blink on screen for at least a few frames. }
  FBlinkDuration := EnsureRange(Value, 0.02, 2.0);
end;

procedure TSkChaos.SetNaturalBlinking(const Value: Boolean);
begin
  { Turning natural blinking off mid-blink must leave the eyes open, not
    frozen at the current (possibly closed) phase; pin the phase right
    away so the next upload reopens them. Turning it on simply lets the
    timer continue from the current position. }
  if FAutoBlink <> Value then
  begin
    FAutoBlink := Value;
    if not Value then
    begin
      FBlinkPhase := 0;
      FBlinkTimer := 0;
    end;
  end;
end;

procedure TSkChaos.SetHighlightFollowMouse(const Value: Boolean);
begin
  { Enabling follow keeps the highlighter stalking the cursor, so the
    full-desktop overlay must render again right away: fire the wake hook
    to un-hide its sleeping control. Disabling it does not - the entity's
    exit animation still needs frames, and HighlighterBusy covers the
    wind-down. }
  if Value and (not FHighlightFollowMouse) and Assigned(FOnHighlighterWake) then
    FOnHighlighterWake(Self);
  FHighlightFollowMouse := Value;
end;

procedure TSkChaos.EnsureVisibleForSpawn;
begin
  { Called on the UI thread by every path that restarts the forming
    animation. The csFinished branch of RenderEffect hides the control
    (render thread, via TThread.Queue); without re-showing it here a
    mesh swap or Spawn would run the whole forming animation while the
    control stays invisible. }
  if not Visible then
    Visible := True;
end;

procedure TSkChaos.Spawn;
begin
  if FParticleCount = 0 then
    Exit;
  ReinitParticlesForForming;
  FState := csForming;
  FBuildScanY := FMinY;
  FDespawnScanY := FMinY;
  NotifyActivity;
  { Re-appear after the csFinished sleep; Spawn runs on the UI thread
    (tray menu), so flipping Visible directly is thread-safe. }
  EnsureVisibleForSpawn;
end;

procedure TSkChaos.Despawn;
begin
  if (FState = csActive) or (FState = csForming) then
  begin
    FState := csFading;
    FDespawnScanY := FMinY;
    NotifyActivity;
  end;
end;

procedure TSkChaos.QuitAfterDespawn;
begin
  { Persist the current head before the app goes down: position, size,
    auto-dim, neck pivot, custom eye part and FPS tiers all live in the
    per-mesh preset slot, so the next start continues this session without
    a manual "Save preset for this head". Runs here on the caller (UI)
    thread where the placement state lives, covering both exit paths -
    the immediate quit below and the despawn-then-quit route. }
  try
    SaveCurrentMeshPreset;
  except
    { A read-only preset folder must never block quitting. }
  end;
  FQuitAfterDespawn := True;
  { If the despawn animation already completed (csFinished) there is
    nothing left to animate, and Despawn is a no-op in that state - so
    the app would never terminate. Close immediately instead of waiting
    for a state-machine transition that will never fire. }
  if FState = csFinished then
    TThread.Queue(nil,
      procedure
      begin
        Application.Terminate;
      end)
  else
    Despawn;
end;

procedure TSkChaos.SetInnerCore(const Value: Boolean);
begin
  if FInnerCore <> Value then
  begin
    FInnerCore := Value;
    { The INNER_CORE flag is baked into each particle during BuildMeshTargets,
      so toggling must rebuild the cloud from the current source to apply. }
    RebuildTargetCloud;
    NotifyActivity;
  end;
end;

procedure TSkChaos.UpdateInnerCoreTargets;
var
  I, J: Integer;
  P: ^TParticleCPU;
begin
  { Instant retarget of the custom inner core: rewrite the TX/TY/TZ of
    the core slice recorded by BuildMeshTargets (same placement formula:
    scaled around the head centre, lifted by the offset) under the data
    lock, then flag the SSBO for the render thread's deferred upload. The
    spring physics in the shader eases the core particles toward the new
    targets, so the brain visibly morphs into place - no cloud rebuild,
    no re-run of the forming scanline animation. Guards: no custom core
    mesh points, no emitted slice, or an out-of-range marker (stale after
    a budget change rebuild) fall back to doing nothing; the regular
    rebuild paths still place the core correctly in those cases. }
  if (Length(FInnerMeshResult.Points) = 0) or (not FInnerCore) or (FInnerCoreCount <= 0) or (FInnerCoreStartIdx < 0) then
    Exit;
  if FInnerCoreStartIdx + FInnerCoreCount > Length(FParticleCPU) div SSBO_PARTICLE_SIZE then
    Exit;
  if (FHeadRotX <> 0) or (FHeadRotY <> 0) or (FHeadRotZ <> 0) or
     (FCoreRotX <> 0) or (FCoreRotY <> 0) or (FCoreRotZ <> 0) then
  begin
    UpdateRotatedTargets;
    Exit;
  end;
  FDataLock.Enter;
  try
    if FInnerCoreCount > Length(FInnerMeshResult.Points) then
      Exit;
    for I := 0 to FInnerCoreCount - 1 do
    begin
      J := FInnerCoreStartIdx + I;
      P := @FParticleCPU[J * SSBO_PARTICLE_SIZE];
      P^.TX := FInnerMeshResult.Points[I].Position.X * FInnerCoreScale + FHeadCenter.X + FInnerCoreOffsetX;
      P^.TY := FInnerMeshResult.Points[I].Position.Y * FInnerCoreScale + FHeadCenter.Y + FInnerCoreOffsetY;
      P^.TZ := FInnerMeshResult.Points[I].Position.Z * FInnerCoreScale + FHeadCenter.Z + FInnerCoreOffsetZ;
    end;
  finally
    FDataLock.Leave;
  end;
  UploadSSBO;
end;

{------------------------------------------------------------------------------
  Package D - 3D mesh rotation (live, no reload)
------------------------------------------------------------------------------}

procedure TSkChaos.UpdateRotatedTargets;
var
  I, J, A: Integer;
  P: ^TParticleCPU;
  RX, RY, RZ: Single;
  { Head euler trig (rotation around FHeadCenter) - shared by the outer
    cloud AND the inner core's co-rotation below. }
  HCX, HCY, HCZ, HSX, HSY, HSZ: Single;
  { Core euler trig (the brain's own spin around its placed centre). }
  CCX, CCY, CCZ, CSX, CSY, CSZ: Single;
  { Attachment euler trig (each piece's own spin around its placed centre). }
  ACX, ACY, ACZ, ASX, ASY, ASZ: Single;
  OX, OY, OZ, TX, TY, TZ, WX, WY, WZ: Single;
  { The custom core's placed centre C0 = head centre + core offset
    (all three axes); re-used per attachment for their own centres. }
  C0X, C0Y, C0Z: Single;
begin
  { Live retarget of both rotation groups in one SSBO pass. The outer
    cloud's targets rotate around the head centre, the custom inner
    core's slice around its own placed centre, both in the fixed
    X->Y->Z euler order. Crucially each rewrite derives from the
    ORIGINAL source positions (outer: FMeshResult.Points, core: the
    scale * point + centre formula), never from the already-rotated
    TX/TY/TZ in the SSBO - otherwise a second slider drag would rotate
    the rotated positions again and compound the error. The shader's
    spring physics then eases every particle toward its rotated goal,
    so the avatar visibly swings into the new orientation: no mesh
    reload, no forming scanline. Runs under the data lock like every
    other retarget; UploadSSBO flags the deferred upload for the render
    thread. Guard: with no mesh source (photo / depth map) there is
    nothing to rotate.
      v0.7 - the core rotates TWICE, in the right order: first its own
    CoreRot* euler around its placed centre C0 (the old behaviour,
    scale / offset stay intact), then the HEAD euler around FHeadCenter
    carries the already-self-rotated core rigidly with the skull.
    Before, HeadRot* left the core untouched, so turning the head left
    the brain floating behind the face; now a 90-degree head turn
    orbits the core 90 degrees too and the brain stays inside the
    cranium.
      v0.7 - euler fix: the final Z write stores TZ (the Y-step's z
    component - the Z axis rotation does not modify z) instead of the
    stale X-step WZ. The old write silently dropped the Y rotation's
    depth share, so a pure HeadRotY / CoreRotY turn skewed the cloud
    instead of rotating it. Both groups run the identical corrected
    math, so head and core stay perfectly rigid relative to each other. }
  if Length(FMeshResult.Points) = 0 then
    Exit;
  { Head euler trig - computed once, used by the outer cloud and the
    core's co-rotation pass. }
  RX := DegToRad(FHeadRotX);
  RY := DegToRad(FHeadRotY);
  RZ := DegToRad(FHeadRotZ);
  HCX := Cos(RX);
  HSX := Sin(RX);
  HCY := Cos(RY);
  HSY := Sin(RY);
  HCZ := Cos(RZ);
  HSZ := Sin(RZ);
  { Core euler trig - computed once as well; the old inline re-roll
    clobbered the head trig the core now also needs. }
  RX := DegToRad(FCoreRotX);
  RY := DegToRad(FCoreRotY);
  RZ := DegToRad(FCoreRotZ);
  CCX := Cos(RX);
  CSX := Sin(RX);
  CCY := Cos(RY);
  CSY := Sin(RY);
  CCZ := Cos(RZ);
  CSZ := Sin(RZ);
  FDataLock.Enter;
  try
    { Outer cloud: exactly the range [0 .. FInnerCoreStartIdx - 1]
      (BuildMeshTargets appends the core slice AFTER the outer cloud;
      FInnerCoreStartIdx = BudgetUsed when no core exists, which covers
      the whole array). The per-particle source is the ORIGINAL mesh
      point at the same emission index - BuildMeshTargets filled both
      from the same loop counter, so index I of the cloud maps to
      FMeshResult.Points[I] whenever that array still holds the point
      (budget clipping can stop the walk earlier - then the cloud is
      shorter and the loop bound J already respects it). The
      procedural inner-core particles (every third head particle) live
      inside this range too and rotate with the head exactly like the
      shell - nothing extra needed for them. }
    J := FInnerCoreStartIdx;
    if J < 0 then
      J := Integer(FParticleCount);
    if J > Integer(FParticleCount) then
      J := Integer(FParticleCount);
    if J > Length(FMeshResult.Points) then
      J := Length(FMeshResult.Points);
    OX := FHeadCenter.X;
    OY := FHeadCenter.Y;
    OZ := FHeadCenter.Z;
    for I := 0 to J - 1 do
    begin
      P := @FParticleCPU[I * SSBO_PARTICLE_SIZE];
      { Rotate the original loaded point around the head centre. }
      TX := FMeshResult.Points[I].Position.X - OX;
      TY := FMeshResult.Points[I].Position.Y - OY;
      TZ := FMeshResult.Points[I].Position.Z - OZ;
      { X axis }
      WX := TX;
      WY := TY * HCX - TZ * HSX;
      WZ := TY * HSX + TZ * HCX;
      { Y axis }
      TX := WX * HCY + WZ * HSY;
      TY := WY;
      TZ := -WX * HSY + WZ * HCY;
      { Z axis }
      WX := TX * HCZ - TY * HSZ;
      WY := TX * HSZ + TY * HCZ;
      P^.TX := WX + OX;
      P^.TY := WY + OY;
      P^.TZ := TZ + OZ;
    end;
    { Custom inner core slice: two stacked rotations. First the core's
      own euler (CoreRot*) around its placed centre C0 = head centre +
      the core offset Y, applied to the placement formula (scale *
      source point + centre + offset) so scale / offset stay intact
      while the brain spins independently of the skull. Then the HEAD
      euler (HeadRot*) around FHeadCenter - the same trig, the same
      origin as the outer cloud above - carries the self-rotated core
      with the skull, so the brain orbits the head centre exactly like
      the shell particles and stays inside the cranium while the head
      turns. OX / OY / OZ still hold FHeadCenter from the outer loop. }
    if (FInnerCoreCount > 0) and (FInnerCoreStartIdx >= 0) and (FInnerCoreStartIdx + FInnerCoreCount <= Integer(FParticleCount)) then
    begin
      C0X := FHeadCenter.X + FInnerCoreOffsetX;
      C0Y := FHeadCenter.Y + FInnerCoreOffsetY;
      C0Z := FHeadCenter.Z + FInnerCoreOffsetZ;
      for I := 0 to FInnerCoreCount - 1 do
      begin
        if I > High(FInnerMeshResult.Points) then
          Break;
        J := FInnerCoreStartIdx + I;
        P := @FParticleCPU[J * SSBO_PARTICLE_SIZE];
        { 1) Scaled source point, still relative to the core centre. }
        TX := FInnerMeshResult.Points[I].Position.X * FInnerCoreScale;
        TY := FInnerMeshResult.Points[I].Position.Y * FInnerCoreScale;
        TZ := FInnerMeshResult.Points[I].Position.Z * FInnerCoreScale;
        { 2) Core's own euler around C0 (X -> Y -> Z). }
        WX := TX;
        WY := TY * CCX - TZ * CSX;
        WZ := TY * CSX + TZ * CCX;
        TX := WX * CCY + WZ * CSY;
        TY := WY;
        TZ := -WX * CSY + WZ * CCY;
        WX := TX * CCZ - TY * CSZ;
        WY := TX * CSZ + TY * CCZ;
        TX := WX + C0X;
        TY := WY + C0Y;
        TZ := TZ + C0Z;
        { 3) Head euler around FHeadCenter (X -> Y -> Z) - identical
          math to the outer cloud, applied to the placed + self-rotated
          point. }
        TX := TX - OX;
        TY := TY - OY;
        TZ := TZ - OZ;
        WX := TX;
        WY := TY * HCX - TZ * HSX;
        WZ := TY * HSX + TZ * HCX;
        TX := WX * HCY + WZ * HSY;
        TY := WY;
        TZ := -WX * HSY + WZ * HCY;
        WX := TX * HCZ - TY * HSZ;
        WY := TX * HSZ + TY * HCZ;
        P^.TX := WX + OX;
        P^.TY := WY + OY;
        P^.TZ := TZ + OZ;
      end;
    end;
    { Mesh++ attachment slices: the same stacked rotation as the core,
      per attachment - the piece's own euler (RotX/Y/Z) around its placed
      centre C0 = head centre + OffsetX/Y/Z, then the HEAD euler around
      FHeadCenter carries it rigidly with the skull. Runs for every
      attachment with an emitted slice, so turning the head swings the
      sunglasses / horns / earrings along with the face. The head trig
      (HC*) is already computed above; each attachment's own euler is
      hoisted once before its point loop. }
    for A := 0 to High(FAttachments) do
    begin
      if (FAttachments[A].Count <= 0) or (FAttachments[A].StartIdx < 0) or
         (FAttachments[A].StartIdx + FAttachments[A].Count > Integer(FParticleCount)) then
        Continue;
      RX := DegToRad(FAttachments[A].RotX);
      RY := DegToRad(FAttachments[A].RotY);
      RZ := DegToRad(FAttachments[A].RotZ);
      ACX := Cos(RX);
      ASX := Sin(RX);
      ACY := Cos(RY);
      ASY := Sin(RY);
      ACZ := Cos(RZ);
      ASZ := Sin(RZ);
      C0X := FHeadCenter.X + FAttachments[A].OffsetX;
      C0Y := FHeadCenter.Y + FAttachments[A].OffsetY;
      C0Z := FHeadCenter.Z + FAttachments[A].OffsetZ;
      for I := 0 to FAttachments[A].Count - 1 do
      begin
        if I > High(FAttachments[A].MeshResult.Points) then
          Break;
        J := FAttachments[A].StartIdx + I;
        P := @FParticleCPU[J * SSBO_PARTICLE_SIZE];
        { 1) Scaled source point, still relative to the attachment origin. }
        TX := FAttachments[A].MeshResult.Points[I].Position.X * FAttachments[A].Scale;
        TY := FAttachments[A].MeshResult.Points[I].Position.Y * FAttachments[A].Scale;
        TZ := FAttachments[A].MeshResult.Points[I].Position.Z * FAttachments[A].Scale;
        { 2) Attachment's own euler around C0 (X -> Y -> Z). }
        WX := TX;
        WY := TY * ACX - TZ * ASX;
        WZ := TY * ASX + TZ * ACX;
        TX := WX * ACY + WZ * ASY;
        TY := WY;
        TZ := -WX * ASY + WZ * ACY;
        WX := TX * ACZ - TY * ASZ;
        WY := TX * ASZ + TY * ACZ;
        TX := WX + C0X;
        TY := WY + C0Y;
        TZ := TZ + C0Z;
        { 3) Head euler around FHeadCenter (X -> Y -> Z) - identical math
          to the outer cloud and the core, applied to the placed +
          self-rotated point. }
        TX := TX - OX;
        TY := TY - OY;
        TZ := TZ - OZ;
        WX := TX;
        WY := TY * HCX - TZ * HSX;
        WZ := TY * HSX + TZ * HCX;
        TX := WX * HCY + WZ * HSY;
        TY := WY;
        TZ := -WX * HSY + WZ * HCY;
        WX := TX * HCZ - TY * HSZ;
        WY := TX * HSZ + TY * HCZ;
        P^.TX := WX + OX;
        P^.TY := WY + OY;
        P^.TZ := TZ + OZ;
      end;
    end;
  finally
    FDataLock.Leave;
  end;
  UploadSSBO;
end;

procedure TSkChaos.SetInnerCoreScale(const Value: Single);
begin
  if FInnerCoreScale <> Value then
  begin
    FInnerCoreScale := EnsureRange(Value, 0.10, 1.20);
    {   v0.7 - NEVER a rebuild: the placement formula only touches the
      custom core slice's TX/TY/TZ, so UpdateInnerCoreTargets rewrites
      them live under the data lock and flags the deferred upload -
      dragging the slider morphs the brain in place, no forming restart.
      It no-ops safely for every other configuration (procedural inner
      layer, no core at all, photo / depth-map sources): the procedural
      layer's 0.55 shrink lives in the shader and never read these
      knobs, so those cases simply store the value - the old
      RebuildTargetCloud fallback restarted the whole spawn animation
      for a purely visual no-op. }
    UpdateInnerCoreTargets;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetInnerCoreOffsetY(const Value: Single);
begin
  if FInnerCoreOffsetY <> Value then
  begin
    FInnerCoreOffsetY := EnsureRange(Value, -80.0, 80.0);
    { Same instant path as SetInnerCoreScale: rewrite the core slice's
      targets instead of rebuilding the cloud and restarting the forming
      animation. }
    UpdateInnerCoreTargets;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetInnerCoreOffsetX(const Value: Single);
begin
  if FInnerCoreOffsetX <> Value then
  begin
    FInnerCoreOffsetX := EnsureRange(Value, -80.0, 80.0);
    { X counterpart of the vertical offset: instant core-slice retarget
      along the horizontal axis, no cloud rebuild, no forming restart. }
    UpdateInnerCoreTargets;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetInnerCoreOffsetZ(const Value: Single);
begin
  if FInnerCoreOffsetZ <> Value then
  begin
    FInnerCoreOffsetZ := EnsureRange(Value, -80.0, 80.0);
    { Z counterpart of the vertical offset: instant core-slice retarget
      along the depth axis, no cloud rebuild, no forming restart. }
    UpdateInnerCoreTargets;
    NotifyActivity;
  end;
end;
{ Package D - rotation setters: clamp -180..+180 degrees, then retarget
  the live SSBO (UpdateRotatedTargets). No mesh reload, no forming
  animation restart - the spring physics eases the visible swing. }

procedure TSkChaos.SetHeadRotX(const Value: Single);
begin
  if FHeadRotX <> Value then
  begin
    FHeadRotX := EnsureRange(Value, -180.0, 180.0);
    UpdateRotatedTargets;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetHeadRotY(const Value: Single);
begin
  if FHeadRotY <> Value then
  begin
    FHeadRotY := EnsureRange(Value, -180.0, 180.0);
    UpdateRotatedTargets;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetHeadRotZ(const Value: Single);
begin
  if FHeadRotZ <> Value then
  begin
    FHeadRotZ := EnsureRange(Value, -180.0, 180.0);
    UpdateRotatedTargets;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetCoreRotX(const Value: Single);
begin
  if FCoreRotX <> Value then
  begin
    FCoreRotX := EnsureRange(Value, -180.0, 180.0);
    UpdateRotatedTargets;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetCoreRotY(const Value: Single);
begin
  if FCoreRotY <> Value then
  begin
    FCoreRotY := EnsureRange(Value, -180.0, 180.0);
    UpdateRotatedTargets;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetCoreRotZ(const Value: Single);
begin
  if FCoreRotZ <> Value then
  begin
    FCoreRotZ := EnsureRange(Value, -180.0, 180.0);
    UpdateRotatedTargets;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetInnerCoreBudget(const Value: Cardinal);
begin
  if FInnerCoreBudget <> Value then
  begin
    FInnerCoreBudget := Value;
    { The loader clips the stored core points at MaxParticles on load, so
      raising the budget needs a fresh parse of the same file; without a
      file (or when lowering) a plain rebuild re-samples the stored points. }
    if FInnerMeshFile <> '' then
      LoadInnerMeshFile(FInnerMeshFile)
    else if FGLReady and (FSourceType <> srcDepthMap) and (Length(FMeshResult.Points) > 0) then
    begin
      BuildMeshTargets(FMeshResult.Points);
      UploadSSBO;
    end;

    NotifyActivity;
  end;
end;

procedure TSkChaos.LoadInnerMeshFile(const AFileName: string);
var
  Opt: TMeshLoadOptions;
  NewResult: TMeshLoadResult;
  I: Integer;
begin
  Opt := TMeshLoadOptions.Default;
  Opt.TargetRadius := Min(Width, Height) * 0.45;
  Opt.MaxParticles := Integer(FInnerCoreBudget);
  { Parse into a temp first so a corrupt or empty file cannot leave the
new file gets a fresh all-default tint table (the previous
    GroupTag mapping is meaningless for it); a same-file retune keeps the
    overrides so lo    live inner layer half-swapped; the swap below is atomic. }
  NewResult := TYutaniMeshLoader.LoadFromFile(AFileName, Opt);
  { A genuinely be colours survive reloads. }
  if not SameText(AFileName, FInnerMeshFile) then
  begin
    SetLength(FInnerPartColors, Length(NewResult.MeshNames));
    for I := 0 to High(FInnerPartColors) do
      FInnerPartColors[I] := $00000000;
  end;
  FInnerMeshFile := AFileName;
  FInnerMeshResult := NewResult;
  { Only auto-enable InnerCore when the user explicitly picked a mesh
    interactively; during preset restore, the preset's own InnerCore flag
    wins so a saved "off" state stays off while keeping the mesh loaded. }
  if not FLoadingPreset then
    FInnerCore := True;
  if FGLReady and (FSourceType <> srcDepthMap) and (Length(FMeshResult.Points) > 0) then
  begin
    BuildMeshTargets(FMeshResult.Points);
    if (FHeadRotX <> 0) or (FHeadRotY <> 0) or (FHeadRotZ <> 0) or
       (FCoreRotX <> 0) or (FCoreRotY <> 0) or (FCoreRotZ <> 0) then
      UpdateRotatedTargets
    else
      UploadSSBO;
  end;
  NotifyActivity;


end;

procedure TSkChaos.ClearInnerMesh;
begin
  { Drop the custom core mesh and its tints so the inner layer falls back
    to the procedural inner head points while InnerCore stays on. }
  FInnerMeshFile := '';
  FInnerMeshResult.Points := nil;
  FInnerMeshResult.MorphTargets := nil;
  FInnerMeshResult.VertexFrames := nil;
  FInnerMeshResult.MeshNames := nil;
  FInnerPartColors := nil;
  RebuildTargetCloud;
  NotifyActivity;
end;

procedure TSkChaos.SetInnerPartColor(AIndex: Integer; AColor: TAlphaColor);
var
  I, J: Integer;
  Stored: Cardinal;
  P: ^TParticleCPU;
begin
  { FInnerPartColors is parallel to InnerMeshNames, so a valid index
    requires a loaded core mesh. }
  if (AIndex < 0) or (AIndex >= Length(FInnerPartColors)) then
    Exit;
  FInnerPartColors[AIndex] := AColor;
  { The core always carries the $FE marker; $00000000 ("default") maps back
    to the accent colour, matching the build path's fallback. }
  if Cardinal(AColor) = $00000000 then
    Stored := (Cardinal(FAccentColor) and $00FFFFFF) or $FE000000
  else
    Stored := (Cardinal(AColor) and $00FFFFFF) or $FE000000;
  { The custom core particles follow the outer cloud in the buffer, emitted
    in FInnerMeshResult.Points order: BuildMeshTargets records the exact
    slice (FInnerCoreStartIdx / FInnerCoreCount), so rewrite exactly that
    range via the markers - the old OuterCount estimate drifted whenever
    the outer budget clipped below the stored point count. }
  FDataLock.Enter;
  try
    if FInnerCoreCount > 0 then
      for I := FInnerCoreStartIdx to FInnerCoreStartIdx + FInnerCoreCount - 1 do
      begin
        J := I - FInnerCoreStartIdx;
        if FInnerMeshResult.Points[J].GroupTag = Cardinal(AIndex) then
        begin
          P := @FParticleCPU[I * SSBO_PARTICLE_SIZE];
          P^.Color := Stored;
        end;
      end;
  finally
    FDataLock.Leave;
  end;
  UploadSSBO;
  NotifyActivity;
end;

function TSkChaos.GetInnerPartColor(AIndex: Integer): TAlphaColor;
begin
  if (AIndex < 0) or (AIndex >= Length(FInnerPartColors)) then
    Exit($00000000);
  Result := FInnerPartColors[AIndex];
end;

{==============================================================================
  Mesh++ attachment system (multi-mesh head accessories)
==============================================================================}

function TSkChaos.AttachmentCount: Integer;
begin
  Result := Length(FAttachments);
end;

function TSkChaos.GetAttachment(AIndex: Integer): TChaosAttachmentMesh;
begin
  { Plain record copy - the caller sees a snapshot, never a live reference,
    so the panel can read one attachment's state without holding the data
    lock. Out-of-range indexes return the all-default record. }
  if (AIndex < 0) or (AIndex >= Length(FAttachments)) then
    Exit(Default(TChaosAttachmentMesh));
  Result := FAttachments[AIndex];
end;

function TSkChaos.AddAttachmentMesh(const AFileName: string): Integer;
var
  Opt: TMeshLoadOptions;
  Att: TChaosAttachmentMesh;
begin
  Result := -1;
  if (AFileName = '') or not FileExists(AFileName) then
    Exit;
  { Same loader + radius rule the outer mesh and the custom core use, so
    the attachment lands in the same control-sized world units and its
    default scale of 0.50 reads as "half the head's size". }
  Opt := TMeshLoadOptions.Default;
  Opt.TargetRadius := Min(Width, Height) * 0.45;
  Att := Default(TChaosAttachmentMesh);
  Att.Name := ChangeFileExt(ExtractFileName(AFileName), '');
  Att.FileName := AFileName;
  Att.Enabled := True;
  Att.Scale := 0.50;
  Att.OffsetX := 0.0;
  Att.OffsetY := 0.0;
  Att.OffsetZ := 0.0;
  Att.RotX := 0.0;
  Att.RotY := 0.0;
  Att.RotZ := 0.0;
  Att.Budget := ATTACHMENT_DEFAULT_BUDGET;
  Att.TintColor := $00000000;
  Opt.MaxParticles := Integer(Att.Budget);
  { A corrupt / unsupported file yields an empty point set (the loader
    degrades silently like for the outer mesh): the entry still lands in
    the list so the panel shows it and the user can remove it again. }
  Att.MeshResult := TYutaniMeshLoader.LoadFromFile(AFileName, Opt);
  Att.StartIdx := 0;
  Att.Count := 0;
  Result := Length(FAttachments);
  SetLength(FAttachments, Result + 1);
  FAttachments[Result] := Att;
  RebuildTargetCloud;
  NotifyActivity;
end;

procedure TSkChaos.RemoveAttachmentMesh(AIndex: Integer);
var
  I: Integer;
begin
  if (AIndex < 0) or (AIndex >= Length(FAttachments)) then
    Exit;
  { Compact the list; the next BuildMeshTargets re-records every slice's
    StartIdx / Count, so the following attachments shift cleanly. }
  for I := AIndex to High(FAttachments) - 1 do
    FAttachments[I] := FAttachments[I + 1];
  SetLength(FAttachments, Length(FAttachments) - 1);
  RebuildTargetCloud;
  NotifyActivity;
end;

procedure TSkChaos.ClearAttachments;
begin
  SetLength(FAttachments, 0);
  RebuildTargetCloud;
  NotifyActivity;
end;

procedure TSkChaos.SetAttachmentEnabled(AIndex: Integer; AEnabled: Boolean);
begin
  if (AIndex < 0) or (AIndex >= Length(FAttachments)) then
    Exit;
  if FAttachments[AIndex].Enabled = AEnabled then
    Exit;
  FAttachments[AIndex].Enabled := AEnabled;
  if FGLReady and (FSourceType <> srcDepthMap) and (Length(FMeshResult.Points) > 0) then
  begin
    BuildMeshTargets(FMeshResult.Points);
    UploadSSBO;
  end;
  NotifyActivity;
end;


procedure TSkChaos.SetAttachmentBudget(AIndex: Integer; ABudget: Cardinal);
var
  Opt: TMeshLoadOptions;
begin
  if (AIndex < 0) or (AIndex >= Length(FAttachments)) then
    Exit;
  if FAttachments[AIndex].Budget = ABudget then
    Exit;
  FAttachments[AIndex].Budget := ABudget;
  { The loader clips the stored points at MaxParticles on load, so
    raising the budget needs a fresh parse of the same file; lowering
    re-samples the stored points on the rebuild anyway. }
  if FAttachments[AIndex].FileName <> '' then
  begin
    Opt := TMeshLoadOptions.Default;
    Opt.TargetRadius := Min(Width, Height) * 0.45;
    Opt.MaxParticles := Integer(ABudget);
    FAttachments[AIndex].MeshResult := TYutaniMeshLoader.LoadFromFile(FAttachments[AIndex].FileName, Opt);
  end;
  if FGLReady and (FSourceType <> srcDepthMap) and (Length(FMeshResult.Points) > 0) then
  begin
    BuildMeshTargets(FMeshResult.Points);
    UploadSSBO;
  end;
  NotifyActivity;
end;


procedure TSkChaos.SetAttachmentTransform(AIndex: Integer; AScale, AOffsetX, AOffsetY, AOffsetZ, ARotX, ARotY, ARotZ: Single);
begin
  if (AIndex < 0) or (AIndex >= Length(FAttachments)) then
    Exit;
  FAttachments[AIndex].Scale := AScale;
  FAttachments[AIndex].OffsetX := AOffsetX;
  FAttachments[AIndex].OffsetY := AOffsetY;
  FAttachments[AIndex].OffsetZ := AOffsetZ;
  FAttachments[AIndex].RotX := EnsureRange(ARotX, -180.0, 180.0);
  FAttachments[AIndex].RotY := EnsureRange(ARotY, -180.0, 180.0);
  FAttachments[AIndex].RotZ := EnsureRange(ARotZ, -180.0, 180.0);
  { Instant SSBO retarget of exactly this attachment's slice - no cloud
    rebuild, no forming restart: the spring physics in the shader eases
    the piece into the new placement while the rest of the avatar keeps
    its pose. }
  UpdateAttachmentTargets(AIndex);
  NotifyActivity;
end;

procedure TSkChaos.SetAttachmentColor(AIndex: Integer; AColor: TAlphaColor);
var
  I, J: Integer;
  Stored: Cardinal;
  P: ^TParticleCPU;
begin
  if (AIndex < 0) or (AIndex >= Length(FAttachments)) then
    Exit;
  FAttachments[AIndex].TintColor := AColor;
  { Rewrite the slice's colours live, exactly like SetPartColor does for
    the outer parts: $00000000 means "default" and re-derives every
    particle's colour from the build path's fallback chain (the mesh's
    own sampled colour, else the accent colour), any other value carries
    the $FE alpha marker the holo shader detects. }
  FDataLock.Enter;
  try
    if (FAttachments[AIndex].Count > 0) and (FAttachments[AIndex].StartIdx >= 0) and
       (FAttachments[AIndex].StartIdx + FAttachments[AIndex].Count <= Length(FParticleCPU) div SSBO_PARTICLE_SIZE) then
      for I := 0 to FAttachments[AIndex].Count - 1 do
      begin
        if I > High(FAttachments[AIndex].MeshResult.Points) then
          Break;
        J := FAttachments[AIndex].StartIdx + I;
        if Cardinal(AColor) <> $00000000 then
          Stored := (Cardinal(AColor) and $00FFFFFF) or $FE000000
        else if FAttachments[AIndex].MeshResult.Points[I].Color <> $FFFFFFFF then
          Stored := FAttachments[AIndex].MeshResult.Points[I].Color
        else
          Stored := (Cardinal(FAccentColor) and $00FFFFFF) or $FE000000;
        P := @FParticleCPU[J * SSBO_PARTICLE_SIZE];
        P^.Color := Stored;
      end;
  finally
    FDataLock.Leave;
  end;
  UploadSSBO;
  NotifyActivity;
end;

procedure TSkChaos.UpdateAttachmentTargets(AIndex: Integer);
var
  I, J: Integer;
  P: ^TParticleCPU;
  RX, RY, RZ: Single;
  { Head euler trig (rotation around FHeadCenter). }
  HCX, HCY, HCZ, HSX, HSY, HSZ: Single;
  { The attachment's own euler trig around its placed centre. }
  ACX, ACY, ACZ, ASX, ASY, ASZ: Single;
  OX, OY, OZ, C0X, C0Y, C0Z: Single;
  TX, TY, TZ, WX, WY, WZ: Single;
begin
  { Instant retarget of ONE attachment's slice (SetAttachmentTransform's
    worker): rewrite the slice's TX/TY/TZ under the data lock, then flag
    the SSBO for the render thread's deferred upload. The chain matches
    BuildMeshTargets' emission exactly - scale, own euler around the
    placed centre, head euler around FHeadCenter - so the piece lands
    precisely where a fresh build would put it, just eased in by the
    spring physics. Guards: empty point set, no emitted slice (disabled /
    not built yet) or a stale marker out of the buffer range leave the
    cloud untouched; the regular rebuild paths still place the piece
    correctly in those cases. }
  if (AIndex < 0) or (AIndex >= Length(FAttachments)) then
    Exit;
  if FGLReady and FAttachments[AIndex].Enabled and (FAttachments[AIndex].Count <= 0) and
     (Length(FAttachments[AIndex].MeshResult.Points) > 0) and (Length(FMeshResult.Points) > 0) then
    BuildMeshTargets(FMeshResult.Points);
  if (Length(FAttachments[AIndex].MeshResult.Points) = 0) or (FAttachments[AIndex].Count <= 0) or (FAttachments[AIndex].StartIdx < 0) then
    Exit;

  if FAttachments[AIndex].StartIdx + FAttachments[AIndex].Count > Length(FParticleCPU) div SSBO_PARTICLE_SIZE then
    Exit;
  RX := DegToRad(FHeadRotX);
  RY := DegToRad(FHeadRotY);
  RZ := DegToRad(FHeadRotZ);
  HCX := Cos(RX);
  HSX := Sin(RX);
  HCY := Cos(RY);
  HSY := Sin(RY);
  HCZ := Cos(RZ);
  HSZ := Sin(RZ);
  RX := DegToRad(FAttachments[AIndex].RotX);
  RY := DegToRad(FAttachments[AIndex].RotY);
  RZ := DegToRad(FAttachments[AIndex].RotZ);
  ACX := Cos(RX);
  ASX := Sin(RX);
  ACY := Cos(RY);
  ASY := Sin(RY);
  ACZ := Cos(RZ);
  ASZ := Sin(RZ);
  OX := FHeadCenter.X;
  OY := FHeadCenter.Y;
  OZ := FHeadCenter.Z;
  C0X := OX + FAttachments[AIndex].OffsetX;
  C0Y := OY + FAttachments[AIndex].OffsetY;
  C0Z := OZ + FAttachments[AIndex].OffsetZ;
  FDataLock.Enter;
  try
    for I := 0 to FAttachments[AIndex].Count - 1 do
    begin
      if I > High(FAttachments[AIndex].MeshResult.Points) then
        Break;
      J := FAttachments[AIndex].StartIdx + I;
      P := @FParticleCPU[J * SSBO_PARTICLE_SIZE];
      { 1) Scaled source point, still relative to the attachment origin. }
      TX := FAttachments[AIndex].MeshResult.Points[I].Position.X * FAttachments[AIndex].Scale;
      TY := FAttachments[AIndex].MeshResult.Points[I].Position.Y * FAttachments[AIndex].Scale;
      TZ := FAttachments[AIndex].MeshResult.Points[I].Position.Z * FAttachments[AIndex].Scale;
      { 2) Attachment's own euler around C0 (X -> Y -> Z). }
      WX := TX;
      WY := TY * ACX - TZ * ASX;
      WZ := TY * ASX + TZ * ACX;
      TX := WX * ACY + WZ * ASY;
      TY := WY;
      TZ := -WX * ASY + WZ * ACY;
      WX := TX * ACZ - TY * ASZ;
      WY := TX * ASZ + TY * ACZ;
      TX := WX + C0X;
      TY := WY + C0Y;
      TZ := TZ + C0Z;
      { 3) Head euler around FHeadCenter (X -> Y -> Z) - identical math to
        the outer cloud's rotation pass, applied to the placed +
        self-rotated point. }
      TX := TX - OX;
      TY := TY - OY;
      TZ := TZ - OZ;
      WX := TX;
      WY := TY * HCX - TZ * HSX;
      WZ := TY * HSX + TZ * HCX;
      TX := WX * HCY + WZ * HSY;
      TY := WY;
      TZ := -WX * HSY + WZ * HCY;
      WX := TX * HCZ - TY * HSZ;
      WY := TX * HSZ + TY * HCZ;
      P^.TX := WX + OX;
      P^.TY := WY + OY;
      P^.TZ := TZ + OZ;
    end;
  finally
    FDataLock.Leave;
  end;
  UploadSSBO;
end;

{$IFDEF MSWINDOWS}
procedure TSkChaos.HighlightPoint(AX, AY: Single);
begin
  { Forward the screen point to the alive entity; RenderEffect updates and
    draws it on the render thread. The wake hook lets the full-desktop
    overlay host un-hide itself at once - its render loop sleeps at 120 ms
    while idle and would otherwise only notice the busy flag on its next
    wake-up. }
  if Assigned(FHighlighter) then
    FHighlighter.SendToPoint(PointF(AX, AY));
  if Assigned(FOnHighlighterWake) then
    FOnHighlighterWake(Self);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.HighlightRect(const ARect: TRectF);
begin
  { The entity flies to the rectangle and orbits its centre; the wake hook
    promotes the overlay host out of its idle sleep immediately. }
  if Assigned(FHighlighter) then
    FHighlighter.SendToRect(ARect);
  if Assigned(FOnHighlighterWake) then
    FOnHighlighterWake(Self);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.DismissHighlight;
begin
  { The exit animation walks the entity off-screen, so the overlay clears
    without a hard cut. }
  if Assigned(FHighlighter) then
    FHighlighter.ExitToVoid;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.HighlighterBusy: Boolean;
begin
  { Busy = anything left to animate: alive, approaching / orbiting, or
    still walking out (ssExiting keeps FActive True until ResetToIdle).
    An idle entity plus inactive mouse-follow lets the overlay skip its
    per-frame work completely. }
  Result := Assigned(FHighlighter) and (FHighlighter.Active or FHighlightFollowMouse);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SetHighlighterBounds(AWidth, AHeight: Single);
begin
  { The entity's wall / boundary model mirrors the caller's canvas - the
    full-desktop overlay - so walls repel at the screen edges and the exit
    animation aims off-screen, not off the small avatar rect. }
  if Assigned(FHighlighter) then
    FHighlighter.SetBounds(AWidth, AHeight);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.RenderHighlighterOverlay(const ACanvas: ISkCanvas; ADeltaTime: Single; AMouseX, AMouseY: Single; AHasMouse: Boolean);
var
  DirtyRect: TRect;
begin
  if not Assigned(FHighlighter) then
    Exit;
  { Tint from the live accent colour, then mouse-follow: the caller passes
    the cursor already converted into its own (overlay) frame; FollowPoint
    moves only the goal, so a per-frame retarget keeps the tail flowing
    instead of re-spawning. }
  FHighlighter.Color := FAccentColor;
  if FHighlightFollowMouse and AHasMouse then
  begin
    FHighlighter.UpdateMousePos(AMouseX, AMouseY);
    FHighlighter.FollowPoint(PointF(AMouseX, AMouseY));
  end;
  FHighlighter.Update(ADeltaTime, nil);
  { Clip the entity's draw to its dirty rect (current + previous frame
    footprint): Skia then rasterizes only that ~250x250 region of the
    fullscreen canvas instead of every pixel of the monitor, and the
    Save/Restore pair keeps the clip from leaking into the next frame. }
  DirtyRect := FHighlighter.GetDirtyRect;
  if not DirtyRect.IsEmpty then
  begin
    ACanvas.Save;
    ACanvas.ClipRect(TRectF.Create(DirtyRect));
    FHighlighter.Draw(ACanvas);
    ACanvas.Restore;
  end
  else
    FHighlighter.Draw(ACanvas);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.HighlighterDirtyRect: TRect;
begin
  { Straight pass-through: the rect is already in the host's buffer
    coordinates (SetHighlighterBounds mirrors the overlay canvas) and
    already clamped to the screen bounds. }
  if Assigned(FHighlighter) then
    Result := FHighlighter.GetDirtyRect
  else
    Result := TRect.Create(0, 0, 0, 0);
end;
{$ENDIF}

procedure TSkChaos.SetParticleBudget(const Value: Cardinal);
begin
  if FParticleBudget <> Value then
  begin
    FParticleBudget := Value;
    {$IFNDEF MSWINDOWS}
    { The mobile SSBO pool caps at MOBILE_PARTICLE_MAX - clamp so a UI
      slider can never request particles the pool cannot hold. }
    if FParticleBudget > Cardinal(MOBILE_PARTICLE_MAX) then
      FParticleBudget := MOBILE_PARTICLE_MAX;
    {$ENDIF}
    { Budget caps how many source points the loader samples; FMeshResult.Points
      is already clipped at the previous budget, so rebuild-from-points cannot
      raise the count above the old cap. Reload the current source file with the
      new budget so 250k+ actually takes effect; fall back to rebuild-from-points
      for hybrid / depth-map sources that have no single file to reload. }
    if (FSourceType = srcMesh) and (FCurrentMeshFile <> '') then
      LoadMeshFile(FCurrentMeshFile, Min(Width, Height) * 0.45, FStepFilter, FParticleBudget)
    {$IFDEF MSWINDOWS}
    else if (FSourceType = srcPhoto) and (FCurrentPhotoFile <> '') then
      LoadPhotoFile(FCurrentPhotoFile, Min(Width, Height) * 0.45, FStepFilter, FParticleBudget)
    {$ENDIF}
    else if FGLReady and (Length(FMeshResult.Points) > 0) then
    begin
      BuildMeshTargets(FMeshResult.Points);
      ReinitParticlesForForming;
      FState := csForming;
      FBuildScanY := FMinY;
      FDespawnScanY := FMinY;
      EnsureVisibleForSpawn;
    end;
    NotifyActivity;
  end;
end;

procedure TSkChaos.SetMouseFollow(const Value: Boolean);
begin
  if FMouseFollow <> Value then
  begin
    FMouseFollow := Value;
    if not FMouseFollow then
    begin
      {   v0.7 - handing the anchor to the wander state machine: start
        the first free-scanning phase FROM the current gaze position (no
        snap) and roll a fresh phase immediately; UpdateWanderGaze then
        eases FCursorLook toward whatever the roll picks. The old code
        zeroed the look target here, which parked the head dead-centre -
        the wander machine replaces that with living screen scanning. }
      FWanderTargetX := EnsureRange(FCursorLookX, -0.90, 0.90);
      FWanderTargetY := EnsureRange(FCursorLookY, -0.65, 0.65);
      FCursorLookX := FWanderTargetX;
      FCursorLookY := FWanderTargetY;
      FWanderModeTimer := 0;
    end;
    NotifyActivity;
  end;
end;

{$IFDEF MSWINDOWS}
procedure TSkChaos.SetStayOnTop(const Value: Boolean);
begin
  if FStayOnTop <> Value then
  begin
    FStayOnTop := Value;
    ApplyStayOnTop;
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SetClickThrough(const Value: Boolean);
begin
  if FClickThrough <> Value then
  begin
    FClickThrough := Value;
    ApplyClickThrough;
  end;
end;
{$ENDIF}

function TSkChaos.FindOwnerForm: TForm;
var
  Obj: TFMXObject;
begin
  Result := nil;
  Obj := Self.Parent;
  while Assigned(Obj) do
  begin
    if Obj is TForm then
      Exit(TForm(Obj));
    Obj := Obj.Parent;
  end;
end;
{ Monitor enumeration imports: EnumDisplayMonitors / GetMonitorInfoW
  live in Winapi.MultiMon, which the uses clause does not pull in. Same
  pattern as the GL entry points above - declared here, resolved by the
  Windows loader, no extra uses entry needed. SetWindowPos and its
  SWP_* flags come from Winapi.Windows (already in uses). }

{$IFDEF MSWINDOWS}
function EnumDisplayMonitors(hdc: hdc; lprcClip: PRect; lpfnEnum: TMonitorEnumProc; dwData: NativeInt): LongBool; stdcall; external user32 name 'EnumDisplayMonitors';
{$ENDIF}

{$IFDEF MSWINDOWS}
function GetMonitorInfoW(hMonitor: THandle; lpmi: PMonitorInfoEx): LongBool; stdcall; external user32 name 'GetMonitorInfoW';
{ Fills one TChaosDisplayInfo slot from the MONITORINFOEX the callback
  received. Keeps the physical rcMonitor bounds - the very coordinates
  SetWindowPos expects, so no logical / physical conversion (and no
  double-scaling on mixed-DPI desktops) ever happens between the
  enumeration and the move. }

{$IFDEF MSWINDOWS}
{$ENDIF}
procedure TSkChaos.AddDisplay(const AInfo: TMonitorInfoEx);
var
  N: Integer;
begin
  N := Length(FDisplays);
  SetLength(FDisplays, N + 1);
  FDisplays[N].Bounds := AInfo.rcMonitor;
  FDisplays[N].Primary := (AInfo.dwFlags and MONITORINFOF_PRIMARY) <> 0;
end;
{ EnumDisplayMonitors callback: appends every attached monitor to
  FDisplays via dwData = Self. The WinAPI contract guarantees the
  callback only runs while EnumDisplayMonitors itself is on the stack,
  so borrowing Self without locking is safe. BOOL/stdcall signature with
  PRect (NOT LPRECT - that type name is not FMX-safe in older Delphi
  versions) matches the WinAPI MONITORENUMPROC contract exactly. }
{$ENDIF}

{$IFDEF MSWINDOWS}
function ChaosEnumDisplaysProc(hMonitor: THandle; hdcMonitor: hdc; lprcMonitor: PRect; dwData: NativeInt): BOOL; stdcall;
var
  Info: TMonitorInfoEx;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.cbSize := SizeOf(Info);
  if GetMonitorInfoW(hMonitor, @Info) then
    TSkChaos(dwData).AddDisplay(Info);
  Result := True;
end;

{$IFDEF MSWINDOWS}
{$ENDIF}
procedure TSkChaos.RefreshDisplays;
begin
  { Re-read the WinAPI monitor list on every call: the panel rebuilds its
    menu right before opening it, so hot-plugged displays (beamer on,
    dock off) appear immediately and stale entries are gone. The
    standalone callback matches TMonitorEnumProc exactly, so it passes
    straight into the parameter - no procedural temp variable needed. }
  FDisplays := nil;
  EnumDisplayMonitors(0, nil, @ChaosEnumDisplaysProc, LPARAM(Self));
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.DisplayCount: Integer;
begin
  RefreshDisplays;
  Result := Length(FDisplays);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.DisplayInfo(AIndex: Integer): TChaosDisplayInfo;
begin
  RefreshDisplays;
  if (AIndex >= 0) and (AIndex < Length(FDisplays)) then
    Result := FDisplays[AIndex]
  else
  begin
    Result.Bounds := TRect.Empty;
    Result.Primary := False;
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
function TSkChaos.CurrentDisplayIndex: Integer;
var
  I: Integer;
  F: TForm;
  Wnd: HWND;
  WR: TRect;
  C: TPoint;
begin
  { Locate the monitor carrying the host window by its centre point -
    robust when a window straddles two monitors (the centre decides) and
    cheaper than MonitorFromPoint after RefreshDisplays already brought
    the full list in. }
  Result := -1;
  RefreshDisplays;
  if Length(FDisplays) = 0 then
    Exit;
  F := FindOwnerForm;
  if F = nil then
    Exit;
  { Physical centre via GetWindowRect: FDisplays carries physical pixel
    bounds while FMX's F.Left / F.Width are logical (scaled by the
    current monitor DPI), so mixing them would pick the wrong monitor on
    a mixed-DPI desktop. TRect.Contains expects a TPoint. }
  Wnd := WindowHandleToPlatform(F.Handle).Wnd;
  if not GetWindowRect(Wnd, WR) then
    Exit;
  C := Point((WR.Left + WR.Right) div 2, (WR.Top + WR.Bottom) div 2);
  for I := 0 to High(FDisplays) do
    if FDisplays[I].Bounds.Contains(C) then
      Exit(I);
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.SendToDisplay(AIndex: Integer);
var
  F: TForm;
  Wnd: HWND;
  R: TRect;
  FracX, FracY, NewX, NewY: Single;
begin
  RefreshDisplays;
  if (AIndex < 0) or (AIndex > High(FDisplays)) then
    Exit;
  F := FindOwnerForm;
  if F = nil then
    Exit;
  R := FDisplays[AIndex].Bounds;
  if R.IsEmpty then
    Exit;
  Wnd := WindowHandleToPlatform(F.Handle).Wnd;
  { Capture the avatar's position as fractions of the current client
    area BEFORE the move: fractions are scale-independent, so the anchor
    survives the per-monitor DPI change (a bottom-right avatar stays
    bottom-right, whatever scale the target monitor runs). }
  if F.ClientWidth > 0 then
    FracX := (Position.X + Width * 0.5) / F.ClientWidth
  else
    FracX := 1.0;
  if F.ClientHeight > 0 then
    FracY := (Position.Y + Height * 0.5) / F.ClientHeight
  else
    FracY := 1.0;
  { Per-monitor-DPI-safe order (e.g. laptop 125 % -> external 100 %):
    (1) the pure position move ships the window into the target monitor
        while its old size is still valid - Windows derives the
        WM_DPICHANGED suggested rectangle from real coordinates, so
        nothing is half-clipped at the old monitor's edge;
    (2) only then the exact target width / height follow, completing the
        exact fit onto the monitor's BoundsRect. SWP_NOZORDER keeps an
        active StayOnTop z-order untouched, SWP_NOACTIVATE leaves the
        focus with the panel the user clicked. Physical pixels flow
        untouched from MONITORINFO into SetWindowPos, so no scale factor
        is ever applied twice. }
  SetWindowPos(Wnd, 0, R.Left, R.Top, 0, 0, SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE);
  SetWindowPos(Wnd, 0, R.Left, R.Top, R.Width, R.Height, SWP_NOZORDER or SWP_NOACTIVATE);
  { SetWindowPos dispatches its WM_SIZE / WM_DPICHANGED synchronously,
    so the form metrics are already final here: re-anchor the avatar at
    the captured fractions of the new client area (bottom-right stays
    bottom-right) and clamp it fully inside, so a smaller target monitor
    can never park it half off-screen. }
  NewX := F.ClientWidth * FracX - Width * 0.5;
  NewY := F.ClientHeight * FracY - Height * 0.5;
  ClampIntoParent(NewX, NewY);
  Position.X := NewX;
  Position.Y := NewY;
  { The avatar control lives inside the now-moved host: re-measure its
    screen rect immediately so the very next render frame converts the
    cursor against the new origin (the per-Draw refresh would catch up a
    frame later at the latest). The touch reset itself runs on the
    render thread via FTouchResetPending: parking uMouseLocal outside
    until the next real cursor sample prevents any velocity spike across
    the jump, so the TouchEffects land exactly under the pointer on the
    new monitor. }
  RefreshScreenGeometry;
  TInterlocked.Exchange(FTouchResetPending, 1);
  { Short repaint of the FMX surface: Invalidate schedules a full scene
    redraw, whose Draw -> RefreshScreenGeometry pass sees the final
    DPI-adjusted form metrics. }
  F.Invalidate;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.ApplyStayOnTop;
var
  F: TForm;
begin
  F := FindOwnerForm;
  if Assigned(F) then
  begin
    if FStayOnTop then
      F.FormStyle := TFormStyle.StayOnTop
    else
      F.FormStyle := TFormStyle.Normal;
    { FormStyle change recreates the HWND, so re-apply click-through. }
    ApplyClickThrough;
  end;
end;
{$ENDIF}

{$IFDEF MSWINDOWS}
procedure TSkChaos.ApplyClickThrough;
var
  F: TForm;
  Wnd: HWND;
begin
  F := FindOwnerForm;
  if Assigned(F) then
  begin
    Wnd := WindowHandleToPlatform(F.Handle).Wnd;
    if FClickThrough then
      SetWindowLong(Wnd, GWL_EXSTYLE, GetWindowLong(Wnd, GWL_EXSTYLE) or WS_EX_TRANSPARENT)
    else
      SetWindowLong(Wnd, GWL_EXSTYLE, GetWindowLong(Wnd, GWL_EXSTYLE) and not WS_EX_TRANSPARENT);
  end;
end;
{$ENDIF}

procedure TSkChaos.SetDragMode(const Value: Boolean);
begin
  if FDragMode = Value then
    Exit;
  if Value then
  begin
    { Dragging needs real mouse input: drop click-through for the session
      and remember the previous state so disabling restores it. }
    FSavedClickThrough := FClickThrough;
    {$IFDEF MSWINDOWS}
    ClickThrough := False;
    {$ENDIF}
    HitTest := True;
  end
  else
  begin
    { Cancel an in-flight drag before giving the window back its
      pass-through behaviour (Windows-only property, the saved flag rides
      along on every platform). }
    FDragging := False;
    {$IFDEF MSWINDOWS}
    ClickThrough := FSavedClickThrough;
    {$ENDIF}
  end;
  FDragMode := Value;
end;

procedure TSkChaos.RefreshScreenGeometry;
var
  Origin: TPointF;
begin
  { UI thread only. LocalToScreen walks the FMX window hierarchy, which
    is safe here (Draw / ParentChanged / drag paths all run on the UI
  thread) but must never happen on the render thread. Falls back to the
  previous cache while the control has no root yet, so early frames
  render with stale-but-safe values instead of crashing. }
  if (Parent = nil) or (Root = nil) then
    Exit;
  Origin := LocalToScreen(PointF(0, 0));
  FScreenOrigin := Point(Trunc(Origin.X), Trunc(Origin.Y));
  FControlW := Width;
  FControlH := Height;
end;

procedure TSkChaos.Draw(const ACanvas: ISkCanvas; const ADest: TRectF; const AOpacity: Single);
begin
  { Draw runs on the UI thread with the FMX scene lock held: the perfect
    anchor to refresh the cached screen geometry once per presented frame
    so the render thread's pure-arithmetic cursor conversion stays exact
    through drags, form moves and avatar resizes. }
  RefreshScreenGeometry;
  inherited Draw(ACanvas, ADest, AOpacity);
end;

procedure TSkChaos.ParentChanged;
var
  X, Y: Single;
begin
  inherited;
  { A preset restored before this control joined its host form left the
    position pending: with the parent now in place, clamp the saved point
    into view and apply it, so a preset saved on a larger or shifted
    screen cannot park the avatar off-screen at startup. }
  if FHasPendingStartupPlacement and (Parent is TControl) then
  begin
    X := FPendingStartupPos.X;
    Y := FPendingStartupPos.Y;
    ClampIntoParent(X, Y);
    Position.X := X;
    Position.Y := Y;
    FHasPendingStartupPlacement := False;
  end;
  { New parent / host form: the cached screen origin belongs to the old
    window; re-measure immediately so the first rendered frame after the
    re-parent already converts cursor samples against the real position. }
  RefreshScreenGeometry;
end;

procedure TSkChaos.ClampIntoParent(var X, Y: Single);
var
  P: TControl;
begin
  { Keep the control fully inside the parent client area so a drag or a
    resize can never strand it half off-screen. }
  if Parent is TControl then
  begin
    P := TControl(Parent);
    X := EnsureRange(X, 0, Max(P.Width - Width, 0));
    Y := EnsureRange(Y, 0, Max(P.Height - Height, 0));
  end;
end;

procedure TSkChaos.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited MouseDown(Button, Shift, X, Y);
  {   v0.53 - publish the pointer sample (control-local) for the
    cross-platform touch force field / look-at: Windows supplements its
    GetCursorPos sampling, Android / Linux run purely on these samples. }
  PublishTouchSample(X, Y);
  { Grab anchor in parent coordinates: the cursor expressed as local point
    plus the control origin stays invariant while the control itself
    moves, so later deltas track the true cursor movement with no
    feedback loop. }
  if FDragMode and (Button = TMouseButton.mbLeft) then
  begin
    FDragging := True;
    FDragStartMouse := PointF(X + Position.X, Y + Position.Y);
    FDragStartPos := PointF(Position.X, Position.Y);
  end;
end;

procedure TSkChaos.MouseMove(Shift: TShiftState; X, Y: Single);
var
  NewX, NewY: Single;
begin
  inherited MouseMove(Shift, X, Y);
  {   v0.53 - same pointer sample publication on every move. }
  PublishTouchSample(X, Y);
  if FDragging then
  begin
    {   v0.53 - Shift-based instead of GetAsyncKeyState: works on touch
      (Windows AND Android / Linux) without any WinAPI dependency; the
      override only runs while a drag session is active. }
    if not (ssLeft in Shift) then
    begin
      FDragging := False;
      Exit;
    end;
    NewX := FDragStartPos.X + (X + Position.X - FDragStartMouse.X);
    NewY := FDragStartPos.Y + (Y + Position.Y - FDragStartMouse.Y);
    ClampIntoParent(NewX, NewY);
    Position.X := NewX;
    Position.Y := NewY;
    { The control just moved: refresh the cached screen origin now, not
      at the next Draw, so the render thread's cursor conversion matches
      the new placement within the same frame. }
    RefreshScreenGeometry;
  end;
end;

procedure TSkChaos.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited MouseUp(Button, Shift, X, Y);
  if FDragMode and (Button = TMouseButton.mbLeft) then
    FDragging := False;
end;

procedure TSkChaos.SetAvatarSize(AWidth: Single);
var
  W, H: Integer;
  NewX, NewY: Single;
  SavedWeights: TArray<Single>;
  SavedSequence: Integer;
begin
  W := Max(Round(AWidth), 32);
  {$IFDEF MSWINDOWS}
  H := Round(W * (CHAOS_HEIGHT / CHAOS_WIDTH));
  {$ELSE}
  if (Parent is TControl) and (TControl(Parent).Width > 0) and (TControl(Parent).Height > 0) then
    H := Max(Round(W * (TControl(Parent).Height / TControl(Parent).Width)), 32)
  else if (Width > 0) and (Height > 0) then
    H := Max(Round(W * (Height / Width)), 32)
  else
    H := Round(W * (CHAOS_HEIGHT / CHAOS_WIDTH));
  {$ENDIF}

if (W = Round(Width)) and (H = Round(Height)) and (W = FBufW) and (H = FBufH) then
  Exit;

  { Anchor the bottom edge and the horizontal centre so the avatar keeps
    standing on the same spot, then clamp so growing can never push it
    off the parent area. }
  if Align <> TAlignLayout.Client then
  begin
    { Anchor the bottom edge and the horizontal centre so the avatar keeps
      standing on the same spot, then clamp so growing can never push it
      off the parent area. }
    NewX := Position.X + (Width - W) * 0.5;
    NewY := Position.Y + (Height - H);
    Width := W;
    Height := H;
    ClampIntoParent(NewX, NewY);
    Position.X := NewX;
    Position.Y := NewY;
  end;
  { The control's screen rect changed with the resize: re-cache it right
    away so the render thread scales cursor samples against the new
    width instead of the stale one for a frame. }
  RefreshScreenGeometry;
  { Mesh sources re-fit the clouds to the new world size. A same-file
    reload keeps the per-part tints; morph weights and the playing vertex
    sequence are restored around it, and a custom core mesh re-loads with
    its own radius rule. Photo / depth sources simply stretch at the
    draw, their buffer keeps the default dims. }
  if (FSourceType = srcMesh) and (Length(FMeshResult.Points) > 0) and (FCurrentMeshFile <> '') then
  begin
    SavedWeights := Copy(FMorphWeights);
    SavedSequence := FActiveSequence;
    FPendingBufW := W;
    FPendingBufH := H;
    FBufResizePending := True;
    LoadMeshFile(FCurrentMeshFile, Min(W, H) * 0.45, FStepFilter, FParticleBudget);
    if Length(FMorphWeights) = Length(SavedWeights) then
      FMorphWeights := Copy(SavedWeights);
    FActiveSequence := SavedSequence;
    if FInnerCore and  (FInnerMeshFile <> '') and (Length(FInnerMeshResult.Points) > 0) then
      LoadInnerMeshFile(FInnerMeshFile);

    for var AttI := 0 to High(FAttachments) do
      if (FAttachments[AttI].FileName <> '') and FileExists(FAttachments[AttI].FileName) then
      begin
        var AttOpt := TMeshLoadOptions.Default;
        AttOpt.TargetRadius := Min(W, H) * 0.45;
        AttOpt.MaxParticles := Integer(FAttachments[AttI].Budget);
        FAttachments[AttI].MeshResult := TYutaniMeshLoader.LoadFromFile(FAttachments[AttI].FileName, AttOpt);
      end;
    if Length(FAttachments) > 0 then
      BuildMeshTargets(FMeshResult.Points);


    if (FHeadRotX <> 0) or (FHeadRotY <> 0) or (FHeadRotZ <> 0) or
       (FCoreRotX <> 0) or (FCoreRotY <> 0) or (FCoreRotZ <> 0) then
      UpdateRotatedTargets;
  end;
end;

function TSkChaos.GetPresetsFolder: string;
begin
  { One shared folder keeps the per-mesh automatic slots, user-named files
    and the startup index together next to the executable. }
  Result := TPath.Combine(ExtractFilePath(ParamStr(0)), 'presets');
end;

function TSkChaos.GetAutoPresetPath: string;
var
  Parent, Base: string;
begin
  if FCurrentMeshFile = '' then
    Exit('');
  { Parent folder + base name: many models ship generic file names
    (scene.glb / head.obj), so the immediate folder keeps their presets
    apart. Root-level files fall back to the plain base name. }
  Parent := ExtractFileName(ExcludeTrailingPathDelimiter(ExtractFilePath(FCurrentMeshFile)));
  Base := TPath.GetFileNameWithoutExtension(FCurrentMeshFile);
  if Parent <> '' then
    Base := Parent + '_' + Base;
  Result := TPath.Combine(GetPresetsFolder, Base + '.ini');
end;

function TSkChaos.MatchesEyePartName(const APartName: string): Boolean;
var
  Custom: string;
begin
  Custom := Trim(FCustomEyePartName);
  if (Custom = '') or (Custom = '(Auto)') or (APartName = '') then
    Exit(False);
  { Exact match first, then substring in either direction: the combo lists
    the loader's own mesh names, but a preset saved for a differently
    renamed export (Eyes vs. LeftEye_Mesh.001) should still resolve. }
  Result := SameText(APartName, Custom) or APartName.ToLower.Contains(Custom.ToLower) or Custom.ToLower.Contains(APartName.ToLower);
end;

function TSkChaos.GetLastPresetIndexPath: string;
begin
  Result := TPath.Combine(GetPresetsFolder, 'last.ini');
end;

procedure TSkChaos.UpdateLastPresetIndex(const AIniFile: string);
var
  Ini: TMemIniFile;
begin
  { Remembers the most recently saved or loaded preset so the next start
    continues that setup. ForceDirectories keeps the very first save
    working before any preset folder exists. }
  ForceDirectories(GetPresetsFolder);
  Ini := TMemIniFile.Create(GetLastPresetIndexPath);
  try
    Ini.WriteString('Startup', 'LastPreset', AIniFile);
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
end;

function TSkChaos.LoadLastStartupPreset: Boolean;
var
  Ini: TMemIniFile;
  Last: string;
begin
  { The index is written on every successful save / load; a missing or
    stale entry simply leaves the caller on its normal startup path. }
  Result := False;
  Ini := TMemIniFile.Create(GetLastPresetIndexPath);
  try
    Last := Ini.ReadString('Startup', 'LastPreset', '');
  finally
    Ini.Free;
  end;
  if (Last <> '') and FileExists(Last) then
    Result := LoadPresetFromFile(Last);
end;

function TSkChaos.IsPartAutoExcluded(const AName: string): Boolean;
var
  KW, LowName: string;
begin
  { Mirrors the loader's auto-exclude rule (keyword containment), used to
    materialize the automatic visibility state into a manual list. }
  LowName := AName.ToLower;
  for KW in TMeshLoadOptions.Default.ExcludeKeywords do
    if (KW <> '') and LowName.Contains(KW.ToLower) then
      Exit(True);
  Result := False;
end;

function TSkChaos.SetPartHidden(AIndex: Integer; AHidden: Boolean): Boolean;
var
  I: Integer;
  Name: string;
  NewList: TArray<string>;

  function InIncludeList(const AName: string): Boolean;
  var
    J: Integer;
  begin
    for J := 0 to High(FMeshIncludeNames) do
      if SameText(FMeshIncludeNames[J], AName) then
        Exit(True);
    Result := False;
  end;

begin
  Result := False;
  if (AIndex < 0) or (AIndex > High(FMeshResult.MeshNames)) then
    Exit;
  Name := FMeshResult.MeshNames[AIndex];
  if Length(FMeshIncludeNames) = 0 then
  begin
    { Automatic mode has no list to edit: materialize the currently
      visible parts (everything the exclude keywords keep) with this one
      part forced to its preset state, turning the setup into the
      equivalent manual list. An empty result means "nothing visible" and
      is turned into the match-nothing sentinel by the caller. }
    SetLength(NewList, 0);
    for I := 0 to High(FMeshResult.MeshNames) do
      if ((I = AIndex) and not AHidden) or ((I <> AIndex) and not IsPartAutoExcluded(FMeshResult.MeshNames[I])) then
      begin
        SetLength(NewList, Length(NewList) + 1);
        NewList[High(NewList)] := FMeshResult.MeshNames[I];
      end;
    FMeshIncludeNames := NewList;
    Exit(True);
  end;
  if AHidden then
  begin
    { Manual mode: drop the name when present. }
    if not InIncludeList(Name) then
      Exit(False);
    SetLength(NewList, 0);
    for I := 0 to High(FMeshIncludeNames) do
      if not SameText(FMeshIncludeNames[I], Name) then
      begin
        SetLength(NewList, Length(NewList) + 1);
        NewList[High(NewList)] := FMeshIncludeNames[I];
      end;
    FMeshIncludeNames := NewList;
    Exit(True);
  end;
  { Manual mode: append the name when missing. }
  if InIncludeList(Name) then
    Exit(False);
  NewList := Copy(FMeshIncludeNames);
  SetLength(NewList, Length(NewList) + 1);
  NewList[High(NewList)] := Name;
  FMeshIncludeNames := NewList;
  Result := True;
end;

procedure TSkChaos.SavePresetToFile(const AIniFile: string);
var
  Ini: TMemIniFile;
  I: Integer;
  Sec: string;
  HasPoints: TArray<Boolean>;

  procedure WriteColor(const ASec, AIdent: string; AColor: TAlphaColor);
  begin
    { Hex $AARRGGBB: readable in any editor and locale-independent. }
    Ini.WriteString(ASec, AIdent, '$' + IntToHex(AColor, 8));
  end;

begin
  if AIniFile = '' then
    Exit;
  if ExtractFilePath(AIniFile) <> '' then
    ForceDirectories(ExtractFilePath(AIniFile));
  Ini := TMemIniFile.Create(AIniFile);
  try
    Ini.WriteString('Mesh', 'MeshFile', FCurrentMeshFile);
    Ini.WriteString('Mesh', 'InnerMeshFile', FInnerMeshFile);
    Ini.WriteBool('Mesh', 'InnerCore', FInnerCore);
    Ini.WriteFloat('Mesh', 'InnerCoreScale', FInnerCoreScale);
    Ini.WriteFloat('Mesh', 'InnerCoreOffsetY', FInnerCoreOffsetY);
    Ini.WriteFloat('Mesh', 'InnerCoreOffsetX', FInnerCoreOffsetX);
    Ini.WriteFloat('Mesh', 'InnerCoreOffsetZ', FInnerCoreOffsetZ);
    Ini.WriteInteger('Mesh', 'InnerCoreBudget', Integer(FInnerCoreBudget));
    Ini.WriteInteger('Mesh', 'ParticleBudget', Integer(FParticleBudget));
    Ini.WriteString('Mesh', 'CustomEyePartName', FCustomEyePartName);
    { Package D - per-mesh euler rotation in degrees; presets round-trip
      the straightening a user applied to a pre-rotated Sketchfab model. }
    Ini.WriteFloat('Mesh', 'HeadRotX', FHeadRotX);
    Ini.WriteFloat('Mesh', 'HeadRotY', FHeadRotY);
    Ini.WriteFloat('Mesh', 'HeadRotZ', FHeadRotZ);
    Ini.WriteFloat('Mesh', 'CoreRotX', FCoreRotX);
    Ini.WriteFloat('Mesh', 'CoreRotY', FCoreRotY);
    Ini.WriteFloat('Mesh', 'CoreRotZ', FCoreRotZ);
    { Mesh++ attachments: the count under [Attachments] plus one section
      per entry. FileName re-loads through the mesh loader on restore,
      every placement / tint / budget knob round-trips so a fully tuned
      accessory set survives preset switches. }
    Ini.WriteInteger('Attachments', 'Count', Length(FAttachments));
    for I := 0 to High(FAttachments) do
    begin
      Sec := 'Attachment_' + IntToStr(I);
      Ini.WriteString(Sec, 'FileName', FAttachments[I].FileName);
      Ini.WriteString(Sec, 'Name', FAttachments[I].Name);
      Ini.WriteBool(Sec, 'Enabled', FAttachments[I].Enabled);
      Ini.WriteFloat(Sec, 'Scale', FAttachments[I].Scale);
      Ini.WriteFloat(Sec, 'OffsetX', FAttachments[I].OffsetX);
      Ini.WriteFloat(Sec, 'OffsetY', FAttachments[I].OffsetY);
      Ini.WriteFloat(Sec, 'OffsetZ', FAttachments[I].OffsetZ);
      Ini.WriteFloat(Sec, 'RotX', FAttachments[I].RotX);
      Ini.WriteFloat(Sec, 'RotY', FAttachments[I].RotY);
      Ini.WriteFloat(Sec, 'RotZ', FAttachments[I].RotZ);
      Ini.WriteInteger(Sec, 'Budget', Integer(FAttachments[I].Budget));
      WriteColor(Sec, 'TintColor', FAttachments[I].TintColor);
    end;

    Ini.WriteInteger('Style', 'HoloStyle', Ord(FHoloStyle));
    WriteColor('Style', 'FaceColor', FFaceColor);
    WriteColor('Style', 'AccentColor', FAccentColor);
    Ini.WriteFloat('Style', 'GlowIntensity', FGlowIntensity);
    Ini.WriteFloat('Style', 'ParticleSize', FParticleSize);
    Ini.WriteFloat('Style', 'Softness', FSoftness);
    Ini.WriteFloat('Style', 'RimPower', FRimPower);
    { RimLightStrength / HoloAlpha / JitterAmount join the round-trip: they
      are live panel knobs (rim light, holo alpha, jitter amount trackbars)
      that previously reset to their constructor defaults on every preset
      reload, silently drifting the saved look away from what the user had
      tuned. }
    Ini.WriteFloat('Style', 'RimLightStrength', FRimLightStrength);
    Ini.WriteFloat('Style', 'HoloAlpha', FHoloAlpha);
    Ini.WriteFloat('Style', 'JitterAmount', FJitterAmount);
    { Eye brightness round-trips with the other Style knobs so a tuned
      glow level survives preset reloads. }
    Ini.WriteFloat('Style', 'EyeBrightness', FEyeBrightness);
    { Per-style eye size / alpha round-trip beside their EyeStyle /
      EyeFrontRatio siblings. }
    Ini.WriteFloat('Style', 'EyeSize', FEyeSize);
    Ini.WriteFloat('Style', 'EyeAlpha', FEyeAlpha);
    { Independent eye look and visible eye share round-trip the same way,
      so a preset restores the eye treatment exactly as saved. }
    Ini.WriteInteger('Style', 'EyeStyle', FEyeStyle);
    Ini.WriteFloat('Style', 'EyeFrontRatio', FEyeFrontRatio);
    Ini.WriteFloat('Style', 'InnerGlow', FInnerGlow);
    Ini.WriteFloat('Style', 'InnerParticleSize', FInnerParticleSize);
    Ini.WriteFloat('Style', 'InnerSoftness', FInnerSoftness);
    Ini.WriteFloat('Style', 'InnerRimPower', FInnerRimPower);
    { Per-style appearance presets: the active style's in-memory slot
      mirrors the live look just written, then all eight slots round-trip
      so every style keeps its own tuned look with this head. }
    SaveStylePresetSlot(Ord(FHoloStyle));
    for I := 0 to 7 do
      WriteStylePresetSection(Ini, I);

    Ini.WriteFloat('Animation', 'BlinkDuration', FBlinkDuration);
    Ini.WriteFloat('Animation', 'NeckPivotRatio', FNeckPivotRatio);

    { Behavior toggles under [Face], matching the panel's BEHAVIOR group.
      TouchEffectsEnabled is the renamed MouseForceField key; old presets
      carrying the legacy key are read back as the enable flag, new
      presets write both so any older build still round-trips. }
    Ini.WriteBool('Face', 'TouchEffectsEnabled', FTouchEffectsEnabled);
    Ini.WriteBool('Face', 'MouseForceField', FTouchEffectsEnabled);
    Ini.WriteInteger('Face', 'TouchEffectStyle', Ord(FTouchEffectStyle));
    WriteColor('Face', 'TouchEffectColor', FTouchEffectColor);
    Ini.WriteBool('Face', 'IdleLifeMotion', FIdleLifeMotion);
    Ini.WriteBool('Face', 'NaturalBlinking', FAutoBlink);

    Ini.WriteFloat('Overlay', 'PosX', Position.X);
    Ini.WriteFloat('Overlay', 'PosY', Position.Y);
    Ini.WriteFloat('Overlay', 'AvatarWidth', Width);
    Ini.WriteBool('Overlay', 'DragMode', FDragMode);
    Ini.WriteBool('Overlay', 'AutoDimOnHover', FAutoDimOnHover);

    Ini.WriteBool('Performance', 'AdaptiveFPS', AdaptiveFPS);
    Ini.WriteInteger('Performance', 'ActiveTargetFPS', ActiveTargetFPS);
    Ini.WriteInteger('Performance', 'IdleTargetFPS', IdleTargetFPS);
    Ini.WriteFloat('Performance', 'IdleTimeoutSec', IdleTimeoutSec);

    {   - lip-slit forcefield tuning pair in its own [Face] section:
      impulse strength + slit width, per-preset like SpeechYOffset. }
    Ini.WriteFloat('Face', 'MouthForce', FMouthForce);
    Ini.WriteFloat('Face', 'MouthWidth', FMouthWidth);
    { Speech forcefield mouth height: head-local Y, tuned per model, under
      [Face] with the rest of the mouth tuning. Head presets carry no AI /
      voice / wake-word state - those live exclusively in ai.ini. }
    Ini.WriteFloat('Face', 'SpeechYOffset', FSpeechYOffset);

    { One scan over the live point set: a part is visible iff the loader
      kept at least one of its points, which holds for both the automatic
      and the manual include modes without guessing at keywords. }
    SetLength(HasPoints, Length(FPartColors));
    for I := 0 to High(FMeshResult.Points) do
      if FMeshResult.Points[I].GroupTag < Cardinal(Length(HasPoints)) then
        HasPoints[FMeshResult.Points[I].GroupTag] := True;
    for I := 0 to High(FPartColors) do
    begin
      WriteColor('OuterParts', 'Color_' + IntToStr(I), FPartColors[I]);
      Ini.WriteBool('OuterParts', 'Hidden_' + IntToStr(I), not HasPoints[I]);
    end;
    for I := 0 to High(FInnerPartColors) do
      WriteColor('InnerParts', 'Color_' + IntToStr(I), FInnerPartColors[I]);

    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
  { A successful save becomes the setup the next start restores. }
  UpdateLastPresetIndex(AIniFile);
end;

function TSkChaos.LoadPresetFromFile(const AIniFile: string): Boolean;
var
  Ini: TMemIniFile;
  MeshFile, InnerFile: string;
  Sec, AttFile: string;
  I, AttCount, LoadedAtts: Integer;
  X, Y, W: Single;
  VisibilityChanged, MeshSwitched: Boolean;
  HadAttachments: Boolean;
  Att: TChaosAttachmentMesh;
  Opt: TMeshLoadOptions;
begin
  Result := False;
  if not FileExists(AIniFile) then
    Exit;
  Ini := TMemIniFile.Create(AIniFile);
  try
    Result := True;
    { The whole application runs under the recursion guard: any mesh load
      below (mesh switch, visibility reload, resize) must not fire the
      automatic per-mesh preset load and re-enter this routine. }
    FLoadingPreset := True;
    try
      MeshFile := Ini.ReadString('Mesh', 'MeshFile', FCurrentMeshFile);
      InnerFile := Ini.ReadString('Mesh', 'InnerMeshFile', FInnerMeshFile);

      { Budgets drive what the loaders parse, so they go in as plain
        fields first; their setters would reload the old source with the
        old budget before this preset's mesh is even loaded. The custom
        eye part also lands before any mesh (re)load: its KeepName must
        already be in place so the loader keeps the eyeball part alive. }
      FInnerCoreBudget := Cardinal(Ini.ReadInteger('Mesh', 'InnerCoreBudget', Integer(FInnerCoreBudget)));
      FParticleBudget := Cardinal(Ini.ReadInteger('Mesh', 'ParticleBudget', Integer(FParticleBudget)));
      FCustomEyePartName := Ini.ReadString('Mesh', 'CustomEyePartName', FCustomEyePartName);

      { Per-part visibility feeds the include list the mesh loader
        consumes, so apply the hidden flags before any (re)parse. }
      VisibilityChanged := False;
      for I := 0 to High(FMeshResult.MeshNames) do
        if Ini.ValueExists('OuterParts', 'Hidden_' + IntToStr(I)) and SetPartHidden(I, Ini.ReadBool('OuterParts', 'Hidden_' + IntToStr(I), False)) then
          VisibilityChanged := True;
      if VisibilityChanged and (Length(FMeshIncludeNames) = 0) then
        { Every part hidden: keep the "match nothing" sentinel instead of
          the empty list, which the loader reads as automatic mode. }
        FMeshIncludeNames := ['__NONE__'];

      { A different mesh file loads with the preset's filter already in
        place, so the parts visibility applies at parse time; a same-mesh
        visibility change needs one reload to take effect. }
      MeshSwitched := (MeshFile <> '') and not SameText(MeshFile, FCurrentMeshFile) and FileExists(MeshFile);
      if MeshSwitched then
        LoadMeshFile(MeshFile, Min(Width, Height) * 0.45, FStepFilter, FParticleBudget)
      else if VisibilityChanged and (FSourceType = srcMesh) and (FCurrentMeshFile <> '') then
        ReloadCurrentSource;

      { Inner layer: scale / offset first so the first rebuild after the
        inner load already uses them; a custom core mesh file wins over
        the procedural-core toggle. }
      InnerCoreScale := Ini.ReadFloat('Mesh', 'InnerCoreScale', FInnerCoreScale);
      InnerCoreOffsetY := Ini.ReadFloat('Mesh', 'InnerCoreOffsetY', FInnerCoreOffsetY);
      { 3-axis placement: the X / Z keys default to the live value (0.0)
        so presets written before the third axis existed keep their
        horizontal / depth centring. }
      InnerCoreOffsetX := Ini.ReadFloat('Mesh', 'InnerCoreOffsetX', FInnerCoreOffsetX);
      InnerCoreOffsetZ := Ini.ReadFloat('Mesh', 'InnerCoreOffsetZ', FInnerCoreOffsetZ);
      if (InnerFile <> '') and FileExists(InnerFile) then
        LoadInnerMeshFile(InnerFile)
      else
        InnerCore := Ini.ReadBool('Mesh', 'InnerCore', FInnerCore);

      { Package D - per-mesh euler rotation (degrees): read AFTER the mesh
        / core loads above so the loaded cloud exists to retarget; the
        setters clamp to -180..+180 and retarget the live SSBO through
        UpdateRotatedTargets (no reload, no forming restart). Missing keys
        in old presets keep the live (default 0) value. }
      HeadRotX := Ini.ReadFloat('Mesh', 'HeadRotX', FHeadRotX);
      HeadRotY := Ini.ReadFloat('Mesh', 'HeadRotY', FHeadRotY);
      HeadRotZ := Ini.ReadFloat('Mesh', 'HeadRotZ', FHeadRotZ);
      CoreRotX := Ini.ReadFloat('Mesh', 'CoreRotX', FCoreRotX);
      CoreRotY := Ini.ReadFloat('Mesh', 'CoreRotY', FCoreRotY);
      CoreRotZ := Ini.ReadFloat('Mesh', 'CoreRotZ', FCoreRotZ);

      { Mesh++ attachments: the [Attachments] count defines the list, then
        every [Attachment_i] with an existing FileName reloads through the
        mesh loader (same radius rule + stored budget) and restores its
        full transform / tint / enabled state. Missing keys keep the
        built-in defaults, sections whose file vanished are dropped, and
        the cloud rebuilds ONCE afterwards (not per attachment) so the
        forming animation restarts a single time. During the startup
        restore the rebuild no-ops (no GL context yet) - the render
        thread's first frame builds the whole cloud including the
        attachments. }
      HadAttachments := Length(FAttachments) > 0;
      SetLength(FAttachments, 0);
      AttCount := Ini.ReadInteger('Attachments', 'Count', 0);
      LoadedAtts := 0;
      if AttCount > 0 then
      begin
        SetLength(FAttachments, AttCount);
        for I := 0 to AttCount - 1 do
        begin
          Sec := 'Attachment_' + IntToStr(I);
          AttFile := Ini.ReadString(Sec, 'FileName', '');
          if (AttFile = '') or not FileExists(AttFile) then
            Continue;
          Att := Default(TChaosAttachmentMesh);
          Att.Name := Ini.ReadString(Sec, 'Name', ChangeFileExt(ExtractFileName(AttFile), ''));
          Att.FileName := AttFile;
          Att.Enabled := Ini.ReadBool(Sec, 'Enabled', True);
          Att.Scale := Ini.ReadFloat(Sec, 'Scale', 0.50);
          Att.OffsetX := Ini.ReadFloat(Sec, 'OffsetX', 0.0);
          Att.OffsetY := Ini.ReadFloat(Sec, 'OffsetY', 0.0);
          Att.OffsetZ := Ini.ReadFloat(Sec, 'OffsetZ', 0.0);
          Att.RotX := Ini.ReadFloat(Sec, 'RotX', 0.0);
          Att.RotY := Ini.ReadFloat(Sec, 'RotY', 0.0);
          Att.RotZ := Ini.ReadFloat(Sec, 'RotZ', 0.0);
          Att.Budget := Cardinal(Ini.ReadInteger(Sec, 'Budget', ATTACHMENT_DEFAULT_BUDGET));
          Att.TintColor := TAlphaColor(StrToIntDef(Ini.ReadString(Sec, 'TintColor', '$00000000'), 0));
          Opt := TMeshLoadOptions.Default;
          Opt.TargetRadius := Min(Width, Height) * 0.45;
          Opt.MaxParticles := Integer(Att.Budget);
          Att.MeshResult := TYutaniMeshLoader.LoadFromFile(AttFile, Opt);
          Att.StartIdx := 0;
          Att.Count := 0;
          FAttachments[LoadedAtts] := Att;
          Inc(LoadedAtts);
        end;
        { Trim the slots a vanished file left behind so AttachmentCount
          and the panel list stay in sync with what actually loaded. }
        SetLength(FAttachments, LoadedAtts);
      end;
      if (LoadedAtts > 0) or HadAttachments then
        RebuildTargetCloud;

      { Per-style appearance slots: each style keeps its own tuned look in
        [StylePreset_0]..[StylePreset_7]; a section missing from an older
        head file falls back to the built-in defaults. }
      for I := 0 to 7 do
        ReadStylePresetSection(Ini, I);

      { Style: enum index, hex colours, then the tuning floats. }
      I := Ini.ReadInteger('Style', 'HoloStyle', Ord(FHoloStyle));
      if (I >= Ord(Low(THoloStyle))) and (I <= Ord(High(THoloStyle))) then
        HoloStyle := THoloStyle(I);
      FaceColor := TAlphaColor(StrToIntDef(Ini.ReadString('Style', 'FaceColor', '$' + IntToHex(FFaceColor, 8)), Integer(FFaceColor)));
      AccentColor := TAlphaColor(StrToIntDef(Ini.ReadString('Style', 'AccentColor', '$' + IntToHex(FAccentColor, 8)), Integer(FAccentColor)));
      GlowIntensity := Ini.ReadFloat('Style', 'GlowIntensity', FGlowIntensity);
      ParticleSize := Ini.ReadFloat('Style', 'ParticleSize', FParticleSize);
      Softness := Ini.ReadFloat('Style', 'Softness', FSoftness);
      RimPower := Ini.ReadFloat('Style', 'RimPower', FRimPower);
      { Counterparts of the three keys added to SavePresetToFile; missing
        keys in old presets keep the live (default) value. }
      RimLightStrength := Ini.ReadFloat('Style', 'RimLightStrength', FRimLightStrength);
      HoloAlpha := Ini.ReadFloat('Style', 'HoloAlpha', FHoloAlpha);
      JitterAmount := Ini.ReadFloat('Style', 'JitterAmount', FJitterAmount);
      { Eye brightness: missing key in old presets keeps the live (default
        1.0) value, like the three knobs above. }
      EyeBrightness := Ini.ReadFloat('Style', 'EyeBrightness', FEyeBrightness);
      { Per-style eye size / alpha: missing keys keep the live values
        (1.0 / 1.0); the setters clamp both ranges. }
      EyeSize := Ini.ReadFloat('Style', 'EyeSize', FEyeSize);
      EyeAlpha := Ini.ReadFloat('Style', 'EyeAlpha', FEyeAlpha);
      { Independent eye look / visible eye share: missing keys in old
        presets keep the live values (0 = follow head style, 1.0 = full
        eye sphere). The property setters clamp both ranges. }
      EyeStyle := Ini.ReadInteger('Style', 'EyeStyle', FEyeStyle);
      EyeFrontRatio := Ini.ReadFloat('Style', 'EyeFrontRatio', FEyeFrontRatio);
      InnerGlow := Ini.ReadFloat('Style', 'InnerGlow', FInnerGlow);
      InnerParticleSize := Ini.ReadFloat('Style', 'InnerParticleSize', FInnerParticleSize);
      InnerSoftness := Ini.ReadFloat('Style', 'InnerSoftness', FInnerSoftness);
      InnerRimPower := Ini.ReadFloat('Style', 'InnerRimPower', FInnerRimPower);
      { The applied [Style] values are the active style's live look: keep
        the in-memory slot consistent so the next style switch round-trips
        them. }
      SaveStylePresetSlot(Ord(FHoloStyle));

      { Animation pacing. NeckPivotRatio routes through its property so
        FPivotY is recomputed from the loaded mesh's Y range immediately.
        Old presets carrying the removed BlinkInterval key are silently
        ignored - the natural re-roll owns the pause rhythm. }
      BlinkDuration := Ini.ReadFloat('Animation', 'BlinkDuration', FBlinkDuration);
      NeckPivotRatio := Ini.ReadFloat('Animation', 'NeckPivotRatio', FNeckPivotRatio);

      { Behavior toggles ([Face] section); the checkbox panel and the
        tray menu pick these up via SyncControlsFromChaos after load.
        TouchEffectsEnabled reads the legacy MouseForceField key when the
        new one is absent so old presets keep working. }
      TouchEffectsEnabled := Ini.ReadBool('Face', 'TouchEffectsEnabled', Ini.ReadBool('Face', 'MouseForceField', FTouchEffectsEnabled));
      I := Ini.ReadInteger('Face', 'TouchEffectStyle', Ord(FTouchEffectStyle));
      if (I >= Ord(Low(TChaosTouchEffectStyle))) and (I <= Ord(High(TChaosTouchEffectStyle))) then
        TouchEffectStyle := TChaosTouchEffectStyle(I);
      TouchEffectColor := TAlphaColor(StrToIntDef(Ini.ReadString('Face', 'TouchEffectColor', '$' + IntToHex(FTouchEffectColor, 8)), Integer(FTouchEffectColor)));
      IdleLifeMotion := Ini.ReadBool('Face', 'IdleLifeMotion', FIdleLifeMotion);
      NaturalBlinking := Ini.ReadBool('Face', 'NaturalBlinking', FAutoBlink);

      { Per-part tints. Both setters guard the index range, so a preset
        written for a different mesh applies only the overlapping parts. }
      for I := 0 to High(FPartColors) do
        if Ini.ValueExists('OuterParts', 'Color_' + IntToStr(I)) then
          SetPartColor(I, TAlphaColor(StrToIntDef(Ini.ReadString('OuterParts', 'Color_' + IntToStr(I), '$00000000'), 0)));
      for I := 0 to High(FInnerPartColors) do
        if Ini.ValueExists('InnerParts', 'Color_' + IntToStr(I)) then
          SetInnerPartColor(I, TAlphaColor(StrToIntDef(Ini.ReadString('InnerParts', 'Color_' + IntToStr(I), '$00000000'), 0)));

      { Overlay placement: size first (it re-fits the mesh clouds), then
        the saved position clamped back into the parent. }
      W := Ini.ReadFloat('Overlay', 'AvatarWidth', Width);
      if W >= 32 then
        SetAvatarSize(W);
      X := Ini.ReadFloat('Overlay', 'PosX', Position.X);
      Y := Ini.ReadFloat('Overlay', 'PosY', Position.Y);
      { Drag mode belongs to the placement: its only toggle lives in the
        controls panel, so the preset keeps the choice alive across
        sessions. The setter also swaps click-through, and skips the
        window-style call until a host form exists, which keeps it safe
        during startup restore. }
      DragMode := Ini.ReadBool('Overlay', 'DragMode', FDragMode);

      AutoDimOnHover := Ini.ReadBool('Overlay', 'AutoDimOnHover', FAutoDimOnHover);

      { Performance tiers: adaptive pacing and the active / idle FPS pair
        with the idle timeout, so a tuned preset reproduces its frame
        pacing exactly on the next start. }
      AdaptiveFPS := Ini.ReadBool('Performance', 'AdaptiveFPS', AdaptiveFPS);
      ActiveTargetFPS := Ini.ReadInteger('Performance', 'ActiveTargetFPS', ActiveTargetFPS);
      IdleTargetFPS := Ini.ReadInteger('Performance', 'IdleTargetFPS', IdleTargetFPS);
      IdleTimeoutSec := Ini.ReadFloat('Performance', 'IdleTimeoutSec', IdleTimeoutSec);

      {   - lip-slit forcefield tuning pair ([Face] section): missing
        keys in old presets keep the live defaults (0.45 / 0.24); the
        setters clamp to the property ranges while loading. }
      MouthForce := Ini.ReadFloat('Face', 'MouthForce', FMouthForce);
      MouthWidth := Ini.ReadFloat('Face', 'MouthWidth', FMouthWidth);
      { Speech forcefield mouth height: read from [Face] with the rest of
        the mouth tuning; older presets that stored it under [AI] fall
        back to the legacy key, and a key missing everywhere keeps the
        live value. Head presets carry no AI / voice / wake-word state -
        those live exclusively in ai.ini, so switching heads never
        touches them. }
      if Ini.ValueExists('Face', 'SpeechYOffset') then
        SpeechYOffset := Ini.ReadFloat('Face', 'SpeechYOffset', FSpeechYOffset)
      else if Ini.ValueExists('AI', 'SpeechYOffset') then
        SpeechYOffset := Ini.ReadFloat('AI', 'SpeechYOffset', FSpeechYOffset);

      if Parent is TControl then
        ClampIntoParent(X, Y)
      else
      begin
        { Startup restore runs inside the constructor, before the host
          form assigns Parent, so no bounds exist to clamp against: keep
          the raw point pending and re-apply it from ParentChanged. }
        FPendingStartupPos := PointF(X, Y);
        FHasPendingStartupPlacement := True;
      end;
      Position.X := X;
      Position.Y := Y;
    finally
      FLoadingPreset := False;
    end;
  finally
    Ini.Free;
  end;
  { A successfully applied preset becomes the session the next start
    restores. }
  if Result then
  begin
    UpdateLastPresetIndex(AIniFile);
    { An open panel / sidebar mirrors the (possibly) switched style and
      the active style's restored look. }
    if Assigned(FOnHoloStyleChanged) then
      FOnHoloStyleChanged(Self);
  end;
  NotifyActivity;
end;

procedure TSkChaos.SaveCurrentMeshPreset;
begin
  { Automatic slot next to the executable, so re-opening this head
    restores the setup on load. }
  if FCurrentMeshFile = '' then
    Exit;
  SavePresetToFile(GetAutoPresetPath);
end;

procedure TSkChaos.SetNeckPivotRatio(const Value: Single);
begin
  if not SameValue(FNeckPivotRatio, Value, 1e-4) then
  begin
    FNeckPivotRatio := EnsureRange(Value, 0.0, 1.0);
    if FNeckPivotRatio <= 0.001 then
      FPivotY := -9999.0
    else
      FPivotY := FMinY + (FMaxY - FMinY) * FNeckPivotRatio;
    NotifyActivity;
  end;
end;

initialization
  { Voice-init lock lives for the whole process (see the unit-level var
    block): create it before any TSkChaos can possibly start a background
    activation, keep it until finalization so no Enter/Exit pair can ever
    hit a freed monitor. }
  VoiceInitLock := TObject.Create;


finalization
  { Symmetric teardown; guarded so a double finalization cannot AV. The
    flag stays False->True only via the destructor handshake and is simply
    left as-is here (process is going down anyway). }
  FreeAndNil(VoiceInitLock);

end.

