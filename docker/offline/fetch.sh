#!/bin/sh
# Fetch ThinkParse offline bundles from a GitHub Release: resumable, retried and
# checksum verified. Run it on the machine that has internet, carry the files to
# the air-gapped host, then continue with load.sh there.
#
# Usage: fetch.sh <tag> [type ...]
#        type: gpu-standard | gpu-basic | cpu | external   (default: all four)
# Options:
#        --dest DIR         where to write (default $DEST_DIR or current dir)
#        --repo owner/name  release repository (default: git remote "origin")
#        --dry-run          resolve and list, transfer nothing
# Env:   GH_HOST (default github.com), MAX_ATTEMPTS per part (default 25)
#
# `gh release download` is deliberately not used: it cannot resume, it does not
# retry, and --skip-existing counts a truncated file as done. Draft releases are
# invisible to anonymous requests, so an authenticated gh is required.

set -eu

ALL_TYPES="gpu-standard gpu-basic cpu external"
MAX_ATTEMPTS=${MAX_ATTEMPTS:-25}

usage() {
	sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 1
}

DEST=${DEST_DIR:-$PWD}
REPO=${REPO:-}
DRY=0
TAG=""
TYPES=""

while [ $# -gt 0 ]; do
	case "$1" in
		-h | --help) usage ;;
		--dest)
			DEST=${2:-}
			shift 2
			;;
		--repo)
			REPO=${2:-}
			shift 2
			;;
		--dry-run)
			DRY=1
			shift
			;;
		-*)
			echo "unknown option: $1" >&2
			usage
			;;
		*)
			if [ -z "$TAG" ]; then
				TAG=$1
			else
				TYPES="$TYPES $1"
			fi
			shift
			;;
	esac
done

if [ -z "$TAG" ]; then
	usage
fi
TYPES=${TYPES# }
if [ -z "$TYPES" ]; then
	TYPES=$ALL_TYPES
fi

for dep in gh curl; do
	if ! command -v "$dep" >/dev/null 2>&1; then
		echo "$dep is required but not on PATH" >&2
		exit 1
	fi
done
TOKEN=$(gh auth token 2>/dev/null || true)
if [ -z "$TOKEN" ]; then
	echo "no gh token; run 'gh auth login' first" >&2
	exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
	SHA256="sha256sum"
else
	SHA256="shasum -a 256"
fi

if [ -z "$REPO" ]; then
	REPO=$(git remote get-url origin 2>/dev/null |
		sed -E 's#^.*[/:]([^/]+/[^/.]+)(\.git)?$#\1#' || true)
fi
case "$REPO" in
	*/*) : ;;
	*)
		echo "cannot infer owner/name from the origin remote; pass --repo owner/name" >&2
		exit 1
		;;
esac

GH=${GH_HOST:-github.com}
GH=${GH#api.}
API=https://api.$GH

mkdir -p "$DEST"

# The tags endpoint hides draft releases, so look the release up by listing.
set -- $(gh api "repos/$REPO/releases" --paginate \
	--jq ".[] | select(.tag_name == \"$TAG\") | \"\(.id) \(.draft)\"" | head -1)
if [ $# -lt 2 ]; then
	echo "release $TAG not found on $REPO; check --repo" >&2
	exit 1
fi
RID=$1

LIST=$(mktemp)
trap 'rm -f "$LIST"' EXIT INT TERM
gh api "repos/$REPO/releases/$RID/assets" --paginate \
	--jq '.[] | "\(.name) \(.size) \(.id)"' >"$LIST"

echo "release : $REPO $TAG (draft=$2)"
echo "dest    : $DEST"

signed_url() {
	curl -fsSI -o /dev/null -w '%{redirect_url}' \
		-H "Authorization: token $TOKEN" \
		-H "Accept: application/octet-stream" \
		"$API/repos/$REPO/releases/assets/$1"
}

size_of() {
	if [ -f "$1" ]; then
		wc -c <"$1" | tr -d ' '
	else
		echo 0
	fi
}

# download ID NAME WANT_SIZE — resumes across breaks; the caller checks hashes.
download() {
	id=$1
	name=$2
	want=$3
	out="$DEST/$name"
	have=$(size_of "$out")
	if [ "$have" = "$want" ]; then
		echo "  ok      $name"
		return 0
	fi
	if [ "$have" -gt "$want" ]; then
		echo "  restart $name (local $have > remote $want)"
		rm -f "$out"
		have=0
	fi
	if [ "$DRY" = 1 ]; then
		echo "  dry     $name $have/$want"
		return 0
	fi
	echo "  get     $name from $have"
	attempt=1
	while [ "$have" != "$want" ]; do
		if ! loc=$(signed_url "$id") || [ -z "$loc" ]; then
			echo "  could not resolve the download URL for $name" >&2
			exit 1
		fi
		# -C - continues at the current file size; --retry covers short blips,
		# this loop covers a connection that dies and cannot be retried in-call.
		curl -fL -C - --retry 5 --retry-delay 3 --retry-all-errors \
			-o "$out" "$loc" || true
		have=$(size_of "$out")
		if [ "$have" = "$want" ]; then
			break
		fi
		if [ "$have" -gt "$want" ]; then
			rm -f "$out"
			have=0
		fi
		attempt=$((attempt + 1))
		if [ "$attempt" -gt "$MAX_ATTEMPTS" ]; then
			echo "gave up on $name after $((attempt - 1)) attempts ($have/$want bytes)" >&2
			exit 1
		fi
		echo "  resume  $name at $have/$want (attempt $attempt)"
		sleep 3
	done
}

check() { # sums file, relative to $DEST
	(cd "$DEST" && $SHA256 -c "$1") 2>/dev/null
}

MISSING=""
for type in $TYPES; do
	base="thinkparse-offline-$TAG-$type.tar.gz"
	echo
	echo "== $type"

	sums=$(awk -v b="$base" '$1 == b".SHA256SUMS" {print $2" "$3}' "$LIST")
	if [ -z "$sums" ]; then
		echo "  no $base assets on $REPO" >&2
		MISSING="$MISSING $type"
		continue
	fi
	set -- $sums
	download "$2" "$base.SHA256SUMS" "$1"
	for extra in sha256 MANIFEST.txt build.log; do
		row=$(awk -v b="$base" -v e="$extra" '$1 == b"."e {print $2" "$3}' "$LIST")
		if [ -n "$row" ]; then
			set -- $row
			download "$2" "$base.$extra" "$1"
		fi
	done

	parts=$(awk -v b="$base" '$1 ~ b"\\.part-" {print $1" "$2" "$3}' "$LIST")
	if [ -z "$parts" ]; then
		echo "  no parts listed for $type" >&2
		exit 1
	fi
	nparts=$(printf '%s\n' "$parts" | grep -c .)
	while IFS= read -r row; do
		set -- $row
		download "$3" "$1" "$2"
	done <<EOF
$parts
EOF

	if [ "$DRY" = 1 ]; then
		continue
	fi

	# Size agreement is not proof; the checksums are. One repair round, then stop.
	if ! check "$base.SHA256SUMS" >/dev/null; then
		echo "  checksum mismatch for $type parts, re-downloading once" >&2
		while IFS= read -r row; do
			set -- $row
			rm -f "$DEST/$1"
			download "$3" "$1" "$2"
		done <<EOF
$parts
EOF
		if ! check "$base.SHA256SUMS"; then
			echo "  $type is corrupt after repair; re-run fetch.sh" >&2
			exit 1
		fi
	fi
	echo "  verified $nparts part(s)"

	# With a single part the part IS the archive, so the whole-archive hash
	# can be checked here instead of waiting for the target host to merge.
	if [ "$nparts" = 1 ]; then
		part=$(printf '%s\n' "$parts" | awk '{print $1}')
		actual=$(cd "$DEST" && $SHA256 "$part" | awk '{print $1}')
		expected=$(cut -d' ' -f1 "$DEST/$base.sha256")
		if [ "$actual" = "$expected" ]; then
			echo "  whole archive hash matches $base.sha256"
		else
			echo "  whole archive hash does NOT match $base.sha256" >&2
			exit 1
		fi
	fi
done

if [ -n "$MISSING" ]; then
	echo "no such bundle type(s) on $REPO $TAG:$MISSING" >&2
	echo "available: $ALL_TYPES" >&2
	exit 1
fi

if [ "$DRY" = 1 ]; then
	exit 0
fi

cat <<EOF

Files are in: $DEST

On the target host (linux/amd64, >=25GB free disk):
  cat $base.part-* > $base        # skip if there is only one part
  sha256sum -c $base.sha256
  tar xzf $base && cd ${base%.tar.gz}
  sh load.sh                      # verifies images.tar, then docker load
  cp .env.example .env            # set POSTGRES_PASSWORD
  make compose-up-offline ENGINE=<profiles from MANIFEST.txt>

Carry the parts, not the merged archive, if the medium is FAT32 (4GB per file).
EOF
