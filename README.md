# erodownloader

Search the EroLabs game catalogue and download a game's **Android** (`.apk`) or **Windows**
(`.zip` / `.exe`) version from the command line. Runs on Linux and on Android in
[Termux](https://termux.dev). Unofficial fan tool, not affiliated with EroLabs.

## Requirements

- **Linux**: bash 4.2+, curl, jq, fzf, unzip, GNU coreutils and findutils.
- **Android**: Termux from [F-Droid](https://f-droid.org/packages/com.termux/) or
  [GitHub](https://github.com/termux/termux-app/releases). The script installs what is
  missing (curl, jq, fzf, unzip) with `pkg install` on its first run. To install games into
  shared storage (e.g. for Winlator), also run `termux-setup-storage` once.

On Linux, `fzf` is needed only for the interactive search, and `unzip` only for zip downloads.

## Install

In Termux (or any Linux shell), download the script into your home folder:

```sh
curl -fsSLo ~/erodownloader.sh https://raw.githubusercontent.com/KurosakiHT/erodownloader/HEAD/erodownloader.sh && chmod +x ~/erodownloader.sh
```

Run the same command again to update it. On Android, keep the script in Termux's home:
shared storage such as `~/storage/downloads` cannot hold executable files (a copy there has
to be run with `bash`).

## Usage

```sh
~/erodownloader.sh [option]... [name]
```

| Option | Effect |
|:---:|:---|
| `name` | Search text for fzf; a single match is picked without asking |
| `-a` | Android version (`.apk`); the default on Android |
| `-w` | Windows version (`.zip` or `.exe`); the default elsewhere |
| `-i ID` | Download the game with this EroLabs ID instead of searching |
| `-d DIR` | Install into `DIR` (created if needed) |
| `-l` | List the games that have a download for the platform, then exit |
| `-n` | Show what would be downloaded, download nothing |
| `-r` | Check all games again instead of using the cached list |
| `-y` | Download without asking |
| `-h`, `--help` | Show help |

```console
$ ~/erodownloader.sh -a muv
Checking 226 games for Android downloads...
Game:  Muv-Luv Girls Garden X (ID 283)
File:  1208_3_1_MuvLuvGirlsGardenX.apk, 236.8 MB
Into:  /home/user/Games
Free:  242.7 GB
Download and install? [Y/n]
```

## How it works

- **Catalogue**: the game list comes from the EroLabs API. Only the details of each game
  say whether it has a download, so the script asks for all of them in parallel (a few
  seconds) and lists only the games that do. Out of 226 games, about 70 have an `.apk` but
  only 7 have a Windows download; most run in the browser or through a launcher.
- **Cache**: that list is saved in `${XDG_CACHE_HOME:-~/.cache}/erodownloader` and reused
  for 24 hours, so later runs start at once; `-r` checks again. The download link of the
  chosen game is always fetched fresh.
- **Search**: fzf searches by name; the preview shows the ID, file type, genres and tags.
- **Download**: the whole file with curl. Interrupted downloads resume when the same
  command is run again. Free space is checked first.
- **Files**:
  - `.apk`: saved. On Android the installer opens by itself when the download is done (it
    still asks before installing), then the script asks whether to delete the `.apk`
    (default: keep it). Elsewhere, install it with `adb install <file>`.
  - An `.apk` or `.exe` that is already in the install folder with the same name and size as
    on the server is not downloaded again: the script goes straight to the install step.
  - `.exe`: a Windows installer, saved to be run with Wine, Proton or Winlator.
  - `.zip`: extracted and then deleted. If the zip wraps everything in one top-level folder,
    its contents go directly into the install folder. Files already there are replaced,
    other files are kept.
- **Safety**: download links and file names from the server are checked, and zip paths
  that would land outside the install folder are refused.

## Install folder

- `-d DIR`: into `DIR`.
- An `.apk`: into the current folder.
- Otherwise: into the current folder if it is empty, or into a subfolder named after the
  game if it is not.

> [!NOTE]
> Opening the installer on Android needs `allow-external-apps = true` in
> `~/.termux/termux.properties` (then run `termux-reload-settings`): Termux hands the APK to
> the installer through its content provider, which is off by default. Termux warns that
> this setting can be a security risk, since it also lets apps you grant the
> `RUN_COMMAND` permission run commands in Termux. Without it the script prints the
> `termux-open` command instead.

> [!TIP]
> On Android, apps such as Winlator can only see shared storage. Use for example
> `-d ~/storage/shared/Games/<name>` for Windows games.

## Notes

- A zip needs about as much free space again while it is extracted.
- On Android the script holds a Termux wake lock while it downloads and extracts, so the
  screen can be turned off. Battery optimization can still stop Termux during a long
  download: set Termux to **No restrictions** in its battery settings. If a download stops,
  run the same command again to resume.
- The EroLabs API is not documented and may change without notice.
