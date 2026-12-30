# Dawnwalker Immersive HUD (`dawnwalker-immersive-hud`)

*Ghost of Tsushima*-inspired **event-driven adaptive HUD** for **The Blood of Dawnwalker** (UE5.5 / UE4SS). Cleanly fades **Vitals**, **Quickslots**, **Compass & Time**, and **Quests** during calm exploration, and wakes only the relevant HUD zones the instant combat, Focus, damage, blood feeding, quickslot toggles, or quest updates occur.

> **Crash-Safe UE5.5 Design**  
> Built from the ground up with **zero `LoopAsync` threads touching UObjects** and **zero `FindFirstOf`/`FindAllOf` polling**. Every UObject reference is wrapped in `UE4SSLuaEventBridge.lifetimes.weak`, all UI updates run on the UE5 game thread via `ExecuteInGameThreadWithDelay`, and every wake trigger is driven by native UE5 `RegisterHook` gameplay callbacks.

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/mod-settings-ui.png" alt="In-game Mod Settings UI with Live HUD Preview" width="820" />
</p>

<p align="center">
  <img src="docs/screenshots/hud-live-preview.png" alt="Four Immersive HUD zones preview" width="820" />
</p>

---

## Features

- **4-Zone Independent Control (`Always Show` / `Always Hide` / `Adaptive`)**
  - Configure each zone independently in **Mod Settings → Immersive HUD** or `config.ini` with live updates and zero restart required.
- **Quickslots Input-Safe Opacity Fade**
  - Quickslots fade smoothly via render opacity rather than collapsing widget visibility, so D-pad / keyboard quickslot and ability shortcuts remain **100% responsive** even while hidden.
- **Boss Bars 100% Untouched**
  - Boss health/stagger bars are never hidden or faded, ensuring full combat readability during encounters.
- **Always Hide Zero-Flash**
  - Zones set to `Always Hide` stay pinned at `HiddenOpacity` across level transitions, `ClientRestart`, and `PushHUDPreset`/`PopHUDPreset` events without flashing on screen.
- **Linked Compass & Quests (`LinkCompassQuests`)**
  - Optionally wakes Compass & Time whenever a quest updates, and wakes Quests whenever day/night time segments change.
- **World Markers & Exploration Ping (`WorldMarkers` / `ObjectivePingDuration`)**
  - `Hide Until Ping` keeps 3D world objective markers hidden during calm exploration and wakes **World Marker + Compass + Time + Quests** for `ObjectivePingDuration` seconds on a DualSense touchpad double-tap (while keeping Vitals and Quickslots hidden).
- **Native In-Game Mod Menu + `MCS_Preview_v1` Live HUD Preview**
  - Built on **ModCore Settings** (`menu_contributions` + `settings_api`) with real HUD preview textures (`assets/preview_*.png`) loaded via `KismetRenderingLibrary:ImportFileAsTexture2D` and weak handles.
- **Configurable Timings & Floor Opacity**
  - Tune `FadeOutDelay` (`1.0 s – 10.0 s`), `HiddenOpacity` (`0% – 50%`), `FadeOutSpeed` (`0.10 s – 1.50 s`), and `FadeInSpeed` (`0.10 s – 1.00 s`).

---

## 4-Zone Adaptive Behavior

| HUD Zone | Included Elements | Adaptive Wake Triggers | Special Behavior |
| :--- | :--- | :--- | :--- |
| **Vitals** | Health, Stamina, Blood, and XP bars | Combat start/mode change, Focus mode, Shadowstep, `ReactToHit`, Dodge, Fall damage, Blood drinking / hunger change | Stays visible throughout active combat & Focus |
| **Quickslots** | Item & active ability quickslots and buffs | `GameHUDWidget:Set AA Quickslots Showed`, combat, Focus, damage | **Input-safe opacity fade** — D-pad shortcuts stay active while hidden |
| **Compass & Time** | Top-center compass and day/night time bar | Focus mode, HUD preset changes, quest updates (when `LinkCompassQuests = 1`) | **Boss bars remain 100% untouched** |
| **Quests** | Active objective tracker and dark backdrop | `OnQuestAdded`, `OnQuestUpdated`, `OnQuestObjectiveUpdated`, `OnQuestTracked`, `OnQuestEnded`, time changes (when linked) | Fades cleanly with its backdrop (zero lingering vignette) |

---

## Architecture

```mermaid
flowchart LR
    UE["UE5.5 Native Gameplay Hooks<br/>(Combat, Focus, Damage, Blood, Quests, HUD Presets)"]
    DMM["In-Game Mod Menu<br/>(ModCore Settings / config.ini)"]
    Core["TbodImmersiveHud (Scripts/main.lua)<br/>Weak Handles (UE4SSLuaEventBridge.lifetimes.weak)"]
    Fade["Game-Thread Fade & Delay Scheduler<br/>(ExecuteInGameThreadWithDelay, zero LoopAsync)"]
    HUD["GameHUDWidget Zones<br/>(Vitals, Quickslots, Compass & Time, Quests)"]

    UE -->|RegisterHook callbacks| Core
    DMM -->|Settings.subscribe| Core
    Core -->|Zone state evaluation| Fade
    Fade -->|Render Opacity updates| HUD
```

- **Zero `LoopAsync` / `FindFirstOf` / `FindAllOf`:** Eliminates UObject lifetime races and frame hitches.
- **Weak Handle Safety:** All cached widget and subsystem references use `UE4SSLuaEventBridge.lifetimes.weak` and are validated on the game thread before access.
- **Single Source of Truth for `config.ini`:** `DawnwalkerModMenu` / ModCore Settings owns `config.ini` writes; `main.lua` reads on boot and reacts live via `Settings.subscribe("TbodImmersiveHud", ...)`.

---

## Requirements

- **Game:** *The Blood of Dawnwalker* (Steam — Windows or Linux/Proton)
- **Mod Loader:** [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) installed in `<GameDir>/Dawnwalker/Binaries/Win64/ue4ss/`
- **Mod Menu Stack:**
  - **Dawnwalker Mod Menu** (`DawnwalkerModMenu`)
  - **ModCore Settings** & **ModCore Templates** (for the in-game **Mod Settings → Immersive HUD** menu and live preview)
  - > **Controller Players Note:** `2_ModCore_Controls` is **NOT** required for `TbodImmersiveHud` and should remain **disabled** if you play with a controller to avoid input conflicts.

---

## Installation (Windows & Linux Proton)

### 1. Download or Clone

```bash
git clone https://github.com/axellageraldinc/dawnwalker-immersive-hud.git
```

### 2. Copy the Mod Folder

Copy `mod/TbodImmersiveHud/` into your UE4SS `Mods` directory:

- **Windows (typical Steam path):**  
  `C:\Program Files (x86)\Steam\steamapps\common\The Blood of Dawnwalker\Dawnwalker\Binaries\Win64\ue4ss\Mods\TbodImmersiveHud\`
- **Linux / SteamOS (Proton):**  
  `<SteamLibrary>/steamapps/common/The Blood of Dawnwalker/Dawnwalker/Binaries/Win64/ue4ss/Mods/TbodImmersiveHud/`

Verify the installed structure contains:
```text
TbodImmersiveHud/
├── assets/
│   ├── preview_compass.png
│   ├── preview_quests.png
│   ├── preview_quickslots.png
│   └── preview_vitals.png
├── Scripts/
│   ├── vendor/
│   │   ├── menu_contributions.lua
│   │   ├── safe_file.lua
│   │   └── settings_api.lua
│   ├── dmm_hooks.lua
│   └── main.lua
├── config.ini
├── enabled.txt
└── mod.json
```

### 3. Enable the Mod in `mods.txt`

Open `<GameDir>/Dawnwalker/Binaries/Win64/ue4ss/Mods/mods.txt` and ensure:
```ini
TbodImmersiveHud : 1
```

### 4. Linux / SteamOS Proton Launch Options

If running on Linux under Steam Proton, ensure Steam Launch Options include the `dwmapi` DLL override so UE4SS loads:
```bash
WINEDLLOVERRIDES="dwmapi=n,b" %command%
```
*(If you also use `dawnwalker-dualsense-linux`, keep `PROTON_USE_PIPEWIRE=0 tbod-ds-wrap %command%` as documented there.)*

---

## Configuration

You can configure all settings live in-game under **Mod Settings → Immersive HUD**, or edit `TbodImmersiveHud/config.ini` directly:

```ini
[ImmersiveHUD]
VitalsMode=2
QuickslotsMode=2
CompassMode=2
QuestsMode=2
LinkCompassQuests=1
FadeOutDelay=4.0
HiddenOpacity=0
FadeOutSpeed=0.45
FadeInSpeed=0.22
```

| Key | Values | Default | Description |
| :--- | :--- | :--- | :--- |
| `VitalsMode` | `0` = Always Show, `1` = Always Hide, `2` = Adaptive | `2` | Controls Health, Stamina, Blood, and XP bars |
| `QuickslotsMode` | `0` = Always Show, `1` = Always Hide, `2` = Adaptive | `2` | Controls item/ability quickslots (input-safe opacity fade) |
| `CompassMode` | `0` = Always Show, `1` = Always Hide, `2` = Adaptive | `2` | Controls top-center compass & time bar (boss bars untouched) |
| `QuestsMode` | `0` = Always Show, `1` = Always Hide, `2` = Adaptive | `2` | Controls active quest tracker & backdrop |
| `LinkCompassQuests` | `0` = Off, `1` = On | `1` | Links quest updates and time-segment changes |
| `FadeOutDelay` | `1.0` – `10.0` (seconds) | `4.0` | Calm exploration delay before adaptive zones fade out |
| `HiddenOpacity` | `0` – `50` (%) | `0` | Minimum opacity for `Always Hide` and faded-out `Adaptive` zones |
| `FadeOutSpeed` | `0.10` – `1.50` (seconds) | `0.45` | Smooth fade-out transition duration |
| `FadeInSpeed` | `0.10` – `1.00` (seconds) | `0.22` | Smooth fade-in transition duration |

---

## Troubleshooting

- **Mod does not appear in Mod Settings:**
  - Confirm `TbodImmersiveHud : 1` is present in `ue4ss/Mods/mods.txt` and `enabled.txt` exists inside `TbodImmersiveHud/`.
  - Confirm **Dawnwalker Mod Menu** and **ModCore Settings** are installed and enabled.
  - On Linux/Proton, check that `WINEDLLOVERRIDES="dwmapi=n,b"` is set in Steam Launch Options.
- **Controller inputs feel intercepted or unresponsive in menus:**
  - Make sure `2_ModCore_Controls` is **disabled** in `mods.txt` if you are using a controller.
- **Want to keep a slight HUD silhouette during exploration:**
  - Increase `HiddenOpacity` (e.g. `10%` or `15%`) in **Mod Settings → Immersive HUD**.

---

## Rollback / Uninstall

1. Set `TbodImmersiveHud : 0` (or remove the line) in `<GameDir>/Dawnwalker/Binaries/Win64/ue4ss/Mods/mods.txt`.
2. Optionally delete `<GameDir>/Dawnwalker/Binaries/Win64/ue4ss/Mods/TbodImmersiveHud/`.

---

## License

[MIT](LICENSE)
