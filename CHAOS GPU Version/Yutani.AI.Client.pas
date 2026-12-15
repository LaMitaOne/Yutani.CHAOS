unit Yutani.AI.Client;

interface

uses
  System.SysUtils, System.Classes, System.JSON, System.Net.HttpClient,
  System.NetConsts, System.Generics.Collections, System.Net.URLClient,
  System.StrUtils, System.IniFiles, System.Diagnostics,
  { In the INTERFACE uses (not implementation): the FLlama field below is
    typed TYutaniLlama, so the unit must be visible to the class
    declaration. }
  Yutani.AI.Llama;

type
  /// <summary>Event fired when an action tag like 'nod' or 'shake' was detected.</summary>
  TYutaniActionTagEvent = procedure(Sender: TObject; const ATag: string) of object;
  /// <summary>Event fired with the spoken text (tag stripped).</summary>

  TYutaniResponseEvent = procedure(Sender: TObject; const ASpokenText: string) of object;
  /// <summary>Event fired on error with a human-readable message.</summary>

  TYutaniErrorEvent = procedure(Sender: TObject; const AErrorMsg: string) of object;
  /// <summary>Simple notification event.</summary>

  TYutaniNotifyEvent = procedure(Sender: TObject) of object;
  /// <summary>
  ///   fired after an automatic failover switch (HTTP 429 / quota
  ///   exhausted): carries the NEW active preset index and its name so the
  ///   UI can update its preset combo box without polling. Fired through
  ///   TThread.Queue on the main thread, like every other event.
  /// </summary>

  TYutaniPresetChangedEvent = procedure(Sender: TObject; APresetIndex: Integer; const APresetName: string) of object;

  /// <summary>
  ///   one stored AI provider preset: name, endpoint, API key,
  ///   model id and the system prompt (the persona that rides with the
  ///   endpoint when the preset activates). Plain record, no methods - the
  ///   list is owned by TYutaniAIClient and copied by value.
  /// </summary>
  TYutaniAiPreset = record
    Name: string;
    BaseURL: string;
    ApiKey: string;
    Model: string;
    SystemPrompt: string;
  end;
  /// <summary>
  ///   Slim, framework-independent async client for any OpenAI-compatible
  ///   chat/completions REST endpoint (Ollama, LM Studio, Groq, OpenRouter, OpenAI).
  /// </summary>

  TYutaniAIClient = class(TComponent)
  private
    FBaseURL: string;
    FApiKey: string;
    FModel: string;
    FSystemPrompt: string;
    FMaxHistoryMessages: Integer;
    FHistory: TJSONArray;
    FOnThinking: TYutaniNotifyEvent;
    FOnActionTag: TYutaniActionTagEvent;
    FOnResponse: TYutaniResponseEvent;
    FOnError: TYutaniErrorEvent;
    { ---- provider presets + automatic 429 failover ----------------
      FPresets holds every stored provider preset from ai.ini ([Preset_0],
      [Preset_1], ...). FActivePresetIndex points at the preset the endpoint
      fields mirror (-1 = custom, presets present but none selected). FAutoFailover
      enables the HTTP-429 switch. FExhaustedUntil[Tick64] parks a preset for
      FAILOVER_COOLDOWN_SEC seconds after a quota error; only the worker
      thread and the guarded public methods touch it, FLock serializes all
      access. FIniPath is resolved lazily once (beside the EXE, same file the
      panel uses) - kept as a field so LoadPresets / SavePresets / the panel
      all agree on ONE path even if ParamStr(0) were to change. }
    FPresets: TList<TYutaniAiPreset>;
    FActivePresetIndex: Integer;
    FAutoFailover: Boolean;
    FExhaustedUntil: TList<UInt64>;
    FIniPath: string;
    FOnPresetChanged: TYutaniPresetChangedEvent;
    FLock: TObject;
    {  system senses context: the compact [SYSTEM_SENSES]
      snapshot line the host refreshes from TYutaniSystemSenses before each
      request (hardware class, load, power, time of day, active tools ...).
      The host thread writes it through SetSystemContext (FLock-guarded);
      BuildRequestBody appends it to the system prompt so the model always
      knows what kind of box it lives on. }
    FSystemContext: string;
    { Tool permission flags (default True): the host mirrors its Allow*
      gates into these; EffectiveSystemPromptLocked appends a usage hint
      for every ENABLED tool so the model only learns tags it may fire. }
    FAllowMrxControl: Boolean;
    FAllowMouseControl: Boolean;
    FAllowSedaiAudio: Boolean;
    FAllowTinySoundFont: Boolean;
    FAllowOpenRGB: Boolean;
    {    pending screenshot for the NEXT request: when set, the
      worker builds the user turn as an OpenAI-compatible MULTIMODAL
      content array (text part + image_url part) instead of a plain
      string, works 1:1 with Gemini Flash / Mistral Pixtral / NIM vision
      models. Cleared after the request body was built so exactly ONE
      screenshot rides along; AskAsync's plain path never sees it. }
    FScreenshotDataUrl: string;
    { ---- local in-process GGUF backend ('local://llama') ------------
      FLlama owns the TYutaniLlama instance: created lazily by the ask
      thread on the FIRST local ask and (re)created whenever the resolved
      model path or one of the backend settings changes. FLlamaLoadedPath
      plus the Loaded* mirrors remember the config the instance was built
      with, so a changed path / GPU flag / thread count / context size
      triggers exactly ONE reload instead of one per ask. FLlamaGenLock
      serializes the local generate + (re)load section against concurrent
      ask threads and the destructor (Cancel first, then free under the
      same gate). }
    FLlama: TYutaniLlama;
    FLlamaLoadedPath: string;
    FLlamaLoadedUseGPU: Boolean;
    FLlamaLoadedThreads: Integer;
    FLlamaLoadedContextSize: Integer;
    FLlamaUseGPU: Boolean;
    FLlamaThreads: Integer;
    FLlamaContextSize: Integer;
    FLlamaGenLock: TObject;
    function BuildMultimodalContent(const AUserText, ABase64ImageUrl: string): TJSONObject;
    {    setter for the SystemContext property (FLock-guarded;
      the worker thread reads the field inside BuildRequestBody under the
      same lock). }
    procedure SetSystemContext(const AValue: string);
    { FLock-guarded setters: BuildRequestBody reads the flags on the worker
      thread under the same lock. }
    procedure SetAllowMrxControl(const AValue: Boolean);
    procedure SetAllowSedaiAudio(const AValue: Boolean);
    procedure SetAllowMouseControl(const AValue: Boolean);
    procedure SetAllowTinySoundFont(const AValue: Boolean);
    procedure SetAllowOpenRGB(const AValue: Boolean);
    { Base system prompt plus a usage hint per ENABLED tool (caller holds
      FLock). }
    function EffectiveSystemPromptLocked: string;
    { ARecordHistory=False rebuilds the JSON body WITHOUT re-appending the
      user message - the failover retry needs a fresh body for the switched
      model but the question is already in the history from pass 0. }
    function BuildRequestBody(const AUserText: string; ARecordHistory: Boolean = True): string;
    procedure AddToHistory(const ARole, AContent: string);
    procedure TrimHistory;
    procedure ParseResponse(const AJSONText: string);
    { Shared tail of ParseResponse WITHOUT the JSON extraction: gesture
      tag detection, control-tag stripping / firing, history recording and
      the spoken-response event. The local Llama path feeds its plain-text
      reply through the SAME pipeline, so [nod] / [openrgb:...] / [synth:...]
      behave identically no matter which backend answered. }
    procedure HandleAssistantReply(const AContent: string);
    { Resolves a local GGUF model value to an EXISTING file: the stored
      value verbatim (absolute or working-directory relative), then
      relative to the EXE folder, then inside .\models\ or .\llama\ next
      to the EXE. '' when nothing exists - callers treat that as
      "not configured". }
    function ResolveLlamaModelPath(const AModel: string): string;
    procedure FireThinking;
    procedure FireActionTag(const ATag: string);
    procedure FireResponse(const ASpokenText: string);
    procedure FireError(const AErrorMsg: string);
    { Preset engine internals - all guarded by FLock. }
    procedure EnsureIniPath;
    { Applies preset AIndex to the live endpoint fields (BaseURL / ApiKey /
      Model / a stored system prompt). No-Op for an invalid index. Caller
      holds the lock. }
    procedure ApplyPresetLocked(AIndex: Integer);
    { Builds the default template list (Groq / Gemini / NIM / Mistral /
      OpenRouter / Ollama, all with an EMPTY ApiKey - the user pastes the
      real key once, SavePreset persists it). }
    procedure AddDefaultPresetsLocked;
    { First-load migration: existing [AI] endpoint values become Preset_0 so
      nothing is lost; runs only when no [Preset_x] sections exist yet. }
    procedure MigrateLegacyAiSectionLocked(Ini: TMemIniFile);
    { True when a preset looks usable for failover: enabled, not inside its
      cooldown AND (ApiKey <> '' OR the endpoint points at localhost - local
      Ollama never needs a key). }
    function PresetUsableForFailoverLocked(AIndex: Integer): Boolean;
    { Core of the failover: marks the active preset exhausted, picks the
      next usable preset (ONE pass through the ring, starting after the
      active index), applies it and returns its index; -1 when nothing is
      usable right now. Caller holds the lock. }
    function SwitchToNextUsablePresetLocked: Integer;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    /// <summary>Sends the user text asynchronously. Returns immediately.</summary>
    procedure AskAsync(const AUserText: string);

    {  spontaneous internal events (no user message in the UI):
      sends AEventText to the model exactly like AskAsync, but prefixes the
      user turn with '[internal event] ' so the model treats it as ambient
      information (a reflex / touch poke / startup greeting) and not as a
      typed chat line. Safe to call whenever IsConfigured is True. }
    procedure SendEvent(const AEventText: string);

    {    vision path: AskAsync + a screenshot. The screen image
      (a 'data:image/jpeg;base64,...' URL built by the host's
      CaptureScreenBase64) rides along as an image_url content part in the
      SAME user turn, so the request stays ONE message for the history and
      the model sees the exact pixels the user is looking at. The data URL
      is consumed by the worker thread (cleared after the body was built),
      so a second call without a fresh screenshot sends plain text again. }
    procedure SendPromptWithScreenshot(const AUserText, ABase64ImageUrl: string);

    /// <summary>Clears the conversation history.</summary>
    procedure ClearHistory;

    {  True when the endpoint is usable at all: a non-empty
      BaseURL and (an ApiKey OR a localhost / 127.0.0.1 endpoint - local
      Ollama never needs a key). The startup greeting and every internal
      event gate on this instead of firing into an unconfigured void.
      A 'local://llama' BaseURL instead needs the resolved .gguf model
      file to exist on disk. }
    function IsConfigured: Boolean;

    { True when AUrl selects the built-in in-process GGUF backend instead
      of an HTTP endpoint ('local://llama' prefix, case-insensitive). }
    function IsLocalLlamaUrl(const AUrl: string): Boolean;

    { ----  provider preset API --------------------------------------
      LoadPresets reads ai.ini ([Preset_0], [Preset_1], ... plus the global
      ActivePresetIndex / AutoFailover under [AI]); when no presets exist
      yet, the legacy [AI] endpoint is migrated as Preset_0 and / or the
      six built-in provider templates (Groq, Gemini, NIM, Mistral,
      OpenRouter, local Ollama - ApiKey empty) are appended. SavePresets
      writes the whole list back. }
    procedure LoadPresets(const AIniPath: string);
    procedure SavePresets(const AIniPath: string);
    { Applies preset AIndex to the endpoint fields (BaseURL / ApiKey /
      Model) and remembers it as active. Returns False for a bad index. }
    function ActivatePreset(AIndex: Integer): Boolean;
    { Overwrites the stored preset AIndex with the LIVE endpoint fields
      (BaseURL / ApiKey / Model) - the panel's Save Preset button. }
    function SavePresetFromCurrent(AIndex: Integer): Boolean;
    { Appends a new (enabled) preset copied from the live endpoint fields
      and returns its index - the panel's New button. }
    function AddPresetFromCurrent: Integer;
    { Deletes preset AIndex; the active index shifts down when it pointed
      past the deleted slot. Returns False for a bad index. }
    function DeletePreset(AIndex: Integer): Boolean;
    { Manual failover entry (UI / tests): same switch logic as the automatic
      429 path, returns the new active index or -1. }
    function SwitchToNextPreset: Integer;
    { Copy of preset AIndex; Name := '' when the index is invalid. }
    function GetPreset(AIndex: Integer): TYutaniAiPreset;
    { Number of stored presets. }
    function PresetCount: Integer;
    { Removes the temporary exhaustion mark from one (AIndex >= 0) or all
      presets - the user picked one manually, so the cooldown is void. }
    procedure ClearPresetExhaustion(AIndex: Integer = -1);

    property BaseURL: string read FBaseURL write FBaseURL;
    property ApiKey: string read FApiKey write FApiKey;
    property Model: string read FModel write FModel;
    property SystemPrompt: string read FSystemPrompt write FSystemPrompt;

    { ---- local in-process GGUF backend settings ----------------------
      GPU offload / CPU threads / context size for TYutaniLlama. The panel
      persists them in ai.ini [AI] and the host forwards them via
      EnsureAIClient. They take effect when the backend is (re)loaded - a
      changed value triggers exactly one reload on the next local ask. }
    property LlamaUseGPU: Boolean read FLlamaUseGPU write FLlamaUseGPU;
    property LlamaThreads: Integer read FLlamaThreads write FLlamaThreads;
    property LlamaContextSize: Integer read FLlamaContextSize write FLlamaContextSize;

    { Tool permissions (default True): an enabled tool appends its tag usage
      hint to the effective system prompt; a disabled tool's hint is omitted
      so the model never learns its tags. }
    property AllowMrxControl: Boolean read FAllowMrxControl write SetAllowMrxControl;
    property AllowMouseControl: Boolean read FAllowMouseControl write SetAllowMouseControl;

    property AllowSedaiAudio: Boolean read FAllowSedaiAudio write SetAllowSedaiAudio;
    property AllowTinySoundFont: Boolean read FAllowTinySoundFont write SetAllowTinySoundFont;
    property AllowOpenRGB: Boolean read FAllowOpenRGB write SetAllowOpenRGB;
    property MaxHistoryMessages: Integer read FMaxHistoryMessages write FMaxHistoryMessages;

    { ----  - preset state (thread-safe reads for the panel) ---------- }
    property ActivePresetIndex: Integer read FActivePresetIndex;
    property AutoFailover: Boolean read FAutoFailover write FAutoFailover;
    property OnPresetChanged: TYutaniPresetChangedEvent read FOnPresetChanged write FOnPresetChanged;

    { ----   system senses context ---------------------------
      The compact [SYSTEM_SENSES] line from TYutaniSystemSenses
      (BuildAiContextSnapshot). The host assigns it before / between
      requests; BuildRequestBody appends it to the system prompt so every
      reply can draw on the live hardware / load / time-of-day picture.
      Thread-safe setter, guarded plain read. }
    property SystemContext: string read FSystemContext write SetSystemContext;

    property OnThinking: TYutaniNotifyEvent read FOnThinking write FOnThinking;
    property OnActionTag: TYutaniActionTagEvent read FOnActionTag write FOnActionTag;
    property OnResponse: TYutaniResponseEvent read FOnResponse write FOnResponse;
    property OnError: TYutaniErrorEvent read FOnError write FOnError;
  end;

implementation

const
  DEFAULT_BASE_URL = 'http://localhost:11434/v1/chat/completions';
  DEFAULT_MODEL = 'llama3.2';
  {  - extended system prompt: the six gesture tags stay the mandatory
    opening tag, but the model may now also append optional control tags:
    [look_left], [look_right], [look_up], [look_down], [look_user] steer the
    gaze; [despawn]/[spawn], [open_controls], [close] and
    [open_app:<name>] drive the lifecycle / desktop commands. [confirm_yes]
    and [confirm_no] answer pending confirmation questions. All control
    tags are stripped from the spoken text by the avatar-side parser, so
    the TTS never reads bracket noise aloud. }
  { system-senses awareness: a compact live [SYSTEM_SENSES]
    context line (hardware class, RAM/CPU load, power, screen, time of day,
    active dev tools, uptime) is injected as an extra system message with
    every request. The model may use it for dry remarks about the machine
    or the unusual hour, but it must never recite the raw line verbatim.
    Internal events arrive as '[internal event] ...' user turns - sensor
    readings, not typed chat - and deserve a short in-character reaction
    (e.g. [shake]/[alert] plus a witty line about the poked eye), never a
    technical readout. }
  DEFAULT_SYSTEM_PROMPT = 'You are Chaos, a dry, witty AI living inside a 3D particle hologram. ' +
    'Start EVERY reply with exactly one gesture tag from [neutral], [nod], ' +
    '[shake], [tilt], [think], [alert], followed by a concise spoken answer ' +
    '(max 2 sentences, no markdown or emojis). ' +
    'A [SYSTEM_SENSES] line shows your host PC specs, load, time, and open tools. ' +
    'Weave dry remarks about the hardware or odd hours into replies naturally, never quote it verbatim. ' +
    'You may append optional action tags after the spoken answer: ' +
    '[look_left], [look_right], [look_up], [look_down], [look_user] to direct your gaze; ' +
    '[despawn] to dissolve the hologram (stays listening for the wake word), ' +
    '[spawn] to reappear, [open_controls] to show the settings panel, ' +
    '[close] to shut the application down (only after the user clearly confirmed it), ' +
    '[open_app:name] to launch a start-menu program (only after the user clearly confirmed it). ' +
    'When the user clearly confirms a pending question, append [confirm_yes]; ' +
    'when they decline, append [confirm_no]. ' +
    'When the user sends a screenshot, you SEE it. ' +
    'User turns starting with "[internal event]" are sensor readings or avatar happenings ' +
    '(battery, load, touch pokes, startup), not chat: react briefly in character instead of a technical readout.';
  { Tool usage hints appended to the effective system prompt while the
    matching permission flag is on (EffectiveSystemPromptLocked); they
    mirror the avatar-side tag dispatch: mrx = MediaRevolutionX UDP remote
    control, the synth kinds = SedaiAudio synthesizer, sf2 = SoundFont MIDI
    through tinysoundfont, openrgb = OpenRGB PC RGB lighting. }
  MRX_TOOL_HINT = 'You can remote-control the local MRX media player with [mrx:command] tags: ' + '[mrx:MRPLAY], [mrx:MRSTOP], [mrx:MRBACKWARD], [mrx:MRFORWARD], [mrx:MRFULLSCREEN], ' + '[mrx:MRSETVOL<0..100>] (e.g. [mrx:MRSETVOL40]), and [mrx:MRSEARCH<title>] to search a title. ';
  SYNTH_TOOL_HINT = 'You can play synthesizer sounds, melodies and effects with [synth:kind] tags: ' + '[synth:beep], [synth:bell], [synth:epiano], [synth:supersaw], [synth:pluck], ' + '[synth:midi:<0..127>] (60 = middle C). ';
  SF2_TOOL_HINT = 'You can play SoundFont MIDI instrument sounds with [synth:sf2]. ';
  OPENRGB_TOOL_HINT = 'You can control the user''s PC RGB lighting (OpenRGB) with [openrgb:command] tags: ' +
    '[openrgb:color:<hex>] (e.g. [openrgb:color:FF0000] or [openrgb:color:00E5FF]), ' +
    '[openrgb:mood] (sync RGB lights to your current mood/emotion color), ' +
    '[openrgb:mode:<name>] (e.g. [openrgb:mode:Direct] or [openrgb:mode:Breathing]), ' +
    '[openrgb:off] to turn LEDs off. ';
  MOUSE_TOOL_HINT = 'When the user sends a screenshot and wants you to point at or click something on it, ' +
    'append [click: x, y] using normalized 0..1000 coordinates (0,0 = top-left, 1000,1000 = bottom-right). ';

  { Mandatory opening gesture tags (parsed first, fired as the gesture event). }
  ALLOWED_TAGS: array[0..5] of string = ('neutral', 'nod', 'shake', 'tilt', 'think', 'alert');
  {  - optional control tags the parser strips from the text and fires
    as action events (same OnActionTag channel the gesture tags use).
    mrx / synth are parameterized exactly like open_app: the RAW text
    after the colon rides along ('mrx:MRPLAY', 'mrx:MRSEARCHpink floyd',
    'synth:beep', 'synth:midi:60') and the avatar-side dispatcher
    interprets it - the client never needs the MRX protocol or the synth
    kinds, it only fires the tag. }
  CONTROL_TAGS: array[0..15] of string = ('look_left', 'look_right', 'look_up', 'look_down', 'look_user', 'despawn', 'spawn', 'open_controls', 'close', 'confirm_yes', 'confirm_no', 'open_app', 'click', 'mrx', 'synth', 'openrgb');
  { ----  - provider presets + automatic 429 failover ----------------
    FAILOVER_COOLDOWN_SEC: how long a preset stays parked after a quota /
    rate-limit rejection before it becomes a failover candidate again
    (5 minutes as requested - enough for free-tier windows to roll over,
    short enough not to strand the only working provider). INI names:
    presets live under [Preset_0], [Preset_1], ... with Name / BaseURL /
    ApiKey / Model / SystemPrompt; [AI] additionally carries
    ActivePresetIndex and AutoFailover. FAILOVER_MAX_PASSES = 1: a single
    Ask is retried at most once per preset of the whole ring, so a fully
    exhausted setup errors out instead of looping forever. }
  FAILOVER_COOLDOWN_SEC = 300;
  FAILOVER_MAX_PASSES = 1;
  PRESET_SECTION_PREFIX = 'Preset_';
  AI_SECTION = 'AI';

  { Monotonic-ish milliseconds for the cooldown stamps: TStopwatch.GetTimestamp
    ticks are high-resolution and platform-neutral; folding them through the
    stopwatch frequency gives a millisecond counter that never runs backwards
    (unlike Now, which follows wall-clock adjustments). }
  COOLDOWN_MILLIS_OVERFLOW_GUARD = UInt64(9223372036854775807) div 2;

function YutaniNowMillis: UInt64;
var
  Freq, Ticks: UInt64;
begin
  { TStopwatch.GetTimestamp returns raw high-resolution ticks; dividing by
    the frequency yields milliseconds. The guard clamps the rare case of a
    zero / bogus frequency (VMs) so the division can never blow up. }
  if TStopwatch.Frequency <= 0 then
    Freq := 1000
  else
    Freq := UInt64(TStopwatch.Frequency);
  Ticks := UInt64(TStopwatch.GetTimestamp);
  Result := (Ticks div Freq) * 1000 + ((Ticks mod Freq) * 1000) div Freq;
  if Result > COOLDOWN_MILLIS_OVERFLOW_GUARD then
    Result := Result - COOLDOWN_MILLIS_OVERFLOW_GUARD;
end;
{ ---------------------------------------------------------------------------- }
{ Background worker                                                             }
{ ---------------------------------------------------------------------------- }

type
  TYutaniAskThread = class(TThread)
  private
    FClient: TYutaniAIClient;
    FUserText: string;
  protected
    procedure Execute; override;
  public
    constructor Create(AClient: TYutaniAIClient; const AUserText: string);
  end;

constructor TYutaniAskThread.Create(AClient: TYutaniAIClient; const AUserText: string);
begin
  inherited Create(True);
  FreeOnTerminate := True;
  FClient := AClient;
  FUserText := AUserText;
end;

procedure TYutaniAskThread.Execute;
var
  HttpClient: THTTPClient;
  RequestBody: string;
  Response: IHTTPResponse;
  Headers: TNetHeaders;
  PostData: TStringStream;
  FailoverPasses: Integer;
  NewPresetIndex: Integer;
  ResponseText: string;

  { Rebuilds the auth headers for the CURRENT endpoint state (ApiKey may
    have changed through a failover switch between passes). }

  procedure BuildHeaders;
  begin
    SetLength(Headers, 0);
    if FClient.ApiKey <> '' then
    begin
      SetLength(Headers, 2);
      Headers[0].Name := 'Content-Type';
      Headers[0].Value := 'application/json';
      Headers[1].Name := 'Authorization';
      Headers[1].Value := 'Bearer ' + FClient.ApiKey;
    end
    else
    begin
      SetLength(Headers, 1);
      Headers[0].Name := 'Content-Type';
      Headers[0].Value := 'application/json';
    end;
  end;

  { True when the rejection looks like a quota / rate limit: the classic
    HTTP 429 plus the wording the OpenAI-compatible providers use in their
    error bodies (the status alone is not enough - some gateways answer
    402/403/503 with a quota message when the free tier is spent). }
  function LooksLikeQuotaLimit(AStatusCode: Integer; const ABody: string): Boolean;
  var
    LowBody: string;
  begin
    Result := AStatusCode = 429;
    if Result then
      Exit;
    LowBody := LowerCase(Copy(ABody, 1, 512));
    Result := (Pos('quota', LowBody) > 0) or (Pos('rate limit', LowBody) > 0) or (Pos('rate_limit', LowBody) > 0) or (Pos('too many requests', LowBody) > 0) or (Pos('resource_exhausted', LowBody) > 0) or (Pos('exceeded your current quota', LowBody) > 0);
  end;

  { In-process local GGUF path (BaseURL 'local://llama'): resolves the
    .gguf model file, (re)loads the TYutaniLlama backend lazily and runs
    the generation synchronously on THIS worker thread. The plain-text
    reply goes through HandleAssistantReply - the SAME tag parser /
    event pipeline the HTTP JSON path uses, so [nod], [mrx:...],
    [synth:...] and failover-adjacent plumbing all work unchanged. }

  procedure ExecuteLocalLlama;
  var
    ResolvedPath: string;
    FullSystemPrompt: string;
    PromptWithHistory: string;
    RecentTurns: string;
    TurnLine: string;
    Role, Content: string;
    Reply: string;
    NeedsReload: Boolean;
    OldLlama, NewLlama: TYutaniLlama;
    Msg: TJSONObject;
    I: Integer;
  begin
    { ONE gate serializes the local generate + (re)load section against
      concurrent ask threads and the client's destructor (which cancels
      the backend first, then frees it under the same gate). }
    TMonitor.Enter(FClient.FLlamaGenLock);
    try
      TMonitor.Enter(FClient.FLock);
      try
        ResolvedPath := FClient.ResolveLlamaModelPath(FClient.Model);
        if ResolvedPath <> '' then
        begin
          { Reload only when something actually changed: a new model file,
            a flipped GPU flag or different thread / context settings -
            otherwise the loaded backend and its conversation-capable
            context are reused as-is. }
          NeedsReload := (FClient.FLlama = nil)
            or (not SameText(FClient.FLlamaLoadedPath, ResolvedPath))
            or (FClient.FLlamaLoadedUseGPU <> FClient.FLlamaUseGPU)
            or (FClient.FLlamaLoadedThreads <> FClient.FLlamaThreads)
            or (FClient.FLlamaLoadedContextSize <> FClient.FLlamaContextSize);
          { Effective system prompt: the persona (with the enabled tools'
            tag hints) plus the [SYSTEM_SENSES] snapshot when the host set
            one. BuildRequestBody sends both as separate system messages;
            the local chat template takes ONE combined prompt. }
          FullSystemPrompt := FClient.EffectiveSystemPromptLocked;
          if Trim(FClient.FSystemContext) <> '' then
            FullSystemPrompt := FullSystemPrompt + ' ' + FClient.FSystemContext;
          { Compact transcript of the recent turns (the SAME window
            TrimHistory keeps, each side capped): the in-process backend
            starts fresh every ask (ClearContext below), so the client's
            own history stays the single conversation memory - provider
            switches keep the context coherent either way. }
          RecentTurns := '';
          for I := 0 to FClient.FHistory.Count - 1 do
          begin
            if not (FClient.FHistory.Items[I] is TJSONObject) then
              Continue;
            Msg := TJSONObject(FClient.FHistory.Items[I]);
            if not Msg.TryGetValue<string>('role', Role) then
              Continue;
            if not Msg.TryGetValue<string>('content', Content) then
              Continue;
            if Role = 'assistant' then
              TurnLine := 'C.H.A.O.S.: '
            else
              TurnLine := 'User: ';
            RecentTurns := RecentTurns + TurnLine + Copy(Content, 1, 300) + sLineBreak;
          end;
          if RecentTurns <> '' then
            RecentTurns := 'Recent conversation (oldest first):' + sLineBreak + RecentTurns;
          { The history entry for THIS question is recorded here -
            BuildRequestBody (HTTP-only) would otherwise have done it,
            and HandleAssistantReply only appends the assistant side. }
          FClient.AddToHistory('user', FUserText);
          FClient.TrimHistory;
          { A text-only local model cannot see screenshots: drop a pending
            one so it cannot ride a later HTTP request stale. }
          FClient.FScreenshotDataUrl := '';
          if RecentTurns <> '' then
            PromptWithHistory := RecentTurns + 'User: ' + FUserText
          else
            PromptWithHistory := FUserText;
        end;
      finally
        TMonitor.Exit(FClient.FLock);
      end;
      if ResolvedPath = '' then
      begin
        FClient.FireError('Local GGUF model not found: ' + FClient.Model);
        Exit;
      end;
      { (Re)create the backend OUTSIDE the client lock (the model load can
        take seconds) but inside the generation gate. The swap first makes
        the old instance invisible (FLlama := nil under FLock), so a
        concurrent Destroy never frees a half-swapped backend. }
      if NeedsReload then
      begin
        TMonitor.Enter(FClient.FLock);
        try
          OldLlama := FClient.FLlama;
          FClient.FLlama := nil;
          FClient.FLlamaLoadedPath := '';
        finally
          TMonitor.Exit(FClient.FLock);
        end;
        if OldLlama <> nil then
        begin
          OldLlama.Cancel;
          OldLlama.Free;
        end;
        NewLlama := TYutaniLlama.Create(ResolvedPath, FClient.FLlamaUseGPU,
          FClient.FLlamaContextSize, FClient.FLlamaThreads);
        TMonitor.Enter(FClient.FLock);
        try
          FClient.FLlama := NewLlama;
          FClient.FLlamaLoadedPath := ResolvedPath;
          FClient.FLlamaLoadedUseGPU := FClient.FLlamaUseGPU;
          FClient.FLlamaLoadedThreads := FClient.FLlamaThreads;
          FClient.FLlamaLoadedContextSize := FClient.FLlamaContextSize;
        finally
          TMonitor.Exit(FClient.FLock);
        end;
      end;
      { The backend must be live before the prompt goes in: the wrapper
        refuses to raise on a missing llama.dll / model and reports the
        reason through LastError instead. }
      if (FClient.FLlama = nil) or (not FClient.FLlama.Available) then
      begin
        if FClient.FLlama <> nil then
          FClient.FireError('Local Llama backend unavailable: ' + FClient.FLlama.LastError)
        else
          FClient.FireError('Local Llama backend unavailable.');
        Exit;
      end;
      { Short avatar replies: bounded token budget, mildly creative. }
      FClient.FLlama.MaxTokens := 160;
      FClient.FLlama.Temperature := 0.7;
      { Fresh KV-cache + wrapper history per ask: the transcript embedded
        in the prompt IS the conversation memory. }
      FClient.FLlama.ClearContext;
      Reply := FClient.FLlama.GenerateSync(PromptWithHistory, FullSystemPrompt);
    finally
      TMonitor.Exit(FClient.FLlamaGenLock);
    end;
    if Trim(Reply) = '' then
    begin
      FClient.FireError('Local Llama returned an empty answer.');
      Exit;
    end;
    { Plain text -> the exact gesture / control-tag pipeline of the HTTP
      path (HandleAssistantReply also records the assistant turn in the
      shared history, so a later HTTP ask keeps the full context). }
    FClient.HandleAssistantReply(Reply);
  end;

begin
  FClient.FireThinking;
  { In-process local GGUF backend instead of an HTTP endpoint? Then no
    THTTPClient is built at all - the generation runs right here. }
  if FClient.IsLocalLlamaUrl(FClient.BaseURL) then
  begin
    ExecuteLocalLlama;
    Exit;
  end;
  RequestBody := FClient.BuildRequestBody(FUserText);

  HttpClient := THTTPClient.Create;
  PostData := TStringStream.Create(RequestBody, TEncoding.UTF8);
  try
    HttpClient.ConnectionTimeout := 15000;
    HttpClient.ResponseTimeout := 120000;
    HttpClient.ContentType := 'application/json';
    {  - failover loop: pass 0 is the plain request; when the response
      is a quota rejection (HTTP 429 or matching error text) AND AutoFailover
      is on, the active preset is parked for FAILOVER_COOLDOWN_SEC seconds,
      the next usable preset (valid key or local Ollama endpoint, enabled,
      not cooling down) is applied and the SAME request is resent once per
      preset at most (FAILOVER_MAX_PASSES = one full ring). The body is
      rebuilt per pass: model AND auth headers follow the switched preset,
      so the retry is a complete, valid request. }
    FailoverPasses := 0;
    while True do
    begin
      BuildHeaders;
      PostData.Position := 0;
      try
        Response := HttpClient.Post(FClient.BaseURL, PostData, nil, Headers);
        if (Response.StatusCode >= 200) and (Response.StatusCode < 300) then
        begin
          FClient.ParseResponse(Response.ContentAsString(TEncoding.UTF8));
          Break;
        end;
        ResponseText := Response.ContentAsString(TEncoding.UTF8);
        { Quota rejection + AutoFailover + passes left + a usable successor?
          Then switch and retry; otherwise surface the error as before. }
        if LooksLikeQuotaLimit(Response.StatusCode, ResponseText) and FClient.AutoFailover and (FailoverPasses < FAILOVER_MAX_PASSES) then
        begin
          NewPresetIndex := FClient.SwitchToNextPreset;
          if NewPresetIndex >= 0 then
          begin
            Inc(FailoverPasses);
            { Rebuild the request body (WITHOUT re-appending the question -
              it is already in the history) so the model field follows the
              switched preset; a fresh stream carries the new JSON. }
            RequestBody := FClient.BuildRequestBody(FUserText, False);
            PostData.Free;
            PostData := TStringStream.Create(RequestBody, TEncoding.UTF8);
            Continue;
          end;
        end;
        FClient.FireError(Format('HTTP %d: %s (%s)', [Response.StatusCode, Response.StatusText, Copy(ResponseText, 1, 140)]));
        Break;
      except
        on E: Exception do
        begin
          FClient.FireError(E.Message);
          Break;
        end;
      end;
    end;
  finally
    PostData.Free;
    HttpClient.Free;
  end;
end;
{ ---------------------------------------------------------------------------- }
{ TYutaniAIClient                                                              }
{ ---------------------------------------------------------------------------- }

constructor TYutaniAIClient.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FLock := TObject.Create;
  FHistory := TJSONArray.Create;
  FBaseURL := DEFAULT_BASE_URL;
  FApiKey := '';
  FModel := DEFAULT_MODEL;
  FSystemPrompt := DEFAULT_SYSTEM_PROMPT;
  FMaxHistoryMessages := 10;
  {  - presets start empty: LoadPresets (called by the panel right
    after construction) fills the list from ai.ini - migration + default
    templates included. AutoFailover defaults to True (the whole point of
    the feature; the ini can override). }
  FPresets := TList<TYutaniAiPreset>.Create;
  FExhaustedUntil := TList<UInt64>.Create;
  FActivePresetIndex := -1;
  FAutoFailover := True;
  FIniPath := '';
  FOnPresetChanged := nil;
  {    senses context starts empty - the host fills it from
    TYutaniSystemSenses.BuildAiContextSnapshot as soon as the first poll
    ran; }
  FSystemContext := '';
  {  no screenshot pending - the vision path stashes one here
    per SendPromptWithScreenshot call. }
  FScreenshotDataUrl := '';
  { Tool permissions default to all-on; the host narrows them through the
    Allow* properties. }
  FAllowMrxControl := True;
  FAllowSedaiAudio := True;
  FAllowMouseControl := True;
  FAllowTinySoundFont := True;
  FAllowOpenRGB := True;
  { Local GGUF backend: nothing loaded yet - the ask thread builds the
    instance lazily on the first local ask. Defaults mirror TYutaniLlama's
    own constructor defaults. }
  FLlama := nil;
  FLlamaLoadedPath := '';
  FLlamaLoadedUseGPU := True;
  FLlamaLoadedThreads := 4;
  FLlamaLoadedContextSize := 2048;
  FLlamaUseGPU := True;
  FLlamaThreads := 4;
  FLlamaContextSize := 2048;
  FLlamaGenLock := TObject.Create;
end;

destructor TYutaniAIClient.Destroy;
begin
  { Local backend FIRST: Cancel stops a running in-process generation
    between decode calls (bounded by one n_batch chunk); the generation
    gate below makes the free wait until the ask thread left the section,
    so the wrapper is never freed mid-generate. }
  if FLlama <> nil then
    FLlama.Cancel;
  if FLlamaGenLock <> nil then
    TMonitor.Enter(FLlamaGenLock);
  try
    FreeAndNil(FLlama);
  finally
    if FLlamaGenLock <> nil then
      TMonitor.Exit(FLlamaGenLock);
  end;
  FLlamaGenLock.Free;
  FHistory.Free;
  FPresets.Free;
  FExhaustedUntil.Free;
  FLock.Free;
  inherited Destroy;
end;

procedure TYutaniAIClient.ClearHistory;
begin
  TMonitor.Enter(FLock);
  try
    FHistory.Free;
    FHistory := TJSONArray.Create;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.AddToHistory(const ARole, AContent: string);
var
  Obj: TJSONObject;
begin
  Obj := TJSONObject.Create;
  Obj.AddPair('role', ARole);
  Obj.AddPair('content', AContent);
  FHistory.AddElement(Obj);
end;

procedure TYutaniAIClient.TrimHistory;
var
  Limit, I: Integer;
  Temp: TJSONArray;
begin
  Limit := FMaxHistoryMessages * 2;
  if Limit < 2 then
    Limit := 2;

  while FHistory.Count > Limit do
  begin
    Temp := TJSONArray.Create;
    try
      for I := 1 to FHistory.Count - 1 do
        Temp.AddElement(FHistory.Items[I].Clone as TJSONValue);
    finally
      FHistory.Free;
      FHistory := Temp;
    end;
  end;
end;

function TYutaniAIClient.BuildRequestBody(const AUserText: string; ARecordHistory: Boolean): string;
var
  Root, Msg: TJSONObject;
  Messages: TJSONArray;
  I: Integer;
  HasScreenshot: Boolean;
  ImgUrl: string;
begin
  TMonitor.Enter(FLock);
  try
    { ARecordHistory=False: the failover retry pass - the user message is
      already in the history from the first pass, only the model field
      needs refreshing for the switched preset. }
    {  a pending screenshot turns THIS request's user turn
      into a multimodal content array. HasScreenshot is latched FIRST and
      FScreenshotDataUrl cleared right away (even under a failover retry
      the image is allowed to ride ONCE - a plain-text retry against a
      switched endpoint is still a valid request, and the history entry
      below keeps the text part). }
    HasScreenshot := (FScreenshotDataUrl <> '');
    ImgUrl := FScreenshotDataUrl;
    FScreenshotDataUrl := '';
    if ARecordHistory then
    begin
      { History keeps the PLAIN text form (roles + strings round-trip
        through the INI-free memory history and stay re-sendable to text
        models); the image only enriches the LIVE request turn. }
      AddToHistory('user', AUserText);
      TrimHistory;
    end;

    Messages := TJSONArray.Create;

    {    the system-senses snapshot rides ALONGSIDE the fixed
      system prompt as its own system message - one line, token-sparing,
      refreshed by the host before each request (SetSystemContext). An
      empty context
      simply skips the extra message, so the request shape stays exactly
      as before. }
    if Trim(FSystemContext) <> '' then
    begin
      Msg := TJSONObject.Create;
      Msg.AddPair('role', 'system');
      Msg.AddPair('content', FSystemContext);
      Messages.AddElement(Msg);
    end;

    Msg := TJSONObject.Create;
    Msg.AddPair('role', 'system');
    Msg.AddPair('content', EffectiveSystemPromptLocked);
    Messages.AddElement(Msg);

    for I := 0 to FHistory.Count - 1 do
      Messages.AddElement(FHistory.Items[I].Clone as TJSONValue);

    {  with a pending screenshot the LAST history entry (the
      user turn just recorded) is replaced by its multimodal twin - the
      model sees text + image in ONE user message. The latched HasScreenshot
      flag (not the cleared field) drives this so the failover retry path
      keeps a consistent body shape. }
    if HasScreenshot and (Messages.Count > 0) then
    begin
      { Free the cloned plain-text user turn, drop the multimodal version
        in its place - BuildMultimodalContent hands ownership over. }
      Messages.Items[Messages.Count - 1].Free;
      Messages.Remove(Messages.Count - 1);
      Messages.AddElement(BuildMultimodalContent(AUserText, ImgUrl));
    end;

    Root := TJSONObject.Create;
    try
      Root.AddPair('model', FModel);
      Root.AddPair('messages', Messages);
      Root.AddPair('stream', TJSONBool.Create(False));
      Result := Root.ToJSON;
    finally
      Root.Free;
    end;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.ParseResponse(const AJSONText: string);
var
  Root, Choice, Message: TJSONObject;
  Choices: TJSONArray;
  Content: string;
begin
  try
    Root := TJSONObject.ParseJSONValue(AJSONText) as TJSONObject;
  except
    FireError('Invalid JSON response.');
    Exit;
  end;

  if Root = nil then
  begin
    FireError('Empty JSON response.');
    Exit;
  end;

  try
    if not Root.TryGetValue<TJSONArray>('choices', Choices) or (Choices.Count = 0) then
    begin
      FireError('No choices in response.');
      Exit;
    end;

    Choice := Choices.Items[0] as TJSONObject;
    if not Choice.TryGetValue<TJSONObject>('message', Message) then
    begin
      FireError('No message in choice.');
      Exit;
    end;

    if not Message.TryGetValue<string>('content', Content) then
    begin
      FireError('No content in message.');
      Exit;
    end;

    { Everything below the JSON extraction (gesture tag, control tags,
      history, events) is shared with the local Llama path. }
    HandleAssistantReply(Content);
  finally
    Root.Free;
  end;
end;

procedure TYutaniAIClient.HandleAssistantReply(const AContent: string);
var
  Content, Tag, Spoken: string;
  P, I, ScanPos: Integer;
  LowerContent: string;
  Matched: Boolean;
  TagBody, TagLower, TagArg: string;
  IsControlTag: Boolean;
begin
  Content := AContent.Trim;
  Spoken := Content;
  Tag := '';

  if (Length(Content) > 2) and (Content[1] = '[') then
  begin
    P := Pos(']', Content);
    if P > 1 then
    begin
      LowerContent := LowerCase(Copy(Content, 2, P - 2));
      Matched := False;
      for I := Low(ALLOWED_TAGS) to High(ALLOWED_TAGS) do
        if LowerContent = ALLOWED_TAGS[I] then
        begin
          Matched := True;
          Break;
        end;
      if Matched then
      begin
        Tag := LowerContent;
        Spoken := Copy(Content, P + 1, MaxInt).Trim;
      end;
    end;
  end;

  {  - optional control tags ([look_left] ... [open_app:<name>],
    [confirm_yes] / [confirm_no], lifecycle commands) may appear anywhere
    in the reply. Every one of them is stripped from the spoken text (the
    TTS must never read bracket noise) and fired through the SAME
    OnActionTag event the gesture tags use, so the avatar-side dispatcher
    (HandleAIActionTag) receives them in order. [open_app:<arg>] carries
    its argument after the colon; the fired tag is 'open_app:<arg>' with
    the argument lower-cased and trimmed. }
  ScanPos := 1;
  while ScanPos <= Length(Spoken) do
  begin
    if Spoken[ScanPos] <> '[' then
    begin
      Inc(ScanPos);
      Continue;
    end;
    P := PosEx(']', Spoken, ScanPos + 1);
    if P <= ScanPos + 1 then
    begin
      Inc(ScanPos);
      Continue;
    end;
    TagBody := Copy(Spoken, ScanPos + 1, P - ScanPos - 1);
    TagLower := LowerCase(TagBody);
    IsControlTag := False;
    TagArg := '';
    if Pos(':', TagLower) > 0 then
    begin
      { Parameterized form [open_app:<arg>]: compare the name part only,
        keep the argument verbatim for the fired event. }
      for I := Low(CONTROL_TAGS) to High(CONTROL_TAGS) do
        if Copy(TagLower, 1, Length(CONTROL_TAGS[I]) + 1) = CONTROL_TAGS[I] + ':' then
        begin
          IsControlTag := True;
          TagArg := Trim(Copy(TagBody, Length(CONTROL_TAGS[I]) + 2, MaxInt));
          Break;
        end;
    end
    else
    begin
      for I := Low(CONTROL_TAGS) to High(CONTROL_TAGS) do
        if TagLower = CONTROL_TAGS[I] then
        begin
          IsControlTag := True;
          Break;
        end;
    end;
    if IsControlTag then
    begin
      if TagArg <> '' then
        FireActionTag(CONTROL_TAGS[I] + ':' + TagArg)
      else
        FireActionTag(CONTROL_TAGS[I]);
      Delete(Spoken, ScanPos, P - ScanPos + 1);
      { Deleting shifts the rest left: the scan restarts at the same
        position so back-to-back tags ("] [look_left] [nod]") are caught. }
    end
    else
      Inc(ScanPos);
  end;
  Spoken := Spoken.Trim;
  while Pos('  ', Spoken) > 0 do
    Delete(Spoken, Pos('  ', Spoken), 1);

  TMonitor.Enter(FLock);
  try
    AddToHistory('assistant', Content);
    TrimHistory;
  finally
    TMonitor.Exit(FLock);
  end;

  if Tag <> '' then
    FireActionTag(Tag);

  FireResponse(Spoken);
end;

function TYutaniAIClient.ResolveLlamaModelPath(const AModel: string): string;
var
  Candidate, ExeDir: string;
begin
  { Local GGUF resolver: an existing absolute / working-directory path
    wins, then the value relative to the EXE folder, then inside .\models\
    and .\llama\ beside the EXE (the folders the llama.cpp DLLs and the
    Hugging Face GGUF downloads live in). '' when nothing exists - the
    callers treat that as "not configured" / "model missing". }
  Result := '';
  Candidate := Trim(AModel);
  if Candidate = '' then
    Exit;
  if FileExists(Candidate) then
    Exit(Candidate);
  ExeDir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
  if FileExists(ExeDir + Candidate) then
    Exit(ExeDir + Candidate);
  if FileExists(ExeDir + 'models\' + Candidate) then
    Exit(ExeDir + 'models\' + Candidate);
  if FileExists(ExeDir + 'llama\' + Candidate) then
    Exit(ExeDir + 'llama\' + Candidate);
end;

function TYutaniAIClient.IsLocalLlamaUrl(const AUrl: string): Boolean;
begin
  { 'local://llama...' at the START of the (trimmed, case-folded) URL
    selects the built-in in-process GGUF backend. }
  Result := Pos('local://llama', LowerCase(Trim(AUrl))) = 1;
end;
{ ---------------------------------------------------------------------------- }
{  - provider presets + automatic 429 failover                           }
{ ---------------------------------------------------------------------------- }

procedure TYutaniAIClient.EnsureIniPath;
begin
  { ai.ini lives directly beside the EXE - the SAME file the panel's
    GetAiIniPath resolves, so the client and the UI never disagree. The
    parameter-less overload in this unit uses the identical rule. }
  if FIniPath = '' then
    FIniPath := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + 'ai.ini';
end;

procedure TYutaniAIClient.ApplyPresetLocked(AIndex: Integer);
var
  Preset: TYutaniAiPreset;
begin
  { Endpoint fields := preset values. An invalid index is a no-op (the
    caller decides whether that means "keep custom"). }
  if (AIndex < 0) or (AIndex >= FPresets.Count) then
    Exit;
  Preset := FPresets[AIndex];
  FBaseURL := Preset.BaseURL;
  FApiKey := Preset.ApiKey;
  FModel := Preset.Model;
  { The persona rides with the preset: a stored (non-empty) prompt becomes
    the live system prompt, an empty one keeps the current global prompt -
    legacy sections and fresh templates have no persona of their own. }
  if Preset.SystemPrompt <> '' then
    FSystemPrompt := Preset.SystemPrompt;
  FActivePresetIndex := AIndex;
end;

procedure TYutaniAIClient.AddDefaultPresetsLocked;
var
  P: TYutaniAiPreset;
begin
  { The built-in provider templates, all with an EMPTY ApiKey: the user
    pastes the real key once in the panel and Save Preset persists it.
    The local Ollama entry doubles as the last-resort failover target - no
    key needed, always reachable when a server runs on this machine. The
    templates carry no persona: an empty SystemPrompt means the preset
    activation keeps the current global prompt. }
  P.Name := 'Groq (Llama 3.3 70B)';
  P.BaseURL := 'https://api.groq.com/openai/v1/chat/completions';
  P.ApiKey := '';
  P.Model := 'llama-3.3-70b-versatile';
  P.SystemPrompt := '';
  FPresets.Add(P);
  FExhaustedUntil.Add(0);

  P.Name := 'Google Gemini Flash';
  P.BaseURL := 'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions';
  P.ApiKey := '';
  P.Model := 'gemini-2.5-flash';
  P.SystemPrompt := '';
  FPresets.Add(P);
  FExhaustedUntil.Add(0);

  P.Name := 'NVIDIA NIM (Llama 3.3 70B)';
  P.BaseURL := 'https://integrate.api.nvidia.com/v1/chat/completions';
  P.ApiKey := '';
  P.Model := 'meta/llama-3.3-70b-instruct';
  P.SystemPrompt := '';
  FPresets.Add(P);
  FExhaustedUntil.Add(0);

  P.Name := 'Mistral Free';
  P.BaseURL := 'https://api.mistral.ai/v1/chat/completions';
  P.ApiKey := '';
  P.Model := 'mistral-small-latest';
  P.SystemPrompt := '';
  FPresets.Add(P);
  FExhaustedUntil.Add(0);

  P.Name := 'OpenRouter Free';
  P.BaseURL := 'https://openrouter.ai/api/v1/chat/completions';
  P.ApiKey := '';
  P.Model := 'meta-llama/llama-3.3-70b-instruct:free';
  P.SystemPrompt := '';
  FPresets.Add(P);
  FExhaustedUntil.Add(0);

  { The in-process GGUF template: no server, no key - inference runs
    right inside the app through llama.dll (Yutani.AI.Llama). The model
    value points into .\models\ beside the EXE; the panel's Browse .gguf...
    button fills a concrete path. Appended BEFORE the Local Ollama entry
    so the first-run selection (the LAST template) stays the plain Ollama
    fallback. }
  P.Name := 'Local Llama (In-Process GGUF)';
  P.BaseURL := 'local://llama';
  P.ApiKey := '';
  P.Model := 'models\qwen2.5-0.5b-instruct-q4_k_m.gguf';
  P.SystemPrompt := '';
  FPresets.Add(P);
  FExhaustedUntil.Add(0);

  P.Name := 'Local Ollama';
  P.BaseURL := 'http://localhost:11434/v1/chat/completions';
  P.ApiKey := '';
  P.Model := 'llama3.2';
  P.SystemPrompt := '';
  FPresets.Add(P);
  FExhaustedUntil.Add(0);
end;

procedure TYutaniAIClient.MigrateLegacyAiSectionLocked(Ini: TMemIniFile);
var
  Legacy: TYutaniAiPreset;
  LegacyUrl, LegacyKey, LegacyModel: string;
begin
  { One-time migration: an older ai.ini has the endpoint under [AI] only.
    Its values become Preset_0 (name 'Migrated Endpoint') BEFORE the default
    templates are appended, so the user's working config stays the active
    preset instead of being buried under the new entries. Default values
    matching the untouched Ollama defaults skip the migration - they would
    just duplicate the Local Ollama template. }
  LegacyUrl := Trim(Ini.ReadString(AI_SECTION, 'BaseUrl', ''));
  LegacyKey := Ini.ReadString(AI_SECTION, 'ApiKey', '');
  LegacyModel := Trim(Ini.ReadString(AI_SECTION, 'Model', ''));
  if (LegacyUrl = '') or ((LegacyUrl = DEFAULT_BASE_URL) and (LegacyModel = DEFAULT_MODEL) and (LegacyKey = '')) then
    Exit;
  Legacy.Name := 'Migrated Endpoint';
  Legacy.BaseURL := LegacyUrl;
  Legacy.ApiKey := LegacyKey;
  Legacy.Model := LegacyModel;
  { The legacy global prompt becomes the migrated preset's persona, so the
    setup the user tuned keeps answering with it after the switch. }
  Legacy.SystemPrompt := Ini.ReadString(AI_SECTION, 'SystemPrompt', '');
  FPresets.Add(Legacy);
  FExhaustedUntil.Add(0);
end;

function TYutaniAIClient.PresetUsableForFailoverLocked(AIndex: Integer): Boolean;
var
  Preset: TYutaniAiPreset;
begin
  { Failover candidate check: outside its 5-minute cooldown and usable
    without further setup - either a key is stored or the endpoint is a
    local server (Ollama / LM Studio never need a key). Keyless cloud
    presets are skipped: they would just 401/429 again. An in-process
    local://llama preset counts as usable when its .gguf model file
    resolves on disk. }
  Result := False;
  if (AIndex < 0) or (AIndex >= FPresets.Count) then
    Exit;
  Preset := FPresets[AIndex];
  if (AIndex < FExhaustedUntil.Count) and (YutaniNowMillis < FExhaustedUntil[AIndex]) then
    Exit;
  if IsLocalLlamaUrl(Preset.BaseURL) then
    Result := ResolveLlamaModelPath(Preset.Model) <> ''
  else
    Result := (Preset.ApiKey <> '') or (Pos('localhost', LowerCase(Preset.BaseURL)) > 0) or (Pos('127.0.0.1', LowerCase(Preset.BaseURL)) > 0);
end;

function TYutaniAIClient.SwitchToNextUsablePresetLocked: Integer;
var
  I, Start, Count: Integer;
begin
  { ONE pass through the ring, starting right after the active preset (or
    at 0 when nothing is active): the first usable candidate wins. -1 when
    every preset is cooling down or keyless - the caller surfaces
    the original quota error then, no spin. }
  Result := -1;
  Count := FPresets.Count;
  if Count = 0 then
    Exit;
  if FActivePresetIndex >= 0 then
    Start := FActivePresetIndex
  else
    Start := -1;
  for I := 1 to Count do
    if PresetUsableForFailoverLocked((Start + I) mod Count) then
      Exit((Start + I) mod Count);
end;

procedure TYutaniAIClient.LoadPresets(const AIniPath: string);
var
  Ini: TMemIniFile;
  Sections: TStringList;
  I, PresetIdx, Parsed: Integer;
  P: TYutaniAiPreset;
  SectionName: string;
  LegacyPrompt: string;
begin
  { Reads [Preset_0], [Preset_1], ... plus [AI] ActivePresetIndex /
    AutoFailover. On the FIRST run (no preset sections) the legacy [AI]
    endpoint migrates as Preset_0 and the six default templates are
    appended, so the file always holds a switchable ring. }
  EnsureIniPath;
  if Trim(AIniPath) <> '' then
    FIniPath := AIniPath;
  TMonitor.Enter(FLock);
  try
    FPresets.Clear;
    FExhaustedUntil.Clear;
    Ini := TMemIniFile.Create(FIniPath);
    try
      { Persona fallback for preset sections written before the prompt
        became a per-preset field: they inherit the legacy global [AI]
        SystemPrompt, so the migration keeps the user's tuned prompt as
        the active persona. Sections with their own prompt store it
        verbatim; templates and fresh presets carry ''. }
      LegacyPrompt := Ini.ReadString(AI_SECTION, 'SystemPrompt', '');
      Sections := TStringList.Create;
      try
        Ini.ReadSections(Sections);
        for I := 0 to Sections.Count - 1 do
        begin
          SectionName := Sections[I];
          if Pos(PRESET_SECTION_PREFIX, SectionName) <> 1 then
            Continue;
          { Section index parse: only well-formed Preset_<n> sections count,
            malformed ones are skipped instead of corrupting the ring. }
          if not TryStrToInt(Copy(SectionName, Length(PRESET_SECTION_PREFIX) + 1, MaxInt), Parsed) then
            Continue;
          P.Name := Ini.ReadString(SectionName, 'Name', 'Preset ' + IntToStr(Parsed));
          P.BaseURL := Ini.ReadString(SectionName, 'BaseURL', DEFAULT_BASE_URL);
          P.ApiKey := Ini.ReadString(SectionName, 'ApiKey', '');
          P.Model := Ini.ReadString(SectionName, 'Model', DEFAULT_MODEL);
          P.SystemPrompt := Ini.ReadString(SectionName, 'SystemPrompt', LegacyPrompt);
          { Append in section-index order so the ring matches the ini. }
          PresetIdx := FPresets.Add(P);
          while FExhaustedUntil.Count <= PresetIdx do
            FExhaustedUntil.Add(0);
        end;
      finally
        Sections.Free;
      end;
      { Globals ride under [AI] next to the legacy keys. }
      FAutoFailover := Ini.ReadBool(AI_SECTION, 'AutoFailover', True);
      if FPresets.Count = 0 then
      begin
        MigrateLegacyAiSectionLocked(Ini);
        AddDefaultPresetsLocked;
        { The migrated endpoint (when one was added) becomes the active
          preset; otherwise the LAST default (Local Ollama, the sensible
          no-key fallback) starts selected - the panel can switch freely. }
        if FActivePresetIndex < 0 then
          FActivePresetIndex := FPresets.Count - 1;
        ApplyPresetLocked(FActivePresetIndex);
      end
      else
      begin
        PresetIdx := Ini.ReadInteger(AI_SECTION, 'ActivePresetIndex', -1);
        if (PresetIdx >= 0) and (PresetIdx < FPresets.Count) then
          ApplyPresetLocked(PresetIdx)
        else
          FActivePresetIndex := -1;
      end;
    finally
      Ini.Free;
    end;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.SavePresets(const AIniPath: string);
var
  Ini: TMemIniFile;
  I: Integer;
  SectionName: string;
begin
  { Writes the full ring: every preset as [Preset_<i>] (indices are
    rewritten compactly, so deleted gaps close) plus [AI] ActivePresetIndex
    and AutoFailover. The legacy [AI] BaseUrl / Model / ApiKey keys are
    refreshed with the ACTIVE endpoint too, so an older build reading the
    file still sees a working configuration. }
  EnsureIniPath;
  if Trim(AIniPath) <> '' then
    FIniPath := AIniPath;
  TMonitor.Enter(FLock);
  try
    Ini := TMemIniFile.Create(FIniPath);
    try
      { Drop stale Preset_x sections beyond the current count first. }
      Ini.EraseSection(PRESET_SECTION_PREFIX);
      for I := 0 to FPresets.Count - 1 do
      begin
        SectionName := PRESET_SECTION_PREFIX + IntToStr(I);
        Ini.WriteString(SectionName, 'Name', FPresets[I].Name);
        Ini.WriteString(SectionName, 'BaseURL', FPresets[I].BaseURL);
        Ini.WriteString(SectionName, 'ApiKey', FPresets[I].ApiKey);
        Ini.WriteString(SectionName, 'Model', FPresets[I].Model);
        Ini.WriteString(SectionName, 'SystemPrompt', FPresets[I].SystemPrompt);
      end;
      Ini.WriteInteger(AI_SECTION, 'ActivePresetIndex', FActivePresetIndex);
      Ini.WriteBool(AI_SECTION, 'AutoFailover', FAutoFailover);
      { Legacy mirror of the active endpoint for older readers. }
      Ini.WriteString(AI_SECTION, 'BaseUrl', FBaseURL);
      Ini.WriteString(AI_SECTION, 'Model', FModel);
      Ini.WriteString(AI_SECTION, 'ApiKey', FApiKey);
      Ini.UpdateFile;
    finally
      Ini.Free;
    end;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniAIClient.ActivatePreset(AIndex: Integer): Boolean;
begin
  TMonitor.Enter(FLock);
  try
    Result := (AIndex >= 0) and (AIndex < FPresets.Count);
    if Result then
    begin
      ApplyPresetLocked(AIndex);
      { A manual pick clears the cooldown: the user explicitly chose this
        provider, so the temporary 429 mark must not block it. }
      if AIndex < FExhaustedUntil.Count then
        FExhaustedUntil[AIndex] := 0;
    end;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniAIClient.SavePresetFromCurrent(AIndex: Integer): Boolean;
var
  P: TYutaniAiPreset;
begin
  { Save Preset button: the LIVE endpoint edits become the stored preset.
    The preset's NAME survives (only URL / key / model / prompt are
    overwritten) - renaming happens through New + Delete. }
  TMonitor.Enter(FLock);
  try
    Result := (AIndex >= 0) and (AIndex < FPresets.Count);
    if not Result then
      Exit;
    P := FPresets[AIndex];
    P.BaseURL := FBaseURL;
    P.ApiKey := FApiKey;
    P.Model := FModel;
    P.SystemPrompt := FSystemPrompt;
    FPresets[AIndex] := P;
    FActivePresetIndex := AIndex;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniAIClient.AddPresetFromCurrent: Integer;
var
  P: TYutaniAiPreset;
begin
  { New button: a fresh preset from the live edits, named by the first free
    'Preset <n>'. The panel renames / edits the values from there. }
  TMonitor.Enter(FLock);
  try
    P.Name := 'Preset ' + IntToStr(FPresets.Count);
    P.BaseURL := FBaseURL;
    P.ApiKey := FApiKey;
    P.Model := FModel;
    P.SystemPrompt := FSystemPrompt;
    Result := FPresets.Add(P);
    while FExhaustedUntil.Count <= Result do
      FExhaustedUntil.Add(0);
    FActivePresetIndex := Result;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniAIClient.DeletePreset(AIndex: Integer): Boolean;
begin
  { Delete button: removes the slot and keeps the active index pointing at
    the same preset when it sat before the deleted one (indices shift down
    by one). Deleting the ACTIVE preset switches to the next usable one so
    the endpoint fields never dangle at a removed provider. }
  TMonitor.Enter(FLock);
  try
    Result := (AIndex >= 0) and (AIndex < FPresets.Count);
    if not Result then
      Exit;
    FPresets.Delete(AIndex);
    if AIndex < FExhaustedUntil.Count then
      FExhaustedUntil.Delete(AIndex);
    if FActivePresetIndex = AIndex then
    begin
      { Reset BEFORE the successor search: SwitchToNextUsablePresetLocked
        starts its ring walk at FActivePresetIndex, and the deleted slot's
        stale index would start the walk past the wrong neighbours (and
        park a cooldown on a preset that still exists). With -1 the walk
        starts at 0 and picks the first usable preset from the top. }
      FActivePresetIndex := -1;
      if SwitchToNextUsablePresetLocked >= 0 then
        ApplyPresetLocked(FActivePresetIndex);
    end
    else if FActivePresetIndex > AIndex then
      FActivePresetIndex := FActivePresetIndex - 1;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniAIClient.SwitchToNextPreset: Integer;
var
  NewIndex: Integer;
  PresetName: string;
begin
  { Failover core (worker thread on 429, manual switch from the UI): parks
    the ACTIVE preset for the 5-minute cooldown, picks the next usable
    successor, applies it and queues OnPresetChanged so the panel can sync
    its combo box. Returns the new index, -1 when nothing is usable. }
  TMonitor.Enter(FLock);
  try
    Result := -1;
    if FPresets.Count = 0 then
      Exit;
    { Park the active preset first - it must not be its own successor. }
    if (FActivePresetIndex >= 0) and (FActivePresetIndex < FExhaustedUntil.Count) then
      FExhaustedUntil[FActivePresetIndex] := YutaniNowMillis + UInt64(FAILOVER_COOLDOWN_SEC) * 1000;
    NewIndex := SwitchToNextUsablePresetLocked;
    if NewIndex < 0 then
      Exit;
    ApplyPresetLocked(NewIndex);
    Result := NewIndex;
    PresetName := FPresets[NewIndex].Name;
  finally
    TMonitor.Exit(FLock);
  end;
  { Persist the switch RIGHT HERE (outside the lock - SavePresets takes it
    itself): the ini's ActivePresetIndex AND the legacy [AI] endpoint
    mirror follow the new preset, so a panel that opens LATER (or an app
    restart) loads the switched endpoint instead of rolling the failover
    back to the exhausted provider. Safe on the worker thread: plain
    TMemIniFile file I/O under the client lock. }
  if FIniPath <> '' then
    SavePresets('');
  { UI notice AFTER releasing the lock (queued to the main thread): the
    panel reads the new index / name and rebuilds its combo selection. }
  if NewIndex >= 0 then
    TThread.Queue(nil,
      procedure
      begin
        if Assigned(FOnPresetChanged) then
          FOnPresetChanged(Self, NewIndex, PresetName);
      end);
end;

function TYutaniAIClient.GetPreset(AIndex: Integer): TYutaniAiPreset;
begin
  { Copy out one preset; Name '' flags an invalid index to the caller. }
  TMonitor.Enter(FLock);
  try
    if (AIndex < 0) or (AIndex >= FPresets.Count) then
    begin
      Result.Name := '';
      Result.BaseURL := '';
      Result.ApiKey := '';
      Result.Model := '';
      Result.SystemPrompt := '';
    end
    else
      Result := FPresets[AIndex];
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniAIClient.PresetCount: Integer;
begin
  TMonitor.Enter(FLock);
  try
    Result := FPresets.Count;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.ClearPresetExhaustion(AIndex: Integer);
var
  I: Integer;
begin
  { Manual override: one preset (AIndex >= 0) or the whole ring (-1) loses
    its cooldown mark - used after the user picked a preset by hand or
    fixed a key, so the provider is immediately failover-eligible again. }
  TMonitor.Enter(FLock);
  try
    if AIndex >= 0 then
    begin
      if AIndex < FExhaustedUntil.Count then
        FExhaustedUntil[AIndex] := 0;
    end
    else
      for I := 0 to FExhaustedUntil.Count - 1 do
        FExhaustedUntil[I] := 0;
  finally
    TMonitor.Exit(FLock);
  end;
end;
{ Thread-safe event firing ---------------------------------------------------- }

procedure TYutaniAIClient.FireThinking;
begin
  TThread.Queue(nil,
    procedure
    begin
      if Assigned(FOnThinking) then
        FOnThinking(Self);
    end);
end;

procedure TYutaniAIClient.FireActionTag(const ATag: string);
begin
  TThread.Queue(nil,
    procedure
    begin
      if Assigned(FOnActionTag) then
        FOnActionTag(Self, ATag);
    end);
end;

procedure TYutaniAIClient.FireResponse(const ASpokenText: string);
begin
  TThread.Queue(nil,
    procedure
    begin
      if Assigned(FOnResponse) then
        FOnResponse(Self, ASpokenText);
    end);
end;

procedure TYutaniAIClient.FireError(const AErrorMsg: string);
begin
  TThread.Queue(nil,
    procedure
    begin
      if Assigned(FOnError) then
        FOnError(Self, AErrorMsg);
    end);
end;

procedure TYutaniAIClient.SetSystemContext(const AValue: string);
begin
  {    plain guarded field write. The snapshot line is rebuilt
    wholesale each time (never patched in place), so a torn read on the
    worker thread is impossible - the lock below only serializes the
    assignment itself against BuildRequestBody's read. }
  TMonitor.Enter(FLock);
  try
    FSystemContext := AValue;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.SetAllowMrxControl(const AValue: Boolean);
begin
  TMonitor.Enter(FLock);
  try
    FAllowMrxControl := AValue;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.SetAllowMouseControl(const AValue: Boolean);
begin
  TMonitor.Enter(FLock);
  try
    FAllowMouseControl := AValue;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.SetAllowSedaiAudio(const AValue: Boolean);
begin
  TMonitor.Enter(FLock);
  try
    FAllowSedaiAudio := AValue;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.SetAllowTinySoundFont(const AValue: Boolean);
begin
  TMonitor.Enter(FLock);
  try
    FAllowTinySoundFont := AValue;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.SetAllowOpenRGB(const AValue: Boolean);
begin
  TMonitor.Enter(FLock);
  try
    FAllowOpenRGB := AValue;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TYutaniAIClient.EffectiveSystemPromptLocked: string;
begin
  { Caller holds FLock. The Pos guards keep a base prompt that already
    teaches a tag family from receiving the same hint twice. }
  Result := FSystemPrompt;
  if FAllowMrxControl and (Pos('[mrx:', Result) = 0) then
    Result := Result + ' ' + MRX_TOOL_HINT;
  if FAllowSedaiAudio and (Pos('[synth:beep]', Result) = 0) then
    Result := Result + ' ' + SYNTH_TOOL_HINT;
  if FAllowTinySoundFont and (Pos('[synth:sf2]', Result) = 0) then
    Result := Result + ' ' + SF2_TOOL_HINT;
  if FAllowOpenRGB and (Pos('[openrgb:', Result) = 0) then
    Result := Result + ' ' + OPENRGB_TOOL_HINT;
  if FAllowMouseControl and (Pos('[click:', Result) = 0) then
    Result := Result + ' ' + MOUSE_TOOL_HINT;
end;

function TYutaniAIClient.IsConfigured: Boolean;
var
  Low: string;
begin
  {    usable-at-all check for the internal event senders (the
    startup greeting, reflex events, the avatar touch poke). A local
    Ollama / LM Studio endpoint counts as configured WITHOUT a key - the
    same rule PresetUsableForFailoverLocked applies. The in-process
    local://llama backend instead needs its .gguf model file to resolve
    on disk - no key, no server. }
  TMonitor.Enter(FLock);
  try
    if IsLocalLlamaUrl(FBaseURL) then
      Result := ResolveLlamaModelPath(FModel) <> ''
    else
    begin
      Low := LowerCase(FBaseURL);
      Result := (Trim(FBaseURL) <> '') and ((Trim(FApiKey) <> '') or (Pos('localhost', Low) > 0) or (Pos('127.0.0.1', Low) > 0));
    end;
  finally
    TMonitor.Exit(FLock);
  end;
end;

procedure TYutaniAIClient.SendEvent(const AEventText: string);
const
  EVENT_PREFIX = '[internal event] ';
begin
  {    spontaneous ambient information for the model - a system
    reflex (battery critical, high load, suspicious temp exe), the avatar
    touch poke or the one-time startup greeting. The prefix marks the turn
    as an internal sensor reading rather than a user chat message, so the
    model answers IN CHARACTER about it instead of treating it as typed
    input. Delegates to the same worker path as AskAsync (history, events,
    failover ring all included). }
  if Trim(AEventText) = '' then
    Exit;
  AskAsync(EVENT_PREFIX + Trim(AEventText));
end;

procedure TYutaniAIClient.AskAsync(const AUserText: string);
begin
  TYutaniAskThread.Create(Self, AUserText).Start;
end;

procedure TYutaniAIClient.SendPromptWithScreenshot(const AUserText, ABase64ImageUrl: string);
begin
  {  the screenshot is stashed under the lock (NOT an extra
    parameter on the thread - the failover retry rebuilds the body from
    the client state and must keep the image too) and the plain worker
    path is started. BuildRequestBody consumes the data URL while
    assembling the request and clears it, so exactly one request carries
    the image; a follow-up AskAsync sends plain text again. Empty / bare
    'data:' URLs are ignored so a broken capture degrades to text-only. }
  if Trim(AUserText) = '' then
    Exit;
  if (Pos('data:', ABase64ImageUrl) = 1) and (Length(ABase64ImageUrl) > 32) then
  begin
    TMonitor.Enter(FLock);
    try
      FScreenshotDataUrl := ABase64ImageUrl;
    finally
      TMonitor.Exit(FLock);
    end;
  end;
  AskAsync(AUserText);
end;

function TYutaniAIClient.BuildMultimodalContent(const AUserText, ABase64ImageUrl: string): TJSONObject;
var
  ContentArr: TJSONArray;
  TextPart, ImagePart, ImageUrl: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.AddPair('role', 'user');
  ContentArr := TJSONArray.Create;
  TextPart := TJSONObject.Create;
  TextPart.AddPair('type', 'text');
  TextPart.AddPair('text', AUserText);
  ContentArr.AddElement(TextPart);
  ImagePart := TJSONObject.Create;
  ImagePart.AddPair('type', 'image_url');
  ImageUrl := TJSONObject.Create;
  ImageUrl.AddPair('url', ABase64ImageUrl);
  ImagePart.AddPair('image_url', ImageUrl);
  ContentArr.AddElement(ImagePart);
  Result.AddPair('content', ContentArr);
end;

end.

