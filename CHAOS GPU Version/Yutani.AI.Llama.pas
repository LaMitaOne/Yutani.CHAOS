unit Yutani.AI.Llama;
(*==============================================================================*
 *  Yutani.AI.Llama - Offline LLM Text Generation via llama.dll (llama.cpp)
 *------------------------------------------------------------------------------
 *  Version: 1.0
 *  Author : Lara Miriam Tamy Reschke / LamitaOne
 *  License: MIT (this unit); llama.cpp itself is MIT (github.com/ggml-org/
 *           llama.cpp), the GGML models are distributed by their publishers
 *           (Meta, Mistral, Qwen, ...) via Hugging Face.
 *
 *  Fast, 100% offline, GPU-accelerated LLM inference for Delphi, built on
 *  llama.cpp ('llama.dll'). It runs local GGUF models (Llama, Mistral, Qwen,
 *  Gemma, Phi, ...) directly on the machine:
 *    - streaming token output through the sampler chain (top-k / top-p /
 *      temperature / dist, or plain greedy when Temperature <= 0),
 *    - chat formatting through the model's own embedded chat template
 *      (llama_chat_apply_template) with a manual fallback for rare GGUF
 *      files that ship no template,
 *    - GPU-accelerated via Vulkan (or CUDA) through the ggml backends, with
 *      a pure CPU fallback when no GPU backend is loaded,
 *    - conversation history re-formatted and re-encoded per turn, which is
 *      simple, architecture-independent and always in sync with the chat
 *      template (a 2048-token prompt re-encodes in well under a second).
 *
 *  --- Win64 ABI safety (struct-by-value carriers) ------------------------------
 *
 *  llama.cpp passes ALL parameter structs BY VALUE: llama_model_load_from_file,
 *  llama_init_from_model and llama_decode receive hidden pointers to
 *  caller-made stack copies, and the DLL then reads its OWN sizeof(struct)
 *  bytes from that copy. The layout of two of those structs changed inside
 *  the 2025/2026 release line (verified against llama.h):
 *
 *    llama_model_params:   releases up to late 2025 have n_gpu_layers as
 *                          the FIRST field (offset 0, default 999); the
 *                          Dec-2025 master prepended the devices /
 *                          tensor_buft_overrides pointers, moving
 *                          n_gpu_layers to offset 16 (default -1).
 *    llama_context_params: classic releases have n_threads at offset 16;
 *                          the Dec-2025 master inserted n_rs_seq,
 *                          n_outputs_max and n_outputs_max_per_seq, moving
 *                          n_threads to offset 28.
 *    llama_batch:          stable (56 bytes) in every release; in the
 *                          Dec-2025 master the whole struct is marked
 *                          deprecated but is still fully exported.
 *
 *  This unit therefore never hands the DLL a mirror-sized buffer, and it
 *  never hard-codes a single layout:
 *
 *    - Every by-value parameter travels in an oversized zero-filled carrier
 *      record (Tllama_model_params256, Tllama_context_params512,
 *      Tllama_batch_safe, Tllama_sampler_chain_params256). Whatever
 *      release is loaded, its sizeof(struct) always fits into the carrier
 *      copy, and the bytes the DLL finds beyond the copied defaults are
 *      zero instead of foreign stack memory.
 *    - The *_default_params functions RETURN their struct by value - safe
 *      in this direction, because the CALLER allocates the carrier and the
 *      DLL only writes its own (smaller) sizeof bytes into it.
 *    - The fields this wrapper patches (n_gpu_layers, n_ctx, n_batch,
 *      n_threads, n_threads_batch) are located at RUNTIME by inspecting
 *      the returned default bytes (DetectModelGpuOffset /
 *      DetectContextThreadOffsets). The discriminator values are the
 *      documented defaults ("all layers" = 999 / -1, GGML_DEFAULT_N_THREADS
 *      vs. the new zero defaults), so both the classic 2025 releases and
 *      the Dec-2025 master - and anything in between - are patched at the
 *      correct offset.
 *
 *  --- Setup -------------------------------------------------------------------
 *
 *  1. Download a llama.cpp release (2025 line or newer - this wrapper uses
 *     the modern llama_model_load_from_file / llama_init_from_model /
 *     llama_vocab API) from:
 *       https://github.com/ggml-org/llama.cpp/releases
 *  2. Copy 'llama.dll' and ALL dependent 'ggml*.dll' files (ggml.dll,
 *     ggml-base.dll, ggml-cpu.dll, ggml-vulkan.dll, ...) from the release
 *     zip into
 *       .\llama\       (next to your EXE)
 *     SetDllDirectoryW points the Windows loader at that folder while
 *     llama.dll is loaded, so the dependent ggml DLLs - and the Vulkan ICD
 *     chain that ggml-vulkan.dll loads on demand - resolve without touching
 *     the system PATH. ggml_backend_load_all_from_path (called right after
 *     the load, when exported) additionally registers the dynamic backend
 *     plugins found in that folder.
 *  3. Download any GGUF chat model (*.gguf) from Hugging Face. Recommended
 *     for live demos:
 *       Qwen2.5 / Llama-3.2 / Gemma-2 instruct models, 3B-8B class,
 *       quantized Q4_K_M (~2-5 GB each). The model path passed to the
 *       constructor is a FILE path to such a *.gguf file.
 *  4. Vulkan builds additionally ship the Vulkan runtime DLLs in the
 *     release zip - keep them next to ggml-vulkan.dll. On machines without
 *     a usable GPU, llama.cpp falls back to CPU inference (slower, still
 *     works). With UseGPU = True the wrapper requests n_gpu_layers = 99:
 *     every layer that fits goes to the GPU, the rest stays on CPU.
 *
 *  --- Architecture -------------------------------------------------------------
 *
 *  A GenerateAsync call runs the whole pipeline (chat formatting,
 *  tokenization, prompt decode, sampler loop, streaming) on an internal
 *  worker thread. The context/KV-cache is cleared and re-encoded from the
 *  full message history at the start of every turn - this costs a short
 *  re-encode but keeps the wrapper correct for every chat template and
 *  every architecture (no prefix-cache bookkeeping, no context shifting
 *  bugs), which is the right trade-off for a wrapper of this scope.
 *
 *  The message history lives in the wrapper: system + alternating
 *  user/assistant messages. When the formatted prompt would not leave room
 *  for MaxTokens inside the context window, the oldest non-system messages
 *  are dropped until it fits - long conversations degrade gracefully
 *  instead of failing the decode.
 *
 *  Events are marshaled into the MAIN thread via TThread.Queue (the demo
 *  handlers can touch VCL controls directly). A reference-counted gate
 *  object makes late queued events harmless if the TYutaniLlama instance
 *  is destroyed while a token event is still in flight. GenerateSync fires
 *  the events directly on the CALLING thread instead (the caller gets the
 *  full text as the function result anyway).
 *
 *  --- Threading model ----------------------------------------------------------
 *
 *  - GenerateSync:          runs inline on the calling thread; events fire
 *                           on that same thread. While it runs, the UI
 *                           thread is blocked - use it only for console /
 *                           worker-thread scenarios.
 *  - GenerateAsync:         queued to the internal worker thread; events
 *                           arrive via TThread.Queue on the main thread.
 *  - Cancel:                sets an atomic flag (InterlockedExchange); the
 *                           sampler loop and the prompt chunking loop check
 *                           it between decode calls. The current llama_decode
 *                           batch always runs to completion first, so the
 *                           response latency is bounded by one n_batch chunk.
 *  - Temperature / TopP / TopK / MaxTokens / SystemPrompt: snapshot at
 *                           generation start; safe to change from any
 *                           thread (short critical section).
 *  - ClearContext:          ignored while a generation is running.
 *  - Destroy:               stops the worker (Terminate + Wake + WaitFor),
 *                           then frees context and model under the lock.
 *                           Destroy the object from the main thread.
 *
 *  --- Usage ----------------------------------------------------------------------
 *
 *    Llama := TYutaniLlama.Create(ExtractFilePath(ParamStr(0)) +
 *      'llama\qwen2.5-3b-instruct-q4_k_m.gguf', True, 2048, 4);
 *    if Llama.Available then
 *    begin
 *      Llama.SystemPrompt := 'You are a helpful, concise AI assistant.';
 *      Llama.OnToken := MyTokenHandler;      // marshaled to the main thread
 *      Llama.OnComplete := MyCompleteHandler;
 *      ...
 *      Llama.GenerateAsync('Explain quantum entanglement in one sentence.');
 *      ...
 *      Llama.Cancel;                         // stop the current generation
 *      Llama.ClearContext;                   // forget the conversation
 *    end;
 *
 *  Uses only: System.SysUtils, System.Classes, System.SyncObjs, System.Math,
 *  Winapi.Windows.
 *  Target: Win64, Delphi 12 / 13.
 *
 *==============================================================================*)

interface

uses
  System.SysUtils, System.Classes, System.SyncObjs, System.Math, Winapi.Windows;

const
  LLAMA_LIB = 'llama.dll';
  // All llama.cpp runtime DLLs (llama.dll + ggml*.dll) and the GGUF model
  // files (*.gguf) live in this folder next to the EXE. SetDllDirectoryW
  // points the Windows loader there while llama.dll is loaded, so the
  // dependent ggml*.dll files resolve from that folder as well.
  LLAMA_SUBDIR = 'llama';

  // Default constructor arguments.
  LLAMA_DEFAULT_CONTEXT_SIZE = 2048;
  LLAMA_DEFAULT_THREADS = 4;

  // Default sampler settings (sampler chain built per generation).
  LLAMA_DEFAULT_TEMPERATURE = 0.7;
  LLAMA_DEFAULT_TOP_P = 0.9;
  LLAMA_DEFAULT_TOP_K = 40;
  LLAMA_DEFAULT_MAX_TOKENS = 512;

  // llama.cpp "random seed" sentinel (LLAMA_DEFAULT_SEED). Passed to
  // llama_sampler_init_dist: on the current master it is the seed argument
  // (0xFFFFFFFF = random), on 2025 releases the same export takes min_keep
  // as its single integer argument, where a huge value simply means "keep
  // everything" - harmless either way.
  LLAMA_DIST_ARG = $FFFFFFFF;

  // Classic llama.cpp default for n_gpu_layers ("all layers"). The master
  // line uses -1 for the same meaning; both values are the discriminators
  // of DetectModelGpuOffset.
  LLAMA_GPU_ALL_CLASSIC = 999;

type
  // Opaque handles (Pointer exactly like Yutani.Audio.Whisper does; the
  // C names are struct llama_model / llama_context / llama_vocab /
  // llama_memory_t / llama_sampler - i.e. the "Pllama_model" of the header).
  llama_model = Pointer;

  llama_context = Pointer;

  llama_vocab = Pointer;

  llama_memory_t = Pointer;

  llama_sampler = Pointer;

  llama_token = Integer;

  { Uniform array pointer helper (see Yutani.Audio.Whisper.pas): Delphi
    cannot index a plain pointer, hence a type pointing at a static array -
    which is naturally indexable. Used for the token buffers. }
  Tllama_token_array = array[0..(MaxInt div SizeOf(llama_token)) - 1] of llama_token;

  Pllama_token = ^Tllama_token_array;

  (* struct llama_batch (llama.h) - stable 56-byte layout in every release.
    Returned by value by llama_batch_get_one and passed by value into
    llama_decode; both directions use the Tllama_batch_safe carrier. *)
  Tllama_batch = record
    n_tokens: Integer;       // 0
    token: Pllama_token;     // 8: llama_token *
    embd: Pointer;           // 16: float *
    pos: Pointer;            // 24: llama_pos *
    n_seq_id: Pointer;       // 32: int32_t *
    seq_id: Pointer;         // 40: llama_seq_id **
    logits: Pointer;         // 48: int8_t *
  end;

  // Carrier: the DLL reads its own 56 bytes from a zero-filled copy; the
  // bytes beyond stay zero no matter what future releases append.
  Tllama_batch_safe = record
    case Integer of
      0: (Fields: Tllama_batch);
      1: (Raw: array[0..511] of Byte);
  end;

  (* struct llama_model_params - typed overlay. The layout shown is the
    Dec-2025 master; classic 2025 releases have n_gpu_layers FIRST (offset
    0) instead. The loader detects the offset at runtime from the returned
    default bytes (see DetectModelGpuOffset in the implementation) and
    patches exactly one Int32 - no other field is ever written, so a
    wrong guess cannot corrupt a pointer. *)
  Tllama_model_params = record
    devices: Pointer;                    // 0: ggml_backend_dev_t * (master)
    tensor_buft_overrides: Pointer;      // 8 (master)
    n_gpu_layers: Integer;               // 16 (master) / 0 (classic)
    split_mode: Integer;                 // 20: enum llama_split_mode
    load_mode: Integer;                  // 24: enum llama_load_mode (master)
    lazy_mode: Integer;                  // 28: enum llama_lazy_mode (master)
    main_gpu: Integer;                   // 32
    tensor_split: Pointer;               // 40: const float *
    progress_callback: Pointer;          // 48
    progress_callback_user_data: Pointer;// 56
    kv_overrides: Pointer;               // 64: const llama_model_kv_override *
    vocab_only: Boolean;                 // 72
    check_tensors: Boolean;              // 73
    use_extra_bufts: Boolean;            // 74
    no_host: Boolean;                    // 75
    no_alloc: Boolean;                   // 76
    load_mtp: Boolean;                   // 77 (total 80 in master)
  end;

  // 256-byte by-value carrier (true size in the Dec-2025 master: 80).
  Tllama_model_params256 = record
    case Integer of
      0: (Fields: Tllama_model_params);
      1: (Raw: array[0..255] of Byte);
  end;

  (* struct llama_context_params - typed overlay through the fields this
    wrapper patches. Classic layout: n_threads @ 16 / n_threads_batch @ 20;
    master layout: three zero-default UInt32 fields @ 16/20/24 and
    n_threads @ 28 / n_threads_batch @ 32. The runtime detection picks the
    offsets (DetectContextThreadOffsets). Everything behind stays untouched
    inside the zero-filled 512-byte carrier. *)
  Tllama_context_params = record
    n_ctx: Cardinal;                     // 0: text context (0 = from model)
    n_batch: Cardinal;                   // 4: logical max batch size
    n_ubatch: Cardinal;                  // 8: physical max batch size
    n_seq_max: Cardinal;                 // 12
    n_rs_seq: Cardinal;                  // 16 (master; classic: n_threads)
    n_outputs_max: Cardinal;             // 20 (master; classic: n_threads_batch)
    n_outputs_max_per_seq: Cardinal;     // 24 (master)
    n_threads: Integer;                  // 28 (master; classic: 16)
    n_threads_batch: Integer;            // 32 (master; classic: 20)
  end;

  // 512-byte by-value carrier (true size in the Dec-2025 master: 176).
  Tllama_context_params512 = record
    case Integer of
      0: (Fields: Tllama_context_params);
      1: (Raw: array[0..511] of Byte);
  end;

  (* struct llama_sampler_chain_params (llama.h) - currently a single bool. *)
  Tllama_sampler_chain_params = record
    no_perf: Boolean;                    // 0
  end;

  // 256-byte by-value carrier (true size: 1).
  Tllama_sampler_chain_params256 = record
    case Integer of
      0: (Fields: Tllama_sampler_chain_params);
      1: (Raw: array[0..255] of Byte);
  end;

  (* struct llama_chat_message - passed BY POINTER to
    llama_chat_apply_template, so no carrier is needed. *)
  Tllama_chat_message = record
    role: PAnsiChar;
    content: PAnsiChar;
  end;

  Pllama_chat_message = ^Tllama_chat_message;

  // Event signatures. In async mode they are marshaled into the MAIN
  // thread via TThread.Queue; GenerateSync fires them on the calling thread.
  TYutaniLlamaTokenEvent = procedure(Sender: TObject; const ATokenText: string) of object;

  TYutaniLlamaCompleteEvent = procedure(Sender: TObject; const AFullText: string;
    ATokenCount: Integer; ATokensPerSec: Double) of object;

  TYutaniLlamaErrorEvent = procedure(Sender: TObject; const AErrorMsg: string) of object;

  { Exception raised only for programming errors (wrong constructor usage).
      Missing DLL / missing model are NOT raised - see TYutaniLlama.Available. }
  ELlamaError = class(Exception);

  TYutaniLlama = class;

  { TYutaniLlamaWorkerThread - background generator. Owns no state of its
    own: Execute simply runs TYutaniLlama.WorkerRun, exactly like the
    TWhisperWorkerThread -> WorkerRun pattern in Yutani.Audio.Whisper.pas. }
  TYutaniLlamaWorkerThread = class(TThread)
  private
    FOwner: TYutaniLlama;
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TYutaniLlama);
  end;

  { TYutaniLlama - local LLM inference engine built on llama.dll.
      If the DLL or the model file is missing, the object is created
      inactive (Available = False) instead of raising, so the host
      application can run without text generation. }
  TYutaniLlama = class(TObject)
  private
    type
      // ---- C API entry points (Win64 cdecl) --------------------------------

      TllamaBackendInitProc = procedure; cdecl;

      TllamaBackendFreeProc = procedure; cdecl;

      // Struct-by-value RETURN: the Win64 ABI hands the DLL a hidden pointer
      // to the caller-made 256-byte carrier; the DLL writes its own (smaller)
      // sizeof bytes into it - so the oversized return type is always safe.
      TllamaModelDefaultParamsProc = function: Tllama_model_params256; cdecl;

      TllamaContextDefaultParamsProc = function: Tllama_context_params512; cdecl;

      TllamaSamplerChainDefaultParamsProc = function: Tllama_sampler_chain_params256; cdecl;

      // Struct-by-value arguments travel in the same zero-filled carriers:
      // the Win64 ABI passes a hidden pointer to a stack copy of the whole
      // carrier, so llama.dll always finds enough valid bytes no matter how
      // much its parameter structs grew after the 2025 release line.
      TllamaModelLoadFromFileProc = function(path_model: PAnsiChar;
        params: Tllama_model_params256): llama_model; cdecl;

      TllamaModelFreeProc = procedure(model: llama_model); cdecl;

      TllamaModelGetVocabProc = function(model: llama_model): llama_vocab; cdecl;

      TllamaModelChatTemplateProc = function(model: llama_model;
        name: PAnsiChar): PAnsiChar; cdecl;

      TllamaInitFromModelProc = function(model: llama_model;
        params: Tllama_context_params512): llama_context; cdecl;

      TllamaFreeProc = procedure(ctx: llama_context); cdecl;

      TllamaNCtxProc = function(ctx: llama_context): Cardinal; cdecl;

      TllamaNBatchProc = function(ctx: llama_context): Cardinal; cdecl;

      TllamaTokenizeProc = function(vocab: llama_vocab; text: PAnsiChar;
        text_len: Integer; tokens: Pllama_token; n_tokens_max: Integer;
        add_special: Boolean; parse_special: Boolean): Integer; cdecl;

      TllamaTokenToPieceProc = function(vocab: llama_vocab; token: llama_token;
        buf: PAnsiChar; length: Integer; lstrip: Integer;
        special: Boolean): Integer; cdecl;

      TllamaVocabIsEogProc = function(vocab: llama_vocab;
        token: llama_token): Boolean; cdecl;

      TllamaChatApplyTemplateProc = function(tmpl: PAnsiChar;
        chat: Pllama_chat_message; n_msg: NativeUInt; add_ass: Boolean;
        buf: PAnsiChar; length: Integer): Integer; cdecl;

      TllamaBatchGetOneProc = function(tokens: Pllama_token;
        n_tokens: Integer): Tllama_batch_safe; cdecl;

      TllamaDecodeProc = function(ctx: llama_context;
        batch: Tllama_batch_safe): Integer; cdecl;

      TllamaGetMemoryProc = function(ctx: llama_context): llama_memory_t; cdecl;

      TllamaMemoryClearProc = procedure(mem: llama_memory_t;
        data: Boolean); cdecl;

      // Older releases (before the llama_memory refactor) expose this one
      // instead of llama_get_memory / llama_memory_clear.
      TllamaKvSelfClearProc = procedure(ctx: llama_context;
        clear_data: Boolean); cdecl;

      TllamaSamplerChainInitProc = function(
        params: Tllama_sampler_chain_params256): llama_sampler; cdecl;

      TllamaSamplerChainAddProc = procedure(chain: llama_sampler;
        smpl: llama_sampler); cdecl;

      TllamaSamplerSampleProc = function(smpl: llama_sampler;
        ctx: llama_context; idx: Integer): llama_token; cdecl;

      TllamaSamplerFreeProc = procedure(smpl: llama_sampler); cdecl;

      TllamaSamplerInitGreedyProc = function: llama_sampler; cdecl;

      TllamaSamplerInitTopKProc = function(k: Integer): llama_sampler; cdecl;

      TllamaSamplerInitTopPProc = function(p: Single;
        min_keep: NativeUInt): llama_sampler; cdecl;

      TllamaSamplerInitTempProc = function(t: Single): llama_sampler; cdecl;

      // Single integer argument: seed (master) / min_keep (2025 releases) -
      // see the LLAMA_DIST_ARG comment.
      TllamaSamplerInitDistProc = function(arg: Cardinal): llama_sampler; cdecl;

      TllamaPrintSystemInfoProc = function: PAnsiChar; cdecl;  // optional

      TllamaVersionProc = function: PAnsiChar; cdecl;         // optional

      TllamaSupportsGpuOffloadProc = function: Boolean; cdecl; // optional

      { One conversation message in the wrapper's history. }
      TYutaniLlamaMsg = record
        Role: string;
        Content: string;
      end;

      TYutaniLlamaMsgArray = array of TYutaniLlamaMsg;

      { Reference-counted sentry that keeps late TThread.Queue callbacks
        from touching a freed TYutaniLlama instance: the wrapper marks the
        gate dead in its destructor; pending queued closures hold an
        interface reference to the gate (which keeps IT alive) and become
        no-ops once Dead is set. }
      TYutaniLlamaGate = class(TInterfacedObject)
      public
        Owner: TObject;   // weak - only dereferenced while Dead = False
        Dead: Boolean;
      end;

  private
    // ---- class-level DLL management (shared by all instances) ----
    class var
      FModule: THandle;
    class var
      FModuleLoaded: Boolean;   // load attempted (success or not)
    class var
      FModuleStatus: string;    // '' = ok, otherwise reason
    class var
      FBackendInited: Boolean;
    class var
      FModuleLock: TRTLCriticalSection;

    class var
      _llama_backend_init: TllamaBackendInitProc;
    class var
      _llama_backend_free: TllamaBackendFreeProc;
    class var
      _llama_model_default_params: TllamaModelDefaultParamsProc;
    class var
      _llama_model_load_from_file: TllamaModelLoadFromFileProc;
    class var
      _llama_model_free: TllamaModelFreeProc;
    class var
      _llama_model_get_vocab: TllamaModelGetVocabProc;
    class var
      _llama_context_default_params: TllamaContextDefaultParamsProc;
    class var
      _llama_init_from_model: TllamaInitFromModelProc;
    class var
      _llama_free: TllamaFreeProc;
    class var
      _llama_n_ctx: TllamaNCtxProc;
    class var
      _llama_n_batch: TllamaNBatchProc;
    class var
      _llama_tokenize: TllamaTokenizeProc;
    class var
      _llama_token_to_piece: TllamaTokenToPieceProc;
    class var
      _llama_vocab_is_eog: TllamaVocabIsEogProc;
    class var
      _llama_chat_apply_template: TllamaChatApplyTemplateProc;
    class var
      _llama_batch_get_one: TllamaBatchGetOneProc;
    class var
      _llama_decode: TllamaDecodeProc;
    class var
      _llama_sampler_chain_default_params: TllamaSamplerChainDefaultParamsProc;
    class var
      _llama_sampler_chain_init: TllamaSamplerChainInitProc;
    class var
      _llama_sampler_chain_add: TllamaSamplerChainAddProc;
    class var
      _llama_sampler_sample: TllamaSamplerSampleProc;
    class var
      _llama_sampler_free: TllamaSamplerFreeProc;
    class var
      _llama_sampler_init_greedy: TllamaSamplerInitGreedyProc;
    class var
      _llama_sampler_init_top_k: TllamaSamplerInitTopKProc;
    class var
      _llama_sampler_init_top_p: TllamaSamplerInitTopPProc;
    class var
      _llama_sampler_init_temp: TllamaSamplerInitTempProc;
    class var
      _llama_sampler_init_dist: TllamaSamplerInitDistProc;

    class var
      _llama_model_chat_template: TllamaModelChatTemplateProc;   // optional
    class var
      _llama_get_memory: TllamaGetMemoryProc;                    // optional pair
    class var
      _llama_memory_clear: TllamaMemoryClearProc;                // optional pair
    class var
      _llama_kv_self_clear: TllamaKvSelfClearProc;               // older fallback
    class var
      _llama_print_system_info: TllamaPrintSystemInfoProc;       // optional
    class var
      _llama_version: TllamaVersionProc;                         // optional
    class var
      _llama_supports_gpu_offload: TllamaSupportsGpuOffloadProc; // optional

    class constructor Create;
    class destructor Destroy;

    class procedure EnsureModuleLoaded; static;
  private
    // ---- instance state ----
    FModel: llama_model;
    FCtx: llama_context;
    FVocab: llama_vocab;
    FLock: TRTLCriticalSection;
    FActive: Boolean;
    FGenerating: Boolean;
    FModelPath: string;
    FLastError: string;
    // Construction-time settings
    FUseGPU: Boolean;
    FContextSize: Integer;    // requested n_ctx
    FRealCtxSize: Integer;    // n_ctx reported by the created context
    // Per-generation settings (snapshot at generation start)
    FThreads: Integer;
    FTemperature: Double;
    FTopP: Double;
    FTopK: Integer;
    FMaxTokens: Integer;
    FSystemPrompt: string;
    // Conversation history (re-encoded per turn - see the unit header)
    FHistory: TYutaniLlamaMsgArray;
    FHistorySystem: string;
    // Async pipeline (see the architecture notes in the unit header)
    FWorker: TYutaniLlamaWorkerThread;
    FWakeEvent: TEvent;         // GenerateAsync -> worker: run a generation
    FGenerateRequested: Boolean;
    FCancelled: Integer;        // atomic cancel flag (InterlockedExchange)
    FCurrentAsync: Boolean;     // event marshaling mode of the running turn
    // Event gate (see TYutaniLlamaGate)
    FGateObj: TYutaniLlamaGate;
    FGateKeep: IInterface;
    // Events
    FOnToken: TYutaniLlamaTokenEvent;
    FOnComplete: TYutaniLlamaCompleteEvent;
    FOnError: TYutaniLlamaErrorEvent;

    function GetAvailable: Boolean;
    procedure SetThreads(const Value: Integer);
    procedure SetTemperature(const Value: Double);
    procedure SetTopP(const Value: Double);
    procedure SetTopK(const Value: Integer);
    procedure SetMaxTokens(const Value: Integer);
    procedure SetSystemPrompt(const Value: string);
    procedure SetInactive(const AReason: string);

    function Cancelled: Boolean;

    // ---- generation pipeline (worker thread or GenerateSync caller) ----

    // Appends the user message to the history, resetting the history when
    // the effective system prompt changed. Called under the lock.
    procedure PrepareHistory(const AUserPrompt, ASystemPrompt: string);

    // Guards + snapshot: refuses when unavailable or busy, otherwise sets
    // FGenerating, prepares the history and clears the cancel flag.
    function TryBeginGeneration(const AUserPrompt, ASystemPrompt: string;
      AAsync: Boolean): Boolean;

    // Releases the generation slot. Runs after RunGeneration on both paths.
    procedure EndGeneration;

    // Copies the message history out of the instance under the lock.
    procedure CollectMessages(var AMessages: TYutaniLlamaMsgArray);

    // Appends the assistant reply to the history under the lock.
    procedure RememberAssistant(const AText: string);

    // Formats the full history with the model's chat template (or the
    // manual fallback) and returns the formatted prompt text.
    function BuildPromptText(const ATmpl: string;
      const AMessages: TYutaniLlamaMsgArray): string;

    // Tokenizes AText (add_special = False because the chat template
    // already embeds the special tokens, parse_special = True). Allocates
    // the token buffer (caller frees with FreeMem) and returns the token
    // count, or a negative value when the text is empty.
    function TokenizeFormatted(const AText: string;
      var ATokens: Pllama_token): Integer;

    // Renders one token as UTF-8 text (llama_token_to_piece).
    function TokenPiece(const AVocab: llama_vocab;
      AToken: llama_token): string;

    // Clears the KV/memory state of the context (llama_get_memory +
    // llama_memory_clear, falling back to llama_kv_self_clear on older
    // releases). Must be called outside the lock - no C call under it.
    procedure ClearMemoryState(const ACtx: llama_context);

    // Builds the per-generation sampler chain from the snapshot settings;
    // nil (and nothing allocated) on failure.
    function BuildSamplerChain(ATemp: Double; ATopP: Double;
      ATopK: Integer): llama_sampler;

    // Main pipeline: format -> tokenize -> trim history to fit -> clear
    // KV -> decode prompt -> sampler loop with streaming. Returns the full
    // text; fires OnToken / OnComplete / OnError.
    function RunGeneration: string;

    // Main loop of the worker thread: wake on event/timeout, run one
    // queued generation.
    procedure WorkerRun;

    // ---- event dispatch (see the gate notes above) ----
    procedure QueueEvent(AProc: TProc);
    procedure DispatchToken(const AText: string);
    procedure DispatchComplete(const AText: string; ACount: Integer;
      ARate: Double);
    procedure DispatchError(const AMsg: string);
    procedure EmitToken(const AText: string);
    procedure EmitComplete(const AText: string; ACount: Integer;
      ARate: Double);
    procedure EmitError(const AMsg: string);
  public
    // AModelPath: FILE path to a GGUF model (*.gguf), e.g.
    //   .\llama\qwen2.5-3b-instruct-q4_k_m.gguf
    // AUseGPU: True (default) requests n_gpu_layers = 99, so all layers
    //   offload to Vulkan/CUDA when a GPU backend is present and the model
    //   still runs on CPU when none is. False forces n_gpu_layers = 0.
    // AContextSize: requested KV-cache size in tokens (n_ctx).
    // AThreads: CPU threads for prompt/generation decode.
    // Does NOT raise when DLL/model are missing -> check Available.
    constructor Create(const AModelPath: string; AUseGPU: Boolean = True;
      AContextSize: Integer = LLAMA_DEFAULT_CONTEXT_SIZE;
      AThreads: Integer = LLAMA_DEFAULT_THREADS); reintroduce;
    destructor Destroy; override;

    /// <summary>
    /// Runs one generation SYNCHRONOUSLY on the calling thread and returns
    /// the full assistant reply. The conversation (system + user + this
    /// reply) is remembered, so repeated calls build a coherent dialogue.
    /// Events fire directly on the calling thread. ASystemPrompt = ''
    /// uses the SystemPrompt property.
    /// </summary>
    function GenerateSync(const AUserPrompt: string;
      const ASystemPrompt: string = ''): string;

    /// <summary>
    /// Runs one generation on the internal worker thread. Tokens stream
    /// into OnToken (marshaled to the main thread via TThread.Queue), the
    /// turn ends with OnComplete or OnError. Ignored while a generation is
    /// already running. ASystemPrompt = '' uses the SystemPrompt property.
    /// </summary>
    procedure GenerateAsync(const AUserPrompt: string;
      const ASystemPrompt: string = '');

    /// <summary>
    /// Atomic cancel request: the running generation stops between decode
    /// calls and reports what it has via OnComplete. Safe to call from any
    /// thread; ignored when nothing is running.
    /// </summary>
    procedure Cancel;

    /// <summary>
    /// Clears the KV-cache AND the conversation history, so the next
    /// generation starts fresh (only the system prompt is re-applied).
    /// Ignored while a generation is running.
    /// </summary>
    procedure ClearContext;

    /// <summary>True when the model and context were created successfully.</summary>
    property Active: Boolean read FActive;
    /// <summary>True when Active and llama.dll is usable.</summary>
    property Available: Boolean read GetAvailable;
    /// <summary>FILE path of the loaded GGUF model (*.gguf).</summary>
    property ModelPath: string read FModelPath;
    /// <summary>Requested context size in tokens (n_ctx).</summary>
    property ContextSize: Integer read FContextSize;
    /// <summary>Context size the created context actually reports.</summary>
    property EffectiveContextSize: Integer read FRealCtxSize;
    /// <summary>Last fatal setup or generation reason ('' when fine).</summary>
    property LastError: string read FLastError;

    /// <summary>
    /// CPU threads for the decode steps. Takes effect when the context is
    /// (re)built - in this wrapper the context is built in Create, so pass
    /// the value via the constructor.
    /// </summary>
    property Threads: Integer read FThreads write SetThreads;

    /// <summary>
    /// Sampling temperature (default 0.7). Values <= 0 switch the sampler
    /// chain to plain greedy decoding. Applied from the next generation on.
    /// </summary>
    property Temperature: Double read FTemperature write SetTemperature;

    /// <summary>
    /// Nucleus sampling threshold (default 0.9). Values outside (0..1)
    /// disable the top-p stage. Applied from the next generation on.
    /// </summary>
    property TopP: Double read FTopP write SetTopP;

    /// <summary>
    /// Top-k cutoff (default 40). Values <= 0 disable the top-k stage.
    /// Applied from the next generation on.
    /// </summary>
    property TopK: Integer read FTopK write SetTopK;

    /// <summary>
    /// Maximum number of NEW tokens per generation (default 512). The
    /// sampler loop additionally stops at the context window boundary.
    /// </summary>
    property MaxTokens: Integer read FMaxTokens write SetMaxTokens;

    /// <summary>
    /// Default system prompt used when the Generate* calls receive an
    /// empty ASystemPrompt. Changing it resets the conversation on the
    /// next generation (the history is re-formatted per turn anyway).
    /// </summary>
    property SystemPrompt: string read FSystemPrompt write SetSystemPrompt;

    /// <summary>True while a generation is running (any thread).</summary>
    property IsGenerating: Boolean read FGenerating;

    /// <summary>Fired per streamed token piece (main thread in async mode).</summary>
    property OnToken: TYutaniLlamaTokenEvent read FOnToken write FOnToken;
    /// <summary>Fired once when the generation finished (main thread in async mode).</summary>
    property OnComplete: TYutaniLlamaCompleteEvent read FOnComplete write FOnComplete;
    /// <summary>Fired on generation failures (main thread in async mode).</summary>
    property OnError: TYutaniLlamaErrorEvent read FOnError write FOnError;
  end;

{ True if 'llama.dll' was found and every required entry point could be
  resolved. Safe to call before creating any TYutaniLlama instance. }

function LlamaLibraryAvailable: Boolean;

{ Human readable reason when LlamaLibraryAvailable is False ('' when fine). }

function LlamaLibraryStatus: string;

{ Converts a UTF-8 null-terminated C string (PAnsiChar) to a Delphi string.
  llama.cpp returns UTF-8 encoded text, so plain string(PAnsiChar) would
  corrupt non-ASCII characters (umlauts, accented letters, CJK...). }

function LlamaUtf8ToStr(const P: PAnsiChar): string;

{ CPU/backend feature string from llama_print_system_info (e.g.
  'AVX = 1 | AVX2 = 1 | ...'), '' when unavailable or the DLL is not
  loaded. Useful for status lines and bug reports. }

function LlamaSystemInfo: string;

{ llama.cpp version string (e.g. '0.0.7777' / 'b7xxx'), '' when the export
  is missing or the DLL is not loaded. }

function LlamaVersionString: string;

implementation

// =============================================================================
// Win64 ABI layout detection
// =============================================================================

{ Locates n_gpu_layers inside the llama_model_params carrier that
  llama_model_default_params just filled. Classic releases (up to late
  2025): n_gpu_layers is the first field, default 999. Dec-2025 master:
  two null pointers come first, n_gpu_layers sits at offset 16, default
  -1. The low dword at offset 0 discriminates - 999 or -1 can only be the
  classic first field (a NULL pointer reads as 0). When neither sentinel
  shows up (future default change), the master offset 16 is assumed. }
function DetectModelGpuOffset(const ACarrier: Tllama_model_params256): Integer;
const
  GPU_ALL_NEG = Cardinal(-1);   // master default: -1 = all layers
var
  V0, V16: Cardinal;
begin
  Result := 16;
  V0 := PCardinal(@ACarrier.Raw[0])^;
  V16 := PCardinal(@ACarrier.Raw[16])^;
  if (V0 = LLAMA_GPU_ALL_CLASSIC) or (V0 = GPU_ALL_NEG) then
    Result := 0
  else if (V16 = LLAMA_GPU_ALL_CLASSIC) or (V16 = GPU_ALL_NEG) then
    Result := 16;
end;

{ Locates n_threads / n_threads_batch inside the llama_context_params
  carrier. Classic releases: n_threads @ 16, n_threads_batch @ 20, both
  default GGML_DEFAULT_N_THREADS (4). Master: n_rs_seq @ 16 and
  n_outputs_max @ 20 default to 0, n_threads moved to 28/32. Both zeros
  therefore identify the master layout; anything else is patched at the
  classic offsets. }
procedure DetectContextThreadOffsets(const ACarrier: Tllama_context_params512;
  var AThreadsOfs, AThreadsBatchOfs: Integer);
begin
  if (PCardinal(@ACarrier.Raw[16])^ = 0) and
     (PCardinal(@ACarrier.Raw[20])^ = 0) then
  begin
    AThreadsOfs := 28;
    AThreadsBatchOfs := 32;
  end
  else
  begin
    AThreadsOfs := 16;
    AThreadsBatchOfs := 20;
  end;
end;

// =============================================================================
// UTF-8 helpers
// =============================================================================

function LlamaUtf8ToStr(const P: PAnsiChar): string;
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

{ Copies ALen raw bytes (no null terminator) into a Delphi string. Used
  for llama_token_to_piece and llama_chat_apply_template output, which do
  NOT null-terminate their buffers. }
function LlamaBytesToUtf8(const ABuf: Pointer; ALen: Integer): string;
var
  Bytes: TBytes;
begin
  Result := '';
  if (ABuf = nil) or (ALen <= 0) then
    Exit;
  SetLength(Bytes, ALen);
  Move(ABuf^, Bytes[0], ALen);
  Result := TEncoding.UTF8.GetString(Bytes);
end;

// =============================================================================
// Library management
// =============================================================================

class constructor TYutaniLlama.Create;
begin
  InitializeCriticalSection(FModuleLock);
end;

class destructor TYutaniLlama.Destroy;
var
  SavedExMask: TArithmeticExceptionMask;
begin
  // Free the backend first, then the library - both only when they were
  // actually brought up (a failed load never reaches llama_backend_init).
  if FBackendInited and (FModule <> 0) then
  begin
    if Assigned(_llama_backend_free) then
    begin
      SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
      try
        _llama_backend_free();
      finally
        SetExceptionMask(SavedExMask);
      end;
    end;
    FBackendInited := False;
  end;
  if FModule <> 0 then
  begin
    FreeLibrary(FModule);
    FModule := 0;
  end;
  DeleteCriticalSection(FModuleLock);
end;

class procedure TYutaniLlama.EnsureModuleLoaded;
var
  Missing: string;
  SavedExMask: TArithmeticExceptionMask;
  GgmlMod: HMODULE;
  LlamaDir, DllPath: string;
  BackendDirUtf8: AnsiString;
  // ggml dynamic backend registration (optional, probed by hand because
  // the entry points live in ggml.dll / ggml-base.dll, not in llama.dll).
  LoadBackendsFromPath: procedure(dir_path: PAnsiChar); cdecl;
  LoadBackendsAll: procedure; cdecl;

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
  // The memory-reset trio and the status functions degrade gracefully into
  // their fallbacks when absent.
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

    // Search order: the 'llama\' subfolder, then the application directory.
    // SetDllDirectoryW also lets Windows resolve the dependent ggml*.dll
    // files (ggml.dll, ggml-base.dll, ggml-cpu.dll, ggml-vulkan.dll, ...)
    // from that folder, and it keeps working for the Vulkan ICD chain that
    // ggml-vulkan.dll loads on demand.
    LlamaDir := ExcludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)) + LLAMA_SUBDIR);
    DllPath := IncludeTrailingPathDelimiter(LlamaDir) + LLAMA_LIB;
    if not FileExists(DllPath) then
      DllPath := ExtractFilePath(ParamStr(0)) + LLAMA_LIB;

    SetDllDirectoryW(PWideChar(LlamaDir));
    try
      FModule := LoadLibraryExW(PWideChar(DllPath), 0, LOAD_WITH_ALTERED_SEARCH_PATH);
    finally
      SetDllDirectoryW(nil);
    end;

    if FModule = 0 then
    begin
      FModuleStatus := Format('%s not found (Win32 error %d) - searched ' +
        'the EXE folder and the llama\ subfolder', [LLAMA_LIB, GetLastError]);
      FModuleLoaded := True;
      Exit;
    end;

    LoadBackendsFromPath := nil;
    LoadBackendsAll := nil;

    Missing := '';
    // Required core: backend bootstrap, model/context lifecycle, the
    // tokenizer, the chat template applier, the (deprecated but exported
    // in every release) batch/decode pair and the sampler chain.
    Need('llama_backend_init', @_llama_backend_init);
    Need('llama_backend_free', @_llama_backend_free);
    Need('llama_model_default_params', @_llama_model_default_params);
    Need('llama_model_load_from_file', @_llama_model_load_from_file);
    Need('llama_model_free', @_llama_model_free);
    Need('llama_model_get_vocab', @_llama_model_get_vocab);
    Need('llama_context_default_params', @_llama_context_default_params);
    Need('llama_init_from_model', @_llama_init_from_model);
    Need('llama_free', @_llama_free);
    Need('llama_n_ctx', @_llama_n_ctx);
    Need('llama_n_batch', @_llama_n_batch);
    Need('llama_tokenize', @_llama_tokenize);
    Need('llama_token_to_piece', @_llama_token_to_piece);
    Need('llama_vocab_is_eog', @_llama_vocab_is_eog);
    Need('llama_chat_apply_template', @_llama_chat_apply_template);
    Need('llama_batch_get_one', @_llama_batch_get_one);
    Need('llama_decode', @_llama_decode);
    Need('llama_sampler_chain_default_params', @_llama_sampler_chain_default_params);
    Need('llama_sampler_chain_init', @_llama_sampler_chain_init);
    Need('llama_sampler_chain_add', @_llama_sampler_chain_add);
    Need('llama_sampler_sample', @_llama_sampler_sample);
    Need('llama_sampler_free', @_llama_sampler_free);
    Need('llama_sampler_init_greedy', @_llama_sampler_init_greedy);
    Need('llama_sampler_init_top_k', @_llama_sampler_init_top_k);
    Need('llama_sampler_init_top_p', @_llama_sampler_init_top_p);
    Need('llama_sampler_init_temp', @_llama_sampler_init_temp);
    Need('llama_sampler_init_dist', @_llama_sampler_init_dist);

    // Optional: the model's embedded chat template (a manual fallback
    // format is used when absent), the memory-reset trio (older releases
    // only export llama_kv_self_clear, newer ones the get_memory/clear
    // pair) and the status info functions. Missing exports here degrade
    // gracefully instead of disabling the whole wrapper.
    NeedOpt('llama_model_chat_template', @_llama_model_chat_template);
    NeedOpt('llama_get_memory', @_llama_get_memory);
    NeedOpt('llama_memory_clear', @_llama_memory_clear);
    NeedOpt('llama_kv_self_clear', @_llama_kv_self_clear);
    NeedOpt('llama_print_system_info', @_llama_print_system_info);
    NeedOpt('llama_version', @_llama_version);
    NeedOpt('llama_supports_gpu_offload', @_llama_supports_gpu_offload);

    if Missing <> '' then
    begin
      FreeLibrary(FModule);
      FModule := 0;
      FModuleStatus := Format('%s is missing exports: %s (this wrapper ' +
        'needs a 2025 or newer llama.cpp release)', [LLAMA_LIB, Missing]);
      FModuleLoaded := True;
      Exit;
    end;

    SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
    try
      // Register the dynamic ggml backends (ggml-cpu-*.dll, ggml-vulkan.dll)
      // from the folder the DLLs were found in. Without this, ggml would
      // search only the EXE directory and might find no backends at all.
      // ggml.dll exports ggml_backend_load_all_from_path in current
      // releases; older builds only have the parameterless
      // ggml_backend_load_all, and a few builds export it from llama.dll
      // instead - all three are probed. Everything here is optional:
      // without it, llama.cpp still runs on its statically linked CPU
      // backend.
      GgmlMod := GetModuleHandleW('ggml.dll');
      if GgmlMod = 0 then
        GgmlMod := GetModuleHandleW('ggml-base.dll');
      if GgmlMod = 0 then
        GgmlMod := FModule;

      BackendDirUtf8 := UTF8Encode(IncludeTrailingPathDelimiter(
        ExtractFileDir(DllPath)));

      @LoadBackendsFromPath := GetProcAddress(GgmlMod, 'ggml_backend_load_all_from_path');
      if Assigned(LoadBackendsFromPath) then
        LoadBackendsFromPath(PAnsiChar(BackendDirUtf8))
      else
      begin
        @LoadBackendsAll := GetProcAddress(GgmlMod, 'ggml_backend_load_all');
        if not Assigned(LoadBackendsAll) then
          @LoadBackendsAll := GetProcAddress(FModule, 'ggml_backend_load_all');
        if Assigned(LoadBackendsAll) then
          LoadBackendsAll();
      end;

      // Bootstrap the llama backend once per process (log system + timers).
      _llama_backend_init();
      FBackendInited := True;
    finally
      SetExceptionMask(SavedExMask);
    end;

    FModuleLoaded := True;
  finally
    LeaveCriticalSection(FModuleLock);
  end;
end;

function LlamaLibraryAvailable: Boolean;
begin
  Result := TYutaniLlama.FModule <> 0;
  if not Result then
  begin
    // cheap enough: only attempts once, afterwards cached in FModuleLoaded
    TYutaniLlama.EnsureModuleLoaded;
    Result := TYutaniLlama.FModule <> 0;
  end;
end;

function LlamaLibraryStatus: string;
begin
  if not LlamaLibraryAvailable then
    Result := TYutaniLlama.FModuleStatus
  else
    Result := '';
end;

function LlamaSystemInfo: string;
begin
  Result := '';
  if not LlamaLibraryAvailable then
    Exit;
  // llama_print_system_info returns a static string inside the DLL that
  // stays valid until the next call - copy it to a Delphi string at once.
  if Assigned(TYutaniLlama._llama_print_system_info) then
    Result := LlamaUtf8ToStr(TYutaniLlama._llama_print_system_info());
end;

function LlamaVersionString: string;
begin
  Result := '';
  if not LlamaLibraryAvailable then
    Exit;
  if Assigned(TYutaniLlama._llama_version) then
    Result := LlamaUtf8ToStr(TYutaniLlama._llama_version());
end;

// =============================================================================
// TYutaniLlamaWorkerThread
// =============================================================================

procedure TYutaniLlamaWorkerThread.Execute;
begin
  FOwner.WorkerRun;
end;

constructor TYutaniLlamaWorkerThread.Create(AOwner: TYutaniLlama);
begin
  FOwner := AOwner;          // assign BEFORE Create(False) starts the thread!
  inherited Create(False);
end;

// =============================================================================
// TYutaniLlama
// =============================================================================

constructor TYutaniLlama.Create(const AModelPath: string; AUseGPU: Boolean;
  AContextSize, AThreads: Integer);
var
  SavedExMask: TArithmeticExceptionMask;
  ModelPathUtf8: AnsiString;
  MParams: Tllama_model_params256;
  CParams: Tllama_context_params512;
  GpuOfs, ThreadOfs, ThreadBatchOfs: Integer;
  GpuLayers: Integer;
  ThreadCount: Integer;
begin
  inherited Create;
  InitializeCriticalSection(FLock);

  FModelPath := AModelPath;
  FUseGPU := AUseGPU;
  FContextSize := Max(16, AContextSize);
  FRealCtxSize := FContextSize;
  FThreads := Max(1, AThreads);

  // Defaults for the per-generation settings.
  FTemperature := LLAMA_DEFAULT_TEMPERATURE;
  FTopP := LLAMA_DEFAULT_TOP_P;
  FTopK := LLAMA_DEFAULT_TOP_K;
  FMaxTokens := LLAMA_DEFAULT_MAX_TOKENS;
  FSystemPrompt := '';
  FHistorySystem := '';
  FCancelled := 0;
  FCurrentAsync := False;
  FGateObj := TYutaniLlamaGate.Create;
  FGateObj.Owner := Self;
  FGateKeep := FGateObj;      // the instance holds the first reference
  FWakeEvent := TEvent.Create(nil, False, False, '');      // auto-reset

  if not LlamaLibraryAvailable then
  begin
    SetInactive(LlamaLibraryStatus);
    Exit;
  end;

  // The constructor takes a FILE path - a *.gguf model.
  if AModelPath = '' then
  begin
    SetInactive('No GGUF model file specified');
    Exit;
  end;
  if not FileExists(AModelPath) then
  begin
    SetInactive(Format('GGUF model file not found: %s', [AModelPath]));
    Exit;
  end;

  // Keep the UTF-8 model path alive for the whole load.
  ModelPathUtf8 := UTF8Encode(AModelPath);

  // ---- Load the model and build the context ------------------------------
  // All C calls below run under exAllArithmeticExceptions: the ggml kernels
  // do heavy FP math and Delphi's default FPU exception mask would turn a
  // benign C-side denormal/zero-divide into a raised Delphi exception.
  SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
  try
    // llama_model_default_params returns the struct by value into the
    // oversized carrier: the DLL writes its own sizeof bytes, everything
    // behind stays zero. Only the n_gpu_layers field is patched, at the
    // offset detected from the returned defaults (see DetectModelGpuOffset).
    FillChar(MParams, SizeOf(MParams), 0);
    MParams := _llama_model_default_params();
    GpuOfs := DetectModelGpuOffset(MParams);
    if FUseGPU then
      GpuLayers := 99     // offload every layer that fits; CPU keeps the rest
    else
      GpuLayers := 0;     // pure CPU
    PCardinal(@MParams.Raw[GpuOfs])^ := Cardinal(GpuLayers);

    FModel := _llama_model_load_from_file(PAnsiChar(ModelPathUtf8), MParams);
    if FModel = nil then
    begin
      SetInactive(Format('llama_model_load_from_file failed for "%s" ' +
        '(incompatible or corrupt model? GPU driver problem? Try UseGPU = False)',
        [AModelPath]));
      Exit;
    end;

    FVocab := _llama_model_get_vocab(FModel);
    if FVocab = nil then
    begin
      _llama_model_free(FModel);
      FModel := nil;
      SetInactive('llama_model_get_vocab returned nil');
      Exit;
    end;

    // Same carrier pattern for the context params. n_ctx (@ 0) and n_batch
    // (@ 4) are layout-stable; the thread fields are patched at the runtime-
    // detected offsets (classic @ 16/20, master @ 28/32).
    FillChar(CParams, SizeOf(CParams), 0);
    CParams := _llama_context_default_params();
    CParams.Fields.n_ctx := Cardinal(FContextSize);
    CParams.Fields.n_batch := Cardinal(Max(64, Min(FContextSize, 2048)));
    ThreadCount := Max(1, FThreads);
    DetectContextThreadOffsets(CParams, ThreadOfs, ThreadBatchOfs);
    PCardinal(@CParams.Raw[ThreadOfs])^ := Cardinal(ThreadCount);
    PCardinal(@CParams.Raw[ThreadBatchOfs])^ := Cardinal(ThreadCount);

    FCtx := _llama_init_from_model(FModel, CParams);
    if FCtx = nil then
    begin
      _llama_model_free(FModel);
      FModel := nil;
      SetInactive('llama_init_from_model failed (context too large for ' +
        'the model? out of memory? try a smaller ContextSize)');
      Exit;
    end;

    // The context may adjust the requested size - query the real value.
    FRealCtxSize := Integer(_llama_n_ctx(FCtx));
  finally
    SetExceptionMask(SavedExMask);
  end;

  FActive := True;

  // ---- Start the background worker ---------------------------------------
  // Created LAST: the thread body immediately touches the wake event.
  FWorker := TYutaniLlamaWorkerThread.Create(Self);
end;

destructor TYutaniLlama.Destroy;
var
  SavedExMask: TArithmeticExceptionMask;
begin
  // ---- 1. Silence the event gate BEFORE anything is freed ---------------
  // Pending queued closures (main thread) hold an interface reference to
  // the gate and become no-ops once Dead is set.
  FGateObj.Dead := True;

  // ---- 2. Stop the worker BEFORE pulling the context away ---------------
  // Cancel makes a running generation return between decode calls; the
  // current llama_decode batch always runs to completion first, so this
  // wait is bounded by one n_batch chunk.
  if FWorker <> nil then
  begin
    Cancel;                     // atomic flag read by the generation loops
    FWorker.Terminate;          // checks Terminated between steps
    FWakeEvent.SetEvent;        // wake the thread if it is idle
    FWorker.WaitFor;
    FWorker.Free;
    FWorker := nil;
  end;

  // ---- 3. Free the context and the model under the lock -----------------
  if (FCtx <> nil) or (FModel <> nil) then
  begin
    EnterCriticalSection(FLock);
    try
      SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
      try
        if FCtx <> nil then
        begin
          _llama_free(FCtx);
          FCtx := nil;
        end;
        if FModel <> nil then
        begin
          _llama_model_free(FModel);
          FModel := nil;
        end;
        FVocab := nil;
      finally
        SetExceptionMask(SavedExMask);
      end;
    finally
      LeaveCriticalSection(FLock);
    end;
  end;

  // ---- 4. Free the pipeline memory --------------------------------------
  FWakeEvent.Free;
  DeleteCriticalSection(FLock);
  FGateKeep := nil;   // drop the interface ref; pending closures keep it alive
  inherited Destroy;
end;

// =============================================================================
// Property setters / status
// =============================================================================

procedure TYutaniLlama.SetInactive(const AReason: string);
begin
  FActive := False;
  FLastError := AReason;
end;

function TYutaniLlama.GetAvailable: Boolean;
begin
  Result := FActive and (FModule <> 0);
end;

procedure TYutaniLlama.SetThreads(const Value: Integer);
begin
  // At least one thread - llama_decode would spin forever with 0.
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

procedure TYutaniLlama.SetTemperature(const Value: Double);
begin
  EnterCriticalSection(FLock);
  try
    if Value < 0 then
      FTemperature := 0
    else
      FTemperature := Value;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TYutaniLlama.SetTopP(const Value: Double);
begin
  EnterCriticalSection(FLock);
  try
    if Value < 0 then
      FTopP := 0
    else if Value > 1 then
      FTopP := 1
    else
      FTopP := Value;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TYutaniLlama.SetTopK(const Value: Integer);
begin
  EnterCriticalSection(FLock);
  try
    if Value < 0 then
      FTopK := 0
    else
      FTopK := Value;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TYutaniLlama.SetMaxTokens(const Value: Integer);
begin
  EnterCriticalSection(FLock);
  try
    if Value < 1 then
      FMaxTokens := 1
    else
      FMaxTokens := Value;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TYutaniLlama.SetSystemPrompt(const Value: string);
begin
  EnterCriticalSection(FLock);
  try
    FSystemPrompt := Value;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TYutaniLlama.Cancel;
begin
  // Atomic flag: Boolean writes are atomic on x86/x64 anyway, but the
  // Interlocked form documents the cross-thread contract explicitly.
  InterlockedExchange(FCancelled, 1);
end;

function TYutaniLlama.Cancelled: Boolean;
begin
  Result := FCancelled <> 0;
end;

// =============================================================================
// Conversation history
// =============================================================================

procedure TYutaniLlama.PrepareHistory(const AUserPrompt, ASystemPrompt: string);
var
  Sys: string;
  N: Integer;
begin
  // Called under the lock. A changed system prompt restarts the
  // conversation; an empty effective system prompt produces no message.
  Sys := ASystemPrompt;
  if Sys = '' then
    Sys := FSystemPrompt;
  if Sys <> FHistorySystem then
  begin
    SetLength(FHistory, 0);
    FHistorySystem := Sys;
    if Sys <> '' then
    begin
      SetLength(FHistory, 1);
      FHistory[0].Role := 'system';
      FHistory[0].Content := Sys;
    end;
  end;
  N := Length(FHistory);
  SetLength(FHistory, N + 1);
  FHistory[N].Role := 'user';
  FHistory[N].Content := AUserPrompt;
end;

procedure TYutaniLlama.CollectMessages(var AMessages: TYutaniLlamaMsgArray);
var
  I: Integer;
begin
  EnterCriticalSection(FLock);
  try
    SetLength(AMessages, Length(FHistory));
    for I := 0 to High(FHistory) do
    begin
      AMessages[I].Role := FHistory[I].Role;
      AMessages[I].Content := FHistory[I].Content;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TYutaniLlama.RememberAssistant(const AText: string);
var
  N: Integer;
begin
  if AText = '' then
    Exit;
  EnterCriticalSection(FLock);
  try
    N := Length(FHistory);
    SetLength(FHistory, N + 1);
    FHistory[N].Role := 'assistant';
    FHistory[N].Content := AText;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

// =============================================================================
// Chat formatting
// =============================================================================

function TYutaniLlama.BuildPromptText(const ATmpl: string;
  const AMessages: TYutaniLlamaMsgArray): string;
var
  I, N, BufCap, Res: Integer;
  CMsgs: array of Tllama_chat_message;
  RolesU8, ContentsU8: array of AnsiString;
  TmplU8: AnsiString;
  Buf: PAnsiChar;
begin
  Result := '';
  N := Length(AMessages);
  if N = 0 then
    Exit;

  // Rare GGUF files ship no chat template - fall back to a plain manual
  // instruction format every model understands reasonably well.
  if ATmpl = '' then
  begin
    for I := 0 to N - 1 do
    begin
      if SameText(AMessages[I].Role, 'system') then
        Result := Result + 'System: ' + AMessages[I].Content + #10
      else if SameText(AMessages[I].Role, 'user') then
        Result := Result + 'User: ' + AMessages[I].Content + #10
      else
        Result := Result + 'Assistant: ' + AMessages[I].Content + #10;
    end;
    Result := Result + 'Assistant:';
    Exit;
  end;

  // Build the C message array; the UTF-8 AnsiStrings must stay alive for
  // the whole call, hence the parallel arrays.
  SetLength(CMsgs, N);
  SetLength(RolesU8, N);
  SetLength(ContentsU8, N);
  for I := 0 to N - 1 do
  begin
    RolesU8[I] := UTF8Encode(AMessages[I].Role);
    ContentsU8[I] := UTF8Encode(AMessages[I].Content);
    CMsgs[I].role := PAnsiChar(RolesU8[I]);
    CMsgs[I].content := PAnsiChar(ContentsU8[I]);
  end;
  TmplU8 := UTF8Encode(ATmpl);

  // The recommended allocation is 2x the total message characters; start
  // there, grow when the first call reports a larger requirement, then
  // re-apply (llama_chat_apply_template returns the FULL needed size).
  BufCap := 4096;
  for I := 0 to N - 1 do
    Inc(BufCap, 2 * (Length(AMessages[I].Role) + Length(AMessages[I].Content)));
  GetMem(Buf, BufCap);
  try
    Res := _llama_chat_apply_template(PAnsiChar(TmplU8),
      Pllama_chat_message(@CMsgs[0]), NativeUInt(N), True, Buf, BufCap);
    if Res > BufCap then
    begin
      FreeMem(Buf);
      BufCap := Res + 64;
      GetMem(Buf, BufCap);
      Res := _llama_chat_apply_template(PAnsiChar(TmplU8),
        Pllama_chat_message(@CMsgs[0]), NativeUInt(N), True, Buf, BufCap);
    end;
    if Res > 0 then
      Result := LlamaBytesToUtf8(Buf, Res);
  finally
    FreeMem(Buf);
  end;
end;

// =============================================================================
// Tokenization / detokenization
// =============================================================================

function TYutaniLlama.TokenizeFormatted(const AText: string;
  var ATokens: Pllama_token): Integer;
var
  Cap, Res: Integer;
  TextU8: AnsiString;
begin
  Result := -1;
  ATokens := nil;
  if AText = '' then
    Exit;

  // add_special = False: the chat template already embeds the special
  // tokens (BOS etc.) when the model needs them - tokenizing with
  // add_special = True would double them. parse_special = True renders
  // embedded control tokens (<|tool_call|>...) as real tokens.
  TextU8 := UTF8Encode(AText);
  Cap := FRealCtxSize + 1024;
  GetMem(ATokens, Cap * SizeOf(llama_token));
  Res := _llama_tokenize(FVocab, PAnsiChar(TextU8), Length(TextU8),
    ATokens, Cap, False, True);
  if Res < 0 then
  begin
    // Buffer too small - llama returns the required count as a negative.
    FreeMem(ATokens);
    Cap := -Res + 64;
    GetMem(ATokens, Cap * SizeOf(llama_token));
    Res := _llama_tokenize(FVocab, PAnsiChar(TextU8), Length(TextU8),
      ATokens, Cap, False, True);
  end;
  if Res < 0 then
  begin
    FreeMem(ATokens);
    ATokens := nil;
    Exit;
  end;
  Result := Res;
end;

function TYutaniLlama.TokenPiece(const AVocab: llama_vocab;
  AToken: llama_token): string;
var
  StackBuf: array[0..255] of AnsiChar;
  BigBuf: PAnsiChar;
  N: Integer;
begin
  Result := '';
  StackBuf[0] := #0;
  N := _llama_token_to_piece(AVocab, AToken, @StackBuf[0], SizeOf(StackBuf), 0, True);
  if N > SizeOf(StackBuf) then
  begin
    // Piece longer than the stack buffer - retry with the reported size.
    GetMem(BigBuf, N + 1);
    try
      N := _llama_token_to_piece(AVocab, AToken, BigBuf, N + 1, 0, True);
      if N > 0 then
        Result := LlamaBytesToUtf8(BigBuf, N);
    finally
      FreeMem(BigBuf);
    end;
  end
  else if N > 0 then
    Result := LlamaBytesToUtf8(@StackBuf[0], N);
end;

// =============================================================================
// Memory / sampler management
// =============================================================================

procedure TYutaniLlama.ClearMemoryState(const ACtx: llama_context);
var
  Mem: llama_memory_t;
begin
  if ACtx = nil then
    Exit;
  // Current releases: llama_get_memory + llama_memory_clear. Older ones:
  // llama_kv_self_clear directly on the context. Probed at load time.
  if Assigned(_llama_get_memory) and Assigned(_llama_memory_clear) then
  begin
    Mem := _llama_get_memory(ACtx);
    if Mem <> nil then
      _llama_memory_clear(Mem, True);
  end
  else if Assigned(_llama_kv_self_clear) then
    _llama_kv_self_clear(ACtx, True);
end;

procedure TYutaniLlama.ClearContext;
var
  Ctx: llama_context;
  SavedExMask: TArithmeticExceptionMask;
begin
  EnterCriticalSection(FLock);
  try
    if FGenerating then
      Exit;   // the worker owns the KV state right now
    Ctx := FCtx;
    // History is rebuilt from the (system prompt) on the next generation.
    SetLength(FHistory, 0);
    FHistorySystem := '';
  finally
    LeaveCriticalSection(FLock);
  end;
  SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
  try
    ClearMemoryState(Ctx);
  finally
    SetExceptionMask(SavedExMask);
  end;
end;

function TYutaniLlama.BuildSamplerChain(ATemp: Double; ATopP: Double;
  ATopK: Integer): llama_sampler;
var
  SParams: Tllama_sampler_chain_params256;
  S: llama_sampler;
begin
  Result := nil;
  FillChar(SParams, SizeOf(SParams), 0);
  SParams := _llama_sampler_chain_default_params();

  Result := _llama_sampler_chain_init(SParams);
  if Result = nil then
    Exit;

  // Temperature <= 0 -> plain greedy; otherwise the standard chain
  // top-k -> top-p -> temp -> dist. The chain owns every member, so ONE
  // llama_sampler_free at the end releases everything.
  if ATemp <= 0 then
  begin
    S := _llama_sampler_init_greedy();
    if S = nil then
    begin
      _llama_sampler_free(Result);
      Result := nil;
      Exit;
    end;
    _llama_sampler_chain_add(Result, S);
  end
  else
  begin
    if ATopK > 0 then
    begin
      S := _llama_sampler_init_top_k(ATopK);
      if S = nil then
      begin
        _llama_sampler_free(Result);
        Result := nil;
        Exit;
      end;
      _llama_sampler_chain_add(Result, S);
    end;
    if (ATopP > 0) and (ATopP < 1) then
    begin
      S := _llama_sampler_init_top_p(Single(ATopP), 1);
      if S = nil then
      begin
        _llama_sampler_free(Result);
        Result := nil;
        Exit;
      end;
      _llama_sampler_chain_add(Result, S);
    end;
    S := _llama_sampler_init_temp(Single(ATemp));
    if S = nil then
    begin
      _llama_sampler_free(Result);
      Result := nil;
      Exit;
    end;
    _llama_sampler_chain_add(Result, S);
    // LLAMA_DIST_ARG: seed on the master line, min_keep on 2025 releases -
    // both accept the same single integer argument without side effects.
    S := _llama_sampler_init_dist(LLAMA_DIST_ARG);
    if S = nil then
    begin
      _llama_sampler_free(Result);
      Result := nil;
      Exit;
    end;
    _llama_sampler_chain_add(Result, S);
  end;
end;

// =============================================================================
// Generation pipeline
// =============================================================================

function TYutaniLlama.TryBeginGeneration(const AUserPrompt,
  ASystemPrompt: string; AAsync: Boolean): Boolean;
begin
  Result := False;
  EnterCriticalSection(FLock);
  try
    if (not GetAvailable) or FGenerating then
      Exit;
    FGenerating := True;
    FCurrentAsync := AAsync;
    PrepareHistory(AUserPrompt, ASystemPrompt);
    InterlockedExchange(FCancelled, 0);
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TYutaniLlama.EndGeneration;
begin
  EnterCriticalSection(FLock);
  try
    FGenerating := False;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TYutaniLlama.GenerateSync(const AUserPrompt: string;
  const ASystemPrompt: string): string;
begin
  Result := '';
  if not TryBeginGeneration(AUserPrompt, ASystemPrompt, False) then
    Exit;
  try
    Result := RunGeneration;
  finally
    EndGeneration;
  end;
end;

procedure TYutaniLlama.GenerateAsync(const AUserPrompt: string;
  const ASystemPrompt: string);
begin
  if not TryBeginGeneration(AUserPrompt, ASystemPrompt, True) then
    Exit;
  // Hand the turn to the worker. The history already contains the user
  // message; a lost wake-up is impossible because the worker always
  // checks FGenerateRequested after its WaitFor timeout.
  FGenerateRequested := True;
  FWakeEvent.SetEvent;
end;

procedure TYutaniLlama.WorkerRun;
var
  SavedExMask: TArithmeticExceptionMask;
begin
  // The worker does every llama.dll call: mask FPU exceptions for the
  // whole loop, exactly like every other C call path in this unit.
  SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
  try
    while (FWorker <> nil) and (not FWorker.Terminated) do
    begin
      // Sleep until a generation request arrives (SetEvent from
      // GenerateAsync), at most 250 ms so shutdown stays snappy.
      FWakeEvent.WaitFor(250);
      if (FWorker = nil) or FWorker.Terminated then
        Break;
      if FGenerateRequested then
      begin
        FGenerateRequested := False;
        try
          RunGeneration;
        finally
          EndGeneration;
        end;
      end;
    end;
  finally
    SetExceptionMask(SavedExMask);
  end;
end;

function TYutaniLlama.RunGeneration: string;
var
  SavedExMask: TArithmeticExceptionMask;
  Ctx: llama_context;
  Vocab: llama_vocab;
  Messages: TYutaniLlamaMsgArray;
  Tmpl: string;
  Formatted: string;
  Tokens: Pllama_token;
  NPrompt, NCtx, StopAt, GenBudget: Integer;
  NBatch, Chunk, P, Res, Generated, TrimCount, I: Integer;
  BatchSafe, BatchRet: Tllama_batch_safe;
  Chain: llama_sampler;
  LastTok: llama_token;
  Piece, FullText: string;
  T0, Elapsed: UInt64;
  Rate: Double;
  Failed: Boolean;
  SnapTemp, SnapTopP: Double;
  SnapTopK, SnapMax: Integer;
begin
  Result := '';

  // Snapshot the context handles AND the settings under the lock:
  // Temperature/TopP/TopK/MaxTokens may be changed from the main thread
  // while this turn runs, and FCtx / FVocab must not be read while the
  // destructor could be freeing them (it is not - the worker is stopped
  // first - but the snapshot makes that invariant explicit).
  EnterCriticalSection(FLock);
  try
    Ctx := FCtx;
    Vocab := FVocab;
    SnapTemp := FTemperature;
    SnapTopP := FTopP;
    SnapTopK := FTopK;
    SnapMax := FMaxTokens;
  finally
    LeaveCriticalSection(FLock);
  end;

  if (Ctx = nil) or (Vocab = nil) then
    Exit;

  FLastError := '';
  Failed := False;
  Chain := nil;
  Tokens := nil;

  SavedExMask := SetExceptionMask(exAllArithmeticExceptions);
  try
    // ---- Chat template ---------------------------------------------------
    Tmpl := '';
    if Assigned(_llama_model_chat_template) then
      Tmpl := LlamaUtf8ToStr(_llama_model_chat_template(FModel, nil));
    CollectMessages(Messages);

    // ---- Format + tokenize + trim until the prompt fits ------------------
    // Budget: prompt + MaxTokens must fit into the context window; the
    // oldest non-system messages are dropped until it does. Long
    // conversations degrade gracefully instead of failing the decode.
    NCtx := Max(256, FRealCtxSize);
    GenBudget := Max(1, Min(SnapMax, NCtx - 64));
    Formatted := '';
    NPrompt := -1;
    Tokens := nil;
    TrimCount := 0;
    while True do
    begin
      Formatted := BuildPromptText(Tmpl, Messages);
      if Tokens <> nil then
      begin
        FreeMem(Tokens);
        Tokens := nil;
      end;
      NPrompt := TokenizeFormatted(Formatted, Tokens);
      if NPrompt <= 0 then
      begin
        EmitError('llama_tokenize failed for the formatted prompt');
        Failed := True;
        Break;
      end;
      if NPrompt + GenBudget <= NCtx then
        Break;
      // Too long: drop the oldest non-system message pair (user+assistant
      // alternate, so dropping one entry keeps the template balanced
      // enough for llama.cpp's tolerant formatter) and retry.
      I := 0;
      if (Length(Messages) > 0) and SameText(Messages[0].Role, 'system') then
        I := 1;
      if Length(Messages) - I <= 1 then
        Break;   // only system + last message left - nothing more to trim
      Delete(Messages, I, 1);
      Inc(TrimCount);
      if TrimCount > 256 then
        Break;
    end;

    if Failed then
      Exit;

    if (Tokens = nil) or (NPrompt + GenBudget > NCtx) then
    begin
      EmitError(Format('Prompt does not fit into the %d-token context ' +
        '(%d prompt tokens)', [NCtx, NPrompt]));
      Failed := True;
      Exit;
    end;

    // ---- Fresh KV state: the full history is re-encoded every turn -------
    ClearMemoryState(Ctx);

    // ---- Prompt decode in chunks of n_batch ------------------------------
    // llama_decode requires each submitted batch to fit n_batch; the
    // llama.cpp examples chunk the prompt the same way. Cancellation is
    // checked between chunks.
    NBatch := 2048;
    if Assigned(_llama_n_batch) then
    begin
      NBatch := Integer(_llama_n_batch(Ctx));
      if NBatch <= 0 then
        NBatch := 2048;
    end;
    P := 0;
    while (P < NPrompt) and (not Cancelled) do
    begin
      Chunk := Min(NBatch, NPrompt - P);
      BatchRet := _llama_batch_get_one(@Tokens^[P], Chunk);
      FillChar(BatchSafe, SizeOf(BatchSafe), 0);
      BatchSafe.Fields := BatchRet.Fields;
      Res := _llama_decode(Ctx, BatchSafe);
      if Res <> 0 then
      begin
        EmitError(Format('llama_decode failed for the prompt (code %d)',
          [Res]));
        Failed := True;
        Break;
      end;
      Inc(P, Chunk);
    end;
    if Failed then
      Exit;

    if Cancelled then
    begin
      EmitComplete('', 0, 0);
      Exit;
    end;

    // ---- Sampler loop ----------------------------------------------------
    Chain := BuildSamplerChain(SnapTemp, SnapTopP, SnapTopK);
    if Chain = nil then
    begin
      EmitError('llama_sampler_chain_init failed');
      Failed := True;
      Exit;
    end;

    // Never sample past the context window: the KV cache holds NPrompt
    // tokens, so at most NCtx - NPrompt new tokens fit.
    StopAt := Max(1, NCtx - NPrompt);
    Generated := 0;
    FullText := '';
    T0 := GetTickCount64;
    while not Cancelled do
    begin
      if Generated >= StopAt then
        Break;   // context window exhausted
      if Generated >= GenBudget then
        Break;   // MaxTokens reached
      LastTok := _llama_sampler_sample(Chain, Ctx, -1);
      if _llama_vocab_is_eog(Vocab, LastTok) then
        Break;
      Piece := TokenPiece(Vocab, LastTok);
      if Piece <> '' then
      begin
        EmitToken(Piece);
        FullText := FullText + Piece;
      end;
      Inc(Generated);

      // Feed the sampled token back (positions are tracked automatically
      // by llama_decode for batch_get_one batches).
      BatchRet := _llama_batch_get_one(@LastTok, 1);
      FillChar(BatchSafe, SizeOf(BatchSafe), 0);
      BatchSafe.Fields := BatchRet.Fields;
      Res := _llama_decode(Ctx, BatchSafe);
      if Res <> 0 then
      begin
        // 1 = no KV slot left (context full) - a graceful stop, not an
        // error. Anything else is reported.
        if Res <> 1 then
        begin
          EmitError(Format('llama_decode failed during generation (code %d)',
            [Res]));
          Failed := True;
        end;
        Break;
      end;
    end;

    Elapsed := GetTickCount64 - T0;
    if Elapsed = 0 then
      Elapsed := 1;
    if Generated > 0 then
      Rate := Generated / (Elapsed / 1000.0)
    else
      Rate := 0;

    RememberAssistant(FullText);
    if not Failed then
      EmitComplete(FullText, Generated, Rate);
    Result := FullText;
  finally
    if Chain <> nil then
      _llama_sampler_free(Chain);
    if Tokens <> nil then
      FreeMem(Tokens);
    SetExceptionMask(SavedExMask);
  end;
end;

// =============================================================================
// Event dispatch
// =============================================================================

procedure TYutaniLlama.QueueEvent(AProc: TProc);
var
  Gate: TYutaniLlamaGate;
  Keep: IInterface;
begin
  Gate := FGateObj;
  Keep := FGateKeep;   // interface ref: the gate outlives the closure
  TThread.Queue(nil,
    procedure
    begin
      if Gate.Dead then
        Exit;   // the wrapper was destroyed - never touch it
      AProc();
    end);
end;

procedure TYutaniLlama.DispatchToken(const AText: string);
begin
  if Assigned(FOnToken) then
    FOnToken(Self, AText);
end;

procedure TYutaniLlama.DispatchComplete(const AText: string; ACount: Integer;
  ARate: Double);
begin
  if Assigned(FOnComplete) then
    FOnComplete(Self, AText, ACount, ARate);
end;

procedure TYutaniLlama.DispatchError(const AMsg: string);
begin
  if Assigned(FOnError) then
    FOnError(Self, AMsg);
end;

procedure TYutaniLlama.EmitToken(const AText: string);
begin
  if AText = '' then
    Exit;
  if FCurrentAsync then
    QueueEvent(procedure begin DispatchToken(AText); end)
  else
    DispatchToken(AText);
end;

procedure TYutaniLlama.EmitComplete(const AText: string; ACount: Integer;
  ARate: Double);
begin
  if FCurrentAsync then
    QueueEvent(procedure begin DispatchComplete(AText, ACount, ARate); end)
  else
    DispatchComplete(AText, ACount, ARate);
end;

procedure TYutaniLlama.EmitError(const AMsg: string);
begin
  FLastError := AMsg;
  if FCurrentAsync then
    QueueEvent(procedure begin DispatchError(AMsg); end)
  else
    DispatchError(AMsg);
end;

end.
