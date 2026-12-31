#!/usr/bin/env bash
# Checks, deploys and rolls back a frontend build tarball on the server; see "Deploying with spa-deploy.sh"
# in docs/deploy.md. Exit codes: 0 done, 1 refused or failed, 2 usage, 75 busy (another run holds the lock).
set -euo pipefail
shopt -s nullglob
export LC_ALL=C
umask 022

SITE=/opt/cms/site
HIST=/opt/cms/index-history
STATE=/opt/cms/deploy-state
STAGING=/opt/cms/spa-staging
MAX_UNPACKED=20971520
DF_LINE=85
EX_BUSY=75

RUN=""
STOP_ON_EXIT=0
PLACE_TMP=""

say() { printf '%s\n' "$*"; }
err() { printf '%s\n' "$*" >&2; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

usage() {
  err "usage: spa-deploy.sh check <tarball> <sha7> <tar-sha256>"
  err "       spa-deploy.sh deploy [--override-pin] <tarball> <sha7> <tar-sha256>"
  err "       spa-deploy.sh rollback <sha7|placeholder>"
  err "       spa-deploy.sh unpin | clear-stop | status"
  exit 2
}

write_stop() {
  STOP_ON_EXIT=0
  if ! { printf '%s %s\n' "$(now)" "$1" >"$STATE/.STOP.tmp" && mv -f -T "$STATE/.STOP.tmp" "$STATE/STOP"; }; then
    err "could not write $STATE/STOP"
  fi
  err "STOP: $1"
}

stop() {
  write_stop "$1"
  exit 1
}

finish() {
  local rc=$?
  # Cleanup first: after a dropped ssh connection, write_stop's message to stderr is a second SIGPIPE that ends the shell.
  if [ -n "$RUN" ]; then rm -rf -- "$RUN"; fi
  if [ -n "$PLACE_TMP" ]; then rm -f -- "$PLACE_TMP"; fi
  # A deploy that dies between its checks and its end (an unforeseen error, a kill) may have changed the site.
  if [ "$STOP_ON_EXIT" = 1 ] && [ "$rc" -ne 0 ]; then write_stop "deploy ended unexpectedly (exit $rc)"; fi
  exit "$rc"
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 141' PIPE

take_lock() {
  if [ ! -d "$STATE" ]; then err "$STATE does not exist: run the install in docs/deploy.md"; exit 1; fi
  exec 9>>"$STATE/lock"
  if ! flock -n 9; then
    say "busy: another spa-deploy.sh holds $STATE/lock"
    exit "$EX_BUSY"
  fi
}

disk_pct() {
  if [ -n "${SPA_DEPLOY_TEST_DF:-}" ]; then
    say "$SPA_DEPLOY_TEST_DF"
  else
    df -P / | awk 'NR == 2 { sub(/%/, "", $5); print $5 }'
  fi
}

show_state() {
  local live="none (no LIVE file)"
  if [ -f "$STATE/LIVE" ]; then live=$(cat "$STATE/LIVE"); fi
  say "LIVE: $live"
  if [ -e "$STATE/PIN" ]; then say "PIN: set: $(cat "$STATE/PIN")"; else say "PIN: none"; fi
  if [ -e "$STATE/STOP" ]; then say "STOP: set: $(cat "$STATE/STOP")"; else say "STOP: none"; fi
}

file_sum() { sha256sum <"$1" | cut -d' ' -f1; }
oneline() { printf '%s' "$1" | tr '\n' ' ' | cut -c1-300; }

# Places src at dest through a temporary file in dest's own directory, so the rename is atomic.
place() {
  PLACE_TMP="$(dirname -- "$2")/.spa-deploy.tmp"
  cp -- "$1" "$PLACE_TMP" && chmod 644 "$PLACE_TMP" && mv -f -T "$PLACE_TMP" "$2" && PLACE_TMP=""
}

save_copy() {
  PLACE_TMP="$HIST/.spa-deploy.tmp"
  cp -p -- "$1" "$PLACE_TMP" && mv -f -T "$PLACE_TMP" "$2" && PLACE_TMP=""
}

parse_build_args() {
  [ $# -eq 3 ] || usage
  TARBALL=$1 SHA=$2 TAR_SUM=$3
  [[ $SHA =~ ^[0-9a-f]{7}$ ]] || { err "the build name must be 7 lowercase hex characters"; usage; }
  [[ $TAR_SUM =~ ^[0-9a-f]{64}$ ]] || { err "the tarball SHA-256 must be 64 lowercase hex characters"; usage; }
  if [ ! -f "$TARBALL" ] || [ ! -r "$TARBALL" ]; then err "no readable tarball at $TARBALL"; exit 1; fi
}

# Reports through globals, because a function called inside an `if` runs with set -e switched off.
check_build() {
  CONFLICTS=() NEW_ASSETS=() BUILD="" LIVE_SAVED_AS="" LIVE_UNSAVED=0
  local tgz name names types bad=() dirs=0 files=0 has_index=0 has_favicon=0 actual n out f
  RUN=$(mktemp -d "$STAGING/run.XXXXXX")
  tgz=$RUN/spa.tar.gz
  cp -- "$TARBALL" "$tgz"

  actual=$(file_sum "$tgz")
  if [ "$actual" != "$TAR_SUM" ]; then
    CONFLICTS+=("tarball SHA-256 is $actual, expected $TAR_SUM")
    return 0
  fi
  say "tarball: SHA-256 matches"

  n=$( (gzip -dc <"$tgz" 2>/dev/null || true) | head -c $((MAX_UNPACKED + 1)) | wc -c)
  if [ "$n" -gt "$MAX_UNPACKED" ]; then
    CONFLICTS+=("the tarball unpacks to more than $MAX_UNPACKED bytes")
    return 0
  fi
  if ! gzip -t -- "$tgz" 2>/dev/null; then
    CONFLICTS+=("the tarball is not a valid gzip file")
    return 0
  fi

  if ! names=$(tar -tzf "$tgz" 2>/dev/null) || ! types=$(tar -tvzf "$tgz" 2>/dev/null | cut -c1); then
    CONFLICTS+=("tar cannot list the tarball")
    return 0
  fi
  while IFS= read -r name; do
    case $name in
      ./ | ./assets/) dirs=$((dirs + 1)) ;;
      ./index.html) has_index=1 files=$((files + 1)) ;;
      ./favicon.svg) has_favicon=1 files=$((files + 1)) ;;
      ./robots.txt) files=$((files + 1)) ;;
      *)
        if [[ $name =~ ^\./assets/[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then files=$((files + 1)); else bad+=("$name"); fi ;;
    esac
  done <<<"$names"
  if [ "${#bad[@]}" -gt 0 ]; then
    CONFLICTS+=("the tarball has entries outside the allowed names: ${bad[*]:0:5}")
    return 0
  fi
  if [ "$(grep -c -v -e '^-$' -e '^d$' <<<"$types" || true)" -ne 0 ] \
      || [ "$(grep -c '^d$' <<<"$types" || true)" -ne "$dirs" ] \
      || [ "$(grep -c '^-$' <<<"$types" || true)" -ne "$files" ]; then
    CONFLICTS+=("the tarball has an entry that is not a regular file or one of the two directories")
    return 0
  fi
  # A sparse member is short in the stream but full size on disk; tar -tv shows the full size.
  if [ "$(tar -tvzf "$tgz" --numeric-owner 2>/dev/null | awk -v max="$MAX_UNPACKED" '{ s += $3 } END { print (s > max) ? "over" : "ok" }')" != ok ]; then
    CONFLICTS+=("the tarball unpacks to more than $MAX_UNPACKED bytes (its files add up to more)")
    return 0
  fi
  if [ "$has_index" -ne 1 ]; then
    CONFLICTS+=("the tarball has no ./index.html")
    return 0
  fi
  # (c) always lists ./favicon.svg, so a build without one would fail (e) only after the page swap.
  if [ "$has_favicon" -ne 1 ]; then
    CONFLICTS+=("the tarball has no ./favicon.svg")
    return 0
  fi

  BUILD=$RUN/build
  mkdir "$BUILD"
  if ! out=$(tar -xzf "$tgz" -C "$BUILD" --no-same-owner --no-same-permissions 2>&1); then
    CONFLICTS+=("tar cannot extract the tarball: ${out%%$'\n'*}")
    return 0
  fi
  out=$(cd "$BUILD" && find . -mindepth 1 ! -type f ! \( -type d -path ./assets \) -print)
  if [ -n "$out" ]; then
    CONFLICTS+=("the extracted build holds something other than files: ${out%%$'\n'*}")
    return 0
  fi
  say "build: $files files"

  if [ -e "$HIST/index.$SHA.html" ] && ! cmp -s "$HIST/index.$SHA.html" "$BUILD/index.html"; then
    CONFLICTS+=("index.$SHA.html exists in the history and differs from this build's index.html")
  fi
  for f in "$BUILD"/assets/*; do
    name=${f##*/}
    if [ -L "$SITE/assets/$name" ] || { [ -e "$SITE/assets/$name" ] && [ ! -f "$SITE/assets/$name" ]; }; then
      CONFLICTS+=("assets/$name exists on the site and is not a regular file")
    elif [ -e "$SITE/assets/$name" ]; then
      cmp -s "$f" "$SITE/assets/$name" || CONFLICTS+=("assets/$name exists on the site with different bytes")
    else
      NEW_ASSETS+=("$name")
    fi
  done

  if [ -f "$SITE/index.html" ]; then
    for f in "$HIST"/index.*.html; do
      if cmp -s "$f" "$SITE/index.html"; then LIVE_SAVED_AS=${f##*/}; break; fi
    done
    [ -n "$LIVE_SAVED_AS" ] || LIVE_UNSAVED=1
  fi
}

change_of() {
  if [ ! -e "$BUILD/$1" ]; then say "not in the build"
  elif [ ! -e "$SITE/$1" ]; then say "new"
  elif cmp -s "$BUILD/$1" "$SITE/$1"; then say "unchanged"
  else say "changes"
  fi
}

report_build() {
  local c a
  if [ -n "$BUILD" ]; then
    say "new assets: ${#NEW_ASSETS[@]}"
    for a in ${NEW_ASSETS[@]+"${NEW_ASSETS[@]}"}; do say "  assets/$a"; done
    for a in favicon.svg robots.txt index.html; do say "$a: $(change_of "$a")"; done
    if [ ! -e "$HIST/index.$SHA.html" ]; then
      say "history: index.$SHA.html does not exist yet"
    elif cmp -s "$HIST/index.$SHA.html" "$BUILD/index.html"; then
      say "history: index.$SHA.html exists and equals this build's index.html"
    else
      say "history: index.$SHA.html exists and differs from this build's index.html"
    fi
    if [ -n "$LIVE_SAVED_AS" ]; then
      say "live page: saved as $LIVE_SAVED_AS"
    elif [ "$LIVE_UNSAVED" = 1 ]; then
      say "live page: not saved; the live page would first be saved as index.unsaved-$(date -u +%Y%m%dT%H%M%SZ).html"
    else
      say "live page: none"
    fi
  fi
  for c in ${CONFLICTS[@]+"${CONFLICTS[@]}"}; do say "conflict: $c"; done
}

cmd_check() {
  parse_build_args "$@"
  take_lock
  local pct reasons=()
  show_state
  pct=$(disk_pct)
  say "disk: ${pct}% of / used (the stop line is above ${DF_LINE}%)"
  check_build
  report_build
  [ "${#CONFLICTS[@]}" -eq 0 ] || reasons+=("conflict")
  [ ! -e "$STATE/STOP" ] || reasons+=("STOP is set")
  if ! [[ $pct =~ ^[0-9]+$ ]] || [ "$pct" -gt "$DF_LINE" ]; then reasons+=("disk above ${DF_LINE}%"); fi
  if [ "${#reasons[@]}" -eq 0 ]; then
    say "check: OK"
  else
    say "check: NOT OK (${reasons[*]})"
    exit 1
  fi
}

refs_in() {
  local rc=0
  grep -ho '/assets/[A-Za-z0-9._-]*' "$@" || rc=$?
  [ "$rc" -le 1 ]
}

# Runs as `refs_c || stop`, where set -e is off, so every step returns its own failure.
refs_c() {
  local top=$HIST/referenced.top txt=$HIST/referenced.txt names css more=""
  names=$(refs_in "$SITE/index.html" "$HIST"/index.*.html | sort -u) || return 1
  printf '%s' "${names:+$names$'\n'}" >"$top" || return 1
  while IFS= read -r css; do
    if [[ $css == *.css ]] && [ -f "$SITE$css" ]; then
      more+=$(refs_in "$SITE$css") || return 1
      more+=$'\n'
    fi
  done <<<"$names"
  printf '%s\n%s\n./index.html\n./favicon.svg\n' "$names" "$more" | sed -e '/^$/d' -e 's#^/#./#' | sort -u >"$txt" || return 1
  say "(c) $(wc -l <"$txt") names referenced"
}

cmd_deploy() {
  local override=0 args=() a pct bad=() extras missing unreadable
  for a in "$@"; do
    if [ "$a" = --override-pin ]; then override=1; else args+=("$a"); fi
  done
  parse_build_args ${args[@]+"${args[@]}"}
  if [ -n "${SPA_DEPLOY_TEST_ALTER_A1:-}" ] && ! [[ $SPA_DEPLOY_TEST_ALTER_A1 =~ ^assets/[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    err "SPA_DEPLOY_TEST_ALTER_A1 must name a file under assets/"
    usage
  fi
  take_lock
  if [ -e "$STATE/STOP" ]; then err "refused: STOP is set: $(cat "$STATE/STOP")"; exit 1; fi
  if [ -e "$STATE/PIN" ] && [ "$override" -eq 0 ]; then
    err "refused: PIN is set ($(cat "$STATE/PIN")); unpin first, or pass --override-pin"
    exit 1
  fi
  STOP_ON_EXIT=1

  pct=$(disk_pct)
  [[ $pct =~ ^[0-9]+$ ]] || stop "cannot read the disk use of /"
  [ "$pct" -le "$DF_LINE" ] || stop "disk: ${pct}% of / used, above ${DF_LINE}%"
  say "disk: ${pct}% of / used"

  check_build
  report_build
  [ "${#CONFLICTS[@]}" -eq 0 ] || stop "conflict, nothing changed on the site: $(IFS=';'; echo "${CONFLICTS[*]}")"

  if [ "$LIVE_UNSAVED" = 1 ]; then
    a="index.unsaved-$(date -u +%Y%m%dT%H%M%SZ).html"
    [ ! -e "$HIST/$a" ] || stop "$a exists already"
    save_copy "$SITE/index.html" "$HIST/$a" || stop "could not save the live page as $a"
    say "saved the live page as $a"
  fi

  mkdir -p "$SITE/assets" || stop "could not create $SITE/assets"
  for a in ${NEW_ASSETS[@]+"${NEW_ASSETS[@]}"}; do
    place "$BUILD/assets/$a" "$SITE/assets/$a" || stop "could not copy assets/$a"
  done
  for a in favicon.svg robots.txt; do
    if [ -e "$BUILD/$a" ] && ! cmp -s "$BUILD/$a" "$SITE/$a"; then
      place "$BUILD/$a" "$SITE/$a" || stop "could not copy $a"
    fi
  done
  say "copied ${#NEW_ASSETS[@]} new assets"

  if [ -n "${SPA_DEPLOY_TEST_ALTER_A1:-}" ]; then printf x >>"$SITE/$SPA_DEPLOY_TEST_ALTER_A1"; fi
  while IFS= read -r a; do
    cmp -s "$BUILD/$a" "$SITE/$a" || bad+=("${a#./}")
  done < <(cd "$BUILD" && find . -type f ! -path ./index.html | sort)
  [ "${#bad[@]}" -eq 0 ] || stop "(a1) differs on the site: ${bad[*]:0:5}; index.html was not swapped"
  say "(a1) every file of the build other than index.html is on the site"

  if ! cmp -s "$BUILD/index.html" "$SITE/index.html"; then
    place "$BUILD/index.html" "$SITE/index.html" || stop "could not copy index.html"
  fi
  cmp -s "$BUILD/index.html" "$SITE/index.html" || stop "(a2) the live index.html differs from the build's after the swap"
  say "(a2) the live index.html is this build's"

  [ "$(file_sum "$SITE/index.html")" = "$(file_sum "$BUILD/index.html")" ] \
    || stop "(b) the live page is not the same file as the build's index.html"
  if [ -e "$HIST/index.$SHA.html" ]; then
    cmp -s "$HIST/index.$SHA.html" "$SITE/index.html" || stop "(b) index.$SHA.html exists and differs from the live page"
  else
    save_copy "$SITE/index.html" "$HIST/index.$SHA.html" || stop "(b) could not save index.$SHA.html"
  fi
  printf '%s %s\n' "$(now)" "$SHA" >>"$HIST/deployed.log" || stop "(b) could not append to deployed.log"
  say "(b) saved as index.$SHA.html"

  refs_c || stop "(c) could not build the list of referenced names"
  extras=$(comm -13 <(cd "$BUILD" && find . -type f | sort) <(cd "$SITE" && find . -type f | sort) | comm -23 - "$HIST/referenced.txt")
  [ -z "$extras" ] || stop "(d) files on the site that no build and no history page names: $(oneline "$extras")"
  say "(d) no extra files"
  missing=$(cd "$SITE" && find . -type f | sort | comm -13 - "$HIST/referenced.txt")
  [ -z "$missing" ] || stop "(e) referenced names missing from the site: $(oneline "$missing")"
  say "(e) every referenced name is on the site"
  unreadable=$(find "$SITE" -type f ! -perm -444 | wc -l)
  [ "$unreadable" -eq 0 ] || stop "(f) $unreadable files on the site are not readable by everyone"
  say "(f) $(find "$SITE" -type f | wc -l) files, 0 unreadable; $(stat -c '%U:%G %a' "$SITE" "$SITE/index.html" | tr '\n' ' ')"
  df -h /
  du -sk "$SITE"

  { printf '%s\n' "$SHA" >"$STATE/.LIVE.tmp" && mv -f -T "$STATE/.LIVE.tmp" "$STATE/LIVE"; } || stop "could not write LIVE"
  STOP_ON_EXIT=0
  say "deployed $SHA"
}

cmd_rollback() {
  [ $# -eq 1 ] || usage
  local name=$1 src
  [[ $name =~ ^([0-9a-f]{7}|placeholder)$ ]] || { err "the build name must be 7 lowercase hex characters or placeholder"; usage; }
  take_lock
  src=$HIST/index.$name.html
  if [ ! -f "$src" ]; then
    err "$src does not exist; the history holds:"
    ls "$HIST" >&2
    exit 1
  fi
  if ! place "$src" "$SITE/index.html" || ! cmp -s "$src" "$SITE/index.html"; then
    err "the swap failed: the live page may not be index.$name.html"
    exit 1
  fi
  { printf 'rollback to %s at %s\n' "$name" "$(now)" >"$STATE/.PIN.tmp" && mv -f -T "$STATE/.PIN.tmp" "$STATE/PIN"; } \
    || { err "the page is swapped, but PIN could not be written"; exit 1; }
  { printf '%s\n' "$name" >"$STATE/.LIVE.tmp" && mv -f -T "$STATE/.LIVE.tmp" "$STATE/LIVE"; } \
    || { err "the page is swapped and PIN is set, but LIVE could not be written"; exit 1; }
  say "live page is now index.$name.html; PIN is set, so deploy refuses until unpin"
}

cmd_unpin() {
  [ $# -eq 0 ] || usage
  take_lock
  if [ -e "$STATE/PIN" ]; then
    say "PIN was: $(cat "$STATE/PIN")"
    rm -f -- "$STATE/PIN"
    say "PIN removed"
  else
    say "no PIN"
  fi
}

cmd_clear_stop() {
  [ $# -eq 0 ] || usage
  take_lock
  if [ -e "$STATE/STOP" ]; then
    say "STOP was: $(cat "$STATE/STOP")"
    rm -f -- "$STATE/STOP"
    say "STOP cleared"
  else
    say "no STOP"
  fi
}

cmd_status() {
  [ $# -eq 0 ] || usage
  local last=""
  show_state
  if [ -f "$HIST/deployed.log" ]; then last=$(tail -n 1 "$HIST/deployed.log"); fi
  say "last deployed.log line: ${last:-none}"
  df -h /
  du -sk "$SITE"
}

[ $# -ge 1 ] || usage
cmd=$1
shift
case $cmd in
  check) cmd_check "$@" ;;
  deploy) cmd_deploy "$@" ;;
  rollback) cmd_rollback "$@" ;;
  unpin) cmd_unpin "$@" ;;
  clear-stop) cmd_clear_stop "$@" ;;
  status) cmd_status "$@" ;;
  *) usage ;;
esac
