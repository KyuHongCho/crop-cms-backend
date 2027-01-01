#!/usr/bin/env bash
# Runs spa-deploy.sh in a throwaway ubuntu:24.04 container (GNU tools, as on the server), as user ubuntu, on
# the server's own /opt/cms paths. Two test-only variables force the df reading and an (a1) failure.
set -u
if [ "${SPA_DEPLOY_TEST_IN_CONTAINER:-}" != 1 ]; then
  cd "$(dirname "$0")" || exit 1
  exec docker run --rm -v "$PWD:/src:ro" -e SPA_DEPLOY_TEST_IN_CONTAINER=1 "${SPA_DEPLOY_TEST_IMAGE:-ubuntu:24.04}" \
    bash -c 'install -d -o ubuntu -g ubuntu /opt/cms && exec setpriv --reuid=ubuntu --regid=ubuntu --init-groups bash /src/spa-deploy.test.sh'
fi
export LC_ALL=C
D=/src/spa-deploy.sh
C=/opt/cms
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
# Fixed, so the outcome does not depend on how full the host disk is; one case below reads the real df.
export SPA_DEPLOY_TEST_DF=50

fails=0
check() { if [ "$2" = ok ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
ok_if() { if "${@:2}"; then check "$1" ok; else check "$1" no; fi; }

reset() {
  rm -rf "${C:?}/site" "$C/index-history" "$C/deploy-state" "$C/spa-staging"
  install -d "$C/site" "$C/index-history" "$C/deploy-state" "$C/spa-staging"
  printf '<html><body><p>Nothing deployed yet.</p></body></html>\n' >"$C/site/index.html"
}

mkbuild() {
  local d=$W/build-$1 v=$1
  rm -rf "$d"
  mkdir -p "$d/assets"
  printf '<!doctype html><div id="root"></div><script type="module" src="/assets/index-%s.js"></script><link rel="stylesheet" href="/assets/index-%s.css">\n' "$v" "$v" >"$d/index.html"
  printf 'console.log("%s")\n' "$v" >"$d/assets/index-$v.js"
  printf '@font-face{src:url(/assets/font-shared.woff2)}/*%s*/\n' "$v" >"$d/assets/index-$v.css"
  printf 'font' >"$d/assets/font-shared.woff2"
  printf '<svg/>\n' >"$d/favicon.svg"
  printf 'User-agent: *\nDisallow:\n' >"$d/robots.txt"
}

# Names start with ./, as with the runbook's `tar -C dist -czf … .`; fixed mtime, owner and mode make the bytes repeatable.
mktar() {
  local dir=$1 out=$2
  shift 2
  tar --sort=name --mtime=@1763000000 --owner=0 --group=0 --numeric-owner --mode=u=rwX,go=rX --format=gnu "$@" \
    -C "$dir" -cf - . | gzip -n -9 >"$out"
}
sum() { sha256sum <"$1" | cut -d' ' -f1; }

run() {
  local envs=()
  while [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  rc=0
  env ${envs[@]+"${envs[@]}"} bash "$D" "$@" >"$W/out" 2>"$W/err" || rc=$?
  ok_if "  staging is empty after: $*" test -z "$(ls -A "$C/spa-staging")"
}
tree() { (cd "$C" && find "$@" -printf '%y %m %s %T@ %p\n' | sort && find "$@" -type f -exec sha256sum {} + | sort) | sha256sum; }
same_files() { [ -z "$(cd "$1" && find . -type f | while IFS= read -r f; do cmp -s "$f" "$2/$f" || echo "$f"; done)" ]; }
live() { cat "$C/deploy-state/LIVE" 2>/dev/null; }
logs() { wc -l <"$C/index-history/deployed.log" 2>/dev/null || echo 0; }
out_has() { grep -qF -- "$1" "$W/out"; }
err_has() { grep -qF -- "$1" "$W/err"; }

for v in A B C; do mkbuild "$v"; mktar "$W/build-$v" "$W/$v.tgz"; done
SA=$(sum "$W/A.tgz") SB=$(sum "$W/B.tgz") SC=$(sum "$W/C.tgz")
deploy_ab() { reset; run -- deploy "$W/A.tgz" aaaaaaa "$SA"; run -- deploy "$W/B.tgz" bbbbbbb "$SB"; }

echo "-- first deploy, redeploy, older build"
reset
placeholder=$(sum "$C/site/index.html")
run -- deploy "$W/A.tgz" aaaaaaa "$SA"
ok_if "first deploy exits 0" test "$rc" -eq 0
ok_if "first deploy prints deployed aaaaaaa" out_has "deployed aaaaaaa"
ok_if "the site holds every file of build A" same_files "$W/build-A" "$C/site"
ok_if "the placeholder page was saved as index.unsaved-<time>.html" \
  test "$(sum "$(ls "$C"/index-history/index.unsaved-*.html)")" = "$placeholder"
ok_if "index.aaaaaaa.html is build A's page" cmp -s "$C/index-history/index.aaaaaaa.html" "$W/build-A/index.html"
ok_if "deployed.log has one line, <UTC time> aaaaaaa" \
  grep -qxE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z aaaaaaa' "$C/index-history/deployed.log"
ok_if "LIVE is aaaaaaa" test "$(live)" = aaaaaaa
ok_if "no STOP" test ! -e "$C/deploy-state/STOP"
ok_if "every site file is mode 644" test -z "$(find "$C/site" -type f ! -perm 644)"
ok_if "(c) lists the font that only the stylesheet names" grep -qx ./assets/font-shared.woff2 "$C/index-history/referenced.txt"
ok_if "no temporary file is left on the site" test -z "$(find "$C/site" -name '.spa-deploy.tmp')"
before=$(tree site)
run -- deploy "$W/A.tgz" aaaaaaa "$SA"
ok_if "a redeploy of the live build exits 0" test "$rc" -eq 0
ok_if "it leaves the site byte-identical, mtimes included" test "$(tree site)" = "$before"
ok_if "it appends a second deployed.log line" test "$(logs)" -eq 2
ok_if "it saves no second unsaved page" test "$(find "$C/index-history" -name 'index.unsaved-*.html' | wc -l)" -eq 1
run -- deploy "$W/B.tgz" bbbbbbb "$SB"
ok_if "a deploy of build B exits 0" test "$rc" -eq 0
ok_if "the site holds every file of build B" same_files "$W/build-B" "$C/site"
ok_if "build A's files are still there (no deletes)" same_files "$W/build-A/assets" "$C/site/assets"
ok_if "LIVE is bbbbbbb" test "$(live)" = bbbbbbb
run -- deploy "$W/A.tgz" aaaaaaa "$SA"
ok_if "a redeploy of the older build A exits 0" test "$rc" -eq 0
ok_if "the live page is A's again" cmp -s "$C/site/index.html" "$W/build-A/index.html"
ok_if "LIVE is aaaaaaa again, with three log lines for A and one for B" \
  test "$(live) $(grep -c ' aaaaaaa$' "$C/index-history/deployed.log") $(grep -c ' bbbbbbb$' "$C/index-history/deployed.log")" = "aaaaaaa 3 1"

echo "-- check is read-only"
deploy_ab
before=$(tree site index-history deploy-state)
run -- check "$W/C.tgz" ccccccc "$SC"
ok_if "check of a new build exits 0" test "$rc" -eq 0
ok_if "check lists the two new assets" out_has "new assets: 2"
ok_if "check says index.html changes" out_has "index.html: changes"
ok_if "check ends with check: OK" grep -qx "check: OK" "$W/out"
ok_if "check left the site, the history and the state unchanged" test "$(tree site index-history deploy-state)" = "$before"
run -- check "$W/B.tgz" bbbbbbb "$SB"
ok_if "check of the live build: index.html unchanged" out_has "index.html: unchanged"
ok_if "check of the live build: its history page is equal" out_has "history: index.bbbbbbb.html exists and equals this build's index.html"
ok_if "check prints LIVE, PIN, STOP and the disk" \
  test "$(grep -cE '^(LIVE: bbbbbbb|PIN: none|STOP: none|disk: [0-9]+% of / used)' "$W/out")" -eq 4
ok_if "still nothing changed" test "$(tree site index-history deploy-state)" = "$before"

echo "-- conflicts leave the site byte-unchanged"
mkbuild A2
sed -i 's#<div id="root">#<div id="root" data-x="other">#' "$W/build-A2/index.html"
mktar "$W/build-A2" "$W/A2.tgz"
deploy_ab
before=$(tree site)
run -- check "$W/A2.tgz" aaaaaaa "$(sum "$W/A2.tgz")"
ok_if "check of a history conflict exits 1" test "$rc" -eq 1
ok_if "check names the history conflict" out_has "conflict: index.aaaaaaa.html exists in the history and differs"
ok_if "check writes no STOP" test ! -e "$C/deploy-state/STOP"
run -- deploy "$W/A2.tgz" aaaaaaa "$(sum "$W/A2.tgz")"
ok_if "deploy of a history conflict exits 1" test "$rc" -eq 1
ok_if "it writes STOP naming the conflict" grep -q "index.aaaaaaa.html exists in the history" "$C/deploy-state/STOP"
ok_if "the site is byte-unchanged" test "$(tree site)" = "$before"
mkbuild B
printf 'console.log("other bytes")\n' >"$W/build-B/assets/index-B.js"
mktar "$W/build-B" "$W/B2.tgz"
mkbuild B
deploy_ab
before=$(tree site)
run -- deploy "$W/B2.tgz" ddddddd "$(sum "$W/B2.tgz")"
ok_if "deploy of an asset with the same name and other bytes exits 1" test "$rc" -eq 1
ok_if "it writes STOP naming the asset" grep -q "assets/index-B.js exists on the site with different bytes" "$C/deploy-state/STOP"
ok_if "the site is byte-unchanged" test "$(tree site)" = "$before"
ok_if "LIVE and deployed.log are unchanged" test "$(live) $(logs)" = "bbbbbbb 2"

echo "-- the tar listing"
hostile() {
  local label=$1 want=$2 tgz=$W/hostile.tgz
  shift 2
  mkbuild H
  (cd "$W/build-H" && eval "$1")
  shift
  mktar "$W/build-H" "$tgz" "$@"
  if [ -n "$want" ]; then
    ok_if "fixture: the $label tarball lists $want" grep -qxF -- "$want" <(tar -tvzf "$tgz" 2>/dev/null | awk '{print $6}')
  fi
  deploy_ab
  before=$(tree site)
  run -- deploy "$tgz" eeeeeee "$(sum "$tgz")"
  ok_if "$label: deploy exits 1 with STOP and the site byte-unchanged" \
    test "$rc" -eq 1 -a -e "$C/deploy-state/STOP" -a "$(tree site)" = "$before"
}
hostile "symlink" ./assets/evil.js 'ln -s /opt/cms/.env assets/evil.js'
ok_if "  the STOP names the entry type" grep -q "not a regular file" "$C/deploy-state/STOP"
hostile "hardlink" ./assets/hard.js 'ln assets/index-H.js assets/hard.js'
hostile "../" ../robots.txt ':' -P --transform 's#^\./robots\.txt$#../robots.txt#'
ok_if "  the STOP names the allowed-names rule" grep -q "outside the allowed names" "$C/deploy-state/STOP"
hostile "./assets/.." ./assets/.. ':' --transform 's#^\./robots\.txt$#./assets/..#'
hostile "./assets/." ./assets/. ':' --transform 's#^\./robots\.txt$#./assets/.#'
hostile "./assets/.x.tmp" ./assets/.x.tmp 'echo x >assets/.x.tmp'
hostile "subdirectory under assets/" ./assets/sub/ 'mkdir assets/sub && echo x >assets/sub/y.js'
hostile "unexpected top-level file" ./extra.txt 'echo x >extra.txt'
# shellcheck disable=SC2016 # the setup command is expanded by hostile's eval, inside the build folder
hostile "newline in a name" './assets/a\nb.js' 'touch "assets/a$(printf "\nb").js"'
hostile "no index.html" "" 'rm index.html'
hostile "no favicon.svg" "" 'rm favicon.svg'
ok_if "  the STOP names the missing favicon" grep -q "the tarball has no ./favicon.svg" "$C/deploy-state/STOP"
mkbuild NF
rm "$W/build-NF/favicon.svg"
mktar "$W/build-NF" "$W/NF.tgz"
reset
before=$(tree site)
run -- check "$W/NF.tgz" fffffff "$(sum "$W/NF.tgz")"
ok_if "check of a build without favicon.svg on a site without one exits 1" test "$rc" -eq 1
run -- deploy "$W/NF.tgz" fffffff "$(sum "$W/NF.tgz")"
ok_if "deploy of it is refused before the swap: the placeholder page and the site are unchanged" \
  test "$rc" -eq 1 -a "$(tree site)" = "$before"
ok_if "  and no LIVE is written" test ! -e "$C/deploy-state/LIVE"
hostile "unpacks above the size cap" ./assets/big.bin 'head -c 21000000 /dev/zero >assets/big.bin'
ok_if "  the STOP names the size cap" grep -q "unpacks to more than 20971520 bytes" "$C/deploy-state/STOP"
hostile "sparse 2 GiB file" ./assets/big.js 'truncate -s 2G assets/big.js' --sparse
ok_if "  the fixture packs to under 1 MB" test "$(stat -c %s "$W/hostile.tgz")" -lt 1000000
ok_if "  the STOP names the size cap" grep -q "unpacks to more than 20971520 bytes" "$C/deploy-state/STOP"

echo "-- SHA-256 mismatch"
deploy_ab
before=$(tree site)
run -- deploy "$W/C.tgz" ccccccc "$SB"
ok_if "deploy with another tarball's SHA-256 exits 1" test "$rc" -eq 1
ok_if "it writes STOP naming the SHA-256" grep -q "tarball SHA-256 is $SC, expected $SB" "$C/deploy-state/STOP"
ok_if "the site is byte-unchanged" test "$(tree site)" = "$before"

echo "-- disk over the line"
deploy_ab
before=$(tree site)
run SPA_DEPLOY_TEST_DF=86 -- check "$W/C.tgz" ccccccc "$SC"
ok_if "check at 86% exits 1 and writes no STOP" test "$rc" -eq 1 -a ! -e "$C/deploy-state/STOP"
ok_if "check says why" grep -qx "check: NOT OK (disk above 85%)" "$W/out"
run SPA_DEPLOY_TEST_DF=86 -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "deploy at 86% exits 1" test "$rc" -eq 1
ok_if "it writes STOP naming the disk" grep -q "disk: 86% of / used, above 85%" "$C/deploy-state/STOP"
ok_if "the site is byte-unchanged" test "$(tree site)" = "$before"
deploy_ab
run SPA_DEPLOY_TEST_DF=85 -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "deploy at exactly 85% goes ahead" test "$rc" -eq 0 -a "$(live)" = ccccccc
run SPA_DEPLOY_TEST_DF= -- check "$W/C.tgz" ccccccc "$SC"
ok_if "without the override, check reads a number from df /" grep -qE '^disk: [0-9]+% of / used' "$W/out"

echo "-- (a1) failure"
deploy_ab
run SPA_DEPLOY_TEST_ALTER_A1=assets/index-C.js -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "deploy with an altered copied asset exits 1" test "$rc" -eq 1
ok_if "it writes an (a1) STOP" grep -q "(a1) differs on the site: assets/index-C.js; index.html was not swapped" "$C/deploy-state/STOP"
ok_if "the live index.html is still build B's" cmp -s "$C/site/index.html" "$W/build-B/index.html"
ok_if "no history page and no log line for ccccccc, and LIVE is still bbbbbbb" \
  test ! -e "$C/index-history/index.ccccccc.html" -a "$(logs) $(live)" = "2 bbbbbbb"

echo "-- STOP and PIN"
deploy_ab
printf 'reason kept\n' >"$C/deploy-state/STOP"
before=$(tree site deploy-state)
run -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "deploy under STOP exits 1" test "$rc" -eq 1
ok_if "it names the reason" err_has "refused: STOP is set: reason kept"
ok_if "it changes neither the site nor the STOP" test "$(tree site deploy-state)" = "$before"
run -- check "$W/C.tgz" ccccccc "$SC"
ok_if "check under STOP exits 1" test "$rc" -eq 1
ok_if "check says why" grep -qx "check: NOT OK (STOP is set)" "$W/out"
deploy_ab
printf 'held\n' >"$C/deploy-state/PIN"
before=$(tree site)
run -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "deploy under PIN exits 1 and writes no STOP" test "$rc" -eq 1 -a ! -e "$C/deploy-state/STOP"
ok_if "it says how to go on" err_has "refused: PIN is set (held); unpin first, or pass --override-pin"
ok_if "the site is byte-unchanged" test "$(tree site)" = "$before"
run -- deploy --override-pin "$W/C.tgz" ccccccc "$SC"
ok_if "deploy --override-pin under PIN exits 0" test "$rc" -eq 0 -a "$(live)" = ccccccc
ok_if "the PIN is still there" test "$(cat "$C/deploy-state/PIN")" = held

echo "-- an unsaved live page"
deploy_ab
printf '<p>edited by hand</p>\n' >"$C/site/index.html"
before=$(tree site index-history deploy-state)
run -- check "$W/C.tgz" ccccccc "$SC"
ok_if "check exits 0" test "$rc" -eq 0
ok_if "check reports the unsaved page" out_has "live page: not saved; the live page would first be saved as index.unsaved-"
ok_if "check saved nothing" test "$(tree site index-history deploy-state)" = "$before"
# Unsaved pages are named to the second, and deploy_ab saved the placeholder under one moments ago.
sleep 1
run -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "deploy exits 0" test "$rc" -eq 0
ok_if "it saved the hand-edited page in the history" \
  test "$(for f in "$C"/index-history/index.unsaved-*.html; do grep -c 'edited by hand' "$f"; done | grep -c 1)" -eq 1

echo "-- the lock"
deploy_ab
before=$(tree site index-history)
exec 8>>"$C/deploy-state/lock"
flock 8
for cmd in "check $W/C.tgz ccccccc $SC" "deploy $W/C.tgz ccccccc $SC" "rollback aaaaaaa" unpin clear-stop; do
  # shellcheck disable=SC2086
  run -- $cmd 8>&-
  ok_if "${cmd%% *} while the lock is held: exit 75, no STOP" test "$rc" -eq 75 -a ! -e "$C/deploy-state/STOP"
  ok_if "${cmd%% *} while the lock is held: says busy" out_has "busy:"
done
run -- status 8>&-
ok_if "status takes no lock: exit 0 while it is held" test "$rc" -eq 0
exec 8>&-
ok_if "the busy runs changed nothing" test "$(tree site index-history)" = "$before"
run -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "once the lock is free, deploy runs" test "$rc" -eq 0

echo "-- rollback, unpin, clear-stop"
deploy_ab
run SPA_DEPLOY_TEST_DF=90 -- deploy "$W/C.tgz" ccccccc "$SC"
stop_before=$(cat "$C/deploy-state/STOP")
run -- rollback aaaaaaa
ok_if "rollback under STOP exits 0" test "$rc" -eq 0
ok_if "the live page is index.aaaaaaa.html" cmp -s "$C/site/index.html" "$C/index-history/index.aaaaaaa.html"
ok_if "it writes PIN and LIVE and keeps STOP" \
  test -e "$C/deploy-state/PIN" -a "$(live)" = aaaaaaa -a "$(cat "$C/deploy-state/STOP")" = "$stop_before"
ok_if "it appends no deployed.log line" test "$(logs)" -eq 2
run -- rollback bbbbbbb
ok_if "rollback under PIN (and STOP) exits 0" test "$rc" -eq 0 -a "$(live)" = bbbbbbb
ok_if "the live page is index.bbbbbbb.html" cmp -s "$C/site/index.html" "$C/index-history/index.bbbbbbb.html"
run -- rollback placeholder
ok_if "rollback to a page not in the history exits 1" test "$rc" -eq 1
ok_if "it names the page and lists the history" err_has "index.placeholder.html does not exist"
ok_if "the listing shows index.aaaaaaa.html" err_has "index.aaaaaaa.html"
run -- rollback ../etc
ok_if "rollback to a bad name is a usage error" test "$rc" -eq 2
run -- unpin
ok_if "unpin removes PIN and leaves STOP" test "$rc" -eq 0 -a ! -e "$C/deploy-state/PIN" -a -e "$C/deploy-state/STOP"
run -- clear-stop
ok_if "clear-stop removes STOP" test "$rc" -eq 0 -a ! -e "$C/deploy-state/STOP"
ok_if "clear-stop prints the reason" out_has "STOP was: $stop_before"
run -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "after unpin and clear-stop, deploy runs" test "$rc" -eq 0 -a "$(live)" = ccccccc

echo "-- the output pipe closes mid-deploy (a dropped ssh connection)"
pipe_deploy() {
  bash "$D" deploy "$W/C.tgz" ccccccc "$SC" 2>"$W/err" | sed -n "$1"
  rc=${PIPESTATUS[0]}
}
deploy_ab
pipe_deploy '/^disk: /q'
ok_if "closed after the first line: exit 141 (SIGPIPE)" test "$rc" -eq 141
ok_if "closed after the first line: STOP says the deploy ended unexpectedly" \
  grep -q "deploy ended unexpectedly (exit 141)" "$C/deploy-state/STOP"
ok_if "closed after the first line: the live page is still build B's" cmp -s "$C/site/index.html" "$W/build-B/index.html"
deploy_ab
pipe_deploy '/^(a2) /q'
ok_if "closed after the swap: exit 141 (SIGPIPE)" test "$rc" -eq 141
ok_if "closed after the swap: STOP says the deploy ended unexpectedly" \
  grep -q "deploy ended unexpectedly (exit 141)" "$C/deploy-state/STOP"
ok_if "closed after the swap: the new page is live and LIVE is stale, which the STOP flags" \
  test "$(live)" = bbbbbbb -a "$(sum "$C/site/index.html")" = "$(sum "$W/build-C/index.html")"
ok_if "closed after the swap: staging is empty" test -z "$(ls -A "$C/spa-staging")"
deploy_ab
bash "$D" deploy "$W/C.tgz" ccccccc "$SC" 2>&1 | sed -n '/^(a2) /q'
rc=${PIPESTATUS[0]}
ok_if "both streams closed after the swap, as over ssh: exit 141" test "$rc" -eq 141
ok_if "both streams closed after the swap: STOP says the deploy ended unexpectedly" \
  grep -q "deploy ended unexpectedly (exit 141)" "$C/deploy-state/STOP"
ok_if "both streams closed after the swap: staging is empty" test -z "$(ls -A "$C/spa-staging")"

echo "-- a (c) failure"
deploy_ab
rm "$C/index-history/referenced.top"
mkdir "$C/index-history/referenced.top"
run -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "deploy that cannot write the (c) list exits 1" test "$rc" -eq 1
ok_if "it writes a (c) STOP" grep -q "(c) could not build the list of referenced names" "$C/deploy-state/STOP"
ok_if "it does not go on to print deployed" test "$(grep -c '^deployed ' "$W/out")" -eq 0

echo "-- a placement that fails leaves no temporary file on the site"
deploy_ab
mv "$C/site/index.html" "$W/page" && mkdir "$C/site/index.html"
run -- rollback aaaaaaa
ok_if "a rollback whose rename fails exits 1" test "$rc" -eq 1
ok_if "it leaves no .spa-deploy.tmp on the site" test -z "$(find "$C/site" -name .spa-deploy.tmp)"
rmdir "$C/site/index.html" && mv "$W/page" "$C/site/index.html"
echo "-- unexpected errors and usage"
deploy_ab
chmod 555 "$C/spa-staging"
run -- check "$W/C.tgz" ccccccc "$SC"
ok_if "check that cannot make its staging directory fails without STOP" test "$rc" -ne 0 -a ! -e "$C/deploy-state/STOP"
run -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "deploy that fails unexpectedly exits non-zero" test "$rc" -ne 0
ok_if "it writes STOP" grep -q "deploy ended unexpectedly" "$C/deploy-state/STOP"
chmod 755 "$C/spa-staging"
run -- clear-stop
for args in "" "nope" "check" "deploy $W/C.tgz CCCCCCC $SC" "deploy $W/C.tgz ccccccc" "deploy $W/C.tgz cccccc $SC" \
  "check $W/C.tgz ccccccc ${SC:0:63}" "unpin x" "status x"; do
  # shellcheck disable=SC2086
  run -- $args
  ok_if "usage error, exit 2, no STOP: '$args'" test "$rc" -eq 2 -a ! -e "$C/deploy-state/STOP"
done
printf 'keep\n' >"$C/outside"
run SPA_DEPLOY_TEST_ALTER_A1=../outside -- deploy "$W/C.tgz" ccccccc "$SC"
ok_if "SPA_DEPLOY_TEST_ALTER_A1 outside assets/ is a usage error" test "$rc" -eq 2 -a ! -e "$C/deploy-state/STOP"
ok_if "and the file it names is untouched" test "$(cat "$C/outside")" = keep
rm "$C/outside"
run -- deploy "$W/missing.tgz" ccccccc "$SC"
ok_if "a missing tarball exits 1 without STOP" test "$rc" -eq 1 -a ! -e "$C/deploy-state/STOP"
run -- status
ok_if "status prints LIVE, PIN, STOP and the last deployed.log line" \
  test "$(grep -cE '^(LIVE: bbbbbbb|PIN: none|STOP: none|last deployed.log line: .* bbbbbbb)$' "$W/out")" -eq 4

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
