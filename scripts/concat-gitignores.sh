#!/usr/bin/env bash

set -euo pipefail # Exit on errors, unbound vars, and failed pipelines

SCRIPT_NAME=$(basename "$0")
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)

usage() {
  cat << EOF
Usage: $SCRIPT_NAME [--output <output_file>] [--custom <custom_file>] [<input_file>]

Concatenate multiple .gitignore templates into a single file by fetching URLs from
stdin, a file, or the template list beside this script.

Inputs:
  stdin            Read URLs from standard input when piped or redirected.
  <input_file>     Optional file containing one URL per line. Supports section headers
                   with lines starting "## ". Defaults to gitignore-templates.txt beside
                   this script, in the same format. A single argument ending with
                   /.gitignore (e.g. my-project/.gitignore) is treated as the output
                   path (relative to repo root) and the default list is used.

Options:
  --output <file>  Destination file name. Defaults to .gitignore.
  --custom <file>  Repository-specific patterns to append verbatim after the
                   fetched templates. Defaults to custom.gitignore beside this
                   script, and is skipped without error when absent.
  -h, --help       Show this help message and exit.

Examples:
  cat urls.txt | $SCRIPT_NAME
  cat urls.txt | $SCRIPT_NAME --output custom.output.gitignore
  $SCRIPT_NAME
  $SCRIPT_NAME urls.txt
  $SCRIPT_NAME urls.txt --output custom.output.gitignore
  $SCRIPT_NAME my-project/.gitignore
  $SCRIPT_NAME --custom other-patterns.gitignore
EOF
  exit "${1:-0}"
}

OUTPUT_FILE=".gitignore"
INPUT_FILE=""
TEMPLATES_FILE="$SCRIPT_DIR/gitignore-templates.txt"
CUSTOM_FILE="$SCRIPT_DIR/custom.gitignore"

ENTRIES=()
URLS=()

add_entry() {
  local line="$1"
  local trimmed="$line"
  trimmed="${trimmed#"${trimmed%%[![:space:]]*}"}"
  trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
  [[ -z $trimmed ]] && return 0
  if [[ $trimmed == "## "* ]]; then
    ENTRIES+=("$trimmed")
  elif [[ $trimmed == \#* ]]; then
    return 0
  else
    ENTRIES+=("$trimmed")
    URLS+=("$trimmed")
  fi
}

parse_input_stream() {
  local line=""
  while IFS= read -r line || [[ -n $line ]]; do
    add_entry "$line"
  done
}

# Parse arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output)
      if [[ -z ${2:-} ]]; then
        echo "Error: --output requires a file name." >&2
        usage 1
      fi
      OUTPUT_FILE="$2"
      shift 2
      ;;
    --custom)
      if [[ -z ${2:-} ]]; then
        echo "Error: --custom requires a file name." >&2
        usage 1
      fi
      CUSTOM_FILE="$2"
      shift 2
      ;;
    -h | --help)
      usage 0
      ;;
    --*)
      echo "Unknown option: $1" >&2
      usage 1
      ;;
    *)
      if [[ -z $INPUT_FILE ]]; then
        INPUT_FILE="$1"
        shift
      else
        echo "Error: Multiple input files specified: '$INPUT_FILE' and '$1'" >&2
        usage 1
      fi
      ;;
  esac
done

# If the only positional argument looks like an output path (e.g. my-project/.gitignore),
# treat it as --output and use the default list. Resolve relative to repo root (parent of
# script dir) so the same path is used regardless of current working directory.
if [[ -n $INPUT_FILE && $INPUT_FILE == */.gitignore ]]; then
  OUTPUT_FILE="$REPO_ROOT/$INPUT_FILE"
  INPUT_FILE=""
fi

# Determine the source of URLs.
# Priority: explicit input file > stdin (pipe or redirection) > the default list.
if [[ -n $INPUT_FILE ]]; then
  if [[ -f $INPUT_FILE ]]; then
    parse_input_stream < "$INPUT_FILE"
  else
    echo "Input file not found: $INPUT_FILE" >&2
    exit 1
  fi
elif [ -p /dev/stdin ] || [ -f /dev/stdin ]; then
  parse_input_stream
elif [[ -f $TEMPLATES_FILE ]]; then
  parse_input_stream < "$TEMPLATES_FILE"
else
  echo "No input given and no template list at $TEMPLATES_FILE" >&2
  exit 1
fi

if [[ ${#URLS[@]} -eq 0 ]]; then
  echo "No URLs provided." >&2
  exit 1
fi

# Read the repository-specific patterns up front so the generated header and the
# appended block agree on whether there are any.
CUSTOM_CONTENT=""
CUSTOM_BANNER_LINE=""
if [[ -f $CUSTOM_FILE ]]; then
  # Leading blank lines are dropped here and trailing ones by the command
  # substitution, so the block is separated from the patterns above it by exactly
  # one blank line however the file happens to be spaced.
  CUSTOM_CONTENT=$(awk '
    { gsub(/\r$/, ""); gsub(/[ \t]+$/, "") }
    !seen && $0 == "" { next }
    { seen = 1; print }
  ' "$CUSTOM_FILE")
fi

if [[ -n $CUSTOM_CONTENT ]]; then
  # Shown relative to the repo root when possible: this line is committed, and an
  # absolute path would bake one checkout's location into every copy.
  CUSTOM_FILE_DISPLAY="$CUSTOM_FILE"
  case "$CUSTOM_FILE_DISPLAY" in
    "$REPO_ROOT"/*) CUSTOM_FILE_DISPLAY="${CUSTOM_FILE_DISPLAY#"$REPO_ROOT"/}" ;;
  esac
  CUSTOM_BANNER_LINE="# Plus local patterns from $CUSTOM_FILE_DISPLAY"
elif [[ -f $CUSTOM_FILE ]]; then
  echo "Custom patterns file is empty, skipping: $CUSTOM_FILE"
else
  echo "No custom patterns file, skipping: $CUSTOM_FILE"
fi

# Calculate the length of the longest header line (for ruler)
MAX_HEADER_LINE_LENGTH=0
for entry in "${ENTRIES[@]}"; do
  if [[ $entry == "## "* ]]; then
    HEADER_LINE="# ${entry#\#\# }"
  else
    HEADER_LINE="# - $entry"
  fi
  if [[ ${#HEADER_LINE} -gt $MAX_HEADER_LINE_LENGTH ]]; then
    MAX_HEADER_LINE_LENGTH=${#HEADER_LINE}
  fi
done
if [[ ${#CUSTOM_BANNER_LINE} -gt $MAX_HEADER_LINE_LENGTH ]]; then
  MAX_HEADER_LINE_LENGTH=${#CUSTOM_BANNER_LINE}
fi

# Create the comment header
HEADER_LENGTH=$MAX_HEADER_LINE_LENGTH
HEADER=$(printf '#%.0s' $(seq 1 "$HEADER_LENGTH"))

OUTPUT_DIR=$(dirname "$OUTPUT_FILE")
if [[ ! -d $OUTPUT_DIR ]]; then
  mkdir -p "$OUTPUT_DIR" || {
    echo "Error: cannot create directory '$OUTPUT_DIR' for output file." >&2
    exit 1
  }
fi

{
  echo "$HEADER"
  echo "# This .gitignore is composed of the following templates (retrieved $(date +%Y-%m-%d)):"
  for entry in "${ENTRIES[@]}"; do
    if [[ $entry == "## "* ]]; then
      echo "# ${entry#\#\# }"
    else
      echo "# - $entry"
    fi
  done
  [[ -n $CUSTOM_BANNER_LINE ]] && echo "$CUSTOM_BANNER_LINE"
  echo "$HEADER"
  echo ""
} > "$OUTPUT_FILE"

echo "Initialized output file with header: $OUTPUT_FILE"

# Convert blob URL to raw URL if needed (user-supplied input may use blob format)
to_raw_url() {
  local u="$1"
  if [[ $u == *"/blob/"* ]]; then
    echo "$u" | sed 's|github.com|raw.githubusercontent.com|; s|/blob||'
  else
    echo "$u"
  fi
}

# Loop through URLs
for url in "${URLS[@]}"; do
  echo "Processing URL: $url"

  RAW_URL=$(to_raw_url "$url")
  if [[ $url != "$RAW_URL" ]]; then
    echo "Converted to raw URL: $RAW_URL"
  fi

  # Extract the filename (e.g., Python.gitignore)
  FILENAME=$(basename "$url")

  # Calculate dynamic block length
  PREFACE_LENGTH=$((${#FILENAME} + 4)) # Length of " # FILENAME # "
  PREFACE=$(printf '#%.0s' $(seq 1 $PREFACE_LENGTH))

  # Preface block
  {
    echo "$PREFACE"
    echo "# $FILENAME #"
    echo "$PREFACE"
    echo ""
  } >> "$OUTPUT_FILE"

  # Fetch content (curl -f: fail on HTTP 4xx/5xx)
  TMP_CURL=$(mktemp)
  if ! curl -f -s "$RAW_URL" -o "$TMP_CURL"; then
    rm -f "$TMP_CURL"
    echo "Failed to fetch: $RAW_URL" >&2
    exit 1
  fi
  # macOS.gitignore encodes the CR-suffixed "Icon" file as the bracket class
  # `Icon[\r]` (a literal CR inside `[...]`). Stripping CR only at end-of-line
  # leaves the empty class `Icon[]`, which git matches literally, so collapse
  # the class before the end-of-line strip.
  CONTENT=$(awk '{ gsub(/\[\r\]/, ""); gsub(/\r$/, ""); gsub(/[ \t]+$/, ""); print }' "$TMP_CURL")
  rm -f "$TMP_CURL"

  if [[ -z $CONTENT ]]; then
    echo "Empty content from: $RAW_URL" >&2
    exit 1
  fi

  # Reject HTML (e.g. GitHub error page)
  content_prefix="${CONTENT:0:256}"
  if [[ $content_prefix =~ ^[[:space:]]*\<\![[:space:]]*[Dd][Oo][Cc][Tt][Yy][Pp][Ee] ]] ||
    [[ $content_prefix =~ ^[[:space:]]*\<[Hh][Tt][Mm][Ll] ]]; then
    echo "Received HTML instead of gitignore content from: $RAW_URL" >&2
    exit 1
  fi

  echo "Appending content from: $RAW_URL"
  printf '%s\n' "$CONTENT" >> "$OUTPUT_FILE"
  printf '\n# End of %s\n\n' "$url" >> "$OUTPUT_FILE"
done

# Normalize line endings in the final output file
NORMALIZE_TMP=$(mktemp)
tr -d '\r' < "$OUTPUT_FILE" > "$NORMALIZE_TMP" || {
  rm -f "$NORMALIZE_TMP"
  exit 1
}
mv "$NORMALIZE_TMP" "$OUTPUT_FILE"

ensure_single_trailing_newline() {
  local file="$1"
  if command -v perl > /dev/null 2>&1; then
    # collapse any trailing blank lines into exactly one newline
    perl -0777 -pi -e 's/\n*\z/\n/' "$file"
  else
    # Command substitution strips trailing newlines; print one newline back.
    local content
    content=$(< "$file")
    printf '%s\n' "$content" > "$file"
  fi
}

ensure_single_trailing_newline "$OUTPUT_FILE"

cat >> "$OUTPUT_FILE" << 'EOF'

.claude/settings.local.json
.delete-me/
.playwright-mcp/

!src/*/bin
!src/*/bin/**
src/*/bin/**/__pycache__/
src/*/bin/**/*.py[cod]

!.gitkeep
EOF

if [[ -n $CUSTOM_CONTENT ]]; then
  printf '\n%s\n' "$CUSTOM_CONTENT" >> "$OUTPUT_FILE"
  echo "Appended custom patterns from: $CUSTOM_FILE"
fi

ensure_single_trailing_newline "$OUTPUT_FILE"

echo "Combined .gitignore created as $OUTPUT_FILE"
