#!/system/bin/sh
# Package-scoped guardian. Never hosts HTTP or alters other applications.
directory=$1
package=$2
uid=$3
user=$4
case "$package:$uid:$user" in io.xlist.rebuild:[0-9]*:[0-9]*) ;; *) exit 2 ;; esac
case "$directory" in /data/user/[0-9]*/io.xlist.rebuild/files|/data/data/io.xlist.rebuild/files) ;; *) exit 2 ;; esac
marker="$directory/lan-root-run"
heartbeat="$directory/lan-root-heartbeat"
pidfile="$directory/lan-root-pid"
lock="$directory/lan-root-lock"
if [ -r "$pidfile" ]; then
  previous=$(cat "$pidfile")
  case "$previous" in ''|*[!0-9]*) ;; *)
    if kill -0 "$previous" 2>/dev/null && tr '\000' ' ' <"/proc/$previous/cmdline" | grep -Fq "$directory/lan-root-guard.sh"; then exit 0; fi ;;
  esac
fi
rmdir "$lock" 2>/dev/null
mkdir "$lock" 2>/dev/null || exit 0
printf '%s' "$$" >"$pidfile"
chown "$uid:$uid" "$pidfile" "$lock"
tracked=''
original=''
restore_oom() {
  case "$tracked:$original" in *[!0-9:-]*|:*) return ;; esac
  if [ -r "/proc/$tracked/cmdline" ] && [ "$(awk '/^Uid:/{print $2}' "/proc/$tracked/status")" = "$uid" ] && [ "$(tr '\000' ' ' <"/proc/$tracked/cmdline" | sed 's/ *$//')" = "$package" ]; then
    printf '%s' "$original" >"/proc/$tracked/oom_score_adj" 2>/dev/null
  fi
}
cleanup() {
  restore_oom
  if [ "$(cat "$pidfile" 2>/dev/null)" = "$$" ]; then rm -f "$pidfile" "$heartbeat"; rmdir "$lock" 2>/dev/null; fi
}
trap cleanup EXIT
trap 'exit 0' TERM INT
failures=0
while [ -f "$marker" ]; do
  # ColorOS task dismissal also sets stopped=true. Match its observed system
  # exit reason, rather than overriding a real USER REQUESTED / FORCE STOP.
  if dumpsys package "$package" | grep "User $user:" | grep -q 'stopped=true'; then
    exitinfo=$(dumpsys activity exit-info "$package" | sed -n '/ApplicationExitInfo #0:/,/ApplicationExitInfo #1:/p' | sed '$d')
    if ! { printf '%s' "$exitinfo" | grep -q 'reason=13 (OTHER KILLS BY SYSTEM)' && printf '%s' "$exitinfo" | grep -Fq 'due to o-stop(40)'; }; then
      rm -f "$marker"; break
    fi
  fi
  pid=''
  for candidate in $(pidof "$package"); do
    if [ "$(awk '/^Uid:/{print $2}' "/proc/$candidate/status" 2>/dev/null)" = "$uid" ]; then pid=$candidate;break;fi
  done
  if [ -n "$pid" ] && [ -r "/proc/$pid/oom_score_adj" ]; then
    if [ "$tracked" != "$pid" ]; then restore_oom; tracked=$pid;original=$(cat "/proc/$pid/oom_score_adj"); fi
    if printf '%s' -1000 >"/proc/$pid/oom_score_adj" 2>/dev/null; then
      date +%s >"$heartbeat";chown "$uid:$uid" "$heartbeat"
    fi
  fi
  port=$(cat "$directory/lan-root-port" 2>/dev/null)
  case "$port" in ''|*[!0-9]*) break ;; esac
  if [ -n "$pid" ] && ss -ltn | grep -Eq ":$port[[:space:]]"; then
    failures=0
  else
    # Bounded recovery; do not launch activities or fight permanent failures.
    if [ "$failures" -ge 3 ]; then rm -f "$marker"; break; fi
    if ip -4 addr | grep -q 'inet .* scope global'; then
      am start-foreground-service --user "$user" -n "$package/io.xlist.share.LanShareService" -a io.xlist.lan.RESTORE >/dev/null 2>&1
      failures=$((failures+1))
    fi
  fi
  sleep 10
done
