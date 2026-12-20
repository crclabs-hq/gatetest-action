#!/usr/bin/env bash
# Install the pinned, compiled @gatetest/cli from npm and verify it.
#
# stdout: the absolute path of the CLI entry file (and nothing else).
# stderr: the log. Exit 0 = installed and verified. Exit 3 = NOT CHECKED:
# the CLI was not installed or could not be verified, so no gate ran.
#
# Verification, in order:
#   1. cli-package-lock.json must exist and pin @gatetest/cli at the pinned
#      version with the sha512 in cli-integrity.txt. Absent or different is
#      NOT CHECKED, so the CLI and every dependency come from that lockfile.
#   2. `npm ci --ignore-scripts` installs exactly that lockfile.
#   3. `npm audit signatures` must pass (registry signatures).
# A `cli-version` override cannot match the pin, so it installs fresh and only
# step 3 covers it, and the log says so.
set -uo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

not_checked() {
  echo "::error title=GateTest not checked::$1" >&2
  echo "NOT CHECKED: $1 No gate ran." >&2
  exit 3
}

read_trimmed() { if [ -r "$1" ]; then tr -d ' \r\n' < "$1"; fi; }

PINNED="$(read_trimmed "$ACTION_DIR/cli-version.txt")"
WANT="$(read_trimmed "$ACTION_DIR/cli-integrity.txt")"
VERSION="${GT_CLI_VERSION:-$PINNED}"

[ -n "$PINNED" ] || not_checked "cli-version.txt is missing or empty."
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ || "$VERSION" = "latest" ]]; then
  not_checked "cli-version '$VERSION' is not an exact version or 'latest'."
fi

PINNED_RUN=0
if [ "$VERSION" = "$PINNED" ]; then
  PINNED_RUN=1
  case "$WANT" in
    sha512-*) ;;
    *) not_checked "cli-integrity.txt is missing or is not a sha512 value, so the pinned CLI cannot be verified." ;;
  esac
else
  echo "::warning title=GateTest CLI override::cli-version '$VERSION' differs from the pinned $PINNED: only registry signatures are verified, not the release pin." >&2
fi

DIR="${RUNNER_TEMP:-$(mktemp -d)}/gatetest-cli"
rm -rf "$DIR"
mkdir -p "$DIR" || not_checked "cannot create $DIR."
cd "$DIR" || not_checked "cannot enter $DIR."
printf '%s\n' '{"name":"gatetest-action-cli","private":true}' > package.json

if [ "$PINNED_RUN" -eq 1 ]; then
  LOCK="$ACTION_DIR/cli-package-lock.json"
  [ -f "$LOCK" ] || not_checked "cli-package-lock.json is missing, so the pinned CLI's dependencies cannot be verified."
  LOCKED="$(node -e 'const l=require(process.argv[1]);const e=(l.packages||{})["node_modules/@gatetest/cli"]||{};const r=(l.packages||{})[""]||{};process.stdout.write([e.version||"",e.integrity||"",((r.dependencies||{})["@gatetest/cli"])||""].join(" "))' "$LOCK" 2>/dev/null)"
  [ "$LOCKED" = "$VERSION $WANT $VERSION" ] || not_checked "cli-package-lock.json does not pin @gatetest/cli@$VERSION with the integrity in cli-integrity.txt."
  printf '{"name":"gatetest-action-cli","private":true,"dependencies":{"@gatetest/cli":"%s"}}\n' "$VERSION" > package.json
  cp "$LOCK" package-lock.json || not_checked "cannot copy cli-package-lock.json."
  npm ci --ignore-scripts --no-fund --no-audit --loglevel=error >&2 \
    || not_checked "npm ci could not install the locked @gatetest/cli@$VERSION."
  echo "integrity: @gatetest/cli@$VERSION and its dependencies match the pinned lockfile." >&2
else
  npm install --ignore-scripts --no-fund --no-audit --loglevel=error "@gatetest/cli@$VERSION" >&2 \
    || not_checked "npm could not install @gatetest/cli@$VERSION."
fi

npm audit signatures >&2 || not_checked "npm audit signatures failed for @gatetest/cli@$VERSION."

BIN="$(node -e 'const p=require("./node_modules/@gatetest/cli/package.json");const b=p.bin;process.stdout.write(typeof b==="string"?b:((b&&b.gatetest)||""))' 2>/dev/null)"
[ -n "$BIN" ] || not_checked "@gatetest/cli@$VERSION declares no gatetest binary."
ENTRY="$DIR/node_modules/@gatetest/cli/$BIN"
[ -f "$ENTRY" ] || not_checked "the CLI entry $ENTRY is missing."
printf '%s\n' "$ENTRY"
