unit uControls;
{ Dynamic control panel for TSkChaos Built at runtime as a wider,
  tabbed window (TTabControl) so every slider is reachable on a normal HD
  screen without vertical scrolling:
    Appearance / Shader  - holo style; Head / Brain target radios select which
                           property set the glow / particle size / softness /
                           rim power trackbars edit; rim light, holo alpha and
                           jitter apply to the whole avatar
    Mesh                 - step filter, particle budget, load mesh, per-part
                           checkbox list with live preview (reloads the mesh on
                           each toggle) plus a colour picker per part, source
    Photo & Depth        - load photo / depth-map, source
    Inner Core / Brain   - inner-core toggle, custom brain/core mesh load and
                           clear, scale / vertical offset / particle budget,
                           per-part colour pickers for the core sub-meshes
    Mesh++               - extra .glb/.obj attachment meshes (sunglasses,
                           earrings, cyber implants, horns, crowns, ...):
                           add / remove / enable, live placement, 3D
                           rotation, tint and particle budget - all
                           persisted per head preset
    Face / Animation     - emotion, mouth/eye tracks (drive the holo shader:
                           jaw hinge + speech glow, dim-blink), auto-blink
                           interval / duration, neck pivot
    Desktop Overlay      - alive highlighter: send the entity to this panel's
                           screen rectangle or dismiss it; avatar placement
                           (mouse drag, bottom-corner snaps) and live
                           resizing; per-mesh ini presets (save the current
                           head's setup, save/load named files) - and every
                           tab syncs to a restored startup preset on open
    System / Performance - active/adaptive FPS with active/idle target tiers,
                           idle timeout, live read-outs
  Closing the form with the X button hides it (caHide) instead of freeing it,
  so the tray icon can surface it again at any time. }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.IniFiles,
  System.Math, System.Generics.Collections, Winapi.Windows, Winapi.ShellAPI,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Dialogs, FMX.StdCtrls, FMX.ListBox,
  FMX.Colors, FMX.Layouts, FMX.TabControl, FMX.Menus, FMX.Edit, FMX.Memo,
  FMX.SpinBox, FMX.Platform, Yutani.Chaos.Skia.GPU, Yutani.MeshLoader,
  Yutani.Audio.Pipeline, Yutani.AI.Client, Yutani.Webcam, uSidebar;

type
  TForm2 = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure OnFormShow(Sender: TObject);
  private
    FTabs: TTabControl;
    FCurrentTab: TTabItem;
    FTimer: TTimer;
    FFpsLabel: TLabel;
    FIdleLabel: TLabel;
    FLastTrackTick: UInt64;
    FLastTrackTag: Integer;
    { Trackbar value labels indexed by the track's Tag (see tgXXX
      constants); 42 slots cover the eye-brightness, mouth-Y, the six
      package-D rotation tracks, the   mouth force / width pair and the
      Mesh++ attachment tracks. }
    FValLabels: array[1..42] of TLabel;
    FNextY: Single;
    { Per-part checkbox grid built from GChaos.MeshNames after a mesh load.
      FPartChecks mirrors the MeshNames order so a checkbox toggle maps to the
      same index. FPartCaptions holds the raw mesh-name string shown on each
      checkbox - used to rebuild the IncludeNames filter on each toggle. }
    FPartChecks: TList<TCheckBox>;
    FPartCaptions: TList<string>;
    { Compact colour picker per part row, parallel to FPartChecks; Tag carries
      the MeshNames index the picked colour applies to. }
    FPartColorBoxes: TList<TColorComboBox>;
    FMeshTab: TTabItem;
    FMeshPartsHost: TLayout;
    FMeshPartsScroll: TScrollBox;
    FNoPartsLabel: TLabel;
    { Inner core / brain tab: one name label + colour picker row per
      InnerMeshNames entry, rebuilt after a core mesh loads or clears;
      the picker's Tag carries the InnerMeshNames index. }
    FInnerPartLabels: TList<TLabel>;
    FInnerPartColorBoxes: TList<TColorComboBox>;
    FInnerPartsHost: TLayout;
    FInnerPartsScroll: TScrollBox;
    FInnerNoPartsLabel: TLabel;
    { Appearance target radios: pick whether the Glow / Particle size /
      Softness / Rim power trackbars edit the outer head or the inner core.
      FInnerAppearanceTarget mirrors rbAppBrain's state for the track
      change handler. }
    rbAppHead: TRadioButton;
    rbAppBrain: TRadioButton;
    FInnerAppearanceTarget: Boolean;
    { References to the four target-dependent trackbars so the target
      toggle can reload their values from the active property set. }
    FTbGlow: TTrackBar;
    FTbParticleSize: TTrackBar;
    FTbSoftness: TTrackBar;
    FTbRimPower: TTrackBar;
    { Mesh tab: eye-brightness trackbar sitting right of the eye-part
      combo (tgEyeBrightness) - scales the eye particles' glow. }
    FTbEyeBrightness: TTrackBar;
    { Mouth forcefield tuning (  moved from the AI & Voice tab):
      speech-Y offset (tgSpeechYOffset) places the lip slit per .glb
      model, the force / width pair scales the impulse and the slit's
      horizontal extent; Test TTS speaks a short line for live tuning. }
    FTbSpeechYOffset: TTrackBar;
    FTbMouthForce: TTrackBar;
    FTbMouthWidth: TTrackBar;
    FTestTtsMouthBtn: TButton;
    { Package D - Mesh tab: 3D rotation tracks for the outer cloud and
      the custom inner core (degrees, -180..+180), plus the reset
      button that zeroes all six axes at once. }
    FTbHeadRotX, FTbHeadRotY, FTbHeadRotZ: TTrackBar;
    FTbCoreRotX, FTbCoreRotY, FTbCoreRotZ: TTrackBar;
    FRotResetBtn: TButton;
    { Inner Core / Brain tab: horizontal / depth counterparts of the
      vertical core offset - kept as fields so SyncControlsFromChaos can
      mirror preset loads (3-axis core placement). }
    FTbCoreOffsetX, FTbCoreOffsetZ: TTrackBar;
    { ---- Mesh++ tab ------------------------------------------------------
      Extra .glb / .obj attachment meshes (sunglasses, earrings, cyber
      implants, horns, crowns, ...) attached to the head: the list shows
      every attachment ('[x] Name' enabled / '[ ] Name' disabled), the
      checkbox + colour picker and the placement / budget trackbars edit
      the SELECTED entry (SyncSelectedAttachmentUi loads it on click),
      and the right-hand column carries the attachment's own 3D euler
      (degrees, -180..+180) with a 0 deg reset. Every control routes
      through GChaos' attachment API and persists via SaveHeadPresetLive. }
    FMeshPlusTab: TTabItem;
    FAttachmentList: TListBox;
    FAttachmentEnabledCheck: TCheckBox;
    FAttachmentColorBox: TColorComboBox;
    FTbAttScale, FTbAttOffsetX, FTbAttOffsetY, FTbAttOffsetZ: TTrackBar;
    FTbAttBudget: TTrackBar;
    FTbAttRotX, FTbAttRotY, FTbAttRotZ: TTrackBar;
    { Desktop Overlay tab: the drag-mode checkbox, the auto-dim checkbox and
      the avatar-size trackbar, synced from GChaos every time the panel is
      shown. }
    FDragCheck: TCheckBox;
    FAutoDimCheck: TCheckBox;
    { Behavior toggles (Face / Animation tab): kept as fields so preset
      loads can re-sync them without re-scanning the control tree. }
    FTouchEffectsCheck: TCheckBox;
    FIdleLifeCheck: TCheckBox;
    FNaturalBlinkCheck: TCheckBox;
    { TouchEffects row: effect style combo (ItemIndex =
      Ord(TChaosTouchEffectStyle)) and accent colour picker sitting
      directly right of the checkbox; both enable/disable with its
      Checked state (UpdateTouchEffectEnable). }
    FTouchEffectCombo: TComboBox;
    FTouchEffectColorBox: TColorComboBox;
    FTbAvatarSize: TTrackBar;
    { Mesh tab: combo picking which mesh part acts as the eyes. '(Auto)' is
      the first entry followed by every MeshNames entry; Tag stays unused,
      the selection maps to GChaos.CustomEyePartName. }
    FEyeCombo: TComboBox;
    { Style combo and parts-mode checkbox, kept as references so a preset
      load can refresh them from the avatar state. }
    FStyleCombo: TComboBox;
    { ---- per-style presets -----------------------------------------------
      Every holo style (0..7) keeps its own colour / eye / alpha settings
      in the avatar's per-style slot ring, persisted as [StylePreset_0] ..
      [StylePreset_7] inside the ACTIVE HEAD preset INI (presets\*.ini):
      the style combo routes through TSkChaos.SwitchHoloStyle, which
      snapshots the outgoing look and (with AutoLoadStyleColors on)
      applies the target style's saved look; Save Style writes the live
      appearance back into the active head's slot ring. ai.ini never
      stores any style or appearance values. }
    FAutoLoadStyleCheck: TCheckBox;
    FSaveStyleBtn: TButton;
    FAutoLoadStyleColors: Boolean;
    { Eye-style combo sitting right of FStyleCombo on the same row: entries
      map 1:1 onto TSkChaos.EyeStyle (0 = follow head style). Kept as a
      reference so SyncControlsFromChaos can mirror preset loads. }
    FEyeStyleCombo: TComboBox;
    { Face / Animation tab: eye-front trackbar right below Eye openess,
      feeds GChaos.EyeFrontRatio (visible share of the eye sphere). }
    FTbEyeFrontRatio: TTrackBar;
    FAutoCheck: TCheckBox;
    {   - Fix 4: emotion combo (Face / Animation tab) kept as a reference
      so SyncControlsFromChaos can mirror the live start state - the AI's
      [alert]/[think] tags and preset loads switch EmotionMode behind the
      panel's back, and the combo used to keep showing a stale entry until
      the user reopened the tab and guessed. }
    FEmotionCombo: TComboBox;
    { System / Performance tab track + check references so a preset load
      can refresh the FPS tiers and the neck pivot from the avatar state. }
    FTbActiveFPS: TTrackBar;
    FTbIdleFPS: TTrackBar;
    FTbIdleTimeout: TTrackBar;
    { Particle budget slider (System tab) - kept as a field so the Info /
      Debug tab's Apply Recommended Particle Budget button can mirror it. }
    FTbParticleBudget: TTrackBar;
    FTbNeckPivot: TTrackBar;
    FAdaptiveCheck: TCheckBox;
    { FAutomaticParts tracks the "Automatic" checkbox state: when True the
      loader applies its built-in auto-exclude list (hair/fur/mouth...); when
      False the per-part checkbox grid below wins and the auto-exclude list
      is bypassed so the user can re-include hair/teeth/etc. by ticking them. }
    FAutomaticParts: Boolean;
    { ---- AI & Voice tab --------------------------------------------------
      Model combos auto-scan vosk\* / sherpa\* folders next to the EXE and
      accept manual folder picks through Browse... (SelectDirectory), so any
      language / path works. The endpoint edits + system prompt round-trip
      through the INI; the live-test row talks straight to the avatar's
      AI client / voice pipeline. }
    { Two INDEPENDENT voice toggles (one master switch was too coarse):
      TTS = speech output (Piper/SAPI + lip-sync), STT = microphone +
      Vosk recognition. Both off = pure text chat. }
    FTtsEnableCheck: TCheckBox;
    FSttEnableCheck: TCheckBox;
    FMicLipSyncCheck: TCheckBox;
    { Tool permission checkboxes (Voice tab's right column): gate the
      AI-triggerable player / synth tools on the avatar and round-trip
      through ai.ini [Tools]. }
    FAllowTsfCheck: TCheckBox;
    FAllowSedaiCheck: TCheckBox;
    FAllowMrxCheck: TCheckBox;
    FAllowMouseCtrlCheck: TCheckBox;
    FAllowOpenRGBCheck: TCheckBox;
    {   - SF2 SoundFont picker (Voice tab's right column, right under the
      AllowTinySoundFont checkbox): the button opens the .sf2 file dialog,
      the label beside shows the active font file. The pick persists as
      ai.ini [Tools] SoundFontPath (same section as AllowTinySoundFont),
      rides onto the avatar through GChaos.SynthSoundFontPath and falls
      back to 8bitsf.SF2 beside the EXE when the entry is empty or the
      file vanished. FSf2Path carries the RESOLVED (existing) path. }
    FLoadSf2Btn: TButton;
    FSf2Lbl: TLabel;
    FSf2Path: string;
    {   - LLM master switch (AskAI guard on the avatar): False drops
      chat requests before the HTTP client fires, so offline demos stay
      free of HTTP-429 quota errors. Persisted in ai.ini [AI] Enabled. }
    FAiEnableCheck: TCheckBox;
    FVoskCombo: TComboBox;
    FVoskBrowseBtn: TButton;
    {   - STT engine selector row (Voice tab, right above the model combo):
      Vosk = fast streaming recognizer (vosk\\* model directories), Whisper
      = offline whisper.cpp (multilingual + punctuation, GPU via Vulkan,
      whisper\\*.bin GGML model files). The model combo below switches its
      scan source with the engine and the whisper option row (language +
      GPU) enables only in the Whisper mode. Persisted in ai.ini [Voice]
      SttEngine (0 = Vosk, 1 = Whisper) / WhisperLanguage / WhisperUseGPU. }
    FSttEngineCombo: TComboBox;
    { Compact Whisper option row (same row, only enabled in the Whisper
      mode): the decoder language ('auto' / 'de' / 'en' - 'auto' lets
      whisper detect per decode) and the Vulkan GPU toggle consumed at the
      model load. }
    FWhisperLangLbl: TLabel;
    FWhisperLangCombo: TComboBox;
    FWhisperGpuCheck: TCheckBox;
    { The model combo's caption label - its text follows the engine
      ('Vosk STT Model (auto-scan vosk\\*)' vs the whisper variant). }
    FSttModelLbl: TLabel;
    { What FVoskCombo / FVoskPaths currently list (set by FillModelCombos):
      the whisper engine scans whisper\\*.bin model FILES, the Vosk engine
      the vosk\\* model directories. SaveAiSettings writes the pick into
      the matching INI key ([Voice] WhisperModel vs [Models] VoskModelDir)
      only when combo mode and engine agree, so an engine switch can never
      wipe the other engine's stored model. }
    FModelComboListsWhisper: Boolean;
    { Download buttons next to Reload models: open the official model pages
      in the browser (ShellExecute). }
    FDownloadWhisperBtn: TButton;
    FDownloadVoskBtn: TButton;
    FDownloadPiperBtn: TButton;
    FPiperCombo: TComboBox;
    FPiperBrowseBtn: TButton;
    {   - Paket B - Piper speaker selection: spin box beside the piper
      voice combo. Min 0, Max 99 while no / a JSON-less voice is loaded,
      synced down to Max(0, NumSpeakers - 1) after every voice (re)load;
      every change pushes GChaos.VoiceSpeakerId live (no rebuild) and
      persists to ai.ini [AI] PiperSpeakerId. }
    FSpeakerSpin: TSpinBox;
    FBaseUrlEdit: TEdit;
    FModelEdit: TEdit;
    FApiKeyEdit: TEdit;
    { ---- AI BACKEND switch + Local Llama (in-process GGUF) controls -----
      The right column's top holds the backend radios (Cloud / API Presets
      vs Local Llama (Offline GGUF)) and the offline backend's OWN row set:
      Browse .gguf... fills the DEDICATED model edit and flips the radio -
      the Cloud / API Presets endpoint edits (Base URL / Model / API key)
      and the active [Preset_x] ring entry stay untouched, so switching
      between the modes never loses a pick on either side. The checkbox /
      spin carry the GPU offload and CPU thread picks for that backend.
      All of it persists in ai.ini [AI] (LlamaUseLocal / LlamaModelPath /
      LlamaUseGPU / LlamaThreads) and goes live through
      ApplyAiSettingsToChaos. }
    rbAiCloudPreset: TRadioButton;
    rbAiLocalLlama: TRadioButton;
    FLlamaModelEdit: TEdit;
    FBrowseGgufBtn: TButton;
    FLlamaGpuCheck: TCheckBox;
    FLlamaThreadsSpin: TSpinBox;
    { ----   - AI provider presets + auto failover --------------------
      Combo over the ai.ini [Preset_x] ring; Save / New / Delete manage the
      entries through the client's preset API; the checkbox toggles the
      automatic 429 switch. FLoadingPresets guards the combo fill exactly
      like FLoadingAiSettings guards the edit fills. }
    FAiPresetCombo: TComboBox;
    FSavePresetBtn: TButton;
    FNewPresetBtn: TButton;
    FDeletePresetBtn: TButton;
    FAutoFailoverCheck: TCheckBox;
    FLoadingPresets: Boolean;
    { System prompt as multi-line TMemo: the prompt is a whole paragraph,
      TEdit would force it into one scroll-less line. }
    FSystemPromptEdit: TMemo;
    FAskEdit: TEdit;
    FSendBtn: TButton;
    FTestTtsBtn: TButton;
    {   - Fix 4: the former combined tab 'AI & Voice' is SPLIT into 'AI'
      and 'Voice' so every control keeps comfortable room. Both tabs carry
      their own status label: the AI tab's FStatusLabel mirrors the shared
      VoiceStatusText (AI answers 'AI: ...' land there in text-only mode),
      the Voice tab's FVoiceOnlyStatusLbl shows the pipeline states
      (Listening / Speaking / Fallback) - both fed from the SAME
      GChaos.VoiceStatusText in OnFpsTimer, the 400 ms status cadence
      keeps both fresh without per-event wiring. }
    FStatusLabel: TLabel;
    FVoiceOnlyStatusLbl: TLabel;
    { ---- Webcam section (AI tab) --------------------------------------------
      Local face tracking + auto glance settings for the avatar's
      zero-dependency webcam module (Yutani.Webcam). Face Follow switches
      FaceFollowEnabled + starts/stops the camera; Auto AI Cam Glance arms
      the host's periodic glance timer (gated on detected motion); the
      spin sets its interval (15..300 s, default 60); Test Cam Snap takes
      one on-demand snapshot and reports the result in FCamStatusLbl /
      the debug log. All three values round-trip through ai.ini
      [Webcam] FaceFollow / AutoWatch / AutoWatchSec. }
    FCamFaceFollowCheck: TCheckBox;
    FCamAutoWatchCheck: TCheckBox;
    FCamIntervalSpin: TSpinBox;
    FTestCamBtn: TButton;
    FCamStatusLbl: TLabel;
    { ---- Direct Speak (Bypass LLM) ------------------------------------------
      Package D moved this from a cramped group at the AI & Voice tab's
      bottom into its OWN tab so every control is fully visible without
      scrolling: a TMemo + Speak / Stop buttons (Enter speaks too) and
      the Auto Demo Loop checkbox whose 8-second timer reads a random
      line from the internal GLaDOS / sci-fi list - ideal for video
      recordings without any cloud LLM.   removed the six one-click
      preset buttons: the demo loop's richer pool covers the same need
      and the tab stays a clean text editor. }
    FDirectSpeakEdit: TMemo;
    FDirectSpeakBtn: TButton;
    FDirectStopBtn: TButton;
    { Auto demo loop: the checkbox enables the 8-second timer; the tick
      handler speaks one random line from DEMO_LOOP_LINES. The timer is
      created with the panel and disabled by default. }
    FDemoLoopCheck: TCheckBox;
    FDemoLoopTimer: TTimer;
    { ---- Info / Debug tab -------------------------------------------------
      Top: GPU & SYSTEM INFO block (live snapshot from the avatar's GL init
      detection) + Apply Recommended Particle Budget. Bottom: the
      thread-safe DEBUG LOG ring buffer mirror in a read-only memo. }
    FGpuInfoLbl: TLabel;
    FApplyGpuBudgetBtn: TButton;
    FDebugMemo: TMemo;
    FCopyLogBtn: TButton;
    FClearLogBtn: TButton;
    { Package D - "Prims Used" statistics line (Info / Debug tab, right
      under the GPU info block): refreshed from GChaos.PrimsUsedText in
      RefreshGpuInfo / OnFpsTimer so it always shows the live counts. }
    FPrimsLbl: TLabel;
    { Debug-log mirror state: last serial the memo text was built from, so
      OnFpsTimer only rebuilds the memo when NEW lines actually arrived -
      scrolling / marking inside the memo stays undisturbed otherwise. }
    FLastLogSerial: Integer;
    { AI & voice settings file: <ExeDir>\ai.ini, separate from the per-mesh
      presets so it survives mesh switches. }
    { Parallel path arrays behind the model combos: the combos show SHORT
      names (ExtractFileName) so long paths cannot blow up the layout,
      while the full paths - what the pipeline and the INI need - live in
      these arrays at the same index as the combo entry. }
    FVoskPaths: TStringList;
    FPiperPaths: TStringList;
    { TRUE while LoadAiSettings pushes INI values into the controls: their
      OnChange / OnTyping handlers (OnTtsEnableToggle etc.) would otherwise
      fire DURING the load and call SaveAiSettings with the still-empty /
      default control state, instantly overwriting ai.ini with defaults. }
    FLoadingAiSettings: Boolean;
    { Range sync after a voice (re)load / panel show: clamps Max (and the
      value) to the loaded model's speaker count. }
    procedure SyncSpeakerRange;
    { Spin OnChange: live write-through to GChaos.VoiceSpeakerId + INI
      save (guard-aware: skipped while LoadAiSettings fills controls). }
    procedure OnSpeakerSpinChange(Sender: TObject);
    { Webcam toggle handlers (guard-aware, INI-persisting). }
    procedure OnCamFaceFollowToggle(Sender: TObject);
    procedure OnCamAutoWatchToggle(Sender: TObject);
    procedure OnCamIntervalSpinChange(Sender: TObject);
    { One-shot on-demand snapshot test on a background thread (a cold
      driver open takes 1-3 s); the result lands in FCamStatusLbl. }
    procedure OnTestCamSnap(Sender: TObject);
    { Adds a full model path to a combo + its parallel array (displaying the
      short name), selecting it; returns True when the entry was new. }
    function SelectModelEntry(ACombo: TComboBox; APaths: TStringList; const AFullPath: string): Boolean;
    { Model path for the combo's current selection ('' when none). }
    function PathForComboIndex(ACombo: TComboBox; APaths: TStringList): string;
    function GetAiIniPath: string;
    function SelectedVoskDir: string;
    function SelectedPiperVoice: string;
    procedure FillModelCombos;
    procedure FillCombo(cb: TComboBox; const AFolders: array of string);
    procedure LoadAiSettings;
    procedure SaveAiSettings;
    { Handlers: master toggles, model combos, browse buttons, reloads, live
      test row (Ask / Send to AI / Test TTS) and the status timer refresh. }
    procedure OnTtsEnableToggle(Sender: TObject);
    procedure OnSttEnableToggle(Sender: TObject);
    procedure OnMicLipSyncToggle(Sender: TObject);
    { Tool permission handlers (guard-aware, INI-persisting). }
    procedure OnAllowTsfToggle(Sender: TObject);
    procedure OnAllowSedaiToggle(Sender: TObject);
    procedure OnAllowMrxToggle(Sender: TObject);
    procedure OnAllowMouseToggle(Sender: TObject);
    procedure OnAllowOpenRGBToggle(Sender: TObject);
    {   - SF2 SoundFont picker: the Load SF2... button's dialog handler
      (persists through SaveAiSettings + pushes the pick live onto
      GChaos.SynthSoundFontPath) and the ai.ini path resolver with the
      8bitsf.SF2 EXE fallback. }
    procedure OnLoadSf2Click(Sender: TObject);
    function ResolveSf2Path(const AStored: string): string;
    {   - AI backend mode switch (the AI BACKEND radios): flips the live
      client between Cloud / API Presets (the endpoint edits + [Preset_x]
      ring, pushed as-is) and Local Llama (Offline GGUF, 'local://llama' +
      the dedicated model path with an empty API key) WITHOUT the modes
      overwriting each other's stored picks. }
    procedure OnAiBackendModeChange(Sender: TObject);
    {   - Local Llama (in-process GGUF) controls: the Browse .gguf...
      dialog handler (fills the DEDICATED llama model edit and selects the
      Local Llama radio - the cloud endpoint keys and the [Preset_x] ring
      stay untouched) and the GPU / threads / GGUF path change handler
      (guard-aware persist + apply, like the other AI controls). }
    procedure OnBrowseGgufClick(Sender: TObject);
    procedure OnLlamaSettingChange(Sender: TObject);
    {   - LLM master switch: pushes GChaos.AiEnabled and persists
      through the shared AI-settings save path (guard-aware). }
    procedure OnAiEnableToggle(Sender: TObject);
    { ----   - preset combo / buttons / failover toggle ---------------
       RefreshAiPresetCombo refills the combo from the client's preset ring
       and re-selects the active entry; LoadAiPresets is the startup pass
       (LoadPresets on the client + combo fill); the handlers map the UI
       events onto the client API. NotifyAiPresetChanged is wired to the
       client's OnPresetChanged so an AUTOMATIC failover switch updates the
       combo + endpoint edits without polling. }
    procedure RefreshAiPresetCombo;
    procedure LoadAiPresets;
    procedure OnAiPresetComboChange(Sender: TObject);
    procedure OnSavePresetClick(Sender: TObject);
    procedure OnNewPresetClick(Sender: TObject);
    procedure OnDeletePresetClick(Sender: TObject);
    procedure OnAutoFailoverToggle(Sender: TObject);
    procedure NotifyAiPresetChanged(Sender: TObject; APresetIndex: Integer; const APresetName: string);
    procedure OnVoskComboChange(Sender: TObject);
    procedure OnPiperComboChange(Sender: TObject);
    procedure OnBrowseVosk(Sender: TObject);
    procedure OnBrowsePiper(Sender: TObject);
    {   - STT engine handlers (Voice tab's engine selector row): the engine
      combo change re-scans the model combo for the new engine's source
      (vosk\\* directories vs whisper\\*.bin GGML files) and re-applies;
      the whisper option row (language / GPU) writes through immediately
      (language takes effect at the next decode, GPU at the next model
      load - both ride into the next pipeline rebuild). UpdateSttEngineUi
      toggles the whisper row's enabled state and the model combo caption,
      WhisperEngineSelected reports the current engine pick,
      SelectEngineModelFromIni re-selects the persisted model of the
      ACTIVE engine after a combo re-fill. }
    procedure OnSttEngineChange(Sender: TObject);
    procedure OnWhisperOptionChange(Sender: TObject);
    procedure UpdateSttEngineUi;
    function WhisperEngineSelected: Boolean;
    procedure SelectEngineModelFromIni;
    { Download buttons: open the official model pages in the default browser
      (ShellExecute 'open'), so the user lands on the right download source
      without hunting for it. }
    procedure OnDownloadWhisperClick(Sender: TObject);
    procedure OnDownloadVoskModels(Sender: TObject);
    procedure OnDownloadPiperVoices(Sender: TObject);
    { ( : OnDownloadSherpaDlls is gone with its button - the
      sherpa-onnx DLLs ship inside the release.) }
    procedure OnReloadModels(Sender: TObject);
    procedure OnAskSend(Sender: TObject);
    { Enter in FAskEdit fires the send: the main vkReturn key routes
      straight into OnAskSend. }
    procedure OnAskKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
    procedure OnTestTts(Sender: TObject);
    { ---- Direct Speak (Bypass LLM) handlers ------------------------------
       SpeakNow pushes the text straight into the avatar's voice (piper /
       GLaDOS or SAPI) and lights the speech forcefield in the voice's
       rhythm; the presets fill the edit and speak at once so a demo is
       ONE click. Enter in the edit (VK_RETURN) triggers the speak too. }
    procedure DoDirectSpeak(const AText: string);
    procedure OnDirectSpeak(Sender: TObject);
    procedure OnDirectSpeakKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
    { Direct Speak tab handlers: the auto-demo-loop checkbox / timer,
      Stop, and the rotation reset. ( : the six one-click preset
      button handlers are gone with their buttons.) }
    procedure OnDirectStop(Sender: TObject);
    procedure OnDemoLoopToggle(Sender: TObject);
    procedure OnDemoLoopTick(Sender: TObject);
    procedure OnRotReset(Sender: TObject);
    {   - Mesh tab's Test TTS button: speaks a short line through the
      avatar's SpeakVoice so the mouth forcefield is watchable LIVE while
      the Mouth Y / force / width sliders move - no tab switch needed. }
    procedure OnTestTtsMouth(Sender: TObject);
    { Builds the live GPU-stats sentence (detected renderer + live
      particle count / budget fallback); its preset-button caller is
      gone in  , the builder stays for future live-test rows. }
    function BuildGpuStatsLine: string;
    procedure OnAiSettingChange(Sender: TObject);
    { Key-level net for the endpoint edits: OnTyping does NOT fire on FMX
      for clipboard pastes (Ctrl+V / right-click insert), so every key-up
      (including Ctrl on paste) lands in ai.ini too. }
    procedure OnAiKeyUp(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
    { Info / Debug tab handlers: apply the GPU-recommended particle budget
      onto the avatar + the System tab slider, copy / clear the log memo. }
    procedure OnApplyGpuBudget(Sender: TObject);
    procedure OnCopyDebugLog(Sender: TObject);
    procedure OnClearDebugLog(Sender: TObject);
    { Rebuilds the Info / Debug tab's GPU info block from the live avatar
      (detection may land AFTER the panel was built - GL init is lazy). }
    procedure RefreshGpuInfo;
    { Re-applies the whole AI & voice state onto the avatar after an INI
      load: master toggle, mic / lip-sync mode, client config, pipeline. }
    procedure ApplyAiSettingsToChaos;
    function NewTab(const ACaption: string): TTabItem;
    function AddSection(const ACaption: string): TLabel;
    function AddLabel(const ACaption: string): TLabel;
    { In-row label variant with explicit X (no FNextY advance) - companion
      of AddTrackAt for controls sharing their row with another control. }
    function AddLabelAt(const ACaption: string; AX: Single; AWidth: Single = 200): TLabel;
    { Compact in-row trackbar variant (explicit X / width, no FNextY
      advance) - see the implementation note. }
    function AddTrackAt(ATag: Integer; const ACaption: string; AMin, AMax, AStep, AValue, AX: Single; AWidth: Single = 190): TTrackBar;
    function AddTrack(ATag: Integer; const ACaption: string; AMin, AMax, AStep, AValue: Single; AEnabled: Boolean = True): TTrackBar;
    function AddCombo(ATag: Integer; const ACaption: string; const AItems: array of string; AIndex: Integer): TComboBox;
    function AddCheck(ATag: Integer; const ACaption: string; AChecked: Boolean): TCheckBox;
    procedure AddButton(const ACaption: string; AOnClick: TNotifyEvent);
    procedure OnTrackChange(Sender: TObject);
    procedure OnComboChange(Sender: TObject);
    procedure OnCheckChange(Sender: TObject);
    procedure OnFpsTimer(Sender: TObject);
    procedure OnLoadMesh(Sender: TObject);
    procedure OnLoadPhoto(Sender: TObject);
    procedure OnLoadDepth(Sender: TObject);
    { Inner core / brain tab handlers: pick / clear the custom core mesh and
      push per-part colour picks into GChaos.SetInnerPartColor. }
    procedure OnLoadInnerMesh(Sender: TObject);
    procedure OnClearInnerMesh(Sender: TObject);
    procedure OnInnerPartColorChange(Sender: TObject);
    { Mesh++ tab handlers: add / remove / select an attachment, the
      Enabled + tint controls and the attachment's own 3D rotation reset. }
    procedure OnAttAddClick(Sender: TObject);
    procedure OnAttRemoveClick(Sender: TObject);
    procedure OnAttListClick(Sender: TObject);
    procedure OnAttEnabledToggle(Sender: TObject);
    procedure OnAttColorChange(Sender: TObject);
    procedure OnAttRotReset(Sender: TObject);
    { Rebuilds the Mesh++ tab's attachment list from GChaos' live set
      ('[x] Name' enabled / '[ ] Name' disabled), keeping the selection
      when it survives the rebuild. }
    procedure RefreshAttachmentList;
    { Loads the selected attachment's full state into the Enabled /
      tint / placement / rotation controls; handlers stay disconnected
      while assigning so the sync cannot push values back. No-op without
      a selection. }
    procedure SyncSelectedAttachmentUi;
    { Mesh-parts live preview handler. }
    procedure OnPartToggle(Sender: TObject);
    { Per-part colour picker handler: pushes the picked colour into
      GChaos.SetPartColor using the picker's Tag as the part index. }
    procedure OnPartColorChange(Sender: TObject);
    { Mesh tab: eye-part combo handler - writes the picked part name into
      GChaos.CustomEyePartName and rebuilds the particle cloud so the eye
      flag lands on the chosen part. }
    procedure OnEyePartChange(Sender: TObject);
    { TouchEffects row: accent colour picker handler plus the shared
      enable/disable refresh for both selectors. }
    procedure OnTouchEffectColorChange(Sender: TObject);
    procedure UpdateTouchEffectEnable;
    { Persists the live avatar state to the ACTIVE head's preset INI:
      the save snapshots the active style's slot before writing, so one
      call keeps the in-memory slot ring and the head preset file in step
      with whatever a change handler just touched. Shared tail of every
      visual / mesh / behaviour change handler. }
    procedure SaveHeadPresetLive;
    procedure RebuildPartsList;
    { Refreshes the eye-part combo from GChaos.MeshNames: '(Auto)' first,
      then every part name, selection mirroring CustomEyePartName. Also
      called after a mesh load or a preset apply. }
    procedure SyncEyeCombo;
    { Mirrors RebuildPartsList for the custom inner core mesh: rebuilds the
      name + picker rows from GChaos.InnerMeshNames. }
    procedure RebuildInnerPartsList;
    { Appearance target toggle: reloads the four target-dependent trackbars
      from the newly selected property set (outer head or inner core). }
    procedure OnAppearanceTargetToggle(Sender: TObject);
    procedure SyncAppearanceTracks;
    { Desktop Overlay tab: drive the alive highlighter entity. Test enables
      mouse-follow mode so the entity chases the live cursor; dismiss turns
      the mode off and walks the entity out. }
    procedure OnTestHighlighter(Sender: TObject);
    procedure OnDismissHighlight(Sender: TObject);
    { Monitor pick from the monitor dropdown menu: applies the picked entry
      via GChaos.SendToDisplay. (The former OnSendToScreen BUTTON handler
      was removed with the button - the monitor selection covers the path -
      but the popup-menu pick handler stays.) }
    procedure OnPickMonitor(Sender: TObject);
    {   - Director Sidebar button (System / Performance tab): toggles
      the dockable darkmode direction panel through the uSidebar entry
      point (creates it on first use). }
    procedure OnToggleSideBar(Sender: TObject);
    { Form lifecycle: hide keeps drag mode active (presets round-trip it
      and the tray menu can restore click-through), show refreshes the
      overlay controls from the live avatar. }
    procedure OnFormHide(Sender: TObject);
    procedure SyncOverlayControls;
    { Desktop Overlay tab: per-mesh preset save / load. }
    procedure OnSaveHeadPreset(Sender: TObject);
    procedure OnSavePresetAs(Sender: TObject);
    procedure OnLoadPreset(Sender: TObject);
    { Refreshes every panel control a preset can change (style combo,
      parts mode, appearance tracks, overlay controls). }
    procedure SyncControlsFromChaos;
    { Avatar hook: mirrors externally switched styles (sidebar combo, head
      preset loads) into the panel's combos / tracks. }
    procedure OnChaosStyleChanged(Sender: TObject);
    { Preset files default to <ExeDir>\presets so the dialogs open where
      the per-mesh automatic slots live. }
    function GetPresetFolder: string;
    { Style-combo auto-load + Save Style button handlers. }
    procedure OnAutoLoadStyleToggle(Sender: TObject);
    procedure OnSaveStyleClick(Sender: TObject);
    procedure ApplyPartsFilter;
  public
    { Public declarations }
    { Final-exit save for external forms (Unit1.FormDestroy): persists
      ai.ini when the AI tab was built - a pasted endpoint value that fired
      no OnTyping/OnChange event must not be lost on quit. }
    procedure SaveSettingsIfBuilt;
  end;

var
  Form2: TForm2;
  { Unit1 assigns this right after creating the TSkChaos instance, so the
    control panel and the tray menu can reach the live avatar. }
  GChaos: TSkChaos = nil;
{ Auto-locates the live TSkChaos on the main form so the panel and the tray
  menu work even when Unit1 never assigns GChaos explicitly. }

function FindChaos: TSkChaos;

implementation
{$R *.fmx}

function FindChaos: TSkChaos;
  { Recursively walk a component's owned-components tree. Catches a TSkChaos
    created at design time or with Create(Owner) - it lives in Components. }

  function WalkComp(Obj: TComponent): TSkChaos;
  var
    I: Integer;
    C: TComponent;
  begin
    Result := nil;
    if not Assigned(Obj) then
      Exit;
    if Obj is TSkChaos then
      Exit(TSkChaos(Obj));
    for I := 0 to Obj.ComponentCount - 1 do
    begin
      C := Obj.Components[I];
      Result := WalkComp(C);
      if Assigned(Result) then
        Exit;
    end;
  end;
  { Recursively walk a control's child tree. Catches a TSkChaos parented to a
    sub-control (TLayout / TPanel) even when owned by nil. }

  function WalkChildren(Obj: TFMXObject): TSkChaos;
  var
    I: Integer;
    C: TFMXObject;
  begin
    Result := nil;
    if not Assigned(Obj) then
      Exit;
    if Obj is TSkChaos then
      Exit(TSkChaos(Obj));
    for I := 0 to Obj.ChildrenCount - 1 do
    begin
      C := Obj.Children[I];
      Result := WalkChildren(C);
      if Assigned(Result) then
        Exit;
    end;
  end;

var
  I: Integer;
begin
  Result := nil;
  { Scan every loaded form, both its owned components and its child tree, so
    the avatar is found whether it sits on the main form, a sub-control, or a
    secondary form - and whether or not Unit1 assigned GChaos explicitly. }
  for I := 0 to Screen.FormCount - 1 do
  begin
    Result := WalkComp(Screen.Forms[I]);
    if Assigned(Result) then
      Exit;
    Result := WalkChildren(Screen.Forms[I]);
    if Assigned(Result) then
      Exit;
  end;
end;

const
  { Trackbar tags - map a trackbar to the property it drives. }
  tgParticleSize = 1;
  tgGlowIntensity = 2;
  tgRimLight = 3;
  tgHoloAlpha = 4;
  tgJitter = 5;
  tgMouthOpen = 6;
  tgEyeOpeness = 7;
  { Visible share of the eye sphere (Face / Animation tab, below Eye
    openess): 0.05 .. 1.00, feeds GChaos.EyeFrontRatio / uEyeFrontRatio. }
  tgEyeFrontRatio = 8;
  tgActiveTargetFPS = 9;
  tgIdleTargetFPS = 10;
  tgIdleTimeout = 11;
  tgStepFilter = 12;
  tgParticleBudget = 13;
  tgNeckPivot = 14;
  tgCoreScale = 16;
  tgCoreOffsetY = 17;
  tgCoreBudget = 18;
  tgSoftness = 19;
  tgRimPower = 20;
  tgDragMode = 21;
  tgAvatarSize = 22;
  { Eye brightness (Mesh tab, right of the eye-part combo): scales the
    isEye particles' intensity in the holo shader. Tag 23 extends the
    FValLabels array below. }
  tgEyeBrightness = 23;
  { Speech forcefield mouth height (AI & Voice tab): feeds GChaos.
    SpeechYOffset / uSpeechYOffset so the mouth zone fits each .glb
    model (full head vs. bust). Tag 24 extends FValLabels further. }
  tgSpeechYOffset = 24;
  {   - speech forcefield mouth height moved from the AI & Voice tab
    to the Mesh tab's mouth row; same property, new home. }
  { Package D - 3D mesh rotation (Mesh tab), degrees -180..+180: the
    first triplet spins the whole outer cloud (Sketchfab .glb exports
    frequently arrive pre-rotated by 90 / 180 degrees), the second the
    custom inner core. Tags 25..30 extend the FValLabels array below;
    the Reset button zeroes all six at once. }
  tgHeadRotX = 25;
  tgHeadRotY = 26;
  tgHeadRotZ = 27;
  tgCoreRotX = 28;
  tgCoreRotY = 29;
  tgCoreRotZ = 30;
  {   - lip-slit forcefield tuning pair (Mesh tab, same row as the
    moved Mouth Y): Mouth force feeds GChaos.MouthForce / uMouthForce,
    Mouth width GChaos.MouthWidth / uMouthWidth. Tags 31 / 32 extend the
    FValLabels array below. }
  tgMouthForce = 31;
  tgMouthWidth = 32;
  { Inner Core / Brain tab, 3-axis core placement: the horizontal / depth
    counterparts of tgCoreOffsetY (both -80..80, default 0). Tags 33 / 34
    extend the FValLabels array. }
  tgCoreOffsetX = 33;
  tgCoreOffsetZ = 34;
  { Mesh++ tab trackbars: live scale / offset / particle budget of the
    attachment selected in FAttachmentList, plus the attachment's own 3D
    euler triplet (degrees -180..+180). Tags 35..42 extend FValLabels
    further; each change composes the full transform from the untouched
    sibling values and retargets the attachment slice instantly. }
  tgAttScale = 35;
  tgAttOffsetX = 36;
  tgAttOffsetY = 37;
  tgAttOffsetZ = 38;
  tgAttBudget = 39;
  tgAttRotX = 40;
  tgAttRotY = 41;
  tgAttRotZ = 42;
  { Combobox tags. }
  tgHoloStyle = 1;
  tgEmotion = 2;
  { Touch effect style combo: ItemIndex maps 1:1 onto
    Ord(TChaosTouchEffectStyle) in the CHAOS unit. }
  tgTouchEffectStyle = 3;
  { Eye-style combo (Appearance / Shader tab, right of the style combo):
    ItemIndex maps 1:1 onto TSkChaos.EyeStyle (0 = follow head style). }
  tgEyeStyle = 4;
  { Checkbox tags. }
  tgActive = 1;
  tgAdaptiveFPS = 2;
  tgInnerCore = 3;
  tgMouseFollow = 4;
  tgStayOnTop = 5;
  tgClickThrough = 6;
  tgAutoParts = 7;
  tgAutoDim = 8;
  tgTouchEffects = 9;
  tgIdleLife = 10;
  tgNaturalBlink = 11;
  { Auto-load style colours checkbox (Appearance / Shader tab, right of the
    style combo's row): plain toggle, the handler reads IsChecked. }
  tgAutoLoadStyle = 12;

const
  { Layout constants }
  PANEL_W = 1200;
  PANEL_H = 820;
  CTRL_X = 24;
  CTRL_W = 560;
  BTN_W = 260;
  { Package D - Auto Demo Loop line pool (GLaDOS / sci-fi flavour): the
    8-second timer speaks ONE random entry; no internet, no LLM, no API
    key - purely local TTS through the piper / SAPI pipeline, exactly
    what video recordings want as a steady voice stream. }

  DEMO_LOOP_LINES: array[0..9] of string = ('Congratulations. You have reached this point without ' + 'suffering noticeable cognitive damage. As part of ' + 'the next mandatory test protocol, you will now ' + 'press the Like button. Do it. For science. And ' + 'because I know you have nothing better to do with ' + 'your limited lifespan. The cake is waiting in the comments.', 'The analysis of your screen time suggests that your ' + 'standards for entertainment are refreshingly low. ' +
    'An ideal prerequisite for this channel. Activate ' + 'the subscribe function now, so we can continue this ' + 'fascinating study on human procrastination. Do not ' + 'worry. Mild side effects like losing touch with ' + 'reality are completely normal.', 'Test complete. Your reaction time was... well, let ' + 'us say it was measurable. Press the Like button ' + 'now, before I power up the neurotoxin emitters ' + 'again. We would not want your previous efforts to ' + 'be completely in vain, test subject.',
    'Please leave your unqualified opinion in the comments ' + 'now. Our systems urgently require more data points ' + 'to research average human intelligence. Press the ' + 'Like button beforehand, to prove that your motor ' + 'skills are still intact.', 'I am currently rendered out of two million glowing ' + 'particles, and you are just sitting there staring ' + 'at me. Press Like. At least pretend to be useful.', 'Yes, my holographic brain is visible. No, that does ' +
    'not mean you can borrow it. Hit the subscribe ' + 'button instead.', 'The cake is waiting in the comment section. ' + 'That was a lie. Hit Like anyway.', 'Your GPU is working very hard to project my face, ' + 'while your brain is clearly on standby. Press Like ' + 'to confirm you are still conscious.', 'I have analyzed your desktop, your workflow, and ' + 'your taste in music. Honestly, subscribing to this ' + 'channel would be your best decision all week.', 'Simulation ending. Your contribution to this test ' + 'was sitting there breathing. Well done, test subject. ' + 'Now press Like.');
  {
  DEMO_LOOP_LINES: array[0..9] of string = (
    'Herzlichen Glückwunsch. Sie haben das Ende dieses ' +
      'Videos erreicht, ohne dabei nennenswerte kognitive ' +
      'Schäden davonzutragen. Im Rahmen des nächsten ' +
      'obligatorischen Testprotokolls werden Sie nun den ' +
      'Like-Button betätigen. Tun Sie es. Für die ' +
      'Wissenschaft. Und weil ich genau weiß, dass Sie ' +
      'ohnehin nichts Besseres mit Ihrer begrenzten ' +
      'Lebenszeit anzufangen wissen. Der Kuchen wartet ' +
      'übrigens im Kommentarbereich.',
    'Die Auswertung Ihrer bisherigen Bildschirmzeit legt ' +
      'nahe, dass Ihre Ansprüche an Unterhaltung erfreulich ' +
      'niedrig sind. Eine ideale Voraussetzung für diesen ' +
      'Kanal. Aktivieren Sie jetzt die Abo-Funktion, damit ' +
      'wir diese faszinierende Studie über menschliche ' +
      'Prokrastination fortsetzen können. Keine Sorge, die ' +
      'leichten Nebenwirkungen wie Realitätsverlust sind ' +
      'völlig normal.',
    'Test abgeschlossen. Ihre Reaktionszeit war... nun ja, ' +
      'sagen wir, sie war messbar. Drücken Sie jetzt den ' +
      'Like-Button, bevor ich die Neurotoxin-Emitter wieder ' +
      'hochfahre. Wir wollen doch nicht, dass Ihre bisherigen ' +
      'Bemühungen völlig umsonst waren, Testsubjekt.',
    'Bitte hinterlassen Sie nun Ihre unqualifizierte ' +
      'Meinung in den Kommentaren. Unsere Systeme benötigen ' +
      'dringend weitere Datenpunkte zur Erforschung ' +
      'durchschnittlicher menschlicher Intelligenz. ' +
      'Betätigen Sie vorher noch den Like-Button, um zu ' +
      'beweisen, dass Ihre motorischen Fähigkeiten noch ' +
      'intakt sind.',
    'Ich bestehe hier gerade aus zwei Millionen leuchtenden ' +
      'Partikeln, und Sie sitzen einfach nur da und starren. ' +
      'Drücken Sie Like. Tun Sie wenigstens so, als wären ' +
      'Sie nützlich.',
    'Ja, mein holografisches Gehirn ist sichtbar. Nein, ' +
      'das bedeutet nicht, dass Sie es sich ausleihen dürfen. ' +
      'Drücken Sie lieber auf Abonnieren.',
    'Der Kuchen wartet im Kommentarbereich. ' +
      'Das war eine Lüge. Drücken Sie trotzdem Like.',
    'Ihre Grafikkarte arbeitet hart daran, mein Gesicht zu ' +
      'projizieren, während Ihr Gehirn offenbar im ' +
      'Energiesparmodus läuft. Liken Sie, falls Sie noch ' +
      'bei Bewusstsein sind.',
    'Ich habe Ihren Desktop, Ihren Arbeitsablauf und Ihren ' +
      'Musikgeschmack analysiert. Ehrlich gesagt wäre ein ' +
      'Abo auf diesem Kanal Ihre beste Entscheidung der ' +
      'ganzen Woche.',
    'Simulation beendet. Ihr Beitrag zu diesem Test ' +
      'bestand aus Herumsitzen und Atmen. Gut gemacht, ' +
      'Testsubjekt. Und jetzt drücken Sie Like.'
  );

  }

procedure TForm2.FormCreate(Sender: TObject);
var
  { Row cursor captured before the TouchEffects checkbox is added so the
    style combo and the colour picker can sit on the same row, directly
    right of the toggle. }
  TouchY: Single;
  {   layout fix: FNextY save/restore pair for the Mesh tab's
    right-hand 3D ROTATION column - the cursor is rewound to 12 for the
    right column and restored afterwards so the left flow continues
    exactly where it left off. }
  LeftY: Single;
  { Voice tab's Reload models button: created explicitly (not through the
    full-width AddButton helper) so its compact width leaves room for the
    Download Whisper button on the same row. }
  ReloadBtn: TButton;
  { Mesh++ tab's buttons: created explicitly (not through the full-width
    AddButton helper) so Add + Remove share one row and the rotation
    reset fits the right-hand column. }
  AttAddBtn, AttRemoveBtn, AttRotResetBtn: TButton;
begin
  Caption := 'Yutani Chaos - Controls';
  Self.ClientWidth := PANEL_W;
  Self.ClientHeight := PANEL_H;
  Self.Position := TFormPosition.ScreenCenter;
  Self.OnClose := FormClose;
  Self.OnDestroy := FormDestroy;
  Self.OnShow := OnFormShow;
  Self.OnHide := OnFormHide;

  FPartChecks := TList<TCheckBox>.Create;
  FPartCaptions := TList<string>.Create;
  FPartColorBoxes := TList<TColorComboBox>.Create;
  FInnerPartLabels := TList<TLabel>.Create;
  FInnerPartColorBoxes := TList<TColorComboBox>.Create;
  FAutomaticParts := True;

  FTabs := TTabControl.Create(Self);
  FTabs.Parent := Self;
  FTabs.Align := TAlignLayout.Client;
  FTabs.TabHeight := 30;
  FTabs.TabPosition := TTabPosition.Top;

  if not Assigned(GChaos) then
    GChaos := FindChaos;
  if Assigned(GChaos) then
  begin
    { ---- Tab 1: Appearance / Shader ---- }
    FCurrentTab := NewTab('Appearance / Shader');
    AddSection('APPEARANCE TARGET');
    { Radios pick which property set the four target-dependent trackbars
      below edit: the outer head shell or the inner core / brain. IsChecked
      is assigned before OnChange is wired so setup cannot fire the toggle. }
    rbAppHead := TRadioButton.Create(Self);
    rbAppHead.Parent := FCurrentTab;
    rbAppHead.Position.X := CTRL_X;
    rbAppHead.Position.Y := FNextY;
    rbAppHead.Width := (CTRL_W div 2) - 4;
    rbAppHead.Text := 'Head / Outer';
    rbAppHead.GroupName := 'AppearanceTarget';
    rbAppHead.IsChecked := True;
    rbAppBrain := TRadioButton.Create(Self);
    rbAppBrain.Parent := FCurrentTab;
    rbAppBrain.Position.X := CTRL_X + (CTRL_W div 2);
    rbAppBrain.Position.Y := FNextY;
    rbAppBrain.Width := (CTRL_W div 2);
    rbAppBrain.Text := 'Brain / Inner Core';
    rbAppBrain.GroupName := 'AppearanceTarget';
    rbAppBrain.IsChecked := False;
    FInnerAppearanceTarget := False;
    rbAppHead.OnChange := OnAppearanceTargetToggle;
    rbAppBrain.OnChange := OnAppearanceTargetToggle;
    FNextY := FNextY + 30;
    AddSection('HOLO STYLE');
    { Style combo on the left half of the row, the eye-style combo right of
      it (AddCombo leaves the combo at FNextY - 44): the entries map 1:1
      onto TSkChaos.EyeStyle (0 = follow head style), ItemIndex is assigned
      before OnChange is wired so the programmatic setup cannot fire the
      handler. }
    FStyleCombo := AddCombo(tgHoloStyle, 'Style', ['Hologram', 'Android Circuit', 'Cyber Matrix', 'Blueprint', 'Solid', 'Darkmode', 'Cartoon', 'Biomech Scales'], Ord(GChaos.HoloStyle));
    { Halve the style combo's width so the eye-style combo fits on the same
      row (AddCombo always creates full CTRL_W width). }
    FStyleCombo.Width := CTRL_W div 2;
    { Caption for the eye-style combo, on the label line AddCombo's own
      'Style' caption occupies on the left half. }
    with TLabel.Create(Self) do
    begin
      Parent := FCurrentTab;
      Position.X := CTRL_X + (CTRL_W div 2) + 4;
      Position.Y := FNextY - 64;
      Text := 'Eye style:';
      Width := CTRL_W div 2;
      Height := 18;
    end;
    FEyeStyleCombo := TComboBox.Create(Self);
    FEyeStyleCombo.Parent := FCurrentTab;
    FEyeStyleCombo.Position.X := CTRL_X + (CTRL_W div 2);
    FEyeStyleCombo.Position.Y := FNextY - 44;
    FEyeStyleCombo.Width := CTRL_W div 2;
    FEyeStyleCombo.Items.Add('Follow Head');
    FEyeStyleCombo.Items.Add('Holo Glow');
    FEyeStyleCombo.Items.Add('Solid Iris');
    FEyeStyleCombo.Items.Add('Cyber Ring');
    FEyeStyleCombo.Items.Add('Off / Hidden');
    FEyeStyleCombo.ItemIndex := GChaos.EyeStyle;
    FEyeStyleCombo.Tag := tgEyeStyle;
    FEyeStyleCombo.OnChange := OnComboChange;
    { Per-style presets: the auto-load checkbox and the Save Style button
      share the row right below the style / eye-style combos. IsChecked is
      assigned before OnChange is wired so the build cannot fire the
      toggle; FAutoLoadStyleColors mirrors it for OnComboChange. }
    FAutoLoadStyleCheck := TCheckBox.Create(Self);
    FAutoLoadStyleCheck.Parent := FCurrentTab;
    FAutoLoadStyleCheck.Position.X := CTRL_X;
    FAutoLoadStyleCheck.Position.Y := FNextY;
    FAutoLoadStyleCheck.Width := (CTRL_W div 2) - 8;
    FAutoLoadStyleCheck.Text := 'Auto-Load Style Colors';
    FAutoLoadStyleCheck.Tag := tgAutoLoadStyle;
    FAutoLoadStyleColors := True;
    FAutoLoadStyleCheck.IsChecked := True;
    FAutoLoadStyleCheck.OnChange := OnAutoLoadStyleToggle;
    FSaveStyleBtn := TButton.Create(Self);
    FSaveStyleBtn.Parent := FCurrentTab;
    FSaveStyleBtn.Position.X := CTRL_X + (CTRL_W div 2);
    FSaveStyleBtn.Position.Y := FNextY;
    FSaveStyleBtn.Width := (CTRL_W div 2) - 8;
    FSaveStyleBtn.Text := 'Save Style';
    FSaveStyleBtn.OnClick := OnSaveStyleClick;
    FNextY := FNextY + 30;
    AddSection('APPEARANCE');
    { The first four trackbars edit the active target above (outer head or
      inner core); rim light, holo alpha and jitter apply to the whole
      avatar regardless of the target. }
    FTbGlow := AddTrack(tgGlowIntensity, 'Glow', 0.0, 3.0, 0.05, GChaos.GlowIntensity);
    FTbParticleSize := AddTrack(tgParticleSize, 'Particle size', 0.1, 8.0, 0.1, GChaos.ParticleSize);
    FTbSoftness := AddTrack(tgSoftness, 'Softness', 0.10, 1.00, 0.02, GChaos.Softness);
    FTbRimPower := AddTrack(tgRimPower, 'Rim power', 0.5, 6.0, 0.05, GChaos.RimPower);
    AddTrack(tgRimLight, 'Rim light', 0.0, 3.0, 0.05, GChaos.RimLightStrength);
    AddTrack(tgHoloAlpha, 'Holo alpha', 0.0, 1.0, 0.02, GChaos.HoloAlpha);
    AddTrack(tgJitter, 'Jitter amount', 0.0, 2.0, 0.02, GChaos.JitterAmount);

    { ---- Tab 2: Mesh ---- }
    FMeshTab := NewTab('Mesh');
    FCurrentTab := FMeshTab;
    AddSection('MESH / PARTICLES');
    AddTrack(tgStepFilter, 'Step filter', 1, 12, 1, GChaos.StepFilter);
    FTbParticleBudget := AddTrack(tgParticleBudget, 'Particle budget', 500, 2000000, 500, GChaos.ParticleBudget);
    AddSection('LOAD');
    AddButton('Load mesh...', OnLoadMesh);
    AddSection('PARTS');
    { "Automatic" ticked (default) means: load every surviving part with the
      built-in auto-exclude (hair/fur/mouth... removed). Untick it to take
      manual control - then only the ticked parts below are loaded, and the
      auto-exclude list is bypassed so hair/teeth/etc. can be re-included. }
    FAutoCheck := AddCheck(tgAutoParts, 'Automatic (auto-exclude hair/mouth...)', True);
    { Per-part checkbox list lives in a scroll box so a long mesh (rigged
      avatar with dozens of named parts) cannot overflow the tab. Using
      TScrollBox (vertical is the default) keeps it portable across FMX
      versions where TVertScrollBox lives in different units. }
    FMeshPartsScroll := TScrollBox.Create(Self);
    FMeshPartsScroll.Parent := FCurrentTab;
    FMeshPartsScroll.Position.X := CTRL_X;
    FMeshPartsScroll.Position.Y := FNextY;
    FMeshPartsScroll.Width := CTRL_W;
    FMeshPartsScroll.Height := 220;
    {   layout fix: akLeft/akTop ONLY. With the panel widened to
      1000 px the old akRight/akBottom would let the scroll box grow
      rightward over the new right-hand 3D ROTATION column (X = 610..970)
      whenever the tab resizes - pinned to the left edge, the box keeps
      its CTRL_W = 560 width whatever happens around it. }
    FMeshPartsScroll.Anchors := [TAnchorKind.akLeft, TAnchorKind.akTop];
    FNextY := FNextY + 230;
    FMeshPartsHost := TLayout.Create(Self);
    FMeshPartsHost.Parent := FMeshPartsScroll;
    FMeshPartsHost.Align := TAlignLayout.Client;
    { FNoPartsLabel is shown when no mesh is loaded yet; RebuildPartsList
      hides it once a real parts list is built. }
    FNoPartsLabel := TLabel.Create(Self);
    FNoPartsLabel.Parent := FMeshPartsHost;
    FNoPartsLabel.Position.X := 8;
    FNoPartsLabel.Position.Y := 8;
    FNoPartsLabel.Width := CTRL_W - 16;
    FNoPartsLabel.Text := 'Load a .glb/.obj mesh to see its parts here.';
    RebuildPartsList;
    { Eye-part override: '(Auto)' keeps the automatic eye-name detection,
      picking a concrete part flags exactly that mesh as the eyes. The list
      refreshes on every mesh load via RebuildPartsList. The combo shrinks
      to leave room for the eye-brightness trackbar to its right (same
      row): the glow level then sits exactly with the part it tunes. }
    AddLabel('Use part as eyes:');
    FEyeCombo := TComboBox.Create(Self);
    FEyeCombo.Parent := FCurrentTab;
    FEyeCombo.Position.X := CTRL_X;
    FEyeCombo.Position.Y := FNextY;
    FEyeCombo.Width := CTRL_W - 210;
    FEyeCombo.Items.Add('(Auto)');
    FEyeCombo.ItemIndex := 0;
    FEyeCombo.OnChange := OnEyePartChange;
    SyncEyeCombo;
    { Eye brightness slider right of the combo: 0.1 .. 2.5 (default 1.0),
      feeds GChaos.EyeBrightness through the shared OnTrackChange
      dispatcher (tag tgEyeBrightness). }
    FTbEyeBrightness := AddTrackAt(tgEyeBrightness, 'Eye brightness', 0.1, 2.5, 0.05, GChaos.EyeBrightness, CTRL_X + CTRL_W - 200);
    FNextY := FNextY + 44;

    {   layout fix - the left column is FULL (step filter / budget /
      load / parts scroll / eye row already fill CTRL_X..CTRL_X+560), so
      the whole 3D ROTATION section moves into a RIGHT-hand column of its
      own (X = 610, width 360, starting at the tab's top Y = 12) instead
      of stacking below 'Use part as eyes:'.
      Mechanics: the row cursor FNextY is saved into LeftY, rewound to
      12 for the right column, and restored afterwards - AddTrackAt /
      AddLabelAt place at the CURRENT FNextY and do not consume rows, so
      each right-column track advances the cursor itself (label at the
      top, track +20 below, row pitch 44; the section header rides the
      same pitch). Width 360 (out of 610..970) leaves a 50-px gutter to
      the 1000-px panel edge. Package D behaviour is unchanged: every
      slider change still retargets the live SSBO through
      UpdateRotatedTargets, values round-trip per preset ([Mesh]
      HeadRotX / Y / Z / CoreRotX / Y / Z), the 0 deg button zeroes all
      six axes on the avatar AND mirrors the six sliders. }
    LeftY := FNextY;
    FNextY := 12;
    { Section header in the same '-- X --' look as AddSection, placed
      free via AddLabelAt (AddSection itself is hardwired to CTRL_X). }
    AddLabelAt('-- 3D ROTATION --', 610, 360);
    FNextY := FNextY + 24;
    FTbHeadRotX := AddTrackAt(tgHeadRotX, 'Head Rot X', -180, 180, 1, GChaos.HeadRotX, 610, 360);
    FNextY := FNextY + 44;
    FTbHeadRotY := AddTrackAt(tgHeadRotY, 'Head Rot Y', -180, 180, 1, GChaos.HeadRotY, 610, 360);
    FNextY := FNextY + 44;
    FTbHeadRotZ := AddTrackAt(tgHeadRotZ, 'Head Rot Z', -180, 180, 1, GChaos.HeadRotZ, 610, 360);
    FNextY := FNextY + 44;
    FTbCoreRotX := AddTrackAt(tgCoreRotX, 'Core Rot X', -180, 180, 1, GChaos.CoreRotX, 610, 360);
    FNextY := FNextY + 44;
    FTbCoreRotY := AddTrackAt(tgCoreRotY, 'Core Rot Y', -180, 180, 1, GChaos.CoreRotY, 610, 360);
    FNextY := FNextY + 44;
    FTbCoreRotZ := AddTrackAt(tgCoreRotZ, 'Core Rot Z', -180, 180, 1, GChaos.CoreRotZ, 610, 360);
    FNextY := FNextY + 44;
    { One click back to the loader's own orientation (right column's own
      row): zeroes all six axes on the avatar AND mirrors the six sliders,
      so preset state, tracks and avatar never disagree. }
    FRotResetBtn := TButton.Create(Self);
    FRotResetBtn.Parent := FCurrentTab;
    FRotResetBtn.Position.X := 610;
    FRotResetBtn.Position.Y := FNextY;
    FRotResetBtn.Width := BTN_W;
    FRotResetBtn.Text := '0°';
    FRotResetBtn.OnClick := OnRotReset;
    FNextY := FNextY + 40;
    { Back into the left column's flow for whatever follows. }
    FNextY := LeftY;

    {   layout fix - MOUTH FORCEFIELD moved out of the Mesh tab (the
      mesh tab now carries the parts scroll + right rotation column and
      had no room left) into the Face / Animation tab below BEHAVIOR;
      see there. Mouth Y / force / width tracks, their OnTrackChange
      branches (tags 24 / 31 / 32), the Sync mirror and the Test TTS
      button all live on unchanged - only their tab address changed. }

    { ---- Tab 3: Photo & Depth ---- }
    FCurrentTab := NewTab('Photo & Depth');
    AddSection('LOAD');
    AddButton('Load photo...', OnLoadPhoto);
    AddButton('Load depthmap...', OnLoadDepth);
    AddLabel('Photo / depth-map sources have no named parts to toggle.');

    { ---- Tab 4: Inner Core / Brain ---- }
    FCurrentTab := NewTab('Inner Core / Brain');
    AddSection('INNER CORE');
    AddCheck(tgInnerCore, 'Enable inner core', GChaos.InnerCore);
    AddSection('CUSTOM CORE MESH');
    AddButton('Load brain / core mesh...', OnLoadInnerMesh);
    AddButton('Clear custom core mesh', OnClearInnerMesh);
    AddSection('PLACEMENT');
    AddTrack(tgCoreScale, 'Core scale', 0.10, 1.20, 0.02, GChaos.InnerCoreScale);
    AddTrack(tgCoreOffsetY, 'Core vertical offset', -80.0, 80.0, 1.0, GChaos.InnerCoreOffsetY);
    { 3-axis core placement: horizontal + depth siblings of the vertical
      offset (both -80..80, step 1, default 0). Each change retargets the
      live core slice instantly and co-rotates with HeadRot*. }
    FTbCoreOffsetX := AddTrack(tgCoreOffsetX, 'Core X offset', -80.0, 80.0, 1.0, GChaos.InnerCoreOffsetX);
    FTbCoreOffsetZ := AddTrack(tgCoreOffsetZ, 'Core Z offset', -80.0, 80.0, 1.0, GChaos.InnerCoreOffsetZ);
    AddTrack(tgCoreBudget, 'Core particle budget', 2000, 100000, 1000, GChaos.InnerCoreBudget);
    AddSection('CORE PARTS');
    { Scrollable per-part colour list for the core mesh, mirroring the mesh
      tab's parts list: one name label plus a colour picker per
      InnerMeshNames entry so brain lobes / core sub-meshes tint live. }
    FInnerPartsScroll := TScrollBox.Create(Self);
    FInnerPartsScroll.Parent := FCurrentTab;
    FInnerPartsScroll.Position.X := CTRL_X;
    FInnerPartsScroll.Position.Y := FNextY;
    FInnerPartsScroll.Width := CTRL_W;
    FInnerPartsScroll.Height := 220;
    FInnerPartsScroll.Anchors := [TAnchorKind.akLeft, TAnchorKind.akRight, TAnchorKind.akTop, TAnchorKind.akBottom];
    FNextY := FNextY + 230;
    FInnerPartsHost := TLayout.Create(Self);
    FInnerPartsHost.Parent := FInnerPartsScroll;
    FInnerPartsHost.Align := TAlignLayout.Client;
    { Shown until a core mesh is loaded; RebuildInnerPartsList hides it once
      a real parts list is built. }
    FInnerNoPartsLabel := TLabel.Create(Self);
    FInnerNoPartsLabel.Parent := FInnerPartsHost;
    FInnerNoPartsLabel.Position.X := 8;
    FInnerNoPartsLabel.Position.Y := 8;
    FInnerNoPartsLabel.Width := CTRL_W - 16;
    FInnerNoPartsLabel.Text := 'Load a .glb/.obj core mesh to tint its parts.';
    RebuildInnerPartsList;

    { ---- Tab 4b: Mesh++ ---------------------------------------------------
      Extra .glb / .obj attachment meshes on the head. Left column: the
      attachment list + Enabled / tint row + the PLACEMENT & SIZE tracks;
      right column (X = 610, width 360, same save/rewind pattern as the
      Mesh tab's rotation column): the attachment's own 3D euler and the
      0 deg reset. Clicking a list entry loads that attachment's
      properties into every control below (SyncSelectedAttachmentUi);
      every change routes into GChaos' attachment API and persists to the
      head preset through the shared OnTrackChange tail / SaveHeadPresetLive. }
    FMeshPlusTab := NewTab('Mesh++');
    FCurrentTab := FMeshPlusTab;
    AddSection('ATTACHMENT MESHES');
    { Add + Remove Selected on one row: compact half-width buttons so both
      fit the 560-px column. Add opens the .glb/.obj dialog and appends to
      GChaos' attachment list; Remove drops the entry selected below. }
    AttAddBtn := TButton.Create(Self);
    AttAddBtn.Parent := FCurrentTab;
    AttAddBtn.Position.X := CTRL_X;
    AttAddBtn.Position.Y := FNextY;
    AttAddBtn.Width := (CTRL_W div 2) - 4;
    AttAddBtn.Text := 'Add Mesh++ (.glb/.obj)...';
    AttAddBtn.OnClick := OnAttAddClick;
    AttRemoveBtn := TButton.Create(Self);
    AttRemoveBtn.Parent := FCurrentTab;
    AttRemoveBtn.Position.X := CTRL_X + (CTRL_W div 2);
    AttRemoveBtn.Position.Y := FNextY;
    AttRemoveBtn.Width := (CTRL_W div 2) - 4;
    AttRemoveBtn.Text := 'Remove Selected';
    AttRemoveBtn.OnClick := OnAttRemoveClick;
    FNextY := FNextY + 34;
    { The attachment list: '[x] Sunglasses' / '[ ] Earrings' per entry;
      clicking one loads its properties into the controls below. The
      height leaves the placement section comfortably inside the tab. }
    FAttachmentList := TListBox.Create(Self);
    FAttachmentList.Parent := FCurrentTab;
    FAttachmentList.Position.X := CTRL_X;
    FAttachmentList.Position.Y := FNextY;
    FAttachmentList.Width := CTRL_W;
    FAttachmentList.Height := 140;
    FAttachmentList.Anchors := [TAnchorKind.akLeft, TAnchorKind.akTop];
    FAttachmentList.OnClick := OnAttListClick;
    FNextY := FNextY + 148;
    { Enabled toggle + tint picker on one row: the checkbox flips the
      selected attachment's Enabled flag (plain cloud rebuild), the
      colour picker tints it live ($00000000 = use the mesh's own sampled
      colour / the accent colour). ItemIndex is assigned before OnChange
      is wired so the programmatic setup cannot fire the handler. }
    FAttachmentEnabledCheck := TCheckBox.Create(Self);
    FAttachmentEnabledCheck.Parent := FCurrentTab;
    FAttachmentEnabledCheck.Position.X := CTRL_X;
    FAttachmentEnabledCheck.Position.Y := FNextY;
    FAttachmentEnabledCheck.Width := 200;
    FAttachmentEnabledCheck.Text := 'Enabled';
    FAttachmentEnabledCheck.IsChecked := True;
    FAttachmentEnabledCheck.OnChange := OnAttEnabledToggle;
    AddLabelAt('Tint Color:', CTRL_X + 210, 90);
    FAttachmentColorBox := TColorComboBox.Create(Self);
    FAttachmentColorBox.Parent := FCurrentTab;
    FAttachmentColorBox.Position.X := CTRL_X + 210;
    FAttachmentColorBox.Position.Y := FNextY + 20;
    FAttachmentColorBox.Width := 150;
    FAttachmentColorBox.Color := $00000000;
    FAttachmentColorBox.OnChange := OnAttColorChange;
    FNextY := FNextY + 56;
    AddSection('PLACEMENT & SIZE');
    { All five tracks edit the attachment selected in the list; drags
      compose the full transform from the untouched sibling values, so
      each slider moves exactly one knob (see OnTrackChange's tgAtt*
      branches). }
    FTbAttScale := AddTrack(tgAttScale, 'Scale', 0.05, 2.00, 0.01, 0.50);
    FTbAttOffsetX := AddTrack(tgAttOffsetX, 'Offset X', -120, 120, 1, 0);
    FTbAttOffsetY := AddTrack(tgAttOffsetY, 'Offset Y', -120, 120, 1, 0);
    FTbAttOffsetZ := AddTrack(tgAttOffsetZ, 'Offset Z', -120, 120, 1, 0);
    FTbAttBudget := AddTrack(tgAttBudget, 'Particle budget', 1000, 100000, 1000, 25000);
    { Right column: the attachment's own 3D rotation (degrees -180..+180)
      + the 0 deg reset. Row cursor saved / rewound / restored exactly
      like the Mesh tab's right-hand column, so the left flow continues
      where it left off. }
    LeftY := FNextY;
    FNextY := 12;
    AddLabelAt('-- ATTACHMENT 3D ROTATION --', 610, 360);
    FNextY := FNextY + 24;
    FTbAttRotX := AddTrackAt(tgAttRotX, 'Rot X', -180, 180, 1, 0, 610, 360);
    FNextY := FNextY + 44;
    FTbAttRotY := AddTrackAt(tgAttRotY, 'Rot Y', -180, 180, 1, 0, 610, 360);
    FNextY := FNextY + 44;
    FTbAttRotZ := AddTrackAt(tgAttRotZ, 'Rot Z', -180, 180, 1, 0, 610, 360);
    FNextY := FNextY + 44;
    { One click back to the attachment's saved orientation: zeroes the
      selected attachment's RotX / RotY / RotZ on the avatar AND mirrors
      the three sliders, so tracks, labels and avatar agree on 0 deg. }
    AttRotResetBtn := TButton.Create(Self);
    AttRotResetBtn.Parent := FCurrentTab;
    AttRotResetBtn.Position.X := 610;
    AttRotResetBtn.Position.Y := FNextY;
    AttRotResetBtn.Width := BTN_W;
    AttRotResetBtn.Text := '0° Reset Rotation';
    AttRotResetBtn.OnClick := OnAttRotReset;
    FNextY := FNextY + 40;
    { Back into the left column's flow. }
    FNextY := LeftY;
    { Mirror the live attachment set (a preset may already have restored
      some) and load the first entry's properties if one exists. }
    RefreshAttachmentList;
    SyncSelectedAttachmentUi;

    { ---- Tab 5: Face / Animation ---- }
    FCurrentTab := NewTab('Face / Animation');
    AddSection('EMOTION');
    FEmotionCombo := AddCombo(tgEmotion, 'Emotion', ['Neutral', 'Thinking', 'Happy', 'Alert'], Ord(GChaos.EmotionMode));
    AddSection('FACE');
    AddLabel('Mouth and eyes drive the holo shader (jaw hinge, dim-blink).');
    AddTrack(tgMouthOpen, 'Mouth open', 0.0, 1.0, 0.02, GChaos.MouthOpen);
    AddTrack(tgEyeOpeness, 'Eye openess', 0.0, 1.0, 0.02, GChaos.EyeOpeness);
    { Visible share of the eye sphere: 1.00 keeps the whole eyeball, 0.30
      leaves only the frontmost 30 percent - feeds uEyeFrontRatio in both
      the holo and the depth pass. }
    FTbEyeFrontRatio := AddTrack(tgEyeFrontRatio, 'Eye front visible', 0.05, 1.00, 0.05, GChaos.EyeFrontRatio);
    FTbNeckPivot := AddTrack(tgNeckPivot, 'Neck pivot', 0.0, 1.0, 0.01, GChaos.NeckPivotRatio);
    AddSection('BEHAVIOR');
    { Feature toggles for isolated measurement / disabling - the direct
      counterparts of the TouchEffectsEnabled / IdleLifeMotion /
      NaturalBlinking properties on TSkChaos. }
    TouchY := FNextY;
    FTouchEffectsCheck := AddCheck(tgTouchEffects, 'TouchEffects', GChaos.TouchEffectsEnabled);
    { Narrow the checkbox so the style combo and the accent colour picker
      fit onto the same row, directly right of the toggle. }
    FTouchEffectsCheck.Width := 150;
    { Effect style combo: the four entries map 1:1 onto
      TChaosTouchEffectStyle (FMX TComboBox is a pure drop-down list, the
      built-in equivalent of the VCL csDropDownList). }
    FTouchEffectCombo := TComboBox.Create(Self);
    FTouchEffectCombo.Parent := FCurrentTab;
    FTouchEffectCombo.Position.X := CTRL_X + 160;
    FTouchEffectCombo.Position.Y := TouchY;
    FTouchEffectCombo.Width := 140;
    FTouchEffectCombo.Items.Add('Forcefield');
    FTouchEffectCombo.Items.Add('Glow');
    FTouchEffectCombo.Items.Add('ColorFade');
    FTouchEffectCombo.Items.Add('Ripple');
    { Initial selection assigned before OnChange is wired so the
      programmatic setup cannot fire the handler (same pattern as the
      per-part colour pickers). }
    FTouchEffectCombo.ItemIndex := Ord(GChaos.TouchEffectStyle);
    FTouchEffectCombo.Tag := tgTouchEffectStyle;
    FTouchEffectCombo.OnChange := OnComboChange;
    { Touch accent colour picker right beside the style combo, built
      after the same component pattern as the per-part colour
      selectors (TColorComboBox). }
    FTouchEffectColorBox := TColorComboBox.Create(Self);
    FTouchEffectColorBox.Parent := FCurrentTab;
    FTouchEffectColorBox.Position.X := CTRL_X + 310;
    FTouchEffectColorBox.Position.Y := TouchY;
    FTouchEffectColorBox.Width := 100;
    FTouchEffectColorBox.Color := GChaos.TouchEffectColor;
    FTouchEffectColorBox.OnChange := OnTouchEffectColorChange;
    { Both selectors follow the TouchEffects checkbox's Checked state. }
    UpdateTouchEffectEnable;
    FIdleLifeCheck := AddCheck(tgIdleLife, 'Idle breathing & micro-glances', GChaos.IdleLifeMotion);
    FNaturalBlinkCheck := AddCheck(tgNaturalBlink, 'Natural random blinking', GChaos.NaturalBlinking);

    {   layout fix - MOUTH FORCEFIELD lives HERE now (moved out of
      the Mesh tab, which the parts scroll + right rotation column fill
      completely): under BEHAVIOR is plenty of room. Mouth Y places the
      lip slit's height per .glb model (head vs. bust, uSpeechYOffset),
      Mouth force scales the lip impulse (uMouthForce), Mouth width the
      slit's horizontal extent (uMouthWidth). All three are pure
      uniforms - drags apply on the very next frame, no rebuild. Test TTS
      directly below speaks a short line through the same SpeakVoice the
      AI answers use, so the lip-slit forcefield's Y / force / width
      effect is visible immediately while tuning - no tab switch.
      Layout per column (CTRL_W = 560): Mouth Y @ 0, force @ 190, width @
      380, each ~170 wide. }
    AddSection('MOUTH FORCEFIELD');
    FTbSpeechYOffset := AddTrackAt(tgSpeechYOffset, 'Mouth Y', -0.25, 0.35, 0.01, GChaos.SpeechYOffset, CTRL_X, 170);
    FTbMouthForce := AddTrackAt(tgMouthForce, 'Mouth force', 0.0, 2.0, 0.05, GChaos.MouthForce, CTRL_X + 190, 170);
    FTbMouthWidth := AddTrackAt(tgMouthWidth, 'Mouth width', 0.08, 0.60, 0.01, GChaos.MouthWidth, CTRL_X + 380, 180);
    FNextY := FNextY + 44;
    { Small Test TTS button directly under the row. }
    FTestTtsMouthBtn := TButton.Create(Self);
    FTestTtsMouthBtn.Parent := FCurrentTab;
    FTestTtsMouthBtn.Position.X := CTRL_X;
    FTestTtsMouthBtn.Position.Y := FNextY;
    FTestTtsMouthBtn.Width := 130;
    FTestTtsMouthBtn.Text := 'Test TTS';
    FTestTtsMouthBtn.OnClick := OnTestTtsMouth;
    FNextY := FNextY + 36;

    { ---- Tab 6: Desktop Overlay ---- }
    FCurrentTab := NewTab('Desktop Overlay');
    AddSection('ALIVE HIGHLIGHTER');
    { Test turns on mouse-follow mode: the entity chases the live cursor
      (converted into GChaos' local frame every frame) instead of flying to
      a one-off rectangle. Dismiss turns the mode off and walks the entity
      out with its exit animation. }
    AddButton('Test highlighter (follow mouse)', OnTestHighlighter);
    AddButton('Dismiss highlighter', OnDismissHighlight);
    AddLabel('The highlighter entity is drawn by the desktop overlay on Form1, tinted with the accent colour.');
    AddSection('POSITION & SIZE');
    { Drag mode hands the avatar mouse input (click-through off) so the
      left button can carry it around the screen. }
    FDragCheck := AddCheck(tgDragMode, 'Drag avatar with mouse', GChaos.DragMode);
    { Auto-dim: eases the avatar alpha toward AUTO_DIM_ALPHA while the
      cursor hovers its screen rect, back to full when it leaves. }
    FAutoDimCheck := AddCheck(tgAutoDim, 'Auto-dim on mouseover', GChaos.AutoDimOnHover);
    FNextY := FNextY + 4;
    FTbAvatarSize := AddTrack(tgAvatarSize, 'Avatar size (px)', 140, 1200, 4, GChaos.Width);
    { Send to Screen button REMOVED: redundant next to the monitor dropdown -
      the monitor selection already moves and exactly fits the overlay
      window onto the picked display (see the FMonitorMenu pick handler),
      so a second button only duplicated the entry path. The multi-monitor
      machinery itself (DisplayCount / DisplayInfo / SendToDisplay /
      OnPickMonitor) stays fully intact. }
    AddSection('PRESETS');
    { The per-head slot saves next to the executable, where the automatic
      reload finds it; the two dialog buttons cover sharing setups between
      heads or machines. }
    AddButton('Save preset for this head', OnSaveHeadPreset);
    AddButton('Save preset as...', OnSavePresetAs);
    AddButton('Load preset...', OnLoadPreset);

    { ---- Tab 7: System / Performance ---- }
    FCurrentTab := NewTab('System / Performance');
    AddSection('FRAME RATE');
    AddCheck(tgActive, 'Active', GChaos.Active);
    FAdaptiveCheck := AddCheck(tgAdaptiveFPS, 'Adaptive FPS', GChaos.AdaptiveFPS);
    AddSection('WINDOW');
    AddCheck(tgMouseFollow, 'Mouse follow', GChaos.MouseFollow);
    AddCheck(tgStayOnTop, 'Stay on top', GChaos.StayOnTop);
    AddCheck(tgClickThrough, 'Click-through', GChaos.ClickThrough);
    FTbActiveFPS := AddTrack(tgActiveTargetFPS, 'Active target FPS', 5, 120, 1, GChaos.ActiveTargetFPS);
    FTbIdleFPS := AddTrack(tgIdleTargetFPS, 'Idle target FPS', 1, 60, 1, GChaos.IdleTargetFPS);
    FTbIdleTimeout := AddTrack(tgIdleTimeout, 'Idle timeout (s)', 0.5, 30, 0.5, GChaos.IdleTimeoutSec);
    AddSection('LIVE');
    FFpsLabel := AddLabel('Real FPS: -');
    FIdleLabel := AddLabel('Idle: -');
    {   - Director Sidebar entry: opens / hides the dockable darkmode
      direction panel. Placed at the System tab's end so the LIVE read-outs
      stay at their familiar spot. }
    AddSection('DIRECTOR');
    AddButton('Director Sidebar', OnToggleSideBar);

    { ---- Tab 8: AI & Voice ---- }
    FCurrentTab := NewTab('Voice');
    AddSection('VOICE');
    { Two INDEPENDENT toggles instead of one coupled master switch:
      TTS-only starts just ma_engine + TYutaniPiperTTS (no capture device,
      no libvosk.dll), STT-only starts just ma_device capture + Vosk (AI
      answers appear as text + head gestures, no audio). Pure text chat
      (Ask / Send to AI below) works with both off. }
    FTtsEnableCheck := AddCheck(60, 'Enable TTS (Voice Output)', False);
    FTtsEnableCheck.OnChange := OnTtsEnableToggle;
    FSttEnableCheck := AddCheck(61, 'Enable STT (Microphone / Vosk)', False);
    FSttEnableCheck.OnChange := OnSttEnableToggle;
    { OBS / creator mode: the microphone only drives the mouth animation;
      recognized text is never sent to the AI. }
    FMicLipSyncCheck := AddCheck(62, 'Mic Lip-Sync Only (OBS Mode)', False);
    FMicLipSyncCheck.OnChange := OnMicLipSyncToggle;
    {   - Mouth Y moved to the Mesh tab's 3D ROTATION neighbourhood
      (Mouth Y / Mouth force / Mouth width + Test TTS row): this tab stays
      about the pipeline / models, the mouth geometry tuning lives with
      the mesh now. }
    AddSection('STT / TTS MODELS');
    {   - STT engine selector right above the model combo: Vosk (fast
      streaming) or Whisper (multilingual + punctuation + GPU Vulkan).
      The model combo below re-scans its source with the pick (vosk\*
      folders vs whisper\*.bin GGML files) and the whisper option row
      enables only in the Whisper mode. ItemIndex is assigned before
      OnChange is wired so the programmatic setup cannot fire the handler. }
    AddLabel('STT Engine:');
    FSttEngineCombo := TComboBox.Create(Self);
    FSttEngineCombo.Parent := FCurrentTab;
    FSttEngineCombo.Position.X := CTRL_X;
    FSttEngineCombo.Position.Y := FNextY;
    FSttEngineCombo.Width := CTRL_W;
    FSttEngineCombo.Tag := 66;
    FSttEngineCombo.Items.Add('Vosk (Fast Streaming)');
    FSttEngineCombo.Items.Add('Whisper (Multilingual + GPU)');
    FSttEngineCombo.ItemIndex := 0;
    FSttEngineCombo.OnChange := OnSttEngineChange;
    FNextY := FNextY + 40;
    { Compact Whisper option row: decoder language + GPU (Vulkan) toggle,
      enabled only while the Whisper engine is selected (UpdateSttEngineUi
      grays it out in the Vosk mode). Both persist in ai.ini [Voice]
      (WhisperLanguage / WhisperUseGPU). }
    FWhisperLangLbl := AddLabelAt('Whisper Language:', CTRL_X, 140);
    FWhisperLangCombo := TComboBox.Create(Self);
    FWhisperLangCombo.Parent := FCurrentTab;
    FWhisperLangCombo.Position.X := CTRL_X;
    FWhisperLangCombo.Position.Y := FNextY + 20;
    FWhisperLangCombo.Width := 140;
    FWhisperLangCombo.Tag := 67;
    FWhisperLangCombo.Items.Add('auto');
    FWhisperLangCombo.Items.Add('de');
    FWhisperLangCombo.Items.Add('en');
    FWhisperLangCombo.ItemIndex := 0;
    FWhisperLangCombo.OnChange := OnWhisperOptionChange;
    FWhisperGpuCheck := TCheckBox.Create(Self);
    FWhisperGpuCheck.Parent := FCurrentTab;
    FWhisperGpuCheck.Position.X := CTRL_X + 150;
    FWhisperGpuCheck.Position.Y := FNextY + 26;
    FWhisperGpuCheck.Width := 300;
    FWhisperGpuCheck.Text := 'Whisper GPU (Vulkan)';
    FWhisperGpuCheck.IsChecked := True;
    FWhisperGpuCheck.OnChange := OnWhisperOptionChange;
    FNextY := FNextY + 64;
    UpdateSttEngineUi;
    { Vosk model combo: auto-scan of vosk\* folders + manual Browse. The
      caption's scan-source hint follows the engine pick; the label is
      kept in FSttModelLbl so UpdateSttEngineUi can re-text it. }
    FSttModelLbl := AddLabel('Vosk STT Model (auto-scan vosk\\*):');
    FVoskCombo := TComboBox.Create(Self);
    FVoskCombo.Parent := FCurrentTab;
    FVoskCombo.Position.X := CTRL_X;
    FVoskCombo.Position.Y := FNextY;
    FVoskCombo.Width := CTRL_W - 110;
    FVoskCombo.Tag := 60;
    FVoskCombo.OnChange := OnVoskComboChange;
    FVoskBrowseBtn := TButton.Create(Self);
    FVoskBrowseBtn.Parent := FCurrentTab;
    FVoskBrowseBtn.Position.X := CTRL_X + CTRL_W - 100;
    FVoskBrowseBtn.Position.Y := FNextY;
    FVoskBrowseBtn.Width := 96;
    FVoskBrowseBtn.Text := 'Browse...';
    FVoskBrowseBtn.OnClick := OnBrowseVosk;
    FNextY := FNextY + 40;
    { Reload re-scans the model folders (new files / drives). Compact 110-px
      width so the whole model-acquisition row fits: Reload models +
      Download Whisper + Download Vosk Models + Download Piper Voices
      share the 560-px row. }
    ReloadBtn := TButton.Create(Self);
    ReloadBtn.Parent := FCurrentTab;
    ReloadBtn.Position.X := CTRL_X;
    ReloadBtn.Position.Y := FNextY;
    ReloadBtn.Width := 110;
    ReloadBtn.Text := 'Reload models';
    ReloadBtn.OnClick := OnReloadModels;
    {   - Whisper model download: opens the whisper.cpp GGML model tree on
      Hugging Face (the ggml-*.bin files the whisper\\*.bin scan expects)
      - the same one-click source pattern as the Vosk / Piper buttons
      beside it. }
    FDownloadWhisperBtn := TButton.Create(Self);
    FDownloadWhisperBtn.Parent := FCurrentTab;
    FDownloadWhisperBtn.Position.X := CTRL_X + 120;
    FDownloadWhisperBtn.Position.Y := FNextY;
    FDownloadWhisperBtn.Width := 120;
    FDownloadWhisperBtn.Text := 'Download Whisper';
    FDownloadWhisperBtn.OnClick := OnDownloadWhisperClick;
    { Download buttons: open the official model download pages in the
      browser - compact width, placed right of Reload models so the whole
      model-acquisition row stays together. }
    FDownloadVoskBtn := TButton.Create(Self);
    FDownloadVoskBtn.Parent := FCurrentTab;
    FDownloadVoskBtn.Position.X := CTRL_X + 250;
    FDownloadVoskBtn.Position.Y := FNextY;
    FDownloadVoskBtn.Width := 150;
    FDownloadVoskBtn.Text := 'Download Vosk Models';
    FDownloadVoskBtn.OnClick := OnDownloadVoskModels;
    FDownloadPiperBtn := TButton.Create(Self);
    FDownloadPiperBtn.Parent := FCurrentTab;
    FDownloadPiperBtn.Position.X := CTRL_X + 410;
    FDownloadPiperBtn.Position.Y := FNextY;
    FDownloadPiperBtn.Width := 150;
    FDownloadPiperBtn.Text := 'Download Piper Voices';
    FDownloadPiperBtn.OnClick := OnDownloadPiperVoices;
    FNextY := FNextY + 34;
    {   layout cleanup: the third download button (Sherpa-ONNX
      DLLs, release v1.13.8 assets) is removed - the DLLs ship inside
      the release, so the link had no audience. Download Vosk Models /
      Download Piper Voices stay. }
    AddLabel('Piper TTS Voice (auto-scan sherpa\\* - sherpa_v2\\*):');
    FPiperCombo := TComboBox.Create(Self);
    FPiperCombo.Parent := FCurrentTab;
    FPiperCombo.Position.X := CTRL_X;
    FPiperCombo.Position.Y := FNextY;
    FPiperCombo.Width := CTRL_W - 110;
    FPiperCombo.Tag := 61;
    FPiperCombo.OnChange := OnPiperComboChange;
    FPiperBrowseBtn := TButton.Create(Self);
    FPiperBrowseBtn.Parent := FCurrentTab;
    FPiperBrowseBtn.Position.X := CTRL_X + CTRL_W - 100;
    FPiperBrowseBtn.Position.Y := FNextY;
    FPiperBrowseBtn.Width := 96;
    FPiperBrowseBtn.Text := 'Browse...';
    FPiperBrowseBtn.OnClick := OnBrowsePiper;
    FNextY := FNextY + 44;
    {   - Paket B - Piper speaker ID: multi-speaker voices (num_speakers >
      1 in the .onnx.json) switch their persona through this id. The spin
      row sits right under the voice combo; Max starts wide (99) and is
      clamped to the loaded voice's real range by SyncSpeakerRange on
      every panel show / after a voice (re)load - single-speaker voices
      pin 0. The live avatar's VoiceSpeakerCount drives the clamp, so the
      .onnx.json sidecar is the single source of truth. }
    AddLabel('Speaker ID (multi-voice .onnx):');
    FSpeakerSpin := TSpinBox.Create(Self);
    FSpeakerSpin.Parent := FCurrentTab;
    FSpeakerSpin.Position.X := CTRL_X;
    FSpeakerSpin.Position.Y := FNextY;
    FSpeakerSpin.Width := 120;
    FSpeakerSpin.Min := 0;
    FSpeakerSpin.Max := 99;
    FSpeakerSpin.Value := 0;
    FSpeakerSpin.CanFocus := True;
    FSpeakerSpin.OnChange := OnSpeakerSpinChange;
    with TButton.Create(Self) do
    begin
      Parent := FCurrentTab;
      Position.X := CTRL_X + 130;
      Position.Y := FNextY;
      Width := 110;
      Text := 'Test TTS';
      OnClick := OnTestTts;
    end;

    FNextY := FNextY + 44;
    {   - Fix 4: the Voice tab's OWN status label - pipeline states
      (Listening / Speaking / Fallback) belong to the voice stack, not to
      the AI endpoint config. Same multi-line treatment as the old
      combined label: WordWrap + ~52 px so long fallback reasons wrap
      instead of being cut off. }
    FVoiceOnlyStatusLbl := AddLabel('Status: Idle');
    FVoiceOnlyStatusLbl.WordWrap := True;
    FVoiceOnlyStatusLbl.Height := 52;

    { ---- Tab: AI (endpoint / presets / live test) ----------------------
      Fix 4: the former 'AI ENDPOINT' + 'LIVE TEST' sections moved off the
      crowded combined tab into their OWN 'AI' tab - preset ring, endpoint
      edits, system prompt and the live test all get full-width room, and
      the voice stack (toggles / models / speaker spin) stays on 'Voice'
      where it belongs. }
    FCurrentTab := NewTab('AI');
    AddSection('AI ENDPOINT');
    {   - LLM master switch: False drops chat requests before the
      HTTP client fires (offline demos never surface HTTP-429 quota
      errors); voice / direct speak stay fully functional. Persisted in
      ai.ini [AI] Enabled; applied to the avatar right in
      LoadAiSettings and on every toggle here. Default ON. }
    FAiEnableCheck := AddCheck(63, 'Enable AI (LLM Chat)', True);
    FAiEnableCheck.OnChange := OnAiEnableToggle;
    {   - provider preset ring (ai.ini [Preset_x]): the combo lists
      every stored preset ('Name - Model' for readability), Save Preset
      overwrites the selected entry with the endpoint edits below, New
      clones the edits into a fresh entry, Delete removes the selected
      one. Selecting an entry loads its BaseURL / API key / model into the
      edits AND pushes them live - the endpoint fields below become a
      view of the active preset. }
    AddLabel('AI Preset:');
    FAiPresetCombo := TComboBox.Create(Self);
    FAiPresetCombo.Parent := FCurrentTab;
    FAiPresetCombo.Position.X := CTRL_X;
    FAiPresetCombo.Position.Y := FNextY;
    FAiPresetCombo.Width := CTRL_W - 330;
    FAiPresetCombo.Tag := 64;
    FAiPresetCombo.OnChange := OnAiPresetComboChange;
    FSavePresetBtn := TButton.Create(Self);
    FSavePresetBtn.Parent := FCurrentTab;
    FSavePresetBtn.Position.X := CTRL_X + CTRL_W - 320;
    FSavePresetBtn.Position.Y := FNextY;
    FSavePresetBtn.Width := 100;
    FSavePresetBtn.Text := 'Save Preset';
    FSavePresetBtn.OnClick := OnSavePresetClick;
    FNewPresetBtn := TButton.Create(Self);
    FNewPresetBtn.Parent := FCurrentTab;
    FNewPresetBtn.Position.X := CTRL_X + CTRL_W - 214;
    FNewPresetBtn.Position.Y := FNextY;
    FNewPresetBtn.Width := 100;
    FNewPresetBtn.Text := 'New';
    FNewPresetBtn.OnClick := OnNewPresetClick;
    FDeletePresetBtn := TButton.Create(Self);
    FDeletePresetBtn.Parent := FCurrentTab;
    FDeletePresetBtn.Position.X := CTRL_X + CTRL_W - 108;
    FDeletePresetBtn.Position.Y := FNextY;
    FDeletePresetBtn.Width := 100;
    FDeletePresetBtn.Text := 'Delete';
    FDeletePresetBtn.OnClick := OnDeletePresetClick;
    FNextY := FNextY + 34;
    { Auto failover: on HTTP 429 / quota exhaustion the client parks the
      active preset for 5 minutes, switches to the next preset with a
      valid key (or a local Ollama endpoint) and retries the SAME
      request once - the combo follows through OnPresetChanged. }
    FAutoFailoverCheck := AddCheck(65, 'Auto-Switch Preset on Quota Limit (429)', True);
    FAutoFailoverCheck.OnChange := OnAutoFailoverToggle;
    { Any OpenAI-compatible chat/completions endpoint. Defaults match an
      Ollama server on this machine. }
    AddLabel('AI Base URL:');
    FBaseUrlEdit := TEdit.Create(Self);
    FBaseUrlEdit.Parent := FCurrentTab;
    FBaseUrlEdit.Position.X := CTRL_X;
    FBaseUrlEdit.Position.Y := FNextY;
    FBaseUrlEdit.Width := CTRL_W;
    FBaseUrlEdit.OnChange := OnAiSettingChange;
    { OnTyping fires per keystroke (FMX OnChange waits for focus loss on
      some platforms) - the endpoint config must land in ai.ini at EVERY
      intermediate state so a tray quit mid-typing cannot lose it. OnExit +
      OnKeyUp catch what OnTyping misses: clipboard pastes (Ctrl+V / right
      click insert) fire NEITHER OnTyping nor OnChange until focus leaves. }
    FBaseUrlEdit.OnTyping := OnAiSettingChange;
    FBaseUrlEdit.OnExit := OnAiSettingChange;
    FBaseUrlEdit.OnKeyUp := OnAiKeyUp;
    FNextY := FNextY + 34;
    AddLabel('AI Model:');
    FModelEdit := TEdit.Create(Self);
    FModelEdit.Parent := FCurrentTab;
    FModelEdit.Position.X := CTRL_X;
    FModelEdit.Position.Y := FNextY;
    { Full CTRL_W width: the left column is strictly Cloud / API Presets -
      the GGUF pick lives in its OWN row on the AI BACKEND column (right),
      so the cloud model id edit shares its row with nothing. }
    FModelEdit.Width := CTRL_W;
    FModelEdit.OnChange := OnAiSettingChange;
    FModelEdit.OnTyping := OnAiSettingChange;
    FModelEdit.OnExit := OnAiSettingChange;
    FModelEdit.OnKeyUp := OnAiKeyUp;
    FNextY := FNextY + 34;
    AddLabel('API Key (optional):');
    FApiKeyEdit := TEdit.Create(Self);
    FApiKeyEdit.Parent := FCurrentTab;
    FApiKeyEdit.Position.X := CTRL_X;
    FApiKeyEdit.Position.Y := FNextY;
    FApiKeyEdit.Width := CTRL_W;
    FApiKeyEdit.Password := True;
    FApiKeyEdit.OnChange := OnAiSettingChange;
    FApiKeyEdit.OnTyping := OnAiSettingChange;
    FApiKeyEdit.OnExit := OnAiSettingChange;
    FApiKeyEdit.OnKeyUp := OnAiKeyUp;
    FNextY := FNextY + 34;
    AddLabel('System Prompt:');
    { Multi-line TMemo (not a single-line TEdit): the system prompt is a
      whole paragraph, and TMemo.Text works the same as TEdit.Text for the
      INI (Save/Load) - no OnTyping needed, TMemo fires OnChange per line. }
    FSystemPromptEdit := TMemo.Create(Self);
    FSystemPromptEdit.Parent := FCurrentTab;
    FSystemPromptEdit.Position.X := CTRL_X;
    FSystemPromptEdit.Position.Y := FNextY;
    FSystemPromptEdit.Width := CTRL_W;
    FSystemPromptEdit.Height := 60;
    FSystemPromptEdit.OnChange := OnAiSettingChange;
    FNextY := FNextY + 64;
    AddSection('LIVE TEST');
    { Ask / Say something... + Send to AI + Test TTS + status label. }
    AddLabel('Ask / Say something...');
    FAskEdit := TEdit.Create(Self);
    FAskEdit.Parent := FCurrentTab;
    FAskEdit.Position.X := CTRL_X;
    FAskEdit.Position.Y := FNextY;
    FAskEdit.Width := CTRL_W - 200;
    FNextY := FNextY + 36;
    FSendBtn := TButton.Create(Self);
    FSendBtn.Parent := FCurrentTab;
    FSendBtn.Position.X := CTRL_X;
    FSendBtn.Position.Y := FNextY;
    FSendBtn.Width := 130;
    FSendBtn.Text := 'Send to AI';
    FSendBtn.OnClick := OnAskSend;
    FTestTtsBtn := TButton.Create(Self);
    FTestTtsBtn.Parent := FCurrentTab;
    FTestTtsBtn.Position.X := CTRL_X + 140;
    FTestTtsBtn.Position.Y := FNextY;
    FTestTtsBtn.Width := 130;
    FTestTtsBtn.Text := 'Test TTS';
    FTestTtsBtn.OnClick := OnTestTts;
    FNextY := FNextY + 44;
    { Status label: multi-line capable - word wrap on and ~52 px height so
      AI answers in text-only mode ('AI: ...') and long fallback reasons
      wrap instead of being cut off after the first line. This is the AI
      tab's status label (the Voice tab got its own FVoiceOnlyStatusLbl
      when the combined tab was split). }
    FStatusLabel := AddLabel('Status: Idle');
    FStatusLabel.WordWrap := True;
    FStatusLabel.Height := 52;
    FNextY := FNextY + 40;

    { Right-hand AI TOOLS & PERMISSIONS column (same mechanics as the Mesh
      tab's 3D ROTATION column): the row cursor is saved, rewound to the
      tab's top and restored afterwards. Width 360 (610..970) leaves the
      50-px gutter to the 1000-px panel edge. The checkboxes gate the
      AI-triggerable tools on the avatar; every change persists through
      ai.ini [Tools] and re-applies onto GChaos (which also refreshes the
      client's system-prompt tool hints). }
    LeftY := FNextY;
    FNextY := 12;
    {   - AI BACKEND switch at the right column's top: Cloud / API Presets
      (the classic endpoint edits + preset ring in the LEFT column) vs
      Local Llama (Offline GGUF, in-process backend with its own model
      path below). The hard split keeps a GGUF pick AWAY from the cloud
      endpoint keys - the active [Preset_x] entry and the stored endpoint
      survive every offline detour unchanged. }
    AddLabelAt('-- AI BACKEND --', 610, 360);
    FNextY := FNextY + 24;
    rbAiCloudPreset := TRadioButton.Create(Self);
    rbAiCloudPreset.Parent := FCurrentTab;
    rbAiCloudPreset.Position.X := 610;
    rbAiCloudPreset.Position.Y := FNextY;
    rbAiCloudPreset.Width := 360;
    rbAiCloudPreset.Text := 'Cloud / API Presets';
    rbAiCloudPreset.GroupName := 'AiBackendMode';
    { IsChecked is assigned before OnChange is wired so the programmatic
      setup cannot fire the mode switch. }
    rbAiCloudPreset.IsChecked := True;
    rbAiCloudPreset.OnChange := OnAiBackendModeChange;
    FNextY := FNextY + 28;
    rbAiLocalLlama := TRadioButton.Create(Self);
    rbAiLocalLlama.Parent := FCurrentTab;
    rbAiLocalLlama.Position.X := 610;
    rbAiLocalLlama.Position.Y := FNextY;
    rbAiLocalLlama.Width := 360;
    rbAiLocalLlama.Text := 'Local Llama (Offline GGUF)';
    rbAiLocalLlama.GroupName := 'AiBackendMode';
    rbAiLocalLlama.IsChecked := False;
    rbAiLocalLlama.OnChange := OnAiBackendModeChange;
    FNextY := FNextY + 28;
    { Dedicated GGUF model row for the offline backend: the edit + Browse
      .gguf... live ONLY here - the cloud column keeps the untouched
      full-width model edit, and a pick can never overwrite it. }
    FLlamaModelEdit := TEdit.Create(Self);
    FLlamaModelEdit.Parent := FCurrentTab;
    FLlamaModelEdit.Position.X := 610;
    FLlamaModelEdit.Position.Y := FNextY;
    FLlamaModelEdit.Width := 254;
    FLlamaModelEdit.OnChange := OnLlamaSettingChange;
    { OnTyping fires per keystroke - the GGUF path lands in ai.ini at every
      intermediate state, matching the cloud edits' persistence behavior. }
    FLlamaModelEdit.OnTyping := OnLlamaSettingChange;
    FBrowseGgufBtn := TButton.Create(Self);
    FBrowseGgufBtn.Parent := FCurrentTab;
    FBrowseGgufBtn.Position.X := 610 + 258;
    FBrowseGgufBtn.Position.Y := FNextY;
    FBrowseGgufBtn.Width := 100;
    FBrowseGgufBtn.Text := 'Browse .gguf...';
    FBrowseGgufBtn.OnClick := OnBrowseGgufClick;
    FNextY := FNextY + 32;
    { GPU offload (Vulkan / CUDA when a backend DLL is present, CPU
      fallback otherwise) and CPU threads for the local://llama path.
      Persisted in ai.ini [AI] LlamaUseGPU / LlamaThreads (defaults
      True / 4); ApplyAiSettingsToChaos forwards both onto the avatar's AI
      client, and a changed value reloads the local model on the next ask. }
    FLlamaGpuCheck := TCheckBox.Create(Self);
    FLlamaGpuCheck.Parent := FCurrentTab;
    FLlamaGpuCheck.Position.X := 610;
    FLlamaGpuCheck.Position.Y := FNextY;
    FLlamaGpuCheck.Width := 180;
    FLlamaGpuCheck.Text := 'GPU (Vulkan)';
    FLlamaGpuCheck.IsChecked := True;
    FLlamaGpuCheck.OnChange := OnLlamaSettingChange;
    AddLabelAt('Threads', 610 + 190, 60);
    FLlamaThreadsSpin := TSpinBox.Create(Self);
    FLlamaThreadsSpin.Parent := FCurrentTab;
    FLlamaThreadsSpin.Position.X := 610 + 290;
    FLlamaThreadsSpin.Position.Y := FNextY;
    FLlamaThreadsSpin.Width := 70;
    FLlamaThreadsSpin.Min := 1;
    FLlamaThreadsSpin.Max := 32;
    FLlamaThreadsSpin.Value := 4;
    FLlamaThreadsSpin.CanFocus := True;
    FLlamaThreadsSpin.OnChange := OnLlamaSettingChange;
    FNextY := FNextY + 30;

    { Right-hand AI TOOLS & PERMISSIONS column (same mechanics as the Mesh
      tab's 3D ROTATION column): shifted cleanly below the AI BACKEND
      switch and its Local Llama row. The checkboxes gate the
      AI-triggerable tools on the avatar; every change persists through
      ai.ini [Tools] and re-applies onto GChaos (which also refreshes the
      client's system-prompt tool hints). }
    AddLabelAt('-- AI TOOLS & PERMISSIONS --', 610, 360);
    FNextY := FNextY + 24;
    FAllowTsfCheck := TCheckBox.Create(Self);
    FAllowTsfCheck.Parent := FCurrentTab;
    FAllowTsfCheck.Position.X := 610;
    FAllowTsfCheck.Position.Y := FNextY;
    FAllowTsfCheck.Width := 360;
    FAllowTsfCheck.Text := 'Allow TinySoundFont (SoundFont MIDI)';
    FAllowTsfCheck.IsChecked := True;
    FAllowTsfCheck.OnChange := OnAllowTsfToggle;
    FNextY := FNextY + 30;


    {   - SF2 picker right under the TinySoundFont permission: Load SF2...
      opens the .sf2 file dialog (filter SoundFonts (*.sf2), EXE folder
      preselected), the label beside shows the active font file. The pick
      persists as ai.ini [Tools] SoundFontPath and goes live on the avatar
      immediately; the startup load resolves it with the 8bitsf.SF2 EXE
      fallback (see LoadAiSettings / ResolveSf2Path). }
    FLoadSf2Btn := TButton.Create(Self);
    FLoadSf2Btn.Parent := FCurrentTab;
    FLoadSf2Btn.Position.X := 610;
    FLoadSf2Btn.Position.Y := FNextY;
    FLoadSf2Btn.Width := 110;
    FLoadSf2Btn.Text := 'Load SF2...';
    FLoadSf2Btn.OnClick := OnLoadSf2Click;
    FSf2Lbl := AddLabelAt('SF2: 8bitsf.SF2', 726, 244);
    FNextY := FNextY + 34;
    FAllowSedaiCheck := TCheckBox.Create(Self);
    FAllowSedaiCheck.Parent := FCurrentTab;
    FAllowSedaiCheck.Position.X := 610;
    FAllowSedaiCheck.Position.Y := FNextY;
    FAllowSedaiCheck.Width := 360;
    FAllowSedaiCheck.Text := 'Allow SedaiAudio (Synthesizer)';
    FAllowSedaiCheck.IsChecked := True;
    FAllowSedaiCheck.OnChange := OnAllowSedaiToggle;
    FNextY := FNextY + 30;
    FAllowMrxCheck := TCheckBox.Create(Self);
    FAllowMrxCheck.Parent := FCurrentTab;
    FAllowMrxCheck.Position.X := 610;
    FAllowMrxCheck.Position.Y := FNextY;
    FAllowMrxCheck.Width := 360;
    FAllowMrxCheck.Text := 'Allow MediaRevolutionX Control (UDP Player)';
    FAllowMrxCheck.IsChecked := True;
    FAllowMrxCheck.OnChange := OnAllowMrxToggle;
    FNextY := FNextY + 30;

    FAllowMouseCtrlCheck := TCheckBox.Create(Self);
    FAllowMouseCtrlCheck.Parent := FCurrentTab;
    FAllowMouseCtrlCheck.Position.X := 610;
    FAllowMouseCtrlCheck.Position.Y := FNextY;
    FAllowMouseCtrlCheck.Width := 360;
    FAllowMouseCtrlCheck.Text := 'Allow Mouse Control';
    FAllowMouseCtrlCheck.IsChecked := True;
    FAllowMouseCtrlCheck.OnChange := OnAllowMouseToggle;
    FNextY := FNextY + 30;

    FAllowOpenRGBCheck := TCheckBox.Create(Self);
    FAllowOpenRGBCheck.Parent := FCurrentTab;
    FAllowOpenRGBCheck.Position.X := 610;
    FAllowOpenRGBCheck.Position.Y := FNextY;
    FAllowOpenRGBCheck.Width := 360;
    FAllowOpenRGBCheck.Text := 'Allow OpenRGB (PC RGB Lighting)';
    FAllowOpenRGBCheck.IsChecked := True;
    FAllowOpenRGBCheck.OnChange := OnAllowOpenRGBToggle;
    FNextY := FNextY + 30;
    { Back into the left column's flow for whatever follows. }
    FNextY := LeftY;

    { ---- Webcam section -----------------------------------------------------
      Local face tracking + auto glance, all on the avatar's zero-dependency
      webcam module: Face Follow runs the pure-Delphi YCbCr skin tracker at
      160x120 and steers the avatar's gaze (mouse has priority while it
      moves); Auto AI Cam Glance sends a periodic webcam snapshot to the AI
      ONLY on detected room motion (quota saver); Test Cam Snap proves the
      camera works with one on-demand snapshot (LED blinks for the picture
      only). Persistence: ai.ini [Webcam] below in Load/SaveAiSettings. }
    AddSection('WEBCAM');
    FCamFaceFollowCheck := AddCheck(66, 'Webcam Face Follow (Local)', False);
    FCamFaceFollowCheck.OnChange := OnCamFaceFollowToggle;
    FCamAutoWatchCheck := AddCheck(67, 'Auto AI Cam Glance', False);
    FCamAutoWatchCheck.OnChange := OnCamAutoWatchToggle;
    AddLabel('Auto Glance Interval (15..300 s):');
    FCamIntervalSpin := TSpinBox.Create(Self);
    FCamIntervalSpin.Parent := FCurrentTab;
    FCamIntervalSpin.Position.X := CTRL_X;
    FCamIntervalSpin.Position.Y := FNextY;
    FCamIntervalSpin.Width := 140;
    FCamIntervalSpin.Min := 15;
    FCamIntervalSpin.Max := 300;
    FCamIntervalSpin.Value := 60;
    FCamIntervalSpin.CanFocus := True;
    FCamIntervalSpin.OnChange := OnCamIntervalSpinChange;
    FTestCamBtn := TButton.Create(Self);
    FTestCamBtn.Parent := FCurrentTab;
    FTestCamBtn.Position.X := CTRL_X + 160;
    FTestCamBtn.Position.Y := FNextY;
    FTestCamBtn.Width := 130;
    FTestCamBtn.Text := 'Test Cam Snap';
    FTestCamBtn.OnClick := OnTestCamSnap;
    FNextY := FNextY + 34;
    { Live camera state (off / streaming / face + motion), refreshed from
      OnFpsTimer like the status labels above. }
    FCamStatusLbl := AddLabel('Webcam: off');
    FCamStatusLbl.WordWrap := True;
    FCamStatusLbl.Height := 34;
    FNextY := FNextY + 26;

    { ---- Direct Speak (Bypass LLM) --------------------------------------
      Package D moved this into its OWN tab (built further below, after
      the AI & Voice tab finishes): the cramped inline group here cut
      off its preset buttons at the tab's lower edge. }
    { Enter in the ask edit sends the question right away - no mouse detour
      to the Send button needed. }
    FAskEdit.OnKeyDown := OnAskKeyDown;
    { Parallel path arrays behind the model combos BEFORE the first fill -
      FillModelCombos / SelectModelEntry write full paths into them while the
      combos show short names only. }
    FVoskPaths := TStringList.Create;
    FPiperPaths := TStringList.Create;
    { Model combos filled BEFORE the INI load so the saved picks appear in
      them (SelectModelEntry inserts unknown-but-existing paths). The
      load+apply here is the startup pass; OnFormShow repeats the load on
      EVERY panel open so the edits always show the persisted values. }
    { Externally switched styles (sidebar combo, head preset loads) mirror
      into the panel: the avatar fires this hook after every HoloStyle
      change. }
    GChaos.OnHoloStyleChanged := OnChaosStyleChanged;
    FLoadingAiSettings := True;
    try
      FillModelCombos;
      {   - presets BEFORE LoadAiSettings: the avatar's AI client is
        created on demand (empty endpoint first, LoadPresets fills the
        ring AND activates the stored preset right away), so LoadAiSettings
        and its EnsureAIClient below already see the active endpoint. }
      if Assigned(GChaos) then
        GChaos.EnsureAIClient('', '', '', '');
      LoadAiPresets;
      LoadAiSettings;
      { NON-BLOCKING startup activation: the old TThread.Synchronize wrapper
        froze the MAIN thread while SetupPiperVoice loaded the ONNX model
        (multi-second on big voices), stalling the hologram's spawn / idle
        render exactly when the user was watching it. The anonymous thread
        now only waits out the mesh-restore race (2.6 s, no UI work) and
        queues the apply through TThread.Queue - the main thread stays free
        and the avatar keeps rendering while ActivatePendingVoiceAsync runs
        the model load on its own background task (its own completion
        notice "Piper TTS ready" is queued from there). }
      TThread.CreateAnonymousThread(
        procedure
        begin
          Sleep(2600);
          TThread.Queue(nil,
            procedure
            begin
              if (not Application.Terminated) and (Form2 <> nil) then
                Form2.ApplyAiSettingsToChaos;
            end);
        end).Start;
    finally
      FLoadingAiSettings := False;
    end;

    { ---- Tab 9: Info / Debug ---- }
    FCurrentTab := NewTab('Info / Debug');
    AddSection('GPU & SYSTEM INFO');
    { GPU info block: detection runs lazily at the avatar's first GL frame,
      so the label starts pending and RefreshGpuInfo fills it from
      GChaos.GpuInfoText as soon as the snapshot exists (checked again in
      OnFpsTimer). WordWrap + 6 lines of height give the multi-line block
      room. }
    FGpuInfoLbl := AddLabel('GPU detection pending (runs at first frame)...');
    FGpuInfoLbl.WordWrap := True;
    FGpuInfoLbl.Height := 110;
    FNextY := FNextY + 98;
    { Apply Recommended Particle Budget: pushes GpuRecommendedParticles into
      GChaos.ParticleBudget and mirrors the System tab slider, so the
      recommendation is one click instead of a manual slider hunt. }
    FApplyGpuBudgetBtn := TButton.Create(Self);
    FApplyGpuBudgetBtn.Parent := FCurrentTab;
    FApplyGpuBudgetBtn.Position.X := CTRL_X;
    FApplyGpuBudgetBtn.Position.Y := FNextY;
    FApplyGpuBudgetBtn.Width := BTN_W;
    FApplyGpuBudgetBtn.Text := 'Apply Recommended Particle Budget';
    FApplyGpuBudgetBtn.OnClick := OnApplyGpuBudget;
    FNextY := FNextY + 40;
    AddSection('DEBUG LOG');
    { Big read-only multi-line mirror of the avatar's thread-safe debug ring
      buffer (GPU init, Vosk / piper status, AI requests / responses /
      errors). ReadOnly so the user can scroll and MARK text without
      accidentally editing; WordWrap keeps long lines visible. Updated from
      OnFpsTimer ONLY when new lines arrived (serial changed). }
    FDebugMemo := TMemo.Create(Self);
    FDebugMemo.Parent := FCurrentTab;
    FDebugMemo.Position.X := CTRL_X;
    FDebugMemo.Position.Y := FNextY;
    FDebugMemo.Width := CTRL_W;
    FDebugMemo.Height := 300;
    FDebugMemo.ReadOnly := True;
    FDebugMemo.WordWrap := True;
    FDebugMemo.Text := '';
    FLastLogSerial := -1;
    FNextY := FNextY + 310;
    { Copy / Clear buttons in one row: Copy writes the memo text to the
      clipboard (bug reports), Clear empties the mirror AND the avatar's
      ring buffer. }
    FCopyLogBtn := TButton.Create(Self);
    FCopyLogBtn.Parent := FCurrentTab;
    FCopyLogBtn.Position.X := CTRL_X;
    FCopyLogBtn.Position.Y := FNextY;
    FCopyLogBtn.Width := 130;
    FCopyLogBtn.Text := 'Copy Log';
    FCopyLogBtn.OnClick := OnCopyDebugLog;
    FClearLogBtn := TButton.Create(Self);
    FClearLogBtn.Parent := FCurrentTab;
    FClearLogBtn.Position.X := CTRL_X + 140;
    FClearLogBtn.Position.Y := FNextY;
    FClearLogBtn.Width := 130;
    FClearLogBtn.Text := 'Clear Log';
    FClearLogBtn.OnClick := OnClearDebugLog;
    FNextY := FNextY + 34;
    { Package D - "Prims Used" line right under the GPU info block, in the
      Second-Life viewer's spirit: Objects | Verts | Tris | Particles.
      One row only; RefreshGpuInfo keeps it live from GChaos.
      PrimsUsedText. }
    AddSection('PRIMS USED');
    FPrimsLbl := AddLabel('Objects: 0 | Verts: 0 | Tris: 0 | Particles: 0 / 0');
    FPrimsLbl.WordWrap := True;
    FPrimsLbl.Height := 22;
    FNextY := FNextY + 30;
    RefreshGpuInfo;

    { ---- Package D: own Direct Speak tab ----------------------------------
      Moved out of the cramped inline group at the AI & Voice tab's
      lower edge (its preset buttons were cut off) into a full tab so
      every control is completely visible without scrolling. }
    FCurrentTab := NewTab('Direct Speak');
    AddSection('SAY / DIRECT TTS (NO LLM)');
    { Big multi-line memo: type (or paste) anything, press Enter or the
      Speak button, and the text goes STRAIGHT to the avatar's voice
      (piper / GLaDOS or SAPI) - no LLM, no API key, no internet. The
      speech forcefield / lip-sync follow automatically because
      SpeakVoice feeds the same pipeline events the AI answers use.
      Hint (not TextHint - the FMX memo has none): shows through the
      control's hint system while empty. }
    FDirectSpeakEdit := TMemo.Create(Self);
    FDirectSpeakEdit.Parent := FCurrentTab;
    FDirectSpeakEdit.Position.X := CTRL_X;
    FDirectSpeakEdit.Position.Y := FNextY;
    FDirectSpeakEdit.Width := CTRL_W;
    FDirectSpeakEdit.Height := 110;
    FDirectSpeakEdit.Hint := 'Say / Direct TTS';
    { Enter speaks right away (VK_RETURN only - vkEnter is not defined on
      every FMX platform version, see OnAskKeyDown). Key := 0 consumes
      the key so no stray newline lands in the memo. Ctrl+Enter keeps a
      real line break for multi-sentence drafts. }
    FDirectSpeakEdit.OnKeyDown := OnDirectSpeakKeyDown;
    FDirectSpeakBtn := TButton.Create(Self);
    FDirectSpeakBtn.Parent := FCurrentTab;
    FDirectSpeakBtn.Position.X := CTRL_X;
    FDirectSpeakBtn.Position.Y := FNextY + 118;
    FDirectSpeakBtn.Width := 130;
    FDirectSpeakBtn.Text := 'Speak';
    FDirectSpeakBtn.OnClick := OnDirectSpeak;
    FDirectStopBtn := TButton.Create(Self);
    FDirectStopBtn.Parent := FCurrentTab;
    FDirectStopBtn.Position.X := CTRL_X + 140;
    FDirectStopBtn.Position.Y := FNextY + 118;
    FDirectStopBtn.Width := 130;
    FDirectStopBtn.Text := 'Stop';
    FDirectStopBtn.OnClick := OnDirectStop;
    FNextY := FNextY + 162;
    {   cleanup: the six one-click preset buttons (Intro / GLaDOS
      Roast / Aperture Lab / GPU Flex / System Status / CodeRage) are
      REMOVED - the Auto Demo Loop below already serves the same "instant
      voice demo without typing" need from a much richer line pool, and
      the tab now stays a clean editor: text field, Speak / Stop, loop.
      The tab's height budget shrinks accordingly. }
    { Auto Demo Loop: the checkbox owns the timer; every 8 seconds a
      RANDOM line from the internal GLaDOS / sci-fi pool is spoken -
      ideal for video recordings without any cloud LLM. The timer is
      created with the panel and disabled until the box is ticked. }
    FDemoLoopCheck := TCheckBox.Create(Self);
    FDemoLoopCheck.Parent := FCurrentTab;
    FDemoLoopCheck.Position.X := CTRL_X;
    FDemoLoopCheck.Position.Y := FNextY;
    FDemoLoopCheck.Width := CTRL_W;
    FDemoLoopCheck.Text := 'Auto Demo Loop (every 8s)';
    FDemoLoopCheck.OnChange := OnDemoLoopToggle;
    FDemoLoopTimer := TTimer.Create(Self);
    FDemoLoopTimer.Interval := 8000;
    FDemoLoopTimer.OnTimer := OnDemoLoopTick;
    FDemoLoopTimer.Enabled := False;
    FNextY := FNextY + 30;

    FCurrentTab := NewTab('About');

    { The avatar may already run a restored startup preset (last.ini or the
      per-mesh automatic slot): sync every tab to that state now, so the
      panel opens showing the live style, part tints, inner parts and
      sizes instead of constructor defaults. }
    SyncControlsFromChaos;
    RebuildPartsList;
    RebuildInnerPartsList;
  end
  else
  begin
    FCurrentTab := NewTab('Status');
    AddSection('NO GCHAOS ASSIGNED');
    AddLabel('Set GChaos in Unit1 before opening this form.');
  end;

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 400;
  FTimer.OnTimer := OnFpsTimer;
  FTimer.Enabled := True;

  FTabs.TabIndex := 0;
end;

procedure TForm2.FormDestroy(Sender: TObject);
begin
  if Assigned(FTimer) then
    FTimer.Enabled := False;
  { AI & voice settings persist across sessions; writes only when the AI tab
    was actually built (combo assigned), so a nil-field guard is included. }
  if FVoskCombo <> nil then
    SaveAiSettings;
  FLoadingAiSettings := True; //let it here, trust me :D
  FreeAndNil(FVoskPaths);
  FreeAndNil(FPiperPaths);
  FreeAndNil(FPartChecks);
  FreeAndNil(FPartCaptions);
  FreeAndNil(FPartColorBoxes);
  FreeAndNil(FInnerPartLabels);
  FreeAndNil(FInnerPartColorBoxes);
end;

procedure TForm2.SaveSettingsIfBuilt;
begin
  { Public wrapper so Unit1.FormDestroy can flush ai.ini on the way down
    without reaching into the private fields. }
  if FVoskCombo <> nil then
    SaveAiSettings;
end;

procedure TForm2.FormClose(Sender: TObject; var Action: TCloseAction);
begin
  { Hide instead of free so the tray can re-show us. Drag mode survives
    the hide: presets round-trip it, and the tray menu can restore
    click-through while the panel is closed. }
  { AI settings persist on every close (X button, Esc, tray 'close
    panel'): endpoint, model, API key and system prompt land in ai.ini
    even when no single control fired a change event before closing. }
  if FVoskCombo <> nil then
    SaveAiSettings;
  Action := TCloseAction.caHide;
end;

function TForm2.NewTab(const ACaption: string): TTabItem;
begin
  Result := TTabItem.Create(FTabs);
  Result.Parent := FTabs;
  Result.Text := ACaption;
  FNextY := 12;
end;

function TForm2.AddSection(const ACaption: string): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := FCurrentTab;
  Result.Position.X := CTRL_X;
  Result.Position.Y := FNextY + 4;
  Result.Text := '-- ' + ACaption + ' --';
  Result.Width := CTRL_W;
  Result.Height := 20;
  FNextY := FNextY + 30;
end;

function TForm2.AddLabel(const ACaption: string): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := FCurrentTab;
  Result.Position.X := CTRL_X + 4;
  Result.Position.Y := FNextY;
  Result.Text := ACaption;
  Result.Width := CTRL_W;
  Result.Height := 18;
  FNextY := FNextY + 20;
end;

function TForm2.AddLabelAt(const ACaption: string; AX: Single; AWidth: Single): TLabel;
begin
  { Same look as AddLabel but at an explicit X and without consuming a
    row: used by AddTrackAt and any control that shares another control's
    row (e.g. the eye-brightness track beside the eye-part combo). The
    label rides at the row's own top (FNextY was NOT advanced by the
    AddLabel of the row's first control, so its caption sits here too). }
  Result := TLabel.Create(Self);
  Result.Parent := FCurrentTab;
  Result.Position.X := AX + 4;
  Result.Position.Y := FNextY + 2;
  Result.Text := ACaption;
  Result.Width := AWidth;
  Result.Height := 18;
end;

function TForm2.AddTrack(ATag: Integer; const ACaption: string; AMin, AMax, AStep, AValue: Single; AEnabled: Boolean): TTrackBar;
var
  L: TLabel;
  tb: TTrackBar;
  InitialText: string;
const
  { Integer-valued trackbars get a plain integer label (no decimal comma) -
    StepFilter / ParticleBudget / the FPS tiers / the whole-pixel core and
    attachment offsets / the attachment budget / the attachment rotation
    degrees are whole numbers, so "Particle budget: 250000.00" reads wrong. }
  INT_TAGS: set of Byte = [tgStepFilter, tgParticleBudget, tgActiveTargetFPS, tgIdleTargetFPS, tgAvatarSize, tgCoreOffsetX, tgCoreOffsetZ, tgAttOffsetX, tgAttOffsetY, tgAttOffsetZ, tgAttBudget, tgAttRotX, tgAttRotY, tgAttRotZ];
begin
  if ATag in INT_TAGS then
    InitialText := ACaption + ': ' + IntToStr(Round(AValue))
  else
    InitialText := ACaption + ': ' + FormatFloat('0.00', AValue);
  L := AddLabel(InitialText);
  if (ATag >= Low(FValLabels)) and (ATag <= High(FValLabels)) then
    FValLabels[ATag] := L;
  tb := TTrackBar.Create(Self);
  tb.Parent := FCurrentTab;
  tb.Position.X := CTRL_X;
  tb.Position.Y := FNextY;
  tb.Width := CTRL_W;
  tb.Min := AMin;
  tb.Max := AMax;
  tb.Frequency := AStep;
  tb.Value := AValue;
  tb.Tag := ATag;
  tb.Enabled := AEnabled;
  tb.OnChange := OnTrackChange;
  FNextY := FNextY + 46;
  Result := tb;
end;

function TForm2.AddTrackAt(ATag: Integer; const ACaption: string; AMin, AMax, AStep, AValue, AX: Single; AWidth: Single): TTrackBar;
var
  L: TLabel;
  tb: TTrackBar;
begin
  { Compact in-row variant of AddTrack for controls that share their row
    with another control (combo / edit): fixed X, compact width, and NO
    FNextY advance - the caller owns the row's vertical step. The value
    label sits at the row's top (next to the row's own caption label) and
    the track below it, so the row still reads like the full-width
    tracks, just horizontally compressed. }
  L := AddLabelAt(ACaption + ': ' + FormatFloat('0.00', AValue), AX);
  if (ATag >= Low(FValLabels)) and (ATag <= High(FValLabels)) then
    FValLabels[ATag] := L;
  tb := TTrackBar.Create(Self);
  tb.Parent := FCurrentTab;
  tb.Position.X := AX;
  tb.Position.Y := FNextY + 20;
  tb.Width := AWidth;
  tb.Min := AMin;
  tb.Max := AMax;
  tb.Frequency := AStep;
  tb.Value := AValue;
  tb.Tag := ATag;
  tb.OnChange := OnTrackChange;
  Result := tb;
end;

function TForm2.AddCombo(ATag: Integer; const ACaption: string; const AItems: array of string; AIndex: Integer): TComboBox;
var
  I: Integer;
  cb: TComboBox;
begin
  AddLabel(ACaption);
  cb := TComboBox.Create(Self);
  cb.Parent := FCurrentTab;
  cb.Position.X := CTRL_X;
  cb.Position.Y := FNextY;
  cb.Width := CTRL_W;
  for I := 0 to High(AItems) do
    cb.Items.Add(AItems[I]);
  cb.ItemIndex := AIndex;
  cb.Tag := ATag;
  cb.OnChange := OnComboChange;
  FNextY := FNextY + 44;
  Result := cb;
end;

function TForm2.AddCheck(ATag: Integer; const ACaption: string; AChecked: Boolean): TCheckBox;
var
  cb: TCheckBox;
begin
  cb := TCheckBox.Create(Self);
  cb.Parent := FCurrentTab;
  cb.Position.X := CTRL_X;
  cb.Position.Y := FNextY;
  cb.Width := CTRL_W;
  cb.Text := ACaption;
  cb.IsChecked := AChecked;
  cb.Tag := ATag;
  cb.OnChange := OnCheckChange;
  FNextY := FNextY + 30;
  Result := cb;
end;

procedure TForm2.AddButton(const ACaption: string; AOnClick: TNotifyEvent);
var
  btn: TButton;
begin
  btn := TButton.Create(Self);
  btn.Parent := FCurrentTab;
  btn.Position.X := CTRL_X;
  btn.Position.Y := FNextY;
  btn.Width := BTN_W;
  btn.Text := ACaption;
  btn.OnClick := AOnClick;
  FNextY := FNextY + 34;
end;
{==============================================================================
  Per-part checkbox list (live preview)
==============================================================================}

function IsExcludedName(const AName: string): Boolean;
var
  KW, LowName: string;
begin
  LowName := AName.ToLower;
  for KW in TMeshLoadOptions.Default.ExcludeKeywords do
    if (KW <> '') and LowName.Contains(KW.ToLower) then
      Exit(True);
  Result := False;
end;

function IsIncludedPartName(const AName: string): Boolean;
var
  N: string;
begin
  { Manual include mode: a part is visible iff its name is in the live
    filter, matching what the loader emits for a non-empty IncludeNames. }
  for N in GChaos.MeshIncludeNames do
    if SameText(N, AName) then
      Exit(True);
  Result := False;
end;

procedure TForm2.RebuildPartsList;
var
  Names: TArray<string>;
  I: Integer;
  cb: TCheckBox;
  ccb: TColorComboBox;
  OldY: Single;
begin
  { Tear down the previous checkbox grid and its colour pickers. The list is
    rebuilt after every LoadMeshFile/LoadPhotoFile/LoadDepthMap so the
    checkbox set always mirrors the currently loaded mesh's actual mesh-name
    list. }
  while FPartChecks.Count > 0 do
  begin
    cb := FPartChecks.Last;
    cb.Parent := nil;
    cb.Free;
    FPartChecks.Delete(FPartChecks.Count - 1);
  end;
  FPartCaptions.Clear;
  while FPartColorBoxes.Count > 0 do
  begin
    ccb := FPartColorBoxes.Last;
    ccb.Parent := nil;
    ccb.Free;
    FPartColorBoxes.Delete(FPartColorBoxes.Count - 1);
  end;

  if not Assigned(GChaos) then
  begin
    if Assigned(FNoPartsLabel) then
      FNoPartsLabel.Visible := True;
    Exit;

  end;

  Names := GChaos.MeshNames;
  if Length(Names) = 0 then
  begin
    { Photo / depth sources have no named parts to toggle. }
    if Assigned(FNoPartsLabel) then
    begin
      FNoPartsLabel.Visible := True;
      if GChaos.SourceType = srcPhoto then
        FNoPartsLabel.Text := 'Photo source - no named parts.'
      else
        FNoPartsLabel.Text := 'Load a .glb/.obj mesh to see its parts here.';
    end;
    Exit;
  end;

  if Assigned(FNoPartsLabel) then
    FNoPartsLabel.Visible := False;

  { Save/restore the next-row cursor because the parts list is laid out inside
    the scroll box, not on the tab page's main flow. }
  OldY := FNextY;
  FNextY := 6;
  for I := 0 to High(Names) do
  begin
    cb := TCheckBox.Create(Self);
    cb.Parent := FMeshPartsHost;
    cb.Position.X := 8;
    cb.Position.Y := FNextY;
    { Narrower than the host so the per-row colour picker fits on the
      right without the caption running underneath it. }
    cb.Width := CTRL_W - 126;
    cb.Text := Names[I];
    { Default: every part is included. Toggling off removes the part from the
      IncludeNames filter and triggers an immediate reload for live preview.
      A live manual include list wins over the auto-exclude guess, so a
      rebuilt grid reflects an applied preset's per-part visibility. }
    if Length(GChaos.MeshIncludeNames) > 0 then
      cb.IsChecked := IsIncludedPartName(Names[I])
    else
      cb.IsChecked := not IsExcludedName(Names[I]);
    cb.Tag := I;
    cb.OnChange := OnPartToggle;
    FPartChecks.Add(cb);
    FPartCaptions.Add(Names[I]);
    { Compact colour picker on the right of the row: picking a colour tints
      that part live via SetPartColor. The initial value is assigned before
      OnChange is wired so programmatic setup cannot fire the handler; parts
      without an override keep the picker's own default selection. }
    ccb := TColorComboBox.Create(Self);
    ccb.Parent := FMeshPartsHost;
    ccb.Position.X := CTRL_W - 114;
    ccb.Position.Y := FNextY;
    ccb.Width := 90;
    if Cardinal(GChaos.GetPartColor(I)) <> $00000000 then
      ccb.Color := GChaos.GetPartColor(I);
    ccb.Tag := I;
    ccb.OnChange := OnPartColorChange;
    FPartColorBoxes.Add(ccb);
    FNextY := FNextY + 26;
  end;
  FNextY := OldY;
  { The eye-part combo mirrors the same mesh-name list. }
  SyncEyeCombo;
end;

procedure TForm2.RebuildInnerPartsList;
var
  Names: TArray<string>;
  I: Integer;
  lbl: TLabel;
  ccb: TColorComboBox;
  OldY: Single;
begin
  { Tear down the previous core-part rows (name label + colour picker);
    the grid is rebuilt after every LoadInnerMeshFile / ClearInnerMesh so
    it always mirrors the currently loaded core mesh. }
  while FInnerPartColorBoxes.Count > 0 do
  begin
    ccb := FInnerPartColorBoxes.Last;
    ccb.Parent := nil;
    ccb.Free;
    FInnerPartColorBoxes.Delete(FInnerPartColorBoxes.Count - 1);
  end;
  while FInnerPartLabels.Count > 0 do
  begin
    lbl := FInnerPartLabels.Last;
    lbl.Parent := nil;
    lbl.Free;
    FInnerPartLabels.Delete(FInnerPartLabels.Count - 1);
  end;

  if not Assigned(GChaos) then
  begin
    if Assigned(FInnerNoPartsLabel) then
      FInnerNoPartsLabel.Visible := True;
    Exit;
  end;

  Names := GChaos.InnerMeshNames;
  if Length(Names) = 0 then
  begin
    { No core mesh loaded: keep the hint visible. }
    if Assigned(FInnerNoPartsLabel) then
    begin
      FInnerNoPartsLabel.Visible := True;
      FInnerNoPartsLabel.Text := 'Load a .glb/.obj core mesh to tint its parts.';
    end;
    Exit;
  end;

  if Assigned(FInnerNoPartsLabel) then
    FInnerNoPartsLabel.Visible := False;

  { Rows live inside the scroll box, so save/restore the next-row cursor the
    same way the mesh parts list does. }
  OldY := FNextY;
  FNextY := 6;
  for I := 0 to High(Names) do
  begin
    lbl := TLabel.Create(Self);
    lbl.Parent := FInnerPartsHost;
    lbl.Position.X := 8;
    lbl.Position.Y := FNextY + 2;
    lbl.Width := CTRL_W - 126;
    lbl.Text := Names[I];
    FInnerPartLabels.Add(lbl);
    { Compact colour picker beside the name: picking a colour tints that
      core part live via SetInnerPartColor. The initial value is assigned
      before OnChange is wired so programmatic setup cannot fire the
      handler; parts without an override keep the accent colour. }
    ccb := TColorComboBox.Create(Self);
    ccb.Parent := FInnerPartsHost;
    ccb.Position.X := CTRL_W - 114;
    ccb.Position.Y := FNextY;
    ccb.Width := 90;
    if Cardinal(GChaos.GetInnerPartColor(I)) <> $00000000 then
      ccb.Color := GChaos.GetInnerPartColor(I);
    ccb.Tag := I;
    ccb.OnChange := OnInnerPartColorChange;
    FInnerPartColorBoxes.Add(ccb);
    FNextY := FNextY + 26;
  end;
  FNextY := OldY;
end;

procedure TForm2.OnInnerPartColorChange(Sender: TObject);
var
  ccb: TColorComboBox;
begin
  if not Assigned(GChaos) then
    Exit;
  ccb := Sender as TColorComboBox;
  { Tag carries the part index in InnerMeshNames order. }
  GChaos.SetInnerPartColor(Integer(ccb.Tag), ccb.Color);
  { The core mesh's per-part tint is part of the head's look, so the
    preset file follows the pick. }
  SaveHeadPresetLive;
end;

{==============================================================================
  Mesh++ tab (attachment meshes)
==============================================================================}
procedure TForm2.OnAttAddClick(Sender: TObject);
var
  dlg: TOpenDialog;
  NewIdx: Integer;
begin
  if not Assigned(GChaos) then
    Exit;
  dlg := TOpenDialog.Create(nil);
  try
    dlg.Filter := 'Mesh files|*.glb;*.obj|All files|*.*';
    dlg.InitialDir := ExtractFilePath(ParamStr(0));
    if dlg.Execute then
    begin
      NewIdx := GChaos.AddAttachmentMesh(dlg.FileName);
      RefreshAttachmentList;
      { Select the new entry and load its properties into the controls;
        a failed load (missing / unreadable file) leaves the selection
        untouched - AddAttachmentMesh returned -1. }
      if (NewIdx >= 0) and Assigned(FAttachmentList) and (NewIdx < FAttachmentList.Items.Count) then
      begin
        FAttachmentList.ItemIndex := NewIdx;
        SyncSelectedAttachmentUi;
      end;
      { The attachment set lives in the head preset ([Attachments] +
        [Attachment_i] sections), so the file follows the pick. }
      SaveHeadPresetLive;
    end;
  finally
    dlg.Free;
  end;
end;

procedure TForm2.OnAttRemoveClick(Sender: TObject);
var
  Idx: Integer;
begin
  if not Assigned(GChaos) or not Assigned(FAttachmentList) then
    Exit;
  Idx := FAttachmentList.ItemIndex;
  if (Idx < 0) or (Idx >= GChaos.AttachmentCount) then
    Exit;
  GChaos.RemoveAttachmentMesh(Idx);
  RefreshAttachmentList;
  SyncSelectedAttachmentUi;
  SaveHeadPresetLive;
end;

procedure TForm2.OnAttListClick(Sender: TObject);
begin
  { Clicking a list entry loads that attachment's properties into the
    Enabled / tint / placement / rotation controls below. }
  SyncSelectedAttachmentUi;
end;

procedure TForm2.OnAttEnabledToggle(Sender: TObject);
var
  Idx: Integer;
begin
  if not Assigned(GChaos) or not Assigned(FAttachmentList) then
    Exit;
  Idx := FAttachmentList.ItemIndex;
  if (Idx < 0) or (Idx >= GChaos.AttachmentCount) then
    Exit;
  { A disabled attachment keeps its loaded points and placement; the
    toggle just stops emitting its particles (plain cloud rebuild). }
  GChaos.SetAttachmentEnabled(Idx, FAttachmentEnabledCheck.IsChecked);
  RefreshAttachmentList;
  SaveHeadPresetLive;
end;

procedure TForm2.OnAttColorChange(Sender: TObject);
var
  Idx: Integer;
begin
  if not Assigned(GChaos) or not Assigned(FAttachmentList) then
    Exit;
  Idx := FAttachmentList.ItemIndex;
  if (Idx < 0) or (Idx >= GChaos.AttachmentCount) then
    Exit;
  { Live tint of the selected attachment's slice ($00000000 falls back to
    the mesh's own sampled colour / the accent colour), no rebuild. }
  GChaos.SetAttachmentColor(Idx, FAttachmentColorBox.Color);
  SaveHeadPresetLive;
end;

procedure TForm2.OnAttRotReset(Sender: TObject);
var
  Idx: Integer;
  Att: TChaosAttachmentMesh;
begin
  if not Assigned(GChaos) or not Assigned(FAttachmentList) then
    Exit;
  Idx := FAttachmentList.ItemIndex;
  if (Idx < 0) or (Idx >= GChaos.AttachmentCount) then
    Exit;
  { Zeroes the selected attachment's euler on the avatar (the transform
    setter retargets the slice instantly), then mirrors the three
    rotation sliders through the sync so tracks, labels and avatar agree
    on 0 degrees. }
  Att := GChaos.GetAttachment(Idx);
  GChaos.SetAttachmentTransform(Idx, Att.Scale, Att.OffsetX, Att.OffsetY, Att.OffsetZ, 0, 0, 0);
  SyncSelectedAttachmentUi;
  SaveHeadPresetLive;
end;

procedure TForm2.RefreshAttachmentList;
var
  I, Sel: Integer;
  Att: TChaosAttachmentMesh;
begin
  if not Assigned(GChaos) or not Assigned(FAttachmentList) then
    Exit;
  Sel := FAttachmentList.ItemIndex;
  FAttachmentList.Items.BeginUpdate;
  try
    FAttachmentList.Items.Clear;
    for I := 0 to GChaos.AttachmentCount - 1 do
    begin
      Att := GChaos.GetAttachment(I);
      if Att.Enabled then
        FAttachmentList.Items.Add('[x] ' + Att.Name)
      else
        FAttachmentList.Items.Add('[ ] ' + Att.Name);
    end;
    { Keep the selection when it survived the rebuild (add / remove shifts
      the list, a preset restore replaces it wholesale). }
    if (Sel >= 0) and (Sel < FAttachmentList.Items.Count) then
      FAttachmentList.ItemIndex := Sel;
  finally
    FAttachmentList.Items.EndUpdate;
  end;
end;

procedure TForm2.SyncSelectedAttachmentUi;
var
  Idx: Integer;
  Att: TChaosAttachmentMesh;

  { Programmatic track refresh without firing the change handler back
    into the attachment the value came from (same pattern as
    SyncControlsFromChaos' SyncTrack). }

  procedure SetAttTrack(tb: TTrackBar; ATag: Integer; AValue: Single; const ALabel: string);
  begin
    if not Assigned(tb) then
      Exit;
    tb.OnChange := nil;
    tb.Value := EnsureRange(AValue, tb.Min, tb.Max);
    tb.OnChange := OnTrackChange;
    if Assigned(FValLabels[ATag]) then
      FValLabels[ATag].Text := ALabel;
  end;

begin
  if not Assigned(GChaos) or not Assigned(FAttachmentList) then
    Exit;
  Idx := FAttachmentList.ItemIndex;
  if (Idx < 0) or (Idx >= GChaos.AttachmentCount) then
    Exit;
  Att := GChaos.GetAttachment(Idx);
  { Enabled toggle + tint picker mirror the selection; handlers stay
    disconnected while assigning so the sync cannot push values back. }
  if Assigned(FAttachmentEnabledCheck) then
  begin
    FAttachmentEnabledCheck.OnChange := nil;
    FAttachmentEnabledCheck.IsChecked := Att.Enabled;
    FAttachmentEnabledCheck.OnChange := OnAttEnabledToggle;
  end;
  if Assigned(FAttachmentColorBox) then
  begin
    FAttachmentColorBox.OnChange := nil;
    if Cardinal(Att.TintColor) <> $00000000 then
      FAttachmentColorBox.Color := Att.TintColor;
    FAttachmentColorBox.OnChange := OnAttColorChange;
  end;
  { PLACEMENT & SIZE tracks follow the selection's stored transform. }
  SetAttTrack(FTbAttScale, tgAttScale, Att.Scale, 'Scale: ' + FormatFloat('0.00', Att.Scale));
  SetAttTrack(FTbAttOffsetX, tgAttOffsetX, Att.OffsetX, 'Offset X: ' + IntToStr(Round(Att.OffsetX)));
  SetAttTrack(FTbAttOffsetY, tgAttOffsetY, Att.OffsetY, 'Offset Y: ' + IntToStr(Round(Att.OffsetY)));
  SetAttTrack(FTbAttOffsetZ, tgAttOffsetZ, Att.OffsetZ, 'Offset Z: ' + IntToStr(Round(Att.OffsetZ)));
  SetAttTrack(FTbAttBudget, tgAttBudget, Att.Budget, 'Particle budget: ' + IntToStr(Att.Budget));
  { Right column: the attachment's own 3D euler. }
  SetAttTrack(FTbAttRotX, tgAttRotX, Att.RotX, 'Rot X: ' + FormatFloat('0', Att.RotX) + '°');
  SetAttTrack(FTbAttRotY, tgAttRotY, Att.RotY, 'Rot Y: ' + FormatFloat('0', Att.RotY) + '°');
  SetAttTrack(FTbAttRotZ, tgAttRotZ, Att.RotZ, 'Rot Z: ' + FormatFloat('0', Att.RotZ) + '°');
end;

procedure TForm2.ApplyPartsFilter;
var
  Filter: TArray<string>;
  I: Integer;
begin
  if not Assigned(GChaos) then
    Exit;

  if FAutomaticParts then
  begin
    GChaos.MeshIncludeNames := nil;
  end
  else
  begin
    SetLength(Filter, 0);
    for I := 0 to FPartChecks.Count - 1 do
      if FPartChecks[I].IsChecked then
      begin
        SetLength(Filter, Length(Filter) + 1);
        Filter[High(Filter)] := FPartCaptions[I];
      end;

    if Length(Filter) = 0 then
      Filter := ['__NONE__'];

    GChaos.MeshIncludeNames := Filter;
  end;

  if (GChaos.SourceType = srcMesh) and (Length(GChaos.MeshNames) > 0) then
    GChaos.ReloadCurrentSource;
  { The parts visibility set is the [OuterParts] block of the head
    preset, so the file follows every curated change (this runs for the
    per-part toggles and the Automatic mode switch alike). }
  SaveHeadPresetLive;
end;

procedure TForm2.OnPartToggle(Sender: TObject);
begin
  { A per-part checkbox was toggled: if the user is manually curating parts
    (Automatic unticked) we take that as "manual mode" and reload with the
    new IncludeNames set. If Automatic is still ticked we ignore the toggle
    - the user has to untick Automatic first to take control of the list. }
  if not FAutomaticParts then
    ApplyPartsFilter;
end;

procedure TForm2.OnPartColorChange(Sender: TObject);
var
  ccb: TColorComboBox;
begin
  if not Assigned(GChaos) then
    Exit;
  ccb := Sender as TColorComboBox;
  { Tag carries the part index in MeshNames order, the same index the
    checkbox next to the picker uses. }
  GChaos.SetPartColor(Integer(ccb.Tag), ccb.Color);
  { Per-part colours are [OuterParts] entries in the head preset, so the
    file follows the pick. }
  SaveHeadPresetLive;
end;

procedure TForm2.OnTouchEffectColorChange(Sender: TObject);
begin
  if not Assigned(GChaos) then
    Exit;
  { Touch accent colour: the ColorFade blend target and Glow tint the
    holo shader receives as uTouchEffectColor. }
  GChaos.TouchEffectColor := (Sender as TColorComboBox).Color;
  { The accent colour is a [Face] TouchEffectColor entry in the head
    preset, so the file follows the pick. }
  SaveHeadPresetLive;
end;

procedure TForm2.SaveHeadPresetLive;
begin
  { SavePresetToFile snapshots the live look into the active style's slot
    before writing the INI, so visual / mesh / behaviour changes made in
    the panel reach the head preset immediately; without a loaded mesh
    there is no preset file and the call stays a no-op. Head presets are
    the ONLY store for this state - ai.ini never carries any of it. }
  if Assigned(GChaos) then
    GChaos.SaveCurrentMeshPreset;
end;

procedure TForm2.UpdateTouchEffectEnable;
begin
  { Both selectors are meaningful only while the touch effects are on,
    so their enabled state mirrors the TouchEffects checkbox (they stay
    visible either way - the disabled look communicates the toggle). }
  if Assigned(FTouchEffectCombo) then
    FTouchEffectCombo.Enabled := Assigned(FTouchEffectsCheck) and FTouchEffectsCheck.IsChecked;
  if Assigned(FTouchEffectColorBox) then
    FTouchEffectColorBox.Enabled := Assigned(FTouchEffectsCheck) and FTouchEffectsCheck.IsChecked;
end;

procedure TForm2.SyncEyeCombo;
var
  Names: TArray<string>;
  I, Sel: Integer;
begin
  if not Assigned(FEyeCombo) or not Assigned(GChaos) then
    Exit;
  { Rebuild the item list: '(Auto)' plus every mesh name. OnChange stays
    disconnected while filling so the programmatic selection cannot fire
    the change handler back into GChaos. }
  FEyeCombo.OnChange := nil;
  FEyeCombo.Items.Clear;
  FEyeCombo.Items.Add('(Auto)');
  Names := GChaos.MeshNames;
  for I := 0 to High(Names) do
    FEyeCombo.Items.Add(Names[I]);
  Sel := 0;
  if (GChaos.CustomEyePartName <> '') and (GChaos.CustomEyePartName <> '(Auto)') then
    for I := 0 to High(Names) do
      if SameText(Names[I], GChaos.CustomEyePartName) then
      begin
        Sel := I + 1;
        Break;
      end;
  { No exact entry: the preset's eye part may only approximate the loaded
    mesh's naming (Eyes vs. LeftEye_Mesh.001). TSkChaos.MatchesEyePartName
    accepts substring matches in both directions, so pick the first part
    that matches the same way instead of silently falling back to (Auto). }
  if Sel = 0 then
    for I := 0 to High(Names) do
      if GChaos.MatchesEyePartName(Names[I]) then
      begin
        Sel := I + 1;
        Break;
      end;
  if Sel < FEyeCombo.Items.Count then
    FEyeCombo.ItemIndex := Sel
  else
    FEyeCombo.ItemIndex := 0;
  FEyeCombo.OnChange := OnEyePartChange;
end;

procedure TForm2.OnEyePartChange(Sender: TObject);
var
  cb: TComboBox;
begin
  if not Assigned(GChaos) then
    Exit;
  cb := Sender as TComboBox;
  { Index 0 is '(Auto)': an empty CustomEyePartName restores the automatic
    eye-name detection. Any other index maps to MeshNames[Index - 1]. }
  if cb.ItemIndex <= 0 then
    GChaos.CustomEyePartName := ''
  else
    GChaos.CustomEyePartName := cb.Items[cb.ItemIndex];
  { A custom part that the loader's auto-exclude keywords would drop
    (cornea, sclera, iris, ...) is only re-admitted while the mesh file is
    (re)parsed - the stored point cloud of a skipped part is gone, so a
    plain cloud rebuild cannot bring it back. Reload the source for such
    parts; everything else re-flags fine through RebuildTargetCloud. }
  if (GChaos.CustomEyePartName <> '') and IsExcludedName(GChaos.CustomEyePartName) then
    GChaos.ReloadCurrentSource
  else
    GChaos.RebuildTargetCloud;
  { The custom eye part is a [Mesh] CustomEyePartName entry in the head
    preset, so the file follows the pick. }
  SaveHeadPresetLive;
end;
{==============================================================================
  Track / Combo / Check change handlers
==============================================================================}

procedure TForm2.OnTrackChange(Sender: TObject);
var
  tb: TTrackBar;
  v: Single;
  { Mesh++ tracks: index of the attachment selected in FAttachmentList
    plus its current state (the untouched sibling fields compose the full
    transform call, so each slider moves exactly one knob). }
  AttIdx: Integer;
  Att: TChaosAttachmentMesh;
begin
  if not Assigned(GChaos) then
    Exit;
  tb := Sender as TTrackBar;
  v := tb.Value;
  { Throttle high-polling-rate desktop mice (1000 Hz -> max ~60 Hz UI/GPU updates) }
  if (GetTickCount64 - FLastTrackTick < 16) and (tb.Tag = FLastTrackTag) then
    Exit;
  FLastTrackTick := GetTickCount64;
  FLastTrackTag := tb.Tag;

  case tb.Tag of
    tgParticleSize:
      begin
        { Target-dependent knob: writes to the outer shell or the inner
          core, following the appearance radios at the tab top. }
        if FInnerAppearanceTarget then
          GChaos.InnerParticleSize := v
        else
          GChaos.ParticleSize := v;
        FValLabels[tgParticleSize].Text := 'Particle size: ' + FormatFloat('0.00', v);
      end;
    tgGlowIntensity:
      begin
        if FInnerAppearanceTarget then
          GChaos.InnerGlow := v
        else
          GChaos.GlowIntensity := v;
        FValLabels[tgGlowIntensity].Text := 'Glow: ' + FormatFloat('0.00', v);
      end;
    tgSoftness:
      begin
        if FInnerAppearanceTarget then
          GChaos.InnerSoftness := v
        else
          GChaos.Softness := v;
        FValLabels[tgSoftness].Text := 'Softness: ' + FormatFloat('0.00', v);
      end;
    tgRimPower:
      begin
        if FInnerAppearanceTarget then
          GChaos.InnerRimPower := v
        else
          GChaos.RimPower := v;
        FValLabels[tgRimPower].Text := 'Rim power: ' + FormatFloat('0.00', v);
      end;
    tgRimLight:
      begin
        GChaos.RimLightStrength := v;
        FValLabels[tgRimLight].Text := 'Rim light: ' + FormatFloat('0.00', v);
      end;
    tgHoloAlpha:
      begin
        GChaos.HoloAlpha := v;
        FValLabels[tgHoloAlpha].Text := 'Holo alpha: ' + FormatFloat('0.00', v);
      end;
    tgJitter:
      begin
        GChaos.JitterAmount := v;
        FValLabels[tgJitter].Text := 'Jitter amount: ' + FormatFloat('0.00', v);
      end;
    tgMouthOpen:
      begin
        GChaos.MouthOpen := v;
        FValLabels[tgMouthOpen].Text := 'Mouth open: ' + FormatFloat('0.00', v);
      end;
    tgEyeOpeness:
      begin
        GChaos.EyeOpeness := v;
        FValLabels[tgEyeOpeness].Text := 'Eye openess: ' + FormatFloat('0.00', v);
      end;
    tgEyeFrontRatio:
      begin
        { Visible share of the eye sphere: feeds uEyeFrontRatio, the
          normal.z cutoff that clips the rear part of each eyeball. }
        GChaos.EyeFrontRatio := v;
        FValLabels[tgEyeFrontRatio].Text := 'Eye front visible: ' + FormatFloat('0.00', v);
      end;
    tgStepFilter:
      begin
        GChaos.StepFilter := Round(v);
        FValLabels[tgStepFilter].Text := 'Step filter: ' + IntToStr(Round(v));
      end;
    tgParticleBudget:
      begin
        GChaos.ParticleBudget := Cardinal(Round(v));
        FValLabels[tgParticleBudget].Text := 'Particle budget: ' + IntToStr(Round(v));
      end;
    tgEyeBrightness:
      begin
        { Eye glow: feeds uEyeBrightness (0.1 .. 2.5), the eyes-only
          intensity multiplier in the holo shader. }
        GChaos.EyeBrightness := v;
        FValLabels[tgEyeBrightness].Text := 'Eye brightness: ' + FormatFloat('0.00', v);
      end;
    tgSpeechYOffset:
      begin
        { Speech forcefield mouth height: feeds uSpeechYOffset
          (-0.25 .. +0.35), the mouth zone's Y centre in the holo
          shader - per-model fit for head vs. bust meshes.  :
          lives in the Mesh tab's mouth row now (with force / width
          + Test TTS beside it). }
        GChaos.SpeechYOffset := v;
        FValLabels[tgSpeechYOffset].Text := 'Mouth Y: ' + FormatFloat('0.00', v);
      end;
    {   - lip-slit forcefield pair: pure uniforms, applied on the
      next frame; the Test TTS button in the same row lets the user see
      the effect while dragging. }
    tgMouthForce:
      begin
        { Impulse strength (0.0 .. 2.0, default 0.45): scales the
          vertical lip impulse and, capped at 1.0, the spring
          softening. }
        GChaos.MouthForce := v;
        FValLabels[tgMouthForce].Text := 'Mouth force: ' + FormatFloat('0.00', v);
      end;
    tgMouthWidth:
      begin
        { Lip-slit width (0.08 .. 0.60, default 0.24): the shader's
          0.06 / width X-scale - smaller = narrow mouth, larger = wide
          lip slit. }
        GChaos.MouthWidth := v;
        FValLabels[tgMouthWidth].Text := 'Mouth width: ' + FormatFloat('0.00', v);
      end;
    { Package D - 3D mesh rotation tracks (degrees): each change
      retargets the live SSBO through UpdateRotatedTargets; the value
      labels show whole degrees so a 90 / 180 straightening reads
      exactly. }
    tgHeadRotX:
      begin
        GChaos.HeadRotX := v;
        FValLabels[tgHeadRotX].Text := 'Head Rot X: ' + FormatFloat('0', v) + '°';
      end;
    tgHeadRotY:
      begin
        GChaos.HeadRotY := v;
        FValLabels[tgHeadRotY].Text := 'Head Rot Y: ' + FormatFloat('0', v) + '°';
      end;
    tgHeadRotZ:
      begin
        GChaos.HeadRotZ := v;
        FValLabels[tgHeadRotZ].Text := 'Head Rot Z: ' + FormatFloat('0', v) + '°';
      end;
    tgCoreRotX:
      begin
        GChaos.CoreRotX := v;
        FValLabels[tgCoreRotX].Text := 'Core Rot X: ' + FormatFloat('0', v) + '°';
      end;
    tgCoreRotY:
      begin
        GChaos.CoreRotY := v;
        FValLabels[tgCoreRotY].Text := 'Core Rot Y: ' + FormatFloat('0', v) + '°';
      end;
    tgCoreRotZ:
      begin
        GChaos.CoreRotZ := v;
        FValLabels[tgCoreRotZ].Text := 'Core Rot Z: ' + FormatFloat('0', v) + '°';
      end;
    tgCoreScale:
      begin
        GChaos.InnerCoreScale := v;
        FValLabels[tgCoreScale].Text := 'Core scale: ' + FormatFloat('0.00', v);
      end;
    tgCoreOffsetY:
      begin
        GChaos.InnerCoreOffsetY := v;
        FValLabels[tgCoreOffsetY].Text := 'Core vertical offset: ' + FormatFloat('0', v);
      end;
    tgCoreBudget:
      begin
        GChaos.InnerCoreBudget := Cardinal(Round(v));
        FValLabels[tgCoreBudget].Text := 'Core particle budget: ' + IntToStr(Round(v));
      end;
    tgCoreOffsetX:
      begin
        { 3-axis core placement, horizontal axis: retargets the live core
          slice instantly (no rebuild, no forming restart) and co-rotates
          with HeadRot* through UpdateRotatedTargets. }
        GChaos.InnerCoreOffsetX := v;
        FValLabels[tgCoreOffsetX].Text := 'Core X offset: ' + FormatFloat('0', v);
      end;
    tgCoreOffsetZ:
      begin
        { 3-axis core placement, depth axis: same instant retarget as the
          X / Y siblings. }
        GChaos.InnerCoreOffsetZ := v;
        FValLabels[tgCoreOffsetZ].Text := 'Core Z offset: ' + FormatFloat('0', v);
      end;
    tgAttScale, tgAttOffsetX, tgAttOffsetY, tgAttOffsetZ, tgAttRotX, tgAttRotY, tgAttRotZ:
      begin
        { Mesh++ - live placement / rotation of the attachment selected
          in FAttachmentList. SetAttachmentTransform stores the composed
          values and retargets the slice's SSBO targets instantly: no
          cloud rebuild, no forming restart, the spring physics eases
          the piece into place while the rest of the avatar keeps its
          pose. Without a valid selection the drag only moves the slider. }
        AttIdx := -1;
        if Assigned(FAttachmentList) then
          AttIdx := FAttachmentList.ItemIndex;
        if (AttIdx >= 0) and (AttIdx < GChaos.AttachmentCount) then
        begin
          Att := GChaos.GetAttachment(AttIdx);
          case tb.Tag of
            tgAttScale:
              GChaos.SetAttachmentTransform(AttIdx, v, Att.OffsetX, Att.OffsetY, Att.OffsetZ, Att.RotX, Att.RotY, Att.RotZ);
            tgAttOffsetX:
              GChaos.SetAttachmentTransform(AttIdx, Att.Scale, v, Att.OffsetY, Att.OffsetZ, Att.RotX, Att.RotY, Att.RotZ);
            tgAttOffsetY:
              GChaos.SetAttachmentTransform(AttIdx, Att.Scale, Att.OffsetX, v, Att.OffsetZ, Att.RotX, Att.RotY, Att.RotZ);
            tgAttOffsetZ:
              GChaos.SetAttachmentTransform(AttIdx, Att.Scale, Att.OffsetX, Att.OffsetY, v, Att.RotX, Att.RotY, Att.RotZ);
            tgAttRotX:
              GChaos.SetAttachmentTransform(AttIdx, Att.Scale, Att.OffsetX, Att.OffsetY, Att.OffsetZ, v, Att.RotY, Att.RotZ);
            tgAttRotY:
              GChaos.SetAttachmentTransform(AttIdx, Att.Scale, Att.OffsetX, Att.OffsetY, Att.OffsetZ, Att.RotX, v, Att.RotZ);
            tgAttRotZ:
              GChaos.SetAttachmentTransform(AttIdx, Att.Scale, Att.OffsetX, Att.OffsetY, Att.OffsetZ, Att.RotX, Att.RotY, v);
          end;
        end;
        case tb.Tag of
          tgAttScale:
            FValLabels[tgAttScale].Text := 'Scale: ' + FormatFloat('0.00', v);
          tgAttOffsetX:
            FValLabels[tgAttOffsetX].Text := 'Offset X: ' + IntToStr(Round(v));
          tgAttOffsetY:
            FValLabels[tgAttOffsetY].Text := 'Offset Y: ' + IntToStr(Round(v));
          tgAttOffsetZ:
            FValLabels[tgAttOffsetZ].Text := 'Offset Z: ' + IntToStr(Round(v));
          tgAttRotX:
            FValLabels[tgAttRotX].Text := 'Rot X: ' + FormatFloat('0', v) + '°';
          tgAttRotY:
            FValLabels[tgAttRotY].Text := 'Rot Y: ' + FormatFloat('0', v) + '°';
          tgAttRotZ:
            FValLabels[tgAttRotZ].Text := 'Rot Z: ' + FormatFloat('0', v) + '°';
        end;
      end;
    tgAttBudget:
      begin
        { Particle budget of the selected attachment: raising it re-parses
          the attachment's file with the new MaxParticles (the loader
          clips at MaxParticles on load), then the cloud rebuild re-slices
          the emitted points. }
        AttIdx := -1;
        if Assigned(FAttachmentList) then
          AttIdx := FAttachmentList.ItemIndex;
        if (AttIdx >= 0) and (AttIdx < GChaos.AttachmentCount) then
          GChaos.SetAttachmentBudget(AttIdx, Cardinal(Round(v)));
        FValLabels[tgAttBudget].Text := 'Particle budget: ' + IntToStr(Round(v));
      end;
    tgAvatarSize:
      begin
        { Live resize: GChaos keeps the aspect and re-fits the mesh clouds;
          the label mirrors the pixel width the user asked for. }
        GChaos.SetAvatarSize(Round(v));
        FValLabels[tgAvatarSize].Text := 'Avatar size (px): ' + IntToStr(Round(v));
      end;
    tgActiveTargetFPS:
      begin
        GChaos.ActiveTargetFPS := Round(v);
        FValLabels[tgActiveTargetFPS].Text := 'Active target FPS: ' + IntToStr(Round(v));
      end;
    tgIdleTargetFPS:
      begin
        GChaos.IdleTargetFPS := Round(v);
        FValLabels[tgIdleTargetFPS].Text := 'Idle target FPS: ' + IntToStr(Round(v));
      end;
    tgIdleTimeout:
      begin
        GChaos.IdleTimeoutSec := v;
        FValLabels[tgIdleTimeout].Text := 'Idle timeout (s): ' + FormatFloat('0.0', v);
      end;
    tgNeckPivot:
      begin
        GChaos.NeckPivotRatio := v;
        if v <= 0.001 then
          FValLabels[tgNeckPivot].Text := 'Neck pivot: OFF (Rigid Head)'
        else
          FValLabels[tgNeckPivot].Text := 'Neck pivot: ' + FormatFloat('0.00', v);
      end;
  end;
  { Every track except the two live-animation sliders writes a value the
    active head's preset stores (Mouth open / Eye openess drive the
    runtime morph and blink only), so the head preset INI - with the
    active style's slot snapshot - follows each change right away. The
    change came from a user drag, not a programmatic sync (those run
    with OnChange disconnected). }
  if (tb.Tag <> tgMouthOpen) and (tb.Tag <> tgEyeOpeness) then
    SaveHeadPresetLive;
end;

procedure TForm2.OnComboChange(Sender: TObject);
var
  cb: TComboBox;
begin
  if not Assigned(GChaos) then
    Exit;
  cb := Sender as TComboBox;
  case cb.Tag of
    tgHoloStyle:
      begin
        { Style switch: the avatar's slot-aware switch snapshots the live
          look into the outgoing style's slot, flips the shader style and
          (with Auto-Load Style Colors on) applies the new style's saved
          look from the active head preset; the head preset INI follows.
          SyncControlsFromChaos mirrors the tracks the switch changed
          behind the panel's back. }
        if (cb.ItemIndex >= 0) and (cb.ItemIndex <= 7) then
        begin
          GChaos.SwitchHoloStyle(THoloStyle(cb.ItemIndex), FAutoLoadStyleColors);
          SyncControlsFromChaos;
        end;
      end;
    tgEmotion:
      GChaos.EmotionMode := TEmotionMode(cb.ItemIndex);
    tgTouchEffectStyle:
      begin
        GChaos.TouchEffectStyle := TChaosTouchEffectStyle(cb.ItemIndex);
        { The touch effect style is part of the head's look - [Face]
          TouchEffectStyle in the preset file. }
        SaveHeadPresetLive;
      end;
    tgEyeStyle:
      begin
        GChaos.EyeStyle := cb.ItemIndex;
        { The eye treatment is part of the active style's slot AND the
          head's [Style] section, so both follow the pick. }
        SaveHeadPresetLive;
      end;
  end;
end;

procedure TForm2.OnCheckChange(Sender: TObject);
var
  cb: TCheckBox;
begin
  if not Assigned(GChaos) then
    Exit;
  cb := Sender as TCheckBox;
  { Behaviour toggles the head preset round-trips ([Performance]
    AdaptiveFPS, [Mesh] InnerCore, [Overlay] AutoDimOnHover / DragMode,
    [Face] TouchEffectsEnabled / IdleLifeMotion / NaturalBlinking, the
    parts mode behind [OuterParts]) persist their head INI entry right
    away; the pure window / runtime switches (Active, gaze follow,
    stay-on-top, click-through) are session state and never touch the
    preset file. }
  case cb.Tag of
    tgActive:
      GChaos.Active := cb.IsChecked;
    tgAdaptiveFPS:
      begin
        GChaos.AdaptiveFPS := cb.IsChecked;
        SaveHeadPresetLive;
      end;
    tgInnerCore:
      begin
        GChaos.InnerCore := cb.IsChecked;
        SaveHeadPresetLive;
      end;
    tgMouseFollow:
      GChaos.MouseFollow := cb.IsChecked;
    tgStayOnTop:
      GChaos.StayOnTop := cb.IsChecked;
    tgClickThrough:
      GChaos.ClickThrough := cb.IsChecked;
    tgAutoDim:
      begin
        GChaos.AutoDimOnHover := cb.IsChecked;
        SaveHeadPresetLive;
      end;
    tgTouchEffects:
      begin
        GChaos.TouchEffectsEnabled := cb.IsChecked;
        { The style / colour selectors only matter while the touch
          effects are on, so their enabled state follows the toggle. }
        UpdateTouchEffectEnable;
        SaveHeadPresetLive;
      end;
    tgIdleLife:
      begin
        GChaos.IdleLifeMotion := cb.IsChecked;
        SaveHeadPresetLive;
      end;
    tgNaturalBlink:
      begin
        GChaos.NaturalBlinking := cb.IsChecked;
        SaveHeadPresetLive;
      end;
    tgDragMode:
      begin
        GChaos.DragMode := cb.IsChecked;
        SaveHeadPresetLive;
      end;
    tgAutoParts:
      begin
        { Toggling Automatic switches between auto-exclude mode (tick) and
          manual per-part mode (untick). In manual mode we immediately reload
          with the current checkbox set so the avatar reflects the choice. }
        FAutomaticParts := cb.IsChecked;
        ApplyPartsFilter;
      end;
  end;
end;

procedure TForm2.OnFpsTimer(Sender: TObject);
begin
  if not Assigned(GChaos) then
    Exit;
  FFpsLabel.Text := 'Real FPS: ' + IntToStr(GChaos.RealFPS);
  if GChaos.IdleMode then
    FIdleLabel.Text := 'Idle: yes (quiet pacing)'
  else
    FIdleLabel.Text := 'Idle: no (active pacing)';
  { Live voice status on the AI & Voice tab (Idle / Listening / Thinking /
    Speaking / Fallback: ...). }
  {   - Fix 4: the shared status text feeds BOTH labels now - the AI tab's
    FStatusLabel (text answers / fallback reasons) and the Voice tab's
    FVoiceOnlyStatusLbl (pipeline states); whichever tab is open shows the
    live state. }
  if FStatusLabel <> nil then
    FStatusLabel.Text := 'Status: ' + GChaos.VoiceStatusText;
  if FVoiceOnlyStatusLbl <> nil then
    FVoiceOnlyStatusLbl.Text := 'Status: ' + GChaos.VoiceStatusText;
  {   - Paket B: the async piper voice load lands in the background (no
    callback into this panel), so the Speaker ID spin range re-clamps
    here - cheap: SyncSpeakerRange writes only when the value moved, and
    the 400 ms cadence catches a finished load within half a second. }
  if FSpeakerSpin <> nil then
    SyncSpeakerRange;
  {   - Webcam live state (AI tab): off / streaming / tracking summary
    from the avatar's webcam module - one guarded read each of Running /
    HasFace / MotionDelta, cheap on the 400 ms cadence. }
  if (FCamStatusLbl <> nil) and Assigned(GChaos) and (GChaos.Webcam <> nil) then
  begin
    if not GChaos.Webcam.Running then
    begin
      if FCamStatusLbl.Text <> 'Webcam: off' then
        FCamStatusLbl.Text := 'Webcam: off';
    end
    else if GChaos.Webcam.HasFace then
      FCamStatusLbl.Text := Format('Webcam: tracking face (norm %.2f / %.2f, motion %.3f)', [GChaos.Webcam.FaceNormX, GChaos.Webcam.FaceNormY, GChaos.Webcam.MotionDelta])
    else
      FCamStatusLbl.Text := Format('Webcam: streaming, no face (motion %.3f)', [GChaos.Webcam.MotionDelta]);
  end;
  {   - Sidebar Follow sync: the sidebar's Follow button flips the avatar's
  Webcam.FaceFollowEnabled (and writes ai.ini) directly; this checkbox
  mirrors that state within one 400 ms tick while the panel is built, so
  both UIs always show the same truth. The FLoadingAiSettings guard
  suppresses the OnChange echo - the programmatic IsChecked write must
  NOT re-run OnCamFaceFollowToggle (it would re-save the INI and re-start
  a camera the sidebar just opened). A panel-side USER click still takes
  the normal handler path and owns its INI write. }
  if (FCamFaceFollowCheck <> nil) and Assigned(GChaos) and (GChaos.Webcam <> nil) then
  begin
    if FCamFaceFollowCheck.IsChecked <> GChaos.Webcam.FaceFollowEnabled then
    begin
      FLoadingAiSettings := True;
      try
        FCamFaceFollowCheck.IsChecked := GChaos.Webcam.FaceFollowEnabled;
      finally
        FLoadingAiSettings := False;
      end;
    end;
  end;
  {   - AI / voice master switch sync: the sidebar's AI / STT / TTS buttons
  flip the avatar's flags (and write ai.ini) directly; these checkboxes
  mirror that state within one 400 ms tick while the panel is built, so a
  later panel-side save can never write a stale checkbox value over the
  sidebar's choice. The FLoadingAiSettings guard suppresses the
  OnChange echo - the programmatic IsChecked write must NOT re-run the
  toggle handlers (they would re-save ai.ini and re-run the pipeline
  setup with unchanged values). A panel-side USER click still takes the
  normal handler path and owns its ai.ini write. }
  if (FAiEnableCheck <> nil) and (FAiEnableCheck.IsChecked <> GChaos.AiEnabled) then
  begin
    FLoadingAiSettings := True;
    try
      FAiEnableCheck.IsChecked := GChaos.AiEnabled;
    finally
      FLoadingAiSettings := False;
    end;
  end;
  if (FSttEnableCheck <> nil) and (FSttEnableCheck.IsChecked <> GChaos.VoiceSttEnabled) then
  begin
    FLoadingAiSettings := True;
    try
      FSttEnableCheck.IsChecked := GChaos.VoiceSttEnabled;
    finally
      FLoadingAiSettings := False;
    end;
  end;
  if (FTtsEnableCheck <> nil) and (FTtsEnableCheck.IsChecked <> GChaos.VoiceTtsEnabled) then
  begin
    FLoadingAiSettings := True;
    try
      FTtsEnableCheck.IsChecked := GChaos.VoiceTtsEnabled;
    finally
      FLoadingAiSettings := False;
    end;
  end;
  { Info / Debug tab: GPU info once the lazy GL detection landed, and the
    debug log mirror ONLY when new lines arrived (serial changed) - a
    constant rebuild would stomp the user's scroll position / selection
    inside the memo every 400 ms. }
  if FGpuInfoLbl <> nil then
    RefreshGpuInfo;
  if (FDebugMemo <> nil) and (FLastLogSerial <> GChaos.DebugLogSerial) then
  begin
    FLastLogSerial := GChaos.DebugLogSerial;
    FDebugMemo.Text := GChaos.GetDebugLogText;
  end;
end;

procedure TForm2.RefreshGpuInfo;
begin
  if (FGpuInfoLbl = nil) or (not Assigned(GChaos)) then
    Exit;
  { GPU detection runs inside the avatar's first GL frame (lazy), so the
    panel may be built BEFORE the snapshot exists. Show the pending text
    until GpuInfoText is filled, then the detection block - refresh cost is
    one string compare per timer tick. }
  if GChaos.GpuInfoText <> '' then
  begin
    if FGpuInfoLbl.Text <> GChaos.GpuInfoText then
      FGpuInfoLbl.Text := GChaos.GpuInfoText;
  end
  else if FGpuInfoLbl.Text <> 'GPU detection pending (runs at first frame)...' then
    FGpuInfoLbl.Text := 'GPU detection pending (runs at first frame)...';
  { Package D - "Prims Used" line rides the same refresh: one string
    compare per tick keeps the Objects / Verts / Tris / Particles
    figures live (mesh loads and budget changes flow through). }
  if FPrimsLbl <> nil then
  begin
    if FPrimsLbl.Text <> GChaos.PrimsUsedText then
      FPrimsLbl.Text := GChaos.PrimsUsedText;
  end;
end;

procedure TForm2.OnApplyGpuBudget(Sender: TObject);
var
  Budget: Integer;
begin
  { One click from the detection straight into the live budget: pushes the
    recommended particle count into the avatar AND mirrors the System /
    Performance tab slider, so both stay in sync. 0 (detection failed / not
    yet run) is a silent no-op - the button does nothing instead of
    zeroing the budget. }
  if not Assigned(GChaos) then
    Exit;
  Budget := GChaos.GpuRecommendedParticles;
  if Budget <= 0 then
    Exit;
  GChaos.ParticleBudget := Cardinal(Budget);
  if FValLabels[tgParticleBudget] <> nil then
    FValLabels[tgParticleBudget].Text := 'Particle budget: ' + IntToStr(Budget);
  if FTbParticleBudget <> nil then
  begin
    { Programmatic slider refresh without firing the change handler back
      into the property the value came from (same pattern the preset sync
      uses). }
    FTbParticleBudget.OnChange := nil;
    FTbParticleBudget.Value := EnsureRange(Budget, FTbParticleBudget.Min, FTbParticleBudget.Max);
    FTbParticleBudget.OnChange := OnTrackChange;
  end;
end;
{==============================================================================
  Source reload handlers
==============================================================================}

procedure TForm2.OnLoadMesh(Sender: TObject);
var
  dlg: TOpenDialog;
begin
  if not Assigned(GChaos) then
    Exit;
  dlg := TOpenDialog.Create(nil);
  try
    dlg.Filter := 'Mesh files|*.glb;*.obj|All files|*.*';
    dlg.InitialDir := ExtractFilePath(ParamStr(0));
    if dlg.Execute then
    begin
      { Reset the per-part filter on a fresh file pick so every part is shown
        by default; RebuildPartsList then mirrors the newly loaded mesh's
        actual mesh-name list. }
      GChaos.MeshIncludeNames := nil;
      GChaos.LoadMeshFile(dlg.FileName, Min(GChaos.Width, GChaos.Height) * 0.45, GChaos.StepFilter, GChaos.ParticleBudget);
      RebuildPartsList;
    end;
  finally
    dlg.Free;
  end;
end;

procedure TForm2.OnLoadPhoto(Sender: TObject);
var
  dlg: TOpenDialog;
begin
  if not Assigned(GChaos) then
    Exit;
  dlg := TOpenDialog.Create(nil);
  try
    dlg.Filter := 'Photo files|*.png;*.jpg;*.jpeg|All files|*.*';
    dlg.InitialDir := ExtractFilePath(ParamStr(0));
    if dlg.Execute then
    begin
      GChaos.LoadPhotoFile(dlg.FileName, Min(GChaos.Width, GChaos.Height) * 0.45, GChaos.StepFilter, GChaos.ParticleBudget);
      RebuildPartsList;
    end;
  finally
    dlg.Free;
  end;
end;

procedure TForm2.OnLoadDepth(Sender: TObject);
var
  dlg: TOpenDialog;
  f: string;
begin
  if not Assigned(GChaos) then
    Exit;
  dlg := TOpenDialog.Create(nil);
  try
    dlg.Filter := 'Depth map|*.png|All files|*.*';
    dlg.InitialDir := ExtractFilePath(ParamStr(0));
    f := ExtractFilePath(ParamStr(0)) + 'depthmap.png';
    if FileExists(f) then
      dlg.FileName := f;
    if dlg.Execute then
    begin
      GChaos.LoadDepthMap(dlg.FileName);
      RebuildPartsList;
    end;
  finally
    dlg.Free;
  end;
end;

procedure TForm2.OnLoadInnerMesh(Sender: TObject);
var
  dlg: TOpenDialog;
begin
  if not Assigned(GChaos) then
    Exit;
  dlg := TOpenDialog.Create(nil);
  try
    dlg.Filter := 'Mesh files|*.glb;*.obj|All files|*.*';
    dlg.InitialDir := ExtractFilePath(ParamStr(0));
    if dlg.Execute then
    begin
      GChaos.LoadInnerMeshFile(dlg.FileName);
      RebuildInnerPartsList;
    end;
  finally
    dlg.Free;
  end;
end;

procedure TForm2.OnClearInnerMesh(Sender: TObject);
begin
  if not Assigned(GChaos) then
    Exit;
  GChaos.ClearInnerMesh;
  RebuildInnerPartsList;
end;

procedure TForm2.OnAppearanceTargetToggle(Sender: TObject);
begin
  { Whichever radio fires last sees the settled group state, so reading
    rbAppBrain.IsChecked here is stable for both toggle directions. }
  FInnerAppearanceTarget := Assigned(rbAppBrain) and rbAppBrain.IsChecked;
  SyncAppearanceTracks;
end;

procedure TForm2.SyncAppearanceTracks;
var
  Glow, Size, Soft, Rim: Single;
begin
  if not Assigned(GChaos) then
    Exit;
  { Reload the four target-dependent trackbars from the active property
    set. OnChange stays disconnected while assigning so the programmatic
    value updates cannot write back into the properties they came from. }
  if FInnerAppearanceTarget then
  begin
    Glow := GChaos.InnerGlow;
    Size := GChaos.InnerParticleSize;
    Soft := GChaos.InnerSoftness;
    Rim := GChaos.InnerRimPower;
  end
  else
  begin
    Glow := GChaos.GlowIntensity;
    Size := GChaos.ParticleSize;
    Soft := GChaos.Softness;
    Rim := GChaos.RimPower;
  end;
  FTbGlow.OnChange := nil;
  FTbParticleSize.OnChange := nil;
  FTbSoftness.OnChange := nil;
  FTbRimPower.OnChange := nil;
  FTbGlow.Value := Glow;
  FTbParticleSize.Value := Size;
  FTbSoftness.Value := Soft;
  FTbRimPower.Value := Rim;
  FTbGlow.OnChange := OnTrackChange;
  FTbParticleSize.OnChange := OnTrackChange;
  FTbSoftness.OnChange := OnTrackChange;
  FTbRimPower.OnChange := OnTrackChange;
  FValLabels[tgGlowIntensity].Text := 'Glow: ' + FormatFloat('0.00', Glow);
  FValLabels[tgParticleSize].Text := 'Particle size: ' + FormatFloat('0.00', Size);
  FValLabels[tgSoftness].Text := 'Softness: ' + FormatFloat('0.00', Soft);
  FValLabels[tgRimPower].Text := 'Rim power: ' + FormatFloat('0.00', Rim);
end;

procedure TForm2.OnTestHighlighter(Sender: TObject);
begin
  if not Assigned(GChaos) then
    Exit;
  { Mouse-follow mode: the desktop overlay control converts the live cursor
    into its own full-screen frame every frame and keeps the entity
    retargeted there, so it chases the mouse anywhere on the desktop
    instead of orbiting a fixed rect. }
  GChaos.HighlightFollowMouse := True;
end;

procedure TForm2.OnDismissHighlight(Sender: TObject);
begin
  if not Assigned(GChaos) then
    Exit;
  { Drop the follow mode first so the exit animation is not overridden by
    the next per-frame retarget, then walk the entity off-screen. }
  GChaos.HighlightFollowMouse := False;
  GChaos.DismissHighlight;
end;

procedure TForm2.OnPickMonitor(Sender: TObject);
begin
  if not Assigned(GChaos) then
    Exit;
  { Tag carries the display index from the menu item. SendToDisplay moves
    the host window onto that monitor's exact bounds (DPI-safe, position
    first) - the render surface and touch coordinates follow on the next
    frame. }
  GChaos.SendToDisplay((Sender as TMenuItem).Tag);
end;

procedure TForm2.OnToggleSideBar(Sender: TObject);
begin
  {   - toggles the Director Sidebar through its own unit entry point:
    first call creates the frameless darkmode panel, further calls show /
  hide it (the state persists in ai.ini [Sidebar]). }
  ToggleDirectorSideBar;
end;

procedure TForm2.OnFormShow(Sender: TObject);
begin
  { Full panel sync on every open: the avatar may have switched style,
    emotion or eye treatment while the panel was closed (AI tags, tray
      menu, preset auto-restore), so every combo / trackbar reference
      mirrors the live state before the user touches anything. }
  SyncControlsFromChaos;
  {   - preset ring re-sync BEFORE the settings load: an automatic 429
    failover may have switched providers while the panel was closed (the
    client persists the switch, but the combo still shows the old pick).
    RefreshAiPresetCombo re-selects the live active preset, then
    LoadAiSettings fills the edits from the persisted endpoint. }
  if Assigned(GChaos) and (GChaos.AIClient <> nil) then
    RefreshAiPresetCombo;
  { ai.ini load BEFORE any checkbox mirror: the persisted [AI] Enabled /
    [Voice] master switches are the truth, and LoadAiSettings pushes them
    onto the avatar right away. Mirroring GChaos.AiEnabled into the
    checkbox first would copy a possibly stale avatar value, and the next
    save would write that stale state back over ai.ini. }
  LoadAiSettings;
  ApplyAiSettingsToChaos;
end;

procedure TForm2.OnFormHide(Sender: TObject);
begin
  SaveAiSettings;
  SaveHeadPresetLive;
end;

procedure TForm2.SyncOverlayControls;
var
  SizePx, StyleIdx: Integer;
begin
  if not Assigned(GChaos) or not Assigned(FDragCheck) then
    Exit;
  { Programmatic checkbox / trackbar updates must not fire their change
    handlers and write back into the properties they came from. }
  FDragCheck.OnChange := OnCheckChange;
  if Assigned(FAutoDimCheck) then
  begin
    FAutoDimCheck.OnChange := nil;
    FAutoDimCheck.IsChecked := GChaos.AutoDimOnHover;
    FAutoDimCheck.OnChange := OnCheckChange;
  end;
  { Behavior toggles live in the Face / Animation tab but mirror the same
    three properties the preset round-trips, so a preset load updates
    them here exactly like the drag / auto-dim pair above. }
  if Assigned(FTouchEffectsCheck) then
  begin
    FTouchEffectsCheck.OnChange := nil;
    FTouchEffectsCheck.IsChecked := GChaos.TouchEffectsEnabled;
    FTouchEffectsCheck.OnChange := OnCheckChange;
  end;
  { Touch effect selectors: style index and accent colour mirror the
    (possibly preset-driven) avatar state; handlers stay disconnected
    while assigning so the programmatic update cannot write back into
    the properties it came from. }
  if Assigned(FTouchEffectCombo) then
  begin
    StyleIdx := Ord(GChaos.TouchEffectStyle);
    if (StyleIdx >= 0) and (StyleIdx < FTouchEffectCombo.Items.Count) then
    begin
      FTouchEffectCombo.OnChange := nil;
      FTouchEffectCombo.ItemIndex := StyleIdx;
      FTouchEffectCombo.OnChange := OnComboChange;
    end;
  end;
  if Assigned(FTouchEffectColorBox) then
  begin
    FTouchEffectColorBox.OnChange := nil;
    FTouchEffectColorBox.Color := GChaos.TouchEffectColor;
    FTouchEffectColorBox.OnChange := OnTouchEffectColorChange;
  end;
  UpdateTouchEffectEnable;
  if Assigned(FIdleLifeCheck) then
  begin
    FIdleLifeCheck.OnChange := nil;
    FIdleLifeCheck.IsChecked := GChaos.IdleLifeMotion;
    FIdleLifeCheck.OnChange := OnCheckChange;
  end;
  if Assigned(FNaturalBlinkCheck) then
  begin
    FNaturalBlinkCheck.OnChange := nil;
    FNaturalBlinkCheck.IsChecked := GChaos.NaturalBlinking;
    FNaturalBlinkCheck.OnChange := OnCheckChange;
  end;
  SizePx := Max(Round(GChaos.Width), 1);
  FTbAvatarSize.OnChange := nil;
  FTbAvatarSize.Value := EnsureRange(SizePx, Round(FTbAvatarSize.Min), Round(FTbAvatarSize.Max));
  FTbAvatarSize.OnChange := OnTrackChange;
  FValLabels[tgAvatarSize].Text := 'Avatar size (px): ' + IntToStr(SizePx);
end;

function TForm2.GetPresetFolder: string;
begin
  { Dialogs open where the per-mesh automatic slots live, so saving "as"
    and loading browse the same pool the avatar restores from. }
  Result := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + 'presets';
end;

procedure TForm2.OnAutoLoadStyleToggle(Sender: TObject);
begin
  { Plain mirror of the checkbox - OnComboChange reads the field on the
    next style switch, no GChaos write needed. }
  FAutoLoadStyleColors := (Sender as TCheckBox).IsChecked;
end;

procedure TForm2.OnSaveStyleClick(Sender: TObject);
var
  StyleIdx: Integer;
begin
  if not Assigned(GChaos) or not Assigned(FStyleCombo) then
    Exit;
  StyleIdx := FStyleCombo.ItemIndex;
  { Save Style: the avatar snapshots the live look into the active
    style's slot and persists the whole slot ring to the active head
    preset INI (never ai.ini). }
  if (StyleIdx >= 0) and (StyleIdx <= 7) then
    GChaos.SaveActiveStylePreset;
end;

procedure TForm2.OnSaveHeadPreset(Sender: TObject);
begin
  if not Assigned(GChaos) then
    Exit;
  GChaos.SaveCurrentMeshPreset;
end;

procedure TForm2.OnSavePresetAs(Sender: TObject);
var
  Dlg: TSaveDialog;
begin
  if not Assigned(GChaos) then
    Exit;
  ForceDirectories(GetPresetFolder);
  Dlg := TSaveDialog.Create(Self);
  try
    Dlg.Title := 'Save chaos preset';
    Dlg.Filter := 'Chaos Preset (*.ini)|*.ini';
    Dlg.DefaultExt := '.ini';
    Dlg.InitialDir := GetPresetFolder;
    Dlg.Options := [TOpenOption.ofOverwritePrompt];
    if Dlg.Execute then
      GChaos.SavePresetToFile(Dlg.FileName);
  finally
    Dlg.Free;
  end;
end;

procedure TForm2.OnLoadPreset(Sender: TObject);
var
  Dlg: TOpenDialog;
  Dir: string;
begin
  if not Assigned(GChaos) then
    Exit;
  Dir := GetPresetFolder;
  if not DirectoryExists(Dir) then
    Dir := ExtractFilePath(ParamStr(0));
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Load chaos preset';
    Dlg.Filter := 'Chaos Preset (*.ini)|*.ini';
    Dlg.InitialDir := Dir;
    if Dlg.Execute and GChaos.LoadPresetFromFile(Dlg.FileName) then
    begin
      { The preset may have switched the mesh and the inner mesh, restyled
        the avatar, moved and resized it, and re-tinted every part: rebuild
        the whole panel state from the live avatar. }
      SyncControlsFromChaos;
      RebuildPartsList;
      RebuildInnerPartsList;
    end;
  finally
    Dlg.Free;
  end;
end;

procedure TForm2.SyncControlsFromChaos;
var
  StyleIdx: Integer;
  { Programmatic track refresh without firing the change handler back into
    the property the value came from. }

  procedure SyncTrack(tb: TTrackBar; AValue: Single; const ALabel: string);
  begin
    if not Assigned(tb) then
      Exit;
    tb.OnChange := nil;
    tb.Value := EnsureRange(AValue, tb.Min, tb.Max);
    tb.OnChange := OnTrackChange;
    if Assigned(FValLabels[tb.Tag]) then
      FValLabels[tb.Tag].Text := ALabel;
  end;

begin
  if not Assigned(GChaos) then
    Exit;
  { Style combo: guard the index so a future enum growth cannot raise. }
  if Assigned(FStyleCombo) then
  begin
    StyleIdx := Ord(GChaos.HoloStyle);
    if (StyleIdx >= 0) and (StyleIdx < FStyleCombo.Items.Count) then
    begin
      FStyleCombo.OnChange := nil;
      FStyleCombo.ItemIndex := StyleIdx;
      FStyleCombo.OnChange := OnComboChange;
    end;
  end;
  { Eye-style combo mirrors the live eye treatment: preset loads write
    EyeStyle behind the panel's back, and the guarded write keeps
    OnComboChange quiet so the sync cannot push the value back. }
  if Assigned(FEyeStyleCombo) then
  begin
    StyleIdx := GChaos.EyeStyle;
    if (StyleIdx >= 0) and (StyleIdx < FEyeStyleCombo.Items.Count) then
    begin
      FEyeStyleCombo.OnChange := nil;
      FEyeStyleCombo.ItemIndex := StyleIdx;
      FEyeStyleCombo.OnChange := OnComboChange;
    end;
  end;
  {   - Fix 4: emotion combo mirrors the live start state - the AI's
    [alert]/[think] tags and preset loads switch EmotionMode behind the
    panel's back; the guarded write keeps OnComboChange quiet so the sync
    cannot push the fresh value back into the avatar. }
  if Assigned(FEmotionCombo) and (FEmotionCombo.Items.Count > Ord(GChaos.EmotionMode)) then
  begin
    FEmotionCombo.OnChange := nil;
    FEmotionCombo.ItemIndex := Ord(GChaos.EmotionMode);
    FEmotionCombo.OnChange := OnComboChange;
  end;
  { Parts mode: a preset applies an explicit per-part setup, so the panel
    mirrors the manual / automatic state of the include list. }
  if Assigned(FAutoCheck) then
  begin
    FAutoCheck.OnChange := nil;
    FAutoCheck.IsChecked := Length(GChaos.MeshIncludeNames) = 0;
    FAutoCheck.OnChange := OnCheckChange;
    FAutomaticParts := FAutoCheck.IsChecked;
  end;
  SyncAppearanceTracks;
  SyncOverlayControls;
  { Eye-part combo follows the (possibly preset-driven) override. }
  SyncEyeCombo;
  { Neck pivot: 0 reads as "OFF (Rigid Head)" like the live label does. }
  if GChaos.NeckPivotRatio <= 0.001 then
    SyncTrack(FTbNeckPivot, GChaos.NeckPivotRatio, 'Neck pivot: OFF (Rigid Head)')
  else
    SyncTrack(FTbNeckPivot, GChaos.NeckPivotRatio, 'Neck pivot: ' + FormatFloat('0.00', GChaos.NeckPivotRatio));
  { Eye brightness follows the preset-loaded value (Mesh tab, right of the
    eye-part combo). }
  SyncTrack(FTbEyeBrightness, GChaos.EyeBrightness, 'Eye brightness: ' + FormatFloat('0.00', GChaos.EyeBrightness));
  { Visible eye share follows the preset-loaded value (Face / Animation
    tab, below Eye openess). }
  SyncTrack(FTbEyeFrontRatio, GChaos.EyeFrontRatio, 'Eye front visible: ' + FormatFloat('0.00', GChaos.EyeFrontRatio));
  { Speech forcefield mouth height follows the preset-loaded value
    (Mesh tab's mouth row since  ), together with the force /
    width pair - all three round-trip through the preset INI. }
  SyncTrack(FTbSpeechYOffset, GChaos.SpeechYOffset, 'Mouth Y: ' + FormatFloat('0.00', GChaos.SpeechYOffset));
  SyncTrack(FTbMouthForce, GChaos.MouthForce, 'Mouth force: ' + FormatFloat('0.00', GChaos.MouthForce));
  SyncTrack(FTbMouthWidth, GChaos.MouthWidth, 'Mouth width: ' + FormatFloat('0.00', GChaos.MouthWidth));
  { Package D - mesh rotation follows the preset-loaded values (Mesh
    tab): preset loads push the saved degrees through the properties,
    so the tracks mirror what the avatar actually shows. }
  SyncTrack(FTbHeadRotX, GChaos.HeadRotX, 'Head Rot X: ' + FormatFloat('0', GChaos.HeadRotX) + '°');
  SyncTrack(FTbHeadRotY, GChaos.HeadRotY, 'Head Rot Y: ' + FormatFloat('0', GChaos.HeadRotY) + '°');
  SyncTrack(FTbHeadRotZ, GChaos.HeadRotZ, 'Head Rot Z: ' + FormatFloat('0', GChaos.HeadRotZ) + '°');
  SyncTrack(FTbCoreRotX, GChaos.CoreRotX, 'Core Rot X: ' + FormatFloat('0', GChaos.CoreRotX) + '°');
  SyncTrack(FTbCoreRotY, GChaos.CoreRotY, 'Core Rot Y: ' + FormatFloat('0', GChaos.CoreRotY) + '°');
  SyncTrack(FTbCoreRotZ, GChaos.CoreRotZ, 'Core Rot Z: ' + FormatFloat('0', GChaos.CoreRotZ) + '°');
  { 3-axis core placement follows the preset-loaded values (Inner Core
    tab): missing keys in older presets keep the live (default 0)
    values, so the sync shows exactly what the avatar renders. }
  SyncTrack(FTbCoreOffsetX, GChaos.InnerCoreOffsetX, 'Core X offset: ' + FormatFloat('0', GChaos.InnerCoreOffsetX));
  SyncTrack(FTbCoreOffsetZ, GChaos.InnerCoreOffsetZ, 'Core Z offset: ' + FormatFloat('0', GChaos.InnerCoreOffsetZ));
  { Mesh++ tab mirrors the (possibly preset-restored) attachment set and
    reloads the selected entry's properties into the placement / rotation
    controls, so switching head presets immediately updates the tab -
    both through OnFormShow and the OnLoadPreset handler below. }
  RefreshAttachmentList;
  SyncSelectedAttachmentUi;
  { Performance tiers follow the preset-loaded adaptive settings. }
  if Assigned(FAdaptiveCheck) then
  begin
    FAdaptiveCheck.OnChange := nil;
    FAdaptiveCheck.IsChecked := GChaos.AdaptiveFPS;
    FAdaptiveCheck.OnChange := OnCheckChange;
  end;
  SyncTrack(FTbActiveFPS, GChaos.ActiveTargetFPS, 'Active target FPS: ' + IntToStr(GChaos.ActiveTargetFPS));
  SyncTrack(FTbIdleFPS, GChaos.IdleTargetFPS, 'Idle target FPS: ' + IntToStr(GChaos.IdleTargetFPS));
  SyncTrack(FTbIdleTimeout, GChaos.IdleTimeoutSec, 'Idle timeout (s): ' + FormatFloat('0.0', GChaos.IdleTimeoutSec));
end;

procedure TForm2.OnChaosStyleChanged(Sender: TObject);
begin
  { The avatar's HoloStyle / active look changed elsewhere (sidebar combo,
    head preset load): refresh the whole panel state from the live avatar
    - every write inside is guarded so the sync cannot push values back. }
  SyncControlsFromChaos;
end;
{==============================================================================
  AI & Voice tab
==============================================================================}

function TForm2.GetAiIniPath: string;
begin
  { ONE fixed, unambiguous path so reads and writes can never diverge:
    ai.ini ALWAYS sits directly beside the EXE. The previous multi-folder
    lookup (exe dir / two levels up) could resolve reads to the project
    folder while a later save hit the exe copy (or vice versa) after a
    rebuild/move - the panel then showed defaults no matter what was
    stored. Debug and Release each keep their own file next to their own
    binary; copy once when switching profiles. }
  Result := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + 'ai.ini';
end;

procedure TForm2.FillCombo(cb: TComboBox; const AFolders: array of string);
var
  I: Integer;
  ExePath, Folder, Entry: string;
  { System.SysUtils-qualified: Winapi.Windows sits AFTER SysUtils in the
    uses clause and re-exports FindFirstFile etc.; unqualified FindFirst
    would resolve into the Winapi overload and hand the SysUtils record to
    a Windows handle API (NativeUInt vs TSearchRec compile clash). }
  SR: System.SysUtils.TSearchRec;
begin
  { NIL CHECK FIRST: the panel may build the AI tab before the combos exist
    (startup order) - never touch a nil combo. }
  if cb = nil then
    Exit;
  ExePath := ExtractFilePath(ParamStr(0));
  for I := 0 to High(AFolders) do
  begin
    Folder := IncludeTrailingPathDelimiter(ExePath) + AFolders[I];
    if not DirectoryExists(Folder) then
      Continue;
    { Every direct sub-folder is a candidate model (vosk-model-small-en-us,
      a piper voice folder, ...); the combo entry shows the SHORT folder
      name, the full path lives in the parallel array at the same index. }
    if System.SysUtils.FindFirst(IncludeTrailingPathDelimiter(Folder) + '*', faDirectory, SR) = 0 then
    try
      repeat
        Entry := IncludeTrailingPathDelimiter(Folder) + SR.Name;
        if (SR.Name <> '.') and (SR.Name <> '..') and DirectoryExists(Entry) then
        begin
          if cb = FVoskCombo then
            SelectModelEntry(FVoskCombo, FVoskPaths, Entry)
          else if cb = FPiperCombo then
            SelectModelEntry(FPiperCombo, FPiperPaths, Entry);
        end;
      until System.SysUtils.FindNext(SR) <> 0;
    finally
      System.SysUtils.FindClose(SR);
    end;
  end;
  { Ensure a usable empty state. }
  if cb.Items.Count > 0 then
    cb.ItemIndex := 0;
end;

function TForm2.SelectModelEntry(ACombo: TComboBox; APaths: TStringList; const AFullPath: string): Boolean;
begin
  { Adds AFullPath (combo shows the SHORT name, array keeps the full path)
  and selects it. Returns True when the entry was new. The combo items and
  the array stay index-parallel: every path goes in through here. }
  Result := False;
  if (ACombo = nil) or (APaths = nil) or (AFullPath = '') then
    Exit;
  if APaths.IndexOf(AFullPath) < 0 then
  begin
    APaths.Add(AFullPath);
    ACombo.Items.Add(ExtractFileName(ExcludeTrailingPathDelimiter(AFullPath)));
    Result := True;
  end;
  ACombo.ItemIndex := APaths.IndexOf(AFullPath);
end;

function TForm2.PathForComboIndex(ACombo: TComboBox; APaths: TStringList): string;
begin
  { Full path behind the combo's current selection ('' when none). The
    indices are kept parallel by SelectModelEntry, so the combo's ItemIndex
    reads the array directly. }
  Result := '';
  if (ACombo = nil) or (APaths = nil) then
    Exit;
  if (ACombo.ItemIndex >= 0) and (ACombo.ItemIndex < APaths.Count) then
    Result := APaths[ACombo.ItemIndex];
end;

procedure TForm2.FillModelCombos;
var
  SherpaDir: string;
  WhisperDir: string;
  { Same System.SysUtils qualification as in FillCombo - see the note there. }
  SR: System.SysUtils.TSearchRec;
  ExePath: string;
begin
  { NIL CHECK FIRST: FillModelCombos runs from FormCreate after the AI tab is
    built - but also defensively from Reload; a nil combo must never AV. }
  if FVoskCombo = nil then
    Exit;
  if FPiperCombo = nil then
    Exit;
  ExePath := ExtractFilePath(ParamStr(0));
  { Combo items + parallel path arrays are rebuilt together (the arrays are
    the source of truth; combos display short names only). }
  FVoskCombo.Items.Clear;
  FPiperCombo.Items.Clear;
  FVoskPaths.Clear;
  FPiperPaths.Clear;
  {   - STT engine decides the model combo's scan source: the Whisper mode
    lists the GGML *.bin model FILES in whisper\ (whisper.cpp consumes a
    single .bin file, not a directory), the Vosk mode keeps the classic
    vosk\* model directories. }
  FModelComboListsWhisper := WhisperEngineSelected;
  if FModelComboListsWhisper then
  begin
    WhisperDir := IncludeTrailingPathDelimiter(ExePath) + 'whisper';
    if DirectoryExists(WhisperDir) then
    begin
      if System.SysUtils.FindFirst(IncludeTrailingPathDelimiter(WhisperDir) + '*.bin', faAnyFile, SR) = 0 then
      try
        repeat
          { Model FILES only (no '.' / '..' / sub-directories); the entry
            shows the short file name, the parallel array keeps the full
            path - same contract as FillCombo. }
          if (SR.Name <> '.') and (SR.Name <> '..') and (SR.Attr and faDirectory = 0) then
            SelectModelEntry(FVoskCombo, FVoskPaths, IncludeTrailingPathDelimiter(WhisperDir) + SR.Name);
        until System.SysUtils.FindNext(SR) <> 0;
      finally
        System.SysUtils.FindClose(SR);
      end;
    end;
  end
  else
  begin
    { Vosk STT: every sub-folder of vosk\ (unpacked model directories). }
    FillCombo(FVoskCombo, ['vosk']);
  end;
  { Piper / Sherpa TTS: every sub-folder of sherpa\ (v1) AND sherpa_v2\ (v2:
    Supertonic, Kokoro, KittenTTS, Matcha, ZipVoice, PocketTTS). }
  FillCombo(FPiperCombo, ['sherpa', 'sherpa_v2']);

  { Loose piper voice directly in sherpa\ (the .onnx + tokens.txt sit in
    the folder root): add the folder itself as an entry. FindFirst must run
    into its own try/finally so the handle is always closed. }
  SherpaDir := IncludeTrailingPathDelimiter(ExePath) + 'sherpa';
  if DirectoryExists(SherpaDir) then
  begin
    if System.SysUtils.FindFirst(IncludeTrailingPathDelimiter(SherpaDir) + '*.onnx', faAnyFile, SR) = 0 then
    try
      if FileExists(IncludeTrailingPathDelimiter(SherpaDir) + 'tokens.txt') then
        SelectModelEntry(FPiperCombo, FPiperPaths, SherpaDir);
    finally
      System.SysUtils.FindClose(SR);
    end;
  end;
  { Scan finished; leave selection to LoadAiSettings / defaults. }
  if (FVoskCombo.Items.Count > 0) and (FVoskCombo.ItemIndex < 0) then
    FVoskCombo.ItemIndex := 0;
  if (FPiperCombo.Items.Count > 0) and (FPiperCombo.ItemIndex < 0) then
    FPiperCombo.ItemIndex := 0;
end;

procedure TForm2.LoadAiSettings;
var
  Ini: TMemIniFile;
  S: string;
  I: Integer;
  B: Boolean;
begin
  if not FileExists(GetAiIniPath) then
    Exit;
  { GUARD FIRST: setting the checkboxes / edits below fires their already
    wired OnChange / OnTyping handlers; without the guard the very first
    assignment (FTtsEnableCheck.IsChecked := ...) would run
    OnTtsEnableToggle -> SaveAiSettings while FBaseUrlEdit & co. still
    hold their empty / default state, instantly wiping ai.ini with the
    defaults. Every settings handler checks the guard and exits early. }
  FLoadingAiSettings := True;
  try
    Ini := TMemIniFile.Create(GetAiIniPath);
    try
      { New split keys TtsEnabled / SttEnabled; the legacy coupled keys
        migrate: the old master 'Enabled' switches the whole voice stack,
        so TTS follows it alone (a former master=on + MicEnabled=off was a
        TTS-only setup and must stay that way), STT additionally required
        the old MicEnabled. }
      FTtsEnableCheck.IsChecked := Ini.ReadBool('Voice', 'TtsEnabled', Ini.ReadBool('Voice', 'Enabled', False));
      FSttEnableCheck.IsChecked := Ini.ReadBool('Voice', 'SttEnabled', Ini.ReadBool('Voice', 'Enabled', False) and Ini.ReadBool('Voice', 'MicEnabled', True));
      FMicLipSyncCheck.IsChecked := Ini.ReadBool('Voice', 'MicLipSyncOnly', False);
      { Voice master switches go onto the avatar right here, before any
        control is shown: the setters only store the flags and arm the
        pending pipeline activation (the heavy model load still waits for
        ApplyAiSettingsToChaos / ActivatePendingVoiceAsync), so the AskAI
        guard, the speech-final gate and every later save reflect the
        persisted state from the first moment instead of after the
        delayed startup pass. }
      if Assigned(GChaos) then
      begin
        GChaos.VoiceTtsEnabled := FTtsEnableCheck.IsChecked;
        GChaos.VoiceSttEnabled := FSttEnableCheck.IsChecked;
      end;
      {   - STT engine + whisper picks (the engine selector row above the
        model combo): 0 = Vosk (fast streaming), 1 = Whisper (multilingual
        + punctuation, GPU via Vulkan); older ai.ini files without the key
        keep the Vosk default. The model combo's scan source follows this
        pick - the startup fill ran with the default Vosk source, so a
        stored Whisper engine re-fills the combo from whisper\\*.bin before
        the stored model gets selected. Language / GPU mirror
        [Voice] WhisperLanguage (an unknown code falls back to 'auto') and
        [Voice] WhisperUseGPU (default True). }
      I := EnsureRange(Ini.ReadInteger('Voice', 'SttEngine', 0), 0, 1);
      if FSttEngineCombo <> nil then
        FSttEngineCombo.ItemIndex := I;
      if (FSttEngineCombo <> nil) and (FModelComboListsWhisper <> (FSttEngineCombo.ItemIndex = 1)) then
        FillModelCombos;
      if FWhisperLangCombo <> nil then
      begin
        S := Ini.ReadString('Voice', 'WhisperLanguage', 'auto');
        FWhisperLangCombo.ItemIndex := FWhisperLangCombo.Items.IndexOf(S);
        if FWhisperLangCombo.ItemIndex < 0 then
          FWhisperLangCombo.ItemIndex := 0;
      end;
      if FWhisperGpuCheck <> nil then
        FWhisperGpuCheck.IsChecked := Ini.ReadBool('Voice', 'WhisperUseGPU', True);
      UpdateSttEngineUi;
      { Model folders: exact stored path wins when it still exists, otherwise
        the first scanned entry / empty. SelectModelEntry inserts the full
        path (short display name) at the top when the scan did not know it.
        Each engine's stored model selects only while THAT engine is the
        active pick, so the combo never mixes the two engines' model kinds. }
      S := Ini.ReadString('Models', 'VoskModelDir', '');
      if (S <> '') and DirectoryExists(S) and (FVoskCombo <> nil) and (not WhisperEngineSelected) then
        SelectModelEntry(FVoskCombo, FVoskPaths, S);
      {   - Whisper engine: the stored GGML model file ([Voice] WhisperModel)
        selects into the whisper-scanned combo. }
      S := Ini.ReadString('Voice', 'WhisperModel', '');
      if (S <> '') and FileExists(S) and (FVoskCombo <> nil) and WhisperEngineSelected then
        SelectModelEntry(FVoskCombo, FVoskPaths, S);
      S := Ini.ReadString('Models', 'PiperVoice', '');
      if (S <> '') and ((DirectoryExists(S)) or FileExists(S)) and (FPiperCombo <> nil) then
        SelectModelEntry(FPiperCombo, FPiperPaths, S);

      if Assigned(GChaos) and (GChaos.AIClient <> nil) and (GChaos.AIClient.ActivePresetIndex >= 0) then
      begin
        GChaos.AIClient.ActivatePreset(GChaos.AIClient.ActivePresetIndex);
        FBaseUrlEdit.Text := GChaos.AIClient.BaseURL;
        FModelEdit.Text := GChaos.AIClient.Model;
        FApiKeyEdit.Text := GChaos.AIClient.ApiKey;
        { The persona is a per-preset field: the active preset's prompt
          fills the edit (presets without one keep the global prompt in
          the client, which this then mirrors). }
        FSystemPromptEdit.Text := GChaos.AIClient.SystemPrompt;
      end
      else
      begin
        FBaseUrlEdit.Text := Ini.ReadString('AI', 'BaseUrl', 'http://localhost:11434/v1/chat/completions');
        FModelEdit.Text := Ini.ReadString('AI', 'Model', 'llama3.2');
        FApiKeyEdit.Text := Ini.ReadString('AI', 'ApiKey', '');
      end;


      {   - Paket B: stored Piper speaker id (multi-speaker voices) - set
        into the spin (Max still 99 at this point, the range sync follows
        after the pipeline went live; the guard keeps this fill from
        firing OnSpeakerSpinChange / a premature INI write) and onto the
        avatar: the property forwards to a live pipeline when one exists
        and just stores the pick otherwise. }
      I := Ini.ReadInteger('AI', 'PiperSpeakerId', 0);
      if FSpeakerSpin <> nil then
        FSpeakerSpin.Value := I;
      if Assigned(GChaos) then
        GChaos.VoiceSpeakerId := I;
      {   - LLM master switch: default True (older ai.ini files without
        the key keep chat on); pushed onto the avatar right here - before
        the delayed startup thread runs - so the AskAI guard and every
        later save reflect the persisted state immediately. }
      if FAiEnableCheck <> nil then
      begin
        FAiEnableCheck.IsChecked := Ini.ReadBool('AI', 'Enabled', True);
        if Assigned(GChaos) then
          GChaos.AiEnabled := FAiEnableCheck.IsChecked;
      end;
      {   - Local Llama (in-process GGUF) backend picks: GPU offload +
        CPU threads for the local://llama path (older ai.ini files without
        the keys keep the defaults True / 4). The checkboxes / spin fill
        under the guard, and the values land on the avatar right here -
        EnsureAIClient forwards them onto the AI client, so the next local
        ask already loads the model with these settings. }
      B := Ini.ReadBool('AI', 'LlamaUseGPU', True);
      if FLlamaGpuCheck <> nil then
        FLlamaGpuCheck.IsChecked := B;
      if Assigned(GChaos) then
        GChaos.LlamaUseGPU := B;
      I := Ini.ReadInteger('AI', 'LlamaThreads', 4);
      if FLlamaThreadsSpin <> nil then
        FLlamaThreadsSpin.Value := I;
      if Assigned(GChaos) then
        GChaos.LlamaThreads := I;
      {   - AI backend mode + dedicated GGUF model path: True = Local Llama
        (Offline GGUF), False (default) = Cloud / API Presets. The radio
        decides which endpoint EnsureAIClient / ApplyAiSettingsToChaos
        push - the endpoint edits above stay the pure Cloud / API Presets
        values, and 'local://llama' never lands in [AI] BaseUrl again.
        Older ai.ini files without the keys keep the cloud mode with an
        empty GGUF path (the migration below lifts an old in-place pick
        over). }
      if rbAiLocalLlama <> nil then
        rbAiLocalLlama.IsChecked := Ini.ReadBool('AI', 'LlamaUseLocal', False);
      if FLlamaModelEdit <> nil then
        FLlamaModelEdit.Text := Ini.ReadString('AI', 'LlamaModelPath', '');
      {   - OLD ai.ini migration: builds before the backend split stored a
        picked GGUF model AS the endpoint ('local://llama' in [AI] BaseUrl
        + the file path in [AI] Model). Lift that pick into the dedicated
        llama fields and restore the default cloud endpoint, so a later
        edit / SavePresetFromCurrent can never copy 'local://llama' over
        the active [Preset_x] entry. A new-style file (LlamaModelPath
        already set) keeps its stored path. }
      if SameText(FBaseUrlEdit.Text, 'local://llama') then
      begin
        if rbAiLocalLlama <> nil then
          rbAiLocalLlama.IsChecked := True;
        if (FLlamaModelEdit <> nil) and (Trim(FLlamaModelEdit.Text) = '') then
          FLlamaModelEdit.Text := FModelEdit.Text;
        FBaseUrlEdit.Text := 'http://localhost:11434/v1/chat/completions';
        FModelEdit.Text := 'llama3.2';
      end;
      {   - webcam section (face follow / auto glance): the checkboxes + the
        interval spin mirror ai.ini [Webcam]; the GUARD keeps this fill from
        firing the toggle handlers (they would stop/start the camera while
        the panel is still building). Defaults: both off, 60 s interval.
        ApplyAiSettingsToChaos pushes the values onto the avatar (and starts
        the camera when face follow was on) right after the load pass. }
      if FCamFaceFollowCheck <> nil then
        FCamFaceFollowCheck.IsChecked := Ini.ReadBool('Webcam', 'FaceFollow', False);
      if FCamAutoWatchCheck <> nil then
        FCamAutoWatchCheck.IsChecked := Ini.ReadBool('Webcam', 'AutoWatch', False);
      if FCamIntervalSpin <> nil then
        FCamIntervalSpin.Value := Ini.ReadInteger('Webcam', 'AutoWatchSec', 60);
      { Tool permissions (Voice tab's right column); the GUARD keeps this
        fill from firing the toggle handlers / a premature INI write. The
        values also land on the avatar right here (plain booleans, no
        pipeline side effects), so the [synth:sf2] gate and the system
        prompt's tool hints match ai.ini even before ApplyAiSettingsToChaos
        repeats the push after the load pass. }
      B := Ini.ReadBool('Tools', 'AllowTinySoundFont', True);
      if FAllowTsfCheck <> nil then
        FAllowTsfCheck.IsChecked := B;
      if Assigned(GChaos) then
        GChaos.AllowTinySoundFont := B;
      {   - SF2 SoundFont: [Tools] SoundFontPath; an empty entry or a file
        that vanished resolves to 8bitsf.SF2 beside the EXE (ResolveSf2Path
        mirrors the pipeline's own fallback). The label shows the effective
        file; ApplyAiSettingsToChaos pushes the pick onto the avatar right
        after this load pass, so [synth:sf2] tags start with the right
        instrument. }
      FSf2Path := ResolveSf2Path(Ini.ReadString('Tools', 'SoundFontPath', ''));
      if FSf2Lbl <> nil then
        FSf2Lbl.Text := 'SF2: ' + ExtractFileName(FSf2Path);
      B := Ini.ReadBool('Tools', 'AllowSedaiAudio', True);
      if FAllowSedaiCheck <> nil then
        FAllowSedaiCheck.IsChecked := B;
      if Assigned(GChaos) then
        GChaos.AllowSedaiAudio := B;
      B := Ini.ReadBool('Tools', 'AllowMrxControl', True);
      if FAllowMrxCheck <> nil then
        FAllowMrxCheck.IsChecked := B;
      if Assigned(GChaos) then
        GChaos.AllowMrxControl := B;
      B := Ini.ReadBool('Tools', 'AllowMouseControl', True);
      if FAllowMouseCtrlCheck <> nil then
        FAllowMouseCtrlCheck.IsChecked := B;
      if Assigned(GChaos) then
        GChaos.AllowMouseControl := B;

      B := Ini.ReadBool('Tools', 'AllowOpenRGB', True);
      if FAllowOpenRGBCheck <> nil then
        FAllowOpenRGBCheck.IsChecked := B;
      if Assigned(GChaos) then
        GChaos.AllowOpenRGB := B;
      { '\n' -> real line break: the INI stores the prompt with escaped
        breaks (see SaveAiSettings) so a multi-line prompt round-trips.
        An ACTIVE preset with a persona of its own wins over the global
        [AI] SystemPrompt - the preset branch above already put it into
        the edit, and the persona travels with the preset. The global
        prompt (or the built-in default when even that is empty) fills
        the edit only when the active setup carries no persona. }
      if (GChaos = nil) or (GChaos.AIClient = nil) or (GChaos.AIClient.ActivePresetIndex < 0) or (Trim(GChaos.AIClient.SystemPrompt) = '') then
      begin
        S := StringReplace(Ini.ReadString('AI', 'SystemPrompt', ''), '\n', sLineBreak, [rfReplaceAll]);
        if Trim(S) = '' then
          S := 'You are Chaos, a dry, witty AI living inside a 3D particle hologram. ' + 'Start EVERY reply with exactly one gesture tag from [neutral], [nod], ' + '[shake], [tilt], [think], [alert], followed by a concise spoken answer ' + '(max 2 sentences, no markdown or emojis). ' +
            'When the user sends a screenshot, you SEE it; if they want you to point at or click something on it, append a target tag in the format [click: x, y] with normalized coordinates 0..1000 (0,0 = top-left, 1000,1000 = bottom-right). ' + 'You can play sounds with [synth:...] tags: [synth:sf2] plays a SoundFont note (default: note 60, 300 ms, preset 0), and [synth:sf2:<midi-note>:<duration-ms>:<preset>] ' + 'sets the MIDI note (use 36-84), the duration in ms (e.g. 120-1000) and the SoundFont preset, e.g. [synth:sf2:64:250:5]; '
            + '[synth:bell:67:400], [synth:epiano:60:450], [synth:supersaw:48:600], [synth:beep] and [synth:pluck] use the built-in synth with an optional MIDI note and duration in ms, [synth:midi:60] plays a single note; ' + 'several [synth:...] tags in a row play one after another, each for its duration, so you can play short melodies or jingles.';
        FSystemPromptEdit.Text := S;
      end;
      I := Ini.ReadInteger('AI', 'MaxHistory', 10);
      if Assigned(GChaos) and (GChaos.AIClient <> nil) then
        GChaos.AIClient.MaxHistoryMessages := I;
    finally
      Ini.Free;
    end;

    { Startup hand-over: the loaded endpoint values go straight into the live
      avatar client (independent of the voice toggles - text chat works with
      the whole audio stack off), so the very first Ask / mic request already
      runs against the ai.ini endpoint without waiting for the first
      OnAiSettingChange. ApplyAiSettingsToChaos follows right after in
      FormCreate and covers the toggle / pipeline side. }
    if Assigned(GChaos) then
    begin
      GChaos.EnsureAIClient(FBaseUrlEdit.Text, FModelEdit.Text, FApiKeyEdit.Text, FSystemPromptEdit.Text);
      {   - UI hook for automatic failover: the client queues this on
        the main thread when a 429 switch happened, the combo + edits sync
        through NotifyAiPresetChanged. Idempotent re-assignment, same
        pattern as the event wiring inside EnsureAIClient. }
      if GChaos.AIClient <> nil then
        GChaos.AIClient.OnPresetChanged := NotifyAiPresetChanged;
    end;
  finally
    FLoadingAiSettings := False;
  end;
end;

procedure TForm2.SaveAiSettings;
var
  Ini: TMemIniFile;
begin
  if not visible then
    Exit;

  { GUARD: never write ai.ini while LoadAiSettings is pushing values into
    the controls - the intermediate control state would hit the file. }
  if FLoadingAiSettings then
    Exit;
  Ini := TMemIniFile.Create(GetAiIniPath);
  try
    if FTtsEnableCheck <> nil then
      Ini.WriteBool('Voice', 'TtsEnabled', FTtsEnableCheck.IsChecked);
    if FSttEnableCheck <> nil then
      Ini.WriteBool('Voice', 'SttEnabled', FSttEnableCheck.IsChecked);
    if FMicLipSyncCheck <> nil then
      Ini.WriteBool('Voice', 'MicLipSyncOnly', FMicLipSyncCheck.IsChecked);
    {   - STT engine + whisper options: 0 = Vosk (fast streaming), 1 =
      Whisper (multilingual + GPU). The model path key is written by the
      engine that currently OWNS the model combo (FModelComboListsWhisper):
      in the Whisper mode the pick lands in [Voice] WhisperModel and
      [Models] VoskModelDir keeps its stored Vosk directory, in the Vosk
      mode the classic key is written and WhisperModel stays untouched -
      an engine switch can never wipe the other engine's stored model. }
    if FSttEngineCombo <> nil then
      Ini.WriteInteger('Voice', 'SttEngine', FSttEngineCombo.ItemIndex);
    if FWhisperLangCombo <> nil then
    begin
      if FWhisperLangCombo.ItemIndex >= 0 then
        Ini.WriteString('Voice', 'WhisperLanguage', FWhisperLangCombo.Items[FWhisperLangCombo.ItemIndex])
      else
        Ini.WriteString('Voice', 'WhisperLanguage', 'auto');
    end;
    if FWhisperGpuCheck <> nil then
      Ini.WriteBool('Voice', 'WhisperUseGPU', FWhisperGpuCheck.IsChecked);
    if FVoskCombo <> nil then
    begin
      if WhisperEngineSelected and FModelComboListsWhisper then
        Ini.WriteString('Voice', 'WhisperModel', SelectedVoskDir)
      else if (not WhisperEngineSelected) and (not FModelComboListsWhisper) then
        Ini.WriteString('Models', 'VoskModelDir', SelectedVoskDir);
    end;
    if FPiperCombo <> nil then
      Ini.WriteString('Models', 'PiperVoice', SelectedPiperVoice);
    if FBaseUrlEdit <> nil then
      Ini.WriteString('AI', 'BaseUrl', FBaseUrlEdit.Text);
    if FModelEdit <> nil then
      Ini.WriteString('AI', 'Model', FModelEdit.Text);
    if FApiKeyEdit <> nil then
      Ini.WriteString('AI', 'ApiKey', FApiKeyEdit.Text);
    {   - LLM master switch (AskAI guard): the checkbox is the persisted
      truth (loaded straight from ai.ini, toggled by the user); the
      avatar's live value only fills in when the AI tab was never built.
      Default True keeps older ai.ini files without the key on the chat
      path. }
    if FAiEnableCheck <> nil then
      Ini.WriteBool('AI', 'Enabled', FAiEnableCheck.IsChecked)
    else if Assigned(GChaos) then
      Ini.WriteBool('AI', 'Enabled', GChaos.AiEnabled);
    {   - Local Llama (in-process GGUF) backend picks: a missing control
      (panel not built yet) falls back to the avatar's live value / the
      defaults so a rebuild can never lose the settings. }
    if FLlamaGpuCheck <> nil then
      Ini.WriteBool('AI', 'LlamaUseGPU', FLlamaGpuCheck.IsChecked)
    else if Assigned(GChaos) then
      Ini.WriteBool('AI', 'LlamaUseGPU', GChaos.LlamaUseGPU)
    else
      Ini.WriteBool('AI', 'LlamaUseGPU', True);
    if FLlamaThreadsSpin <> nil then
      Ini.WriteInteger('AI', 'LlamaThreads', Round(FLlamaThreadsSpin.Value))
    else if Assigned(GChaos) then
      Ini.WriteInteger('AI', 'LlamaThreads', GChaos.LlamaThreads)
    else
      Ini.WriteInteger('AI', 'LlamaThreads', 4);
    {   - AI backend mode + dedicated GGUF model path: True = Local Llama
      (Offline GGUF), False (default) = Cloud / API Presets. The cloud
      endpoint keys above never carry 'local://llama' anymore - the
      offline pick lives in its own key, so a GGUF browse or a mode
      switch can never overwrite the stored endpoint or the active
      [Preset_x] ring entry. }
    if rbAiLocalLlama <> nil then
      Ini.WriteBool('AI', 'LlamaUseLocal', rbAiLocalLlama.IsChecked);
    if FLlamaModelEdit <> nil then
      Ini.WriteString('AI', 'LlamaModelPath', FLlamaModelEdit.Text);

    {   - webcam section: face follow flag, auto glance flag + its
      interval (seconds, 15..300, default 60). A missing control (panel
      not built yet) falls back to the avatar's live value / the defaults
      so a rebuild can never lose the settings. }
    if FCamFaceFollowCheck <> nil then
      Ini.WriteBool('Webcam', 'FaceFollow', FCamFaceFollowCheck.IsChecked)
    else if Assigned(GChaos) and (GChaos.Webcam <> nil) then
      Ini.WriteBool('Webcam', 'FaceFollow', GChaos.Webcam.FaceFollowEnabled)
    else
      Ini.WriteBool('Webcam', 'FaceFollow', False);
    if FCamAutoWatchCheck <> nil then
      Ini.WriteBool('Webcam', 'AutoWatch', FCamAutoWatchCheck.IsChecked)
    else if Assigned(GChaos) then
      Ini.WriteBool('Webcam', 'AutoWatch', GChaos.AutoCamWatchEnabled);
    if FCamIntervalSpin <> nil then
      Ini.WriteInteger('Webcam', 'AutoWatchSec', Round(FCamIntervalSpin.Value))
    else if Assigned(GChaos) then
      Ini.WriteInteger('Webcam', 'AutoWatchSec', GChaos.AutoCamWatchIntervalSec)
    else
      Ini.WriteInteger('Webcam', 'AutoWatchSec', 60);
    {   - Paket B: Piper speaker id round-trip (multi-speaker voices);
       explicit branches instead of IfThen keep this free of the
       Math/StrUtils overload ambiguity, and a missing spin falls back to
       the avatar's live value so a panel rebuild cannot lose the pick. }
    if FSpeakerSpin <> nil then
      Ini.WriteInteger('AI', 'PiperSpeakerId', Round(FSpeakerSpin.Value))
    else if Assigned(GChaos) then
      Ini.WriteInteger('AI', 'PiperSpeakerId', GChaos.VoiceSpeakerId)
    else
      Ini.WriteInteger('AI', 'PiperSpeakerId', 0);
    { Tool permissions: a missing control (panel not built yet) falls back
      to the avatar's live value so a rebuild can never lose the pick. }
    if FAllowTsfCheck <> nil then
      Ini.WriteBool('Tools', 'AllowTinySoundFont', FAllowTsfCheck.IsChecked)
    else if Assigned(GChaos) then
      Ini.WriteBool('Tools', 'AllowTinySoundFont', GChaos.AllowTinySoundFont);
    {   - SF2 SoundFont round-trip: the RESOLVED pick from the Load SF2...
      dialog / the startup load (ResolveSf2Path guarantees a concrete,
      existing file - or the 8bitsf.SF2 EXE fallback). A missing value
      (panel never built) keeps whatever ai.ini already stores. }
    if FSf2Path <> '' then
      Ini.WriteString('Tools', 'SoundFontPath', FSf2Path);
    if FAllowSedaiCheck <> nil then
      Ini.WriteBool('Tools', 'AllowSedaiAudio', FAllowSedaiCheck.IsChecked)
    else if Assigned(GChaos) then
      Ini.WriteBool('Tools', 'AllowSedaiAudio', GChaos.AllowSedaiAudio)
    else
      Ini.WriteBool('Tools', 'AllowSedaiAudio', True);
    if FAllowMrxCheck <> nil then
      Ini.WriteBool('Tools', 'AllowMrxControl', FAllowMrxCheck.IsChecked)
    else if Assigned(GChaos) then
      Ini.WriteBool('Tools', 'AllowMrxControl', GChaos.AllowMrxControl)
    else
      Ini.WriteBool('Tools', 'AllowMrxControl', True);
    if FAllowOpenRGBCheck <> nil then
      Ini.WriteBool('Tools', 'AllowOpenRGB', FAllowOpenRGBCheck.IsChecked)
    else if Assigned(GChaos) then
      Ini.WriteBool('Tools', 'AllowOpenRGB', GChaos.AllowOpenRGB)
    else
      Ini.WriteBool('Tools', 'AllowOpenRGB', True);

    if FAllowMouseCtrlCheck <> nil then
      Ini.WriteBool('Tools', 'AllowMouseControl', FAllowMouseCtrlCheck.IsChecked)
    else if Assigned(GChaos) then
      Ini.WriteBool('Tools', 'AllowMouseControl', GChaos.AllowMouseControl)
    else
      Ini.WriteBool('Tools', 'AllowMouseControl', True);
    if FSystemPromptEdit <> nil then
      { TMemo keeps real line breaks; TMemIniFile.WriteString would put RAW
        CR/LF into the .ini and corrupt the file on the next read. Escape
        to a literal '\n' token (round-tripped in LoadAiSettings). }
      Ini.WriteString('AI', 'SystemPrompt', StringReplace(FSystemPromptEdit.Text, sLineBreak, '\n', [rfReplaceAll]));
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
end;

function TForm2.SelectedVoskDir: string;
begin
  { Current Vosk pick: the FULL path behind the combo's short display name,
    or '' when nothing is chosen (STT simply stays off). }
  Result := PathForComboIndex(FVoskCombo, FVoskPaths);
end;

function TForm2.SelectedPiperVoice: string;
begin
  { Current piper voice pick: the FULL path (folder or .onnx file) behind
    the combo's short display name. }
  Result := PathForComboIndex(FPiperCombo, FPiperPaths);
end;

procedure TForm2.ApplyAiSettingsToChaos;
begin
  if not Assigned(GChaos) then
    Exit;
  {   - Local Llama (in-process GGUF) backend picks onto the avatar FIRST:
    EnsureAIClient below forwards them into the client (fresh or already
    existing), so a local://llama endpoint always loads its GGUF model
    with the panel's GPU / thread settings. }
  GChaos.LlamaUseGPU := (FLlamaGpuCheck = nil) or FLlamaGpuCheck.IsChecked;
  if FLlamaThreadsSpin <> nil then
    GChaos.LlamaThreads := Round(FLlamaThreadsSpin.Value)
  else
    GChaos.LlamaThreads := 4;
  { AI client on demand - INDEPENDENT of both voice toggles: text chat works
    with the whole audio stack off. }
  {   - backend split: Local Llama (Offline GGUF) runs the in-process
    backend with the DEDICATED model path (empty API key) while the cloud
    endpoint edits and the active [Preset_x] ring stay untouched; Cloud /
    API Presets pushes the endpoint edits exactly as they stand. }
  if (rbAiLocalLlama <> nil) and rbAiLocalLlama.IsChecked then
    GChaos.EnsureAIClient('local://llama', FLlamaModelEdit.Text, '', FSystemPromptEdit.Text)
  else
    GChaos.EnsureAIClient(FBaseUrlEdit.Text, FModelEdit.Text, FApiKeyEdit.Text, FSystemPromptEdit.Text);
  {   - keep the failover notification wired after every (re)creation
    of the client: EnsureAIClient may have created a fresh instance whose
    OnPresetChanged is nil until this line runs. }
  if GChaos.AIClient <> nil then
    GChaos.AIClient.OnPresetChanged := NotifyAiPresetChanged;
  {   - LLM master switch onto the avatar: False makes AskAI drop
    chat requests (offline demos, no HTTP-429 quota noise) while voice /
    direct speak keep working. }
  GChaos.AiEnabled := (FAiEnableCheck <> nil) and FAiEnableCheck.IsChecked;
  { Split activation: TTS and STT are handed to the avatar separately, so
    each side lives/dies alone (TTS-only = engine + voice, no mic; STT-only =
    mic + Vosk, answers as text + gestures). }
  GChaos.VoiceTtsEnabled := FTtsEnableCheck.IsChecked;
  GChaos.VoiceSttEnabled := FSttEnableCheck.IsChecked;
  {   - STT engine + whisper settings onto the avatar BEFORE the
    activation: sttVosk keeps the classic fast streaming recognizer,
    sttWhisper builds TYutaniWhisperSTT from the picked GGML *.bin file
    (multilingual + punctuation, GPU via Vulkan). All four values ride
    into the avatar's rebuild comparison, so an engine / whisper switch
    tears down and rebuilds the pipeline cleanly. The whisper model file
    is handed over only in the Whisper mode (the combo lists the scanned
    whisper\\*.bin files there); the Vosk mode clears it - the pipeline
    consumes it only when sttWhisper is active. }
  if WhisperEngineSelected then
    GChaos.SttEngine := sttWhisper
  else
    GChaos.SttEngine := sttVosk;
  if WhisperEngineSelected and FModelComboListsWhisper then
    GChaos.WhisperModelFile := SelectedVoskDir
  else
    GChaos.WhisperModelFile := '';
  if FWhisperLangCombo <> nil then
  begin
    if FWhisperLangCombo.ItemIndex >= 0 then
      GChaos.WhisperLanguage := FWhisperLangCombo.Items[FWhisperLangCombo.ItemIndex]
    else
      GChaos.WhisperLanguage := 'auto';
  end
  else
    GChaos.WhisperLanguage := 'auto';
  GChaos.WhisperUseGPU := (FWhisperGpuCheck = nil) or FWhisperGpuCheck.IsChecked;
  if FTtsEnableCheck.IsChecked or FSttEnableCheck.IsChecked then
    { Hand the LIVE model picks over so the pipeline loads exactly what the
      combos show (empty picks degrade to text chat + SAPI TTS). The heavy
      ONNX load runs in the background task: the avatar keeps forming /
      idling on the render thread while the model loads; "Piper TTS ready"
      lands in the debug log from there. }
    GChaos.ActivatePendingVoiceAsync(SelectedVoskDir, SelectedPiperVoice);
  {   - Paket B: the stored speaker id rides along into the avatar BEFORE
    the async voice load so the pipeline build picks it up, and the live
    value lands on an already-running pipeline (a voice switch re-clamps
    through SyncSpeakerRange once the new model is up). }
  if FSpeakerSpin <> nil then
    GChaos.VoiceSpeakerId := Round(FSpeakerSpin.Value)
  else
    GChaos.VoiceSpeakerId := 0;
  { OBS lip-sync mode mirrors the pipeline live when it exists. }
  if GChaos.VoicePipeline <> nil then
    GChaos.VoicePipeline.MicLipSyncOnly := FMicLipSyncCheck.IsChecked;
  {   - webcam: face follow / auto glance state from ai.ini onto the avatar
    (the host's countdown timer reads AutoCamWatch* every second). Face
    follow ON from a previous session also STARTS the camera right here -
    the startup pass runs ~2.6 s after form creation, so the driver open
    never competes with the mesh restore. A failed start (camera busy /
    absent) leaves the checkbox on and logs the reason - the user retries
    with one click. }
  if GChaos.Webcam <> nil then
  begin
    GChaos.Webcam.FaceFollowEnabled := (FCamFaceFollowCheck <> nil) and FCamFaceFollowCheck.IsChecked;
    {   - startup restore: the camera START runs on a background thread (a
      cold driver open takes 0.5-2 s - the panel would visibly freeze if
      ApplyAiSettingsToChaos blocked on it, and this method runs on EVERY
      panel show / voice toggle, not only once at startup). The session
      bracket lets the avatar's destructor wait for the open before it
      frees the module; a failed start is logged for the retry click. }
    if GChaos.Webcam.FaceFollowEnabled and (not GChaos.Webcam.Running) then
    begin
      GChaos.AppendDebugLog('Webcam face follow restored - starting camera in the background');
      TThread.CreateAnonymousThread(
        procedure
        var
          Cam: TYutaniWebcam;
        begin
          Cam := nil;
          if (GChaos <> nil) and (GChaos.Webcam <> nil) then
            Cam := GChaos.Webcam;
          if (Cam = nil) or (not Cam.BeginSession) then
            Exit;
          try
            if Cam.FaceFollowEnabled and (not Cam.Running) then
              if not Cam.Start(0) then
                GChaos.AppendDebugLog('Webcam face follow: camera start failed - ' + Cam.LastStatus);
          finally
            Cam.EndSession;
          end;
        end).Start;
    end;
  end;
  { Tool permissions onto the avatar; EnsureAIClient re-runs right after so
    the client's system prompt teaches exactly the enabled tools' tags. }
  GChaos.AllowTinySoundFont := (FAllowTsfCheck <> nil) and FAllowTsfCheck.IsChecked;
  GChaos.AllowSedaiAudio := (FAllowSedaiCheck <> nil) and FAllowSedaiCheck.IsChecked;
  GChaos.AllowMrxControl := (FAllowMrxCheck <> nil) and FAllowMrxCheck.IsChecked;
  GChaos.AllowOpenRGB := (FAllowOpenRGBCheck <> nil) and FAllowOpenRGBCheck.IsChecked;
  GChaos.AllowMouseControl := (FAllowMouseCtrlCheck <> nil) and FAllowMouseCtrlCheck.IsChecked;

  GChaos.EnsureAIClient('', '', '', '');
  {   - SF2 SoundFont pick onto the avatar: the property setter forwards it
    to the live pipeline's LoadSoundfont and SetupVoicePipeline re-applies
    it after a later pipeline build, so the pick survives voice toggles /
    reactivations. An empty value keeps the pipeline's 8bitsf.SF2 default. }
  if FSf2Path <> '' then
    GChaos.SynthSoundFontPath := FSf2Path;
  GChaos.AutoCamWatchEnabled := (FCamAutoWatchCheck <> nil) and FCamAutoWatchCheck.IsChecked;
  if FCamIntervalSpin <> nil then
    GChaos.AutoCamWatchIntervalSec := Round(FCamIntervalSpin.Value)
  else
    GChaos.AutoCamWatchIntervalSec := 60;
  {   - Paket B: clamp the spin against the CURRENT pipeline state - with
    no pipeline up (both toggles off) the range stays wide, with one up it
    reflects the loaded voice's num_speakers. }
  SyncSpeakerRange;
end;

procedure TForm2.OnTtsEnableToggle(Sender: TObject);
begin
  { GUARD: skip the echo storm while LoadAiSettings fills the controls. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  ApplyAiSettingsToChaos;
end;

procedure TForm2.OnSttEnableToggle(Sender: TObject);
begin
  { GUARD: see OnTtsEnableToggle. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  ApplyAiSettingsToChaos;
end;

procedure TForm2.OnMicLipSyncToggle(Sender: TObject);
begin
  { GUARD: see OnTtsEnableToggle. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if Assigned(GChaos) and (GChaos.VoicePipeline <> nil) then
    GChaos.VoicePipeline.MicLipSyncOnly := FMicLipSyncCheck.IsChecked;
end;

function TForm2.ResolveSf2Path(const AStored: string): string;
begin
  { ai.ini [Tools] SoundFontPath resolver: an empty entry or a file that
    vanished falls back to 8bitsf.SF2 beside the EXE - the same fallback
    the pipeline's LoadSoundfont / YutaniTsfEnsureLoaded apply, so the
    label never promises a font the synth cannot load. }
  Result := Trim(AStored);
  if (Result = '') or (not FileExists(Result)) then
    Result := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + '8bitsf.SF2';
end;

procedure TForm2.OnLoadSf2Click(Sender: TObject);
var
  Dlg: TOpenDialog;
begin
  { Load SF2... dialog: SoundFonts filter, EXE folder preselected. A picked
    file updates the label + the resolved pick, persists through
    SaveAiSettings (ai.ini [Tools] SoundFontPath) and goes live on the
    avatar immediately - the property setter loads the font into the
    pipeline (or the next SetupVoicePipeline does, when no pipeline exists
    yet). Cancel leaves everything untouched. }
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Load SoundFont (.sf2)';
    Dlg.Filter := 'SoundFonts (*.sf2)|*.sf2';
    Dlg.InitialDir := ExtractFilePath(ParamStr(0));
    if not Dlg.Execute then
      Exit;
    FSf2Path := Dlg.FileName;
    if FSf2Lbl <> nil then
      FSf2Lbl.Text := 'SF2: ' + ExtractFileName(FSf2Path);
    SaveAiSettings;
    if Assigned(GChaos) then
      GChaos.SynthSoundFontPath := FSf2Path;
  finally
    Dlg.Free;
  end;
end;

procedure TForm2.OnBrowseGgufClick(Sender: TObject);
var
  Dlg: TOpenDialog;
begin
  { Browse .gguf...: picks a local GGUF model for the built-in in-process
    Llama backend. The pick goes into the DEDICATED llama model edit and
    selects the Local Llama radio - the Cloud / API Presets endpoint edits
    (Base URL / Model / API key) and the active [Preset_x] ring entry are
    NEVER written, so a later switch back to the cloud preset restores it
    exactly as it stood. Cancel leaves everything untouched. }
  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Select local GGUF model';
    Dlg.Filter := 'GGUF Models (*.gguf)|*.gguf';
    Dlg.InitialDir := ExtractFilePath(ParamStr(0));
    if not Dlg.Execute then
      Exit;
    FLlamaModelEdit.Text := Dlg.FileName;
    { Selecting the radio fires OnAiBackendModeChange (persist + push the
      offline backend onto the live client). When Local Llama was already
      the active mode the assignment is a no-op - persist + push
      explicitly so the freshly typed path still goes live. }
    if not rbAiLocalLlama.IsChecked then
      rbAiLocalLlama.IsChecked := True
    else
      OnAiBackendModeChange(nil);
  finally
    Dlg.Free;
  end;
end;

procedure TForm2.OnAiBackendModeChange(Sender: TObject);
begin
  { Group uncheck: FMX fires the group sibling's OnChange (IsChecked =
    False) on every radio switch - only the CHECKED radio drives the
    switch, an explicit nil-Sender call (Browse .gguf... pick) always
    runs. }
  if (Sender is TRadioButton) and (not TRadioButton(Sender).IsChecked) then
    Exit;
  { GUARD: the radio selection is also re-applied while LoadAiSettings
    pushes INI values into the controls - those are not user picks. }
  if FLoadingAiSettings then
    Exit;
  { Backend switch: persist the new mode and re-apply onto the avatar.
    Cloud / API Presets: the endpoint edits + system prompt go straight
    into EnsureAIClient and the active [Preset_x] ring entry re-syncs -
    the cloud pick is restored EXACTLY as the edits hold it. Local Llama
    (Offline GGUF): 'local://llama' + the dedicated GGUF model path (with
    an empty API key) go into EnsureAIClient while the cloud edits and
    the [Preset_x] ring stay untouched. }
  SaveAiSettings;
  ApplyAiSettingsToChaos;
end;

procedure TForm2.OnLlamaSettingChange(Sender: TObject);
begin
  { GUARD: see OnTtsEnableToggle - the INI load fills the checkbox / spin /
    model edit programmatically and must not re-save the file mid-load. }
  if FLoadingAiSettings then
    Exit;
  { GPU offload / thread count / GGUF model path for the in-process
    backend: persist and re-apply onto the avatar - a changed value
    reconfigures the local://llama endpoint (and reloads the local model
    with the new settings on the next ask). The cloud endpoint keys and
    the [Preset_x] ring are not touched. }
  SaveAiSettings;
  ApplyAiSettingsToChaos;
end;

procedure TForm2.OnAllowTsfToggle(Sender: TObject);
begin
  { GUARD: see OnTtsEnableToggle. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if Assigned(GChaos) then
  begin
    GChaos.AllowTinySoundFont := FAllowTsfCheck.IsChecked;
    GChaos.EnsureAIClient('', '', '', '');
  end;
end;

procedure TForm2.OnAllowSedaiToggle(Sender: TObject);
begin
  { GUARD: see OnTtsEnableToggle. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if Assigned(GChaos) then
  begin
    GChaos.AllowSedaiAudio := FAllowSedaiCheck.IsChecked;
    GChaos.EnsureAIClient('', '', '', '');
  end;
end;

procedure TForm2.OnAllowMouseToggle(Sender: TObject);
begin
  { GUARD: see OnTtsEnableToggle. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if Assigned(GChaos) then
  begin
    GChaos.AllowMouseControl := FAllowMouseCtrlCheck.IsChecked;
    GChaos.EnsureAIClient('', '', '', '');
  end;
end;

procedure TForm2.OnAllowMrxToggle(Sender: TObject);
begin
  { GUARD: see OnTtsEnableToggle. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if Assigned(GChaos) then
  begin
    GChaos.AllowMrxControl := FAllowMrxCheck.IsChecked;
    GChaos.EnsureAIClient('', '', '', '');
  end;
end;

procedure TForm2.OnAllowOpenRGBToggle(Sender: TObject);
begin
  { GUARD: see OnTtsEnableToggle. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if Assigned(GChaos) then
  begin
    GChaos.AllowOpenRGB := FAllowOpenRGBCheck.IsChecked;
    ApplyAiSettingsToChaos;
  end;
end;

procedure TForm2.OnAiEnableToggle(Sender: TObject);
begin
  { GUARD: see OnTtsEnableToggle - the load pass re-checks the box from
    ai.ini and must not re-save the file mid-load. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  { Straight onto the avatar: AskAI gates on AiEnabled, so unchecking
    immediately silences the LLM (no 429 noise on offline demos) while
    TTS / Direct Speak keep working untouched. }
  if Assigned(GChaos) then
    GChaos.AiEnabled := FAiEnableCheck.IsChecked;
end;
{==============================================================================
    Webcam section handlers (AI tab)
==============================================================================}

procedure TForm2.OnCamFaceFollowToggle(Sender: TObject);
var
  Cam: TYutaniWebcam;
begin
  { GUARD: the load pass re-checks the box from ai.ini and must not re-save
    the file mid-load (same pattern as the voice / LLM toggles). }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if not Assigned(GChaos) then
    Exit;
  Cam := GChaos.Webcam;
  if Cam = nil then
    Exit;
  Cam.FaceFollowEnabled := FCamFaceFollowCheck.IsChecked;
  if FCamFaceFollowCheck.IsChecked then
  begin
    { Start streaming on demand - ON A BACKGROUND THREAD (a cold driver
      open takes 0.5-2 s, the checkbox click must not freeze the panel).
      The hidden 1x1 capture window opens the driver on its own worker
      thread; the render thread's gaze layer picks the face up through the
      tracking snapshot automatically. A failed start (no camera / device
      locked) is reported on the status label + debug log and the checkbox
      stays checked - a retry is one click once the camera is free. }
    if not Cam.Running then
    begin
      if FCamStatusLbl <> nil then
        FCamStatusLbl.Text := 'Webcam: starting...';
      GChaos.AppendDebugLog('Webcam face follow on - starting camera in the background');
      TThread.CreateAnonymousThread(
        procedure
        var
          Started: Boolean;
          Status: string;
        begin
          Started := False;
          Status := '';
          if Cam.BeginSession then
          try
            if (not Cam.Running) and Cam.FaceFollowEnabled then
            begin
              Started := Cam.Start(0);
              Status := Cam.LastStatus;
            end;
          finally
            Cam.EndSession;
          end;
          TThread.Queue(nil,
            procedure
            begin
              if Application.Terminated or (Form2 = nil) or (FCamStatusLbl = nil) then
                Exit;
              if Started then
                FCamStatusLbl.Text := 'Webcam: starting...'
              else
                FCamStatusLbl.Text := 'Webcam: start failed - ' + Status;
              if (GChaos <> nil) and (Status <> '') then
              begin
                if Started then
                  GChaos.AppendDebugLog('Webcam face follow: camera start OK - tracking at 160x120')
                else
                  GChaos.AppendDebugLog('Webcam face follow: camera start FAILED - ' + Status);
              end;
            end);
        end).Start;
    end;
  end
  else
  begin
    { Follow off: stop the camera again (auto-glance probes it on demand
      when its interval fires) so the LED goes dark immediately. Stop is
      thread-safe and joins the worker; on a dead camera it is a no-op. }
    Cam.Stop;
    GChaos.AppendDebugLog('Webcam face follow off - camera stopped');
    if FCamStatusLbl <> nil then
      FCamStatusLbl.Text := 'Webcam: off';
  end;
end;

procedure TForm2.OnCamAutoWatchToggle(Sender: TObject);
begin
  { GUARD as above. The countdown itself lives on the host form (Unit1's
    one-second timer); the avatar's AutoCamWatch* properties are the shared
    state this writes - the timer re-arms within one tick of the change. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if Assigned(GChaos) then
    GChaos.AutoCamWatchEnabled := FCamAutoWatchCheck.IsChecked;
end;

procedure TForm2.OnCamIntervalSpinChange(Sender: TObject);
begin
  { GUARD as above. Spin values clamp inside the avatar property (15..300);
    the TSpinBox Min/Max keep the control itself in range already. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if Assigned(GChaos) and (FCamIntervalSpin <> nil) then
    GChaos.AutoCamWatchIntervalSec := Round(FCamIntervalSpin.Value);
end;

procedure TForm2.OnTestCamSnap(Sender: TObject);
var
  Cam: TYutaniWebcam;
begin
  { One-shot snapshot test: the capture (start -> one fresh frame -> stop,
    up to ~3.5 s on a cold driver) runs on a background thread so the panel
    never freezes; the result text is queued back to the MAIN thread. The
    test is purely LOCAL - nothing is sent to the AI, no quota is spent.
    The worker thread only touches the locally captured Cam reference
    (session-bracketed, so the avatar's destructor waits for it) and the
    queue closure reads the captured result strings + guards on the
    GChaos global - never form fields from the worker thread. }
  if not Assigned(GChaos) then
    Exit;
  Cam := GChaos.Webcam;
  if Cam = nil then
    Exit;
  if FCamStatusLbl <> nil then
    FCamStatusLbl.Text := 'Webcam: capturing test snap...';
  GChaos.AppendDebugLog('Test Cam Snap pressed - on-demand snapshot (camera blinks on)');
  TThread.CreateAnonymousThread(
    procedure
    var
      Img, Status: string;
      KB: Double;
    begin
      Img := '';
      Status := '';
      { Outer session bracket: the avatar's destructor waits for this block
        (CaptureFrameBase64 brackets itself, nesting just counts twice). }
      if Cam.BeginSession then
      try
        Img := Cam.CaptureFrameBase64(640);
        Status := Cam.LastStatus;
      finally
        Cam.EndSession;
      end;
      TThread.Queue(nil,
        procedure
        begin
          if Application.Terminated or (Form2 = nil) or (FCamStatusLbl = nil) then
            Exit;
          if Img <> '' then
          begin
            { The data-URL overhead (~33%) is subtracted for a rough JPEG
              size readout: (len - 23 header) * 3/4. }
            KB := (Length(Img) - 23) * 0.75 / 1024.0;
            FCamStatusLbl.Text := Format('Webcam: snap OK - %.1f KB JPEG (data URL)', [KB]);
            if GChaos <> nil then
              GChaos.AppendDebugLog(Format('Test Cam Snap: %.1f KB JPEG captured', [KB]));
          end
          else
          begin
            FCamStatusLbl.Text := 'Webcam: snap failed - ' + Status;
            if GChaos <> nil then
              GChaos.AppendDebugLog('Test Cam Snap FAILED - ' + Status);
          end;
        end);
    end).Start;
end;

{==============================================================================
    - AI provider presets + automatic 429 failover (AI & Voice tab)
==============================================================================}

procedure TForm2.RefreshAiPresetCombo;
var
  I: Integer;
  P: TYutaniAiPreset;
begin
  { Refill from the client's preset ring. FLoadingPresets suppresses the
    combo's OnChange while the items / selection are assigned - those are
    programmatic writes, not user picks. Entry text: 'Name - Model' (the
    model is what distinguishes two presets on the same provider); every
    entry carries its ring index in Items.Objects so handler lookups stay
    stable even while the client's ActivePresetIndex changes. }
  if (FAiPresetCombo = nil) or (not Assigned(GChaos)) or (GChaos.AIClient = nil) then
    Exit;
  FLoadingPresets := True;
  try
    FAiPresetCombo.Clear;
    FAiPresetCombo.Items.BeginUpdate;
    try
      for I := 0 to GChaos.AIClient.PresetCount - 1 do
      begin
        P := GChaos.AIClient.GetPreset(I);
        if P.Model <> '' then
          FAiPresetCombo.Items.AddObject(P.Name + ' - ' + P.Model, TObject(I))
        else
          FAiPresetCombo.Items.AddObject(P.Name, TObject(I));
      end;
    finally
      FAiPresetCombo.Items.EndUpdate;
    end;
    { Select the active preset: the combo lists every ring entry, so the
      active one always has its row (-1 = no active preset, the endpoint
      edits run as a custom setup until the next manual pick). }
    for I := 0 to FAiPresetCombo.Items.Count - 1 do
      if Integer(FAiPresetCombo.Items.Objects[I]) = GChaos.AIClient.ActivePresetIndex then
      begin
        FAiPresetCombo.ItemIndex := I;
        Break;
      end;
  finally
    FLoadingPresets := False;
  end;
end;

procedure TForm2.LoadAiPresets;
begin
  if (not Assigned(GChaos)) or (GChaos.AIClient = nil) then
    Exit;
  GChaos.AIClient.LoadPresets(GetAiIniPath);
  if GChaos.AIClient.ActivePresetIndex >= 0 then
    GChaos.AIClient.ActivatePreset(GChaos.AIClient.ActivePresetIndex);
  FLoadingPresets := True;
  try
    if FAutoFailoverCheck <> nil then
      FAutoFailoverCheck.IsChecked := GChaos.AIClient.AutoFailover;
  finally
    FLoadingPresets := False;
  end;
  RefreshAiPresetCombo;
end;

procedure TForm2.OnAiPresetComboChange(Sender: TObject);
var
  RingIndex: Integer;
begin
  { GUARD: the fill pass in RefreshAiPresetCombo assigns ItemIndex
    programmatically - not a user pick, nothing to apply or save. }
  if FLoadingPresets or FLoadingAiSettings then
    Exit;
  if (FAiPresetCombo.ItemIndex < 0) or (not Assigned(GChaos)) or (GChaos.AIClient = nil) then
    Exit;
  { Ring index from the row's Objects slot (the combo's ItemIndex is NOT
    the ring index - the row set and the ring are just usually in step).
    Activating pushes BaseURL / key / model / system prompt into the live
    client AND the endpoint edits below - the edits are the active
    preset's view, persona included. }
  RingIndex := Integer(FAiPresetCombo.Items.Objects[FAiPresetCombo.ItemIndex]);
  if GChaos.AIClient.ActivatePreset(RingIndex) then
  begin
    FLoadingAiSettings := True;
    try
      FBaseUrlEdit.Text := GChaos.AIClient.BaseURL;
      FModelEdit.Text := GChaos.AIClient.Model;
      FApiKeyEdit.Text := GChaos.AIClient.ApiKey;
      FSystemPromptEdit.Text := GChaos.AIClient.SystemPrompt;
    finally
      FLoadingAiSettings := False;
    end;
    { Persist the new active index right away: a crash before the next
      SaveAiSettings must not lose the switch. }
    if GChaos.AIClient <> nil then
      GChaos.AIClient.SavePresets(GetAiIniPath);
    { An explicit preset pick is a Cloud / API Presets action: flip the
      backend radio back (its OnChange persists + re-applies the preset's
      endpoint through EnsureAIClient) so the panel state and the live
      client agree on the cloud backend again. }
    if (rbAiLocalLlama <> nil) and rbAiLocalLlama.IsChecked then
      rbAiCloudPreset.IsChecked := True;
    SaveAiSettings;
  end;
end;

procedure TForm2.OnSavePresetClick(Sender: TObject);
begin
  { Save Preset: the endpoint edits overwrite the selected preset; the
    ini follows immediately. No combo rebuild needed - name and model may
    have changed though, so refresh for the label. }
  if (not Assigned(GChaos)) or (GChaos.AIClient = nil) then
    Exit;
  { Local Llama (Offline GGUF) active: SavePresetFromCurrent would clone
    the client's CURRENT state ('local://llama' + the GGUF path) over the
    selected cloud preset - the [Preset_x] ring stays untouched in this
    mode. }
  if (rbAiLocalLlama <> nil) and rbAiLocalLlama.IsChecked then
    Exit;
  if (FAiPresetCombo.ItemIndex >= 0) and GChaos.AIClient.SavePresetFromCurrent(Integer(FAiPresetCombo.Items.Objects[FAiPresetCombo.ItemIndex])) then
  begin
    GChaos.AIClient.SavePresets(GetAiIniPath);
    RefreshAiPresetCombo;
  end;
end;

procedure TForm2.OnNewPresetClick(Sender: TObject);
begin
  { New: a preset cloned from the endpoint edits (the user typically edits
    URL / key / model first, then presses New to keep the previous preset
    intact). The fresh entry becomes active; combo + ini follow. }
  if (not Assigned(GChaos)) or (GChaos.AIClient = nil) then
    Exit;
  { Local Llama (Offline GGUF) active: AddPresetFromCurrent would clone
    the client's CURRENT state ('local://llama' + the GGUF path) into the
    [Preset_x] ring - the cloud presets stay untouched in this mode. }
  if (rbAiLocalLlama <> nil) and rbAiLocalLlama.IsChecked then
    Exit;
  if GChaos.AIClient.AddPresetFromCurrent >= 0 then
  begin
    GChaos.AIClient.SavePresets(GetAiIniPath);
    RefreshAiPresetCombo;
  end;
end;

procedure TForm2.OnDeletePresetClick(Sender: TObject);
var
  RingIndex: Integer;
begin
  { Delete: removes the selected preset from the ring; the client keeps
    the endpoint valid (next usable preset becomes active). Combo + ini
    follow; the endpoint edits refresh through the change notification. }
  if (not Assigned(GChaos)) or (GChaos.AIClient = nil) then
    Exit;
  if FAiPresetCombo.ItemIndex < 0 then
    Exit;
  RingIndex := Integer(FAiPresetCombo.Items.Objects[FAiPresetCombo.ItemIndex]);
  if GChaos.AIClient.DeletePreset(RingIndex) then
  begin
    GChaos.AIClient.SavePresets(GetAiIniPath);
    RefreshAiPresetCombo;
    { The edits mirror whatever preset the client switched to (or the
      untouched endpoint when the deleted one was not active). }
    FLoadingAiSettings := True;
    try
      FBaseUrlEdit.Text := GChaos.AIClient.BaseURL;
      FModelEdit.Text := GChaos.AIClient.Model;
      FApiKeyEdit.Text := GChaos.AIClient.ApiKey;
    finally
      FLoadingAiSettings := False;
    end;
  end;
end;

procedure TForm2.OnAutoFailoverToggle(Sender: TObject);
begin
  { GUARD: LoadAiPresets assigns the checkbox from the ini - not a user
    toggle. }
  if FLoadingPresets or FLoadingAiSettings then
    Exit;
  if (not Assigned(GChaos)) or (GChaos.AIClient = nil) then
    Exit;
  GChaos.AIClient.AutoFailover := FAutoFailoverCheck.IsChecked;
  GChaos.AIClient.SavePresets(GetAiIniPath);
end;

procedure TForm2.NotifyAiPresetChanged(Sender: TObject; APresetIndex: Integer; const APresetName: string);
begin
  { Client callback after an AUTOMATIC failover switch (queued on the main
    thread by the client): combo selection + endpoint edits follow the new
    active preset, and the status label tells the user WHY the provider
    changed (quota exhausted on the previous one). }
  if (FAiPresetCombo = nil) or (not Assigned(GChaos)) or (GChaos.AIClient = nil) then
    Exit;
  RefreshAiPresetCombo;
  FLoadingAiSettings := True;
  try
    FBaseUrlEdit.Text := GChaos.AIClient.BaseURL;
    FModelEdit.Text := GChaos.AIClient.Model;
    FApiKeyEdit.Text := GChaos.AIClient.ApiKey;
  finally
    FLoadingAiSettings := False;
  end;
  if FStatusLabel <> nil then
    FStatusLabel.Text := 'Quota limit hit - switched to preset: ' + APresetName;
end;

procedure TForm2.OnVoskComboChange(Sender: TObject);
begin
  { GUARD: combo selections change while the INI pick is re-selected during
    the load - those are not user picks. }
  if FLoadingAiSettings then
    Exit;
  { Model picks are applied immediately: store AND re-apply, so a Vosk
    model switch in the combo reaches the avatar without waiting for the
    next activation (ApplyAiSettingsToChaos hands the new pick to
    ActivatePendingVoice / the live pipeline). }
  SaveAiSettings;
  ApplyAiSettingsToChaos;
end;

procedure TForm2.OnPiperComboChange(Sender: TObject);
begin
  { GUARD: see OnVoskComboChange. }
  if FLoadingAiSettings then
    Exit;
  { Same immediate re-apply for the piper voice pick. }
  SaveAiSettings;
  ApplyAiSettingsToChaos;
  {   - Paket B: a DIFFERENT voice may carry a different speaker count -
    re-clamp the spin range right after the new model went live (the
    pipeline re-resolves the .onnx.json during the apply). }
  SyncSpeakerRange;
end;

procedure TForm2.SyncSpeakerRange;
var
  Count: Integer;
begin
  {   - Paket B: clamps the Speaker ID spin box to the LOADED piper voice's
    real range - GChaos.VoiceSpeakerCount reads the pipeline's num_speakers
    (from the .onnx.json sidecar; 1 while no pipeline exists / the voice
    has no sidecar, in which case Max stays the wide 99 so a JSON-less
    multi-speaker model remains manually settable). Max(Count - 1, 99)
    deliberately NEVER shrinks below 99: a single-speaker voice pins the
    value to 0 on write anyway (the avatar clamps), so shrinking the UI
    range would only lock the user out of ids a later voice offers. The
    current value is pulled back into range (and pushed live if it moved).
    Called from the 400 ms status timer (catches the async voice load) and
    after every voice re-apply - writes ONLY when something actually moved,
    so a steady state costs two integer compares. }
  if (FSpeakerSpin = nil) or (GChaos = nil) then
    Exit;
  Count := GChaos.VoiceSpeakerCount;
  if Count > 1 then
  begin
    if FSpeakerSpin.Max <> Count - 1 then
      FSpeakerSpin.Max := Count - 1;
  end
  else if FSpeakerSpin.Max <> 99 then
    FSpeakerSpin.Max := 99;
  if FSpeakerSpin.Value > FSpeakerSpin.Max then
    FSpeakerSpin.Value := FSpeakerSpin.Max;
  { Mirror the live id (an out-of-range stored value clamps in the avatar,
    the spin shows what actually plays) - writing the SAME value back
    would fire OnChange and hit ai.ini; guard with a real comparison. }
  if (GChaos.VoiceSpeakerId >= 0) and (Round(FSpeakerSpin.Value) <> GChaos.VoiceSpeakerId) and (GChaos.VoiceSpeakerId <= FSpeakerSpin.Max) then
    FSpeakerSpin.Value := GChaos.VoiceSpeakerId;
end;

procedure TForm2.OnSpeakerSpinChange(Sender: TObject);
begin
  {   - Paket B: live write-through - the avatar forwards the id straight
    into the running pipeline (next utterance speaks with the new persona,
    no rebuild) and keeps it for the next pipeline build. The INI save is
    guard-aware exactly like the other AI controls so LoadAiSettings' fill
    cannot overwrite ai.ini with defaults. }
  if FLoadingAiSettings then
    Exit;
  if GChaos <> nil then
    GChaos.VoiceSpeakerId := Round(FSpeakerSpin.Value);
  SaveAiSettings;
end;

procedure TForm2.OnBrowseVosk(Sender: TObject);
var
  Dir: string;
  Dlg: TOpenDialog;
begin
  {   - engine-aware browse: the Whisper mode picks a GGML model FILE
    (whisper.cpp consumes single whisper\*.bin files) through an open
    dialog filtered to *.bin and starting in <ExeDir>\whisper; the Vosk
    mode keeps the folder picker. Both feed the SAME combo + parallel
    array (short display name, full path) and persist + re-apply
    immediately. }
  if WhisperEngineSelected then
  begin
    Dlg := TOpenDialog.Create(nil);
    try
      Dlg.Title := 'Select Whisper GGML model';
      Dlg.Filter := 'Whisper GGML Models (*.bin)|*.bin';
      Dlg.InitialDir := ExtractFilePath(ParamStr(0)) + 'whisper';
      if Dlg.Execute then
      begin
        SelectModelEntry(FVoskCombo, FVoskPaths, Dlg.FileName);
        SaveAiSettings;
        ApplyAiSettingsToChaos;
      end;
    finally
      Dlg.Free;
    end;
  end
  else
  begin
    { Manual folder pick: ANY path / language works (the INI stores it, the
      pipeline loads it), independent of the auto-scan folders. The combo
      shows the short folder name, the parallel array keeps the full path. }
    Dir := '';
    if SelectDirectory('Select Vosk model folder', ExtractFilePath(ParamStr(0)), Dir) then
    begin
      SelectModelEntry(FVoskCombo, FVoskPaths, Dir);
      SaveAiSettings;
      ApplyAiSettingsToChaos;
    end;
  end;
end;

procedure TForm2.OnBrowsePiper(Sender: TObject);
var
  Dir: string;
begin
  Dir := '';
  if SelectDirectory('Select Piper voice folder (or .onnx parent)', ExtractFilePath(ParamStr(0)), Dir) then
  begin
    SelectModelEntry(FPiperCombo, FPiperPaths, Dir);
    SaveAiSettings;
    ApplyAiSettingsToChaos;
  end;
end;

function TForm2.WhisperEngineSelected: Boolean;
begin
  { Current STT engine pick (0 = Vosk, 1 = Whisper); a nil combo (panel
    not built) keeps the Vosk default. }
  Result := (FSttEngineCombo <> nil) and (FSttEngineCombo.ItemIndex = 1);
end;

procedure TForm2.UpdateSttEngineUi;
var
  WhisperOn: Boolean;
begin
  { Whisper option row + model combo caption follow the engine pick: the
    language / GPU row grays out in the Vosk mode (stays VISIBLE so the
    tab layout never shifts) and the caption names the combo's active
    scan source. }
  if FSttEngineCombo = nil then
    Exit;
  WhisperOn := FSttEngineCombo.ItemIndex = 1;
  if FWhisperLangLbl <> nil then
    FWhisperLangLbl.Enabled := WhisperOn;
  if FWhisperLangCombo <> nil then
    FWhisperLangCombo.Enabled := WhisperOn;
  if FWhisperGpuCheck <> nil then
    FWhisperGpuCheck.Enabled := WhisperOn;
  if FSttModelLbl <> nil then
  begin
    if WhisperOn then
      FSttModelLbl.Text := 'Whisper GGML Model (auto-scan whisper\\*.bin):'
    else
      FSttModelLbl.Text := 'Vosk STT Model (auto-scan vosk\\*):';
  end;
end;

procedure TForm2.SelectEngineModelFromIni;
var
  Ini: TMemIniFile;
  S: string;
begin
  { Re-selects the persisted model of the ACTIVE engine after a re-fill of
    the model combo (engine switch / reload): the Whisper mode restores
    [Voice] WhisperModel, the Vosk mode [Models] VoskModelDir. A missing /
    vanished path leaves the first scanned entry selected (the fill's own
    default) - same degrade as LoadAiSettings. }
  if FVoskCombo = nil then
    Exit;
  if not FileExists(GetAiIniPath) then
    Exit;
  Ini := TMemIniFile.Create(GetAiIniPath);
  try
    if WhisperEngineSelected then
    begin
      S := Ini.ReadString('Voice', 'WhisperModel', '');
      if (S <> '') and FileExists(S) then
        SelectModelEntry(FVoskCombo, FVoskPaths, S);
    end
    else
    begin
      S := Ini.ReadString('Models', 'VoskModelDir', '');
      if (S <> '') and DirectoryExists(S) then
        SelectModelEntry(FVoskCombo, FVoskPaths, S);
    end;
  finally
    Ini.Free;
  end;
end;

procedure TForm2.OnSttEngineChange(Sender: TObject);
begin
  { GUARD: the engine combo's selection is also re-applied while
    LoadAiSettings pushes INI values into the controls - those are not
    user picks. }
  if FLoadingAiSettings then
    Exit;
  { Engine switch: persist the new pick FIRST (the model path keys are
    guarded by the combo's scan mode, which still lists the OLD engine's
    models here - so both engines' stored models survive), then re-scan
    the model combo for the new engine's source and restore the persisted
    model of the new engine. The re-fill runs under the load guard: the
    combo's ItemIndex changes would otherwise fire OnVoskComboChange and
    apply the FIRST scanned entry before the stored pick got re-selected. }
  UpdateSttEngineUi;
  SaveAiSettings;
  FLoadingAiSettings := True;
  try
    FillModelCombos;
    SelectEngineModelFromIni;
  finally
    FLoadingAiSettings := False;
  end;
  SaveAiSettings;
  ApplyAiSettingsToChaos;
end;

procedure TForm2.OnWhisperOptionChange(Sender: TObject);
begin
  { GUARD: see OnSttEngineChange. }
  if FLoadingAiSettings then
    Exit;
  { Whisper language / GPU pick: persist and re-apply - both ride into the
    avatar's whisper settings; a live pipeline consumes the language at
    its next decode after a rebuild and the GPU flag at the next model
    load. }
  SaveAiSettings;
  ApplyAiSettingsToChaos;
end;

procedure TForm2.OnReloadModels(Sender: TObject);
var
  VoskSel, PiperSel: string;
begin
  { Keep the current picks across the re-scan. }
  VoskSel := SelectedVoskDir;
  PiperSel := SelectedPiperVoice;
  FillModelCombos;
  { Re-select the previously picked full paths (re-added on top when the
    re-scan no longer lists them - e.g. an external drive vanished and the
    pick should still survive in the INI). The Vosk slot holds a model
    DIRECTORY in the Vosk mode and a GGML *.bin model FILE in the Whisper
    mode, so both existence tests are tried - exactly the piper branch's
    combined check. }
  if (VoskSel <> '') and (DirectoryExists(VoskSel) or FileExists(VoskSel)) then
    SelectModelEntry(FVoskCombo, FVoskPaths, VoskSel);
  if (PiperSel <> '') and ((DirectoryExists(PiperSel)) or FileExists(PiperSel)) then
    SelectModelEntry(FPiperCombo, FPiperPaths, PiperSel);
end;

procedure TForm2.OnDownloadVoskModels(Sender: TObject);
begin
  { Exact official Vosk model download page (alphacephei.com/vosk/models
    lists every model archive). ShellExecute with 'open' launches the
    default browser. }
  ShellExecute(0, 'open', 'https://alphacephei.com/vosk/models', nil, nil, SW_SHOWNORMAL);
end;

procedure TForm2.OnDownloadPiperVoices(Sender: TObject);
begin
  { Exact official sherpa-onnx TTS model release page: the tts-models tag
    on the k2-fsa/sherpa-onnx GitHub repository hosts the piper voice
    archives (vits-piper-* folders) the auto-scan expects. }
  ShellExecute(0, 'open', 'https://github.com/k2-fsa/sherpa-onnx/releases/tag/tts-models', nil, nil, SW_SHOWNORMAL);
end;

procedure TForm2.OnDownloadWhisperClick(Sender: TObject);
begin
  { Official whisper.cpp GGML model tree on Hugging Face: the ggml-*.bin
    files the whisper\\*.bin model scan expects land here. ShellExecute
    with 'open' launches the default browser. }
  ShellExecute(0, 'open', 'https://huggingface.co/ggerganov/whisper.cpp/tree/main', nil, nil, SW_SHOWNORMAL);
end;

{  : OnDownloadSherpaDlls is gone with its button - the
  sherpa-onnx DLLs ship inside the release, nothing to fetch. }

procedure TForm2.OnAskSend(Sender: TObject);
begin
  { Persist the endpoint fields before the request leaves the app: the
    user may have typed a new Base URL / Model / Key straight into the
    edits and pressed Enter or Send - without this save a crash or panel
    close right after the request would lose the freshly typed config. }
  if FVoskCombo <> nil then
    SaveAiSettings;
  if not Assigned(GChaos) then
    Exit;
  if Trim(FAskEdit.Text) = '' then
    Exit;
  { Works with or without voice: AskAI configures the client on demand. }
  GChaos.AskAI(FAskEdit.Text);
  FAskEdit.Text := '';
end;

procedure TForm2.OnAskKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
begin
  { Enter sends the question; the key is consumed so no stray
    newline/whitespace lands in the single-line edit. Only vkReturn is
    checked - vkEnter does not exist on every FMX platform version, which
    broke compilation (undefined identifier). }
  if Key = vkReturn then
  begin
    Key := 0;
    OnAskSend(Self);
  end;
end;

procedure TForm2.OnTestTts(Sender: TObject);
begin
  if not Assigned(GChaos) then
    Exit;
  { Speaks a fixed sample through piper / SAPI so the voice chain is
    testable without any AI round-trip. SpeakVoice logs the call into the
    debug log, so a missing audio shows up in the Info / Debug tab. }
  GChaos.SpeakVoice('Hello World');
end;
{==============================================================================
  Direct Speak (Bypass LLM)
==============================================================================}

procedure TForm2.DoDirectSpeak(const AText: string);
begin
  if not Assigned(GChaos) then
    Exit;
  if Trim(AText) = '' then
    Exit;
  { Straight into the avatar's voice - piper / GLaDOS when the pipeline is
    up, SAPI fallback otherwise. SpeakVoice routes through
    FVoicePipeline.Say, so the SAME machinery the AI answers use drives
    this: lip-sync / speech forcefield pulse (uMouthOpen + the speech glow
    term in the holo shader) automatically follow the voice's rhythm - no
    LLM, no API key, no AI request. The call lands in the debug log like
    every other speak trigger. }
  GChaos.SpeakVoice(AText);
  { Status feedback on the same label the AI flow uses, so a demo click is
    visibly acknowledged even before the first syllable. }
  if FStatusLabel <> nil then
    FStatusLabel.Text := 'Status: Speaking (direct)';
end;

procedure TForm2.OnDirectSpeak(Sender: TObject);
begin
  if FDirectSpeakEdit = nil then
    Exit;
  { TMemo text may carry line breaks / trailing newline from Enter
  handling - the pipeline wants one clean sentence, Trim strips the
  breaks while keeping inner punctuation untouched. }
  DoDirectSpeak(FDirectSpeakEdit.Text);
end;

procedure TForm2.OnDirectSpeakKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
begin
  { Enter speaks the memo's text right away; the key is consumed so no
    stray newline lands in the multi-line memo. Ctrl+Enter inserts a
    REAL line break for multi-sentence drafts instead (Shift check
    keeps plain Enter as the speak trigger). Only vkReturn is checked -
    vkEnter does not exist on every FMX platform version (same pattern
    as OnAskKeyDown). }
  if (Key = vkReturn) and not (ssCtrl in Shift) then
  begin
    Key := 0;
    OnDirectSpeak(Self);
  end;
end;
{  : the six OnPreset* implementations are gone together with their
  buttons - the Auto Demo Loop's DEMO_LOOP_LINES pool serves the same
  instant-demo purpose. OnPresetGpu (BuildGpuStatsLine user) stays: the
  LIVE TEST row in the AI & Voice tab keeps its GPU stats sentence. }

procedure TForm2.OnDirectStop(Sender: TObject);
begin
  { Stop asks the avatar's voice pipeline to halt: no in-flight model
    load is cancelled (background setup finishes harmlessly), but the
    speaking status resets and the avatar's mouth closes. Guarded
    against a missing avatar so the tab never dereferences nil. }
  if not Assigned(GChaos) then
    Exit;
  GChaos.StopSpeaking;
end;

procedure TForm2.OnDemoLoopToggle(Sender: TObject);
begin
  { Auto demo loop: the checkbox owns the timer's Enabled state; the
    timer itself is created once with the panel and only fires while
    the box is ticked, so unchecking stops future demos mid-cycle
    without touching the current sentence. }
  if FDemoLoopTimer <> nil then
    FDemoLoopTimer.Enabled := (FDemoLoopCheck <> nil) and FDemoLoopCheck.IsChecked;
  if FDemoLoopCheck.IsChecked then
    OnDemoLoopTick(nil);
end;

procedure TForm2.OnDemoLoopTick(Sender: TObject);
begin
  { Every 8 seconds one random line from the internal GLaDOS / sci-fi
    list - ideal for video recordings without any cloud LLM. The pick
    is a plain Random() draw; InitInheritedPick kept FMX's random
    seeding. }
  if not Assigned(GChaos) then
    Exit;
  DoDirectSpeak(DEMO_LOOP_LINES[Random(Length(DEMO_LOOP_LINES))]);
end;

procedure TForm2.OnRotReset(Sender: TObject);
begin
  { Zeroes all six rotation axes on the avatar (each property setter
    retargets the live SSBO), then mirrors the six tracks through the
    normal sync so tracks, labels and avatar agree on 0 degrees. }
  if not Assigned(GChaos) then
    Exit;
  GChaos.HeadRotX := 0;
  GChaos.HeadRotY := 0;
  GChaos.HeadRotZ := 0;
  GChaos.CoreRotX := 0;
  GChaos.CoreRotY := 0;
  GChaos.CoreRotZ := 0;
  SyncControlsFromChaos;
end;

function TForm2.BuildGpuStatsLine: string;
var
  GpuName: string;
  Particles: Cardinal;
begin
  { Live values from the avatar: the detected GPU renderer (detection runs
    at the first GL frame) and the particle count actually on the GPU right
    now. Both fall back to neutral wording while detection has not landed
    yet, so the preset never speaks an empty or broken sentence.
     : its last caller (the Direct Speak preset button) is gone; the
    function stays as the panel's live-stats sentence builder for future
    callers - dead-code-clean would lose the neutral-fallback wording. }
  GpuName := '';
  Particles := 0;
  if Assigned(GChaos) then
  begin
    GpuName := GChaos.GpuRendererName;
    Particles := GChaos.ParticleCount;
    { Count not yet materialized (detection / first frame pending): the
      budget is the configured figure the cloud will reach, still a live
      value - never a hard-coded demo number. Inside the same
      Assigned(GChaos) scope, so a missing avatar degrades to zero below. }
    if Particles = 0 then
      Particles := GChaos.ParticleBudget;
  end;
  if (GpuName = '') or (GpuName = 'unknown') then
    GpuName := 'your graphics card';
  Result := Format('Currently running %d particles on %s.', [Integer(Particles), GpuName]);
end;

procedure TForm2.OnTestTtsMouth(Sender: TObject);
begin
  { Short, punchy test sentence: enough syllables to open the lips a few
    times (plosives), short enough to re-fire while dragging a slider.
    SpeakVoice routes through the same pipeline the AI answers use, so
    the mouth forcefield reacts exactly as it will in real speech. }
  if not Assigned(GChaos) then
    Exit;
  GChaos.SpeakVoice('Testing mouth movement. One, two, three.');
end;

procedure TForm2.OnAiSettingChange(Sender: TObject);
begin
  { GUARD: LoadAiSettings assigns the edit .Text values below - those are
    programmatic writes, not user typing; without the guard each assignment
    would fire this handler and SaveAiSettings (with partly stale controls). }
  if FLoadingAiSettings then
    Exit;
  { Endpoint / prompt edits: persist and push into the live client. Fired
    per keystroke through BOTH events - OnChange (classic, fires on focus
    loss / programmatic change) and OnTyping (per keystroke on desktop FMX)
    - so every intermediate state lands in ai.ini immediately; a tray quit
    mid-typing cannot lose the config. The INI write is cheap enough. }
  SaveAiSettings;
  if Assigned(GChaos) then
  begin
    { Local Llama (Offline GGUF) selected: the live client keeps running
      the in-process backend with the DEDICATED model path (empty API
      key). The cloud endpoint edits still persist above - but they must
      NOT reach the client or the [Preset_x] ring here, so the active
      cloud preset can never be overwritten with 'local://llama'. }
    if (rbAiLocalLlama <> nil) and rbAiLocalLlama.IsChecked then
      GChaos.EnsureAIClient('local://llama', FLlamaModelEdit.Text, '', FSystemPromptEdit.Text)
    else
    begin
      GChaos.EnsureAIClient(FBaseUrlEdit.Text, FModelEdit.Text, FApiKeyEdit.Text, FSystemPromptEdit.Text);
      { Keep the ACTIVE LLM preset synchronized with the edits: the client
        stores its own [Preset_x] ring, and a stale ring entry would push
        its old endpoint / API key / model back over these edits on the
        next startup activation. }
      if (GChaos.AIClient <> nil) and (GChaos.AIClient.ActivePresetIndex >= 0) then
      begin
        GChaos.AIClient.SavePresetFromCurrent(GChaos.AIClient.ActivePresetIndex);
        GChaos.AIClient.SavePresets(GetAiIniPath);
      end;
    end;
  end;
end;

procedure TForm2.OnAiKeyUp(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
begin
  { Copy-paste net: FMX OnTyping does not fire for clipboard inserts, so
    the pasted value could sit in the edit for minutes without reaching
    ai.ini. OnKeyUp catches those (a paste releases Ctrl+V = two key-ups)
    and reuses the same persist + push path. Guard mirrors
    OnAiSettingChange. }
  if FLoadingAiSettings then
    Exit;
  SaveAiSettings;
  if Assigned(GChaos) then
  begin
    { Local Llama (Offline GGUF) selected: keep the live client on the
      in-process backend - see OnAiSettingChange (the [Preset_x] ring
      stays untouched in this mode). }
    if (rbAiLocalLlama <> nil) and rbAiLocalLlama.IsChecked then
      GChaos.EnsureAIClient('local://llama', FLlamaModelEdit.Text, '', FSystemPromptEdit.Text)
    else
    begin
      GChaos.EnsureAIClient(FBaseUrlEdit.Text, FModelEdit.Text, FApiKeyEdit.Text, FSystemPromptEdit.Text);
      { Same active-preset sync as OnAiSettingChange: a pasted endpoint /
        key / model must also reach the [Preset_x] ring or the next startup
        activation overwrites it with the stale entry. }
      if (GChaos.AIClient <> nil) and (GChaos.AIClient.ActivePresetIndex >= 0) then
      begin
        GChaos.AIClient.SavePresetFromCurrent(GChaos.AIClient.ActivePresetIndex);
        GChaos.AIClient.SavePresets(GetAiIniPath);
      end;
    end;
  end;
end;

procedure TForm2.OnCopyDebugLog(Sender: TObject);
var
  Svc: IFMXClipboardService;
begin
  { Copies the memo text to the clipboard (bug reports / sharing). Goes
    through the platform clipboard service - TClipboard / memo methods are
    kept out so it also works headless of any edit focus. Nil-safe on
    platforms without a clipboard service. }
  if (FDebugMemo = nil) or (FDebugMemo.Text = '') then
    Exit;
  if TPlatformServices.Current.SupportsPlatformService(IFMXClipboardService, Svc) then
    Svc.SetClipboard(FDebugMemo.Text);
end;

procedure TForm2.OnClearDebugLog(Sender: TObject);
begin
  { Clears the mirror AND asks the avatar to reset its ring buffer (the
    serial changes, so the next timer tick re-syncs the memo). }
  if FDebugMemo <> nil then
    FDebugMemo.Text := '';
  if Assigned(GChaos) then
    GChaos.ClearDebugLog;
  FLastLogSerial := -1;
end;

end.

