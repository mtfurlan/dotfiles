#!/bin/bash
set -euo pipefail

h ()
{
    if [ $# != 0 ]; then
        exec >&2 # redirect everything to stderr
        echo "$*"
    fi

    cat <<EOF
Usage: $(basename "${BASH_SOURCE[0]}") [OPTION]... <input mp3s>
  create audiobook m4b from mp3s
  TODO: will otuput in the current dir
Available options:
  -t, --title=TITLE         title of book
  -a, --author=AUTHOR       author of book
  -c, --chapter-from-title  read chapter from title, don't just use number
  -y, --yes                 don't confirm
  -n, --dry-run             don't do anything just print stuff
  -v, --verbose[=N]         Increase verbosity, or set it to N
  -q, --quiet               Set verbosity to 0
  -h, --help                Display this help and exit
EOF

    exit $(( $# != 0 ))
}

msg() { >&2 printf '%s\n' "$*"; }
die() {
    msg "[${FUNCNAME[1]}:${BASH_LINENO[0]}] ${1-}"
    exit "${2:-1}"
}

verbosity=0
logLevelGE()
{
    (( ${verbosity:-0} >= ${1:?must pass log level} ))
}

log()
{
    if logLevelGE "${1:?must pass log level}"; then
        shift
        msg "$@"
    fi
}


# ffmpeg can take input list of "file $file"
inputMP3File()
{
    for f in "$@"; do
        echo "file '$(realpath "$f")'"
    done
}

generate_metadata()
{
    local title=$1
    local author=$2
    local date=$3
    local chapterTitles=$4
    shift 4
    local mp3s=("$@")
    local duration duration_ms end_time


    echo ";FFMETADATA1"
    echo "title=$title"
    echo "artist=$author"
    echo "album_artist=$author"
    echo "album=$title"
    echo "date=$date"

    local index=1
    local start_time=0

    for file in "${mp3s[@]}"; do
        duration=$(ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 "$file" 2>/dev/null)
        duration_ms=$(echo "$duration * 1000" | bc)

        end_time=$(echo "$start_time + $duration_ms" | bc)
        metadataJson=$( ffprobe -loglevel error \
                    -show_entries stream_tags:format_tags \
                    -of json \
                    "$file" 2>/dev/null \
                    | jq '.format.tags')


        echo ""
        echo "[CHAPTER]"
        echo "TIMEBASE=1/1000"
        echo "START=$start_time"
        echo "END=$end_time"
        if [ "$chapterTitles" = true ]; then
            jq -r \
                '"title=\(.title)"' <<< "$metadataJson"
        else
            echo "title=Chapter $index"
        fi
    if [[ -z "$author" ]]; then
        author=$()
    fi

        start_time=$end_time
        index=$((index + 1))
    done
}

if ! PARSED_ARGS=$(getopt -o t:a:cnvqh --long title:,author:,chapter-from-title,dry-run,verbose::,quiet,help -n "$0" -- "$@") ; then
    h "getopt issue ^"
fi
eval set -- "$PARSED_ARGS"

dry=false
title=
author=
date=
chapterTitles=false
y=false
while true ; do
    case "$1" in
        -t|--title) title=$2; shift 2 ;;
        -a|--author) author=$2; shift 2 ;;
        -c|--chapter-from-title) chapterTitles=true; shift ;;
        -v) verbosity=$((verbosity+1)); shift ;;
        -n|--dry-run) dry=true; shift ;;
        -y|--yes) y=true; shift ;;
        --verbose)
            if [[ -z "$2" ]]; then verbosity=$((verbosity+1))
            elif [[ "$2" =~ ^[0-9]+$ ]]; then verbosity=$((10#$2))
            else h "verbosity must be numeric, got '$2'"
            fi; shift 2 ;;
        -q|--quiet) verbosity=0; shift ;;
        -h|--help) h ;;
        --) shift ; break ;;
        *) die "issue parsing args, unexpected argument '$1'!" ;;
    esac
done

    mp3s=("$@")

if ((${#mp3s[@]} == 0)); then
    die "need mp3s" 2
fi

tempDir=$(mktemp -dt tmp.audiobook.XXXXXX)
trap 'rm -rf "$tempDir"' EXIT

metadataJson=$( ffprobe -loglevel error \
            -show_entries stream_tags:format_tags \
            -of json \
            "${mp3s[0]}" 2>/dev/null \
            | jq '.format.tags')

if [[ -z "$author" ]]; then
    author=$(jq -r .artist <<< "$metadataJson")
fi
if [[ -z "$title" ]]; then
    title=$(jq -r .album <<< "$metadataJson")
fi
if [[ -z "$date" ]]; then
    date=$(jq -r .date <<< "$metadataJson")
fi


outputFile="$title.m4b"
if exiftool "${mp3s[0]}" | grep -qi vbr; then
    die "mp3s are vbr, update script to handle"
fi
bitrate=$(ffprobe -v error -select_streams a:0 \
    -show_entries stream=bit_rate -of default=noprint_wrappers=1:nokey=1 \
    "${mp3s[0]}" \
    2>/dev/null)
inputMP3File "${mp3s[@]}" > "$tempDir/fileList"
generate_metadata "$title" "$author" "$date" "$chapterTitles" "${mp3s[@]}" > "$tempDir/metadata"

#    ffmpeg -f concat -safe 0 -i "$temp_list" -c copy "$temp_mp3"
#    ffmpeg -i "$temp_mp3" -c:a aac -b:a 64k "$temp_m4b"
#    ffmpeg -i "$temp_m4b" -i "$metadata_file" -map_metadata 1 -c copy "$output_file"
#

if logLevelGE 1; then
    echo "input files: (truncated)"
    head -n5 "$tempDir/fileList"
    echo "metadata: (truncated)"
    head -n15 "$tempDir/metadata"
fi
echo "author: $author"
echo "title: $title"
echo "date: $date"
echo -n "first chapter title: "
grep "title" "$tempDir/metadata" | head -n2 | tail -n1 | sed 's/title=//'
echo "output: $outputFile"

# using a compiled ffmpeg for libfdk_aac support
ffmpeg=~/src/ffmpeg/ffmpeg/ffmpeg
args=( -f concat -safe 0
    -i "$tempDir/fileList"
    -i "$tempDir/metadata"
    -map 0:a -map_metadata 1
    -c:a libfdk_aac
    -b:a "$bitrate"
    "$outputFile"
)

if [ "$dry" = true ]; then
    echo "$ffmpeg" "${args[*]}"
    exit 0
fi

if [ "$y" != true ]; then
    read -r -p "look good? [Y/n] " response
    case "${response,,}" in
        n|no)
            exit 0
            ;;
        y|yes|'')
            ;;
        *)
            die "unknown input"
            ;;
    esac
fi
rm -f "$outputFile"
"$ffmpeg" "${args[@]}"
