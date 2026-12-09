#!/usr/bin/env bash
# erodownloader: search the EroLabs game catalogue and download a game's Windows or Android version.
# Needs bash, curl, jq, fzf (for the search), unzip (for zip downloads) and GNU coreutils/findutils.
# Runs on Linux and on Android in Termux.
# Run with -h for usage and options.
set -euo pipefail

API=https://www.ero-labs.com/api
JOBS=8                                # parallel requests when checking which games have a download

die() { echo "Error: $*" >&2; exit 1; }
msg() { echo "$*" >&2; }

usage() {
  cat <<EOF
erodownloader: search EroLabs games and download their Windows or Android version.

Usage: ${0##*/} [option]... [name]
  name     search text for fzf; a single match is picked without asking
  -a       Android version (.apk); the default on Android
  -w       Windows version (.zip or .exe); the default elsewhere
  -i ID    download the game with this EroLabs ID instead of searching
  -d DIR   install into DIR (created if needed)
  -l       list the games that have a download for the platform, then exit
  -n       show what would be downloaded, download nothing
  -r       check all games again instead of using the list cached in the last 24 hours
  -y       download without asking
  -h, --help  show this help

See README.md for the install folder, the cache and how each file type is handled.
EOF
}

# Size in bytes $1 as B/KB/MB/GB/TB.
human() { awk -v b="$1" 'BEGIN { split("B KB MB GB TB", u); i = 1; while (b >= 1024 && i < 5) { b /= 1024; i++ }; printf (i == 1 ? "%d %s" : "%.1f %s"), b, u[i] }'; }

# Ask question $1; Enter means default $2 (y or n). Returns 0 for yes. No input at all counts as no.
ask() {
  local ans
  if ! read -r -p "$1 " ans && [[ -z $ans ]]; then return 1; fi
  [[ -n $ans ]] || ans=$2
  [[ $ans == [yY] ]]
}

# Free bytes on the filesystem that holds path $1 (or would, once it is created).
# df -Pk is POSIX: Termux's df has no -B.
avail() { local d=$1; while [[ ! -d $d ]]; do d=$(dirname "$d"); done; df -Pk "$d" | awk 'NR == 2 {printf "%.0f\n", $4 * 1024}'; }

# Print "ID<TAB>link" for game $1 if it has a download in field $FIELD (windows_url or android_url).
link() {
  curl -fsS --max-time 20 -X POST "$API/getSingleHGame" -d "lang=en&id=$1" \
    | jq -r --arg id "$1" --arg f "$FIELD" '.data[0][$f] // "" | select(. != "") | "\($id)\t\(.)"' 2>/dev/null || true
}

# Extract zip $1 into folder $2, overwriting files that are already there. If the zip wraps
# everything in a single top-level folder, that folder's contents go directly into $2.
extract_zip() {
  local zip=$1 dest=$2 unz rc src top f n
  unz=$(unzip -Zt "$zip" 2>/dev/null | sed -nE 's/.* ([0-9]+) bytes uncompressed.*/\1/p') || true
  [[ $unz =~ ^[0-9]+$ ]] || die "cannot read the zip: $zip"
  (( $(avail "$dest") >= unz )) || die "not enough free space to extract $(human "$unz"); the download is kept in $zip"
  mkdir -p "$dest"
  # Extract next to the target (same filesystem), so the result can be hard-linked into place.
  TMPD=$(mktemp -d "$dest/.erodownloader-unzip.XXXXXX")
  rc=0; unzip -q -o "$zip" -d "$TMPD" || rc=$?
  # Entries made on Windows can come out without read or search permission (seen in the GGX zip).
  chmod -R u+rwX "$TMPD" 2> /dev/null || true   # may be refused on Android shared storage, where it is not needed
  # 1 means warnings only, e.g. "appears to use backslashes as path separators" (they are converted).
  (( rc <= 1 )) || die "unzip failed (exit $rc); the download is kept in $zip"
  # unzip turns "\" into folders only if the zip says it was made on Windows; do it for the rest.
  # After that, a name like "..\x" would point outside the folder, so check again.
  while IFS= read -r -d '' f; do
    n=${f#"$TMPD"/}; n=${n//\\//}
    [[ /$n/ != */../* && /$n/ != */./* && $n != *//* ]] || die "unsafe path in zip: $n"
    mkdir -p "$TMPD/$(dirname "$n")"; mv -f "$f" "$TMPD/$n"
  done < <(find "$TMPD" -type f -path '*\\*' -print0)
  find "$TMPD" -depth -type d -name '*\\*' -empty -delete
  mapfile -t top < <(find "$TMPD" -mindepth 1 -maxdepth 1)
  src=$TMPD
  if (( ${#top[@]} == 1 )) && [[ -d ${top[0]} ]]; then src=${top[0]}; fi
  # Merge into $dest without copying data: hard links, replacing files that already exist.
  # Where there are no hard links (Android shared storage), move the files one by one instead.
  if ! cp -al --remove-destination "$src/." "$dest/" 2> /dev/null; then
    (cd "$src" && find . -mindepth 1 -type d -print0 | xargs -0 -r -I{} mkdir -p "$dest/{}" \
      && find . ! -type d -print0 | xargs -0 -r -I{} mv -f {} "$dest/{}") || die "could not move the extracted files into $dest"
  fi
  rm -rf "$TMPD"; TMPD=
}

# Sourced (e.g. by a test): stop here with only the functions defined.
[[ ${BASH_SOURCE[0]} != "$0" ]] && return 0

ID="" DIR="" LIST=0 DRY=0 YES=0 REFRESH=0 TMPD=""
ANDROID=0; [[ $(uname -o 2> /dev/null) == Android ]] && ANDROID=1
PLATFORM=$( (( ANDROID )) && echo android || echo windows)
trap '[[ -z $TMPD ]] || rm -rf "$TMPD"' EXIT
[[ ${1-} == --help ]] && { usage; exit 0; }   # getopts has no long options
while getopts ':awi:d:lnryh' o; do
  case $o in
    a) PLATFORM=android ;;
    w) PLATFORM=windows ;;
    i) ID=$OPTARG ;;
    d) DIR=$OPTARG ;;
    l) LIST=1 ;;
    n) DRY=1 ;;
    r) REFRESH=1 ;;
    y) YES=1 ;;
    h) usage; exit 0 ;;
    :) die "-$OPTARG needs a value (see -h)" ;;
    *) die "unknown option: -$OPTARG (see -h)" ;;
  esac
done
shift $((OPTIND - 1))
QUERY="$*"
(( YES && DRY )) && die "-y and -n cannot be used together"
[[ -z $ID || $ID =~ ^[0-9]+$ ]] || die "-i needs a numeric game ID"
# In Termux, install what is missing (each command comes in a package of the same name).
if (( ANDROID )); then
  need=(); for c in curl jq fzf unzip; do command -v "$c" > /dev/null || need+=("$c"); done
  if (( ${#need[@]} )); then
    command -v pkg > /dev/null || die "${need[*]} not installed, and Termux's pkg was not found"
    msg "Installing what erodownloader needs: ${need[*]}"
    pkg install -y "${need[@]}" || die "could not install ${need[*]}; try: pkg upgrade && pkg install ${need[*]}"
  fi
fi
for c in curl jq; do command -v "$c" > /dev/null || die "$c is not installed"; done

if [[ $PLATFORM == android ]]; then FIELD=android_url P=Android; else FIELD=windows_url P=Windows; fi
export API FIELD; export -f link
CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/erodownloader/$PLATFORM.tsv

# Checking every game takes a while, so the result (one line per game: ID, name, file type, genres,
# tags) is cached for a day. Without a cache, -i checks only that one game and writes no cache.
if (( !REFRESH )) && [[ -s $CACHE && -n $(find "$CACHE" -mmin -1440 2> /dev/null) ]]; then
  rows=$(< "$CACHE")
  msg "Using the game list cached at $(date -r "$CACHE" '+%F %R') (-r to check again)"
  [[ -z $ID ]] || awk -F '\t' -v id="$ID" '$1 == id {f = 1} END {exit !f}' <<< "$rows" \
    || die "no game with ID $ID and a $P download in the cached list (-r to check again)"
else
# The catalogue: ID, name, genres and tags of every game.
list=$(curl -fsS --max-time 30 -G "$API/v2/game/list" --data-urlencode lang=en) || die "could not get the game list from EroLabs"
declare -A NAME INFO URL
while IFS=$'\t' read -r id name genres tags; do
  NAME[$id]=$name; INFO[$id]=$genres$'\t'$tags
done < <(jq -r '.data.game[] | [.gameId, .name, ([.gameGenre[]?.name] | join(", ")), ([.gameTags[]?.name] | join(", "))] | @tsv' <<< "$list")
(( ${#NAME[@]} )) || die "the game list from EroLabs is empty"

# Only the game details tell whether there is a download: ask for each game, $JOBS at a time.
if [[ -n $ID ]]; then
  [[ -n ${NAME[$ID]-} ]] || die "no game with ID $ID (see -l)"
  ids=$ID
else
  msg "Checking ${#NAME[@]} games for $P downloads..."
  ids=$(printf '%s\n' "${!NAME[@]}")
fi
while IFS=$'\t' read -r id url; do URL[$id]=$url; done < <(xargs -P "$JOBS" -I{} bash -c 'link "$1"' _ {} <<< "$ids")
[[ -z $ID || -n ${URL[$ID]-} ]] || die "${NAME[$ID]} (ID $ID) has no $P download"
(( ${#URL[@]} )) || die "no game with a $P download found"

# One line per game: ID, name, file type, genres, tags; sorted by name.
rows=$(for id in "${!URL[@]}"; do
  f=${URL[$id]##*/}; f=${f%%\?*}
  printf '%s\t%s\t%s\t%s\n' "$id" "${NAME[$id]}" "${f##*.}" "${INFO[$id]}"
done | sort -t $'\t' -k2,2f)
if [[ -z $ID ]]; then
  mkdir -p "${CACHE%/*}" && printf '%s\n' "$rows" > "$CACHE.tmp" && mv -f "$CACHE.tmp" "$CACHE" \
    || msg "warning: could not write the cache $CACHE"
fi
fi

if (( LIST )); then
  awk -F '\t' '{printf "%5s  %-4s %s\n", $1, $3, $2}' <<< "$rows"
  exit 0
fi

if [[ -z $ID ]]; then
  command -v fzf > /dev/null || die "fzf is not installed (or pick a game with -i ID; -l lists the IDs)"
  # SHELL: fzf runs the preview with $SHELL, which may be fish or zsh.
  pick=$(SHELL=$BASH fzf <<< "$rows" --delimiter='\t' --with-nth=2,3 --query="$QUERY" --select-1 --exit-0 \
      --prompt='game> ' --header='Enter: download   Esc: cancel' \
      --preview='printf "ID:     %s\nType:   %s\nGenres: %s\nTags:   %s\n" {1} {3} {4} {5}' \
      --preview-window=down,5,wrap) && rc=0 || rc=$?
  case $rc in
    0) ID=${pick%%$'\t'*} ;;
    1) die "no game matches \"$QUERY\" (see -l)" ;;
    130) echo "Cancelled."; exit 0 ;;
    *) die "fzf failed (exit $rc)" ;;
  esac
fi

# The link may have changed since the list was cached: always ask for it again.
name=$(awk -F '\t' -v id="$ID" '$1 == id {print $2; exit}' <<< "$rows")
url=$(link "$ID"); url=${url#*$'\t'}
[[ -n $url ]] || die "$name (ID $ID) no longer has a $P download (run with -r to update the list)"
# The link and its file name come from the server: accept only plain https links and names.
[[ $url =~ ^https://[A-Za-z0-9.-]+/[^[:space:]]+$ ]] || die "unexpected download link: $url"
file=${url##*/}; file=${file%%\?*}
[[ $file =~ ^[A-Za-z0-9._-]+$ && $file != .* ]] || die "unexpected file name in the link: $url"
kind=${file##*.}; kind=${kind,,}
[[ $kind == zip || $kind == exe || $kind == apk ]] || die "unsupported download type .$kind: $url"
[[ $kind != zip ]] || command -v unzip > /dev/null || die "unzip is not installed"
size=$(curl -fsSIL --max-time 20 "$url" | tr -d '\r' | awk 'tolower($1) == "content-length:" {n = $2} END {print n}')
[[ $size =~ ^[0-9]+$ ]] || die "could not get the size of $url"

# Install folder: -d, else this folder for an .apk (a single file), for an .exe already saved here, or
# when it is empty (apart from this script and our partial download), else a subfolder named after
# the game. Characters Windows (and so Wine) cannot use are dropped.
folder=$(tr -d '/\\:*?"<>|' <<< "$name" | sed 's/^[ .]*//; s/[ .]*$//')
[[ -n $folder ]] || folder=game-$ID
partname=.$file.part
if [[ -n $DIR ]]; then dest=$(realpath -m -- "$DIR")
elif [[ $kind == apk || ($kind == exe && -f $file) || -z $(find . -mindepth 1 -maxdepth 1 ! -name "$partname" ! -name "${0##*/}" -print -quit) ]]; then dest=$PWD
else dest=$PWD/$folder; fi
part=$dest/$partname

# An .apk or .exe already in the install folder with the same name (which holds the version) and
# size as on the server is used from there without downloading it again.
ready=0
[[ ($kind == apk || $kind == exe) && -f $dest/$file && $(stat -c %s "$dest/$file") == "$size" ]] && ready=1
have=0; [[ -f $part ]] && have=$(stat -c %s "$part")
(( have <= size )) || { rm -f "$part"; have=0; }   # the file on the server changed: start over
(( ready )) && have=$size
free=$(avail "$dest")
echo "Game:  $name (ID $ID)"
if (( ready )); then echo "File:  $file, $(human "$size"), already downloaded: no download needed"
else echo "File:  $file, $(human "$size")$( (( have )) && echo ", $(human "$have") already downloaded" || true)"; fi
echo "Into:  $dest"
echo "Free:  $(human "$free")$([[ $kind == zip ]] && echo " (the zip needs about as much again while it is extracted)" || true)"
(( free >= size - have )) || die "not enough free space for the download"
if (( DRY )); then echo "Dry run (-n): nothing downloaded."; exit 0; fi
if (( ready )) && [[ $kind == exe ]]; then echo "Run $dest/$file with Wine or Proton to install the game."; exit 0; fi
if (( !YES )); then
  ask "$( (( ready )) && echo Install || echo "Download and install")? [Y/n]" y || { echo "Cancelled, nothing changed."; exit 0; }
fi

mkdir -p "$dest"
# On Android keep the CPU awake while downloading and extracting, so the screen can be turned off.
if (( ANDROID )) && command -v termux-wake-lock > /dev/null; then
  termux-wake-lock
  trap '[[ -z $TMPD ]] || rm -rf "$TMPD"; termux-wake-unlock' EXIT
fi
if (( !ready )); then
  if (( have < size )); then
    progress=-s; [[ -t 2 ]] && progress=-#
    curl -fSL "$progress" --retry 3 -C - -o "$part" "$url" || die "download failed; run the same command again to resume"
  fi
  (( $(stat -c %s "$part") == size )) || die "the download has the wrong size; delete $part and try again"
fi

if [[ $kind == exe ]]; then
  mv -f "$part" "$dest/$file"
  echo "Saved the installer: $dest/$file"
  echo "Run it with Wine or Proton to install the game."
elif [[ $kind == apk ]]; then
  if (( ready )); then echo "Using: $dest/$file"
  else mv -f "$part" "$dest/$file"; echo "Saved: $dest/$file"; fi
  if (( ANDROID )); then
    # Open Android's installer, which still asks before installing (also with -y). termux-open hands
    # the file over through Termux's content provider, which works only with allow-external-apps on;
    # without it the installer just shows "There was a problem parsing the package".
    if grep -qsE '^[[:space:]]*allow-external-apps[[:space:]]*=[[:space:]]*true[[:space:]]*$' \
          ~/.termux/termux.properties ~/.config/termux/termux.properties \
        && command -v termux-open > /dev/null \
        && termux-open --content-type application/vnd.android.package-archive "$dest/$file"; then
      # Android blocks it, without telling termux-open, while Termux is not on screen.
      echo "Opened the Android installer. If it did not show up (Termux was in the background), run:"
      echo "  termux-open \"$dest/$file\""
      # termux-open returns at once, so the user says when the install is done; the default keeps the file.
      if ask "When the install is done: delete the .apk? [y/N]" n; then
        rm -f "$dest/$file" && echo "Deleted $dest/$file"
      fi
    else
      echo "Install it with: termux-open \"$dest/$file\""
      echo "(this needs allow-external-apps = true in ~/.termux/termux.properties, then termux-reload-settings)"
    fi
  else
    echo "Install it with: adb install \"$dest/$file\""
  fi
else
  echo "Extracting..."
  extract_zip "$part" "$dest"
  rm -f "$part"
  echo "Installed into $dest"
  find "$dest" -maxdepth 2 -iname '*.exe' -printf '  %P\n' | sort | awk 'NR <= 10'   # not head: with pipefail it can fail the pipe
fi
