unit Yutani.Audio.Pipeline;
{$POINTERMATH ON}

{==============================================================================*
 *  Yutani.Audio.Demo - complete wiring example for the Yutani audio units
 *------------------------------------------------------------------------------
 *  Version: 1.0
 *
 *  This unit demonstrates how to wire the full voice pipeline of the Yutani
 *  avatar in a console or GUI application:
 *
 *      microphone (MiniAudio capture device)
 *          -> TYutaniVoskSTT.FeedPCM16()          [speech recognition]
 *          -> OnFinalResult / OnPartialResult     [your dialog logic]
 *          -> TYutaniPiperTTS.Speak(reply)        [local TTS + fallback]
 *          -> CurrentAmplitude                    [mouth animation]
 *
 *  Everything runs without a GUI - read the amplitude from your render loop.
 *
 *  Usage (console demo):
 *      uses Yutani.Audio.Demo;
 *      var Pipeline: TYutaniVoicePipeline;
 *      Pipeline := TYutaniVoicePipeline.Create;
 *      try
 *        Pipeline.Setup(
 *          'C:\models\vosk-model-small-en-us-0.15',
 *          'C:\models\de_DE-thorsten-vits\de_DE-thorsten-medium.onnx',
 *          'C:\models\de_DE-thorsten-vits\tokens.txt',
 *          'C:\models\de_DE-thorsten-vits\espeak-ng-data');
 *        Writeln('Speak into the microphone. Empty line quits.');
 *        while Readln(Line) and (Line = '') do ; // run until user quits
 *      finally
 *        Pipeline.Free;
 *      end;
 *
 *  IMPORTANT: create and destroy TYutaniVoicePipeline from the same thread
 *  that owns the MiniAudio engine (usually the main thread). The event
 *  handlers run on worker / audio threads - marshal to your UI thread.
 *
 *  Requirements (Win64): miniaudio.dll, libvosk.dll, optionally
 *  sherpa-onnx-c-api.dll + onnxruntime.dll + a piper voice model. When the
 *  sherpa files are missing, the pipeline automatically speaks through the
 *  Windows SAPI voice instead (OnFallback tells you why).
 *==============================================================================}

interface

uses
  System.SysUtils, System.Classes, System.Math, System.IOUtils, Winapi.Windows,
  MMSystem, MiniAudio4Delphi, Yutani.Audio.Vosk,
  Yutani.Audio.PiperTTS, Yutani.Audio.Whisper;

const
  // ma_device_config field offsets on Win64 (see miniaudio.h, struct
  // ma_device_config). The demo fills a 288 byte buffer manually because
  // MiniAudio4Delphi declares ma_device_config as an opaque Pointer.
  MADC_SIZE = 288;
  MADC_OFF_DEVICE_TYPE = 0;    // ma_device_type (capture = 2)
  MADC_OFF_SAMPLE_RATE = 4;    // ma_uint32
  MADC_OFF_PERIOD_MS = 12;   // ma_uint32
  MADC_OFF_PERIODS = 16;   // ma_uint32
  MADC_OFF_DATA_CALLBACK = 32;   // ma_device_data_proc
  MADC_OFF_PUSER_DATA = 56;   // void*
  MADC_OFF_CAPTURE_FORMAT = 160;  // ma_format (s16 = 2)
  MADC_OFF_CAPTURE_CHANNELS = 164;  // ma_uint32

type
  // matches: void (* ma_device_data_proc)(ma_device*, void*, const void*, ma_uint32)
  TMaDeviceDataProc = procedure(pDevice: Pointer; pOutput: Pointer; pInput: Pointer; frameCount: Cardinal); cdecl;
  { Event signatures re-exported for convenience (same as in the units). }
  TVoicePipelineHeard = procedure(Sender: TObject; const AText: string; AIsFinal: Boolean) of object;

  TVoicePipelineMessage = procedure(Sender: TObject; const AMsg: string) of object;
  { STT engine the pipeline builds on Setup: sttVosk = fast streaming
    recognizer (libvosk.dll, model DIRECTORY), sttWhisper = offline
    whisper.cpp recognizer (whisper.dll, multilingual + punctuation, GPU
    via Vulkan, GGML model FILE). }
  TSttEngineType = (sttVosk, sttWhisper);
  { ----   - optional synthesizer & SoundFont audio tools ------------------
    Two independent, DYNAMICALLY loaded audio-tool DLLs (both optional, both
    silent no-ops when absent):
      * sedaiaudio.dll  - the Sedai Audio Foundation synth (classic / FM /
        wavetable / Karplus voices). Used for [synth:beep|bell|epiano|
        supersaw|pluck|midi:<note>] chimes and alerts.
      * tinysoundfont.dll - Bernhard Schelling's TinySoundFont wrapper
        (dll_tsf_* exports) rendering .sf2 SoundFont presets through a
        double-buffered waveOutOpen(float32, stereo) stream.
    Both are loaded through SafeLoadLibrary + GetProcAddress INSIDE
    YutaniAudioSynth (implementation section) - nothing here statically
    imports either DLL, so a deployment without them keeps the whole voice
    pipeline working exactly as before. The avatar side simply reports a
    one-line "synth DLL missing" status the first time a tool call is
    attempted, then continues silently. }
  TYutaniSynthKind = (skBeep, skBell, skEPiano, skSuperSaw, skPluck);

  { TYutaniVoicePipeline - microphone -> Vosk STT -> (your logic) ->
    Piper TTS -> MiniAudio playback + mouth amplitude. }
  TYutaniVoicePipeline = class(TObject)
  private
    FEngine: Pointer;              // ma_engine (allocated, owned)
    FDevice: Pointer;              // ma_device (allocated, owned)
    FStt: TYutaniVoskSTT;
    {   - second recognizer flavor (whisper.cpp): only ONE of FStt /
      FWhisperStt is alive at a time, chosen by SttEngine before Setup.
      Whisper decodes asynchronously on its own worker thread, so the
      capture callback only converts + ring-writes (FeedPCM16 is lock-free
      SPSC) and never blocks the audio device. }
    FWhisperStt: TYutaniWhisperSTT;
    { STT engine pick consumed by Setup (default sttVosk = the classic
      fast streaming recognizer). }
    FSttEngine: TSttEngineType;
    { Whisper decoder language: ISO code ('de' / 'en' / ...) or 'auto'
      (default - whisper auto-detects per decode and handles code-switching). }
    FWhisperLanguage: string;
    { Whisper GPU (Vulkan) acceleration, consumed at the model load in
      Setup: True (default) lets whisper.cpp enable its GPU backends
      automatically with the built-in CPU fallback. }
    FWhisperUseGPU: Boolean;
    FTts: TYutaniPiperTTS;
    FDeviceBuffer: TArray<Byte>;   // ma_device_config storage
    FAutoReply: Boolean;           // demo behavior: echo recognized text
    { VTuber/OBS creator mode: the microphone only drives the mouth
      animation (live RMS amplitude), recognized text is never forwarded
      to the AI - see MicLipSyncOnly. }
    FMicLipSyncOnly: Boolean;
    { Live mic RMS amplitude (0.0..1.0) while MicLipSyncOnly is active.
      Written from the capture thread, read from the render loop; a
      4-byte aligned Single stays atomic on x64. }
    FMicAmplitude: Single;

    FOnHeard: TVoicePipelineHeard;
    FOnTtsStart: TVoicePipelineMessage;
    FOnTtsEnd: TVoicePipelineMessage;
    FOnError: TVoicePipelineMessage;
    FOnFallback: TVoicePipelineMessage;
    {   - Piper speaker selection: the .onnx voice's speaker id handed to
      SherpaBridge_Generate (multi-speaker voices switch their persona
      through it). 0 = the first / default speaker; the value is written
      straight through to the TTS instance BEFORE the first generation and
      live at any time afterwards (the worker reads it per utterance). }
    FSpeakerId: Integer;
    {   - speaker count read from the voice's sidecar .onnx.json
      (num_speakers, default 1 when the file or the key is absent). Kept
      beside the id so the panel can clamp its Speaker ID spinner /
      popup to Max(0, NumSpeakers - 1). }
    FNumSpeakers: Integer;

    procedure HandlePartial(Sender: TObject; const AText: string);
    procedure HandleFinal(Sender: TObject; const AText: string);
    procedure HandleTtsStart(Sender: TObject; const AText: string);
    procedure HandleTtsEnd(Sender: TObject; const AText: string);
    procedure HandleTtsError(Sender: TObject; const AMsg: string);
    procedure HandleFallback(Sender: TObject; const AMsg: string);
    { WASAPI rock-solid fallback (engine thread = Setup caller): writes a
      short beep WAV into %TEMP% and plays it through
      ma_engine_play_sound. Used when the permanent voice sound did not
      come up (is_playing = 0) - if even THIS stays silent, the engine /
      driver session itself is dead and OnFallback says so. }
    function RunWavProbe: Boolean;
    { Capture-thread helper: smoothed RMS envelope of the raw microphone
      samples - the mouth driver for MicLipSyncOnly mode. Declared after the
      class so YutaniCaptureCallback can reach it. }
    procedure UpdateMicAmplitude(const Data: Pointer; FrameCount: Cardinal);
    function GetAmplitude: Single;
    function GetIsSpeaking: Boolean;
    function GetMicLipSyncOnly: Boolean;
    procedure SetMicLipSyncOnly(const Value: Boolean);
    function GetMicMuted: Boolean;
    procedure SetMicMuted(const Value: Boolean);
    {   - SpeakerId write-through: forwards to the live TTS instance (the
      worker reads FSpeakerId per utterance) and clamps into 0..
      Max(0, NumSpeakers - 1) so an out-of-range spinner value can never
      hand the bridge an invalid speaker id. }
    function GetSpeakerId: Integer;
    procedure SetSpeakerId(const Value: Integer);
    function GetNumSpeakers: Integer;
    {   - reads the .onnx.json sidecar beside the piper model and extracts
      'num_speakers' (default 1 when absent); called from Setup with the
      RESOLVED model path so multi-speaker voices open their full id range. }
    function NumSpeakersFromOnnxJson(const AModelPath: string): Integer;
  public
    constructor Create;
    destructor Destroy; override;

    { ----   - optional synth & SoundFont tools (see TYutaniSynthKind above) ---
      Thread-safe play / stop wrappers over the YutaniAudioSynth helpers:
      a missing DLL degrades to a logged no-op, so callers never need to
      check availability first. Every play call SCHEDULES its chime on the
      sequencer (Channel / Note / Velocity / Preset / DurationMs), so
      several tags in one AI answer play back-to-back as a melody; sedai
      voices are cut after their duration (no endless sustain tones), and
      sf2 notes fire tsf_channel_note_off automatically once DurationMs
      elapsed. SynthStopAll cuts BOTH engines instantly (the waveOut
      stream stays warm). PUBLIC on purpose: the avatar unit
      (Yutani.Chaos.Skia.GPU) drives these from its AI command-tag
      dispatcher and its StopSpeaking / StopAll. }
    procedure SynthPlay(AKind: TYutaniSynthKind; ADurationMs: Integer = 450; ANote: Integer = -1);
    procedure SynthPlayNote(ANote: Integer; ADurationMs: Integer = 450);
    procedure SynthPlaySf2(const ASf2Path: string; ANote: Integer = 60; ADurationMs: Integer = 300; APreset: Integer = 0; AVelocity: Single = 0.85);
    procedure SynthStopAll;
    { Loads / swaps the .sf2 SoundFont for the [synth:sf2] tags, thread-safe
      under the synth lock (running voices end through tsf_note_off_all
      before the old handle closes). An empty / invalid AFilePath falls
      back to 8bitsf.SF2 beside the EXE. Returns True when a font is live
      afterwards. }
    function LoadSoundfont(const AFilePath: string): Boolean;
    function GetSynthAvailable: Boolean;

    { Initializes the SIDES the caller actually wants. ATtsEnabled = True
      builds ma_engine + TYutaniPiperTTS (no capture device, no libvosk.dll
      needed); ASttEnabled = True builds ma_device capture + TYutaniVoskSTT
      (AI answers stay text + gestures). An empty or missing Vosk model
      directory leaves STT inactive instead of raising, so text chat and TTS
      (Piper/SAPI) keep working; a broken microphone or MiniAudio failure
      still raises. TTS problems degrade to SAPI (OnFallback). Both False
      raises - use the pipeline only when at least one side is wanted. }
    procedure Setup(const AVoskModelDir, APiperModelPath, APiperTokensPath, AEspeakDataDir: string; ATtsEnabled: Boolean = True; ASttEnabled: Boolean = True);

    { Makes the avatar say something. Thread-safe. }
    procedure Say(const AText: string);

    { Stops playback and drops pending replies. Thread-safe. }
    procedure ShutUp;

    { Demo behavior: when True (default), every final recognition result is
      echoed by the TTS ("You said: ..."). Set False and connect OnHeard to
      your own dialog logic. }
    property AutoReply: Boolean read FAutoReply write FAutoReply;

    { 0.0..1.0 smoothed mouth amplitude - read every render frame.
      While MicLipSyncOnly is active this is the live microphone RMS so the
      mouth tracks the creator's own voice; otherwise it is the TTS
      playback envelope. }
    property CurrentAmplitude: Single read GetAmplitude;

    { True while TTS is generating/playing. }
    property IsSpeaking: Boolean read GetIsSpeaking;

    { VTuber / OBS creator mode: while True the microphone only drives
      CurrentAmplitude (lip-sync for video voiceovers); recognized text is
      never fired through OnHeard to the AI. Anti-echo muting of the STT is
      still applied while the avatar speaks. Default False. }
    property MicLipSyncOnly: Boolean read GetMicLipSyncOnly write SetMicLipSyncOnly;

    { Mute / pause the recognizer without tearing the pipeline: while
      muted the capture keeps running (amplitude / LipSyncOnly stay live)
      but FeedPCM16 discards all audio. Assigning False resumes live
      recognition on a clean recognizer. }
    property MicMuted: Boolean read GetMicMuted write SetMicMuted;

    { STT engine the NEXT Setup call builds: sttVosk (fast streaming,
      default) or sttWhisper (multilingual + punctuation, GPU via Vulkan).
      Assign before Setup / pipeline activation - the recognizer kind is a
      construction-time choice of the pipeline instance. }
    property SttEngine: TSttEngineType read FSttEngine write FSttEngine;
    { Whisper decoder language for the sttWhisper engine: ISO code
      ('de', 'en', ...) or 'auto' (default). Applied to the recognizer
      right after the model load in Setup; takes effect at the NEXT decode. }
    property WhisperLanguage: string read FWhisperLanguage write FWhisperLanguage;
    { Whisper GPU (Vulkan) acceleration for the sttWhisper engine,
      consumed when Setup loads the GGML model: True (default) lets
      whisper.cpp pick its GPU backends automatically. }
    property WhisperUseGPU: Boolean read FWhisperUseGPU write FWhisperUseGPU;

    { Recognition results (worker thread of the capture callback!). }
    property OnHeard: TVoicePipelineHeard read FOnHeard write FOnHeard;

    { TTS bracket events (worker thread). }
    property OnTtsStart: TVoicePipelineMessage read FOnTtsStart write FOnTtsStart;
    property OnTtsEnd: TVoicePipelineMessage read FOnTtsEnd write FOnTtsEnd;

    { Error / fallback notifications (worker thread). }
    property OnError: TVoicePipelineMessage read FOnError write FOnError;

    { Error / fallback notifications (worker thread). }
    property OnFallback: TVoicePipelineMessage read FOnFallback write FOnFallback;

    {   - Piper speaker selection (multi-speaker VITS voices): the id the
      TTS worker hands to SherpaBridge_Generate. Writes are clamped to
      0..Max(0, NumSpeakers - 1) and forward live to the TTS instance, so
      the panel's Speaker ID spinner takes effect on the NEXT utterance
      without any rebuild. }
    property SpeakerId: Integer read GetSpeakerId write SetSpeakerId;
    {   - number of voices the loaded .onnx model offers (from its sidecar
      .onnx.json 'num_speakers', default 1). The panel clamps its Speaker
      ID spinner / popup against this; 1 keeps the single-speaker default. }
    property NumSpeakers: Integer read GetNumSpeakers;
    {   - True when at least one of the two audio-tool DLLs (sedaiaudio.dll
      / tinysoundfont.dll) is loaded and usable: the avatar's status label
      shows this so the user knows chimes are armed. False = every synth
      call is a silent no-op (DLLs missing - nothing else breaks). }
    property SynthAvailable: Boolean read GetSynthAvailable;
  end;
  { The capture callback handed to miniaudio. pUserData is the pipeline. }
procedure YutaniCaptureCallback(pDevice: Pointer; pOutput: Pointer; pInput: Pointer; frameCount: Cardinal); cdecl;

implementation

var
  // The capture callback cannot recover pUserData from the opaque ma_device
  // pointer, so the (single) active pipeline registers itself here.
  // (Initialized in the initialization section below.)
  YutaniActivePipeline: TYutaniVoicePipeline;
{------------------------------------------------------------------------------}
{  - optional synthesizer & SoundFont audio tools                            }
{ ---------------------------------------------------------------------------- }
{  Two independent, lazily loaded engines, each fully optional:               }
{    * sedaiaudio.dll  (Sedai Audio Foundation): PlayEPiano / PlayFMBell /    }
{      PlaySuperSaw / PlayPluck / PlayNote / StopAll, all cdecl.              }
{    * tinysoundfont.dll (dll_tsf_* exports): .sf2 SoundFont rendering through  }
{      a waveOutOpen(float32, stereo, 44100) ping-pong double-buffer stream.    }
{  Neither DLL is statically imported - SafeLoadLibrary + GetProcAddress with  }
{  a once-only load attempt (YutaniSynthTried) so a missing DLL costs ONE     }
{  failed LoadLibrary per process, and every play call afterwards is a cheap  }
{  no-op. All play calls are guarded by YutaniSynthLock, so they are safe to  }
{  fire from the main thread (AI tag dispatcher) while the render thread       }
{  reads the amplitude.                                                        }
{                                                                              }
{  The SEQUENCER (concept adopted from the Yutani.Audio 3D-engine engine,     }
{  integrated natively here - nothing of that unit is imported): ONE           }
{  persistent render thread owns the tsf stream exactly like the engine's     }
{  FAudioThread: TWaveHdr[0..1] double buffering, tsf_render_float ->          }
{  waveOutWrite, and a ~5 s idle timeout that parks the loop when no note      }
{  is active. The thread doubles as the sequencer clock: it fires the          }
{  chronological event queue (note-ons, auto note-offs after each note's       }
{  DurationMs, sedai triggers with their auto-stops), so several [synth:*]     }
{  tags in one AI answer play back-to-back as a little melody.                 }
{ ---------------------------------------------------------------------------- }

const
  { Audio-tool tuning: the tsf render stream renders SYNTH_TSF_FRAMES per
    chunk (~46 ms at 44100 Hz) into the ping-pong double buffer - small
    chunks keep the note-on latency low while two chunks always hold exactly
    one queued ahead of the one playing. SYNTH_TSF_IDLE_MS parks the render
    loop after ~5 s without an active note (the FLastNoteTime idle timeout of
    the engine this mirrors), SYNTH_TSF_DEFAULT_FONT names the standard
    SoundFont beside the EXE, and the NOTE / DURATION clamps bound every
    [synth:*] tag argument. }
  SYNTH_TSF_FRAMES = 2048;
  SYNTH_TSF_CHUNK_BYTES = 16384;   // frames * 2 channels * 4 bytes float
  SYNTH_TSF_CHUNK_MS = 46;         // one chunk's playback period
  SYNTH_TSF_IDLE_MS = 5000;        // park the renderer after 5 s idle
  SYNTH_TSF_DEFAULT_FONT = '8bitsf.SF2';
  SYNTH_NOTE_MIN = 0;
  SYNTH_NOTE_MAX = 127;
  SYNTH_DUR_MIN = 30;              // ms; below the sequencer's own tick
  SYNTH_DUR_MAX = 5000;            // ms; the prompt teaches 120..1000
  WAVE_FORMAT_IEEE_FLOAT_LOCAL = 3;

var
  { Process-wide synth state - one loader for every pipeline instance, because
    BOTH DLLs are process-global resources (a single waveOut stream, a single
    sedai engine). }
  YutaniSynthLock: TObject = nil;
  YutaniSynthTried: Boolean = False;
  { NOTE on the procedural variable declarations: every parameter carries an
    explicit NAME and type exactly as SedaiAudio4Delphi.pas / TinySoundFont.pas
    declare the same exports - dcc64 rejects bare-type parameter lists
    (E2035) and comparing / invoking a procedural variable with = nil /
    <> nil rather than Assigned() produces E2035 / E2008 at every test and
    call site, so ALL nil tests below use Assigned() and every call site
    matches the declared signature argument-for-argument. }
  YutaniSedaiDll: HMODULE = 0;
  YutaniSedaiInit: function(AMaxVoices: Integer): Boolean; cdecl;
  YutaniSedaiPlayEPiano: procedure(AFreq: Single); cdecl;
  YutaniSedaiPlayFMBell: procedure(AFreq: Single); cdecl;
  YutaniSedaiPlaySuperSaw: procedure(AFreq: Single); cdecl;
  YutaniSedaiPlayPluck: procedure(AFreq: Single); cdecl;
  YutaniSedaiPlayNote: procedure(AChannel: Integer; AFreq: Single; ADurationMs: Integer; AAmplitude: Single; APreset: PAnsiChar); cdecl;
  YutaniSedaiStopAll: procedure; cdecl;
  { tinysoundfont.dll handle + resolved entry points (dll_tsf_* exports,
    exactly the set the engine reference resolves). }
  YutaniTsfDll: HMODULE = 0;
  YutaniTsfLoad: function(const filename: PAnsiChar): Pointer; cdecl;
  YutaniTsfClose: procedure(f: Pointer); cdecl;
  YutaniTsfSetOutput: procedure(f: Pointer; outputmode, samplerate: Integer; global_gain_db: Single); cdecl;
  YutaniTsfNoteOn: function(f: Pointer; preset_index, key: Integer; vel: Single): Integer; cdecl;
  YutaniTsfNoteOffAll: procedure(f: Pointer); cdecl;
  YutaniTsfRenderFloat: procedure(f: Pointer; buffer: PSingle; samples: Integer; flag_mixing: Integer); cdecl;
  {   - channel-level tinysoundfont.dll exports (dll_tsf_channel_*): preset
    selection per channel plus note-on / note-off with a channel argument -
    the set the DurationMs auto-note-off path and per-note presets need.
    OPTIONAL: a DLL without them falls back to tsf_note_on(preset_index, ...)
    and tsf_note_off_all inside the sequencer. }
  YutaniTsfChannelNoteOn: function(f: Pointer; channel, key: Integer; vel: Single): Integer; cdecl;
  YutaniTsfChannelNoteOff: procedure(f: Pointer; channel, key: Integer); cdecl;
  YutaniTsfChannelSetPreset: procedure(f: Pointer; channel, preset_number, drum_bank: Integer); cdecl;
  { Live tsf stream state (all guarded by YutaniSynthLock). }
  YutaniTsfHandle: Pointer = nil;
  YutaniTsfWaveOut: HWAVEOUT = 0;
  YutaniTsfHdr: array[0..1] of TWaveHdr;
  YutaniTsfBuffer: PSingle = nil;
  YutaniTsfThread: TThread = nil;
  YutaniTsfPlaying: Boolean = False;
  YutaniTsfLoadTried: Boolean = False;
  {   - configured .sf2 (ai.ini [Tools] SoundFontPath, applied through
    LoadSoundfont / the panel's Load SF2 button); an empty / invalid value
    resolves to 8bitsf.SF2 beside the EXE inside YutaniTsfEnsureLoaded.
    YutaniTsfLoadedPath remembers the file behind the live handle so a
    re-select of the very same font never reloads it. (Unit globals are
    zero-initialized: nil handle / '' paths at startup.) }
  YutaniTsfSf2Path: string;
  YutaniTsfLoadedPath: string;

type
  {   - sequencer event kinds: an .sf2 SoundFont note (auto note-off after
    its DurationMs), the two sedai trigger flavors, and the auto-stop that
    cuts a sustain voice. }
  TYutaniSeqKind = (seqSf2Note, seqSedaiVoice, seqSedaiNote, seqSedaiStop);
  { One queued chime: everything the render thread needs to fire it (and to
    end it) when StartAtMs arrives. StartAtMs / DurMs / NoteOffAtMs live on
    the GetTickCount64 clock. A plain record (no managed fields), so
    FillChar / Move keep the queue manipulation cheap. }
  TYutaniSeqEvent = record
    Kind: TYutaniSeqKind;
    StartAtMs: UInt64;            // absolute tick when the event fires
    Channel: Integer;             // tsf channel (0 = the melody channel)
    Note: Integer;                // MIDI note 0..127
    Preset: Integer;              // sf2 preset index
    Velocity: Single;             // sf2 note-on velocity 0.05..1.0
    DurMs: Integer;               // duration: drives auto note-off / stop
    SedaiKind: TYutaniSynthKind;  // which sedai voice seqSedaiVoice fires
    Freq: Double;                 // sedai frequency (MIDI note -> Hz)
    Amplitude: Single;           // sedai PlayNote amplitude
  end;
  { An .sf2 note currently sounding: the render thread fires
    tsf_channel_note_off the moment NoteOffAtMs elapses, so sustain
    presets (organ, strings, 8-bit leads) never hang. }
  TYutaniSf2ActiveNote = record
    Channel, Note: Integer;
    NoteOffAtMs: UInt64;
  end;

var
  {   - sequencer state (all guarded by YutaniSynthLock): the chronological
    event queue, the active sf2 notes with their note-off deadlines, the
    cursor that chains back-to-back tags into a melody, and the
    FLastNoteTime equivalent the ~5 s idle timeout reads. (Unit globals
    are zero-initialized: empty queue / cursor 0 at startup.) }
  YutaniSeqQueue: TArray<TYutaniSeqEvent>;
  YutaniSf2Active: TArray<TYutaniSf2ActiveNote>;
  YutaniSeqEndMs: UInt64;
  YutaniSf2LastNoteMs: UInt64;

{ One-time lazy loader for sedaiaudio.dll: resolves the six cdecl exports the
  pipeline's synth tags need. Returns True when the engine is usable. Never
  raises - a missing DLL simply keeps everything at nil. }
function YutaniSedaiReady: Boolean;
begin
  Result := False;
  if YutaniSynthTried then
    Exit(YutaniSedaiDll <> 0);
  YutaniSynthTried := True;
  YutaniSedaiDll := SafeLoadLibrary(ExtractFilePath(ParamStr(0)) + 'sedaiaudio.dll');
  if YutaniSedaiDll = 0 then
    Exit;
  @YutaniSedaiInit := GetProcAddress(YutaniSedaiDll, 'InitAudio');
  @YutaniSedaiPlayEPiano := GetProcAddress(YutaniSedaiDll, 'PlayEPiano');
  @YutaniSedaiPlayFMBell := GetProcAddress(YutaniSedaiDll, 'PlayFMBell');
  @YutaniSedaiPlaySuperSaw := GetProcAddress(YutaniSedaiDll, 'PlaySuperSaw');
  @YutaniSedaiPlayPluck := GetProcAddress(YutaniSedaiDll, 'PlayPluck');
  @YutaniSedaiPlayNote := GetProcAddress(YutaniSedaiDll, 'PlayNote');
  @YutaniSedaiStopAll := GetProcAddress(YutaniSedaiDll, 'StopAll');
  if not Assigned(YutaniSedaiInit) or not Assigned(YutaniSedaiStopAll) then
  begin
    FreeLibrary(YutaniSedaiDll);
    YutaniSedaiDll := 0;
    Exit;
  end
  else
    Result := YutaniSedaiInit(64);
end;

{ One-time lazy loader for tinysoundfont.dll: resolves the dll_tsf_* exports
  needed for .sf2 playback. Returns True when the DLL (not necessarily an
  .sf2) is usable. }
function YutaniTsfReady: Boolean;
begin
  Result := False;
  if YutaniTsfDll <> 0 then
    Exit(True);
  if YutaniTsfLoadTried then
    Exit(False);
  YutaniTsfLoadTried := True;
  YutaniTsfDll := SafeLoadLibrary(ExtractFilePath(ParamStr(0)) + 'tinysoundfont.dll');
  if YutaniTsfDll = 0 then
    Exit;
  @YutaniTsfLoad := GetProcAddress(YutaniTsfDll, 'dll_tsf_load_filename');
  @YutaniTsfClose := GetProcAddress(YutaniTsfDll, 'dll_tsf_close');
  @YutaniTsfSetOutput := GetProcAddress(YutaniTsfDll, 'dll_tsf_set_output');
  @YutaniTsfNoteOn := GetProcAddress(YutaniTsfDll, 'dll_tsf_note_on');
  @YutaniTsfNoteOffAll := GetProcAddress(YutaniTsfDll, 'dll_tsf_note_off_all');
  @YutaniTsfRenderFloat := GetProcAddress(YutaniTsfDll, 'dll_tsf_render_float');
  {   - channel-level exports for the DurationMs auto note-off / preset path
    (declarations above): optional, a DLL without them runs on the
    preset-index fallbacks. }
  @YutaniTsfChannelNoteOn := GetProcAddress(YutaniTsfDll, 'dll_tsf_channel_note_on');
  @YutaniTsfChannelNoteOff := GetProcAddress(YutaniTsfDll, 'dll_tsf_channel_note_off');
  @YutaniTsfChannelSetPreset := GetProcAddress(YutaniTsfDll, 'dll_tsf_channel_set_presetnumber');
  if not Assigned(YutaniTsfLoad) or not Assigned(YutaniTsfSetOutput) or not Assigned(YutaniTsfRenderFloat) or not Assigned(YutaniTsfNoteOn) then
  begin
    FreeLibrary(YutaniTsfDll);
    YutaniTsfDll := 0;
    Exit;
  end;
  Result := True;
end;

{ Loads (or swaps) the .sf2 file APath names. Running voices end through
  tsf_note_off_all BEFORE the old handle closes, and the whole swap runs
  under YutaniSynthLock, which the render thread also takes per chunk, so
  it can never render into a closed handle. A RELOAD of the very same file
  is skipped. Returns True when APath (or an identical live font) is loaded.
  Caller holds YutaniSynthLock. }
function YutaniTsfLoadFontLocked(const APath: string): Boolean;
var
  Sf2A: AnsiString;
begin
  Result := False;
  if not YutaniTsfReady then
    Exit;
  if (YutaniTsfHandle <> nil) and SameText(YutaniTsfLoadedPath, APath) then
    Exit(True);
  if not FileExists(APath) then
    Exit;
  if YutaniTsfHandle <> nil then
  begin
    if Assigned(YutaniTsfNoteOffAll) then
      YutaniTsfNoteOffAll(YutaniTsfHandle);
    SetLength(YutaniSf2Active, 0);
    YutaniTsfClose(YutaniTsfHandle);
    YutaniTsfHandle := nil;
    YutaniTsfLoadedPath := '';
  end;
  Sf2A := AnsiString(APath);
  YutaniTsfHandle := YutaniTsfLoad(PAnsiChar(Sf2A));
  if YutaniTsfHandle = nil then
    Exit;
  YutaniTsfLoadedPath := APath;
  { Stereo-interleaved float output at the stream's fixed 44100, unity
    global gain - exactly the output mode the waveOut format below uses. }
  YutaniTsfSetOutput(YutaniTsfHandle, 0, 44100, 0.0);
  Result := True;
end;

{ Loads the CONFIGURED .sf2 (YutaniTsfSf2Path, set through LoadSoundfont /
  the panel's SoundFontPath ai.ini key); anything empty or invalid falls
  back to the standard 8bitsf.SF2 beside the EXE - the discoverable default
  the engine reference starts with. Returns the live tsf handle or nil.
  Caller holds YutaniSynthLock. }
function YutaniTsfEnsureLoaded: Pointer;
var
  Sf2Path: string;
begin
  Result := YutaniTsfHandle;
  if Result <> nil then
    Exit;
  if not YutaniTsfReady then
    Exit;
  Sf2Path := YutaniTsfSf2Path;
  if (Sf2Path = '') or (not FileExists(Sf2Path)) then
    Sf2Path := ExtractFilePath(ParamStr(0)) + SYNTH_TSF_DEFAULT_FONT;
  if YutaniTsfLoadFontLocked(Sf2Path) then
    Result := YutaniTsfHandle;
end;

{ Appends ONE event to the sequencer queue at the end of everything
  scheduled so far: back-to-back [synth:*] tags in a single AI answer chain
  into a melody this way. Caller holds YutaniSynthLock. }
procedure YutaniSeqAdd(var E: TYutaniSeqEvent);
var
  NowMs: UInt64;
begin
  NowMs := GetTickCount64;
  if YutaniSeqEndMs < NowMs then
    YutaniSeqEndMs := NowMs;
  E.StartAtMs := YutaniSeqEndMs;
  YutaniSeqEndMs := YutaniSeqEndMs + UInt64(E.DurMs);
  SetLength(YutaniSeqQueue, Length(YutaniSeqQueue) + 1);
  YutaniSeqQueue[High(YutaniSeqQueue)] := E;
  YutaniSf2LastNoteMs := NowMs;
end;

{ Schedules a sedai voice plus the auto-stop that cuts it after DurMs (bell
  / e-piano / supersaw / pluck have no note-off of their own - without this
  they ring forever). Both events land in chronological order: the stop's
  time equals the sequencer cursor AFTER the voice, so the next tag's
  trigger never fights an earlier cut. Caller holds YutaniSynthLock. }
procedure YutaniSeqAddSedai(var E: TYutaniSeqEvent);
var
  Stop: TYutaniSeqEvent;
begin
  YutaniSeqAdd(E);
  FillChar(Stop, SizeOf(Stop), 0);
  Stop.Kind := seqSedaiStop;
  Stop.StartAtMs := E.StartAtMs + UInt64(E.DurMs);
  Stop.DurMs := 0;
  SetLength(YutaniSeqQueue, Length(YutaniSeqQueue) + 1);
  YutaniSeqQueue[High(YutaniSeqQueue)] := Stop;
end;

{ One sequencer tick: fires every due queued event (oldest first) and ends
  .sf2 notes whose DurationMs elapsed. Runs on the render thread, under
  YutaniSynthLock, every loop iteration. }
procedure YutaniSeqProcessDue;
var
  NowMs: UInt64;
  E: TYutaniSeqEvent;
  I, Keep: Integer;
  Active: TYutaniSf2ActiveNote;
begin
  NowMs := GetTickCount64;
  { 1. expired .sf2 notes first: their note-off lands BEFORE the note-ons of
    the same tick, so a melody that reuses a key never stacks two voices. }
  if Length(YutaniSf2Active) > 0 then
  begin
    Keep := 0;
    for I := 0 to High(YutaniSf2Active) do
    begin
      if YutaniSf2Active[I].NoteOffAtMs > NowMs then
      begin
        if Keep <> I then
          YutaniSf2Active[Keep] := YutaniSf2Active[I];
        Inc(Keep);
      end
      else
      begin
        if YutaniTsfHandle <> nil then
        begin
          if Assigned(YutaniTsfChannelNoteOff) then
            YutaniTsfChannelNoteOff(YutaniTsfHandle, YutaniSf2Active[I].Channel, YutaniSf2Active[I].Note)
          else if Assigned(YutaniTsfNoteOffAll) then
            YutaniTsfNoteOffAll(YutaniTsfHandle);
        end;
        YutaniSf2LastNoteMs := NowMs;
      end;
    end;
    if Keep <> Length(YutaniSf2Active) then
      SetLength(YutaniSf2Active, Keep);
  end;
  { 2. due queue events, oldest first (the queue stays chronological: every
    schedule call appends at the monotonic sequencer cursor). }
  while (Length(YutaniSeqQueue) > 0) and (YutaniSeqQueue[0].StartAtMs <= NowMs) do
  begin
    E := YutaniSeqQueue[0];
    if Length(YutaniSeqQueue) > 1 then
      { Shift left; dst < src for a left shift, so the plain Move is safe. }
      Move(YutaniSeqQueue[1], YutaniSeqQueue[0], (Length(YutaniSeqQueue) - 1) * SizeOf(TYutaniSeqEvent))
    else
      SetLength(YutaniSeqQueue, 0);
    case E.Kind of
      seqSf2Note:
        begin
          if YutaniTsfHandle <> nil then
          begin
            { Per-note preset through the channel API; the preset-index
              note-on is the fallback for DLLs without channel exports. }
            if Assigned(YutaniTsfChannelSetPreset) then
              YutaniTsfChannelSetPreset(YutaniTsfHandle, E.Channel, E.Preset, 0);
            if Assigned(YutaniTsfChannelNoteOn) then
              YutaniTsfChannelNoteOn(YutaniTsfHandle, E.Channel, E.Note, E.Velocity)
            else if Assigned(YutaniTsfNoteOn) then
              YutaniTsfNoteOn(YutaniTsfHandle, E.Preset, E.Note, E.Velocity);
            SetLength(YutaniSf2Active, Length(YutaniSf2Active) + 1);
            Active.Channel := E.Channel;
            Active.Note := E.Note;
            Active.NoteOffAtMs := NowMs + UInt64(E.DurMs);
            YutaniSf2Active[High(YutaniSf2Active)] := Active;
          end;
          YutaniSf2LastNoteMs := NowMs;
        end;
      seqSedaiVoice, seqSedaiNote:
        begin
          { End running voices BEFORE each new trigger so nothing overlaps. }
          if Assigned(YutaniSedaiStopAll) then
            YutaniSedaiStopAll;
          if E.Kind = seqSedaiNote then
          begin
            if Assigned(YutaniSedaiPlayNote) then
              YutaniSedaiPlayNote(0, Single(E.Freq), E.DurMs, E.Amplitude, nil);
          end
          else
            case E.SedaiKind of
              skBeep:
                if Assigned(YutaniSedaiPlayNote) then
                  YutaniSedaiPlayNote(0, Single(E.Freq), E.DurMs, 0.35, nil);
              skBell:
                if Assigned(YutaniSedaiPlayFMBell) then
                  YutaniSedaiPlayFMBell(Single(E.Freq));
              skEPiano:
                if Assigned(YutaniSedaiPlayEPiano) then
                  YutaniSedaiPlayEPiano(Single(E.Freq));
              skSuperSaw:
                if Assigned(YutaniSedaiPlaySuperSaw) then
                  YutaniSedaiPlaySuperSaw(Single(E.Freq));
              skPluck:
                if Assigned(YutaniSedaiPlayPluck) then
                  YutaniSedaiPlayPluck(Single(E.Freq));
            end;
          YutaniSf2LastNoteMs := NowMs;
        end;
      seqSedaiStop:
        begin
          { Auto-stop: cuts a sustain voice once its DurationMs elapsed. }
          if Assigned(YutaniSedaiStopAll) then
            YutaniSedaiStopAll;
          YutaniSf2LastNoteMs := NowMs;
        end;
    end;
  end;
end;

{ Opens the waveOut float32/stereo/44100 stream (TWaveHdr[0..1] double
  buffering) and starts the PERSISTENT sequencer / render thread - the
  Yutani.Audio engine's FAudioThread concept, integrated here: the loop
  fires the event queue, renders tsf_render_float chunks into the ping-pong
  buffers (waveOutWrite), paces itself chunk-accurately, wakes early for
  scheduled events and parks itself (~50 ms polling) after ~5 s without an
  active note. Kept alive for the whole process; YutaniTsfStopStream joins
  it. No-op when already running. Caller holds YutaniSynthLock. }
procedure YutaniTsfStartStream;
var
  Fmt: TWaveFormatEx;
begin
  if YutaniTsfThread <> nil then
    Exit;
  if YutaniTsfWaveOut = 0 then
  begin
    FillChar(Fmt, SizeOf(Fmt), 0);
    Fmt.wFormatTag := WAVE_FORMAT_IEEE_FLOAT_LOCAL;
    Fmt.nChannels := 2;
    Fmt.nSamplesPerSec := 44100;
    Fmt.wBitsPerSample := 32;
    Fmt.nBlockAlign := (Fmt.nChannels * Fmt.wBitsPerSample) div 8;
    Fmt.nAvgBytesPerSec := Fmt.nSamplesPerSec * Fmt.nBlockAlign;
    if waveOutOpen(@YutaniTsfWaveOut, WAVE_MAPPER, @Fmt, 0, 0, CALLBACK_NULL) <> MMSYSERR_NOERROR then
    begin
      { No waveOut device: the sequencer still runs (sedai voices have
        their own audio path inside sedaiaudio.dll) - only sf2 notes stay
        silent. }
      YutaniTsfWaveOut := 0;
    end
    else
    begin
      GetMem(YutaniTsfBuffer, SYNTH_TSF_CHUNK_BYTES * 2);
      FillChar(YutaniTsfBuffer^, SYNTH_TSF_CHUNK_BYTES * 2, 0);
      FillChar(YutaniTsfHdr[0], SizeOf(TWaveHdr), 0);
      YutaniTsfHdr[0].lpData := PAnsiChar(YutaniTsfBuffer);
      YutaniTsfHdr[0].dwBufferLength := SYNTH_TSF_CHUNK_BYTES;
      waveOutPrepareHeader(YutaniTsfWaveOut, @YutaniTsfHdr[0], SizeOf(TWaveHdr));
      FillChar(YutaniTsfHdr[1], SizeOf(TWaveHdr), 0);
      YutaniTsfHdr[1].lpData := PAnsiChar(YutaniTsfBuffer) + SYNTH_TSF_CHUNK_BYTES;
      YutaniTsfHdr[1].dwBufferLength := SYNTH_TSF_CHUNK_BYTES;
      waveOutPrepareHeader(YutaniTsfWaveOut, @YutaniTsfHdr[1], SizeOf(TWaveHdr));
      timeBeginPeriod(1);
    end;
  end;
  YutaniTsfPlaying := True;
  YutaniTsfThread := TThread.CreateAnonymousThread(
    procedure
    var
      BufIndex: Integer;
      H: Pointer;
      Idle: Boolean;
      NowMs, NextChunkMs, WakeMs, NextEventMs: UInt64;
    begin
      BufIndex := 0;
      NextChunkMs := GetTickCount64 + SYNTH_TSF_CHUNK_MS;
      while YutaniTsfPlaying do
      begin
        { --- 1. SEQUENCER TICK: fire due note-ons, auto note-offs and
          scheduled stops under the lock, then snapshot the render state. }
        TMonitor.Enter(YutaniSynthLock);
        try
          YutaniSeqProcessDue;
          H := YutaniTsfHandle;
          Idle := (Length(YutaniSeqQueue) = 0) and (Length(YutaniSf2Active) = 0) and
            (GetTickCount64 > YutaniSf2LastNoteMs + SYNTH_TSF_IDLE_MS);
          if Length(YutaniSeqQueue) > 0 then
            NextEventMs := YutaniSeqQueue[0].StartAtMs
          else
            NextEventMs := 0;
        finally
          TMonitor.Exit(YutaniSynthLock);
        end;
        { --- 2. IDLE TIMEOUT: nothing active and nothing scheduled for
          ~5 s - park the renderer (the last queued chunks ring out) and
          poll cheaply until the next chime arrives. }
        if Idle then
        begin
          Sleep(50);
          NextChunkMs := GetTickCount64 + SYNTH_TSF_CHUNK_MS;
          Continue;
        end;
        { --- 3. PACING: sleep until the earlier of the next chunk / next
          event, so scheduled events fire on time while exactly one buffer
          stays queued ahead (the other is playing) - the ping-pong never
          hits a WAVERR_STILLPLAYING re-queue and the stream stays
          gap-free. }
        NowMs := GetTickCount64;
        if NowMs < NextChunkMs then
        begin
          WakeMs := NextChunkMs;
          if (NextEventMs > 0) and (NextEventMs < WakeMs) then
            WakeMs := NextEventMs;
          if WakeMs > NowMs + 1 then
            Sleep(Cardinal(WakeMs - NowMs - 1));
          Continue;
        end;
        { --- 4. RENDER one chunk (interleaved stereo float) and queue it;
          a font swapped to nil mid-flight renders digital silence for a
          chunk. }
        if YutaniTsfWaveOut <> 0 then
        begin
          if H <> nil then
            YutaniTsfRenderFloat(H, PSingle(YutaniTsfHdr[BufIndex].lpData), SYNTH_TSF_FRAMES, 0)
          else
            FillChar(YutaniTsfHdr[BufIndex].lpData^, SYNTH_TSF_CHUNK_BYTES, 0);
          waveOutWrite(YutaniTsfWaveOut, @YutaniTsfHdr[BufIndex], SizeOf(TWaveHdr));
          BufIndex := BufIndex xor 1; // Ping-Pong
        end;
        NextChunkMs := NextChunkMs + SYNTH_TSF_CHUNK_MS;
        if NextChunkMs <= GetTickCount64 then
          NextChunkMs := GetTickCount64 + SYNTH_TSF_CHUNK_MS; // fell behind: re-anchor
      end;
      { Thread exit: return everything still queued to the app so the
        teardown's UnprepareHeader calls succeed. }
      if YutaniTsfWaveOut <> 0 then
        waveOutReset(YutaniTsfWaveOut);
    end);
  YutaniTsfThread.FreeOnTerminate := False;
  YutaniTsfThread.Start;
end;

{ Tears the tsf stream down (render thread join, waveOut close, buffers freed).
  MANAGES ITS OWN LOCKING - callers must NOT hold YutaniSynthLock across this
  call: the render loop takes the lock every iteration (sequencer tick), so
  a WaitFor under the lock would deadlock. Step 1 parks the thread under the
  lock, step 2 joins it OUTSIDE the lock, step 3 closes the device after the
  thread is provably dead. }
procedure YutaniTsfStopStream;
begin
  TMonitor.Enter(YutaniSynthLock);
  try
    YutaniTsfPlaying := False;
    SetLength(YutaniSeqQueue, 0);
    SetLength(YutaniSf2Active, 0);
  finally
    TMonitor.Exit(YutaniSynthLock);
  end;
  if YutaniTsfThread <> nil then
  begin
    YutaniTsfThread.WaitFor;
    FreeAndNil(YutaniTsfThread);
  end;
  if YutaniTsfWaveOut <> 0 then
  begin
    { waveOutReset first: it returns any still-queued buffer to the app so
      the UnprepareHeader calls below succeed on every exit path. }
    waveOutReset(YutaniTsfWaveOut);
    waveOutUnprepareHeader(YutaniTsfWaveOut, @YutaniTsfHdr[0], SizeOf(TWaveHdr));
    waveOutUnprepareHeader(YutaniTsfWaveOut, @YutaniTsfHdr[1], SizeOf(TWaveHdr));
    waveOutClose(YutaniTsfWaveOut);
    YutaniTsfWaveOut := 0;
    timeEndPeriod(1);
  end;
  if YutaniTsfBuffer <> nil then
  begin
    FreeMem(YutaniTsfBuffer);
    YutaniTsfBuffer := nil;
  end;
end;

{------------------------------------------------------------------------------}
{ Helpers to fill the ma_device_config byte buffer                             }
{------------------------------------------------------------------------------}

procedure PutUInt32(var Buf: TArray<Byte>; Offset: Integer; Value: Cardinal);
begin
  Move(Value, Buf[Offset], 4);
end;

procedure PutPointer(var Buf: TArray<Byte>; Offset: Integer; Value: Pointer);
begin
  Move(Value, Buf[Offset], 8);
end;
{------------------------------------------------------------------------------}
{ Capture callback (runs on the miniaudio device thread!)                      }
{------------------------------------------------------------------------------}

procedure YutaniCaptureCallback(pDevice: Pointer; pOutput: Pointer; pInput: Pointer; frameCount: Cardinal); cdecl;
var
  Pipeline: TYutaniVoicePipeline;
begin
  Pipeline := YutaniActivePipeline;
  if (Pipeline <> nil) and (pInput <> nil) and (frameCount > 0) then
  begin
    { Mic-Lip-Sync mode tracks the live microphone RMS so the mouth follows
      the creator's own voice even while STT is muted (anti-echo) or absent. }
    Pipeline.UpdateMicAmplitude(pInput, frameCount);
    { Guard for the pure LipSyncOnly mode: the capture device runs without
      a Vosk model (FStt = nil), so feeding the recognizer would AV. }
    if Pipeline.FStt <> nil then
      Pipeline.FStt.FeedPCM16(pInput, frameCount * 2) // s16 mono: 2 bytes/frame
    else if Pipeline.FWhisperStt <> nil then
      {   - whisper feed: converts S16 -> float and publishes into the
        lock-free SPSC ring buffer, so the audio callback thread never
        blocks (the whisper decode itself runs on the worker thread). }
      Pipeline.FWhisperStt.FeedPCM16(pInput, frameCount * 2);
  end;
end;
{------------------------------------------------------------------------------}
{ TYutaniVoicePipeline                                                         }
{------------------------------------------------------------------------------}

constructor TYutaniVoicePipeline.Create;
begin
  inherited Create;
  FEngine := nil;
  FDevice := nil;
  FStt := nil;
  FWhisperStt := nil;
  FSttEngine := sttVosk;
  FWhisperLanguage := 'auto';
  FWhisperUseGPU := True;
  FTts := nil;
  FAutoReply := True;
  FMicLipSyncOnly := False;
  FMicAmplitude := 0.0;
  {   - speaker selection starts at the first voice; the count stays at
    the conservative 1 until the piper model load found a sidecar
    .onnx.json that says otherwise (Setup / NumSpeakersFromOnnxJson). }
  FSpeakerId := 0;
  FNumSpeakers := 1;
end;

destructor TYutaniVoicePipeline.Destroy;
begin
  { The capture callback could be mid-flight on the audio thread; clear
    the registration first so the window between ma_device_stop and the
    uninit never dereferences a half-destroyed pipeline. }
  if YutaniActivePipeline = Self then
    YutaniActivePipeline := nil;

  // stop the microphone first (the callback references FStt)
  if FDevice <> nil then
  begin
    ma_device_stop(FDevice);
    ma_device_uninit(FDevice);
    FreeMem(FDevice);
    FDevice := nil;
  end;

  FreeAndNil(FTts);   // uninit the TTS voice sound before the engine dies
  if FEngine <> nil then
  begin
    ma_engine_uninit(FEngine);
    FreeMem(FEngine);
    FEngine := nil;
  end;

  FreeAndNil(FStt);
  FreeAndNil(FWhisperStt);
  {   - synth & SoundFont tools: cut both engines first, then tear the
    optional waveOut stream down (render thread join + device close) so
    nothing outlives the pipeline - the anonymous thread references the
    process-global tsf state, not Self. YutaniTsfStopStream manages its own
    locking (never hold YutaniSynthLock across its WaitFor: the render loop
    needs the lock every iteration). }
  SynthStopAll;
  if (YutaniTsfThread <> nil) or (YutaniTsfWaveOut <> 0) then
    YutaniTsfStopStream;
  inherited;
end;

procedure TYutaniVoicePipeline.Setup(const AVoskModelDir, APiperModelPath, APiperTokensPath, AEspeakDataDir: string; ATtsEnabled, ASttEnabled: Boolean);
var
  EngineSize: NativeUInt;
  DeviceSize: NativeUInt;
  HR: ma_result;
begin
  if FEngine <> nil then
    raise Exception.Create('TYutaniVoicePipeline.Setup called twice.');
  if (not ATtsEnabled) and (not ASttEnabled) then
    raise Exception.Create('TYutaniVoicePipeline.Setup: both TTS and STT disabled - nothing to build.');

  // ---- 1. speech recognition (STT side only; a missing model just disables it) ----
  if ASttEnabled then
  begin
    {   - Whisper engine: AVoskModelDir carries the GGML model FILE path
      in this mode (the panel hands the whisper\\*.bin pick over the same
      parameter). A missing / unloadable model degrades exactly like the
      Vosk path: STT stays off, text chat and TTS keep working, the host
      reads the reason from OnFallback. }
    if FSttEngine = sttWhisper then
    begin
      if (Trim(AVoskModelDir) <> '') and FileExists(AVoskModelDir) then
      begin
        FWhisperStt := TYutaniWhisperSTT.Create(AVoskModelDir, 16000, FWhisperUseGPU);
        FWhisperStt.Language := FWhisperLanguage;
        FWhisperStt.OnPartialResult := HandlePartial;
        FWhisperStt.OnFinalResult := HandleFinal;
        // Inactive (DLL/model problem) never raises here: text chat and TTS
        // keep working, the host reads the reason from OnFallback instead.
        if not FWhisperStt.Active then
        begin
          HandleFallback(Self, Format('Whisper model could not be loaded from "%s": %s', [AVoskModelDir, FWhisperStt.LastError]));
          FreeAndNil(FWhisperStt);
        end;
      end
      else
        HandleFallback(Self, Format('Whisper model file not found: "%s" - running without speech recognition', [AVoskModelDir]));
    end
    else
    begin
      if (Trim(AVoskModelDir) <> '') and DirectoryExists(AVoskModelDir) then
      begin
        FStt := TYutaniVoskSTT.Create(AVoskModelDir);
        FStt.OnPartialResult := HandlePartial;
        FStt.OnFinalResult := HandleFinal;
        // Inactive (DLL/model problem) never raises here: text chat and TTS
        // keep working, the host reads the reason from OnFallback instead.
        if not FStt.Active then
        begin
          HandleFallback(Self, Format('Vosk model could not be loaded from "%s": %s', [AVoskModelDir, FStt.LastError]));
          FreeAndNil(FStt);
        end;
      end
      else
        HandleFallback(Self, Format('Vosk model directory not found: "%s" - running without speech recognition', [AVoskModelDir]));
    end;
  end
  else
    HandleFallback(Self, 'STT disabled by toggle - recognizer not loaded.');

  // ---- 2. microphone capture (s16 mono 16 kHz for Vosk) - STT side only ----
  { INITIALIZED BEFORE ma_engine_init: on Windows/WASAPI, opening the
    capture device while the playback engine already exists makes WASAPI
    re-negotiate the shared-mode mix format on the SAME audio session -
    which silently mutes the playback side (the "AI response -> speaking
    logged but nothing audible" symptom). Opening the microphone FIRST and
    then creating the engine keeps both sides of the session alive.
    A missing STT (no Vosk model) still opens the capture device when
    MicLipSyncOnly wants the live amplitude; with neither STT nor
    lip-sync-only the microphone is plain unnecessary, so skip the device
    and keep engine + TTS working for text chat. TTS-only setups (ASttEnabled
    = False) NEVER open a capture device - no microphone, no libvosk. }
  if ASttEnabled and ((FStt <> nil) or (FWhisperStt <> nil) or FMicLipSyncOnly) then
  begin
    SetLength(FDeviceBuffer, MADC_SIZE);
    FillChar(FDeviceBuffer[0], MADC_SIZE, 0);
    PutUInt32(FDeviceBuffer, MADC_OFF_DEVICE_TYPE, MA_DEVICE_TYPE_CAPTURE);
    PutUInt32(FDeviceBuffer, MADC_OFF_SAMPLE_RATE, 16000);
    PutUInt32(FDeviceBuffer, MADC_OFF_PERIOD_MS, 20);   // 20 ms chunks
    PutUInt32(FDeviceBuffer, MADC_OFF_PERIODS, 8);
    PutPointer(FDeviceBuffer, MADC_OFF_DATA_CALLBACK, @YutaniCaptureCallback);
    PutPointer(FDeviceBuffer, MADC_OFF_PUSER_DATA, Self);
    PutUInt32(FDeviceBuffer, MADC_OFF_CAPTURE_FORMAT, MA_FORMAT_S16);
    PutUInt32(FDeviceBuffer, MADC_OFF_CAPTURE_CHANNELS, 1);

    { Fixed 16384-byte device buffer instead of ma_device_sizeof(): the
      helper is not exported by every miniaudio.dll build, while 16 KB
      safely covers sizeof(ma_device) on Win64 (capture ~1.4 KB, playback
      ~4 KB plus the full dupped internals). }
    DeviceSize := 16384;
    GetMem(FDevice, DeviceSize);
    FillChar(FDevice^, DeviceSize, 0);
    HR := ma_device_init(nil, @FDeviceBuffer[0], FDevice);
    if HR <> MA_SUCCESS then
    begin
      FreeMem(FDevice);
      FDevice := nil;
      HandleFallback(Self, Format('ma_device_init(capture) failed: %d - ' + 'is a microphone connected? Running without STT.', [HR]));
    end
    else
    begin
      YutaniActivePipeline := Self;

      HR := ma_device_start(FDevice);
      if HR <> MA_SUCCESS then
        HandleFallback(Self, Format('ma_device_start(capture) failed: %d - ' + 'running without STT.', [HR]));
    end;
  end
  else
    { No STT and no lip-sync-only: the microphone is plain unnecessary,
      engine + TTS keep working for text chat and the capture device is
      never opened. }
    YutaniActivePipeline := nil;

  // ---- 3. audio engine (MiniAudio) - TTS side only ----
  if not ATtsEnabled then
  begin
    { STT-only: no playback engine at all - AI answers stay text + head
      gestures, exactly what the STT-only toggle promises. The sections
      below (engine + TTS + playback probe) are all skipped. }
    HandleFallback(Self, 'TTS disabled by toggle - no audio engine created (answers as text + gestures only).');
    Exit;
  end;
  EngineSize := ma_engine_sizeof();
  GetMem(FEngine, EngineSize);
  FillChar(FEngine^, EngineSize, 0);
  HR := ma_engine_init(nil, FEngine); // NULL config = sensible defaults
  if HR <> MA_SUCCESS then
  begin
    FreeMem(FEngine);
    FEngine := nil;
    raise Exception.CreateFmt('ma_engine_init failed: %d', [HR]);
  end;
  { NO ma_engine_start here: ma_engine_init already starts the engine (its
    docs: "starts as started"), and MiniAudio4Delphi does not even declare
    ma_engine_start as a function: ma_result - calling it through the
    record's function pointer would not compile. }

  // ---- 4. TTS (Piper via sherpa-onnx, SAPI fallback built in) ----
  { Only reached with ATtsEnabled = True (the STT-only branch above exited). }
  FTts := TYutaniPiperTTS.Create;
  FTts.OnSpeakStart := HandleTtsStart;
  FTts.OnSpeakEnd := HandleTtsEnd;
  FTts.OnError := HandleTtsError;
  FTts.OnFallback := HandleFallback;
  {   - Piper speaker selection: apply the configured id BEFORE the model
    load (SherpaBridge_Generate reads it per utterance) and resolve the
    sidecar .onnx.json beside the model so the panel knows the valid id
    range (num_speakers, default 1). The clamp afterwards guarantees the
    stored id fits a voice that was exchanged for a single-speaker one. }
  FTts.SetupPiperVoice(APiperModelPath, APiperTokensPath, AEspeakDataDir);
  FNumSpeakers := NumSpeakersFromOnnxJson(APiperModelPath);
  if FTts.NumSpeakers > FNumSpeakers then
    FNumSpeakers := FTts.NumSpeakers;
  if FSpeakerId > Max(0, FNumSpeakers - 1) then
    FSpeakerId := Max(0, FNumSpeakers - 1);
  FTts.SpeakerId := FSpeakerId;

  { Engine status AFTER SetupPiperVoice: the SAPI fallback decisions inside
    (missing DLL / model files / espeak data) all funnel into EngineKind.
    Reporting tekSherpaPiper vs tekSapi through OnFallback makes the
    "logged 'speaking' but silent" case diagnosable - UsePiper = EngineKind
    = tekSherpaPiper means the piper voice is REALLY rendering. }
  if FTts.EngineKind = tekSherpaPiper then
  begin
    if FTts.DetectedArch <> '' then
      HandleFallback(Self, Format('Sherpa TTS active (v2, arch=%s, v%s): %s',
        [FTts.DetectedArch, SherpaTtsBridgeV2Version, APiperModelPath]))
    else
      HandleFallback(Self, Format('Piper TTS active (v1, sherpa-onnx v%s): %s',
        [SherpaTtsBridgeV1Version, APiperModelPath]));
  end
  else
    HandleFallback(Self, Format('TTS on SAPI fallback (EngineKind=%d): v1=[%s] | v2=[%s]',
      [Ord(FTts.EngineKind), SherpaTtsBridgeV1Status, SherpaTtsBridgeV2Status]));

  FTts.AttachEngine(FEngine);
  { WASAPI playback diagnosis (engine thread, right after the attach): engine
    volume and the permanent voice sound's is_playing state go to OnFallback
    (= the panel's debug log) so a silent driver session is visible in the
    log. ma_engine_play_sound itself runs a rock-solid %TEMP% WAV probe when
    the sound did NOT come up - if even the probe stays silent, the engine /
    driver session is dead and the log says so. SAPI mode has no sound. }
  if FTts.EngineKind = tekSherpaPiper then
  begin
    HandleFallback(Self, Format('Playback check: engine volume %.2f, voice sound playing=%d', [ma_engine_get_volume(FEngine), Integer(ma_sound_is_playing(FTts.Sound))]));
    if ma_sound_is_playing(FTts.Sound) = 0 then
    begin
      HandleFallback(Self, 'Voice sound not playing - running %TEMP% WAV probe through ma_engine_play_sound.');
      if not RunWavProbe then
        HandleFallback(Self, 'WAV probe stayed silent too - the engine session is dead; check WASAPI shared mode / default output device.')
      else
        HandleFallback(Self, 'WAV probe audible - playback path OK; the voice sound needs a driver-side start.');
    end;
  end;
end;

procedure TYutaniVoicePipeline.HandlePartial(Sender: TObject; const AText: string);
begin
  if Assigned(FOnHeard) then
    FOnHeard(Self, AText, False);
end;

procedure TYutaniVoicePipeline.HandleFinal(Sender: TObject; const AText: string);
begin
  { Mic-Lip-Sync (VTuber/OBS) mode: the microphone is only the mouth
    animation source - recognized text never reaches the dialog logic, so
    the AI is not spammed with the creator's voice-over. }
  if FMicLipSyncOnly then
    Exit;

  if Assigned(FOnHeard) then
    FOnHeard(Self, AText, True);

  // demo behavior: echo everything back through the avatar voice
  if FAutoReply and (Trim(AText) <> '') then
    Say('Du hast gesagt: ' + AText);
end;

procedure TYutaniVoicePipeline.HandleTtsStart(Sender: TObject; const AText: string);
begin
  { Anti-echo: mute the recognizer while the avatar speaks so it does not
    transcribe its own voice through the microphone. }
  if FStt <> nil then
    FStt.Muted := True;
  if FWhisperStt <> nil then
    FWhisperStt.Muted := True;
  if Assigned(FOnTtsStart) then
    FOnTtsStart(Self, AText);
end;

procedure TYutaniVoicePipeline.HandleTtsEnd(Sender: TObject; const AText: string);
begin
  { Anti-echo release: un-mute and let the recognizer pick up the user
    again; SetMuted already reset any half-utterance buffered on mute. }
  if FStt <> nil then
    FStt.Muted := False;
  if FWhisperStt <> nil then
    FWhisperStt.Muted := False;
  if Assigned(FOnTtsEnd) then
    FOnTtsEnd(Self, AText);
end;

procedure TYutaniVoicePipeline.HandleTtsError(Sender: TObject; const AMsg: string);
begin
  if Assigned(FOnError) then
    FOnError(Self, AMsg);
end;

procedure TYutaniVoicePipeline.HandleFallback(Sender: TObject; const AMsg: string);
begin
  if Assigned(FOnFallback) then
    FOnFallback(Self, AMsg);
end;

function TYutaniVoicePipeline.RunWavProbe: Boolean;
{ Rock-solid playback probe: writes a short 440 Hz beep WAV into %TEMP% and
  plays it through ma_engine_play_sound, bypassing the permanent voice sound
  and its data source completely. Returns True when the engine accepted the
  file - audibility is the user's ears, but a MA_SUCCESS here proves engine
  AND driver session actually render samples. }
const
  PROBE_RATE = 22050;   // piper-typical rate: no mix format renegotiation
  PROBE_LEN = 440;     // ~20 ms of 440 Hz sine beep
var
  TempWav: string;
  WavPathA: AnsiString;
  FS: TFileStream;
  I: Integer;
  Sample: SmallInt;
  { little-endian 32-bit write helper: WriteBuffer(@value, 4) on a local }

  procedure W32(const V: Integer);
  begin
    FS.WriteBuffer(V, 4);
  end;
  { little-endian 16-bit write helper }
  procedure W16(const V: SmallInt);
  begin
    FS.WriteBuffer(V, 2);
  end;
  { 4-char file tag helper: takes an AnsiString - a plain 'RIFF' literal
    would arrive as UTF-16 and write NUL-padded garbage into the header. }
  procedure WTag(const S: AnsiString);
  var
    J: Integer;
    C: AnsiChar;
  begin
    for J := 1 to 4 do
    begin
      C := S[J];
      FS.WriteBuffer(C, 1);
    end;
  end;

begin
  Result := False;
  if FEngine = nil then
    Exit;
  TempWav := IncludeTrailingPathDelimiter(GetEnvironmentVariable('TEMP')) + 'yutani_probe.wav';
  try
    FS := TFileStream.Create(TempWav, fmCreate);
    try
      // canonical 44-byte PCM WAV header: mono, 16-bit, PROBE_RATE
      WTag('RIFF');
      W32(36 + PROBE_LEN * 2);      // RIFF chunk size (file - 8)
      WTag('WAVE');
      WTag('fmt ');
      W32(16);                       // fmt chunk size
      W16(1);                        // PCM
      W16(1);                        // channels
      W32(PROBE_RATE);               // sample rate
      W32(PROBE_RATE * 2);           // byte rate
      W16(2);                        // block align
      W16(16);                       // bits per sample
      WTag('data');
      W32(PROBE_LEN * 2);            // data size
      for I := 0 to PROBE_LEN - 1 do
      begin
        Sample := SmallInt(Trunc(12000 * Sin(2 * Pi * 440 * I / PROBE_RATE)));
        W16(Sample);
      end;
    finally
      FS.Free;
    end;
  except
    Exit; // %TEMP% not writable - no probe, stay silent-safe
  end;

  { PAnsiChar path (ANSI, no wide API): ma_engine_play_sound takes the file
    name as PAnsiChar; nil group = the engine's default sound group. }
  WavPathA := AnsiString(TempWav);
  Result := ma_engine_play_sound(FEngine, PAnsiChar(WavPathA), nil) = MA_SUCCESS;
end;

procedure TYutaniVoicePipeline.Say(const AText: string);
begin
  if FTts <> nil then
    FTts.Speak(AText);
end;

procedure TYutaniVoicePipeline.UpdateMicAmplitude(const Data: Pointer; FrameCount: Cardinal);
var
  I: Integer;
  Smp: PSmallInt;
  Sum: Double;
  Rms, Target: Single;
const
  { Same envelope shape as the TTS path: fast attack, slow release, so the
    mouth opens crisply and closes softly. Mic levels are far quieter than
    the synthesized playback, so the normalization is more generous. }
  ATTACK = 0.55;
  RELEASE = 0.12;
begin
  if (Data = nil) or (FrameCount = 0) then
  begin
    FMicAmplitude := FMicAmplitude * (1.0 - RELEASE);
    Exit;
  end;
  Smp := Data;
  Sum := 0.0;
  for I := 0 to Integer(FrameCount) - 1 do
    Sum := Sum + (Smp[I] / 32768.0) * (Smp[I] / 32768.0);
  Rms := Sqrt(Sum / FrameCount);
  Target := Min(1.0, Rms * 9.0);
  if Target > FMicAmplitude then
    FMicAmplitude := FMicAmplitude + (Target - FMicAmplitude) * ATTACK
  else
    FMicAmplitude := FMicAmplitude + (Target - FMicAmplitude) * RELEASE;
end;

function TYutaniVoicePipeline.GetMicLipSyncOnly: Boolean;
begin
  Result := FMicLipSyncOnly;
end;

procedure TYutaniVoicePipeline.SetMicLipSyncOnly(const Value: Boolean);
begin
  { Only meaningful before Setup opens the capture device: when no STT is
    available, LipSyncOnly is what keeps the microphone alive at all. Set
    afterwards it still gates OnHeard (see HandleFinal), but a device the
    setup skipped cannot be conjured up retroactively. }
  FMicLipSyncOnly := Value;
  if (not Value) and (FStt = nil) and (FDevice = nil) then
    FMicAmplitude := 0.0;
end;

function TYutaniVoicePipeline.GetMicMuted: Boolean;
begin
  { The two recognizer kinds are mutually exclusive - exactly one is alive
    after Setup (or none). }
  if FStt <> nil then
    Result := FStt.Muted
  else if FWhisperStt <> nil then
    Result := FWhisperStt.Muted
  else
    Result := False;
end;

procedure TYutaniVoicePipeline.SetMicMuted(const Value: Boolean);
begin
  { Delegates to the recognizer's mute (thread-safe, resets any buffered
    half-utterance on mute); no-op when STT is not available. Both
    recognizers are covered - only one of them is alive at a time. }
  if FStt <> nil then
    FStt.Muted := Value;
  if FWhisperStt <> nil then
    FWhisperStt.Muted := Value;
end;

procedure TYutaniVoicePipeline.ShutUp;
begin
  if FTts <> nil then
    FTts.StopSpeaking;
end;

{ ----   - optional synth & SoundFont tools -------------------------------- }

procedure TYutaniVoicePipeline.SynthPlay(AKind: TYutaniSynthKind; ADurationMs: Integer; ANote: Integer);
const
  { Musical defaults per tool (Hz): the classic alert beep, a bright bell, a
    warm e-piano chord root, the supersaw lead and the low pluck root - the
    same register choices the SedaiAudioSample demo buttons use. }
  FREQS: array[skBeep..skPluck] of Single = (1046.5, 880.0, 440.0, 440.0, 220.0);
var
  E: TYutaniSeqEvent;
begin
  { [synth:<kind>[:<note>][:<duration_ms>]]: SCHEDULES the sedai voice on
    the sequencer - ANote >= 0 picks the pitch by MIDI note (converted to
    Hz via 440 * 2^((note-69)/12)), -1 keeps the kind's default register.
    An auto-stop cuts the voice after ADurationMs (bell / e-piano /
    supersaw / pluck have no note-off of their own - without it they ring
    forever, the Dauerton bug), running voices end before every new
    trigger, and back-to-back tags chain into a melody. }
  TMonitor.Enter(YutaniSynthLock);
  try
    if YutaniSedaiReady then
    begin
      FillChar(E, SizeOf(E), 0);
      E.Kind := seqSedaiVoice;
      E.SedaiKind := AKind;
      E.DurMs := EnsureRange(ADurationMs, SYNTH_DUR_MIN, SYNTH_DUR_MAX);
      if ANote >= 0 then
        E.Freq := 440.0 * Power(2.0, (EnsureRange(ANote, SYNTH_NOTE_MIN, SYNTH_NOTE_MAX) - 69) / 12.0)
      else
        E.Freq := FREQS[AKind];
      YutaniSeqAddSedai(E);
      YutaniTsfStartStream;
    end;
  finally
    TMonitor.Exit(YutaniSynthLock);
  end;
end;

procedure TYutaniVoicePipeline.SynthPlayNote(ANote: Integer; ADurationMs: Integer);
var
  E: TYutaniSeqEvent;
begin
  { [synth:midi:<note>[:<duration_ms>]]: clamps the note (0..127), converts
    it to a frequency and schedules sedai's PlayNote helper (amplitude 0.4,
    its native duration ADurationMs plus the auto-stop backstop). }
  TMonitor.Enter(YutaniSynthLock);
  try
    if YutaniSedaiReady and Assigned(YutaniSedaiPlayNote) then
    begin
      FillChar(E, SizeOf(E), 0);
      E.Kind := seqSedaiNote;
      E.Note := EnsureRange(ANote, SYNTH_NOTE_MIN, SYNTH_NOTE_MAX);
      E.Freq := 440.0 * Power(2.0, (E.Note - 69) / 12.0);
      E.Amplitude := 0.4;
      E.DurMs := EnsureRange(ADurationMs, SYNTH_DUR_MIN, SYNTH_DUR_MAX);
      YutaniSeqAddSedai(E);
      YutaniTsfStartStream;
    end;
  finally
    TMonitor.Exit(YutaniSynthLock);
  end;
end;

procedure TYutaniVoicePipeline.SynthPlaySf2(const ASf2Path: string; ANote: Integer; ADurationMs: Integer; APreset: Integer; AVelocity: Single);
var
  E: TYutaniSeqEvent;
begin
  { SoundFont note: ASf2Path <> '' switches the .sf2 first (thread-safe,
    running voices end via tsf_note_off_all, a failed switch keeps the
    current font); an empty path keeps whatever is loaded and falls back to
    8bitsf.SF2 beside the EXE. The note rides the sequencer queue with its
    OWN DurationMs - once that elapsed, the render thread fires
    tsf_channel_note_off automatically, so sustain presets (organ, strings,
    8-bit leads) never hang. }
  TMonitor.Enter(YutaniSynthLock);
  try
    if Trim(ASf2Path) <> '' then
      YutaniTsfLoadFontLocked(Trim(ASf2Path));
    if YutaniTsfEnsureLoaded <> nil then
    begin
      FillChar(E, SizeOf(E), 0);
      E.Kind := seqSf2Note;
      E.Channel := 0;
      E.Note := EnsureRange(ANote, SYNTH_NOTE_MIN, SYNTH_NOTE_MAX);
      E.Preset := Max(0, APreset);
      E.Velocity := EnsureRange(AVelocity, 0.05, 1.0);
      E.DurMs := EnsureRange(ADurationMs, SYNTH_DUR_MIN, SYNTH_DUR_MAX);
      YutaniSeqAdd(E);
      YutaniTsfStartStream;
    end;
  finally
    TMonitor.Exit(YutaniSynthLock);
  end;
end;

function TYutaniVoicePipeline.LoadSoundfont(const AFilePath: string): Boolean;
var
  Sf2Path: string;
begin
  { Loads / swaps the .sf2 SoundFont for the [synth:sf2] tags - thread-safe
    under YutaniSynthLock (running voices end through tsf_note_off_all
    before the old handle closes; the render thread's chunk lock makes the
    swap invisible to it). An empty / vanished AFilePath falls back to the
    standard 8bitsf.SF2 beside the EXE; the result reports whether a font
    is LIVE afterwards (missing DLL / unreadable file = False). }
  Sf2Path := Trim(AFilePath);
  if (Sf2Path <> '') and (not FileExists(Sf2Path)) then
    Sf2Path := '';
  if Sf2Path = '' then
    Sf2Path := ExtractFilePath(ParamStr(0)) + SYNTH_TSF_DEFAULT_FONT;
  TMonitor.Enter(YutaniSynthLock);
  try
    { Remember the requested path either way: EnsureLoaded retries it (with
      the EXE fallback) on the next chime after a failed load. }
    YutaniTsfSf2Path := Sf2Path;
    Result := YutaniTsfLoadFontLocked(Sf2Path);
  finally
    TMonitor.Exit(YutaniSynthLock);
  end;
end;

procedure TYutaniVoicePipeline.SynthStopAll;
begin
  { One switch cuts BOTH engines instantly: the pending schedule drops,
    every sedai voice ends (StopAll) and every SoundFont note ends
    (tsf_note_off_all, active-note list cleared). The waveOut stream itself
    stays warm - the render thread parks after the idle timeout, so the
    next chime starts without a device re-open. Called from the avatar's
    StopSpeaking / StopAll. }
  TMonitor.Enter(YutaniSynthLock);
  try
    SetLength(YutaniSeqQueue, 0);
    SetLength(YutaniSf2Active, 0);
    if (YutaniSedaiDll <> 0) and Assigned(YutaniSedaiStopAll) then
    begin
      YutaniSedaiStopAll;
    end;
    if (YutaniTsfHandle <> nil) and Assigned(YutaniTsfNoteOffAll) then
      YutaniTsfNoteOffAll(YutaniTsfHandle);
  finally
    TMonitor.Exit(YutaniSynthLock);
  end;
end;

function TYutaniVoicePipeline.GetSynthAvailable: Boolean;
begin
  TMonitor.Enter(YutaniSynthLock);
  try
    Result := (YutaniSedaiDll <> 0) or (YutaniTsfDll <> 0);
  finally
    TMonitor.Exit(YutaniSynthLock);
  end;
end;

function TYutaniVoicePipeline.GetAmplitude: Single;
begin
  { Mic-Lip-Sync mode reads the live microphone envelope; the TTS playback
    envelope is meaningless there (nothing is being synthesized). While the
    avatar itself speaks, the TTS amplitude wins so the mouth follows the
    voice the audience hears. }
  if FMicLipSyncOnly and (not GetIsSpeaking) then
    Result := FMicAmplitude
  else if FTts <> nil then
    Result := FTts.CurrentAmplitude
  else
    Result := 0.0;
end;

function TYutaniVoicePipeline.GetIsSpeaking: Boolean;
begin
  Result := (FTts <> nil) and FTts.IsSpeaking;
end;

function TYutaniVoicePipeline.NumSpeakersFromOnnxJson(const AModelPath: string): Integer;
{   - reads the piper voice's sidecar .onnx.json (the file the piper export
  writes next to the model) and extracts 'num_speakers'. Returns 1 when the
  file or the key is absent / malformed - the single-speaker default that
  keeps every existing voice working unchanged. Parsing stays deliberately
  textual (Pos / TryStrToInt over the number directly after the key) so the
  pipeline needs no JSON unit here; the sidecar's flat layout makes this
  robust against every piper version's field order. }
var
  JsonPath, S: string;
  KeyPos, NumStart, I: Integer;
  NumTxt: string;
  Parsed: Integer;
begin
  Result := 1;
  if (Trim(AModelPath) = '') or (not FileExists(AModelPath)) then
    Exit;
  { APiperModelPath is already resolved to a concrete .onnx file by the
    caller (Setup receives the resolved PiperModel from the avatar side);
    a folder form gets the .json beside it probed too, harmless when absent. }
  JsonPath := ChangeFileExt(AModelPath, '.onnx.json');
  if not FileExists(JsonPath) then
    JsonPath := AModelPath + '.json';
  if not FileExists(JsonPath) then
    Exit;
  try
    S := TFile.ReadAllText(JsonPath, TEncoding.UTF8);
  except
    Exit; // unreadable sidecar (locked / encoding trouble) -> default 1
  end;
  KeyPos := Pos('"num_speakers"', S);
  if KeyPos = 0 then
    Exit;
  { Skip the key, the colon and any whitespace; then collect the digits. }
  NumStart := KeyPos + Length('"num_speakers"');
  while (NumStart <= Length(S)) and (S[NumStart] <> ':') do
    Inc(NumStart);
  Inc(NumStart);
  while (NumStart <= Length(S)) and (CharInSet(S[NumStart], [' ', #9, #10, #13])) do
    Inc(NumStart);
  NumTxt := '';
  I := NumStart;
  while (I <= Length(S)) and (CharInSet(S[I], ['0'..'9'])) do
  begin
    NumTxt := NumTxt + S[I];
    Inc(I);
  end;
  if (NumTxt <> '') and TryStrToInt(NumTxt, Parsed) and (Parsed >= 1) then
    Result := Parsed;
end;

function TYutaniVoicePipeline.GetSpeakerId: Integer;
begin
  if FTts <> nil then
    Result := FTts.SpeakerId
  else
    Result := FSpeakerId;
end;

procedure TYutaniVoicePipeline.SetSpeakerId(const Value: Integer);
var
  Clamped: Integer;
begin
  { Clamp into 0..Max(0, NumSpeakers - 1) - an out-of-range id would make
    the bridge generation fail and the avatar fall back to SAPI mid-speech.
    The value is stored (pre-pipeline setup) AND forwarded live to the TTS
    instance, so the panel spinner takes effect with the next utterance. }
  Clamped := Value;
  if Clamped < 0 then
    Clamped := 0;
  if (FNumSpeakers > 1) and (Clamped > FNumSpeakers - 1) then
    Clamped := FNumSpeakers - 1;
  FSpeakerId := Clamped;
  if FTts <> nil then
    FTts.SpeakerId := Clamped;
end;

function TYutaniVoicePipeline.GetNumSpeakers: Integer;
begin
  Result := FNumSpeakers;
end;

initialization
  YutaniActivePipeline := nil;
  {   - synth tools: one process-wide lock for the shared DLL state, created
    before any pipeline can play a chime and freed in finalization. }
  if YutaniSynthLock = nil then
    YutaniSynthLock := TObject.Create;

finalization
  {   - synth tools: tear the optional tsf stream down FIRST (thread join +
    waveOut close) and only THEN drop the lock and close the loaded
    instrument. YutaniTsfStopStream manages its own locking - NEVER wrap it
    in TMonitor.Enter here: its WaitFor would deadlock against the render
    loop, which needs the lock every iteration (the old persistent-thread
    design never took the lock inside the loop, the sequencer does). The
    DLLs themselves stay loaded until process death - FreeLibrary here
    would race the RTL's own finalization order. }
  if (YutaniTsfThread <> nil) or (YutaniTsfWaveOut <> 0) then
    YutaniTsfStopStream;
  if YutaniSynthLock <> nil then
  begin
    TMonitor.Enter(YutaniSynthLock);
    try
      if YutaniTsfHandle <> nil then
      begin
        YutaniTsfClose(YutaniTsfHandle);
        YutaniTsfHandle := nil;
      end;
    finally
      TMonitor.Exit(YutaniSynthLock);
    end;
    FreeAndNil(YutaniSynthLock);
  end
  else
  begin
    { Lock never created (no pipeline ever built): still close the instrument
      if one was somehow loaded - a nil-lock guard so finalization never AVs. }
    if YutaniTsfHandle <> nil then
    begin
      YutaniTsfClose(YutaniTsfHandle);
      YutaniTsfHandle := nil;
    end;
  end;

end.

