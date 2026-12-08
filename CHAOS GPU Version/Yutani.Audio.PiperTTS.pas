unit Yutani.Audio.PiperTTS;

{==============================================================================*
 *  Yutani.Audio.PiperTTS - Offline TTS (Piper/VITS via sherpa-onnx)
 *                           with automatic Windows SAPI fallback
 *------------------------------------------------------------------------------
 *  Version: 1.2
 *  Author : Lara Miriam Tamy Reschke / LamitaOne
 *
 *  Self-contained text-to-speech component for the Yutani avatar project.
 *
 *  Primary engine: local ONNX voices rendered through the ultralight
 *  FreePascal bridge DLLs (compiled from the original FPC unit
 *  sherpa_onnx.pas). TWO bridge generations can be active in the SAME
 *  process at the same time - they live in SEPARATE folders with
 *  SEPARATE sherpa-onnx runtimes:
 *
 *    v1: sherpa\sherpa_tts_bridge.dll
 *        (+ sherpa-onnx-c-api.dll / onnxruntime.dll v1.13.8 in sherpa\)
 *        -> Piper/VITS voices (ModelPath + TokensPath + espeak-ng-data)
 *
 *    v2: sherpa_v2\sherpa_tts_bridge_v2.dll
 *        (+ sherpa-onnx-c-api.dll / onnxruntime.dll v2.0.3 in sherpa_v2\)
 *        -> Supertonic / Matcha / Kokoro / KittenTTS voices. The v2
 *           bridge auto-detects the model architecture internally from
 *           ModelPath.
 *
 *  Both DLLs export the IDENTICAL flat C API - there is no InitV2:
 *    SherpaBridge_Init(Model, Tokens, DataDir, Lexicon, Dict, scales...)
 *    SherpaBridge_Generate / _FreeSamples / _Shutdown / _Version
 *  Both are loaded independently at startup with
 *    LoadLibraryExW(full path, 0,
 *      LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR or LOAD_LIBRARY_SEARCH_DEFAULT_DIRS)
 *  into two separate bridge records (FBridgeV1 / FBridgeV2), so their
 *  different onnxruntime versions never collide. Each voice is routed to
 *  its bridge by folder ('sherpa_v2\' -> v2) and by model markers
 *  (voices.bin / tts.json / duration_predictor*.onnx / vocos*.onnx /
 *  'kokoro' / 'kitten' / 'supertonic' / 'matcha' in the path). If no
 *  bridge, no runtime DLLs or the model files are missing, the unit
 *  automatically falls back to the Windows SAPI voice (ISpVoice via raw
 *  COM calls against ole32.dll - no ComObj/VCL needed), so the avatar
 *  always makes sound.
 *
 *  Playback path (sherpa mode): the worker thread calls
 *      SherpaBridge_Generate() and appends the float32 samples to a
 *      locked playback buffer.
 *    - A custom ma_data_source (see TYutaniTtsDataSource) feeds one permanent
 *      ma_sound created through MiniAudio4Delphi. The MiniAudio mixing thread
 *      pulls samples from the queue, which never blocks the UI/render loop.
 *    - The playback callback (VtRead) continuously computes a smoothed RMS
 *      amplitude (CurrentAmplitude, 0.0..1.0, attack/release envelope) which
 *      can be read from the 3D render loop every frame to drive the avatar's
 *      mouth animation.
 *
 *  Playback path (SAPI fallback):
 *    - The worker thread speaks through ISpVoice::Speak(SPF_ASYNC) and polls
 *      WaitUntilDone; the OS renders the audio. Since SAPI does not expose
 *      the samples to us, the mouth envelope is approximated from the
 *      speaking state (documented approximation, still good enough for lip
 *      sync).
 *
 *  Style / conventions follow MiniAudio4Delphi.pas:
 *  - opaque Pointer handles for C objects, cdecl function pointer types
 *  - dynamic loading, no static external dependencies
 *  - runtime units used: System.SysUtils, System.Classes, System.JSON,
 *    Winapi.Windows (ole32 functions are declared as external WinAPI imports,
 *    just like Winapi.Windows does for kernel32 - no COM framework units).
 *
 *  Target: Win64, Delphi 12 / 13.
 *  IMPORTANT threading rules:
 *  - Create / SetupPiperVoice / AttachEngine / Destroy must be called from
 *    the thread that owns the ma_engine (usually the main thread), in this
 *    order: Create -> SetupPiperVoice -> AttachEngine.
 *  - Speak / StopSpeaking / IsSpeaking / CurrentAmplitude may be called from
 *    any thread.
 *  - OnSpeakStart / OnSpeakEnd / OnError / OnFallback are fired from the
 *    worker thread; marshal to the UI thread yourself (see demo).
 *==============================================================================}

{$POINTERMATH ON}   // enables Dst + Done / ABuffer[I] style pointer arithmetic

interface

uses
  System.SysUtils, System.Classes, Winapi.Windows, MiniAudio4Delphi;

const
  { Bridge generations. BOTH DLLs export the identical 5-function flat C
    API (same 5-parameter SherpaBridge_Init - there is no InitV2); they
    differ only in the bundled sherpa-onnx / onnxruntime versions and
    the model architectures they accept:
      v1 (sherpa\):          Piper/VITS voices, sherpa-onnx v1.13.8
      v2 (sherpa_v2\):       Supertonic / Matcha / Kokoro / KittenTTS,
                             sherpa-onnx v2.0.3; auto-detects the model
                             architecture internally from ModelPath }
  SHERPA_BRIDGE_DLL_V1 = 'sherpa_tts_bridge.dll';
  SHERPA_BRIDGE_DLL_V2 = 'sherpa_tts_bridge_v2.dll';
  SHERPA_DIR_V1 = 'sherpa';
  SHERPA_DIR_V2 = 'sherpa_v2';

  { Dependencies of each bridge - only used for the setup diagnosis.
    NOTE: the v2 bridge links against sherpa-onnx-c-api-v2.dll - the v2.0.3
    C API DLL was RENAMED from 'sherpa-onnx-c-api.dll' to
    'sherpa-onnx-c-api-v2.dll' so the v1.13.8 runtime in sherpa\ and the
    v2.0.3 runtime in sherpa_v2\ can be loaded in the SAME Win32 process
    without a module-name collision. Both folders also carry their own
    onnxruntime.dll. }
  SHERPA_LIB_V1 = 'sherpa-onnx-c-api.dll';    // v1.13.8, sits in sherpa\
  SHERPA_LIB_V2 = 'sherpa-onnx-c-api-v2.dll'; // v2.0.3, sits in sherpa_v2\

  // ---- miniaudio constants (see miniaudio.h) ----
  MA_FORMAT_F32 = 5;    // ma_format_f32
  MA_FORMAT_S16 = 2;    // ma_format_s16
  MA_SUCCESS = 0;
  MA_INVALID_OPERATION = -3;
  MA_AT_END = -17;
  MA_BUSY = -19;
  MA_NOT_IMPLEMENTED = -29;
  MA_DEVICE_TYPE_CAPTURE = 2;    // ma_device_type_capture

  // ---- SAPI constants (see sapi.idl) ----
  SPF_ASYNC = $0001;
  SPF_PURGEBEFORESPEAK = $0002;
  SPRS_IS_SPEAKING = $0002;  // SPVOICESTATUS.dwRunningState bit

  // Win64 size of ma_data_source_vtable / ma_data_source_base (miniaudio.h)
  MA_DATA_SOURCE_VTABLE_SIZE = 56;
  MA_DATA_SOURCE_BASE_SIZE = 72;

  // Default Piper voice parameters (sherpa-onnx piper examples)
  PIPER_DEFAULT_NOISE_SCALE = 0.667;
  PIPER_DEFAULT_NOISE_SCALE_W = 0.8;
  PIPER_DEFAULT_LENGTH_SCALE = 1.0;
  PIPER_DEFAULT_NUM_THREADS = 1;
  PIPER_DEFAULT_MAX_SENTENCES = 1;
  PIPER_DEFAULT_SILENCE_SCALE = 0.2;

{##############################################################################}
{# FPC bridge DLL - DYNAMIC dual loading (LoadLibraryExW + GetProcAddress)    #}
{#                                                                            #}
{# TWO bridge DLLs can be active in the SAME process at the same time:        #}
{#   v1: <EXE>\sherpa\sherpa_tts_bridge.dll      (sherpa-onnx v1.13.8)       #}
{#   v2: <EXE>\sherpa_v2\sherpa_tts_bridge_v2.dll (sherpa-onnx v2.0.3,       #}
{#       linked against sherpa-onnx-c-api-v2.dll + onnxruntime.dll in the    #}
{#       same folder)                                                         #}
{# Each folder carries its own sherpa-onnx C API DLL + onnxruntime.dll. The   #}
{# DLLs are loaded BY FULL PATH with LoadLibraryExW(0,                        #}
{# LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR or LOAD_LIBRARY_SEARCH_DEFAULT_DIRS) so   #}
{# each bridge resolves ITS OWN runtime DLLs from ITS OWN folder - the two    #}
{# different onnxruntime versions never collide.                              #}
{#                                                                            #}
{# CORE ABI (both generations, always present):                               #}
{#   SherpaBridge_Init(Model, Tokens, DataDir, Lexicon, Dict, scales, ...)    #}
{#   SherpaBridge_Generate / _FreeSamples / _Shutdown / _Version              #}
{# The v2 bridge auto-detects the model architecture (Supertonic / PocketTTS /#}
{# ZipVoice / Kokoro / KittenTTS / Matcha / VITS) internally from ModelPath.  #}
{#                                                                            #}
{# EXTENDED v2 ABI (OPTIONAL - resolved via GetProcAddress, may be nil):      #}
{#   GetNumSpeakers / GetSampleRate / GetDetectedArch / GetModelLang /        #}
{#   GetLastError          - inspection & diagnostics                         #}
{#   SetProvider / SetArchHint / SetRuleFiles                                #}
{#                           - options consumed by the NEXT Init              #}
{#   SetLang / SetExtraJson / SetNumSteps                                    #}
{#                           - per-Generate options                           #}
{#   SetReferenceAudio / SetCloneParams                                       #}
{#                           - zero-shot voice cloning (ZipVoice / PocketTTS) #}
{#   GenerateEx             - all-in-one generate with per-call overrides     #}
{# A v1 bridge or an older/minimal v2 bridge simply leaves these nil - every  #}
{# call site checks Assigned() first, so 100% backwards compatibility is      #}
{#  guaranteed.                                                               #}
{#                                                                            #}
{# Contract (both generations): Init returns the model sample rate (> 0) on   #}
{# success; Generate returns <> 0 on success and hands out DLL-owned sample   #}
{# memory which the caller MUST release with SherpaBridge_FreeSamples.        #}
{##############################################################################}

type
  { ---- Core bridge ABI (cdecl). Identical for v1 and v2, ALWAYS present ---- }
  TSherpaBridgeVersionProc = function: PAnsiChar; cdecl;

  TSherpaBridgeInitProc = function(ModelPath, TokensPath, DataDir, LexiconPath, DictDir: PAnsiChar;
    NoiseScale, NoiseScaleW, LengthScale, SilenceScale: Single;
    NumThreads, MaxNumSentences, Debug: Integer): Integer; cdecl;

  TSherpaBridgeGenerateProc = function(Text: PAnsiChar; SpeakerId: Integer; Speed: Single;
    out OutSamples: PSingle; out OutNumSamples: Integer; out OutSampleRate: Integer): Integer; cdecl;

  TSherpaBridgeFreeSamplesProc = procedure(Samples: PSingle); cdecl;

  TSherpaBridgeShutdownProc = procedure; cdecl;

  { ---- OPTIONAL extended v2 ABI (cdecl). All resolved via GetProcAddress    }
  { ---- and may be nil (v1 bridge / older v2 bridge) - always check! ------- }

  { SherpaBridge_GetNumSpeakers: number of voices of the loaded model (>= 1),
    0 when no model is loaded. }
  TSherpaBridgeGetNumSpeakersProc = function: Integer; cdecl;

  { SherpaBridge_GetSampleRate: sample rate in Hz of the loaded model, 0 when
    no model is loaded (same value Init returned). }
  TSherpaBridgeGetSampleRateProc = function: Integer; cdecl;

  { SherpaBridge_GetDetectedArch: 'supertonic' / 'pocket' / 'zipvoice' /
    'kitten' / 'kokoro' / 'matcha' / 'vits' / 'unknown'. The pointer stays
    valid until the next call of the same getter - copy it immediately. }
  TSherpaBridgeGetDetectedArchProc = function: PAnsiChar; cdecl;

  { SherpaBridge_GetModelLang: language of the loaded model as reported by the
    runtime (e.g. 'en-us'), '' when not available. }
  TSherpaBridgeGetModelLangProc = function: PAnsiChar; cdecl;

  { SherpaBridge_GetLastError: last human-readable error message of the
    bridge, '' when the last operation succeeded. }
  TSherpaBridgeGetLastErrorProc = function: PAnsiChar; cdecl;

  { SherpaBridge_SetProvider: ONNX Runtime execution provider for the NEXT
    Init call - 'cpu' (default), 'cuda', 'directml', ... nil resets to 'cpu'. }
  TSherpaBridgeSetProviderProc = procedure(Provider: PAnsiChar); cdecl;

  { SherpaBridge_SetArchHint: overrides the model architecture detection for
    the NEXT Init call. nil / '' / 'auto' = auto-detect; one of 'supertonic',
    'pocket', 'zipvoice', 'kitten', 'kokoro', 'matcha', 'vits' forces it. }
  TSherpaBridgeSetArchHintProc = procedure(ArchName: PAnsiChar); cdecl;

  { SherpaBridge_SetRuleFiles: inverse-text-normalization rule FSTs for the
    NEXT Init call - RuleFsts (comma-separated .fst) and RuleFars
    (comma-separated .far). nil / '' clears each. }
  TSherpaBridgeSetRuleFilesProc = procedure(RuleFsts, RuleFars: PAnsiChar); cdecl;

  { SherpaBridge_SetLang: default language code ('en', 'de', 'zh', ...).
    Used by Kokoro (Model.Kokoro.Lang at Init) and Supertonic (a
  "lang":"<Lang>" member is injected into the generation Extra JSON).
    Can be changed BETWEEN Speak() calls. nil / '' clears it. }
  TSherpaBridgeSetLangProc = procedure(Lang: PAnsiChar); cdecl;

  { SherpaBridge_SetExtraJson: custom JSON passed as the generation config's
    Extra field, e.g. '{"lang":"de","num_steps":5'. nil / '' disables it. }
  TSherpaBridgeSetExtraJsonProc = procedure(ExtraJson: PAnsiChar); cdecl;

  { SherpaBridge_SetNumSteps: flow-matching steps for Supertonic / ZipVoice /
    PocketTTS (default 5). <= 0 restores the default. }
  TSherpaBridgeSetNumStepsProc = procedure(NumSteps: Integer); cdecl;

  { SherpaBridge_SetReferenceAudio: zero-shot voice cloning (ZipVoice /
    PocketTTS) - loads a reference .wav + transcript; every subsequent
    Generate attaches it. Returns 1 on success, 0 on failure. nil / '' for
    the path CLEARS the reference (returns 1). }
  TSherpaBridgeSetReferenceAudioProc = function(RefWavPath, RefText: PAnsiChar): Integer; cdecl;

  { SherpaBridge_SetCloneParams: overrides the ZipVoice tuning parameters for
    the NEXT Init call - FeatScale (0.1), TShift (0.5), TargetRms (0.1),
    GuidanceScale (1.0). <= 0 restores each default. }
  TSherpaBridgeSetCloneParamsProc = procedure(FeatScale, TShift, TargetRms, GuidanceScale: Single); cdecl;

  { SherpaBridge_GenerateEx: all-in-one generate with per-call SilenceScale,
    NumSteps, Lang and ExtraJson (plus the active reference audio). Passing
    0 / nil / '' falls back to the global Set* settings; the buffer contract
    and result codes match SherpaBridge_Generate. }
  TSherpaBridgeGenerateExProc = function(Text: PAnsiChar; SpeakerId: Integer;
    Speed, SilenceScale: Single; NumSteps: Integer; Lang, ExtraJson: PAnsiChar;
    out OutSamples: PSingle; out OutNumSamples: Integer;
    out OutSampleRate: Integer): Integer; cdecl;

  { State of ONE loaded bridge generation.
    Core fields are guaranteed non-nil when Available = True; the extended
    v2 fields are OPTIONAL and may be nil (v1 bridge or an older v2 DLL) -
    every call site checks Assigned() before calling them. }
  TBridgeState = record
    Module: THandle;                 // LoadLibraryExW handle (0 = not loaded)
    Available: Boolean;              // module + all 5 CORE entry points resolved
    Version: string;                 // SherpaBridge_Version output
    Status: string;                  // '' or the load error for diagnostics
    // ---- core ABI (always present in v1 and v2) ----
    Init: TSherpaBridgeInitProc;
    Generate: TSherpaBridgeGenerateProc;
    FreeSamples: TSherpaBridgeFreeSamplesProc;
    Shutdown: TSherpaBridgeShutdownProc;
    VersionProc: TSherpaBridgeVersionProc;
    // ---- OPTIONAL extended v2 ABI (nil on v1 / minimal v2 DLLs) ----
    GetNumSpeakers: TSherpaBridgeGetNumSpeakersProc;
    GetSampleRate: TSherpaBridgeGetSampleRateProc;
    GetDetectedArch: TSherpaBridgeGetDetectedArchProc;
    GetModelLang: TSherpaBridgeGetModelLangProc;
    GetLastError: TSherpaBridgeGetLastErrorProc;
    SetProvider: TSherpaBridgeSetProviderProc;
    SetArchHint: TSherpaBridgeSetArchHintProc;
    SetRuleFiles: TSherpaBridgeSetRuleFilesProc;
    SetLang: TSherpaBridgeSetLangProc;
    SetExtraJson: TSherpaBridgeSetExtraJsonProc;
    SetNumSteps: TSherpaBridgeSetNumStepsProc;
    SetReferenceAudio: TSherpaBridgeSetReferenceAudioProc;
    SetCloneParams: TSherpaBridgeSetCloneParamsProc;
    GenerateEx: TSherpaBridgeGenerateExProc;
  end;

type
  // ============================================================================
  // miniaudio custom data source bindings (Win64 layout of
  // ma_data_source_vtable / ma_data_source_base, see miniaudio.h)
  // ============================================================================

  TMaDataSourceReadProc = function(pDataSource: Pointer; pFramesOut: Pointer; frameCount: UInt64; pFramesRead: PUInt64): Integer; cdecl;

  TMaDataSourceSeekProc = function(pDataSource: Pointer; frameIndex: UInt64): Integer; cdecl;

  TMaDataSourceGetDataFormatProc = function(pDataSource: Pointer; pFormat: PCardinal; pChannels: PCardinal; pSampleRate: PCardinal; pChannelMap: Pointer; channelMapCap: NativeUInt): Integer; cdecl;

  TMaDataSourceGetCursorProc = function(pDataSource: Pointer; pCursor: PUInt64): Integer; cdecl;

  TMaDataSourceGetLengthProc = function(pDataSource: Pointer; pLength: PUInt64): Integer; cdecl;

  TMaDataSourceSetLoopingProc = function(pDataSource: Pointer; isLooping: Integer): Integer; cdecl;

  TMaDataSourceVtable = record
    onRead: TMaDataSourceReadProc;
    onSeek: TMaDataSourceSeekProc;
    onGetDataFormat: TMaDataSourceGetDataFormatProc;
    onGetCursor: TMaDataSourceGetCursorProc;
    onGetLength: TMaDataSourceGetLengthProc;
    onSetLooping: TMaDataSourceSetLoopingProc;
    flags: Cardinal;
  end;

  TMaDataSourceBase = record
    vtable: Pointer;
    rangeBegInFrames: UInt64;
    rangeEndInFrames: UInt64;      // $FFFFFFFFFFFFFFFF = unranged (default)
    loopBegInFrames: UInt64;
    loopEndInFrames: UInt64;
    pCurrent: Pointer;
    pNext: Pointer;
    onGetNext: Pointer;
    isLooping: Integer;            // MA_ATOMIC(4, ma_bool32)
    Reserved: Integer;             // tail padding so the record is 72 bytes
  end;

  // The data source object we hand to ma_sound_init_from_data_source.
  // Base MUST be the first field; Owner is our private app data.
  PYutaniTtsDataSource = ^TYutaniTtsDataSource;

  TYutaniTtsDataSource = record
    Base: TMaDataSourceBase;
    Owner: Pointer;                // TYutaniPiperTTS instance
  end;

  // ============================================================================
  // Events / class
  // ============================================================================

  TPiperNotifyEvent = procedure(Sender: TObject) of object;

  TPiperTextEvent = procedure(Sender: TObject; const AText: string) of object;

  TPiperMessageEvent = procedure(Sender: TObject; const AMsg: string) of object;

  TTtsEngineKind = (tekUninitialized, tekSherpaPiper, tekSapi);

  { TYutaniPiperTTS - text-to-speech with MiniAudio playback and SAPI fallback.
    Usage: Create -> SetupPiperVoice (falls back to SAPI automatically) ->
    AttachEngine (from the engine-owning thread) -> Speak(...) from anywhere. }
  TYutaniPiperTTS = class(TObject)
  private
    // ---- class-level bridge DLL management (shared by all instances) ----
    { TWO independently loaded bridge generations. Both can be active in
      the same process at the same time (separate folders + separate
      sherpa-onnx runtimes). FBridgeV1 = sherpa\sherpa_tts_bridge.dll
      (Piper/VITS, sherpa-onnx v1.13.8), FBridgeV2 =
      sherpa_v2\sherpa_tts_bridge_v2.dll (Supertonic/Matcha/Kokoro/
      KittenTTS, sherpa-onnx v2.0.3). }
    class var
      FBridgeV1: TBridgeState;
    class var
      FBridgeV2: TBridgeState;
    class var
      FBridgesLoaded: Boolean;
    class var
      FBridgesLock: TRTLCriticalSection;

    class constructor ClassCreate;
    class destructor ClassDestroy;
    class procedure EnsureBridgesLoaded; static;
    class procedure LoadBridge(var ABridge: TBridgeState; const ADllName: string); static;
  private
    { No FTts object here: the TTS handle lives INSIDE the FPC bridge DLL
      (created by SherpaBridge_Init, released by SherpaBridge_Shutdown). }
    { Which bridge generation serves THIS voice. nil while uninitialized
      or in SAPI mode; assigned by SetupPiperVoice / SetupSupertonicVoice /
      SetupKokoroVoice. The worker and the destructor call through this
      pointer so v1 and v2 voices work identically. }
    FActiveBridge: ^TBridgeState;
    FEngineKind: TTtsEngineKind;
    FEngine: ma_engine;               // MiniAudio engine (not owned)
    FSound: ma_sound;                 // permanent voice sound (allocated)
    FDataSource: TYutaniTtsDataSource;
    FDataSourceSampleRate: Integer;   // rate reported to miniaudio

    // ---- worker thread state ----
    FWorker: TThread;                 // TYutaniTtsWorkerThread (impl section)
    FWakeup: THandle;                 // manual-reset event
    FShutdown: Boolean;               // set in Destroy (main thread)
    FCancelSpeak: Boolean;            // set by StopSpeaking
    FCancelEpoch: Integer;            // incremented by StopSpeaking (atomic-ish)
    FQueueLock: TRTLCriticalSection;
    FQueue: TStringList;              // pending utterances

    // ---- playback buffer (worker writes, mixer reads) ----
    FPlayLock: TRTLCriticalSection;
    FSamples: TArray<Single>;         // float32 mono sample ring storage
    FTotalAppended: UInt64;           // frames appended by the worker
    FTotalRead: UInt64;               // frames delivered to miniaudio so far
    // ring positions are derived: pos = counter mod Length(FSamples)

    // ---- mouth amplitude (mixer/worker write, render loop reads) ----
    FAmplitude: Single;               // 4-byte aligned; atomic on x64
    FSpeaking: Boolean;               // worker: between Start/End events

    // ---- piper voice configuration ----
    FModelPath: string;
    FLexiconPath: string;
    FTokensPath: string;
    FEspeakDataDir: string;
    FDictDir: string;
    FRuleFsts: string;
    FRuleFars: string;                // v2: RuleFars half of SetRuleFiles
    FNoiseScale: Single;
    FNoiseScaleW: Single;
    FLengthScale: Single;
    FNumThreads: Integer;
    FDebug: Integer;
    FProvider: string;
    FMaxNumSentences: Integer;
    FSilenceScale: Single;
    FSpeakerId: Integer;
    FSpeed: Single;
    FSapiRate: Integer;               // SAPI rate adjustment (-10..10)
    FSapiVolume: Word;                // SAPI volume (0..100)

    // ---- extended v2 options (applied to the ACTIVE bridge when set) ----
    FLanguage: string;                // 'en' default; SetLang when active
    FExtraJson: string;               // '' default; SetExtraJson when active
    FNumSteps: Integer;               // 5 default; SetNumSteps (flow models)
    FArchHint: string;                // '' default; SetArchHint BEFORE Init
    FDetectedArch: string;            // cached GetDetectedArch after Init
    FNumSpeakers: Integer;            // cached GetNumSpeakers after Init
    FModelLang: string;               // cached GetModelLang after Init

    FOnSpeakStart: TPiperTextEvent;
    FOnSpeakEnd: TPiperTextEvent;
    FOnFallback: TPiperMessageEvent;
    FOnError: TPiperMessageEvent;

    function GetIsSpeaking: Boolean;
    function GetSampleRate: Integer;
    procedure SetModelPath(const Value: string);
    procedure SetLanguage(const Value: string);
    procedure SetExtraJson(const Value: string);
    procedure SetNumSteps(Value: Integer);
    function GetLastBridgeError: string;
    function GetDetectedArch: string;
    function GetNumSpeakers: Integer;

    { Shared tail of all Setup* methods: calls Init on the chosen bridge,
      pushes the extended v2 options (provider / arch hint / rule files /
      lang / extra JSON / num steps / clone params) when the exports exist,
      caches the inspection results (detected arch, num speakers, model
      lang) and handles fallback + sample rate bookkeeping. Returns True
      when the sherpa path is active. }
    function InitOnBridge(var ABridge: TBridgeState; const AModelPath, ATokensPath, AEspeakDataDir, ALexiconPath, ADictDir: string): Boolean;
  protected
    // called by the worker thread (implementation section)
    procedure WorkerFireStart(const AText: string);
    procedure WorkerFireEnd(const AText: string);
    procedure WorkerAppendSamples(const ASamples: PSingle; ACount: Integer; ASampleRate: Integer);
    procedure WorkerClearBuffer;
    function WorkerDrained: Boolean;
    procedure WorkerSetSpeaking(AValue: Boolean);
    procedure UpdateAmplitude(const ABuffer: PSingle; AFrames: Integer);
    procedure DoError(const AMsg: string);
    procedure DoFallback(const AReason: string);
    property Shutdown: Boolean read FShutdown;
    property Wakeup: THandle read FWakeup;
    property QueueLock: TRTLCriticalSection read FQueueLock;
    property Queue: TStringList read FQueue;
    property Speaking: Boolean read FSpeaking write FSpeaking;
    property Amplitude: Single read FAmplitude write FAmplitude;
  public
    constructor Create;
    destructor Destroy; override;

    { PUBLIC so the pipeline (Yutani.Audio.Pipeline.pas) can report the
      real engine state right after SetupPiperVoice: tekSherpaPiper means the
      local piper voice is REALLY rendering, tekSapi means the Windows
      fallback took over. }
    property EngineKind: TTtsEngineKind read FEngineKind;

    { PUBLIC read access for the pipeline's WASAPI playback diagnosis: the
      pipeline logs ma_sound_is_playing(Sound) right after AttachEngine and
      probes a %TEMP% WAV through the engine when the sound did not come up
      (nil after a failed ma_sound_init_from_data_source). nil in SAPI mode. }
    property Sound: ma_sound read FSound;

    { Tries to set up the local Piper/VITS voice through sherpa-onnx.
      AModelPath:  the .onnx file (required)
      ATokensPath: tokens.txt (required)
      AEspeakDataDir: espeak-ng-data directory (required unless ALexiconPath set)
      ALexiconPath / ADictDir: optional.
      Returns True when the sherpa engine is active. If the DLL or the model
      files are missing (or creation fails), the instance switches to the
      SAPI fallback, fires OnFallback and returns False - Speak() works
      immediately either way. }
    function SetupPiperVoice(const AModelPath, ATokensPath, AEspeakDataDir: string; const ALexiconPath: string = ''; const ADictDir: string = ''): Boolean;

    { Sets up a Supertonic (Matcha) voice through the v2 bridge.
      ASupertonicPath: full path to duration_predictor*.onnx / tts.json
      OR the bundle folder itself. The v2 bridge auto-detects the
      architecture internally from ModelPath; it derives the folder and
      discovers all companion files (text_encoder*, vector_estimator*,
      vocoder*, tts.json, unicode_indexer.bin, voice.bin) itself.
      Returns True when the v2 engine is active; on any failure the
      instance switches to the SAPI fallback, fires OnFallback and
      returns False - Speak() works immediately either way. }
    function SetupSupertonicVoice(const ASupertonicPath: string): Boolean;

    { Sets up a Kokoro / KittenTTS voice through the v2 bridge.
      AModelPath: the model .onnx; ATokensPath: tokens.txt (both
      required; voices.bin is detected by the bridge). No espeak-ng-data
      needed - pass '' for AEspeakDataDir. SAPI fallback on failure. }
    function SetupKokoroVoice(const AModelPath, ATokensPath: string): Boolean;

    { True when the v1 bridge (sherpa\sherpa_tts_bridge.dll) is loaded
      and usable. Probes on first call; never raises. }
    class function BridgeV1Available: Boolean; static;

    { True when the v2 bridge (sherpa_v2\sherpa_tts_bridge_v2.dll) is
      loaded and usable. Probes on first call; never raises. }
    class function BridgeV2Available: Boolean; static;

    { Connects the MiniAudio engine and starts the permanent voice sound.
      Call from the thread that owns the engine, AFTER SetupPiperVoice.
      If no piper voice is available the call is still safe (SAPI mode does
      not need the engine). }
    procedure AttachEngine(AEngine: ma_engine);

    { Asynchronous TTS: returns immediately; the worker thread generates and
      plays the utterance. Thread-safe. }
    procedure Speak(const AText: string);

    { Drops everything queued and currently playing. Thread-safe. }
    procedure StopSpeaking;

    { True while text is queued/generating/playing. Thread-safe. }
    property IsSpeaking: Boolean read GetIsSpeaking;

    { Smoothed RMS mouth amplitude 0.0..1.0 - read this every render frame
      to drive the 3D avatar's jaw/morph targets. Thread-safe (aligned
      Single read). }
    property CurrentAmplitude: Single read FAmplitude;

    { Sample rate of the active voice (piper output rate, or 22050 default
      in SAPI mode). Set before AttachEngine - it configures the data source. }
    property SampleRate: Integer read GetSampleRate;

    // ---- piper/sherpa voice parameters (set BEFORE SetupPiperVoice) ----
    property ModelPath: string read FModelPath write SetModelPath;
    property LexiconPath: string read FLexiconPath write FLexiconPath;
    property TokensPath: string read FTokensPath write FTokensPath;
    property EspeakDataDir: string read FEspeakDataDir write FEspeakDataDir;
    property DictDir: string read FDictDir write FDictDir;
    property RuleFsts: string read FRuleFsts write FRuleFsts;
    { v2: RuleFars half of SherpaBridge_SetRuleFiles. Setting either
      property pushes BOTH values to the bridge together (they form one
      export call), so keep them in sync before Setup*. }
    property RuleFars: string read FRuleFars write FRuleFars;
    property NoiseScale: Single read FNoiseScale write FNoiseScale;
    property NoiseScaleW: Single read FNoiseScaleW write FNoiseScaleW;
    property LengthScale: Single read FLengthScale write FLengthScale;
    property NumThreads: Integer read FNumThreads write FNumThreads;
    property Debug: Integer read FDebug write FDebug;
    property Provider: string read FProvider write FProvider;
    property MaxNumSentences: Integer read FMaxNumSentences write FMaxNumSentences;
    property SilenceScale: Single read FSilenceScale write FSilenceScale;
    property SpeakerId: Integer read FSpeakerId write FSpeakerId;
    property Speed: Single read FSpeed write FSpeed;
    property SapiRate: Integer read FSapiRate write FSapiRate;
    property SapiVolume: Word read FSapiVolume write FSapiVolume;

    // ---- extended v2 options (optional exports, silently skipped when
    // ---- the loaded bridge does not provide them) ------------------------
    { Default language code, e.g. 'en', 'de', 'zh'. Supertonic injects it as
      "lang":"<Language>" into the generation config; Kokoro uses it at
      Init for phonemizer selection. Default 'en'. When a bridge voice is
      active the setter pushes the value immediately (SherpaBridge_SetLang),
      so it can also be changed BETWEEN Speak() calls. }
    property Language: string read FLanguage write SetLanguage;

    { Custom JSON object passed to the v2 bridge as the generation config's
      Extra field, e.g. '{"lang":"de","num_steps":5'. Default ''. Pushed
      immediately when a bridge voice is active. }
    property ExtraJson: string read FExtraJson write SetExtraJson;

    { Flow-matching steps for Supertonic / ZipVoice / PocketTTS models.
      Default 5; more steps = higher quality, slower synthesis. Pushed
      immediately when a bridge voice is active. }
    property NumSteps: Integer read FNumSteps write SetNumSteps;

    { Architecture override for the v2 bridge's model auto-detection: ''
      (default) = auto-detect, or one of 'supertonic', 'pocket', 'zipvoice',
      'kitten', 'kokoro', 'matcha', 'vits'. Only read at Init time - set it
      BEFORE SetupPiperVoice / SetupSupertonicVoice / SetupKokoroVoice. }
    property ArchHint: string read FArchHint write FArchHint;

    { ---- read-only inspection of the loaded v2 voice (after Setup*) ----
      Values are cached right after a successful Init; empty / 0 when the
      bridge does not export the getters (v1 bridge, minimal v2 DLL). }

    { Architecture the v2 bridge detected for the loaded model:
      'supertonic' / 'pocket' / 'zipvoice' / 'kitten' / 'kokoro' / 'matcha'
      / 'vits', or '' when unknown / not available. }
    property DetectedArch: string read GetDetectedArch;

    { Number of speakers of the loaded model (>= 1), 0 when not available.
      Typical values: VITS/MMS = 1, MeloTTS = 2, Kokoro = 10..100. }
    property NumSpeakers: Integer read GetNumSpeakers;

    { Language the runtime reports for the loaded model (e.g. 'en-us'),
      '' when not available. }
    property ModelLang: string read FModelLang;

    { Last human-readable error message recorded inside the ACTIVE bridge
      ('' when the last bridge operation succeeded or no bridge is active).
      Ask this right after a failed Init / Speak to see the exact reason. }
    property LastBridgeError: string read GetLastBridgeError;

    { Zero-shot voice cloning (ZipVoice / PocketTTS): loads a reference .wav
      and its transcript into the v2 bridge; every subsequent Speak() clones
      that voice until cleared. Pass '' for both arguments to CLEAR the
      reference. Returns True when the reference was accepted (or cleared).
      False when the bridge lacks the export, no v2 voice is active, or the
      wave could not be loaded - check LastBridgeError for the reason. }
    function SetReferenceAudio(const ARefWavPath, ARefText: string): Boolean;

    { Overrides the ZipVoice tuning parameters for the NEXT Init:
      AFeatScale (default 0.1), ATShift (0.5), ATargetRms (0.1),
      AGuidanceScale (1.0). Pass <= 0 to restore each default. Silently
      skipped when the bridge lacks the export. }
    procedure SetCloneParams(AFeatScale, ATShift, ATargetRms, AGuidanceScale: Single);

    { Events - fired from the WORKER thread (marshal to UI yourself).
      OnSpeakStart/OnSpeakEnd bracket one utteration INCLUDING playback. }
    property OnSpeakStart: TPiperTextEvent read FOnSpeakStart write FOnSpeakStart;
    property OnSpeakEnd: TPiperTextEvent read FOnSpeakEnd write FOnSpeakEnd;
    property OnFallback: TPiperMessageEvent read FOnFallback write FOnFallback;
    property OnError: TPiperMessageEvent read FOnError write FOnError;
  end;

{ True if the v1 FPC bridge DLL 'sherpa\sherpa_tts_bridge.dll' (with its
  v1.13.8 sherpa-onnx-c-api.dll and onnxruntime.dll) is loadable. Probes
  on first call; never raises. }
function SherpaTtsBridgeV1Available: Boolean;

{ True if the v2 FPC bridge DLL 'sherpa_v2\sherpa_tts_bridge_v2.dll'
  (with its v2.0.3 sherpa-onnx-c-api.dll and onnxruntime.dll) is
  loadable. Probes on first call; never raises. }
function SherpaTtsBridgeV2Available: Boolean;

{ Human readable load error for the v1 bridge ('' when it loaded fine). }
function SherpaTtsBridgeV1Status: string;

{ Human readable load error for the v2 bridge ('' when it loaded fine). }
function SherpaTtsBridgeV2Status: string;

{ Version string the v1 bridge reports via SherpaBridge_Version (or
  'unknown ...' when it is not loaded / the call failed). }
function SherpaTtsBridgeV1Version: string;

{ Version string the v2 bridge reports via SherpaBridge_Version (or
  'unknown ...' when it is not loaded / the call failed). }
function SherpaTtsBridgeV2Version: string;

implementation

uses
  System.Math;

{##############################################################################}
{# SAPI raw COM bindings (no ComObj / SpeechLib dependency)                    #}
{##############################################################################}

const
  COINIT_APARTMENTTHREADED = $2;
  CLSCTX_INPROC_SERVER = $1;
  // IID / CLSID from sapi.idl
  IID_ISpVoice: TGUID = '{6C44DF74-72B9-4992-A1EC-EF996E0422D4}';
  CLSID_SpVoice: TGUID = '{96749377-3391-11D2-9EE3-00C04F797396}';

type
  // ---- SAPI procedure types (COM / stdcall). First parameter is the
  // interface pointer (thiscall-like 'this'), named pThis because 'Self'
  // is reserved in Delphi method scope.
  TSapiSpeakProc = function(pThis: Pointer; pwcs: PWideChar; flags: Cardinal; number: PCardinal): HResult; stdcall;

  TSapiGetStatusProc = function(pThis: Pointer; status: Pointer; bookmark: PPWideChar): HResult; stdcall;

  TSapiSetRateProc = function(pThis: Pointer; adjust: Integer): HResult; stdcall;

  TSapiSetVolumeProc = function(pThis: Pointer; volume: Word): HResult; stdcall;

  TSapiWaitProc = function(pThis: Pointer; msTimeout: Cardinal): HResult; stdcall;

  TSapiReleaseProc = function(pThis: Pointer): Integer; stdcall;

  // SPVOICESTATUS (sapi.idl, natural alignment on Win64 -> 64 bytes)
  TSpVoiceStatus = record
    ulCurrentStream: Cardinal;
    ulLastStreamQueued: Cardinal;
    hrLastResult: HResult;
    dwRunningState: Cardinal;   // 0=busy, SPRS_DONE=1, SPRS_IS_SPEAKING=2
    ulInputWordPos: Cardinal;
    ulInputWordLen: Cardinal;
    ulInputSentPos: Cardinal;
    ulInputSentLen: Cardinal;
    lBookmarkId: Integer;
    PhonemeId: Pointer;         // SPPHONEID (WCHAR*), aligned to 8
    VisemeId: Integer;
    dwReserved1: Cardinal;
    dwReserved2: Cardinal;
  end;

  // vtable slots up to WaitUntilDone (index 32) - layout verified against
  // sapi.idl: IUnknown(0-2), ISpNotifySource(3-9), ISpEventSource(10-12),
  // ISpVoice: SetOutput(13) .. WaitUntilDone(32).
  TSapiVoiceVtable = record
    QueryInterface: Pointer;
    AddRef: Pointer;
    Release: TSapiReleaseProc;
    SetNotifySink: Pointer;
    SetNotifyWindowMessage: Pointer;
    SetNotifyCallbackFunction: Pointer;
    SetNotifyCallbackInterface: Pointer;
    SetNotifyWin32Event: Pointer;
    WaitForNotifyEvent: Pointer;
    GetNotifyEventHandle: Pointer;
    SetInterest: Pointer;
    GetEvents: Pointer;
    GetInfo: Pointer;
    SetOutput: Pointer;
    GetOutputObjectToken: Pointer;
    GetOutputStream: Pointer;
    Pause: Pointer;
    Resume: Pointer;
    SetVoice: Pointer;
    GetVoice: Pointer;
    Speak: TSapiSpeakProc;
    SpeakStream: Pointer;
    GetStatus: TSapiGetStatusProc;
    Skip: Pointer;
    SetPriority: Pointer;
    GetPriority: Pointer;
    SetAlertBoundary: Pointer;
    GetAlertBoundary: Pointer;
    SetRate: TSapiSetRateProc;
    GetRate: Pointer;
    SetVolume: TSapiSetVolumeProc;
    GetVolume: Pointer;
    WaitUntilDone: TSapiWaitProc;
  end;

  PSapiVoiceVtable = ^TSapiVoiceVtable;

  PSapiVoice = ^TSapiVoice;

  TSapiVoice = record
    lpVtbl: PSapiVoiceVtable;
  end;

{ ole32 / kernel32 imports for raw COM. Declared here (not via Winapi.Windows)
  so the unit also compiles with older Delphi versions that lack them. }
function CoInitializeEx(pvReserved: Pointer; coInit: Cardinal): HResult; stdcall; external 'ole32.dll' name 'CoInitializeEx';

procedure CoUninitialize; stdcall; external 'ole32.dll' name 'CoUninitialize';

function CoCreateInstance(clsid: PGUID; unkOuter: Pointer; dwClsContext: Cardinal; iid: PGUID; out pv): HResult; stdcall; external 'ole32.dll' name 'CoCreateInstance';

{##############################################################################}
{# Worker thread                                                              #}
{##############################################################################}

type
  TYutaniTtsWorkerThread = class(TThread)
  private
    FOwner: TYutaniPiperTTS;
    FSapiVoice: PSapiVoice;             // COM voice (created lazily, worker STA)
    FSapiComReady: Boolean;
    function EnsureSapiVoice: PSapiVoice;
    procedure SpeakViaSapi(const AText: string);
    procedure SpeakViaSherpa(const AText: string);
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TYutaniPiperTTS);
    destructor Destroy; override;
  end;

constructor TYutaniTtsWorkerThread.Create(AOwner: TYutaniPiperTTS);
begin
  FOwner := AOwner;
  FSapiComReady := False;
  FSapiVoice := nil;
  inherited Create(False); // start immediately
end;

destructor TYutaniTtsWorkerThread.Destroy;
begin
  if FSapiVoice <> nil then
  begin
    FSapiVoice^.lpVtbl^.Release(FSapiVoice);
    FSapiVoice := nil;
  end;
  if FSapiComReady then
  begin
    CoUninitialize;
    FSapiComReady := False;
  end;
  inherited;
end;

function TYutaniTtsWorkerThread.EnsureSapiVoice: PSapiVoice;
var
  HR: HResult;
  Unk: PSapiVoice;
begin
  Result := FSapiVoice;
  if Result <> nil then
    Exit;

  if not FSapiComReady then
  begin
    // SAPI objects are apartment aware; a worker thread needs its own init.
    HR := CoInitializeEx(nil, COINIT_APARTMENTTHREADED);
    if Failed(HR) and (HR <> HResult($80010106)) then // RPC_E_CHANGED_MODE: use the existing init
      raise Exception.CreateFmt('CoInitializeEx failed: 0x%.8x', [Cardinal(HR)]);
    FSapiComReady := True;
  end;

  Unk := nil;
  HR := CoCreateInstance(@CLSID_SpVoice, nil, CLSCTX_INPROC_SERVER, @IID_ISpVoice, Unk);
  if Failed(HR) or (Unk = nil) then
    raise Exception.CreateFmt('CoCreateInstance(SpVoice) failed: 0x%.8x', [Cardinal(HR)]);

  Unk^.lpVtbl^.SetRate(Unk, FOwner.FSapiRate);
  Unk^.lpVtbl^.SetVolume(Unk, FOwner.FSapiVolume);

  FSapiVoice := Unk;
  Result := Unk;
end;

procedure TYutaniTtsWorkerThread.SpeakViaSapi(const AText: string);
{ SAPI renders the audio itself; we do not see the samples, so the mouth
  amplitude is approximated by modulating a smoothed envelope while
  dwRunningState reports SPRS_IS_SPEAKING (documented approximation). }
var
  Voice: PSapiVoice;
  HR: HResult;
  Status: TSpVoiceStatus;
  T0, T1: Cardinal;
  Phase: Single;
  StartEpoch, CurEpoch: Integer;
begin
  Voice := EnsureSapiVoice;

  HR := Voice^.lpVtbl^.Speak(Voice, PWideChar(AText), SPF_ASYNC or SPF_PURGEBEFORESPEAK, nil);
  if Failed(HR) then
    raise Exception.CreateFmt('ISpVoice::Speak failed: 0x%.8x', [Cardinal(HR)]);

  StartEpoch := FOwner.FCancelEpoch;

  // Poll until SAPI reports done / the utterance is cancelled / shutdown.
  T0 := GetTickCount;
  repeat
    HR := Voice^.lpVtbl^.WaitUntilDone(Voice, 30);
    FillChar(Status, SizeOf(Status), 0);
    Voice^.lpVtbl^.GetStatus(Voice, @Status, nil);

    CurEpoch := FOwner.FCancelEpoch;
    if (CurEpoch <> StartEpoch) or FOwner.FShutdown then
    begin
      Voice^.lpVtbl^.Speak(Voice, nil, SPF_PURGEBEFORESPEAK, nil);
      Break;
    end;

    if (Status.dwRunningState and SPRS_IS_SPEAKING) <> 0 then
    begin
      // ~3.3 Hz jaw movement, smoothed
      T1 := GetTickCount - T0;
      Phase := Sin(T1 * 0.0207);
      FOwner.Amplitude := 0.45 + 0.35 * Phase;
    end
    else
      FOwner.Amplitude := 0.0;
  until (HR = S_OK) or ((Status.dwRunningState and SPRS_IS_SPEAKING) = 0);

  FOwner.Amplitude := 0.0;
end;

procedure TYutaniTtsWorkerThread.SpeakViaSherpa(const AText: string);
var
  Utf8: AnsiString;
  Cleaned: string;
  StartEpoch, CurEpoch: Integer;
  OldDir, VoiceDir: string;
  SamplesPtr: PSingle;
  NumSamples, OutRate, GenResult: Integer;
  GenerateFailed: Boolean;
  RaiseGeneratedFailure: Boolean;
begin
  { Typographic characters are poison for espeak-ng inside sherpa-onnx:
    en dash, em dash, German low/high quotes, curly apostrophe and ellipsis
    frequently make the tokenizer bail out and the generate call fail.
    Normalize to plain ASCII BEFORE the text reaches the C API. }
  Cleaned := AText;
  Cleaned := StringReplace(Cleaned, #$2013, '-', [rfReplaceAll]);  // EN DASH
  Cleaned := StringReplace(Cleaned, #$2014, '-', [rfReplaceAll]);  // EM DASH
  Cleaned := StringReplace(Cleaned, #$201E, '"', [rfReplaceAll]); // DOUBLE LOW-9 QUOTE
  Cleaned := StringReplace(Cleaned, #$201C, '"', [rfReplaceAll]); // LEFT DOUBLE QUOTE
  Cleaned := StringReplace(Cleaned, #$201D, '"', [rfReplaceAll]); // RIGHT DOUBLE QUOTE
  Cleaned := StringReplace(Cleaned, #$2019, #$27, [rfReplaceAll]); // RIGHT SINGLE QUOTE
  Cleaned := StringReplace(Cleaned, #$2026, '...', [rfReplaceAll]); // HORIZONTAL ELLIPSIS

  Utf8 := AnsiString(UTF8Encode(Cleaned));
  OldDir := GetCurrentDir;
  VoiceDir := ExtractFileDir(FOwner.FModelPath);
  if DirectoryExists(VoiceDir) then
    SetCurrentDir(VoiceDir);
  SamplesPtr := nil;
  NumSamples := 0;
  OutRate := 0;
  GenerateFailed := False;
  RaiseGeneratedFailure := False;
  try
    { Bridge call: returns <> 0 on success and hands out DLL-owned float32
      samples (freed below via SherpaBridge_FreeSamples). SpeakerId/Speed
      map to the FSpeakerId / FSpeed properties; the silence scale was
      already fixed at Init time. Any exception (DLL trouble, ORT loader
      hiccup) is caught and routed to SAPI - the avatar must stay audible. }
    try
      GenResult := FOwner.FActiveBridge^.Generate(PAnsiChar(Utf8), FOwner.FSpeakerId,
        FOwner.FSpeed, SamplesPtr, NumSamples, OutRate);
    except
      on E: Exception do
      begin
        FOwner.FEngineKind := tekSapi;
        FOwner.DoFallback('sherpa bridge generate raised (' + E.Message + ') - falling back to Windows SAPI');
        GenerateFailed := True;
        RaiseGeneratedFailure := True; // route to SAPI below (avatar must stay audible)
      end;
    end;

    if (not GenerateFailed) and ((GenResult = 0) or (SamplesPtr = nil) or (NumSamples <= 0)) then
    begin
      // explicit bridge failure - report, no crash, no sound from this path
      FOwner.DoError(Format('SherpaBridge_Generate failed (result %d, %d samples).', [GenResult, NumSamples]));
      GenerateFailed := True; // skip the sample path, keep the drain loop
    end;

    if (not GenerateFailed) and (SamplesPtr <> nil) and (NumSamples > 0) then
      FOwner.WorkerAppendSamples(SamplesPtr, NumSamples, OutRate);
  finally
    // ALWAYS release the DLL-owned sample buffer, success or failure
    if SamplesPtr <> nil then
    begin
      try
        FOwner.FActiveBridge^.FreeSamples(SamplesPtr);
      except
        // bridge DLL vanished - nothing we can free then
      end;
    end;
    SetCurrentDir(OldDir);
  end;

  if GenerateFailed then
  begin
    { An EXCEPTION from the bridge call means the sherpa path is broken
      (DLL vanished, ORT crash) - hand the utterance to Windows SAPI so
      the avatar stays audible. A mere error RESULT (reported via DoError
      above) keeps the old semantics: no sound from this path, but the
      engine stays alive for the next utterance. }
    if RaiseGeneratedFailure then
    begin
      SpeakViaSapi(Cleaned);
      Exit;
    end;
    Exit;
  end;

  StartEpoch := FOwner.FCancelEpoch;

  // Wait until the mixer has drained the playback buffer.
  while (not FOwner.FShutdown) do
  begin
    CurEpoch := FOwner.FCancelEpoch;
    if CurEpoch <> StartEpoch then
    begin
      FOwner.WorkerClearBuffer;
      Break;
    end;
    if FOwner.WorkerDrained then
      Break;
    Sleep(15);
  end;
end;

procedure TYutaniTtsWorkerThread.Execute;
var
  Text: string;
  SysInfo: TSystemInfo;
begin
  GetSystemInfo(SysInfo);
  if SysInfo.dwNumberOfProcessors >= 4 then
    SetThreadAffinityMask(GetCurrentThread, ((NativeUInt(1) shl SysInfo.dwNumberOfProcessors) - 1) and not NativeUInt($03));
  Priority := tpLower;

  while not FOwner.FShutdown do
  begin
    WaitForSingleObject(FOwner.FWakeup, 100);

    while (not FOwner.FShutdown) do
    begin
      // dequeue one utterance
      EnterCriticalSection(FOwner.FQueueLock);
      try
        if FOwner.FQueue.Count = 0 then
          Text := ''
        else
        begin
          Text := FOwner.FQueue[0];
          FOwner.FQueue.Delete(0);
        end;
      finally
        LeaveCriticalSection(FOwner.FQueueLock);
      end;

      if Text = '' then
        Break;

      FOwner.Speaking := True;
      FOwner.WorkerFireStart(Text);
      try
        if FOwner.EngineKind = tekSherpaPiper then
          SpeakViaSherpa(Text)
        else
          SpeakViaSapi(Text);
      except
        on E: Exception do
          FOwner.DoError(E.Message);
      end;
      FOwner.Amplitude := 0.0;
      FOwner.Speaking := False;
      FOwner.WorkerFireEnd(Text);
    end;
  end;
end;

{##############################################################################}
{# Class-level sherpa DLL management                                          #}
{##############################################################################}

class constructor TYutaniPiperTTS.ClassCreate;
begin
  FillChar(FBridgeV1, SizeOf(FBridgeV1), 0);
  FillChar(FBridgeV2, SizeOf(FBridgeV2), 0);
  FBridgeV1.Version := '';
  FBridgeV2.Version := '';
  FBridgesLoaded := False;
  InitializeCriticalSection(FBridgesLock);
end;

class destructor TYutaniPiperTTS.ClassDestroy;
begin
  // The LoadLibraryExW handles are intentionally NOT freed: instances may
  // still be alive, and the resolved GetProcAddress pointers point into
  // these modules. Instances release their TTS via their bridge's
  // Shutdown in their own destructor. Windows frees the modules at
  // process exit. (Both bridges stay loaded side by side; their separate
  // onnxruntime DLLs are refcounted per module.)
  FBridgeV1.Module := 0;
  FBridgeV2.Module := 0;
  FBridgesLoaded := False;
  DeleteCriticalSection(FBridgesLock);
end;

{ Loads ONE bridge generation from a full DLL path. Uses
  LoadLibraryExW with LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR (the DLL's own
  folder) or LOAD_LIBRARY_SEARCH_DEFAULT_DIRS (system dirs + application
  dir) - WITHOUT the standard search path. That way the v1 bridge in
  sherpa\ resolves ITS sherpa-onnx-c-api.dll / onnxruntime.dll v1.13.8
  from sherpa\, and the v2 bridge in sherpa_v2\ resolves ITS v2.0.3
  runtime (sherpa-onnx-c-api-v2.dll + onnxruntime.dll) from sherpa_v2\ -
  both can be loaded in the same process without version collisions,
  independent of SetDllDirectory or the current working directory. }

class procedure TYutaniPiperTTS.LoadBridge(var ABridge: TBridgeState;
  const ADllName: string);
const
  LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR = $00000100;
  LOAD_LIBRARY_SEARCH_DEFAULT_DIRS = $00001000;
var
  FullPath: string;
  OldMode: Cardinal;
begin
  ABridge.Available := False;
  ABridge.Module := 0;
  ABridge.Init := nil;
  ABridge.Generate := nil;
  ABridge.FreeSamples := nil;
  ABridge.Shutdown := nil;
  ABridge.VersionProc := nil;
  // ---- optional extended v2 exports: cleared first, resolved below ----
  ABridge.GetNumSpeakers := nil;
  ABridge.GetSampleRate := nil;
  ABridge.GetDetectedArch := nil;
  ABridge.GetModelLang := nil;
  ABridge.GetLastError := nil;
  ABridge.SetProvider := nil;
  ABridge.SetArchHint := nil;
  ABridge.SetRuleFiles := nil;
  ABridge.SetLang := nil;
  ABridge.SetExtraJson := nil;
  ABridge.SetNumSteps := nil;
  ABridge.SetReferenceAudio := nil;
  ABridge.SetCloneParams := nil;
  ABridge.GenerateEx := nil;
  ABridge.Version := '';
  ABridge.Status := '';

  FullPath := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + ADllName;

  if not FileExists(FullPath) then
  begin
    ABridge.Status := Format('"%s" not found next to the EXE.', [ADllName]);
    Exit;
  end;

  OldMode := SetErrorMode(SEM_FAILCRITICALERRORS);
  try
    ABridge.Module := LoadLibraryExW(PChar(FullPath), 0,
      LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR or LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
  finally
    SetErrorMode(OldMode);
  end;

  if ABridge.Module = 0 then
  begin
    { Loading also pulls in the runtime DLLs through the bridge's static
      imports - a failure here usually means one of THEM is missing in the
      bridge folder or has the wrong version. The v1 bridge needs
      sherpa-onnx-c-api.dll (v1.13.8) in sherpa\, the v2 bridge needs
      sherpa-onnx-c-api-v2.dll (v2.0.3, renamed from
      sherpa-onnx-c-api.dll to avoid the Win32 module-name collision with
      the v1.13.8 DLL) and onnxruntime.dll in sherpa_v2\. }
    ABridge.Status := Format('"%s" not loadable (Win32 error %d) - check that ' +
      'sherpa-onnx-c-api.dll (v1) / sherpa-onnx-c-api-v2.dll (v2) and ' +
      'onnxruntime.dll sit NEXT TO IT in the same folder and match its version.',
      [ADllName, GetLastError]);
    Exit;
  end;

  { Both generations export the IDENTICAL 5 core symbols. These are the
    only MANDATORY exports - a bridge without them is rejected. }
  ABridge.VersionProc := TSherpaBridgeVersionProc(GetProcAddress(ABridge.Module, 'SherpaBridge_Version'));
  ABridge.Init := TSherpaBridgeInitProc(GetProcAddress(ABridge.Module, 'SherpaBridge_Init'));
  ABridge.Generate := TSherpaBridgeGenerateProc(GetProcAddress(ABridge.Module, 'SherpaBridge_Generate'));
  ABridge.FreeSamples := TSherpaBridgeFreeSamplesProc(GetProcAddress(ABridge.Module, 'SherpaBridge_FreeSamples'));
  ABridge.Shutdown := TSherpaBridgeShutdownProc(GetProcAddress(ABridge.Module, 'SherpaBridge_Shutdown'));

  if (not Assigned(ABridge.VersionProc)) or (not Assigned(ABridge.Init)) or
     (not Assigned(ABridge.Generate)) or (not Assigned(ABridge.FreeSamples)) or
     (not Assigned(ABridge.Shutdown)) then
  begin
    ABridge.Status := Format('"%s" does not export the full bridge API ' +
      '(SherpaBridge_Init/_Generate/_FreeSamples/_Shutdown/_Version).', [ADllName]);
    ABridge.Module := 0; // treat as unavailable; the module stays loaded (harmless)
    Exit;
  end;

  { ---- OPTIONAL extended v2 exports -------------------------------------
    Resolved one by one via GetProcAddress; a v1 bridge or an older /
    minimal v2 DLL simply leaves them nil. LoadBridge NEVER fails because
    of a missing extended export - every call site checks Assigned() first,
    which keeps the host 100% backwards compatible. }
  ABridge.GetNumSpeakers := TSherpaBridgeGetNumSpeakersProc(GetProcAddress(ABridge.Module, 'SherpaBridge_GetNumSpeakers'));
  ABridge.GetSampleRate := TSherpaBridgeGetSampleRateProc(GetProcAddress(ABridge.Module, 'SherpaBridge_GetSampleRate'));
  ABridge.GetDetectedArch := TSherpaBridgeGetDetectedArchProc(GetProcAddress(ABridge.Module, 'SherpaBridge_GetDetectedArch'));
  ABridge.GetModelLang := TSherpaBridgeGetModelLangProc(GetProcAddress(ABridge.Module, 'SherpaBridge_GetModelLang'));
  ABridge.GetLastError := TSherpaBridgeGetLastErrorProc(GetProcAddress(ABridge.Module, 'SherpaBridge_GetLastError'));
  ABridge.SetProvider := TSherpaBridgeSetProviderProc(GetProcAddress(ABridge.Module, 'SherpaBridge_SetProvider'));
  ABridge.SetArchHint := TSherpaBridgeSetArchHintProc(GetProcAddress(ABridge.Module, 'SherpaBridge_SetArchHint'));
  ABridge.SetRuleFiles := TSherpaBridgeSetRuleFilesProc(GetProcAddress(ABridge.Module, 'SherpaBridge_SetRuleFiles'));
  ABridge.SetLang := TSherpaBridgeSetLangProc(GetProcAddress(ABridge.Module, 'SherpaBridge_SetLang'));
  ABridge.SetExtraJson := TSherpaBridgeSetExtraJsonProc(GetProcAddress(ABridge.Module, 'SherpaBridge_SetExtraJson'));
  ABridge.SetNumSteps := TSherpaBridgeSetNumStepsProc(GetProcAddress(ABridge.Module, 'SherpaBridge_SetNumSteps'));
  ABridge.SetReferenceAudio := TSherpaBridgeSetReferenceAudioProc(GetProcAddress(ABridge.Module, 'SherpaBridge_SetReferenceAudio'));
  ABridge.SetCloneParams := TSherpaBridgeSetCloneParamsProc(GetProcAddress(ABridge.Module, 'SherpaBridge_SetCloneParams'));
  ABridge.GenerateEx := TSherpaBridgeGenerateExProc(GetProcAddress(ABridge.Module, 'SherpaBridge_GenerateEx'));

  { The version string stays DLL-owned; copy it immediately. Any
    exception (never-initialized DLL entry etc.) -> 'unknown'. }
  try
    ABridge.Version := string(AnsiString(ABridge.VersionProc()));
  except
    ABridge.Version := 'unknown (version call failed)';
  end;
  ABridge.Available := True;
end;

class procedure TYutaniPiperTTS.EnsureBridgesLoaded;
begin
  if FBridgesLoaded then
    Exit;
  EnterCriticalSection(FBridgesLock);
  try
    if FBridgesLoaded then
      Exit;

    // Both bridges are loaded independently by FULL PATH; each resolves
    // its own runtime DLLs from its own folder (see LoadBridge). A missing
    // or broken v2 bridge does NOT stop the v1 bridge (and vice versa).
    LoadBridge(FBridgeV1, SHERPA_DIR_V1 + '\' + SHERPA_BRIDGE_DLL_V1);
    LoadBridge(FBridgeV2, SHERPA_DIR_V2 + '\' + SHERPA_BRIDGE_DLL_V2);

    FBridgesLoaded := True;
  finally
    LeaveCriticalSection(FBridgesLock);
  end;
end;

class function TYutaniPiperTTS.BridgeV1Available: Boolean;
begin
  EnsureBridgesLoaded;
  Result := FBridgeV1.Available;
end;

class function TYutaniPiperTTS.BridgeV2Available: Boolean;
begin
  EnsureBridgesLoaded;
  Result := FBridgeV2.Available;
end;

function SherpaTtsBridgeV1Available: Boolean;
begin
  TYutaniPiperTTS.EnsureBridgesLoaded;
  Result := TYutaniPiperTTS.FBridgeV1.Available;
end;

function SherpaTtsBridgeV2Available: Boolean;
begin
  TYutaniPiperTTS.EnsureBridgesLoaded;
  Result := TYutaniPiperTTS.FBridgeV2.Available;
end;

function SherpaTtsBridgeV1Status: string;
begin
  TYutaniPiperTTS.EnsureBridgesLoaded;
  Result := TYutaniPiperTTS.FBridgeV1.Status;
end;

function SherpaTtsBridgeV2Status: string;
begin
  TYutaniPiperTTS.EnsureBridgesLoaded;
  Result := TYutaniPiperTTS.FBridgeV2.Status;
end;

function SherpaTtsBridgeV1Version: string;
begin
  TYutaniPiperTTS.EnsureBridgesLoaded;
  Result := TYutaniPiperTTS.FBridgeV1.Version;
end;

function SherpaTtsBridgeV2Version: string;
begin
  TYutaniPiperTTS.EnsureBridgesLoaded;
  Result := TYutaniPiperTTS.FBridgeV2.Version;
end;

{##############################################################################}
{# Custom ma_data_source callbacks (called from the MiniAudio mixer thread)    #}
{##############################################################################}

function TtsDsRead(pDS: Pointer; pFramesOut: Pointer; frameCount: UInt64; pFramesRead: PUInt64): Integer; cdecl;
{ Feeds samples from the ring buffer. IMPORTANT: never reports the end of the
  stream - missing frames are delivered as silence so the permanent voice
  sound keeps playing (miniaudio treats "0 frames read" as end-of-stream and
  would stop the sound otherwise). }
var
  DS: PYutaniTtsDataSource;
  TTS: TYutaniPiperTTS;
  Frames, Avail, Chunk, Src, Done, Cap: Integer;
  Dst: PSingle;
begin
  DS := PYutaniTtsDataSource(pDS);
  TTS := TYutaniPiperTTS(DS^.Owner);
  Frames := Integer(frameCount);
  Dst := PSingle(pFramesOut);

  if Frames > 0 then
    FillChar(Dst^, Frames * SizeOf(Single), 0); // default: silence

  EnterCriticalSection(TTS.FPlayLock);
  try
    Avail := Integer(TTS.FTotalAppended - TTS.FTotalRead); // frames (mono)
    if Avail > Frames then
      Avail := Frames;
    if (Avail > 0) and (Length(TTS.FSamples) > 0) then
    begin
      // copy out (ring); may wrap at the end of the storage array
      Cap := Length(TTS.FSamples);
      Src := Integer(TTS.FTotalRead mod UInt64(Cap));
      Done := 0;
      while Done < Avail do
      begin
        Chunk := Cap - Src;
        if Chunk > Avail - Done then
          Chunk := Avail - Done;
        Move(TTS.FSamples[Src], (Dst + Done)^, Chunk * SizeOf(Single));
        TTS.FTotalRead := TTS.FTotalRead + UInt64(Chunk);
        Done := Done + Chunk;
        Src := 0;
      end;
    end;
    // smoothed RMS envelope for the mouth (attack fast, release slow)
    TTS.UpdateAmplitude(Dst, Frames);
  finally
    LeaveCriticalSection(TTS.FPlayLock);
  end;

  { pFramesRead may be nil (miniaudio calls the reader with a NULL out
    counter in some paths) - writing through it would AV instantly. }
  if pFramesRead <> nil then
    pFramesRead^ := frameCount; // ALWAYS the requested count
  Result := MA_SUCCESS;         // never MA_AT_END
end;

function TtsDsSeek(pDS: Pointer; frameIndex: UInt64): Integer; cdecl;
begin
  Result := MA_NOT_IMPLEMENTED;
end;

function TtsDsGetDataFormat(pDS: Pointer; pFormat: PCardinal; pChannels: PCardinal; pSampleRate: PCardinal; pChannelMap: Pointer; channelMapCap: NativeUInt): Integer; cdecl;
var
  DS: PYutaniTtsDataSource;
  TTS: TYutaniPiperTTS;
begin
  DS := PYutaniTtsDataSource(pDS);
  TTS := TYutaniPiperTTS(DS^.Owner);
  if pFormat <> nil then
    pFormat^ := MA_FORMAT_F32;
  if pChannels <> nil then
    pChannels^ := 1; // mono
  if pSampleRate <> nil then
    pSampleRate^ := Cardinal(TTS.FDataSourceSampleRate);
  if (pChannelMap <> nil) and (channelMapCap > 0) then
    PCardinal(pChannelMap)^ := 1; // MA_CHANNEL_MONO
  Result := MA_SUCCESS;
end;

function TtsDsGetCursor(pDS: Pointer; pCursor: PUInt64): Integer; cdecl;
var
  DS: PYutaniTtsDataSource;
  TTS: TYutaniPiperTTS;
begin
  DS := PYutaniTtsDataSource(pDS);
  TTS := TYutaniPiperTTS(DS^.Owner);
  if pCursor <> nil then
    pCursor^ := TTS.FTotalRead;
  Result := MA_SUCCESS;
end;

function TtsDsGetLength(pDS: Pointer; pLength: PUInt64): Integer; cdecl;
begin
  if pLength <> nil then
    pLength^ := 0; // unknown / endless
  Result := MA_NOT_IMPLEMENTED;
end;

function TtsDsSetLooping(pDS: Pointer; isLooping: Integer): Integer; cdecl;
begin
  Result := MA_SUCCESS; // accepted, ignored
end;

var
  // Single shared vtable - state lives in the data source object.
  GTtsDataSourceVtable: TMaDataSourceVtable;

{##############################################################################}
{# TYutaniPiperTTS                                                            #}
{##############################################################################}

constructor TYutaniPiperTTS.Create;
begin
  inherited Create;

  FEngineKind := tekUninitialized;
  FActiveBridge := nil; // assigned by SetupPiperVoice / SetupSupertonicVoice / SetupKokoroVoice
  FEngine := nil;
  FSound := nil;
  FDataSourceSampleRate := 22050; // piper default, corrected in SetupPiperVoice

  FShutdown := False;
  FCancelSpeak := False;
  FCancelEpoch := 0;
  FSpeaking := False;
  FAmplitude := 0.0;

  InitializeCriticalSection(FQueueLock);
  FQueue := TStringList.Create;

  InitializeCriticalSection(FPlayLock);
  SetLength(FSamples, 262144);
  FTotalAppended := 0;
  FTotalRead := 0;

  // Piper defaults (see sherpa-onnx piper examples)
  FModelPath := '';
  FLexiconPath := '';
  FTokensPath := '';
  FEspeakDataDir := '';
  FDictDir := '';
  FRuleFsts := '';
  FRuleFars := '';
  FNoiseScale := PIPER_DEFAULT_NOISE_SCALE;
  FNoiseScaleW := PIPER_DEFAULT_NOISE_SCALE_W;
  FLengthScale := PIPER_DEFAULT_LENGTH_SCALE;
  FNumThreads := PIPER_DEFAULT_NUM_THREADS;
  FDebug := 1;
  FProvider := 'cpu';
  FMaxNumSentences := PIPER_DEFAULT_MAX_SENTENCES;
  FSilenceScale := PIPER_DEFAULT_SILENCE_SCALE;
  FSpeakerId := 0;
  FSpeed := 1.0;
  FSapiRate := 0;
  FSapiVolume := 100;

  // extended v2 option defaults
  FLanguage := 'en';      // Supertonic's documented default language
  FExtraJson := '';
  FNumSteps := 5;         // flow-matching default (Supertonic / ZipVoice / PocketTTS)
  FArchHint := '';        // '' = let the v2 bridge auto-detect
  FDetectedArch := '';
  FNumSpeakers := 0;
  FModelLang := '';

  FWakeup := CreateEvent(nil, False, False, nil);

  // data source: static vtable + base defaults
  FillChar(GTtsDataSourceVtable, SizeOf(GTtsDataSourceVtable), 0);
  GTtsDataSourceVtable.onRead := TtsDsRead;
  GTtsDataSourceVtable.onSeek := TtsDsSeek;
  GTtsDataSourceVtable.onGetDataFormat := TtsDsGetDataFormat;
  GTtsDataSourceVtable.onGetCursor := TtsDsGetCursor;
  GTtsDataSourceVtable.onGetLength := TtsDsGetLength;
  GTtsDataSourceVtable.onSetLooping := TtsDsSetLooping;
  GTtsDataSourceVtable.flags := 0; // range/loop handled by miniaudio defaults

  FillChar(FDataSource, SizeOf(FDataSource), 0);
  FDataSource.Base.vtable := @GTtsDataSourceVtable;
  FDataSource.Base.rangeBegInFrames := 0;
  FDataSource.Base.rangeEndInFrames := UInt64(-1); // unranged
  FDataSource.Base.loopBegInFrames := 0;
  FDataSource.Base.loopEndInFrames := UInt64(-1);
  FDataSource.Base.isLooping := 0;
  FDataSource.Owner := Self;

  FWorker := TYutaniTtsWorkerThread.Create(Self);
end;

destructor TYutaniPiperTTS.Destroy;
begin
  // stop the worker first (it references us)
  FShutdown := True;
  SetEvent(FWakeup);
  if FWorker <> nil then
  begin
    FWorker.Terminate;
    FWorker.WaitFor;
    FreeAndNil(FWorker);
  end;

  // free the MiniAudio voice sound (must happen on the engine thread; the
  // class contract says the owner destroys the engine AFTER the TTS object)
  if FSound <> nil then
  begin
    ma_sound_uninit(FSound);
    FreeMem(FSound);
    FSound := nil;
  end;

  { Release the bridge TTS (frees the sherpa-onnx objects inside the FPC
    DLL of the ACTIVE bridge generation). FActiveBridge is nil when no
    bridge was ever initialized - setup fell back to SAPI in that case,
    so there is simply nothing to shut down. try..except still guards
    against a bridge-internal error. }
  if FEngineKind = tekSherpaPiper then
  begin
    if (FActiveBridge <> nil) and Assigned(FActiveBridge^.Shutdown) then
    begin
      try
        FActiveBridge^.Shutdown();
      except
        // bridge-internal error - the module is freed at process exit
      end;
    end;
  end;

  if FWakeup <> 0 then
  begin
    CloseHandle(FWakeup);
    FWakeup := 0;
  end;

  FreeAndNil(FQueue);
  DeleteCriticalSection(FQueueLock);
  DeleteCriticalSection(FPlayLock);

  inherited;
end;

function TYutaniPiperTTS.GetSampleRate: Integer;
begin
  Result := FDataSourceSampleRate;
end;

procedure TYutaniPiperTTS.SetModelPath(const Value: string);
begin
  FModelPath := Value;
end;

procedure TYutaniPiperTTS.SetLanguage(const Value: string);
begin
  FLanguage := Value;
  // Push to the ACTIVE bridge immediately when a bridge voice is active.
  // SherpaBridge_SetLang is read by Generate (Supertonic injects
  // {"lang":"..."}), so the language can be changed BETWEEN Speak() calls.
  // Skipped silently when no bridge voice is active or the export is
  // missing (v1 bridge / minimal v2 DLL) - Setup* re-pushes it at Init.
  if (FActiveBridge <> nil) and (FActiveBridge^.Available) and
     Assigned(FActiveBridge^.SetLang) then
  begin
    try
      if FLanguage = '' then
        FActiveBridge^.SetLang(nil)
      else
        FActiveBridge^.SetLang(PAnsiChar(AnsiString(UTF8Encode(FLanguage))));
    except
      // optional export failed - keep the local value, Init re-pushes it
    end;
  end;
end;

procedure TYutaniPiperTTS.SetExtraJson(const Value: string);
begin
  FExtraJson := Value;
  // Same pattern as SetLanguage: push immediately so the value applies to
  // the very next Generate call. Skipped when the export is unavailable.
  if (FActiveBridge <> nil) and (FActiveBridge^.Available) and
     Assigned(FActiveBridge^.SetExtraJson) then
  begin
    try
      if FExtraJson = '' then
        FActiveBridge^.SetExtraJson(nil)
      else
        FActiveBridge^.SetExtraJson(PAnsiChar(AnsiString(UTF8Encode(FExtraJson))));
    except
      // optional export failed - keep the local value, Init re-pushes it
    end;
  end;
end;

procedure TYutaniPiperTTS.SetNumSteps(Value: Integer);
begin
  if Value > 0 then
    FNumSteps := Value
  else
    FNumSteps := 5; // documented flow-model default
  // Push immediately: NumSteps applies per Generate call, not per Init.
  if (FActiveBridge <> nil) and (FActiveBridge^.Available) and
     Assigned(FActiveBridge^.SetNumSteps) then
  begin
    try
      FActiveBridge^.SetNumSteps(FNumSteps);
    except
      // optional export failed - keep the local value
    end;
  end;
end;

function TYutaniPiperTTS.GetLastBridgeError: string;
begin
  // Ask the ACTIVE bridge for its last human-readable error. The DLL owns
  // the returned pointer only until its next state change, so the text is
  // copied into a Delphi string immediately.
  Result := '';
  if (FActiveBridge <> nil) and (FActiveBridge^.Available) and
     Assigned(FActiveBridge^.GetLastError) then
  begin
    try
      Result := string(AnsiString(FActiveBridge^.GetLastError()));
    except
      Result := '';
    end;
  end;
end;

function TYutaniPiperTTS.GetDetectedArch: string;
begin
  // Cached right after the successful Init in InitOnBridge - calling the
  // getter live would return the same value anyway (the arch cannot
  // change while the model stays loaded), and the cache also works when
  // only the field could be filled.
  Result := FDetectedArch;
end;

function TYutaniPiperTTS.GetNumSpeakers: Integer;
begin
  // Cached right after the successful Init in InitOnBridge.
  Result := FNumSpeakers;
end;

function TYutaniPiperTTS.SetReferenceAudio(const ARefWavPath, ARefText: string): Boolean;
var
  PathBuf, TextBuf: AnsiString;
begin
  // Zero-shot voice cloning (ZipVoice / PocketTTS). Needs the ACTIVE v2
  // bridge and its optional SetReferenceAudio export; passing '' for both
  // arguments clears the reference (the bridge then uses the model's own
  // voice again).
  Result := False;
  if (FActiveBridge = nil) or (not FActiveBridge^.Available) or
     (not Assigned(FActiveBridge^.SetReferenceAudio)) then
  begin
    DoError('SetReferenceAudio: no active v2 bridge with the SetReferenceAudio export ' +
      '(loaded bridge is v1 or an older v2 DLL, or no voice is initialized).');
    Exit;
  end;

  // Convert once into buffers that stay alive for the duration of the call.
  if ARefWavPath = '' then
  begin
    PathBuf := '';
    TextBuf := '';
  end
  else
  begin
    PathBuf := AnsiString(UTF8Encode(StringReplace(ARefWavPath, '\', '/', [rfReplaceAll])));
    TextBuf := AnsiString(UTF8Encode(ARefText));
  end;

  try
    if PathBuf = '' then
      // clear the reference (nil path, nil text)
      Result := FActiveBridge^.SetReferenceAudio(nil, nil) <> 0
    else
      Result := FActiveBridge^.SetReferenceAudio(PAnsiChar(PathBuf), PAnsiChar(TextBuf)) <> 0;
  except
    on E: Exception do
    begin
      DoError('SetReferenceAudio raised (' + E.Message + ').');
      Exit;
    end;
  end;

  if not Result then
  begin
    // attach the bridge's own explanation when available
    if Assigned(FActiveBridge^.GetLastError) then
    begin
      try
        DoError('SetReferenceAudio failed. Bridge: ' +
          string(AnsiString(FActiveBridge^.GetLastError())));
        Exit;
      except
        // getter failed - fall through to the generic message
      end;
    end;
    DoError('SetReferenceAudio failed (reference wave not found, unreadable or empty).');
  end;
end;

procedure TYutaniPiperTTS.SetCloneParams(AFeatScale, ATShift, ATargetRms, AGuidanceScale: Single);
begin
  // ZipVoice tuning parameters for the NEXT Init - call before Setup*.
  // Silently skipped when the active bridge does not export it.
  if (FActiveBridge <> nil) and (FActiveBridge^.Available) and
     Assigned(FActiveBridge^.SetCloneParams) then
  begin
    try
      FActiveBridge^.SetCloneParams(AFeatScale, ATShift, ATargetRms, AGuidanceScale);
    except
      // optional export failed - the documented defaults stay in effect
    end;
  end;
  // No local fields: the values only matter inside the bridge's next Init
  // call, and the component would have to replay them after every bridge
  // reload otherwise. A host that re-inits simply calls this again.
end;

procedure TYutaniPiperTTS.UpdateAmplitude(const ABuffer: PSingle; AFrames: Integer);
{ Called from the data source read (mixer thread), inside FPlayLock.
  Computes a smoothed RMS envelope over the mixed output frames. }
const
  ATTACK = 0.55;  // fast open
  RELEASE = 0.12; // slow close
var
  I: Integer;
  Sum: Double;
  Rms, Target: Single;
begin
  if (ABuffer = nil) or (AFrames <= 0) then
  begin
    FAmplitude := FAmplitude * (1.0 - RELEASE);
    Exit;
  end;

  Sum := 0.0;
  for I := 0 to AFrames - 1 do
    Sum := Sum + ABuffer[I] * ABuffer[I];
  Rms := Sqrt(Sum / AFrames);

  // normalize: piper voices rarely exceed ~0.35 RMS on speech
  Target := Min(1.0, Rms * 3.0);

  if Target > FAmplitude then
    FAmplitude := FAmplitude + (Target - FAmplitude) * ATTACK
  else
    FAmplitude := FAmplitude + (Target - FAmplitude) * RELEASE;
end;

procedure TYutaniPiperTTS.WorkerAppendSamples(const ASamples: PSingle; ACount: Integer; ASampleRate: Integer);
{ Worker thread: appends generated samples to the ring buffer, growing it as
  needed. Ring positions are derived from the absolute counters
  (FTotalAppended / FTotalRead), so reader and writer stay consistent without
  separate index bookkeeping. Samples at a different rate than the data
  source rate are rejected with an OnError note (piper always generates the
  model's fixed rate, so in practice this never triggers). }
var
  Used, Needed, Chunk, Offs, Dst: Integer;
begin
  if (ASamples = nil) or (ACount <= 0) then
    Exit;

  if ASampleRate <> FDataSourceSampleRate then
  begin
    DoError(Format('TTS sample rate %d does not match data source rate %d - ' + 'call SetupPiperVoice before AttachEngine.', [ASampleRate, FDataSourceSampleRate]));
    Exit;
  end;

  EnterCriticalSection(FPlayLock);
  try
    Used := Integer(FTotalAppended - FTotalRead);

    // capacity: used data + the new utterance + 50% headroom, 4096-aligned
    Needed := (((Used + ACount) * 3) div 2 + 4095) and not 4095;
    if Needed < 8192 then
      Needed := 8192;
    if Needed > Length(FSamples) then
      SetLength(FSamples, Needed);
    if Length(FSamples) = 0 then
      Exit; // out of memory guard (SetLength failed silently)

    // copy in (ring); the buffer always has room because it was sized above
    Offs := 0;
    while Offs < ACount do
    begin
      Dst := Integer(FTotalAppended mod UInt64(Length(FSamples)));
      Chunk := Length(FSamples) - Dst;
      if Chunk > ACount - Offs then
        Chunk := ACount - Offs;
      Move((ASamples + Offs)^, FSamples[Dst], Chunk * SizeOf(Single));
      FTotalAppended := FTotalAppended + UInt64(Chunk);
      Offs := Offs + Chunk;
    end;
  finally
    LeaveCriticalSection(FPlayLock);
  end;
end;

procedure TYutaniPiperTTS.WorkerClearBuffer;
begin
  EnterCriticalSection(FPlayLock);
  try
    FTotalAppended := 0;
    FTotalRead := 0;
    SetLength(FSamples, 0);
    FAmplitude := 0.0;
  finally
    LeaveCriticalSection(FPlayLock);
  end;
end;

function TYutaniPiperTTS.WorkerDrained: Boolean;
begin
  EnterCriticalSection(FPlayLock);
  try
    Result := FTotalAppended = FTotalRead;
  finally
    LeaveCriticalSection(FPlayLock);
  end;
end;

procedure TYutaniPiperTTS.WorkerSetSpeaking(AValue: Boolean);
begin
  FSpeaking := AValue;
end;

procedure TYutaniPiperTTS.WorkerFireStart(const AText: string);
begin
  if Assigned(FOnSpeakStart) then
    FOnSpeakStart(Self, AText);
end;

procedure TYutaniPiperTTS.WorkerFireEnd(const AText: string);
begin
  if Assigned(FOnSpeakEnd) then
    FOnSpeakEnd(Self, AText);
end;

procedure TYutaniPiperTTS.DoError(const AMsg: string);
begin
  if Assigned(FOnError) then
    FOnError(Self, AMsg);
end;

procedure TYutaniPiperTTS.DoFallback(const AReason: string);
begin
  if Assigned(FOnFallback) then
    FOnFallback(Self, AReason);
end;

{##############################################################################}
{# Setup / engine attach / public speak API                                   #}
{##############################################################################}

function ToAnsiBuffer(const S: string; out Buffer: AnsiString): PAnsiChar;
{ Converts a Delphi string to a UTF-8 AnsiString; returns nil for '' so we
  can pass clean NULL pointers to the C API. }
begin
  if S = '' then
  begin
    Buffer := '';
    Result := nil;
  end
  else
  begin
    Buffer := AnsiString(UTF8Encode(S));
    Result := PAnsiChar(Buffer);
  end;
end;

{ Routes a model path to the bridge generation that can run it.
  v2 (sherpa_v2 bridge, sherpa-onnx v2.0.3) when ANY of:
    - the path contains the 'sherpa_v2\' folder
    - 'supertonic' / 'matcha' / 'kokoro' / 'kitten' / 'zipvoice' / 'pocket'
      occurs in the path
    - the model FOLDER contains one of the v2 markers: voices.bin,
      tts.json, duration_predictor*.onnx, vocos*.onnx, lm_flow*.onnx
      (PocketTTS), or the ZipVoice trio encoder*.onnx + decoder*.onnx +
      vocoder*.onnx
  v1 (sherpa bridge, sherpa-onnx v1.13.8) otherwise (classic Piper/VITS
  with tokens.txt + espeak-ng-data or lexicon). }

function ModelNeedsV2Bridge(const AModelPath: string): Boolean;
var
  Lower: string;
  Dir: string;
  SR: TSearchRec;
  HasEnc, HasDec, HasVoc: Boolean;
begin
  Result := True; // marker loops below only CLEAR the result
  Lower := LowerCase(AModelPath);

  if Pos('\sherpa_v2\', Lower) > 0 then
    Exit;
  if (Pos('supertonic', Lower) > 0) or (Pos('matcha', Lower) > 0) or
     (Pos('kokoro', Lower) > 0) or (Pos('kitten', Lower) > 0) or
     (Pos('zipvoice', Lower) > 0) or (Pos('pocket', Lower) > 0) then
    Exit;

  Dir := IncludeTrailingPathDelimiter(ExtractFileDir(AModelPath));
  if DirectoryExists(Dir) then
  begin
    if FileExists(Dir + 'voices.bin') or FileExists(Dir + 'tts.json') then
      Exit;

    // PocketTTS marker: lm_flow*.onnx
    if FindFirst(Dir + 'lm_flow*.onnx', faAnyFile, SR) = 0 then
    begin
      System.SysUtils.FindClose(SR);
      Exit;
    end;

    // Supertonic marker: duration_predictor*.onnx
    if FindFirst(Dir + 'duration_predictor*.onnx', faAnyFile, SR) = 0 then
    begin
      System.SysUtils.FindClose(SR);
      Exit;
    end;

    // Matcha marker: vocos*.onnx
    if FindFirst(Dir + 'vocos*.onnx', faAnyFile, SR) = 0 then
    begin
      System.SysUtils.FindClose(SR);
      Exit;
    end;

    // ZipVoice marker: the encoder + decoder + vocoder trio (all three
    // present; PocketTTS was already handled by lm_flow above)
    HasEnc := False;
    HasDec := False;
    HasVoc := False;
    if FindFirst(Dir + 'encoder*.onnx', faAnyFile, SR) = 0 then
    begin
      HasEnc := True;
      System.SysUtils.FindClose(SR);
    end;
    if FindFirst(Dir + 'decoder*.onnx', faAnyFile, SR) = 0 then
    begin
      HasDec := True;
      System.SysUtils.FindClose(SR);
    end;
    if FindFirst(Dir + 'vocoder*.onnx', faAnyFile, SR) = 0 then
    begin
      HasVoc := True;
      System.SysUtils.FindClose(SR);
    end;
    if HasEnc and HasDec and HasVoc then
      Exit;
  end;

  Result := False;
end;

{ Shared tail of all three Setup* methods. Sequence:

  1. Push the extended v2 options into the bridge (each one only when the
     DLL exports it - SetProvider, SetArchHint, SetRuleFiles(RuleFsts +
     RuleFars), SetLang, SetExtraJson, SetNumSteps). They configure the
     NEXT SherpaBridge_Init, so they must go in BEFORE the Init call.
     A v1 bridge or a minimal v2 DLL simply skips them.
  2. Call Init (returns the model sample rate > 0 on success).
  3. Cache the inspection results (DetectedArch / NumSpeakers / ModelLang)
     when the getters exist, for the read-only properties.
  4. On failure, include SherpaBridge_GetLastError() text in the SAPI
     fallback message so the user immediately sees the exact reason.

  Returns True when the sherpa path is active. }

function TYutaniPiperTTS.InitOnBridge(var ABridge: TBridgeState;
  const AModelPath, ATokensPath, AEspeakDataDir, ALexiconPath, ADictDir: string): Boolean;
var
  SampleRate: Integer;
  Reason: string;
  ModelBuf, TokensBuf, DataDirBuf, LexiconBuf, DictDirBuf: AnsiString;
  OptBuf: AnsiString; // scratch buffer for the Set* option strings
  OldDir: string;

  { sherpa-onnx (onnxruntime file IO) prefers forward slashes: a plain
    'C:\models\voice.onnx' can fail deep inside the ORT loader and the
    generate call then fails. One shared normalization; the FileExists /
    DirectoryExists checks above keep the ORIGINAL Delphi backslash
    paths. The bridge expects UTF-8. }

  function FwdUtf8(const S: string; out Buffer: AnsiString): PAnsiChar;
  begin
    if S = '' then
    begin
      Buffer := '';
      Result := nil; // clean NULL for the C API
    end
    else
    begin
      Buffer := AnsiString(UTF8Encode(StringReplace(S, '\', '/', [rfReplaceAll])));
      Result := PAnsiChar(Buffer);
    end;
  end;

begin
  Result := False;

  if not ABridge.Available then
  begin
    FEngineKind := tekSapi;
    DoFallback(ABridge.Status);
    Exit; // False -> caller knows SAPI is active
  end;

  // --- 1. push the extended v2 options (all optional, all pre-Init) -------
  // Every export is guarded by Assigned(): a v1 bridge or an older v2 DLL
  // without the extended exports keeps working exactly as before - the
  // option is simply skipped. The buffers must stay alive until each call
  // returns, hence the shared OptBuf scratch (used strictly sequentially).
  try
    if (FProvider <> '') and Assigned(ABridge.SetProvider) then
      ABridge.SetProvider(PAnsiChar(AnsiString(UTF8Encode(FProvider))));

    if Assigned(ABridge.SetArchHint) then
    begin
      OptBuf := AnsiString(UTF8Encode(FArchHint));
      if OptBuf = '' then
        ABridge.SetArchHint(nil)   // '' = auto-detect
      else
        ABridge.SetArchHint(PAnsiChar(OptBuf));
    end;

    if Assigned(ABridge.SetRuleFiles) then
    begin
      // one export carries BOTH the RuleFsts and the RuleFars list
      ABridge.SetRuleFiles(PAnsiChar(AnsiString(UTF8Encode(FRuleFsts))),
        PAnsiChar(AnsiString(UTF8Encode(FRuleFars))));
    end;

    if Assigned(ABridge.SetLang) then
    begin
      OptBuf := AnsiString(UTF8Encode(FLanguage));
      if OptBuf = '' then
        ABridge.SetLang(nil)
      else
        ABridge.SetLang(PAnsiChar(OptBuf));
    end;

    if Assigned(ABridge.SetExtraJson) then
    begin
      OptBuf := AnsiString(UTF8Encode(FExtraJson));
      if OptBuf = '' then
        ABridge.SetExtraJson(nil)
      else
        ABridge.SetExtraJson(PAnsiChar(OptBuf));
    end;

    if Assigned(ABridge.SetNumSteps) then
      ABridge.SetNumSteps(FNumSteps);
  except
    // A broken optional setter must never abort the setup - Init below is
    // the authoritative step; the worst case is the option being ignored.
  end;

  // --- 2. init the TTS inside the bridge ---
  // Init builds the sherpa-onnx config internally and returns the model
  // sample rate (> 0) on success. The v2 bridge auto-detects the model
  // architecture (Supertonic / PocketTTS / ZipVoice / Kokoro / KittenTTS /
  // Matcha) from ModelPath. Any exception here (model error, onnxruntime
  // mismatch) lands in the SAPI fallback - never crash the avatar. The
  // bridge does its own file IO relative to the current directory, so we
  // switch to the model folder around the call.
  Reason := '';
  FDetectedArch := '';
  FNumSpeakers := 0;
  FModelLang := '';
  OldDir := GetCurrentDir;
  if DirectoryExists(ExtractFileDir(AModelPath)) then
    SetCurrentDir(ExtractFileDir(AModelPath));
  try
    try
      SampleRate := ABridge.Init(
        FwdUtf8(AModelPath, ModelBuf),
        FwdUtf8(ATokensPath, TokensBuf),
        FwdUtf8(AEspeakDataDir, DataDirBuf),
        FwdUtf8(ALexiconPath, LexiconBuf),
        FwdUtf8(ADictDir, DictDirBuf),
        FNoiseScale, FNoiseScaleW, FLengthScale, FSilenceScale,
        FNumThreads, FMaxNumSentences, Ord(FDebug <> 0));
    except
      on E: Exception do
      begin
        SampleRate := 0;
        Reason := 'SherpaBridge_Init raised (' + E.Message + ') - check the bridge DLL and its runtime DLLs in the bridge folder.';
      end;
    end;
  finally
    SetCurrentDir(OldDir);
  end;

  if SampleRate <= 0 then
  begin
    if Reason = '' then
      Reason := 'SherpaBridge_Init failed (returned <= 0) - check the model files / onnxruntime DLL versions.';
    { Ask the bridge WHY it failed (v2 diagnostic export). The DLL-owned
      pointer is copied into a Delphi string immediately; empty when the
      export is missing (v1 / minimal v2 DLL) or the last bridge operation
      succeeded. }
    if Assigned(ABridge.GetLastError) then
    begin
      try
        Reason := Reason + ' Bridge: ' + string(AnsiString(ABridge.GetLastError()));
      except
        // getter crashed - keep the generic reason
      end;
    end;
    FActiveBridge := nil;
    FEngineKind := tekSapi;
    DoFallback(Reason);
    Exit;
  end;

  // --- 3. cache the inspection results for the read-only properties ------
  if Assigned(ABridge.GetDetectedArch) then
  begin
    try
      FDetectedArch := string(AnsiString(ABridge.GetDetectedArch()));
    except
      FDetectedArch := '';
    end;
  end;
  if Assigned(ABridge.GetNumSpeakers) then
  begin
    try
      FNumSpeakers := ABridge.GetNumSpeakers();
    except
      FNumSpeakers := 0;
    end;
  end;
  if Assigned(ABridge.GetModelLang) then
  begin
    try
      FModelLang := string(AnsiString(ABridge.GetModelLang()));
    except
      FModelLang := '';
    end;
  end;

  FActiveBridge := @ABridge;
  FDataSourceSampleRate := SampleRate;
  FEngineKind := tekSherpaPiper;
  Result := True;
end;

function TYutaniPiperTTS.SetupPiperVoice(const AModelPath, ATokensPath, AEspeakDataDir: string; const ALexiconPath, ADictDir: string): Boolean;
begin
  Result := False;

  if FEngineKind <> tekUninitialized then
  begin
    DoError('SetupPiperVoice called twice - create a new TYutaniPiperTTS ' + 'instance to change the voice.');
    Exit;
  end;

  // remember the paths (also used by the properties)
  FModelPath := AModelPath;
  FTokensPath := ATokensPath;
  FEspeakDataDir := AEspeakDataDir;
  FLexiconPath := ALexiconPath;
  FDictDir := ADictDir;

  // --- load both bridges (independent of each other) ---
  EnsureBridgesLoaded;

  // --- route to the right generation -----------------------------------
  // v2 handles everything under sherpa_v2\ and every architecture that
  // is not classic Piper/VITS (Supertonic / Matcha / Kokoro / KittenTTS,
  // detected by folder markers). v1 keeps the classic Piper voices.
  if ModelNeedsV2Bridge(AModelPath) then
  begin
    // --- model files present? (v2: tokens.txt required for Kokoro /
    //     Kitten; the Supertonic bundle files are checked by the bridge) ---
    if (not FileExists(AModelPath)) and (not DirectoryExists(AModelPath)) then
    begin
      FEngineKind := tekSapi;
      DoFallback(Format('v2 model not found: %s', [AModelPath]));
      Exit;
    end;
    Result := InitOnBridge(FBridgeV2, AModelPath, ATokensPath, AEspeakDataDir, ALexiconPath, ADictDir);
    Exit;
  end;

  // --- v1: classic Piper/VITS ---
  if (not FileExists(AModelPath)) or ((ATokensPath <> '') and (not FileExists(ATokensPath))) then
  begin
    FEngineKind := tekSapi;
    DoFallback(Format('Piper model file not found: %s / %s', [AModelPath, ATokensPath]));
    Exit;
  end;
  if (AEspeakDataDir = '') and (ALexiconPath = '') then
  begin
    FEngineKind := tekSapi;
    DoFallback('Either the espeak-ng-data directory or a lexicon file is required.');
    Exit;
  end;
  if (AEspeakDataDir <> '') and (not DirectoryExists(AEspeakDataDir)) then
  begin
    FEngineKind := tekSapi;
    DoFallback(Format('espeak-ng-data directory not found: %s', [AEspeakDataDir]));
    Exit;
  end;

  Result := InitOnBridge(FBridgeV1, AModelPath, ATokensPath, AEspeakDataDir, ALexiconPath, ADictDir);
end;

function TYutaniPiperTTS.SetupSupertonicVoice(const ASupertonicPath: string): Boolean;
var
  BundleDir: string;
  MainModel: string;
  SR: TSearchRec;
begin
  Result := False;

  if FEngineKind <> tekUninitialized then
  begin
    DoError('SetupSupertonicVoice called twice - create a new TYutaniPiperTTS ' + 'instance to change the voice.');
    Exit;
  end;

  EnsureBridgesLoaded;
  if not FBridgeV2.Available then
  begin
    FEngineKind := tekSapi;
    DoFallback(FBridgeV2.Status);
    Exit;
  end;

  // Resolve file-or-folder: duration_predictor*.onnx / tts.json file
  // path -> containing folder; folder -> itself.
  BundleDir := '';
  if DirectoryExists(ASupertonicPath) then
    BundleDir := ExcludeTrailingPathDelimiter(ASupertonicPath)
  else if FileExists(ASupertonicPath) then
  begin
    if (LowerCase(ExtractFileName(ASupertonicPath)) = 'tts.json') or
       (Pos('duration_predictor', LowerCase(ExtractFileName(ASupertonicPath))) = 1) then
      BundleDir := ExcludeTrailingPathDelimiter(ExtractFileDir(ASupertonicPath));
  end;
  if BundleDir = '' then
  begin
    FEngineKind := tekSapi;
    DoFallback(Format('Not a Supertonic voice bundle: %s (expected the bundle folder or the full path to duration_predictor*.onnx / tts.json).', [ASupertonicPath]));
    Exit;
  end;
  if not FileExists(IncludeTrailingPathDelimiter(BundleDir) + 'tts.json') then
  begin
    FEngineKind := tekSapi;
    DoFallback(Format('tts.json not found in the Supertonic bundle folder: %s', [BundleDir]));
    Exit;
  end;

  { The v2 bridge auto-detects the Supertonic architecture from the model
    path and derives the bundle folder itself (ExtractFilePath /
    IncludeTrailingPathDelimiter on ModelPath). It accepts the full path
    to duration_predictor*.onnx, tts.json OR the folder - we prefer the
    main model file when it exists, else the folder. }
  MainModel := '';
  if FindFirst(IncludeTrailingPathDelimiter(BundleDir) + 'duration_predictor*.onnx', faAnyFile, SR) = 0 then
  begin
    MainModel := IncludeTrailingPathDelimiter(BundleDir) + SR.Name;
    System.SysUtils.FindClose(SR);
  end;
  if MainModel = '' then
    MainModel := BundleDir; // the bridge resolves the folder too

  // remember the path (the worker switches the current dir around calls)
  FModelPath := MainModel;
  FTokensPath := '';
  FEspeakDataDir := '';
  FLexiconPath := '';
  FDictDir := '';

  Result := InitOnBridge(FBridgeV2, MainModel, '', '', '', '');
end;

function TYutaniPiperTTS.SetupKokoroVoice(const AModelPath, ATokensPath: string): Boolean;
begin
  Result := False;

  if FEngineKind <> tekUninitialized then
  begin
    DoError('SetupKokoroVoice called twice - create a new TYutaniPiperTTS ' + 'instance to change the voice.');
    Exit;
  end;

  EnsureBridgesLoaded;
  if not FBridgeV2.Available then
  begin
    FEngineKind := tekSapi;
    DoFallback(FBridgeV2.Status);
    Exit;
  end;

  // Kokoro / KittenTTS: model .onnx + tokens.txt required; voices.bin is
  // discovered by the bridge. No espeak-ng-data, no lexicon.
  if (not FileExists(AModelPath)) or (not FileExists(ATokensPath)) then
  begin
    FEngineKind := tekSapi;
    DoFallback(Format('Kokoro/Kitten model files not found: %s / %s', [AModelPath, ATokensPath]));
    Exit;
  end;

  // remember the paths (the worker switches the current dir around calls)
  FModelPath := AModelPath;
  FTokensPath := ATokensPath;
  FEspeakDataDir := '';
  FLexiconPath := '';
  FDictDir := '';

  Result := InitOnBridge(FBridgeV2, AModelPath, ATokensPath, '', '', '');
end;

procedure TYutaniPiperTTS.AttachEngine(AEngine: ma_engine);
const
  MA_SOUND_FLAG_NONE = 0;
var
  SoundSize: NativeUInt;
  HR: ma_result;
begin
  if AEngine = nil then
  begin
    DoError('AttachEngine: engine pointer is nil');
    Exit;
  end;
  FEngine := AEngine;
  if FEngineKind <> tekSherpaPiper then
    Exit; // SAPI mode does not need the MiniAudio engine

  // The permanent voice sound; MiniAudio4Delphi uses opaque pointers, so we
  // allocate the exact size ourselves. ma_sound_sizeof() can return 0 (or a
  // suspiciously small value) on DLL/build mismatches - GetMem(0) would hand
  // ma_sound_init_from_data_source a zero-byte buffer it happily writes
  // through. Floor at 16 KB, the same safe envelope the capture device uses
  // (sizeof(ma_sound) on Win64 is far below that).
  SoundSize := ma_sound_sizeof();
  if SoundSize < 16384 then
    SoundSize := 16384;
  GetMem(FSound, SoundSize);
  FillChar(FSound^, SoundSize, 0);

  HR := ma_sound_init_from_data_source(FEngine, @FDataSource, MA_SOUND_FLAG_NONE, nil { default group }, FSound);
  if HR <> MA_SUCCESS then
  begin
    DoError(Format('ma_sound_init_from_data_source failed: %d', [HR]));
    FreeMem(FSound);
    FSound := nil;
    Exit;
  end;

  // Permanent sound; never stopped. ma_sound_start is declared as a plain
  // PROCEDURE in MiniAudio4Delphi (no ma_result return available), so the
  // call cannot be checked here - the playback diagnosis in the pipeline
  // (ma_sound_is_playing + WAV probe right after AttachEngine) covers a
  // driver-side failed start instead.
  ma_sound_start(FSound);
end;

procedure TYutaniPiperTTS.Speak(const AText: string);
begin
  if FEngineKind = tekUninitialized then
  begin
    DoError('Speak called before SetupPiperVoice - ignoring.');
    Exit;
  end;
  if AText = '' then
    Exit;

  EnterCriticalSection(FQueueLock);
  try
    FQueue.Add(AText);
  finally
    LeaveCriticalSection(FQueueLock);
  end;
  SetEvent(FWakeup);
end;

procedure TYutaniPiperTTS.StopSpeaking;
begin
  // drop everything queued
  EnterCriticalSection(FQueueLock);
  try
    FQueue.Clear;
  finally
    LeaveCriticalSection(FQueueLock);
  end;

  // signal the running generation to abort + clear the playback buffer
  FCancelSpeak := True;
  Inc(FCancelEpoch);
  WorkerClearBuffer;
end;

function TYutaniPiperTTS.GetIsSpeaking: Boolean;
begin
  EnterCriticalSection(FQueueLock);
  try
    if FQueue.Count > 0 then
      Exit(True);
  finally
    LeaveCriticalSection(FQueueLock);
  end;
  Result := FSpeaking;
end;

end.

