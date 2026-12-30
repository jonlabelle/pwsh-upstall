# PowerShell Core Upstall Scripts

[![ci](https://github.com/jonlabelle/pwsh-upstall/actions/workflows/ci.yml/badge.svg)](https://github.com/jonlabelle/pwsh-upstall/actions/workflows/ci.yml)

Install, update, check, or uninstall PowerShell Core on Windows, macOS, and Linux from official GitHub releases with SHA256 verification.

| Platform | Script                                                   | Supported Architectures        |
| -------- | -------------------------------------------------------- | ------------------------------ |
| Windows  | [`pwsh-upstall-windows.ps1`](./pwsh-upstall-windows.ps1) | x64/arm64                      |
| macOS    | [`pwsh-upstall-macos.sh`](./pwsh-upstall-macos.sh)       | Apple Silicon and Intel        |
| Linux    | [`pwsh-upstall-linux.sh`](./pwsh-upstall-linux.sh)       | x64/arm64, glibc/musl (Alpine) |

> macOS/Linux upgrades remove the previously installed version. On Windows, the script keeps only the selected version and never removes installations it doesn't manage.

![Checks if PowerShell is up to date](screenshot.png "Checks if PowerShell is up to date")

## Table of Contents

- [Quick Install](#quick-install)
  - [Windows](#windows)
  - [macOS](#macos)
  - [Linux](#linux)
- [Common Actions](#common-actions)
- [Options](#options)
- [Environment Token Resolution](#environment-token-resolution)
- [Select a Version](#select-a-version)
- [Run with Options](#run-with-options)
  - [macOS/Linux](#macoslinux)
  - [Windows](#windows-1)
- [Run from a Local Copy](#run-from-a-local-copy)
  - [Clone with Git](#clone-with-git)
  - [Download the Archive](#download-the-archive)
- [Troubleshooting](#troubleshooting)
- [License](#license)

## Quick Install

These one-liners install or update to the latest stable release.

> You'll need to [download the script](#download-the-archive) first if you need [options](#options) like `--tag`, `--check`, or `-WhatIf`.

### Windows

> [!Important]
> Requires Administrator privileges. Use an [elevated Windows PowerShell (`powershell.exe`) prompt](https://learn.microsoft.com/powershell/scripting/windows-powershell/starting-windows-powershell#run-with-administrative-privileges), not PowerShell Core (`pwsh.exe`), to avoid process-in-use errors.

```powershell
irm 'https://raw.githubusercontent.com/jonlabelle/pwsh-upstall/refs/heads/main/pwsh-upstall-windows.ps1' |
    powershell -NoProfile -ExecutionPolicy Bypass -
```

<details>
<summary>Windows Install Method</summary>

The Windows script installs the official ZIP package and keeps **one script-managed version**. Switching major versions or switching between stable and preview replaces the previous managed installation.

| Release     | Package                      | Install location                            |
| ----------- | ---------------------------- | ------------------------------------------- |
| Stable      | `PowerShell-<ver>-win-*.zip` | `%ProgramFiles%\PowerShell\<major>`         |
| Prereleases | `PowerShell-<ver>-win-*.zip` | `%ProgramFiles%\PowerShell\<major>-preview` |

For ZIP-based installs, the script:

- Leaves unmanaged installations untouched. If one occupies the target directory, remove it manually before installing.
- Extracts the verified ZIP package and adds the install directory to the machine `PATH`. Open a new terminal afterward to pick up the change.
- Uses a `.pwsh-upstall` marker to identify installations it manages. ZIP installs do not appear in **Installed apps**.
- Once the selected version is installed, removes other marked installations and their machine `PATH` entries, even if the selected version was already current. Use `-WhatIf` to preview removals. `-Keep` keeps only the downloaded ZIP, not previous installations.
- Warns if Windows finds another copy of `pwsh` before the installed version in the current session's `PATH` or the saved `PATH` (machine, then user). Lists other installations it finds, even those not on `PATH`.

</details>

### macOS

```bash
curl -fsSL https://raw.githubusercontent.com/jonlabelle/pwsh-upstall/refs/heads/main/pwsh-upstall-macos.sh | bash
```

### Linux

```bash
curl -fsSL https://raw.githubusercontent.com/jonlabelle/pwsh-upstall/refs/heads/main/pwsh-upstall-linux.sh | sh
```

## Common Actions

**Windows:**

| Action                           | Command                                                  |
| -------------------------------- | -------------------------------------------------------- |
| Install/update latest stable     | `powershell -File .\pwsh-upstall-windows.ps1`            |
| Check if up to date (no install) | `powershell -File .\pwsh-upstall-windows.ps1 -Check`     |
| Uninstall                        | `powershell -File .\pwsh-upstall-windows.ps1 -Uninstall` |

**macOS:**

| Action                           | Command                                    |
| -------------------------------- | ------------------------------------------ |
| Install/update latest stable     | `bash ./pwsh-upstall-macos.sh`             |
| Check if up to date (no install) | `bash ./pwsh-upstall-macos.sh --check`     |
| Uninstall                        | `bash ./pwsh-upstall-macos.sh --uninstall` |

**Linux:**

| Action                           | Command                                  |
| -------------------------------- | ---------------------------------------- |
| Install/update latest stable     | `sh ./pwsh-upstall-linux.sh`             |
| Check if up to date (no install) | `sh ./pwsh-upstall-linux.sh --check`     |
| Uninstall                        | `sh ./pwsh-upstall-linux.sh --uninstall` |

## Options

| Purpose                             | macOS/Linux       | Windows                               |
| ----------------------------------- | ----------------- | ------------------------------------- |
| Select version                      | `--tag <tag>`     | `-Tag <tag>`                          |
| Save downloaded package/installer   | `--out-dir <dir>` | `-OutDir <path>`                      |
| Keep downloaded package/installer   | `--keep`          | `-Keep`                               |
| Reinstall even if already installed | `--force`         | `-Force`                              |
| Check only (no install)             | `--check`         | `-Check`                              |
| Uninstall                           | `--uninstall`     | `-Uninstall`                          |
| Skip SHA256 verification            | `--skip-checksum` | `-SkipChecksum`                       |
| Dry run                             | `-n, --dry-run`   | `-WhatIf`                             |
| Help                                | `-h, --help`      | `Get-Help .\pwsh-upstall-windows.ps1` |

> [!Note]
> Windows automatically detects x64/arm64 architecture, requires Administrator privileges, and installs to `Program Files\PowerShell\<major>` or `Program Files\PowerShell\<major>-preview`.

## Environment Token Resolution

For GitHub API requests, each script checks `GITHUB_TOKEN` first, then `GH_TOKEN`. If either is set, it is sent as a bearer token to help avoid GitHub API rate limits; if neither is set, requests are unauthenticated.

## Select a Version

Use semver selectors to choose a release:

```text
v7      -> latest 7.x release
v7.6    -> latest 7.6.x release
v7.6.1  -> specific patch release
```

Examples:

```bash
bash ./pwsh-upstall-macos.sh --tag v7
sh ./pwsh-upstall-linux.sh --tag v7.6
```

```powershell
powershell -File .\pwsh-upstall-windows.ps1 -Tag v7.6.1
```

> [!Note]
> Prereleases require an exact tag, for example `v7.6.0-preview.1`. Default, latest, major, and minor version selectors resolve to stable releases only.

## Run with Options

Download the script first when you need to pass options.

### Windows

```powershell
Invoke-WebRequest `
    -Uri https://raw.githubusercontent.com/jonlabelle/pwsh-upstall/refs/heads/main/pwsh-upstall-windows.ps1 `
    -OutFile pwsh-upstall-windows.ps1

powershell -File .\pwsh-upstall-windows.ps1 -Tag v7.6
```

### macOS/Linux

```bash
# macOS
curl -fsSLO https://raw.githubusercontent.com/jonlabelle/pwsh-upstall/refs/heads/main/pwsh-upstall-macos.sh
bash ./pwsh-upstall-macos.sh --tag v7.6

# Linux
curl -fsSLO https://raw.githubusercontent.com/jonlabelle/pwsh-upstall/refs/heads/main/pwsh-upstall-linux.sh
sh ./pwsh-upstall-linux.sh --tag v7.6
```

## Run from a Local Copy

### Clone with Git

```bash
git clone https://github.com/jonlabelle/pwsh-upstall.git
cd pwsh-upstall

# macOS
bash ./pwsh-upstall-macos.sh

# Linux
sh ./pwsh-upstall-linux.sh

# Windows (from PowerShell, requires Administrator privileges)
powershell -File .\pwsh-upstall-windows.ps1
```

### Download the Archive

**Windows:**

```powershell
Invoke-WebRequest -Uri https://github.com/jonlabelle/pwsh-upstall/archive/refs/heads/main.zip -OutFile pwsh-upstall.zip
Expand-Archive -Path pwsh-upstall.zip -DestinationPath .
Set-Location .\pwsh-upstall-main

# Requires Administrator privileges
powershell -File .\pwsh-upstall-windows.ps1
```

**macOS/Linux:**

```bash
curl -L -o pwsh-upstall.zip https://github.com/jonlabelle/pwsh-upstall/archive/refs/heads/main.zip
unzip pwsh-upstall.zip
cd pwsh-upstall-main

# macOS
bash ./pwsh-upstall-macos.sh

# Linux
sh ./pwsh-upstall-linux.sh
```

## Troubleshooting

- **Checksum failed**: Retry the download. Use `--skip-checksum` only if you trust the source and accept the risk.
- **Insufficient disk space**: Free at least 500 MB and rerun the script.
- **Permission denied**: Run with `sudo` on Linux/macOS or as Administrator on Windows.
- **TLS connection errors (Windows)**: The script preserves OS-managed TLS defaults (`SystemDefault`). For explicit protocol lists, it adds TLS 1.2 without removing other versions. Check Windows TLS policy if connections still fail.
- **Process in use (Windows)**: Exit `pwsh.exe` and run from `powershell.exe` instead. Close any listed processes running from the target directory or a previous managed installation and rerun.
- **`pwsh` opens the Microsoft Store version (Windows)**: Open a new terminal first. If `pwsh` still opens the Store version, search Windows Settings for **App execution aliases** and turn off the `pwsh.exe` alias. This leaves the Store app installed.
- **Unmanaged installation (Windows)**: Remove an existing installation at the target location manually before running the script. `-Uninstall` only removes installations recorded by this script.
- **Windows options with one-liners**: Download the script and run it with `powershell -File .\pwsh-upstall-windows.ps1 ...`.

## License

[MIT](LICENSE)
