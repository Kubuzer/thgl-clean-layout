<div align="center">

# TH.GL Clean Layout

Hides the ad panels in the TH.GL Companion dashboard, game overlay, and Desktop-mode map on Windows.

[![Tests](https://github.com/Kubuzer/thgl-clean-layout/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/Kubuzer/thgl-clean-layout/actions/workflows/tests.yml)

</div>

> [!IMPORTANT]
> Visual hiding only: ads may still load. TH.GL and game files are not modified.

- Works for any game, in Overlay, Desktop (second screen), or Both mode; one game at a time.
- Uses local CSS via DevTools Overrides. A background task applies it automatically.

## Requirements

- Windows PowerShell 5.1 (built into Windows).
- Admin rights on the Windows account that runs TH.GL.
- TH.GL with a working overlay; internet during install.

## Install

1. Quit TH.GL from the tray. [Download the ZIP](https://github.com/Kubuzer/thgl-clean-layout/archive/refs/heads/main.zip) and extract it.
2. In **PowerShell as Administrator**, inside the extracted folder:

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
   Stop-ScheduledTask -TaskName 'THGL Clean Layout' -TaskPath '\'
   ```

   Stop if the installer prints an error.
3. Start TH.GL → **Settings › Developer Tools › dashboard** → **Sources › Overrides** → **Select folder for overrides** → pick the folder the installer printed (usually `Documents\THGL-Clean-Layout`) → **Allow**. Select the folder, not a file.
4. Start your game, open **`<game> (overlay)`** in the same menu and check that it uses the same folder. Close DevTools.
5. Resume the task:

   ```powershell
   Start-ScheduledTask -TaskName 'THGL Clean Layout' -TaskPath '\'
   ```

DevTools opens briefly, reloads each view and closes; TH.GL is then minimized and focus returns to your game. Done when the log shows:

```text
CSS confirmed; closed DevTools dashboard
CSS confirmed; closed DevTools apps/<game>/overlay
```

Log: `Documents\THGL-Clean-Layout\watchdog.log`. The task starts automatically at logon.

## Update / uninstall

Quit TH.GL, extract the latest ZIP, and run as Administrator:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1             # update
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall  # remove
```

Updating keeps your Overrides folder. The installer refuses to overwrite files you edited.

## Troubleshooting

- **Ad still visible:** the task must be Running (`Get-ScheduledTask 'THGL Clean Layout'`). Check the log.
- **`Override CSS not active after reload`:** TH.GL changed its stylesheet. Update (see above).
- **DevTools stays open:** check folder access in Overrides, then restart TH.GL.
- **Ad back after a reload or game switch:** restart TH.GL.
- **Inspecting DevTools yourself:** stop the task first, start it again after.
- **"Leave site?" prompt:** the watchdog never dismisses it; choose yourself.

## Notes

- Background cost: ~0.07% of one CPU core and ~3 MB RAM while idle; ~0.5% while TH.GL runs.
- Tested by hand on Windows 11 with Loftia; other games are covered by automated tests only.
- Unofficial; not affiliated with TH.GL.

<details>
<summary>Development</summary>

```text
python tests/test_install.py --pwsh powershell.exe   # installer (also: --pwsh pwsh)
pwsh -File tests/Test-Watchdog.ps1                   # watchdog logic, inert UI
powershell.exe -ExecutionPolicy Bypass -File tests/Test-Native.ps1   # real native probes
```

Isolated install without a task: `install.ps1 -StageOnly -InstallRoot <temp folder>`.

</details>

<sub>MIT license for this repository's files.</sub>
