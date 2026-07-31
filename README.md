# Chromium Window Repair

Dependency-free PowerShell tool for repairing Chromium/Electron windows that retain an incorrect maximized size after exclusive-fullscreen games change display resolution.

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1 or later
- No external modules, AutoHotkey, or compiled executables

## Installation

Extract all files to one folder. Edit `config.json` if the game executable or application list differs from your system.

## Use

- Run `watch.cmd` before launching World of Tanks for automatic snapshot and repair.
- Run `snapshot.cmd` before launching the game, then `repair.cmd` after it exits for manual operation.
- Run `fix.cmd` (or `Repair.ps1 fix`) at any time to detect and repair undersized maximized windows directly, with no snapshot required.
- Run `repair.cmd` after the game exits: if no snapshot exists, it now automatically falls back to the same direct smart fix instead of failing.

The CMD launchers use a process-only `-ExecutionPolicy Bypass`; they do not change the system execution policy permanently.

## Modes

### Snapshot

Saves visible, normal, top-level maximized windows whose executable appears in `Processes`. Data is stored in `snapshot.json`.

### Repair

Restores each saved window, resizes it one pixel smaller, restores the original dimensions, and maximizes it. Missing windows and individual failures are skipped without stopping the run.

### Scan

Checks every eligible maximized window against the work area of its actual monitor. A window smaller than its monitor work area by more than `TolerancePixels` is repaired.

### Watch

Waits for `WatchProcess`, snapshots immediately at game launch, waits for exit, waits `DelayAfterExitMs`, repairs saved windows, and repeats until Ctrl+C.

## Configuration

- `WatchProcess`: game executable to detect, normally `WorldOfTanks.exe`
- `DelayAfterExitMs`: delay after game exit; try 3000-5000 if display restoration is slow
- `TolerancePixels`: scan detection margin; raise it if intentional window margins are falsely detected
- `Processes`: executable names to include; use Task Manager's Details tab to identify additional apps

## Limitations

Only windows maximized at snapshot time are saved. Applications launched after the snapshot are not repaired in repair mode. Elevated apps may require running the script elevated. Some apps may override their own geometry after repair, in which case increase the delay.
