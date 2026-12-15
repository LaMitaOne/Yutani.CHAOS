unit Yutani.Audio.Whisper;
(*==============================================================================*
 *  Yutani.Audio.Whisper - Offline Speech-to-Text via whisper.dll (whisper.cpp)
 *------------------------------------------------------------------------------
 *  Version: 1.0
 *  Author : Lara Miriam Tamy Reschke / LamitaOne
 *  License: MIT (this unit); whisper.cpp itself is MIT (github.com/ggml-org/
 *           whisper.cpp), the GGML models are distributed by OpenAI / the
 *           whisper.cpp project on Hugging Face.
 *
 *  Fast, 100% offline, GPU-accelerated Speech-to-Text for Delphi, built on
 *  whisper.cpp ('whisper.dll'). It runs OpenAI's Whisper transformer
 *  models locally on the machine:
 *    - multi-language (99 languages) and code-switching capable: mixed
 *      German/English inside one utterance is recognized without switching
 *      models (use Language = 'auto'),
 *    - full punctuation and capitalization out of the box - unlike Vosk,
 *      the transcript comes back as ready-to-display text,
 *    - GPU-accelerated via Vulkan (or CUDA) through the ggml backends,
 *      with a pure CPU fallback when no GPU is available.
 *
 *  --- Win64 ABI safety (struct-by-value carriers) ------------------------------
 *
 *  whisper.cpp has grown BOTH public parameter structs over the release
 *  line: 'struct whisper_context_params' gained additional fields after
 *  v1.7.4 / v1.8.x, and 'struct whisper_full_params' gained trailing
 *  fields (built-in VAD settings, no_timestamps, ...) as well. Both structs
 *  are passed BY VALUE to whisper_init_from_file_with_params and
 *  whisper_full: the Win64 ABI hands the DLL a hidden pointer to a
 *  caller-made stack copy, and the DLL then reads its OWN sizeof(struct)
 *  bytes from that copy. Passing the outdated 56-byte mirror record let
 *  whisper.dll read past the end of the copy into foreign stack memory and
 *  crashed the process with 0xC0000409 (STATUS_STACK_BUFFER_OVERRUN /
 *  __fastfail). This version therefore never hands the DLL a mirror-sized
 *  buffer:
 *
 *    - UseGPU = True (default): the model is loaded via the classic
 *      whisper_init_from_file(path: PAnsiChar) entry point, which takes
 *      NO struct argument at all - 0% ABI risk. whisper.cpp then uses its
 *      own default context params (use_gpu = true): the GPU backends
 *      (Vulkan/CUDA) are activated automatically when they are present,
 *      with the built-in CPU fallback when they are not.
 *    - UseGPU = False: whisper_init_from_file_with_params receives a
 *      generous 256-byte carrier record (TWhisperContextParams256) that
 *      was filled from the DLL's own whisper_context_default_params_by_ref
 *      defaults; byte 0 (use_gpu) is patched afterwards.
 *    - whisper_full receives a 512-byte carrier (TWhisperFullParamsSafe,
 *      a variant record overlaying the typed mirror fields and the raw
 *      bytes) filled from whisper_full_default_params_by_ref. Whatever
 *      whisper.cpp release is loaded (v1.7.0, v1.7.6, v1.8.x, ...), the
 *      DLL can never read past the struct end into foreign stack memory.
 *    - The copies out of the *_by_ref heap blocks are bounded by
 *      VirtualQuery: they never read beyond the committed memory region
 *      of the source block, whatever its true allocation size is.
 *
 *  --- Setup -------------------------------------------------------------------
 *
 *  1. Download a whisper.cpp release (v1.7.x line or newer - this wrapper
 *     uses the 'whisper_full_default_params_by_ref' /
 *     'whisper_context_default_params_by_ref' entry points added in that
 *     series) from:
 *       https://github.com/ggml-org/whisper.cpp/releases
 *  2. Copy 'whisper.dll' and ALL dependent 'ggml*.dll' files (ggml.dll,
 *     ggml-base.dll, ggml-cpu.dll, ggml-vulkan.dll, ...) from the release
 *     zip into
 *       .\whisper\      (next to your EXE)
 *     SetDllDirectoryW points the Windows loader at that folder while
 *     whisper.dll is loaded, so the dependent ggml DLLs - and the Vulkan
 *     ICD chain that ggml-vulkan.dll loads on demand - resolve without
 *     touching the system PATH.
 *  3. Download a GGML model file (*.bin) from:
 *       https://huggingface.co/ggerganov/whisper.cpp/tree/main
 *     Recommended models:
 *       ggml-small.bin            (~466 MB, fast, good for live demos)
 *       ggml-large-v3-turbo.bin   (~1.5 GB, best quality / speed trade-off)
 *     and put it into .\whisper\ as well. The model path passed to the
 *     constructor is a FILE path to such a *.bin file.
 *  4. Vulkan builds additionally ship the Vulkan runtime DLLs in the release
 *     zip - keep them next to ggml-vulkan.dll. On machines without a usable
 *     GPU, whisper.cpp falls back to CPU decoding (slower, still works).
 *
 *  --- Architecture -------------------------------------------------------------
 *
 *  whisper_full() can take anywhere from tens of milliseconds (GPU, small
 *  model, short chunk) to several SECONDS (CPU, large model, long chunk).
 *  An audio capture callback (MiniAudio, MMSystem, ...) however must return
 *  within a few milliseconds or the driver drops input buffers. Running the
 *  recognizer directly inside the capture callback - like the synchronous
 *  Vosk wrapper (Yutani.Audio.Vosk.pas) does - would therefore stall the
 *  whole audio pipeline whenever Whisper decodes.
 *
 *  This unit decouples the two sides:
 *
 *    capture thread (producer)                 worker thread (consumer)
 *    --------------------------                ------------------------------
 *    FeedPCM16()                               TWhisperWorkerThread.Execute
 *      converts SmallInt PCM -> float,          drains the ring buffer,
 *      RingWrite() into a lock-free             runs an energy VAD (RMS),
 *      SPSC ring buffer,                        accumulates utterances,
 *      InterlockedExchange publish,             whisper_full() decode,
 *      SetEvent -> wake worker                  OnPartialResult / OnFinalResult
 *
 *  - The ring buffer is lock-free (SPSC, power-of-two capacity, using
 *    InterlockedExchange as publish barrier; assumes x86/x64 TSO) - the
 *    same pattern as PasLibVlcCrossfadePlayer.pas. FeedPCM16() never
 *    blocks, never takes a lock, and is safe to call from any audio
 *    callback thread.
 *  - The worker thread wakes on SetEvent (or a 100 ms poll timeout),
 *    drains everything currently queued, and feeds it through an energy
 *    VAD: RMS-per-20-ms-window with a hysteresis (enter speech above
 *    WHISPER_VAD_RMS_ON, leave below WHISPER_VAD_RMS_OFF). While speech
 *    is ongoing, the accumulated utterance is decoded periodically
 *    (~1 s cadence) and reported via OnPartialResult. After ~0.6 s of
 *    silence (WHISPER_VAD_SILENCE_MS) the whole section is decoded once
 *    more as a whole and reported via OnFinalResult; only then the ring
 *    read cursor has already advanced past the utterance.
 *  - Decoding happens EXCLUSIVELY on the worker thread. The audio callback
 *    thread only does a trivial int->float conversion plus one ring write.
 *  - Events fire on the worker thread (not the capture thread, not the
 *    main thread!). UI code must marshal via TThread.Queue - see the
 *    demo uMain.pas.
 *
 *  --- Threading model ----------------------------------------------------------
 *
 *  - FeedPCM16 / Muted:        lock-free, callable from any thread.
 *  - Language / Threads:       settable from any thread (short critical
 *                              section); take effect at the NEXT decode.
 *  - Reset / Flush:            signal the worker via flags + SetEvent.
 *                              Flush additionally WAITS until the worker
 *                              has decoded and fired the final result
 *                              (bounded by WHISPER_FLUSH_WAIT_MS), so the
 *                              classic "flush before stopping capture"
 *                              sequence cannot lose the last words.
 *  - UseGPU:                   construction-time setting (whisper_context_
 *                              params is evaluated when the model loads).
 *  - The instance is protected by a critical section for lifecycle and
 *    property access; the audio hot path does NOT touch it.
 *
 *  Audio format required by FeedPCM16: 16-bit signed little-endian PCM,
 *  MONO, 16000 Hz. Whisper accepts no other sample rate - configure the
 *  capture device accordingly (the demo shows the MMSystem setup).
 *
 *  --- Usage ----------------------------------------------------------------------
 *
 *    Whisper := TYutaniWhisperSTT.Create(ExtractFilePath(ParamStr(0)) +
 *      'whisper\ggml-small.bin', 16000, True);
 *    if Whisper.Active then
 *    begin
 *      Whisper.Language := 'auto';   // nil -> auto-detect / code-switching
 *      Whisper.Threads := 4;
 *      Whisper.OnPartialResult := MyPartialHandler;  // marshal to UI thread!
 *      Whisper.OnFinalResult := MyFinalHandler;
 *      ...
 *      // inside the capture callback:
 *      Whisper.FeedPCM16(Buffer, ByteCount);
 *      ...
 *      Whisper.Flush;   // decode pending speech -> OnFinalResult
 *    end;
 *
 *  Uses only: System.SysUtils, System.Classes, System.SyncObjs, System.Math,
 *  Winapi.Windows.
 *  Target: Win64, Delphi 11 / 12 / 13.
 *
 *==============================================================================*)

interface

uses
  System.SysUtils, System.Classes, System.SyncObjs, System.Math, Winapi.Windows;

const
  WHISPER_LIB = 'whisper.dll';
  // All whisper.cpp runtime DLLs (whisper.dll + ggml*.dll) and the GGML
  // model files (*.bin) live in this folder next to the EXE. SetDllDirectoryW
  // points the Windows loader there while whisper.dll is loaded, so the
  // dependent ggml*.dll files resolve from that folder as well.
  WHISPER_SUBDIR = 'whisper';

  // Whisper processes 16 kHz mono float PCM - exactly one supported rate.
  WHISPER_DEFAULT_SAMPLE_RATE = 16000;

  // Default decoder thread count for whisper_full_params.n_threads
  // (CPU-side; the GPU path via Vulkan is not affected by this value).
  WHISPER_DEFAULT_THREADS = 4;

  // Default value of the Language property. 'auto' passes nil to
  // whisper_full_params.language: whisper then auto-detects the spoken
  // language per decode, which also handles code-switching (e.g. German
  // and English mixed inside one utterance).
  WHISPER_DEFAULT_LANGUAGE = 'auto';

  // Values for whisper_full_params.strategy (C: enum whisper_sampling_strategy).
  WHISPER_SAMPLING_GREEDY = 0;
  WHISPER_SAMPLING_BEAM_SEARCH = 1;

  { ---- Lock-free SPSC ring buffer (see PasLibVlcCrossfadePlayer.pas) ------
    2^19 samples = 524288 floats = ~32.8 s of head-room @ 16 kHz mono. That
    is far more than one whisper_full decode can ever take, so the producer
    never overflows while the worker is busy decoding. }
  WHISPER_RING_POWER = 19;
  WHISPER_RING_SAMPLES = 1 shl WHISPER_RING_POWER;

  { ---- Energy VAD (RMS hysteresis) ----------------------------------------
    Two thresholds form a hysteresis so the state does not flicker at a
    noisy boundary: speech starts once a 20 ms window's RMS rises above
    WHISPER_VAD_RMS_ON (~-46 dBFS) and ends only after WHISPER_VAD_SILENCE_MS
    of continuously-below-WHISPER_VAD_RMS_OFF audio. }
  WHISPER_VAD_RMS_ON = 0.0050;        // enter speech above this RMS
  WHISPER_VAD_RMS_OFF = 0.0025;       // leave speech below this RMS
  WHISPER_VAD_SILENCE_MS = 600;       // end of utterance after ~0.6 s silence
  WHISPER_VAD_MIN_SPEECH_MS = 250;    // blips shorter than this are discarded
  WHISPER_VAD_PREROLL_MS = 320;       // audio kept before the speech onset

  // While speaking, the accumulated utterance is decoded and reported via
  // OnPartialResult roughly every WHISPER_PARTIAL_INTERVAL_MS.
  WHISPER_PARTIAL_INTERVAL_MS = 1000;

  // Hard cap for one utterance: after 30 s of continuous speech the
  // section is finalized (decoded + OnFinalResult) so latency stays bounded.
  WHISPER_MAX_UTTERANCE_MS = 30000;

  // Upper bound for the synchronous wait inside Flush() - large models on
  // slow CPUs may need a moment for the final decode.
  WHISPER_FLUSH_WAIT_MS = 10000;

type
  // Opaque handles (we use Pointer exactly like MiniAudio4Delphi does)
  whisper_context = Pointer;

  whisper_state = Pointer;

  (* ---- C API parameter records --------------------------------------------
    Both records below mirror the field order of whisper.h of the whisper.cpp
    v1.7.x release line (1 byte bools, 4-byte ints and floats, 8-byte
    pointers, natural alignment - same as MSVC / Delphi Win64 default record
    layout). They are used as TYPED OVERLAYS into the oversized by-value
    carriers declared further down; the records themselves are never passed
    by value across the DLL boundary anymore, so a size mismatch with a
    newer whisper.cpp release can no longer crash the process (see "Win64
    ABI safety" in the unit header). The *_by_ref parameter factories plus
    whisper_free_params / whisper_free_context_params provide the DLL's own
    defaults without any struct-by-value RETURN (their ABI is much more
    fragile in interop) - and their heap blocks are copied into the carriers
    with a VirtualQuery-bounded, allocation-safe copy. *)

  (* struct whisper_aheads (only a placeholder so the outer record layout
    matches - DTW token timestamps are not used by this wrapper) *)
  TWhisperAheads = record
    n_heads: NativeUInt;       // size_t
    heads: Pointer;            // const whisper_ahead *
  end;

  (* struct whisper_vad_params - built-in Silero VAD settings. This wrapper
    runs its OWN energy VAD in Delphi and keeps the built-in VAD disabled. *)
  TWhisperVadParams = record
    threshold: Single;                // probability threshold for speech
    min_speech_duration_ms: Integer;
    min_silence_duration_ms: Integer;
    max_speech_duration_s: Single;
    speech_pad_ms: Integer;
    samples_overlap: Single;
  end;

  (* struct whisper_context_params (v1.7.x: use_gpu, flash_attn, gpu_device
    plus the experimental DTW block). Newer releases may append more fields -
    the carrier below covers that. Only use_gpu is evaluated here. *)
  TWhisperContextParams = record
    use_gpu: Boolean;                    // 0: Vulkan/CUDA acceleration
    flash_attn: Boolean;                 // 1: experimental Flash Attention
    gpu_device: Integer;                 // 4: CUDA device id
    dtw_token_timestamps: Boolean;       // 8
    dtw_aheads_preset: Integer;          // 12: C enum = int32
    dtw_n_top: Integer;                  // 16
    dtw_aheads: TWhisperAheads;          // 24 (8-byte aligned)
    dtw_mem_size: NativeUInt;            // 48: size_t
  end;

  { ---- C API callback signatures (ggml_abort_callback etc.) -------------- }

  TWhisperNewSegmentCallback = procedure(ctx: whisper_context; state: whisper_state;
    n_new: Integer; user_data: Pointer); cdecl;

  TWhisperProgressCallback = procedure(ctx: whisper_context; state: whisper_state;
    progress: Integer; user_data: Pointer); cdecl;

  TWhisperEncoderBeginCallback = function(ctx: whisper_context; state: whisper_state;
    user_data: Pointer): Boolean; cdecl;

  // ggml_abort_callback: whisper_full calls this periodically during the
  // decode; returning True aborts the computation. Used to make teardown
  // fast instead of waiting for a long CPU decode to finish.
  TWhisperAbortCallback = function(abort_data: Pointer): Boolean; cdecl;

  (* struct whisper_full_params (v1.7.x field order - see the WARNING above).
    The nested C structs 'greedy' and 'beam_search' are flattened into the
    best_of / beam_size / patience fields at the same offsets. Callbacks
    that this wrapper never uses are kept as typed cdecl pointers and stay
    nil. Newer whisper.cpp releases may append more fields at the end (VAD
    settings, no_timestamps, ...) - the 512-byte carrier below covers that. *)
  TWhisperFullParams = record
    strategy: Integer;                   // 0: WHISPER_SAMPLING_*
    n_threads: Integer;                  // 4
    n_max_text_ctx: Integer;             // 8
    offset_ms: Integer;                  // 12
    duration_ms: Integer;                // 16
    translate: Boolean;                  // 20
    no_context: Boolean;                 // 21
    no_timestamps: Boolean;              // 22
    single_segment: Boolean;             // 23: force single segment (streaming)
    print_special: Boolean;              // 24
    print_progress: Boolean;             // 25
    print_realtime: Boolean;             // 26
    print_timestamps: Boolean;           // 27
    token_timestamps: Boolean;           // 28
    thold_pt: Single;                    // 32
    thold_ptsum: Single;                 // 36
    max_len: Integer;                    // 40
    split_on_word: Boolean;              // 44
    max_tokens: Integer;                 // 48
    debug_mode: Boolean;                 // 52
    audio_ctx: Integer;                  // 56
    tdrz_enable: Boolean;                // 60
    suppress_regex: PAnsiChar;           // 64
    initial_prompt: PAnsiChar;           // 72
    carry_initial_prompt: Boolean;       // 80
    prompt_tokens: Pointer;              // 88: const whisper_token *
    prompt_n_tokens: Integer;            // 96
    language: PAnsiChar;                 // 104: nil/'auto'/'en'/'de'/...
    detect_language: Boolean;            // 112
    suppress_blank: Boolean;             // 113
    suppress_nst: Boolean;               // 114
    temperature: Single;                 // 116
    max_initial_ts: Single;              // 120
    length_penalty: Single;              // 124
    temperature_inc: Single;             // 128
    entropy_thold: Single;               // 132
    logprob_thold: Single;               // 136
    no_speech_thold: Single;             // 140
    best_of: Integer;                    // 144: C greedy.best_of
    beam_size: Integer;                  // 148: C beam_search.beam_size
    patience: Single;                    // 152: C beam_search.patience
    new_segment_callback: TWhisperNewSegmentCallback;         // 160
    new_segment_callback_user_data: Pointer;                  // 168
    progress_callback: TWhisperProgressCallback;              // 176
    progress_callback_user_data: Pointer;                     // 184
    encoder_begin_callback: TWhisperEncoderBeginCallback;     // 192
    encoder_begin_callback_user_data: Pointer;                // 200
    abort_callback: TWhisperAbortCallback;                    // 208
    abort_callback_user_data: Pointer;                        // 216
    logits_filter_callback: Pointer;                          // 224
    logits_filter_callback_user_data: Pointer;                // 232
    grammar_rules: Pointer;              // 240: const whisper_grammar_element **
    n_grammar_rules: NativeUInt;         // 248: size_t
    i_start_rule: NativeUInt;            // 256: size_t
    grammar_penalty: Single;             // 264
    vad: Boolean;                        // 268: built-in Silero VAD (off here)
    vad_model_path: PAnsiChar;           // 272
    vad_params: TWhisperVadParams;       // 280 (24 bytes -> total 304)
  end;

  // Pointers to the records - returned by the *_by_ref parameter factories.
  PWhisperContextParams = ^TWhisperContextParams;

  PWhisperFullParams = ^TWhisperFullParams;

  (* ---- Win64 ABI-safe by-value carriers (the 0xC0000409 fix) --------------
    whisper_init_from_file_with_params and whisper_full take their parameter
    structs BY VALUE: the Win64 ABI passes every struct larger than 8 bytes
    as a hidden pointer to a caller-made stack copy, and whisper.dll then
    reads its OWN sizeof(struct) bytes from that copy. The mirror records
    above describe the v1.7.x layout; newer releases (v1.7.4+ / v1.8.x) grew
    the structs, so a mirror-sized copy would let the DLL read past its end
    into foreign stack memory -> 0xC0000409 STATUS_STACK_BUFFER_OVERRUN.
    The carriers below give the DLL generous room: whatever release is
    loaded, its sizeof(...) always fits into the carrier copy, and the
    bytes the DLL finds beyond the copied defaults are zero. *)

  // 256-byte carrier for whisper_context_params (true size in v1.7.x: 56).
  TWhisperContextParams256 = record
    Data: array[0..255] of Byte;
  end;

  // 512-byte carrier for whisper_full_params (true size in v1.7.x: 304).
  // The variant record overlays the typed mirror fields (for clean field
  // patching) and the raw bytes (for the default-bytes copy).
  TWhisperFullParamsSafe = record
    case Integer of
      0: (Fields: TWhisperFullParams);
      1: (Raw: array[0..511] of Byte);
  end;

  { ---- Uniform array pointer helpers (see PasLibVlcCrossfadePlayer.pas) ---
    Delphi cannot index a plain PSingle $POINTERMATH off by default),
    hence dedicated types pointing at a static array - which is naturally
    indexable. Used for the ring buffer, the accumulator and the S16->float
    conversion. }
  TSmallIntArray = array[0..(MaxInt div SizeOf(SmallInt)) - 1] of SmallInt;

  PSmallIntArray = ^TSmallIntArray;

  TSingleArray = array[0..(MaxInt div SizeOf(Single)) - 1] of Single;

  PSingleArray = ^TSingleArray;

  { ---- Lock-free SPSC ring buffer (mono float samples) --------------------
    Single-Producer = audio capture thread (FeedPCM16), Single-Consumer =
    the whisper worker thread. WriteIdx is published via InterlockedExchange;
    ReadIdx is exclusively owned by the consumer - exactly the pattern of
    PasLibVlcCrossfadePlayer.pas. }
  TRingBuffer = record
    Buf            : PSingleArray;   // CapSamples float values
    CapSamples     : Integer;     // power of two
    Mask           : Integer;     // CapSamples - 1
    WriteIdx       : Integer;     // samples produced (monotonic, mod 2^31)
    ReadIdx        : Integer;     // samples consumed (consumer only!)
    DroppedSamples : Integer;     // samples dropped on overflow (statistics)
    OverflowCount  : Integer;     // number of overflows (statistics)
    FlushPending   : Boolean;    // owner -> consumer: drain the ring
  end;

  // Event signatures. NOTE: fired from the whisper worker thread!
  TWhisperTextEvent = procedure(Sender: TObject; const AText: string) of object;

  TWhisperErrorEvent = procedure(Sender: TObject; const AMsg: string) of object;

  { Exception raised only for programming errors (wrong constructor usage).
      Missing DLL / missing model are NOT raised - see TYutaniWhisperSTT.Available. }
  EWhisperError = class(Exception);

  TYutaniWhisperSTT = class;

  { TWhisperWorkerThread - background decoder. Owns no state of its own:
    Execute simply runs TYutaniWhisperSTT.WorkerRun, exactly like the
    TXFadeMixerThread -> MixerRun pattern in PasLibVlcCrossfadePlayer.pas. }
  TWhisperWorkerThread = class(TThread)
  private
    FOwner: TYutaniWhisperSTT;
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TYutaniWhisperSTT);
  end;

  { TYutaniWhisperSTT - offline speech recognizer built on whisper.dll.
      If the DLL or the model file is missing, the object is created
      inactive (Available = False) instead of raising, so the host
      application can run without speech input. }
  TYutaniWhisperSTT = class(TObject)
  private
    type
      // Classic plain entry point: takes ONLY the model path (PAnsiChar),
      // no struct argument at all - 0% ABI risk. Present in every
      // whisper.cpp release; used as the PRIMARY init path (UseGPU = True:
      // the DLL's own default context params enable the GPU backends and
      // fall back to CPU automatically).
      TWhisperInitFromFileProc = function(path_model: PAnsiChar): whisper_context; cdecl;

      // with_params variant with the 256-byte carrier as the by-value
      // argument: the Win64 ABI gives the DLL a hidden pointer to a stack
      // copy of the whole carrier, so its own sizeof(whisper_context_params)
      // always fits - even when a newer release enlarged the struct.
      TWhisperInitFromFileWithParamsProc = function(path_model: PAnsiChar;
        params: TWhisperContextParams256): whisper_context; cdecl;

      TWhisperFreeProc = procedure(ctx: whisper_context); cdecl;

      TWhisperContextDefaultParamsByRefProc = function: PWhisperContextParams; cdecl;

      TWhisperFreeContextParamsProc = procedure(params: PWhisperContextParams); cdecl;

      TWhisperFullDefaultParamsByRefProc = function(strategy: Integer): PWhisperFullParams; cdecl;

      TWhisperFreeParamsProc = procedure(params: PWhisperFullParams); cdecl;

      // whisper_full receives the params struct BY VALUE - here as the
      // 512-byte carrier (hidden pointer to a stack copy), so whisper.dll
      // can never read past the struct end (0xC0000409 fix).
      TWhisperFullProc = function(ctx: whisper_context; params: TWhisperFullParamsSafe;
        samples: Pointer; n_samples: Integer): Integer; cdecl;

      TWhisperFullNSegmentsProc = function(ctx: whisper_context): Integer; cdecl;

      TWhisperFullGetSegmentTextProc = function(ctx: whisper_context;
        i_segment: Integer): PAnsiChar; cdecl;

      TWhisperPrintSystemInfoProc = function: PAnsiChar; cdecl;
  private
    // ---- class-level DLL management (shared by all instances) ----
    class var
      FModule: THandle;
    class var
      FModuleLoaded: Boolean;   // load attempted (success or not)
    class var
      FModuleStatus: string;    // '' = ok, otherwise reason
    class var
      FModuleLock: TRTLCriticalSection;

    class var
      _whisper_init_from_file: TWhisperInitFromFileProc;        // primary init
    class var
      _whisper_init_from_file_with_params: TWhisperInitFromFileWithParamsProc;
    class var
      _whisper_free: TWhisperFreeProc;
    class var
      _whisper_context_default_params_by_ref: TWhisperContextDefaultParamsByRefProc;
    class var
      _whisper_free_context_params: TWhisperFreeContextParamsProc;
    class var
      _whisper_full_default_params_by_ref: TWhisperFullDefaultParamsByRefProc;
    class var
      _whisper_free_params: TWhisperFreeParamsProc;
    class var
      _whisper_full: TWhisperFullProc;
    class var
      _whisper_full_n_segments: TWhisperFullNSegmentsProc;
    class var
      _whisper_full_get_segment_text: TWhisperFullGetSegmentTextProc;
    class var
      _whisper_print_system_info: TWhisperPrintSystemInfoProc;  // optional

    class constructor Create;
    class destructor Destroy;

    class procedure EnsureModuleLoaded; static;
  private
    // ---- instance state ----
    FModel: whisper_context;
    FSampleRate: Integer;
    FLock: TRTLCriticalSection;
    FActive: Boolean;
    FMuted: Boolean;
    FModelPath: string;
    FLastError: string;
    // Whisper-specific settings
    FLanguage: string;     // 'auto' (default) -> nil -> auto-detect
    FUseGPU: Boolean;
    FThreads: Integer;
    // Async pipeline (see the architecture notes in the unit header)
    FWorker: TWhisperWorkerThread;
    FWakeEvent: TEvent;         // producer -> worker: new data / command
    FFlushDoneEvent: TEvent;    // worker -> Flush(): request processed
    FRing: TRingBuffer;         // lock-free SPSC queue (producer = capture)
    FDiscardPending: Boolean;   // Reset/Mute -> worker: drop everything
    FFlushRequested: Boolean;   // Flush -> worker: decode + final result
    FAbortRequested: Boolean;   // destructor -> whisper abort callback
    // Utterance accumulator + VAD state - WORKER THREAD ONLY
    FAccum: PSingleArray;
    FAccumCap: Integer;
    FAccumCount: Integer;
    FSpeaking: Boolean;
    FSpeechSamples: Integer;
    FSilenceSamples: Integer;
    FSamplesSincePartial: Integer;
    FLastPartial: string;
    // VAD limits derived from FSampleRate in the constructor
    FPrerollSamples: Integer;
    FMinSpeechSamples: Integer;
    FSilenceLimitSamples: Integer;
    FPartialIntervalSamples: Integer;
    FMaxUtteranceSamples: Integer;
    // Events
    FOnPartialResult: TWhisperTextEvent;
    FOnFinalResult: TWhisperTextEvent;
    FOnError: TWhisperErrorEvent;

    function GetAvailable: Boolean;
    function GetMuted: Boolean;
    procedure SetMuted(const Value: Boolean);
    procedure SetLanguage(const Value: string);
    procedure SetThreads(const Value: Integer);
    procedure SetInactive(const AReason: string);

    // ---- worker-side helpers (run on TWhisperWorkerThread) ----

    // Main loop of the worker thread: wake on event/timeout, drain the
    // ring, run the VAD state machine, decode partials/finals.
    procedure WorkerRun;

    // Runs the energy VAD over one drained chunk (20 ms sub-windows) and
    // feeds the utterance accumulator / partial+final state machine.
    procedure ProcessChunk(const ASamples: PSingleArray; ACount: Integer);

    // Grows the accumulator so at least AMinCount samples fit (doubling).
    procedure EnsureAccumCapacity(AMinCount: Integer);

    // Appends samples to the utterance accumulator.
    procedure AppendToAccum(const ASrc: PSingleArray; ACount: Integer);

    // While idle, keeps only the last preroll-length tail of audio so the
    // onset of a word is not clipped when speech starts.
    procedure TrimAccumToPreroll;

    // Clears the accumulator and the VAD state machine.
    procedure ClearUtterance;

    // Ends the current utterance: decodes the accumulator (when ADecode
    // and enough speech was collected) and fires OnFinalResult, then
    // resets to idle.
    procedure FinalizeUtterance(ADecode: Boolean);

    // Runs whisper_full over the whole accumulator and returns the joined
    // segment text ('' on failure or when nothing was recognized).
    function DecodeAccum: string;

    // RMS level of one short window - the core metric of the energy VAD.
    function ChunkRmsOf(const ASamples: PSingleArray; ACount: Integer): Single;

    // Fires OnPartialResult only when the new text is non-empty and
    // different from the previous partial (keeps the UI from flickering).
    procedure DoPartialOrKeep(const AText: string);

    procedure DoPartial(const AText: string); virtual;
    procedure DoFinal(const AText: string); virtual;
    procedure DoError(const AMsg: string); virtual;
  public
    // AModelPath: FILE path to a GGML whisper model (*.bin), e.g.
    //   .\whisper\ggml-small.bin
    // ASampleRate: sample rate of the PCM data you will feed. Whisper only
    //   supports 16000 Hz - anything else is rejected with LastError.
    // AUseGPU: seeds the UseGPU property. True (default) loads the model
    //   via whisper_init_from_file (PAnsiChar-only, 0% ABI risk) and lets
    //   whisper.cpp enable the GPU backends automatically; False forces
    //   CPU-only decoding via whisper_init_from_file_with_params with
    //   use_gpu = 0 (ABI-safe 256-byte carrier). Construction-time setting.
    // Does NOT raise when DLL/model are missing -> check Available.
    constructor Create(const AModelPath: string;
      ASampleRate: Integer = WHISPER_DEFAULT_SAMPLE_RATE;
      AUseGPU: Boolean = True); reintroduce;
    destructor Destroy; override;

    /// <summary>
    /// Main feed - call directly from the audio capture callback (MiniAudio,
    /// MMSystem, ...). Data: 16-bit mono PCM at 16000 Hz; ByteCount is in
    /// BYTES (= SampleCount * 2). Converts to float and publishes into a
    /// lock-free SPSC ring buffer, then wakes the worker thread. NEVER
    /// blocks and never takes a lock - unlike the Vosk wrapper, no
    /// recognition runs on the calling thread. Does nothing when muted,
    /// inactive or on error.
    /// </summary>
    procedure FeedPCM16(const Data: Pointer; ByteCount: Integer);

    /// <summary>
    /// Drops all pending audio (ring buffer + accumulated utterance)
    /// without decoding. Runs asynchronously on the worker thread.
    /// </summary>
    procedure Reset;

    /// <summary>
    /// Flushes the pipeline: decodes the pending utterance and fires
    /// OnFinalResult for any pending speech. Unlike Reset this is
    /// SYNCHRONOUS - it waits (bounded by WHISPER_FLUSH_WAIT_MS) until the
    /// worker has processed the request, so calling Flush once before you
    /// stop the capture device cannot lose the last words. Fires no event
    /// when nothing was pending.
    /// </summary>
    procedure Flush;

    /// <summary>
    /// Mute / pause: while muted, FeedPCM16 discards all audio and pending
    /// speech is dropped (so the host does not transcribe its own voice and
    /// no stale half-utterance fires after unmuting).
    /// </summary>
    property Muted: Boolean read GetMuted write SetMuted;

    /// <summary>True when the model was loaded successfully.</summary>
    property Active: Boolean read FActive;
    /// <summary>True when Active and the whisper.dll is usable.</summary>
    property Available: Boolean read GetAvailable;
    /// <summary>FILE path of the loaded GGML model (*.bin).</summary>
    property ModelPath: string read FModelPath;
    /// <summary>Sample rate of the PCM data expected by FeedPCM16 (16000).</summary>
    property SampleRate: Integer read FSampleRate;

    /// <summary>
    /// ISO language code for the decoder ('en', 'de', 'es', 'fr', ...) or
    /// 'auto' (default). 'auto' passes nil to whisper_full_params.language:
    /// whisper auto-detects the language per decode and handles
    /// code-switching (e.g. German/English mixed in one sentence). Takes
    /// effect at the NEXT decode - no restart needed.
    /// </summary>
    property Language: string read FLanguage write SetLanguage;

    /// <summary>
    /// Number of CPU threads for whisper_full_params.n_threads (default 4).
    /// Relevant for the CPU fallback; takes effect at the next decode.
    /// </summary>
    property Threads: Integer read FThreads write SetThreads;

    /// <summary>
    /// GPU acceleration (Vulkan/CUDA) via whisper_context_params.use_gpu.
    /// Construction-time setting: the value is consumed when the context is
    /// built in Create - pass it via the AUseGPU constructor argument.
    /// True (default) loads the model via the struct-free
    /// whisper_init_from_file entry point, which lets whisper.cpp pick the
    /// GPU backends automatically; False forces CPU-only decoding via
    /// whisper_init_from_file_with_params with use_gpu = 0 (ABI-safe
    /// 256-byte carrier). The property keeps the value for inspection and
    /// for wrappers that re-create contexts.
    /// </summary>
    property UseGPU: Boolean read FUseGPU write FUseGPU;

    /// <summary>Last fatal setup or decode reason ('' when fine).</summary>
    property LastError: string read FLastError;

    /// <summary>Fired on the WORKER thread - marshal into the UI thread!</summary>
    property OnPartialResult: TWhisperTextEvent read FOnPartialResult write FOnPartialResult;
    /// <summary>Fired on the WORKER thread - marshal into the UI thread!</summary>
    property OnFinalResult: TWhisperTextEvent read FOnFinalResult write FOnFinalResult;
    /// <summary>Fired on the WORKER thread - marshal into the UI thread!</summary>
    property OnError: TWhisperErrorEvent read FOnError write FOnError;
  end;

{ True if 'whisper.dll' was found and every required entry point could be
  resolved. Safe to call before creating any TYutaniWhisperSTT instance. }

function WhisperLibraryAvailable: Boolean;

{ Human readable reason when WhisperLibraryAvailable is False ('' when fine). }

function WhisperLibraryStatus: string;

{ Converts a UTF-8 null-terminated C string (PAnsiChar) to a Delphi string.
  Whisper returns UTF-8 encoded text, so plain string(PAnsiChar) would
  corrupt non-ASCII characters (umlauts, accented letters, CJK...). }

function WhisperUtf8ToStr(const P: PAnsiChar): string;

{ CPU/backend feature string from whisper_print_system_info (e.g.
  'AVX2 = 1 | AVX512 = 0 | ...'), '' when unavailable or the DLL is not
  loaded. Useful for status lines and bug reports. }

function WhisperSystemInfo: string;

implementation

// =============================================================================
// Win64 ABI helpers
// =============================================================================

{ Copies up to AMaxCopy bytes from ASrc into ADest and returns how many
  bytes were actually copied. VirtualQuery bounds the copy to the committed
  memory region that ASrc lives in, so the *_by_ref parameter blocks handed
  out by whisper.dll can be copied wholesale (into the oversized by-value
  carriers) without ever reading past the end of their heap allocation into
  an unmapped page. Returns 0 when the source block cannot be probed - the
  callers treat that as a hard error instead of guessing a block size. }
function SafeCopyFromHeap(ASrc: Pointer; ADest: Pointer; AMaxCopy: Integer): Integer;
var
  MBI: TMemoryBasicInformation;
  RegionEnd: NativeUInt;
  RegionLeft: NativeUInt;
begin
  Result := 0;
  if (ASrc = nil) or (ADest = nil) or (AMaxCopy <= 0) then
    Exit;
  if VirtualQuery(ASrc, MBI, SizeOf(MBI)) = 0 then
    Exit;
  if MBI.State <> MEM_COMMIT then
    Exit;
  if (MBI.Protect and (PAGE_NOACCESS or PAGE_GUARD)) <> 0 then
    Exit;
  RegionEnd := NativeUInt(MBI.BaseAddress) + NativeUInt(MBI.RegionSize);
  if NativeUInt(ASrc) >= RegionEnd then
    Exit;
  RegionLeft := RegionEnd - NativeUInt(ASrc);
  if RegionLeft > NativeUInt(AMaxCopy) then
    Result := AMaxCopy
  else
    Result := Integer(RegionLeft);   // <= AMaxCopy <= MaxInt
  Move(PByte(ASrc)^, PByte(ADest)^, Result);
end;

// =============================================================================
// Ring buffer (lock-free, SPSC) - adapted 1:1 from PasLibVlcCrossfadePlayer.pas
// =============================================================================

procedure RingInit(var R: TRingBuffer; ACapPower: Integer);
begin
  R.CapSamples := 1 shl ACapPower;
  R.Mask := R.CapSamples - 1;
  GetMem(R.Buf, R.CapSamples * SizeOf(Single));
  FillChar(R.Buf^, R.CapSamples * SizeOf(Single), 0);
  R.WriteIdx := 0;
  R.ReadIdx := 0;
  R.DroppedSamples := 0;
  R.OverflowCount := 0;
  R.FlushPending := False;
end;

procedure RingFree(var R: TRingBuffer);
begin
  if R.Buf <> nil then
  begin
    FreeMem(R.Buf);
    R.Buf := nil;
  end;
end;

{ Called by the PRODUCER only (audio capture thread, FeedPCM16) }
function RingWrite(var R: TRingBuffer; ASrc: PSingleArray; ASamples: Integer): Integer;
var
  FreeSamples, Chunk, I, Idx: Integer;
begin
  Result := 0;
  if (R.Buf = nil) or (ASrc = nil) or (ASamples <= 0) then Exit;

  FreeSamples := R.CapSamples - (R.WriteIdx - R.ReadIdx);
  if ASamples > FreeSamples then
  begin
    { Overflow: write only the part that fits, discard the rest. We stay
      conservative - the consumer never listens back. With ~32 s of ring
      head-room this can only happen if the worker thread dies, and the
      statistics fields make that situation visible. }
    Inc(R.DroppedSamples, ASamples - FreeSamples);
    Inc(R.OverflowCount);
    ASamples := FreeSamples;
  end;
  if ASamples <= 0 then Exit;

  Chunk := ASamples;
  for I := 0 to ASamples - 1 do
  begin
    Idx := (R.WriteIdx + I) and R.Mask;
    R.Buf^[Idx] := ASrc^[I];
  end;
  { Publication: InterlockedExchange as compiler/CPU barrier; WriteIdx
    runs monotonically (mod 2^31 > buffer size) }
  InterlockedExchange(R.WriteIdx, R.WriteIdx + Chunk);
  Result := Chunk;
end;

{ Called by the CONSUMER only (whisper worker thread) }
function RingRead(var R: TRingBuffer; ADst: PSingleArray; ASamples: Integer): Integer;
var
  Avail, I, Idx: Integer;
begin
  Result := 0;
  if (R.Buf = nil) or (ADst = nil) or (ASamples <= 0) then Exit;

  if R.FlushPending then
  begin
    { Flush requested (Reset / Mute): discard the contents. The consumer
      reads WriteIdx as the atomically published value and pulls ReadIdx
      up to it - leftovers are never decoded. }
    R.ReadIdx := R.WriteIdx;
    R.FlushPending := False;
  end;

  Avail := R.WriteIdx - R.ReadIdx;
  if Avail > ASamples then Avail := ASamples;

  for I := 0 to Avail - 1 do
  begin
    Idx := (R.ReadIdx + I) and R.Mask;
    ADst^[I] := R.Buf^[Idx];
  end;
  R.ReadIdx := R.ReadIdx + Avail;   // only the consumer writes ReadIdx
  Result := Avail;
end;

function RingAvailable(const R: TRingBuffer): Integer;
begin
  Result := R.WriteIdx - R.ReadIdx;
end;

procedure RingReset(var R: TRingBuffer);
begin
  { Called ONLY while owned by the consumer (worker stopped) or before
    start - therefore safe }
  R.WriteIdx := 0;
  R.ReadIdx := 0;
  R.DroppedSamples := 0;
  R.OverflowCount := 0;
  R.FlushPending := False;
  if (R.Buf <> nil) then
    FillChar(R.Buf^, R.CapSamples * SizeOf(Single), 0);
end;

// =============================================================================
// Library management
// =============================================================================

class constructor TYutaniWhisperSTT.Create;
begin
  InitializeCriticalSection(FModuleLock);
end;

class destructor TYutaniWhisperSTT.Destroy;
begin
  if FModule <> 0 then
    FreeLibrary(FModule);
  DeleteCriticalSection(FModuleLock);
end;


destructor TYutaniWhisperSTT.Destroy;
begin
  // ---- 1. Stop the worker thread BEFORE pulling the context away --------
  // Terminate wakes the thread and makes any running whisper_full return
  // early via the abort callback (a big model on a slow CPU could
  // otherwise block this destructor - and the whole UI - for seconds).
  if FWorker <> nil then
  begin
    FAbortRequested := True;    // read by the C abort callback
    FWorker.Terminate;          // checks Terminated between steps
    FWakeEvent.SetEvent;        // wake the thread if it is idle
    FWorker.WaitFor;
    FWorker.Free;
    FWorker := nil;
  end;

  // ---- 2. Free the whisper context under the lock ------------------------
  EnterCriticalSection(FLock);
  try
    if (FModel <> nil) and Assigned(_whisper_free) then
    begin
      _whisper_free(FModel);
      FModel := nil;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;

  // ---- 3. Free the pipeline memory ---------------------------------------
  if FAccum <> nil then
  begin
    FreeMem(FAccum);
    FAccum := nil;
  end;
  RingFree(FRing);
  FWakeEvent.Free;
  FFlushDoneEvent.Free;
  DeleteCriticalSection(FLock);
  inherited Destroy;
end;


class procedure TYutaniWhisperSTT.EnsureModuleLoaded;
var
  Missing: string;
  GgmlMod: HMODULE;
  LoadBackendsFromPath: procedure(dir_path: PAnsiChar); cdecl;
  BackendDirUtf8: AnsiString;

  procedure Need(const AName: AnsiString; var AProc: Pointer);
  var
    Addr: FARPROC;
  begin
    if AProc <> nil then
      Exit;
    Addr := GetProcAddress(FModule, PAnsiChar(AName));
    if Addr = nil then
    begin
      if Missing <> '' then
        Missing := Missing + ', ';
      Missing := Missing + string(AName);
    end
    else
      AProc := Addr;
  end;

  // Optional entry point: resolved when present, silently skipped when not.
  // The with_params context-creation trio degrades gracefully into the
  // plain whisper_init_from_file path when absent.
  procedure NeedOpt(const AName: AnsiString; var AProc: Pointer);
  var
    Addr: FARPROC;
  begin
    if AProc <> nil then
      Exit;
    Addr := GetProcAddress(FModule, PAnsiChar(AName));
    if Addr <> nil then
      AProc := Addr;
  end;

begin
  if FModuleLoaded then
    Exit;
  EnterCriticalSection(FModuleLock);
  try
    if FModuleLoaded then   // re-check inside the lock
      Exit;

    FModuleStatus := '';

    // Search order: application directory, then the 'whisper\' subfolder.
    // SetDllDirectoryW also lets Windows resolve the dependent ggml*.dll
    // files (ggml.dll, ggml-base.dll, ggml-cpu.dll, ggml-vulkan.dll, ...)
    // from that folder, and it keeps working for the Vulkan ICD chain that
    // ggml-vulkan.dll loads on demand.
    var WhisperDir, DllPath: string;
    WhisperDir := ExcludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)) + WHISPER_SUBDIR);
    DllPath := IncludeTrailingPathDelimiter(WhisperDir) + WHISPER_LIB;
    if not FileExists(DllPath) then
      DllPath := ExtractFilePath(ParamStr(0)) + WHISPER_LIB;

    SetDllDirectoryW(PWideChar(WhisperDir));
    try
      FModule := LoadLibraryExW(PWideChar(DllPath), 0, LOAD_WITH_ALTERED_SEARCH_PATH);
    finally
      SetDllDirectoryW(nil);
    end;

    if FModule = 0 then
    begin
      FModuleStatus := Format('%s not found (Win32 error %d) - searched ' + 'the EXE folder and the whisper\ subfolder', [WHISPER_LIB, GetLastError]);
      FModuleLoaded := True;
      Exit;
    end;

    // Tell ggml.dll where the dynamic CPU/GPU backend plugins (ggml-cpu-*.dll) live!
    // Without this, ggml searches only the EXE directory, finds 0 backends,
    // and aborts with GGML_ABORT -> 0xC0000409 (__fastfail).

    GgmlMod := GetModuleHandleW('ggml.dll');
    if GgmlMod <> 0 then
    begin
      SetExceptionMask(exAllArithmeticExceptions);

      @LoadBackendsFromPath := GetProcAddress(GgmlMod, 'ggml_backend_load_all_from_path');
      if Assigned(LoadBackendsFromPath) then
      begin
        BackendDirUtf8 := UTF8Encode(ExtractFileDir(DllPath));
        LoadBackendsFromPath(PAnsiChar(BackendDirUtf8));
      end;
    end;


    Missing := '';
    // Required core: the classic plain init entry point, the decode
    // pipeline and the by-ref params factories (the defaults source for
    // the ABI-safe carriers).
    Need('whisper_init_from_file', @_whisper_init_from_file);
    Need('whisper_free', @_whisper_free);
    Need('whisper_full_default_params_by_ref', @_whisper_full_default_params_by_ref);
    Need('whisper_free_params', @_whisper_free_params);
    Need('whisper_full', @_whisper_full);
    Need('whisper_full_n_segments', @_whisper_full_n_segments);
    Need('whisper_full_get_segment_text', @_whisper_full_get_segment_text);
    // Optional: the with_params context-creation path (needed only when
    // UseGPU = False), the free helper for its by-ref block and the
    // status info function. Missing exports here degrade gracefully into
    // the plain whisper_init_from_file path instead of disabling the
    // whole wrapper.
    NeedOpt('whisper_init_from_file_with_params', @_whisper_init_from_file_with_params);
    NeedOpt('whisper_context_default_params_by_ref', @_whisper_context_default_params_by_ref);
    NeedOpt('whisper_free_context_params', @_whisper_free_context_params);
    NeedOpt('whisper_print_system_info', @_whisper_print_system_info);

    if Missing <> '' then
    begin
      FreeLibrary(FModule);
      FModule := 0;
      FModuleStatus := Format('%s is missing exports: %s (this wrapper ' + 'needs a whisper.cpp v1.7.x or newer release)', [WHISPER_LIB, Missing]);
    end;
    FModuleLoaded := True;
  finally
    LeaveCriticalSection(FModuleLock);
  end;
end;

function WhisperLibraryAvailable: Boolean;
begin
  Result := TYutaniWhisperSTT.FModule <> 0;
  if not Result then
  begin
    // cheap enough: only attempts once, afterwards cached in FModuleLoaded
    TYutaniWhisperSTT.EnsureModuleLoaded;
    Result := TYutaniWhisperSTT.FModule <> 0;
  end;
end;

function WhisperLibraryStatus: string;
begin
  if not WhisperLibraryAvailable then
    Result := TYutaniWhisperSTT.FModuleStatus
  else
    Result := '';
end;

function WhisperUtf8ToStr(const P: PAnsiChar): string;
var
  Len: Integer;
  Bytes: TBytes;
begin
  Result := '';
  if P = nil then
    Exit;
  Len := 0;
  while P[Len] <> #0 do    // strlen for PAnsiChar without extra units
    Inc(Len);
  if Len = 0 then
    Exit;
  SetLength(Bytes, Len);
  Move(P^, Bytes[0], Len);
  Result := TEncoding.UTF8.GetString(Bytes);
end;

function WhisperSystemInfo: string;
begin
  Result := '';
  if not WhisperLibraryAvailable then
    Exit;
  // whisper_print_system_info returns a static string inside the DLL that
  // stays valid until the next call - copy it to a Delphi string at once.
  if Assigned(TYutaniWhisperSTT._whisper_print_system_info) then
    Result := WhisperUtf8ToStr(TYutaniWhisperSTT._whisper_print_system_info());
end;

// =============================================================================
// whisper abort callback (used by whisper_full during teardown)
// =============================================================================

{ whisper_full calls this thunk periodically while decoding; returning True
  aborts the computation. AData is the owning TYutaniWhisperSTT instance
  (unit-level function on purpose, cdecl like the PasLibVlc bridge thunks).
  FAbortRequested is a plain Boolean written once by the main thread during
  destruction - Boolean writes are atomic on x86/x64, and the flag is never
  cleared again, so this race is benign by design. }
function WhisperAbortThunk(AData: Pointer): Boolean; cdecl;
begin
  Result := False;
  if AData = nil then
    Exit;
  Result := TYutaniWhisperSTT(AData).FAbortRequested;
end;

// =============================================================================
// TWhisperWorkerThread
// =============================================================================

procedure TWhisperWorkerThread.Execute;
begin
  FOwner.WorkerRun;
end;

constructor TWhisperWorkerThread.Create(AOwner: TYutaniWhisperSTT);
begin
  FOwner := AOwner;          // assign BEFORE Create(False) starts the thread!
  inherited Create(False);
end;

// =============================================================================
// TYutaniWhisperSTT
// =============================================================================

constructor TYutaniWhisperSTT.Create(const AModelPath: string;
  ASampleRate: Integer; AUseGPU: Boolean);
var
  SavedExMask: TArithmeticExceptionMask;
  CParamsPtr: PWhisperContextParams;
  CParamsSafe: TWhisperContextParams256;
  Copied: Integer;
  ModelPathUtf8: AnsiString;
begin
  inherited Create;
  InitializeCriticalSection(FLock);
  FModelPath := AModelPath;
  FSampleRate := ASampleRate;

  // Defaults for the Whisper-specific settings. UseGPU is a construction-
  // time setting (whisper_context_params is consumed right below), Threads
  // and Language are read per decode on the worker thread.
  FUseGPU := AUseGPU;
  FThreads := WHISPER_DEFAULT_THREADS;
  FLanguage := WHISPER_DEFAULT_LANGUAGE;

  // VAD limits in samples - sample counting is drift-free (immune to
  // decode stalls) and works even while the producer is paused.
  FPrerollSamples := SampleRate * WHISPER_VAD_PREROLL_MS div 1000;
  FMinSpeechSamples := SampleRate * WHISPER_VAD_MIN_SPEECH_MS div 1000;
  FSilenceLimitSamples := SampleRate * WHISPER_VAD_SILENCE_MS div 1000;
  FPartialIntervalSamples := SampleRate * WHISPER_PARTIAL_INTERVAL_MS div 1000;
  FMaxUtteranceSamples := SampleRate * WHISPER_MAX_UTTERANCE_MS div 1000;

  // Pipeline memory: ring buffer, wake/flush events, accumulator.
  RingInit(FRing, WHISPER_RING_POWER);
  FWakeEvent := TEvent.Create(nil, False, False, '');      // auto-reset
  FFlushDoneEvent := TEvent.Create(nil, False, False, ''); // auto-reset

  if not WhisperLibraryAvailable then
  begin
    SetInactive(WhisperLibraryStatus);
    Exit;
  end;

  // The constructor takes a FILE path - a *.bin GGML model.
  if AModelPath = '' then
  begin
    SetInactive('No whisper model file specified');
    Exit;
  end;
  if not FileExists(AModelPath) then
  begin
    SetInactive(Format('Whisper model file not found: %s', [AModelPath]));
    Exit;
  end;

  // Whisper processes 16 kHz float PCM exclusively.
  if ASampleRate <> WHISPER_DEFAULT_SAMPLE_RATE then
  begin
    SetInactive(Format('Whisper requires %d Hz capture, %d Hz requested',
      [WHISPER_DEFAULT_SAMPLE_RATE, ASampleRate]));
    Exit;
  end;

  // Keep the UTF-8 model path alive for BOTH possible init entry points.
  ModelPathUtf8 := UTF8Encode(AModelPath);

  // ---- Build the whisper context (model load; can take seconds) ----------
  // All C calls below run under exAllArithmeticExceptions: the ggml kernels
  // do heavy FP math and Delphi's default FPU exception mask would turn a
  // benign C-side denormal/zero-divide into a raised Delphi exception.
  SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
  try
    // Path 1 (primary, 0% ABI risk): whisper_init_from_file takes ONLY the
    // model path - no struct-by-value argument at all. whisper.cpp loads
    // with its own default context params (use_gpu = true): the GPU
    // backends (Vulkan/CUDA) are activated automatically when they are
    // present, with the built-in CPU fallback when they are not.
    if FUseGPU and Assigned(_whisper_init_from_file) then
      FModel := _whisper_init_from_file(PAnsiChar(ModelPathUtf8))
    else
    begin
      // Path 2 (FUseGPU = False, or the plain entry point is missing):
      // build the context params from the DLL's own by-ref defaults, copy
      // them into the oversized 256-byte carrier and pass THAT by value.
      // The Win64 ABI hands the DLL a hidden pointer to a stack copy of
      // the whole 256-byte carrier, so whisper.dll always finds enough
      // valid bytes no matter how much its whisper_context_params grew
      // after v1.7.4 / v1.8.x.
      if (not Assigned(_whisper_init_from_file_with_params)) or
         (not Assigned(_whisper_context_default_params_by_ref)) then
      begin
        // Path 3 (last resort): plain init. On a DLL without the
        // with_params entry points the CPU-only request cannot be
        // honored, so the context loads with the DLL defaults (GPU when
        // available) instead of failing the whole session.
        if Assigned(_whisper_init_from_file) then
          FModel := _whisper_init_from_file(PAnsiChar(ModelPathUtf8))
        else
        begin
          SetInactive('whisper.dll has no usable whisper_init_from_file entry point');
          Exit;
        end;
      end
      else
      begin
        // whisper_context_default_params_by_ref hands out a heap struct
        // with the DLL's own defaults (no struct-by-value return across
        // the ABI).
        CParamsPtr := _whisper_context_default_params_by_ref;
        if CParamsPtr = nil then
        begin
          SetInactive('whisper_context_default_params_by_ref failed');
          Exit;
        end;
        try
          // Zero the carrier first, then copy the DLL's defaults out of
          // the heap block (VirtualQuery-bounded, so the copy can never
          // run past the block's committed memory region).
          FillChar(CParamsSafe, SizeOf(CParamsSafe), 0);
          Copied := SafeCopyFromHeap(CParamsPtr, @CParamsSafe.Data[0],
            SizeOf(CParamsSafe.Data));
          if Copied < SizeOf(TWhisperContextParams) then
          begin
            SetInactive(Format('whisper_context_default_params_by_ref ' +
              'block unreadable (%d bytes)', [Integer(Copied)]));
            Exit;
          end;
          // Byte 0 = use_gpu (first struct field in every whisper.cpp
          // release): 0 forces the CPU path, 1 (only reachable when the
          // plain entry point is missing) keeps the GPU backends.
          CParamsSafe.Data[0] := Ord(FUseGPU);
          FModel := _whisper_init_from_file_with_params(
            PAnsiChar(ModelPathUtf8), CParamsSafe);
        finally
          if Assigned(_whisper_free_context_params) then
            _whisper_free_context_params(CParamsPtr);
        end;
      end;
    end;
    if FModel = nil then
    begin
      SetInactive(Format('whisper_init_from_file failed for "%s" ' +
        '(incompatible or corrupt model? GPU driver problem? Try UseGPU = False)',
        [AModelPath]));
      Exit;
    end;
  finally
    SetExceptionMask(SavedExMask);
  end;

  FActive := True;

  // ---- Start the background worker ---------------------------------------
  // Created LAST: the thread body immediately touches the ring buffer and
  // the wake event, and it snapshots FModel during decodes.
  FWorker := TWhisperWorkerThread.Create(Self);
end;


procedure TYutaniWhisperSTT.SetInactive(const AReason: string);
begin
  FActive := False;
  FLastError := AReason;
end;

function TYutaniWhisperSTT.GetAvailable: Boolean;
begin
  Result := FActive and (FModule <> 0);
end;

function TYutaniWhisperSTT.GetMuted: Boolean;
begin
  Result := FMuted;
end;

procedure TYutaniWhisperSTT.SetMuted(const Value: Boolean);
begin
  if FMuted = Value then
    Exit;
  FMuted := Value;
  if Value and FActive then
    Reset;   // drop the half-utterance buffered while we were listening
end;

procedure TYutaniWhisperSTT.SetLanguage(const Value: string);
begin
  // Short critical section: the worker snapshots FLanguage at the start of
  // every decode, so a string reassignment cannot race with the reader.
  EnterCriticalSection(FLock);
  try
    FLanguage := Value;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TYutaniWhisperSTT.SetThreads(const Value: Integer);
begin
  // whisper_full requires at least one thread.
  EnterCriticalSection(FLock);
  try
    if Value < 1 then
      FThreads := 1
    else
      FThreads := Value;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TYutaniWhisperSTT.FeedPCM16(const Data: Pointer; ByteCount: Integer);
const
  CONV_CHUNK = 4096;   // convert in stack chunks of 4096 samples (8 KB)
var
  Src: PSmallIntArray;
  Dst: array[0..CONV_CHUNK - 1] of Single;
  Total, Done, N, Written, I: Integer;
  SavedExMask: TArithmeticExceptionMask;
begin
  if (Data = nil) or (ByteCount <= 0) then
    Exit;
  if FMuted or (not GetAvailable) then
    Exit;

  // Never hand an odd number of bytes into the conversion (incomplete
  // 16-bit sample frame).
  ByteCount := ByteCount and not 1;
  Src := PSmallIntArray(Data);
  Total := ByteCount div 2;

  // The producer-side work is pure Delphi float math (int->float), but we
  // keep the template discipline: run under exAllArithmeticExceptions so
  // no FPU exception can ever escape into the audio callback thread.
  SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
  try
    Done := 0;
    while Done < Total do
    begin
      N := Min(Total - Done, CONV_CHUNK);
      for I := 0 to N - 1 do
        Dst[I] := Src^[Done + I] / 32768.0;   // S16 -> normalized float

      Written := RingWrite(FRing, @Dst[0], N);
      if Written < N then
      begin
        // Ring full: RingWrite counted (N - Written) as dropped; the rest
        // of this chunk was never attempted - count it too, then stop.
        Inc(FRing.DroppedSamples, (Total - Done) - Written);
        Break;
      end;
      Inc(Done, N);
    end;
  finally
    SetExceptionMask(SavedExMask);
  end;

  // Wake the worker. Cheap kernel call, safe to coalesce (auto-reset
  // event): the worker always drains the ring completely, so a missed
  // notification just means it notices the data on the next timeout.
  FWakeEvent.SetEvent;
end;

procedure TYutaniWhisperSTT.Reset;
begin
  if not GetAvailable then
    Exit;
  // Two flags, both consumed on the worker thread: FlushPending makes the
  // consumer pull ReadIdx up to WriteIdx (discarding the ring contents,
  // SPSC-safe because only the consumer writes ReadIdx), FDiscardPending
  // clears the utterance accumulator without decoding.
  FRing.FlushPending := True;
  FDiscardPending := True;
  FWakeEvent.SetEvent;
end;

procedure TYutaniWhisperSTT.Flush;
begin
  if (not GetAvailable) or (FWorker = nil) then
    Exit;
  // Synchronous semantics (like Vosk's Flush, which decoded on the caller):
  // signal the worker, then wait until it has decoded and fired the final
  // result. Bounded wait - on timeout (pathologically slow CPU) we return
  // anyway instead of hanging the calling thread forever.
  FFlushRequested := True;
  FWakeEvent.SetEvent;
  FFlushDoneEvent.WaitFor(WHISPER_FLUSH_WAIT_MS);
end;

procedure TYutaniWhisperSTT.WorkerRun;
const
  DRAIN_CHUNK = 2048;   // 128 ms @ 16 kHz per read step
var
  Drain: array[0..DRAIN_CHUNK - 1] of Single;
  Avail, Got: Integer;
  SavedExMask: TArithmeticExceptionMask;
begin
  // The worker does all remaining float work (RMS/VAD) plus every
  // whisper.dll call: mask FPU exceptions for the whole loop, exactly like
  // the template wraps each individual C call.
  SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
  try
    while (FWorker <> nil) and (not FWorker.Terminated) do
    begin
      // Sleep until data or a command arrives (SetEvent from FeedPCM16 /
      // Reset / Flush), at most 100 ms so shutdown stays snappy even
      // without producers.
      FWakeEvent.WaitFor(100);
      if (FWorker = nil) or FWorker.Terminated then
        Break;

      // Command: discard everything (Reset / Muted).
      if FDiscardPending then
      begin
        if FRing.FlushPending then
        begin
          FRing.ReadIdx := FRing.WriteIdx;   // consumer owns ReadIdx
          FRing.FlushPending := False;
        end;
        ClearUtterance;
        FDiscardPending := False;
      end;

      // Drain everything that is currently queued in the ring.
      repeat
        Avail := RingAvailable(FRing);
        if Avail <= 0 then
          Break;
        Got := RingRead(FRing, @Drain[0], Min(Avail, DRAIN_CHUNK));
        if Got <= 0 then
          Break;
        ProcessChunk(@Drain[0], Got);
      until (FWorker = nil) or FWorker.Terminated;
      if (FWorker = nil) or FWorker.Terminated then
        Break;

      // Command: finalize (Flush). The drain above has already pulled
      // every pending sample into the accumulator, so the final decode
      // covers everything that was queued when Flush was requested.
      if FFlushRequested then
      begin
        FFlushRequested := False;
        FinalizeUtterance(True);
        // Release the waiting Flush() caller (auto-reset event).
        FFlushDoneEvent.SetEvent;
      end;
    end;
  finally
    SetExceptionMask(SavedExMask);
  end;
end;

procedure TYutaniWhisperSTT.ProcessChunk(const ASamples: PSingleArray; ACount: Integer);
const
  VAD_WINDOW = 320;   // 20 ms sub-windows @ 16 kHz: fine-grained onset/offset
var
  Pos, N: Integer;
  RMS: Single;
begin
  Pos := 0;
  while Pos < ACount do
  begin
    N := Min(ACount - Pos, VAD_WINDOW);
    RMS := ChunkRmsOf(@ASamples[Pos], N);

    AppendToAccum(@ASamples[Pos], N);

    if FSpeaking then
    begin
      Inc(FSpeechSamples, N);

      // Hysteresis: below RMS_OFF the silence timer runs, any window above
      // it resets the timer (so a brief pause inside a word does not cut).
      if RMS < WHISPER_VAD_RMS_OFF then
        Inc(FSilenceSamples, N)
      else
        FSilenceSamples := 0;
      Inc(FSamplesSincePartial, N);

      // End of utterance: ~0.6 s of silence, or the 30 s hard cap.
      if (FSilenceSamples >= FSilenceLimitSamples) or
         (FSpeechSamples >= FMaxUtteranceSamples) then
        FinalizeUtterance(True)
      // Periodic live update while the user keeps talking.
      else if (FSamplesSincePartial >= FPartialIntervalSamples) and
              (FSpeechSamples >= FMinSpeechSamples) then
      begin
        FSamplesSincePartial := 0;
        DoPartialOrKeep(DecodeAccum);
      end;
    end
    else
    begin
      // Idle: keep only the preroll tail so the onset of the first word
      // survives when speech starts.
      TrimAccumToPreroll;
      if RMS >= WHISPER_VAD_RMS_ON then
      begin
        FSpeaking := True;
        FSilenceSamples := 0;
        FSpeechSamples := FAccumCount;   // includes the preroll
        FSamplesSincePartial := 0;
        FLastPartial := '';
      end;
    end;

    Inc(Pos, N);
  end;
end;

procedure TYutaniWhisperSTT.EnsureAccumCapacity(AMinCount: Integer);
var
  NewCap: Integer;
begin
  if AMinCount <= FAccumCap then
    Exit;
  NewCap := FAccumCap;
  if NewCap = 0 then
    NewCap := 1 shl 16;            // 4 s @ 16 kHz initial capacity
  while NewCap < AMinCount do
    NewCap := NewCap * 2;          // doubling: amortized O(1) appends
  ReallocMem(FAccum, NewCap * SizeOf(Single));
  FAccumCap := NewCap;
end;

procedure TYutaniWhisperSTT.AppendToAccum(const ASrc: PSingleArray; ACount: Integer);
begin
  if ACount <= 0 then
    Exit;
  EnsureAccumCapacity(FAccumCount + ACount);
  Move(ASrc^[0], FAccum^[FAccumCount], ACount * SizeOf(Single));
  Inc(FAccumCount, ACount);
end;

procedure TYutaniWhisperSTT.TrimAccumToPreroll;
var
  Keep: Integer;
begin
  Keep := FPrerollSamples;
  if FAccumCount <= Keep then
    Exit;
  // Move the last Keep samples to the front; O(n) but only ever a few
  // hundred ms of audio while idle.
  Move(FAccum^[FAccumCount - Keep], FAccum^[0], Keep * SizeOf(Single));
  FAccumCount := Keep;
end;

procedure TYutaniWhisperSTT.ClearUtterance;
begin
  FAccumCount := 0;
  FSpeaking := False;
  FSpeechSamples := 0;
  FSilenceSamples := 0;
  FSamplesSincePartial := 0;
  FLastPartial := '';
end;

procedure TYutaniWhisperSTT.FinalizeUtterance(ADecode: Boolean);
var
  Txt: string;
begin
  // Only decode when at least the minimum speech length was collected -
  // otherwise (nothing spoken, or just room noise) drop silently instead
  // of wasting a decode and emitting a hallucinated empty line.
  if ADecode and (FSpeechSamples >= FMinSpeechSamples) and (FAccumCount > 0) then
  begin
    Txt := DecodeAccum;
    if Txt <> '' then
      DoFinal(Txt);
  end;
  ClearUtterance;
end;

function TYutaniWhisperSTT.ChunkRmsOf(const ASamples: PSingleArray; ACount: Integer): Single;
var
  I: Integer;
  Sum: Double;
begin
  // Root-mean-square of one ~20 ms window in the -1.0..+1.0 float domain.
  // Accumulated in Double so 320 additions cannot lose low-level detail -
  // the VAD thresholds live down at -46 dBFS.
  Sum := 0.0;
  for I := 0 to ACount - 1 do
    Sum := Sum + Sqr(ASamples^[I]);
  if ACount > 1 then
    Sum := Sum / ACount;
  Result := Sqrt(Sum);
end;

function TYutaniWhisperSTT.DecodeAccum: string;
var
  SavedExMask: TArithmeticExceptionMask;
  Ctx: whisper_context;
  Lang: string;
  LangUtf8: AnsiString;
  NThreads: Integer;
  ParamsPtr: PWhisperFullParams;
  SafeParams: TWhisperFullParamsSafe;
  Copied: Integer;
  Res, I, NSeg: Integer;
  Txt: string;
begin
  Result := '';

  // Snapshot the settings under the lock: Language/Threads may be changed
  // from the main thread while this decode runs, and FModel must not be
  // read while the destructor could be freeing it (it is not - the worker
  // is stopped first - but the snapshot makes that invariant explicit).
  EnterCriticalSection(FLock);
  try
    Ctx := FModel;
    Lang := FLanguage;
    NThreads := FThreads;
  finally
    LeaveCriticalSection(FLock);
  end;

  if (Ctx = nil) or (not Assigned(_whisper_full)) or (FAccumCount <= 0) then
    Exit;

  // Whisper is FP-heavy C code: mask Delphi's FPU exceptions around the
  // whole decode (same discipline as every other C call in this unit).
  SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
  try
    // Grab a params struct with the DLL's own defaults (by-ref factory -
    // no struct-by-value return across the ABI), then patch our fields.
    ParamsPtr := _whisper_full_default_params_by_ref(WHISPER_SAMPLING_GREEDY);
    if ParamsPtr = nil then
    begin
      DoError('whisper_full_default_params_by_ref failed');
      Exit;
    end;
    try
      // ---- Fill the 512-byte ABI-safe carrier ---------------------------
      // Zero it first, then copy the DLL's own default bytes out of the
      // by-ref heap block (VirtualQuery-bounded, so the copy can never
      // run past the block's committed memory region, whatever its true
      // allocation size is). Whatever whisper.cpp release is loaded
      // (v1.7.0, v1.7.6, v1.8.x, ...), whisper.dll then finds its whole
      // sizeof(whisper_full_params) - including fields our mirror record
      // does not know about - inside this carrier, with zeros behind the
      // copied defaults instead of foreign stack memory.
      FillChar(SafeParams, SizeOf(SafeParams), 0);
      Copied := SafeCopyFromHeap(ParamsPtr, @SafeParams.Raw[0],
        SizeOf(SafeParams.Raw));
      if Copied < SizeOf(TWhisperFullParams) then
      begin
        DoError(Format('whisper_full_default_params_by_ref block ' +
          'unreadable (%d bytes)', [Integer(Copied)]));
        Exit;
      end;

      // Patch our settings through the typed overlay of the carrier -
      // every write lands at the same offsets as in the mirror record.
      with SafeParams.Fields do
      begin
        n_threads := Max(1, NThreads);

        // 'auto' -> nil: whisper auto-detects the language per decode,
        // which also handles German/English code-switching inside one
        // utterance. Any other value is passed as an ISO code.
        if SameText(Lang, WHISPER_DEFAULT_LANGUAGE) then
          language := nil
        else
        begin
          LangUtf8 := UTF8Encode(Lang);
          language := PAnsiChar(LangUtf8);
        end;

        translate := False;
        // Each partial re-decodes the same audio from scratch; prompt_past
        // from earlier partials must not condition the next decode.
        no_context := True;
        // Streaming mode: force one single output segment for the whole
        // accumulated chunk (same setting the whisper.cpp stream example
        // uses), so the text arrives as one clean line.
        single_segment := True;
        print_special := False;
        print_progress := False;
        print_realtime := False;
        print_timestamps := False;
        // The built-in Silero VAD would need an extra *.bin model file;
        // the energy VAD upstream in ProcessChunk does this job here.
        vad := False;
        // Abort hook: makes whisper_full return quickly while the
        // destructor is waiting during teardown.
        abort_callback := WhisperAbortThunk;
        abort_callback_user_data := Self;
      end;

      if FAbortRequested then
        Exit;   // shutting down - no decode needed

      // SafeParams is passed BY VALUE per the C signature: the Win64 ABI
      // hands the C side a hidden pointer to a stack copy of the whole
      // 512-byte carrier, so whisper.dll can never read past the struct
      // end into foreign stack memory (0xC0000409 fix).
      Res := _whisper_full(Ctx, SafeParams, FAccum, FAccumCount);
      if (Res <> 0) and (not FAbortRequested) then
      begin
        // Decode failure: report and drop the utterance, exactly like the
        // Vosk wrapper recovers by resetting its recognizer.
        DoError(Format('whisper_full failed (%d) - utterance discarded', [Res]));
        Exit;
      end;
    finally
      _whisper_free_params(ParamsPtr);
    end;

    if FAbortRequested then
      Exit;   // aborted during teardown - do not touch result segments

    // Collect the text of every produced segment. The PAnsiChar returned
    // by whisper_full_get_segment_text is owned by the DLL and only valid
    // until the next call - WhisperUtf8ToStr copies immediately.
    NSeg := _whisper_full_n_segments(Ctx);
    for I := 0 to NSeg - 1 do
    begin
      Txt := WhisperUtf8ToStr(_whisper_full_get_segment_text(Ctx, I));
      if Result = '' then
        Result := Txt
      else
        Result := Result + ' ' + Txt;
    end;
    Result := Trim(Result);
  finally
    SetExceptionMask(SavedExMask);
  end;
end;

procedure TYutaniWhisperSTT.DoPartialOrKeep(const AText: string);
begin
  // Keep the previous partial when whisper found nothing (or the same
  // text again) so the UI does not flicker between text and empty.
  if (AText <> '') and (AText <> FLastPartial) then
  begin
    FLastPartial := AText;
    DoPartial(AText);
  end;
end;

procedure TYutaniWhisperSTT.DoPartial(const AText: string);
begin
  if Assigned(FOnPartialResult) then
    FOnPartialResult(Self, AText);
end;

procedure TYutaniWhisperSTT.DoFinal(const AText: string);
begin
  if Assigned(FOnFinalResult) then
    FOnFinalResult(Self, AText);
end;

procedure TYutaniWhisperSTT.DoError(const AMsg: string);
begin
  FLastError := AMsg;
  if Assigned(FOnError) then
    FOnError(Self, AMsg);
end;

end.
