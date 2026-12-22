# Third-Party Open Source Notices

This project integrates the following third-party Swift Package Manager dependencies (pinned in [`Packages/OSMPlayer/Package.resolved`](Packages/OSMPlayer/Package.resolved)):

1. **AetherEngine** (`7.84.0`, revision `da31ca6ab0286ae2363c6a53b728f7379e81bd76`)
   - Source: `https://github.com/superuser404notfound/AetherEngine`
   - Copyright: Copyright (C) 2026 Vincent Herbst
   - License: **GNU Lesser General Public License v3.0 (LGPL-3.0)** with the upstream **App Store / DRM Exception** (see upstream `LICENSE` file for exact terms; this exception applies to AetherEngine itself and does not alter the license terms of independent companion libraries).

2. **FFmpegBuild** (`4.2.2`, revision `1d079deaf86e1bc54e223951a77920bcb266db05`)
   - Source: `https://github.com/superuser404notfound/FFmpegBuild`
   - License: **GNU Lesser General Public License v2.1 or later (LGPL-2.1-or-later)**, distributed as embedded dynamic frameworks (`AetherLibav*.xcframework` / companion libraries). See upstream `LICENSE`, `LICENSES/`, and `BUILD-INFO.txt` for full component attributions and corresponding source build scripts.

3. **LibDovi** (`2.2.0`, revision `caff700968700467c089a3f38c8b4180620518b5`)
   - Source: `https://github.com/superuser404notfound/LibDovi`
   - Packaging Copyright: Copyright (c) 2026 Vincent Herbst (**MIT License**)
   - Underlying library: `dolby_vision` (`libdovi`) from `https://github.com/quietvoid/dovi_tool`, Copyright (c) quietvoid and contributors (dual-licensed **MIT OR Apache-2.0**, consumed under **MIT**).

4. **SMBClient** (`0.3.1`, revision `e636c2b2458930770932a36d311ec9d478575b90`)
   - Source: `https://github.com/kishikawakatsumi/SMBClient`
   - Copyright: Copyright (c) 2024 Kishikawa Katsumi
   - License: **MIT License**

5. **Nuke** (`13.0.6`, revision `63a8fcbd6621340a2410bc3e9575ac97058615f4`)
   - Source: `https://github.com/kean/Nuke`
   - Copyright: Copyright (c) 2015-2026 Alexander Grebenyuk
   - License: **MIT License**

6. **DanmakuKit** (`1.6.0`, revision `ea0f2b6235f97f2747e7ccfb002455e89354c25f`)
   - Source: `https://github.com/qyz777/DanmakuKit`
   - Copyright: Copyright (c) 2020 qyz777
   - License: **MIT License**

---

### Distribution & Corresponding Source Note
When distributing binary builds (`.ipa` / TestFlight / App Store), include this notice together with the applicable license texts and corresponding source references for LGPL-licensed components (`AetherEngine` and `FFmpegBuild`).

Protocol design references OSM / ETKN server endpoints and client conventions from `hbq0405/OneStopMedia` and `hbq0405/etkn-tv`.
