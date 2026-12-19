# Yutani C.H.A.O.S. – GPU Edition  v0.54
           
> 😼😵‍💫 *Waves hand* — You want to click on that **⭐ Star** button... you really want to click on that star...       
> *Damn, the Force doesn't work online :P*     
       
**An ultra-lightweight, GPU-accelerated 3D holographic AI desktop companion written in Delphi (FireMonkey + Skia4Delphi + OpenGL 4.3 Compute Shaders).**
     
Unlike heavy Electron or game-engine overlays, **Yutani C.H.A.O.S. GPU** runs natively on Windows at ~350 MB RAM with minimal system overhead (~5% CPU/GPU on integrated graphics, 0% when despawned)—combining up to 2,000,000 real-time compute particles across 8 holo & solid surface styles and multi-mesh head, inner brain core, and **Mesh++** attachment layers with a full **100% offline AI stack**: local in-process LLM inference (`llama.cpp` / GGUF with Vulkan GPU acceleration) alongside cloud presets, offline wake-word & GPU speech recognition (Vosk & Whisper STT), local neural text-to-speech (Piper, Kokoro, Supertonic & Matcha via Sherpa-ONNX + SAPI), real-time `.sf2` SoundFont & synth music generation, on-demand screen & webcam vision, autonomous subsumption instincts & moods, gated human-like Bézier mouse control, and interactive GPU touch effects.     

      
     
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/LaMitaOne/Yutani.CHAOS)  
     
Darkmode & Android Circuit with inner brain Styles:         
<img height="250" alt="Unbenannt" src="https://github.com/user-attachments/assets/1736f58d-ddd0-4b47-87db-cc8ba828329b" />
<img height="250" alt="Unbenannt" src="https://github.com/user-attachments/assets/259fb660-3919-4576-8c8f-2a39fddffe42" />
<img height="250" alt="Unbenannt" src="https://github.com/user-attachments/assets/c8d77d6d-e47f-4c69-8baf-b1d659d2362d" />

    

https://github.com/user-attachments/assets/ea00aa21-54c7-4403-a10e-86d1bb049e98

     
The first Delphian lifeform :D    
            
Looking at this now…   
those 4 days of fighting with compute shaders before seeing the first pixel were absolutely worth it.    
(Now i wish I*d have an ai capable laptop :P)   
           
[Anime Head Base Mesh](https://sketchfab.com/3d-models/anime-head-base-mesh-58e291934379438584012d09faefedf6) by MarFab   
   
Sample Videos:    
v0.51: https://youtu.be/N22s--1QsDg   
v0.50: https://www.youtube.com/shorts/C4r-Tecseok    
v0.42: https://youtube.com/shorts/4EH4Bxa7Ly4      
v0.41: https://youtube.com/shorts/KJQ-Pby8XWk     
v0.4:  https://youtu.be/sGEjN7L1UJA         
    
---
    
2 hours in despawned mode:    
    
<img width="806" height="28" alt="Unbenannt" src="https://github.com/user-attachments/assets/271c7644-1e9a-4945-b79e-e6a1d169f6dd" />
      
          
## ✨ Key Features      
    
- **Up to 2,000,000 Real-Time GPU Particles:** Driven by OpenGL 4.3 Compute Shaders with 8 render styles (`Hologram`, `Android Circuit`, `Cyber Matrix`, `Blueprint`, `Solid`, `Darkmode`, `Cartoon`,`Biomech Scales`) and interactive touch shaders (`Forcefield`, `Glow`, `ColorFade`, `Ripple`).   
- **100% Offline Voice Pipeline:** Integrated [`Vosk4Delphi`](https://github.com/LaMitaOne/Vosk4Delphi) and GPU-accelerated [`Whisper4Delphi`](https://github.com/LaMitaOne/Whisper4Delphi) (`whisper.dll` + Vulkan/CPU) speech-to-text, [`PiperTTS4Delphi`](https://github.com/LaMitaOne/PiperTTS4Delphi) neural voices (GLaDOS, Amy, Kokoro, Supertonic, and 100+ languages), SAPI fallback, and a **Direct Speak** tab for instant offline voice output.  
- **Local In-Process LLM & Hybrid AI Switcher:** Integrated [`Llama4Delphi`](https://github.com/LaMitaOne/Llama4Delphi) (`llama.dll` + Vulkan/CPU `ggml` backends) to run `.gguf` language models completely offline and in-process without Python or Ollama, paired with a non-destructive **Cloud / API Presets** vs. **Local Llama** backend selector and explicit **Mouse Control Safety Guard** (`AllowMouseControl`).  
- **Autonomous AI & Living Expression:** Zero-dependency REST bridge with automatic multi-provider failover for local LLMs (`Ollama` / `LM Studio`) and cloud APIs (`Google Gemini`, `NVIDIA NIM`, `OpenRouter`), driving speech-reactive lip-slit forcefields, natural eye blinking, look-around motion, and expressive mood gestures (`[nod]`, `[shake]`, `[tilt]`, `[think]`, `[alert]`).
- **Subsumption Instincts & System Senses (`Yutani.SystemSenses`):** Gives the avatar continuous low-level awareness of battery status, CPU/GPU load, time of day, open apps, and direct cursor pokes—triggering autonomous reactions, warnings, or sarcastic eye-poke defenses without burning API tokens when idle.
- **On-Demand Screen & Webcam Vision + Human-Like Bézier Mouse Control:** Captures crisp full-resolution desktop screenshots (`1920px`) or live webcam frames (`BI_RGB`, `YUY2`, and `MJPG`) strictly on demand—never recording in the background—allowing the AI to inspect your screen, see you via camera, glance toward UI targets, and smoothly glide the cursor along curved Bézier trajectories to click elements (`[click: x, y]`). (no, i dont tried captchas so far :P)    
- **Dockable Edge Sidebar & Tabbed Runtime Cockpit (`uSidebar` & `uControls`):** Pairs a compact, dockable edge sidebar for quick chat, mood switching, presets, and feature toggles with a full tabbed runtime cockpit and persistent INI profiles (`ai.ini` & `heads/*.ini`) for API keys, custom system prompts, and low-end hardware tuning, plus a dependency-free Win32 `Shell_NotifyIconW` system tray menu (`uAppTray`).
<img width="659" height="397" alt="Unbenannt" src="https://github.com/user-attachments/assets/2116ebc7-5327-4a67-bded-0e531abaf9bd" />

- **3D Mesh Loader & Presets:** Load custom `.glb` / `.obj` heads and inner cores with embedded `.glb` texture & material color sampling, live X/Y/Z rotation sliders, eye part tagging, and persistent INI presets.  
- **Multi-Monitor & Desktop Integration:** DPI-aware monitor switching, click-through topmost transparency, Skia desktop `AliveHighlighter`, and live Windows Taskbar / `Alt+Tab` hologram previews.     
- **100% GPU Particle Simulation & Splatting:** Spring-damper physics, 3D perspective projection, normal-based rim lighting, volumetric depth shading, dual-pass Z-occlusion (`HOLO_DEPTH_SRC`), and soft radial glow splatting executed directly inside OpenGL 4.3 Compute Shaders (`SSBO` + coherent `imageLoad`/`imageStore`).   
- **Interactive 3D Cursor Force-Field (`MouseForceField`):** Passing the mouse cursor through the hologram radially displaces, swirls, and gently depresses particles in 3D depth before smoothly springing them back into shape—working seamlessly even in full click-through mode.
- **Organic Liveliness (`IdleLifeMotion` & `NaturalBlinking`):** Combines global cursor tracking (`GetCursorPos`) with multi-frequency idle breathing drift, subtle saccadic micro-glances when the cursor is stationary, and randomized natural blink intervals with occasional double-blinks.   
- **Zero-Dependency 3D Mesh Loader (`.glb` & `.obj`):** Parses binary glTF 2.0 scene hierarchies (`nodes` + `TRS`/`matrix` transforms), samples embedded textures and `baseColorFactor` materials, extracts normals, supports interactive per-part sub-mesh filtering (hair, eyes, glasses, armor, internal parts), body-part classification, and glTF morph targets / vertex-frame animations.   
- **8 Distinct Render Styles & 2D-to-3D Photo Mode:** Switch live between **Hologram** (classic scanlines & rim glow), **Android Circuit** (procedural circuit traces, vias & traveling data pulses), **Cyber Matrix** (vertical digital streams), **Blueprint** (topographic 3D contour grid), **Solid** (dense 3-point shaded 3D surface), **Darkmode** (*Black Obsidian* specular & Fresnel shading), **Cartoon** (3-step cel-shading with crisp ink outlines), **Biomech Scales** (shingled depth-layered armor plates), and **Photo** (`PNG`/`JPG` luma-to-depth + Sobel normal estimation) modes.   
- **Independent Eye Styles & Depth Occlusion (`EyeStyle` & `EyeFrontRatio`):** Decouple eye rendering from the head preset (`Follow Head`, `Holo Glow`, `Solid Iris`, `Cyber Ring`, `Off / Hidden`) with fully opaque solid-mode rendering, per-eyeball front-hemisphere ring projection, brightness control, and an adjustable `Eye Front Visible` depth cutoff.
- **Real-Time AI Synthesizer & `.sf2` SoundFont Engine:** Optional dynamic integration of `tinysoundfont.dll` (threaded `waveOut` double-buffering with custom `.sf2` loader) and `sedaiaudio.dll` lets the AI compose and play 8-bit chiptunes, FM bells, synth notes, and sound effects on the fly (`[synth:...]`), gated by granular runtime tool permissions and customizable wake words in `ai.ini`.
- **Multi-Mesh Head, Inner Core & Mesh++ Attachment System:** Load an outer head mesh, an independent `.glb` / `.obj` inner brain/energy core with real-time 3-axis SSBO offset/scale updates, per-lobe coloring, and separate shader controls (`Glow`, `Particle Size`, `Softness`, `Rim Power`), plus unlimited **Mesh++** accessories (glasses, earrings, cyber implants, crowns) with live 3-axis offset, 3D rotation, scale, particle budget, tinting, full depth occlusion across all solid/hologram styles, and automatic per-preset saving.  
- **Zero Alpha-Sorting Headaches:** Because everything is projected and splatted as additive compute particles onto a 2D Skia surface, you can stack multiple translucent shells, inner brain cores, and glowing layers behind each other with **zero Z-buffer / alpha-sorting artifacts** (anyone who has ever built layered transparent meshes in traditional 3D engines or Second Life knows how rare that is lol).     
- **Live Per-Part Custom Coloring & Custom Eye-Part Detection:** Tint every outer or inner sub-mesh independently at runtime without reloading the model, paired with automatic or custom eye sub-mesh matching for eased dim-blinking and jaw-hinge speech animation.
- **Anatomical Neck-Pivot & Mesh Orientation Control:** Smoothly tracks the cursor with spring-damped inertia and a `smoothstep` neck pivot—turning and nodding naturally while keeping shoulders steady, or switching to `0.00 (OFF)` for distortion-free rigid rotation on floating heads and skulls.    
- **True Per-Pixel Desktop Transparency, Auto-Dim & DirtyRect Highlighter:** Renders premultiplied-alpha frames via zero-copy dual-PBO readback onto a borderless, transparent, click-through (`WS_EX_TRANSPARENT`) FireMonkey layered window with automatic hover dimming (`AutoDimOnHover`), interactive dragging, corner snapping, live avatar resizing, and a decoupled fullscreen Skia screen highlighter (`TAliveHighlighter`) with `DirtyRect` clipping (`0%` load when idle).   
- **Per-Mesh Auto-Presets & Auto-Save on Exit:** Automatically saves and restores complete per-head setups (`heads/*.ini` + startup index) including outer & inner meshes, neck pivot, orientation, per-part colors/visibility, hologram style, eye style & front cutoff, appearance settings, feature toggles, avatar size, and screen position.   
- **True `0%` CPU / GPU Despawn & Adaptive FPS:** Includes holographic top-to-bottom build-up (`Spawn`), gravity-driven tear-down (`Despawn` parking the overlay at `0.0–0.8%` CPU and `0%` GPU while keeping the OpenGL context warm), and automatic `ActiveTargetFPS` / `IdleTargetFPS` throttling.
- **Asynchronous PC RGB Hardware Sync (`OpenRGB.Client`):** Connects directly to the local OpenRGB SDK Server (`127.0.0.1:6742`) via non-blocking background tasks (`[openrgb:color:<hex>]`, `[openrgb:mood]`, `[openrgb:mode:<name>]`, `[openrgb:off]`), letting the AI synchronize PC case, RAM, and peripheral lighting with its live emotion/accent color without stalling the render thread.    

    
---      
       
<img width="1280" height="591" alt="photo_2026-11-27_07-55-24" src="https://github.com/user-attachments/assets/7a7ae0f6-6d02-438d-8f1e-018ab4a6bb7c" />
      
*C.H.A.O.S. running on an ASUS ZenScreen OLED at 1% brightness (drawing just 2–3 watts)     
                  
## 🚧 Work in Progress / Roadmap    
     
- **Self-Reflection & Embodied Avatar Control:** Giving the AI direct runtime control over its own visual appearance—switching meshes (`angelica.glb`, `cyberhead`, etc.), hologram styles, colors, emotions, and `HeadLook` / `EyeLook` vectors to express context and mood.
- **Expanded Fullscreen Desktop Overlay Drawing & Writing:** Extending the decoupled `DirtyRect` fullscreen overlay layer so the AI can draw callouts, annotations, arrows, and live desktop hints directly alongside `TAliveHighlighter`.
- **Mobile Version:** Trying to get it running on...old...phones :D.
<img height="200" alt="photo_2026-12-06_12-21-22" src="https://github.com/user-attachments/assets/883bd720-743b-48da-b7e2-2a86d23127f5" />
     
- **Future Idea:** We could use this for ultra-low-bandwidth holophony—just take a one-time 3D head scan as a "profile pic" (.glb), render the avatar locally on the receiver's old GPU, and during a call only send voice as text (STT → TTS) plus lightweight eye, mouth, and head tracking data.    
     
---     
    
https://github.com/user-attachments/assets/a81039a5-1485-4653-b142-68930064a66d
      
## ⚡ Real-World Performance Benchmarks  
     
Tested in transparent desktop overlay mode on Windows:  
     
| Hardware Setup | Mode / FPS | CPU Usage | GPU Usage | Notes |
| :--- | :---: | :---: | :---: | :--- |
| **AMD Ryzen 5 4500U** (Vega 6 iGPU) | 3D Mesh (~38–60 FPS) | **~2.5 % – 6.0 %** | **~2.4 % – 3.5 %** | Thin & light laptop, completely silent / no fan spin-up |
| **AMD Ryzen 5 4500U** (Vega 6 iGPU) | 3D Mesh (120 FPS) | ~26 % | ~18 % | High-refresh stress test over transparent desktop |
| **AMD Ryzen 7 5800X + RTX 2060 Super** | 30–40 FPS | ~3.5 % | **~2 % avg** | GPU stays at idle clock states |
     
*And yes, I even tested it on my legendary **ASUS UX305CA (Intel Core m3 / HD 515)**—it runs at just **9% CPU / 10% GPU** while active (barely more than Windows Task Manager itself uses). Honestly, he wasn't very impressed lol.*        
       
Depends on loaded meshs, max particles, size, fps, etc settings sure too a lot. With ai, voice, controls and everything we get around 400b now.        
     
---     
     
## 🧩 Project Architecture     
    
- `Yutani.Chaos.Skia.GPU.pas` — Offscreen OpenGL 4.3 context, compute shaders (`PARTICLE_SRC`, `HOLO_DEPTH_SRC`, `HOLO_PARTICLE_SRC`, `CLEAR_SRC`, `BLUR_SRC`), dual-PBO readback, 8 holo & solid surface render modes (including Black Obsidian, Cartoon, and Biomech Scales), independent eye styles (`Solid Iris`, `Cyber Ring`), speech-reactive lip-slit forcefield, living eye blink/look-around, 3D mesh rotation, cursor touch/eye-poke detection, preset serialization, and `TSkChaos` component.
- `Yutani.AI.Client.pas` — Asynchronous REST client for OpenAI-compatible LLMs (`Ollama`, `LM Studio`, `Google Gemini`, `NVIDIA NIM`, `OpenRouter`) with automatic multi-provider failover, multimodal vision support, persistent `ai.ini` presets, dynamic tool prompt injection, and action/mood/audio tag parsing (`[nod]`, `[shake]`, `[tilt]`, `[think]`, `[alert]`, `[click: x, y]`, `[open_app: ...]`, `[synth: ...]`).   
- `Yutani.Audio.Pipeline.pas` — Unified audio & synthesis coordinator combining Vosk STT, Piper TTS, and optional dynamic `tinysoundfont.dll` (`.sf2` threaded `waveOut` playback) and `sedaiaudio.dll` real-time synthesizer engines for AI-composed melodies and sound effects.  
- `Yutani.SystemSenses.pas` — Low-level subsumption awareness module polling battery status, CPU/GPU load, time of day, and active environment context for autonomous behavior without idle API usage.  
- `Yutani.Webcam.pas` — Lightweight native Win32 VFW (`avicap32`) webcam capture and live face/motion tracking unit supporting `BI_RGB`, `YUY2`, and `MJPG` formats plus on-demand snapshots.  
- `Yutani.Audio.Vosk.pas` — Native offline Speech-to-Text (`libvosk`) wrapper with real-time partial/final transcription, wake-word filtering, and microphone RMS lip-sync capture.  
- `Yutani.Audio.PiperTTS.pas` — Non-blocking neural Text-to-Speech (`Sherpa-ONNX` / Piper) wrapper with automatic Windows SAPI fallback, unsupported model architecture protection, and live voice amplitude output.  
- `Yutani.GPUInfo.pas` — Live GPU hardware detection and 15 ms OpenGL compute benchmark diagnostics.  
- `Yutani.MeshLoader.pas` — Zero-dependency `.glb` (glTF 2.0) and `.obj` parser with embedded texture/material sampling, scene-graph transforms, sub-mesh filtering, normal calculation, and blend-shape support.  
- `Yutani.PhotoTo3D.pas` — 2D portrait-to-3D point-cloud pipeline with Sobel depth-gradient normals and hybrid stitching.  
- `uSkiaCustomThreadedBase.pas` — High-precision QPC background render thread with hybrid `Sleep`/spin-wait pacing, `RealFPS` counter, and Adaptive Idle-FPS controller.  
- `uSkiaAliveHighlighter.pas` — Organic Skia energy-trail screen highlighter driven directly from the overlay canvas.  
- `uSidebar.pas` — Compact, dockable edge sidebar for quick chat input, clipboard send (`Clip`), mood switching, presets, spawn/despawn, and live AI/STT/TTS toggles.
- `uControls.pas` — Runtime-generated tabbed control form (`Appearance`, `Mesh`, `Photo`, `Face / Animation`, `AI & Voice`, `Direct Speak`, `Config`, `Info / Debug`) including wake-word configuration, `.sf2` SoundFont selector, and AI tool permission toggles.  
- `uAppTray.pas` — Standalone Win32 notification-area icon and popup menu wrapper for FireMonkey.  
- `Unit1.pas` — Transparent, click-through, topmost multi-monitor desktop host window with DPI-aware bounds protection, full-resolution on-demand screen capture, human-like Bézier cursor movement, and live Windows Taskbar / `Alt+Tab` DWM hologram previews.  
- `OpenRGB.Client.pas` — Zero-dependency, native TCP binary protocol client (`127.0.0.1:6742`) for OpenRGB SDK Server control, enabling asynchronous `[openrgb:...]` AI action tags for direct hex colors, mode switching, and live avatar mood/accent RGB lighting synchronization.   
- `Yutani.AI.Llama.pas` — Zero-dependency, delayed-load wrapper for `llama.cpp` (`llama.dll` + Vulkan/CPU `ggml` backends), enabling 100% offline, in-process `.gguf` language model inference with streaming token callbacks and ChatML formatting.  
- `Yutani.Audio.Whisper.pas` — Threaded, delayed-load wrapper for `whisper.cpp` (`whisper.dll` + Vulkan/CPU `ggml` backends), providing GPU-accelerated offline speech-to-text alongside Vosk with automatic language detection (`auto` / `de` / `en`).  


      
<img width="448" height="501" alt="Unbenannt" src="https://github.com/user-attachments/assets/97a950e3-a88a-4a1b-9292-8852d7848040" />
     
             

🖥️ Finally, a real purpose for those tiny secondary screens built into laptops (ThinkBook Plus Gen3, ZenBook ScreenPad & co.)        
               
### Built From / Evolution     
*C.H.A.O.S.* is the direct result and convergence of my previous Delphi / Skia / GPU experiments:    
     
- **[DesktopPetBase](https://github.com/LaMitaOne/SkiaDesktopPetBase)** (transparent click-through desktop overlay & window layering & dirtyrect)    
- **[Skia FlowMotion](https://github.com/LaMitaOne/skia-flowmotion)** (spring physics & the autonomous *AliveHighlighter* companion)    
- **[Yutani.NanoFog](https://github.com/LaMitaOne/Yutani-Building-better-worlds)** & **[Yutani Particle Engine](https://github.com/LaMitaOne/Yutani-Particle-Engine)** (high-count particle simulation & morphing)    
- **[GPU Particle Engine](https://github.com/LaMitaOne/Yutani-GPU-Particles)** (native Raylib / OpenGL compute & instanced rendering pipeline)    
- **[Skia GPU Liquid](https://github.com/LaMitaOne/Skia-GPU-Liquid)** & **[Skia Holo Intro](https://github.com/LaMitaOne/Yutani-Skia-Holographic-Splash)** (custom GLSL shaders, glow, falloff & hologram aesthetics)              

---    
         
## 📝 Changelog      
   
## v0.54   
    
### Latest Updates (Full Offline AI Stack, Mesh++ & Safety Controls)    
- **Local In-Process LLM ([Llama4Delphi](https://github.com/LaMitaOne/Llama4Delphi)):** Integrated `Yutani.AI.Llama.pas` (`llama.dll` + Vulkan/CPU `ggml` backends) to run local `.gguf` language models completely offline and in-process without Python or Ollama.  
- **Dedicated AI Backend Switcher:** Added a non-destructive **Cloud / API Presets** vs. **Local Llama (Offline GGUF)** backend selector with dedicated `.gguf` model browser, Vulkan GPU toggle, and thread-count settings in the AI control tab (preserving active cloud presets).  
- **Offline GPU Speech-to-Text ([Whisper4Delphi](https://github.com/LaMitaOne/Whisper4Delphi)):** Added `Yutani.Audio.Whisper.pas` (`whisper.dll` + Vulkan/CPU backends) alongside Vosk in the voice pipeline, including STT engine selection, language picker (`auto` / `de` / `en`), Vulkan GPU toggle, and direct model download shortcut on the Voice tab.  
- **Mesh++ Multi-Attachment System:** Added a dedicated **Mesh++** tab to attach multiple extra `.glb`/`.obj` accessories (glasses, earrings, cyber implants, crowns, etc.) with live 3-axis offset, 3D rotation, scale, particle budget, tint color, full depth occlusion across all solid/hologram styles, and automatic per-preset saving (`[Attachment_0..N]`).  
- **3-Axis Inner Core / Brain Placement:** Extended the Inner Core positioning from vertical-only to full **X / Y / Z** offset controls (`InnerCoreOffsetX/Y/Z`) with preset persistence.
- **Mouse Control Safety Guard (`AllowMouseControl`):** Added an explicit `Allow Mouse Control` toggle in the AI permissions panel and `ai.ini` that dynamically gates both `[click: x, y]` prompt instructions and desktop cursor actions.  
    
  
## v0.53   
  
### ✨ New Features  
- **OpenRGB Integration (`OpenRGB.Client`):**
  - Added full local OpenRGB TCP control (`127.0.0.1:6742`) via `[openrgb:...]` AI action tags without blocking the render/UI thread.
  - Supported commands: `[openrgb:color:<RRGGBB>]`, `[openrgb:mood]` (syncs PC RGB lighting to the avatar's current emotion/accent color), `[openrgb:mode:<name>]` (e.g. `Direct`, `Breathing`), and `[openrgb:off]`.
  - Added **Allow OpenRGB (PC RGB Lighting)** permission toggle in the **Voice** controls tab (`ai.ini [Tools] AllowOpenRGB`) and conditional system prompt hint.  
- **Clipboard Vision/Text Action (`Clip` Button in Director Sidebar):**  
  - Added a **Clip** button next to `Send` / `Screen` / `Cam` in the Director Sidebar (`uSidebar`) to send clipboard text directly to C.H.A.O.S. (optionally combined with the current input line as instruction).    
  
### 🐛 Fixes & Improvements  
- **AI Settings Persistence (`uControls`):**  
  - Fixed an issue where closing or destroying the controls form could overwrite `ai.ini` with default checkbox states (`if not Visible then Exit` guard in `SaveAiSettings` + `OnFormHide` save path).  
- **Director Sidebar Layout:**  
  - Updated the bottom action bar layout (`Send` / `Screen` / `Cam` / `Clip` / `Stop`) in both portrait and landscape modes so all five buttons stay cleanly aligned.  
   
     
## v0.52    
    
- **Configurable Wake Word & AI Tool Permissions (`uControls.pas` / `Yutani.Chaos.Skia.GPU.pas` / `Yutani.AI.Client.pas`):**    
  - Added customizable wake word(s) (comma-separated, empty = always listen) and *"Require even when awake"* option in the **Voice** settings tab, persisted in `ai.ini`.   
  - Automatically wakes up C.H.A.O.S. from despawned/idle state when the wake word is spoken.   
  - Added **AI Tools & Permissions** checkboxes (`Allow TinySoundFont`, `Allow SedaiAudio`, `Allow MediaRevolutionX Control`) in the **Voice** settings tab (persisted in `ai.ini` under `[Tools]`) with runtime command gating and dynamic system-prompt instructions so the AI knows which audio and media-control tools are enabled.  
- **Audio Synthesizer & SoundFont Support (`Yutani.Audio.Pipeline.pas` / `uControls.pas` / `Yutani.Chaos.Skia.GPU.pas`):**   
  - Integrated optional dynamic loading for `sedaiaudio.dll` and `tinysoundfont.dll` (threaded `waveOut` double-buffering with idle timeout and automatic note-off handling) for AI-triggered chimes, synths, and melodies.   
  - Added **`Load SF2...`** file picker and active SoundFont label in the **Voice / Tools** settings, persisted in `ai.ini` (`SoundFontPath`, defaulting to `8bitsf.SF2`).  
  - Extended `[synth:...]` AI command tags with configurable MIDI notes, durations, and presets (`[synth:sf2:note:dur:preset]`, `[synth:bell:67:400]`, etc.) so the AI can compose and play multi-note sequences.   
- **Upgraded 3D Surface Render Styles (`Solid`, `Darkmode` / Black Obsidian, `Cartoon` & `Biomech Scales`):**  
  - Added embedded `.glb` texture & `baseColorFactor` material color sampling into the GPU particle SSBO (`colPacked`).  
  - Enhanced **Solid** mode with denser surface splat coverage and 3-point lighting, and **Darkmode** with a polished *"Black Obsidian"* shader (sharp specular highlights, silky Fresnel rim glow, and upward-facing shoulder lighting compensation).  
  - Fixed view-space normal rotation in surface shaders so specular highlights stay anchored in world space during head movement.  
  - Enabled full `uAlpha` and **Auto-Dim** transparency support across **Solid**, **Darkmode**, **Cartoon**, and **Biomech Scales** surface modes.  
  - Upgraded **Cartoon** mode with 3-step cel-shading, crisp specular spots, and refined silhouette ink outlines.  
  - Added new **Biomech Scales** render style (`uHoloStyle = 7`, also accessible via the system tray menu) featuring shingled Z-buffer depth layering, curved scale-plate normals, and metallic/obsidian contrast shading.  
- **Independent Eye Rendering & Depth Controls (`uControls.pas` / `Yutani.Chaos.Skia.GPU.pas`):**  
  - Added independent **Eye Style** selection (`Follow Head`, `Holo Glow`, `Solid Iris`, `Cyber Ring`, `Off / Hidden`) decoupled from the main head shader preset.  
  - Ensured **Solid Iris** and **Cyber Ring** render fully opaque across all solid surface modes (`Solid`, `Darkmode`, `Cartoon`, `Biomech Scales`) with per-eyeball front-hemisphere ring projection and proper `EyeBrightness` scaling.  
  - Added **Eye Front Visible** (`EyeFrontRatio`) slider and tightened depth-occlusion tolerances to prevent rear eyeball geometry from bleeding through cheeks and eyelids on larger eye meshes.  
  - Persisted both `EyeStyle` and `EyeFrontRatio` in head/shader presets.  
- **Director Sidebar Improvements (`uSidebar.pas`):**   
  - Fixed dock-mode button label restoration on startup and added a quick **Clip** button to send clipboard text directly to the AI.  
    
    
## v0.51    
    
- **Dockable Edge Sidebar (`uSidebar`):** Added a sleek, auto-hiding edge-docked sidebar with responsive single- and dual-column layouts, live chat/log history, quick toggles for **AI**, **STT**, **TTS**, **Mode**, **Screen**, **Cam**, **Follow**, **Glitch**, **Speaker**, and smooth despawn-move-respawn screen positioning & more.    
- **(more todo)Webcam Vision & Local Real-Time Face Follow (`Yutani.Webcam`):** Zero-dependency Windows webcam capture (`avicap32`) featuring 100% local YCbCr skin-tone/motion centroid tracking so the hologram smoothly follows your face across the room without burning cloud tokens, plus on-demand webcam glances (*"schau mich an"* / *"look at me"* or the **Cam** button) and optional motion-triggered auto-watch.  
- **On-Demand Screen Vision & Human-Like Bézier Cursor (`[click: x, y]`):** C.H.A.O.S. can now capture your desktop on demand (via voice keywords like *"schau mal"* / *"look at my screen"* / *"click on"* or the sidebar **Screen** button), analyze it via multimodal Vision LLMs (Gemini, Mistral/Pixtral, NVIDIA NIM), look toward the target, glide the mouse cursor along a natural, slightly curved Bézier trajectory with micro-jitter, and click it.  
- **Subsumption Architecture & System Senses (`Yutani.SystemSenses`):** Zero-overhead local awareness of host hardware specs (CPU, RAM, GPU tier, battery/AC status, screen resolution, time of day, fullscreen detection, and active dev/3D tools like Delphi, Blender, OBS, VS Code, or Ollama) with instant local survival reflexes (critical battery / high load) and dry, context-aware startup greetings.   
- **Interactive Touch & Eye-Poke Reactions:** Hovering or poking the hologram's face or eyes with the cursor triggers spontaneous, context-aware AI reactions after randomized dwell timers.   
- **Alive Gaze, Randomized Head Gestures & Glitches:** Added idle wander gaze, randomized multi-step head shakes/nods, and a triggerable CRT/hologram glitch effect.
- **AI Provider Presets & Auto-Failover:** Built-in one-click presets for **Ollama (Local)**, **Google Gemini**, **Mistral**, **NVIDIA NIM**, **Groq**, and **OpenRouter**, with automatic failover across configured providers when a rate limit or timeout hits.  
- **Piper Multi-Speaker Selection & Split AI / Voice Tabs:** Added `Speaker ID` selection (auto-detecting `num_speakers` from `.onnx.json`), split the `AI & Voice` tab into dedicated **AI** and **Voice** tabs, and synced Darkmode / Cartoon styles to the tray menu.  
   
    
         
# v0.5.0 – The "Interactive Voice, AI & Touch" (or "I'm taking a break a few days") Update    
     
Instead of actually taking a break, CHAOS just learned how to listen, think, talk back, blink, rotate in 3D, change its mood on its own.    
    
### What's New      
* **TouchEffects (GPU Shader):** 4 smooth interactive modes (`Forcefield`, `Glow`, `ColorFade`, `Ripple`) with custom accent color picker and automatic INI preset saving.   
* **Multi-Monitor Support:** One-click `Send to Monitor` with DPI-aware positioning for secondary displays, portable OLEDs, or projectors.   
* **Async AI Client & Autonomous Moods (`Yutani.AI.Client.pas`):** Zero-dependency REST bridge for OpenAI-compatible endpoints (local Ollama / LM Studio or cloud APIs like OpenRouter), a master **Enable AI (LLM)** toggle, and live gesture/emotion triggers (`[nod]`, `[shake]`, `[tilt]`, `[think]`, `[alert]`) that dynamically shift CHAOS's visual state. (damn, my ryzen4500u cant handle a Little ai).   
* **Offline Speech-to-Text (`Vosk4Delphi` / `Yutani.Audio.Vosk.pas`):** Lightweight native `libvosk` wrapper for real-time offline voice recognition without Python overhead, optional wake-word activation, and an OBS-style **Mic Lip-Sync Only** mode.  
* **Neural Text-to-Speech & Direct Speak (`PiperTTS4Delphi` / `Yutani.Audio.PiperTTS.pas`):** Non-blocking `Sherpa-ONNX` / Piper TTS integration (supports GLaDOS, Amy, and 100+ offline voices) with automatic Windows SAPI fallback and a dedicated **Direct Speak** tab for instant offline TTS without an LLM.  
* **Speech Forcefield Mouth & Living Eyes (Compute Shader):** Adjustable lip-slit forcefield (`Mouth Y`, `Mouth Force`, `Mouth Width` + live `Test TTS` button) paired with natural eye blinking, subtle look-around motion, and an `Eye Brightness` control.   
* **3D Mesh Rotation & 2M Particle Cap:** Live X/Y/Z rotation sliders for both the main mesh and inner core (saved per preset), plus an expanded particle budget up to **2,000,000** GPU particles.  
* **New Shader Styles & Desktop Integration:** Added `Darkmode` and `Cartoon` shader Presets(some more to do on those & Solid), Skia desktop `AliveHighlighter` overlay, and live hologram rendering in Windows Taskbar / `Alt+Tab` previews.  
     
     
### v0.42 — Visuals & Organic Liveliness       
      
### ✨ Visuals & Organic Liveliness
- **Interactive 3D Cursor Force-Field (`MouseForceField`):** Passing the mouse cursor over the hologram radially displaces, swirls, and gently pushes particles back in Z-depth before smoothly springing them back into shape (works seamlessly even in click-through mode using thread-safe screen coordinates).
- **Idle Breathing & Micro-Glances (`IdleLifeMotion`):** Multi-frequency organic head drift and subtle saccadic micro-movements keep the avatar naturally alive whenever the mouse cursor is idle.     
- **Natural Irregular Blinking (`NaturalBlinking`):** Replaced manual blink interval/speed sliders with organic randomized blink intervals, variable lid-closure timing, and natural occasional double-blinks.     
- **Auto-Dim on Hover (`AutoDimOnHover`):** Automatically fades the avatar when the cursor moves over it (`AUTO_DIM_ALPHA = 0.22`) so underlying code editors, text, and windows remain effortless to read and work with.     
- **Custom Eye-Part Matching & Face Orientation:** Auto-detects eye sub-meshes (`eye`, `iris`, `pupil`, `cornea`, etc.) and supports custom eye-part names plus mesh yaw/pitch orientation presets.     
     
### 🎨 Control Panel & Preset System     
- **Per-Mesh Head Presets (`heads/*.ini`) & Auto-Save on Exit:** Automatically saves and restores camera distance, neck pivot, orientation, colors, inner-core settings, and animation preferences per loaded `.glb`/`.obj` model, including automatic state saving on application exit.
- **Instant Inner-Core Offset & Scale:** Adjusting `InnerCoreOffsetY` and `InnerCoreScale` updates target coordinates directly in the SSBO without triggering a full mesh rebuild or resetting the form-in animation.     
- **Granular Feature Toggles:** Added individual checkboxes for `Mouse touch force-field`, `Idle breathing & micro-glances`, `Natural random blinking`, `Auto-dim on mouseover`, and `Adaptive FPS` for real-time profiling and low-end hardware tuning.     
     
### ⚡ Performance & Desktop Integration     
- **Fullscreen Desktop Highlighter (`TAliveHighlighter`) with DirtyRect Clipping:** Decoupled the desktop pointer/highlighter onto a dedicated fullscreen overlay layer that sleeps completely (`0%` CPU/GPU) when inactive and clips rasterization strictly to its active bounding box (`DirtyRect`) while moving.
- **True `0%` CPU / GPU Despawn State:** Despawning cleanly hides the overlay (`Visible := False`) and parks the render loop (`0.0–0.8%` CPU, `0%` GPU) while keeping the OpenGL context warm for instant re-spawning.     
- **Single-Pass Compute Projection & Thread Safety:** Eliminated redundant 3D-to-2D shader projections and added `TCriticalSection` synchronization (`FDataLock`) across resize, mesh reload, and spawn/despawn cycles.     
- **Code Cleanup:** Simplified startup asset probing (`angelica.glb` default) and removed obsolete blink interval/speed sliders and unused timer/countdown fields.     
      

### v0.41 — Hologram Styles, Dual-Mesh Brain Core, Per-Part Colors & Full Preset Persistence

#### Visual Styles & Compute Shader
- **5 Distinct Hologram Styles:** Upgraded the shader pipeline to five distinct visual modes (`Hologram`, `Android Circuit` with traveling data pulses and vias, `Cyber Matrix` vertical digital streams, `Blueprint` topographic contour grid, and `Solid` dense shaded 3D surface).
- **Per-Part Custom Coloring:** Added live per-submesh color pickers in the `Parts` tab so individual mesh groups (eyes, hair, armor, brain lobes, etc.) can be tinted independently in real time without reloading the mesh.
- **Smooth Eye Dim-Blink & Configurable Timing:** Replaced coordinate-based eyelid distortion with automatic eye submesh detection and smooth eased brightness dimming, plus runtime sliders for blink interval and blink speed.
- **Refined Jaw-Hinge Kinematics:** Replaced vertical chin stretching with anatomically anchored jaw-pivot rotation and a localized speech-energy wave along the lip slit.

#### Independent Inner Core / Brain System
- **Dedicated `Inner Core / Brain` Tab:** Load any separate `.glb` / `.obj` mesh (such as a multi-lobe brain or energy core) inside the outer hologram head with adjustable scale, vertical offset, and particle budget.
- **Per-Part Inner Core Colors:** Tint individual sub-meshes of the inner core independently (e.g. separate colors per brain lobe).
- **Separate Outer vs. Inner Appearance Controls:** Added a target switcher (`Head / Outer` vs. `Brain / Inner Core`) in the `Appearance / Shader` tab so `Glow`, `Particle Size`, `Softness`, and `Rim Power` can be tuned independently without over-brightening behind the eyes.
- (sounds strange but... Brain u can find here one lol https://sketchfab.com/3d-models/brain-project-24ec03412dd8432bb0d3e750a72608e0)    

#### Desktop Overlay, Highlighter & Save/Load Presets
- **Interactive Dragging, Snapping & Live Resize:** Added a new `Desktop Overlay` tab with persistent mouse-drag positioning (`Drag avatar with mouse`), one-click `Snap Bottom-Left` / `Snap Bottom-Right` buttons, and live `Avatar size` scaling.
- **Per-Mesh & Named Presets (`Save / Load`):** Added automatic per-head preset saving/loading (`presets\<Folder>_<Mesh>.ini`) as well as `Save preset as...` and `Load preset...` dialogs—persisting outer & inner meshes, all per-part colors & visibility, hologram style, outer/inner appearance settings, blink timing, avatar size, screen position, and drag mode.
      
  
### v0.4 — Sub-Mesh Selection & Neck-Pivot *(or the "Added Mesh Sources in README 'Cause You'll Need Them" Update :D)*
    
#### Features & UI
- **Sub-Mesh Part Selection:** Added interactive per-part checkboxes in the *Mesh & Sources* tab to toggle individual sub-meshes (hair, glasses, eyes, armor, internal parts, etc.) on or off when *Automatic* mode is unchecked.
- **Smart Automatic Fallback:** Automatically falls back to loading the full mesh if default `ExcludeKeywords` would filter out 100% of a single-mesh model.
- **Neck-Pivot Controls & Rigid Head Mode:** Added a dedicated *Neck Pivot* slider to fine-tune the anatomical bending point for busts, or set it to `0.00 (OFF)` for distortion-free rigid head rotation on floating heads/skulls.
- **Dedicated Photo Tab:** Moved photo/image-to-particle settings into their own separate tab in the control panel for a cleaner layout.
    
#### Bug Fixes
- **Fixed SSBO Mesh Reloading (OpenGL Context Threading):** Deferred `glBufferSubData` uploads via a dirty flag (`FSSBODirty`) so buffer updates always execute on the background render thread where `FGLContext` is current—loading new `.glb`/`.obj` meshes and toggling parts now updates immediately.
- **Fixed Manual Part Filter Override:** Prevented manual sub-mesh selections from falling back to `nil` (Automatic mode) when all checkboxes remain ticked.
        
---
    
## 🌐 Tested Mesh Sources (Sketchfab CC-BY)
    
Want to try more heads right away? Drop any `.glb` or `.obj` into your mesh folder—screenshots were made using some of these free CC-BY models:
    
* https://sketchfab.com/3d-models/anime-head-base-mesh-58e291934379438584012d09faefedf6
* https://sketchfab.com/3d-models/mecha-04-bd307b2be9a147338810249494c54af2
* https://sketchfab.com/3d-models/girl-with-glasses-4c865c5df17741f7be87392d37fa31eb
* https://sketchfab.com/3d-models/male-head-0247a25a04ba46b99629130277fe39b7
* https://sketchfab.com/3d-models/cyborg-head-332e28983a9c476f896f3fdb8d3bd6c5
* https://sketchfab.com/3d-models/cyberpunk-head-1d4f99091619491fb45b7ecbe2b838b5
* https://sketchfab.com/3d-models/cybernetic-skull-ee97f182cb4b48e894f66ee2020bc181
* https://sketchfab.com/3d-models/futuristic-robot-head-a-futuristic-robot-head-da0a453250994ee8a9d99fd4040995f3
    
---

includes:   
- [Vosk (`libvosk.dll`)](https://github.com/alphacep/vosk-api) – Copyright Alpha Cephei Inc., Apache License 2.0      
- [Sherpa-ONNX (`sherpa-onnx-c-api.dll`, `onnxruntime.dll`)](https://github.com/k2-fsa/sherpa-onnx) – Copyright Xiaomi Corporation / k2-fsa, Apache License 2.0 (MIT for ONNX Runtime)
- **[Skia CustomThreadedBase](https://github.com/LaMitaOne/SkiaCustomThreadedBase)**
- **[uSkiaAliveHighlighter out of skia-flowmotion](https://github.com/LaMitaOne/skia-flowmotion)**      
- **[MiniAudio for Delphi (3D Spatial Audio, MP3/WAV/FLAC & DSP)](https://github.com/LaMitaOne/MiniAudio4Delphi)**     
- **[Piper Text-to-Speech (TTS Sherpa-ONNX) for Delphi](https://github.com/LaMitaOne/PiperTTS4Delphi)**    
- **[Vosk Speech-to-Text (STT) for Delphi](https://github.com/LaMitaOne/Vosk4Delphi)**   
- **[Yutani-GPUInfo](https://github.com/LaMitaOne/Yutani-GPUInfo)**   
- **[TinySoundFont for Delphi](https://github.com/LaMitaOne/TinySoundFont4Delphi)**   
- **[Sedai Audio for Delphi](https://github.com/LaMitaOne/SedaiAudio4Delphi)**
- **[OpenRGB4Delphi](https://github.com/LaMitaOne/OpenRGB4Delphi)**
- **[Whisper4Delphi](https://github.com/LaMitaOne/Whisper4Delphi)** 
- **[Llama4Delphi](https://github.com/LaMitaOne/Llama4Delphi)**     
    
and some day maybe...     
-Skia GPU Alive Particle Components     
https://github.com/LaMitaOne/Skia-GPU-Alive-Particle-Components     
    
---

## 📜 3D Asset Credits     
     
Bundled demo `.glb` models tested with this project (see `MODEL_CREDITS.txt` for full Creative Commons license details):     
- **Angelica** by *DarkNik* (CC BY 4.0)     
- **Procedural female scifi armor test 3** by *ghostnoface* (CC BY 4.0)      
- **Scifi Girl v.01** by *patrix* (CC BY-NC-SA 4.0)    
- **Brain Project** by *Dean Lavery* (CC BY 4.0)    
- **Anime Head Base Mesh** by *MarFab* (CC BY 4.0)     
       
## 🕰️ Origin Story (2009 ➡️ 2026)      
      
The vision behind **Yutani C.H.A.O.S.** dates all the way back to **October 2009**, when I built an early multimodal     
AI desktop companion in **Delphi 7 (VCL)**. Even back then, it combined cursor-tracking eyes,      
**SAPI 5.1 continuous speech recognition** with wake-word detection, **Text-to-Speech**, **webcam 2D motion     
tracking** (`TVideoGrabber`), an experimental **neural network brain** powered by `FANN` (`fannfixed.dll`),     
and an `instincts` module—all running natively on Windows (and its original 2009 Win32 binary still runs on Windows 11 today).     
        
Seventeen years later, **Yutani C.H.A.O.S.** brings that exact same vision into the modern era with 100% GPU-accelerated        
OpenGL 4.3 Compute Shaders, 3D holographic point clouds, and modern LLM/MCP agent integration.     
*(That 2009 prototype used "Homer" as its avatar, so I'm probably not even allowed to post a screenshot of it :P)*
      
<img width="371" height="201" alt="Unbenannt" src="https://github.com/user-attachments/assets/4cd6a3a4-91ee-4fdb-9880-a9673669f222" />
   

Part of Yutani Engine https://github.com/LaMitaOne/Yutani-Building-better-worlds      
    
