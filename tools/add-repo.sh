#!/usr/bin/env bash
# add-repo.sh
set -euo pipefail

# === functions ===
usage() {
  echo "Usage: $0 <github-repo-or-readme-url>"
  echo "Add a project from its Markdown README to the top of Artifacts Shelf."
}

error() {
  echo "Error: $*" >&2
  exit 2
}

download() {
  curl --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --globoff --output "$2" --write-out '%{http_code}' "$1"
}

read_intro() {
  awk '
    { sub(/\r$/, "") }
    /^[[:space:]]*<!--/ {
      comment = ($0 !~ /-->/)
      next
    }
    comment {
      if (/-->/) comment = 0
      next
    }
    /^# / {
      if (title != "") exit
      title = $0
      next
    }
    title == "" { next }
    /^##+[[:space:]]/ { exit }
    {
      sub(/^[[:space:]]+/, "")
      sub(/[[:space:]]+$/, "")
    }
    /^[[:space:]]*$/ { if (description != "") end_description = 1; next }
    /^!\[/ || /^\[!\[/ {
      if (/shields\.io\/|badgen\.net\/|\/actions\/workflows\/.*\/badge\.svg/) {
        badges = badges (badges != "" && NR > last_badge + 1 ? "\n" : "") $0 "\n"
        last_badge = NR
      } else if (banner == "" && match($0, /!\[[^]]*\]\([^)]+\)/)) {
        banner = substr($0, RSTART, RLENGTH)
        sub(/^!\[[^]]*\]\(/, "", banner)
        sub(/\)$/, "", banner)
        sub(/[[:space:]]+".*"$/, "", banner)
        sub(/^</, "", banner)
        sub(/>$/, "", banner)
      }
      if (description != "") end_description = 1
      next
    }
    /^<img[[:space:]]/ {
      if (banner == "" && match($0, /src="[^"]+"/))
        banner = substr($0, RSTART + 5, RLENGTH - 6)
      if (description != "") end_description = 1
      next
    }
    /^\[[^]]+\]\([^)]+\)([[:space:]]*\|.*)?$/ || /^<[^>]*>$/ {
      if (description != "") end_description = 1
      next
    }
    !end_description {
      description = description (description == "" ? "" : " ") $0
    }
    END {
      print title
      print banner
      print description
      printf "%s", badges
    }
  ' "$1"
}

insert_card() {
  local shelf_readme="$1"
  shift
  {
    # Keep the shelf introduction before the first project.
    awk '/^# / && ++headings == 2 { exit } { print }' "$shelf_readme"
    printf '%s\n\n![%s](assets/%s)\n\n' "$1" "${1#\# }" "$asset"
    if (( $# > 2 )); then
      printf '%s\n' "${@:3}"
      printf '\n'
    fi
    printf '[GitHub](%s)\n\n%s\n\n\n\n' "$repo_url" "$2"
    awk '/^# / && ++headings == 2 { projects = 1 } projects' "$shelf_readme"
  } > "$draft/$shelf_readme"
}

# === help ===
if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
  usage
  exit 0
fi

# === variables ===
url="${1:-}"
url="${url%%[#?]*}"
url="${url%/}"
shelf_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
repo_pattern='([A-Za-z0-9-]+/[A-Za-z0-9_.-]+)'

# === checks ===
if [[ $# -ne 1 ]]; then
  usage >&2
  error "Expected one GitHub URL"
fi
command -v curl >/dev/null || error "curl is required"

if [[ "$url" =~ ^https://github\.com/$repo_pattern$ ]]; then
  slug="${BASH_REMATCH[1]%.git}"
  source_root="https://raw.githubusercontent.com/$slug/HEAD"
  readme_url="$source_root/README.md"
elif [[ "$url" =~ ^https://github\.com/$repo_pattern/blob/([^/]+)/(.+\.[mM][dD])$ ||
        "$url" =~ ^https://raw\.githubusercontent\.com/$repo_pattern/([^/]+)/(.+\.[mM][dD])$ ]]; then
  slug="${BASH_REMATCH[1]}"
  source_root="https://raw.githubusercontent.com/$slug/${BASH_REMATCH[2]}"
  readme_url="$source_root/${BASH_REMATCH[3]}"
else
  error "Expected a GitHub repository or Markdown README URL"
fi
repo_url="https://github.com/$slug"
repo_name="${slug#*/}"
[[ "$repo_name" =~ ^[A-Za-z0-9_-][A-Za-z0-9_.-]*$ ]] || error "Invalid repository name"

# === main ===
cd -- "$shelf_dir"
draft=".add-repo.lock"
mkdir -- "$draft" || error "Cannot create $draft"
trap 'rm -rf -- "$draft"' EXIT

if grep -Fqi "($repo_url)" README.md && grep -Fqi "($repo_url)" README.ru.md; then
  echo "Already on the shelf: $repo_url"
  exit 0
fi

status=$(download "$readme_url" "$draft/source.md")
[[ "$status" == 200 ]] || error "Cannot download $readme_url (HTTP $status)"
read_intro "$draft/source.md" > "$draft/intro"
mapfile -t intro < "$draft/intro"
[[ -n "${intro[0]}" && -n "${intro[1]}" && -n "${intro[2]}" ]] ||
  error "README must have a title, banner and description before the first subsection"

banner="${intro[1]}"
case "$banner" in
  https://*) banner_url="$banner" ;;
  /*) banner_url="$source_root$banner" ;;
  *) banner_url="${readme_url%/*}/$banner" ;;
esac
banner_path="${banner%%[#?]*}"
extension="${banner_path##*.}"
case "${extension,,}" in
  avif|gif|jpeg|jpg|png|svg|webp) asset="$repo_name.${extension,,}" ;;
  *) error "Unsupported banner file extension: $banner" ;;
esac

status=$(download "$banner_url" "$draft/banner")
[[ "$status" == 200 && -s "$draft/banner" ]] ||
  error "Cannot download banner from $banner_url (HTTP $status)"
if [[ -e "assets/$asset" ]]; then
  cmp -s -- "$draft/banner" "assets/$asset" || error "Banner already exists: assets/$asset"
fi

if ! grep -Fqi "($repo_url)" README.md; then
  insert_card README.md "${intro[0]}" "${intro[2]}" "${intro[@]:3}"
fi
if ! grep -Fqi "($repo_url)" README.ru.md; then
  ru_url="${readme_url%/*}/README.ru.md"
  status=$(download "$ru_url" "$draft/source.ru.md")
  case "$status" in
    200)
      read_intro "$draft/source.ru.md" > "$draft/intro.ru"
      mapfile -t ru < "$draft/intro.ru"
      [[ -n "${ru[0]}" && -n "${ru[2]}" ]] ||
        error "Russian README must have a title and description before the first subsection"
      ;;
    404) ru=("${intro[@]}") ;;
    *) error "Cannot download $ru_url (HTTP $status)" ;;
  esac
  insert_card README.ru.md "${ru[0]}" "${ru[2]}" "${intro[@]:3}"
fi

if [[ ! -e "assets/$asset" ]]; then
  mv -- "$draft/banner" "assets/$asset"
fi
for shelf_readme in README.md README.ru.md; do
  if [[ -f "$draft/$shelf_readme" ]]; then
    mv -- "$draft/$shelf_readme" "$shelf_readme"
  fi
done
echo "Added $repo_url to Artifacts Shelf"
