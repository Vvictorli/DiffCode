#!/usr/bin/env bash
# 把一个已经发布的 GitHub Release 里的 Windows 和 Linux 安装包放一份到 Cloudflare R2，并写 diffcode/releases/latest.json。
# Windows 和 Linux 版检查更新时先读它（windows/crates/ui/src/app/update.rs），读不到才问 GitHub：有的网络连不上 GitHub，
# 检查更新会报「安全连接失败」，下载也会失败。
#
# 等 windows.yml 和 linux.yml 把文件附到 GitHub Release 上以后再运行：
#
#   release/publish_downloads_r2.sh 0.18.0            下载、校验、上传，最后更新 latest.json
#   DRY_RUN=1 release/publish_downloads_r2.sh 0.18.0  只下载、校验并生成 latest.json，不上传
#
# R2 的桶和 key 用 release/macos/.macos.env 里的那一套；目录是 R2_DOWNLOADS_PREFIX（默认 diffcode/releases），
# 和 Mac 的 Sparkle 更新源分开。

set -euo pipefail

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: $0 <version, e.g. 0.18.0>" >&2; exit 1; }

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-$ROOT_DIR/release/macos/.macos.env}"
DRY_RUN="${DRY_RUN:-0}"
REPO="${REPO:-ihou/DiffCode}"

fail() {
  echo "error: $*" >&2
  exit 1
}

# The same reading as upgrade_macos.sh: what is already set in the environment wins.
load_env_defaults() {
  local env_file="$1" raw_line line key
  [[ -f "$env_file" ]] || return 0
  while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
    line="${raw_line#"${raw_line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      key="${BASH_REMATCH[1]}"
      if [[ -z "${!key+x}" ]]; then
        export "$line"
      fi
    fi
  done < "$env_file"
}

load_env_defaults "$ENV_FILE"

R2_DOWNLOADS_PREFIX="${R2_DOWNLOADS_PREFIX:-diffcode/releases}"
R2_DOWNLOADS_PREFIX="${R2_DOWNLOADS_PREFIX#/}"
R2_DOWNLOADS_PREFIX="${R2_DOWNLOADS_PREFIX%/}"
R2_PUBLIC_BASE_URL="${R2_PUBLIC_BASE_URL:-https://r2-public.nanshanbei.com}"
R2_PUBLIC_BASE_URL="${R2_PUBLIC_BASE_URL%/}"
R2_REGION="${R2_REGION:-auto}"
# The bucket holds other apps' files too: never write at its top.
[[ -n "$R2_DOWNLOADS_PREFIX" ]] || fail "R2_DOWNLOADS_PREFIX is empty"

for tool in gh curl shasum python3; do
  command -v "$tool" >/dev/null || fail "$tool is required"
done
if [[ "$DRY_RUN" != "1" ]]; then
  command -v aws >/dev/null || fail "aws is required"
  [[ -n "${R2_BUCKET:-}" && -n "${R2_ENDPOINT_URL:-}" ]] || fail "R2_BUCKET and R2_ENDPOINT_URL are required ($ENV_FILE)"
  [[ -n "${R2_ACCESS_KEY_ID:-}" ]] && export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
  [[ -n "${R2_SECRET_ACCESS_KEY:-}" ]] && export AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
  [[ -n "${R2_SESSION_TOKEN:-}" ]] && export AWS_SESSION_TOKEN="$R2_SESSION_TOKEN"
  export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-$R2_REGION}"
fi

PACKAGES=(DiffCode-Setup-x64.exe DiffCode-windows-x64.zip DiffCode-linux-x86_64.tar.gz DiffCode-linux-aarch64.tar.gz)
SUMS=(SHA256SUMS-windows.txt SHA256SUMS-linux.txt)
NOTES="$ROOT_DIR/release/github/$VERSION.md"
[[ -f "$NOTES" ]] || fail "missing $NOTES"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "==> Download v$VERSION's Windows and Linux files from GitHub"
patterns=()
for name in "${PACKAGES[@]}" "${SUMS[@]}"; do patterns+=(-p "$name"); done
gh release download "v$VERSION" -R "$REPO" -D "$WORK" "${patterns[@]}"
for name in "${PACKAGES[@]}" "${SUMS[@]}"; do
  [[ -s "$WORK/$name" ]] || fail "v$VERSION has no $name yet: wait for windows.yml and linux.yml"
done

echo "==> Check them against the release's checksums"
(
  cd "$WORK"
  for name in "${PACKAGES[@]}"; do
    expected="$(cat "${SUMS[@]}" | awk -v n="$name" '{ f = $2; sub(/^\*/, "", f) } f == n { print $1 }' | head -1)"
    [[ -n "$expected" ]] || fail "$name is not in ${SUMS[*]}"
    actual="$(shasum -a 256 "$name" | awk '{ print $1 }')"
    [[ "$expected" == "$actual" ]] || fail "$name does not match its checksum"
  done
)

BASE="$R2_PUBLIC_BASE_URL/$R2_DOWNLOADS_PREFIX"
LATEST_URL="$BASE/latest.json"

# A newer release already published there stays: an older one must not take its place.
current="$(curl -sS -L --max-time 20 "$LATEST_URL" 2>/dev/null || true)"
if [[ "${FORCE:-0}" != "1" ]] && python3 - "$current" "$VERSION" <<'PY'
import json, sys
try:
    live = json.loads(sys.argv[1])["version"]
except Exception:
    sys.exit(1)
key = lambda v: [int(p) for p in v.split(".")]
sys.exit(0 if key(live) > key(sys.argv[2]) else 1)
PY
then
  fail "$LATEST_URL already has a newer version (FORCE=1 to publish anyway)"
fi

echo "==> Write latest.json"
python3 - "$VERSION" "$BASE" "$NOTES" "$WORK/latest.json" "${PACKAGES[@]}" <<'PY'
import json, os, re, sys
version, base, notes_path, out, *packages = sys.argv[1:]

def headline(text):
    """A change's bold lead-in from the release notes, as plain words: no links, issue numbers or code marks."""
    text = re.sub(r"\s*[（(]\[#\d+\]\([^)]*\)[）)]", "", text)
    text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", text)
    # The app reads the file without a JSON parser: nothing may need escaping.
    text = text.replace("`", "").replace('"', "").replace("\\", "")
    return text.strip().rstrip(".。").strip()

notes = {"en": [], "zh": []}
language = None
for line in open(notes_path, encoding="utf-8"):
    if line.startswith("### "):
        language = "zh" if re.search(r"[一-鿿]", line) else "en"
        continue
    m = re.match(r"- \*\*(.+?)\*\*", line)
    if m and language:
        notes[language].append(headline(m.group(1)))

latest = {
    "version": version,
    "page": f"https://github.com/ihou/DiffCode/releases/tag/v{version}",
    "files": {name: f"{base}/{version}/{name}" for name in packages},
    # How big each package is, for the app's download progress (#67).
    "sizes": {name: os.path.getsize(os.path.join(os.path.dirname(out), name)) for name in packages},
    "notes_en": notes["en"],
    "notes_zh": notes["zh"],
}
with open(out, "w", encoding="utf-8") as f:
    json.dump(latest, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY
cat "$WORK/latest.json"

content_type() {
  case "$1" in
    *.exe) echo "application/vnd.microsoft.portable-executable" ;;
    *.zip) echo "application/zip" ;;
    *.tar.gz) echo "application/gzip" ;;
    *.txt) echo "text/plain; charset=utf-8" ;;
    *.json) echo "application/json; charset=utf-8" ;;
    *) echo "application/octet-stream" ;;
  esac
}

upload() {
  local file="$1" key="$2" cache="$3"
  local args=(--endpoint-url "${R2_ENDPOINT_URL:-}" s3 cp "$file" "s3://${R2_BUCKET:-}/$key"
    --content-type "$(content_type "$file")" --cache-control "$cache" --region "$R2_REGION")
  if [[ "$DRY_RUN" == "1" ]]; then
    echo "DRY_RUN aws s3 cp $(basename "$file") s3://\$R2_BUCKET/$key"
    return
  fi
  aws "${args[@]}" --only-show-errors
}

echo "==> Upload the files, then latest.json"
for name in "${PACKAGES[@]}" "${SUMS[@]}"; do
  upload "$WORK/$name" "$R2_DOWNLOADS_PREFIX/$VERSION/$name" "public, max-age=31536000, immutable"
done
upload "$WORK/latest.json" "$R2_DOWNLOADS_PREFIX/latest.json" "no-cache"

if [[ "$DRY_RUN" == "1" ]]; then
  echo "==> DRY_RUN: nothing uploaded"
  exit 0
fi

echo "==> Read them back from $BASE"
for name in "${PACKAGES[@]}"; do
  size="$(curl -sS -L --max-time 60 -o /dev/null -w '%{http_code} %{size_download}' "$BASE/$VERSION/$name")"
  [[ "$size" == "200 $(wc -c < "$WORK/$name" | tr -d ' ')" ]] || fail "$BASE/$VERSION/$name answered $size"
done
published="$(curl -sS -L --max-time 20 -H 'Cache-Control: no-cache' "$LATEST_URL")"
[[ "$published" == "$(cat "$WORK/latest.json")" ]] || fail "$LATEST_URL does not show the new latest.json yet"
echo "==> Published v$VERSION to $LATEST_URL"
