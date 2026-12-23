#!/bin/zsh
# Walks one test copy through pages and captures each: seconds instead of a
# relaunch per page. Nothing is brought to the front.
#   scripts/tour.sh <name> <out folder> [page …]        every page when none is given
#   SIZE="980 620" THEME=paper PRIVACY=on WAIT=2 scripts/tour.sh …
# The copy has its own data folder, never yours: it starts from copies of the
# scans and logs (not the vault or the dictation history). EMPTY=1 starts it
# with nothing.
#   NOBUILD=1 …   use the copy as it is      KEEP=1 …   leave it running
NAME=$1; OUT=$2; shift 2
ROOT=${0:A:h:h}
export LOWTIDE_SCRATCH=$HOME/Library/Developer/Lowtide/build-$NAME
export LOWTIDE_APP=/tmp/lowtide-$NAME/Lowtide.app
export LOWTIDE_BUNDLE_ID=dev.lowtide.app.test-$NAME
STAGE=$HOME/Library/Developer/Lowtide/stage
[[ $STAGE -nt $ROOT/scripts/tools/stage.swift ]] || swiftc -O $ROOT/scripts/tools/stage.swift -o $STAGE || exit 1
SHEET=${STAGE:h}/sheet; [[ $SHEET -nt $ROOT/scripts/tools/sheet.swift ]] || swiftc -O $ROOT/scripts/tools/sheet.swift -o $SHEET
if [[ -z $NOBUILD ]]; then
  zsh $ROOT/scripts/build.sh >/tmp/lowtide-$NAME-build.log 2>&1 || { grep -E "error|failed" /tmp/lowtide-$NAME-build.log | sort -u | head -40; exit 1; }
fi
TEST_HOME=$HOME/Library/Developer/Lowtide/home-$NAME
if [[ -n $EMPTY ]]; then TEST_HOME=$TEST_HOME-empty; rm -rf $TEST_HOME
elif [[ ! -d $TEST_HOME/data ]]; then
  mkdir -p $TEST_HOME/data
  for file in cleanup commandbar installed-apps ledger network-baseline nightshift skipped-updates toolchain-scans; do
    cp -c "$HOME/Library/Application Support/dev.lowtide.app/$file.json" $TEST_HOME/data/ 2>/dev/null
  done
fi
PAGES=("$@")
[[ ${#PAGES} -gt 0 ]] || PAGES=(${(f)"$(grep -oE '"(home|[a-z]+/[a-z-]+)"' $ROOT/Sources/Lowtide/App/Pages.swift | tr -d '"' | sort -u)"})
mkdir -p $OUT
PID=$(pgrep -f "$LOWTIDE_APP/Contents/MacOS/Lowtide" | head -1)
if [[ -z $PID ]]; then
  open -g -n --env LOWTIDE_HOME=$TEST_HOME "$LOWTIDE_APP" --args --page ${PAGES[1]} -ApplePersistenceIgnoreState YES
  for i in {1..40}; do sleep 0.25; PID=$(pgrep -f "$LOWTIDE_APP/Contents/MacOS/Lowtide" | head -1); [[ -n $PID ]] && $STAGE $PID window >/dev/null && break; done
  sleep ${WARM:-3}
fi
$STAGE $PID send size ${=SIZE:-1280 820}
$STAGE $PID send theme ${THEME:-situation}
$STAGE $PID send privacy ${PRIVACY:-off}
for page in $PAGES; do
  $STAGE $PID send page $page
  sleep ${WAIT:-1.5}
  screencapture -o -x -l $($STAGE $PID window) $OUT/${page//\//-}.png || echo "no capture: $page"
done
[[ -n $KEEP ]] || kill $PID
echo "$OUT ($PID)"
