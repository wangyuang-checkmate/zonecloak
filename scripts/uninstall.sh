#!/bin/bash
# ZoneCloak uninstaller.
#
#   bash uninstall.sh [--dry-run] [--force]
#
# ZoneCloak 0.3 (a system helper and an agent):
#   1. The app undoes its own changes: "zonecloak restore --wait" puts back what it changed in this
#      person's preferences (the region format, the city keys).
#   2. Its agent is taken out of launchd, so that nothing reports to the helper any more and the
#      app's own fallback (it freezes the protected apps when the helper is silent) cannot start.
#   3. Through sudo, which asks for the password once: an update that is under way is stopped (its
#      job leaves launchd and puts back what it had changed). Then the system helper puts back
#      everything it changed ("dev.lumen.helper admin restore-all": the system's zone first, with
#      the protected apps still frozen, then the fixes and the city keys, and then it lets the
#      apps go). Only when
#      that reports success is it taken out of launchd, and are its program, its launchd job, its
#      data, the authorization right dev.lumen.helper.manage and the app removed. If the helper
#      cannot put everything back, nothing of it is removed and the agent is started again. A
#      helper that another account installed is left alone (without --force): that account's
#      agent and its own changes can only be put back from that account.
#   4. The agent's launchd job, the state directory, and the app's own preferences go.
#
# ZoneCloak 0.1 and 0.2 (the app was all there was): with the app in place (in /Applications,
# else in ~/Applications) the app undoes its own
# changes: "zonecloak restore --wait" puts back everything the tool changed outside itself.
# Only when that reports success is the app asked to quit and are the state directory, the app
# and the app's own preferences removed. If it reports conflicts or fails, its output is shown
# and nothing more is changed.
#
# With the app gone (dragged to the Trash) what is left of its knowledge is the record it kept
# in the state directory of everything it wrote outside its own files. The script then goes
# through the fixed list of preference keys the tool can write and removes a key only when that
# record names it and its current value is one the tool writes. Every other key on the list
# that is set is somebody else's as far as this script can tell: it is printed with the command
# that removes it. After that the state directory and the app's own preferences are removed.
# A login item the record names cannot be taken back without the app; the script says where a
# person can remove it, and exits with 3.
#
# Nothing is run from, and nothing is removed of, a ZoneCloak.app that does not say in its
# Info.plist that it is one. A copy of the app that Spotlight knows of somewhere else stops the
# clean-up without the app: that copy is not gone, and should undo its own changes.
#
# This script downloads nothing and never kills a process. It is run by the person who used the
# app, without sudo; for 0.3 it asks sudo for the part that needs an administrator, after saying
# what that part will do.
#
# Options:      --dry-run        print what would be done and change nothing
#               --force          go on where the script would otherwise stop; it says what stays behind
# Environment:  ZC_INSTALL_DIR   look for the app in this directory only (CI)
#               ZC_HOME          the state directory, as the app itself understands the variable (CI)
# Exit status:  0 removed
#               1 stopped; nothing more was changed
#               2 usage
#               3 removed, except for something the message names
#               6 the app's restore, or the system helper's, left conflicts; nothing was removed
#
# Test hook: when ZC_TEST_ROOT names a directory that holds the file ".zonecloak-test-root",
# /Applications, /Library and /usr/libexec/PlistBuddy are looked for under that directory and its
# bin/ is searched for commands first (ci/tests/test_scripts.py builds such a directory). sudo is
# then that directory's bin/sudo, which cannot make anybody root: the test hook never reaches the
# real sudo. The script says so on standard error. A ZC_TEST_ROOT without that file stops the
# script, so the variable alone can neither redirect anything nor let a broken test run against
# the real system.
#
# Written for the bash 3.2 that macOS ships as /bin/bash. The whole script is the body of
# main(), which the last line calls: a copy that was cut short defines and runs nothing.

main() {
  bundle_id='app.zonecloak.ZoneCloak'
  app_name='ZoneCloak.app'
  helper_label='dev.lumen.helper'
  agent_label='dev.lumen.agent'

  if [ -z "${BASH_VERSION:-}" ]; then
    echo "请用 bash 运行 / Run this with bash." >&2
    exit 1
  fi
  set -u
  set -o pipefail
  newline=$'\n'

  # --- messages: Chinese first, then English; colour only when both streams are a terminal ------
  bold=''; red=''; plain=''
  if [ -t 1 ] && [ -t 2 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
    bold=$'\033[1m'; red=$'\033[31m'; plain=$'\033[0m'
  fi
  tell() { printf '%s\n' "$@"; }     # not called "say": a Mac has a program of that name
  warn() { printf '%s\n' "$@" >&2; }
  step() { printf '%s==>%s %s\n' "$bold" "$plain" "$1"; }
  # fail CHINESE ENGLISH  Stops the script. Whatever was going to be removed is still there.
  fail() {
    printf '%s错误：%s%s\n' "$red" "$plain" "$1" >&2
    printf '%sError:%s %s\n' "$red" "$plain" "$2" >&2
    exit 1
  }
  usage() {
    tell "用法 / Usage: bash uninstall.sh [--dry-run] [--force]" \
        "  --dry-run   只列出将要做的事，不做任何改动 / print what would be done and change nothing" \
        "  --force     该停下的地方照样继续，并说明留下了什么 / go on where the script would stop, and say what stays behind"
  }

  # --- helpers -----------------------------------------------------------------------------------
  # A dangling symbolic link is in the way just as much as a file is.
  exists() { [ -e "$1" ] || [ -L "$1" ]; }

  # bundle_running APP  0 if a process runs from that bundle's zonecloak, 1 if none does, 2 if
  # that cannot be told. The path is matched as literal text (as a regular expression, a dot or
  # a parenthesis in a directory name would change the answer) and anywhere in the command
  # line, because the system may report the same file under a longer name (/private/tmp for /tmp).
  bundle_running() {
    text="$1/Contents/MacOS/zonecloak"
    pattern=''
    while [ -n "$text" ]; do
      char="${text:0:1}"
      text="${text:1}"
      case "$char" in
        "\\"|'.'|'^'|'$'|'*'|'+'|'?'|'('|')'|'['|']'|'{'|'}'|'|') pattern="$pattern\\$char" ;;
        *) pattern="$pattern$char" ;;
      esac
    done
    pgrep -f "$pattern" >/dev/null 2>&1
    case $? in
      0) return 0 ;;
      1) return 1 ;;
      *) return 2 ;;
    esac
  }

  # wait_gone APP  0 once nothing runs from that bundle, 1 if something still does after 30 s,
  # 2 if it cannot be told. It counts polls, not seconds, so a test can replace sleep.
  wait_gone() {
    polls=0
    while :; do
      bundle_running "$1"
      case $? in
        1) return 0 ;;
        0) ;;
        *) return 2 ;;
      esac
      [ "$polls" -lt 60 ] || return 1
      polls=$((polls + 1))
      sleep 0.5
    done
  }

  # is_ours APP  Whether the bundle says, in its Info.plist, that it is ZoneCloak. Only such a
  # bundle is run and removed. One that names another identifier is somebody else's app, and
  # one that says nothing may be anything.
  is_ours() {
    found_id=''
    if [ -f "$1/Contents/Info.plist" ]; then
      found_id="$("$plistbuddy" -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null </dev/null)" || found_id=''
    fi
    [ "$found_id" = "$bundle_id" ]
  }

  # read_record  The tool's own record of what it wrote outside its files: manifest.json in the
  # state directory. It is read as text with all white space taken out, so that it does not
  # matter how the app laid the file out; ManifestTests (Tests/ZCCoreTests) holds the app to the
  # forms looked for below. Returns 1, with nothing read, when there is no such file.
  read_record() {
    record="$state_dir/manifest.json"
    record_text=''
    if [ ! -f "$record" ] || [ -L "$record" ] || [ ! -r "$record" ]; then
      return 1
    fi
    record_text="$(<"$record")" || record_text=''
    record_text="${record_text//[[:space:]]/}"
    [ -n "$record_text" ]
  }

  # recorded DOMAIN KEY  Whether that record names this preference key.
  recorded() {
    read_record || return 1
    case "$record_text" in
      *"\"domain\":\"$1\",\"key\":\"$2\""*) return 0 ;;
    esac
    return 1
  }

  # login_item_recorded  Whether that record says the tool registered itself to start at login.
  login_item_recorded() {
    read_record || return 1
    case "$record_text" in
      *'"target":{"loginItem":{}}'*) return 0 ;;
    esac
    return 1
  }

  # session_variable_recorded NAME VALUE  Whether that record says the tool itself put this
  # value into the login session under this name (the self-check does, for a few seconds, and a
  # tool that died in those seconds left it there). The slash of a zone's name may be written as
  # it is or with a backslash before it.
  session_variable_recorded() {
    read_record || return 1
    escaped_value="${2//\//\\/}"
    case "$record_text" in
      *"\"ours\":{\"string\":{\"_0\":\"$2\"}},\"target\":{\"sessionEnv\":{\"name\":\"$1\"}}"*) return 0 ;;
      *"\"ours\":{\"string\":{\"_0\":\"$escaped_value\"}},\"target\":{\"sessionEnv\":{\"name\":\"$1\"}}"*) return 0 ;;
    esac
    return 1
  }

  # check_session_variable MODE NAME  A time zone variable in the login session. MODE "clean":
  # removed when the tool's record names it with the value it has now; anything else is somebody
  # else's, or nobody can tell whose, and is printed with the command that removes it.
  check_session_variable() {
    session_value="$(launchctl getenv "$2" 2>/dev/null </dev/null)" || session_value=''
    [ -n "$session_value" ] || return 0
    if [ "$1" = clean ] && session_variable_recorded "$2" "$session_value"; then
      if [ "$dry_run" -eq 1 ]; then
        tell "  [dry-run] 将移除会话变量 / would remove the session variable: $2=$session_value"
      elif launchctl unsetenv "$2" >/dev/null 2>&1 </dev/null; then
        tell "  已移除会话变量 / removed the session variable: $2=$session_value"
      else
        incomplete=1
        tell "  没能移除会话变量 / could not remove the session variable: $2=$session_value" \
            "    请手动执行 / run it yourself: launchctl unsetenv $2"
      fi
      return 0
    fi
    session_left="$session_left $2=$session_value"
  }

  # check_key MODE DOMAIN KEY TYPE VALUE...
  # One key of the fixed list. MODE "clean": remove it if the tool's record names it and its
  # current value is one of VALUE and of TYPE, which is what the tool writes; print it with the
  # command that removes it otherwise. MODE "report": only print what is there. A key that is
  # not set is passed over in silence.
  check_key() {
    key_mode="$1"
    key_domain="$2"
    key_name="$3"
    key_type="$4"
    shift 4
    current="$(defaults read "$key_domain" "$key_name" 2>/dev/null </dev/null)" || return 0
    kind="$(defaults read-type "$key_domain" "$key_name" 2>/dev/null </dev/null)" || kind=''
    written_by_tool=0
    case "$kind" in
      *"$key_type"*)
        while [ "$#" -gt 0 ]; do
          [ "$current" != "$1" ] || written_by_tool=1
          shift
        done
        ;;
    esac
    # A dictionary or an array comes back as several lines; the first is enough to recognise it.
    shown="${current%%"$newline"*}"
    [ "$shown" = "$current" ] || shown="$shown ..."
    remove_command="defaults delete $key_domain $key_name"
    keys_seen=$((keys_seen + 1))
    if [ "$key_mode" = report ]; then
      tell "  还在 / still set: $key_domain $key_name = $shown" \
          "    删除它 / to remove it: $remove_command"
    elif [ "$written_by_tool" -ne 1 ]; then
      tell "  保留（不是 ZoneCloak 会写入的值）/ kept (not a value ZoneCloak writes): $key_domain $key_name = $shown" \
          "    如需删除 / to remove it: $remove_command"
    elif ! recorded "$key_domain" "$key_name"; then
      # The same value as the tool's is no proof: a person, or another program, may have set it.
      tell "  保留（ZoneCloak 没有写过它的记录）/ kept (ZoneCloak has no record of writing it): $key_domain $key_name = $shown" \
          "    如需删除 / to remove it: $remove_command"
    elif [ "$dry_run" -eq 1 ]; then
      tell "  [dry-run] 将删除 / would remove: $key_domain $key_name = $shown"
    elif defaults delete "$key_domain" "$key_name" >/dev/null 2>&1 </dev/null; then
      tell "  已删除 / removed: $key_domain $key_name = $shown"
    else
      incomplete=1
      tell "  没能删除 / could not remove: $key_domain $key_name = $shown" \
          "    请手动执行 / run it yourself: $remove_command"
    fi
  }

  # check_fixed_list MODE  Everything the tool can have written outside its own files that a
  # shell can still look at once the tool's own record of it is gone.
  check_fixed_list() {
    keys_seen=0
    check_key "$1" com.google.Chrome WebRtcIPHandling string disable_non_proxied_udp default_public_interface_only
    check_key "$1" com.google.Chrome DefaultGeolocationSetting integer 2
    check_key "$1" com.microsoft.Edge WebRtcLocalhostIpHandling string disable_non_proxied_udp default_public_interface_only
    check_key "$1" com.microsoft.Edge DefaultGeolocationSetting integer 2
    [ "$keys_seen" -gt 0 ] || tell "  Chrome、Edge：清单里的策略键都没有设置 / Chrome, Edge: none of the policy keys on the list is set"

    # Firefox keeps these inside dictionary-valued policies, which a shell cannot edit without
    # putting whatever else is in them at risk. They are only pointed out.
    firefox=''
    domain_dump="$(defaults read org.mozilla.firefox 2>/dev/null </dev/null)" || domain_dump=''
    for pref in media.peerconnection.ice.default_address_only media.peerconnection.ice.no_host \
                media.peerconnection.ice.proxy_only_if_behind_proxy; do
      case "$domain_dump" in
        *"$pref"*) firefox="$firefox    org.mozilla.firefox  Preferences > $pref$newline" ;;
      esac
    done
    permissions="$(defaults read org.mozilla.firefox Permissions 2>/dev/null </dev/null)" || permissions=''
    case "$permissions" in
      *Location*) firefox="$firefox    org.mozilla.firefox  Permissions > Location$newline" ;;
    esac
    if [ -n "$firefox" ]; then
      tell "  Firefox：策略里还有 ZoneCloak 可能写入的项。脚本不改字典型策略，请手动移除：" \
          "  Firefox: its policies still hold entries ZoneCloak may have written. This script does not edit dictionary policies; remove them by hand:"
      printf '%s' "$firefox"
      tell "    查看 / look at them: defaults read org.mozilla.firefox"
    fi

    # A variable the tool's record names with its present value is the tool's own and is
    # removed. Without that nothing says who set it, so it is left alone and pointed out.
    session_left=''
    check_session_variable "$1" TZ
    check_session_variable "$1" __XPC_TZ
    if [ -n "$session_left" ]; then
      tell "  登录会话里设着时区变量（${session_left# }）。脚本无法确认是谁设的，没有动；不是你自己设的话，执行：" \
          "  The login session has time zone variables set (${session_left# }). This script cannot tell who set them and left them alone; if it was not you, run:" \
          "    launchctl unsetenv TZ" \
          "    launchctl unsetenv __XPC_TZ"
    fi
  }

  # state_dir_is_ours  The state directory is removed as a whole, so it had better be one. The
  # usual location is the tool's by name. A ZC_HOME is taken at its word only if it holds
  # nothing but the files the tool writes there: 0.2's, and the agent's since 0.3.0 (agent.json,
  # languages.json, migrated-protected.json, update.json, the app's window-opening mark, the
  # tests' debug pictures), each also as a copy set aside or a write that was cut short.
  state_dir_is_ours() {
    foreign_entry=''
    [ "$state_is_default" -eq 0 ] || return 0
    for entry in "$state_dir"/* "$state_dir"/.[!.]* "$state_dir"/..?*; do
      exists "$entry" || continue    # a pattern that matched nothing
      case "${entry##*/}" in
        config.json|state.json|manifest.json|state.lock|inbox|outbox|canary|logs|migrated-protected.json) ;;
        agent.json|languages.json|update.json|window-opening|debug) ;;
        config.json.unreadable-*|state.json.unreadable-*|manifest.json.unreadable-*) ;;
        agent.json.unreadable-*|languages.json.unreadable-*) ;;
        .config.json.*.tmp|.state.json.*.tmp|.manifest.json.*.tmp|.DS_Store) ;;
        .agent.json.*.tmp|.languages.json.*.tmp|.update.json.*.tmp|.migrated-protected.json.*.tmp) ;;
        *)
          foreign_entry="${entry##*/}"
          return 1
          ;;
      esac
    done
    return 0
  }

  # remove_state_dir  Returns 1 if the directory is still there afterwards.
  remove_state_dir() {
    if ! exists "$state_dir"; then
      tell "  没有状态目录 / there is no state directory: $state_dir"
      return 0
    fi
    if [ ! -d "$state_dir" ] || [ -L "$state_dir" ]; then
      warn "  状态目录不是普通目录，没有动它：$state_dir" \
           "  The state directory is not a plain directory; it was left alone: $state_dir"
      return 1
    fi
    if ! state_dir_is_ours; then
      warn "  ZC_HOME 指向的目录里有不是 ZoneCloak 的东西（${foreign_entry}），没有删除：$state_dir" \
           "  The directory ZC_HOME names holds something that is not ZoneCloak's ($foreign_entry); it was not removed: $state_dir"
      return 1
    fi
    if [ "$dry_run" -eq 1 ]; then
      tell "  [dry-run] 将删除状态目录 / would remove the state directory: $state_dir"
      return 0
    fi
    rm -rf -- "$state_dir" 2>/dev/null
    if exists "$state_dir"; then
      warn "  没能删除状态目录 / the state directory could not be removed: $state_dir"
      return 1
    fi
    tell "  已删除状态目录 / removed the state directory: $state_dir"
  }

  # remove_own_preferences  What macOS keeps as preferences for the app and its two helpers,
  # under their bundle identifiers. These are the tool's own, so there is nothing to compare.
  # restore_user_prefs_046  The browsers' policies 0.4.6's helper wrote into this person's
  # preferences go back, three-way, here as this person: root's part (r_undo_046) only handed the
  # lines over, in a file in root's temporary directory that it gave to this account. A file of
  # another owner, a link, or a line of another account or shape is left. Sets incomplete.
  restore_user_prefs_046() {
    tab="$(printf '\t')"
    for handed in "$sysroot/private/var/tmp"/zonecloak-userprefs.??????; do
      [ -f "$handed" ] && [ ! -L "$handed" ] || continue
      [ -O "$handed" ] || continue
      while IFS="$tab" read -r p_uid p_domain p_key p_original p_ours; do
        [ "$p_uid" = "$user_id" ] || continue
        case "$p_domain" in ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-]*) continue ;; esac
        case "$p_key" in ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) continue ;; esac
        if [ "$p_original" != - ]; then
          tell "  ${p_domain} ${p_key}：原来有值，只能手动改回 / had a value before, to put back by hand"
          continue
        fi
        p_now="$(defaults read "$p_domain" "$p_key" 2>/dev/null </dev/null)" || p_now=''
        p_ours_text=''
        p_rest="$p_ours,"
        p_match=0
        while [ -n "$p_rest" ]; do
          p_one="${p_rest%%,*}"
          p_rest="${p_rest#*,}"
          [ -n "$p_one" ] || continue
          p_ours_text="$(printf '%s' "$p_one" | base64 -D 2>/dev/null || printf '%s' "$p_one" | base64 -d 2>/dev/null)"
          [ -n "$p_now" ] && [ "$p_now" = "$p_ours_text" ] && p_match=1
        done
        if [ "$p_match" -ne 1 ]; then
          tell "  ${p_domain} ${p_key} 后来被改过或已不在，保持现状 / was changed since or is gone, left as it is"
        elif defaults delete "$p_domain" "$p_key" >/dev/null 2>&1 </dev/null; then
          tell "  已删除 / removed: $p_domain $p_key"
        else
          incomplete=1
          tell "  没能删除 / could not remove: $p_domain $p_key"
        fi
      done <"$handed"
      rm -f -- "$handed" 2>/dev/null
    done
  }

  remove_own_preferences() {
    for own_domain in app.zonecloak.ZoneCloak app.zonecloak.ZCProbe app.zonecloak.ZCProbeSandboxed; do
      defaults read "$own_domain" >/dev/null 2>&1 </dev/null || continue    # there is no such domain
      if [ "$dry_run" -eq 1 ]; then
        tell "  [dry-run] 将删除偏好设置 / would remove the preferences: $own_domain"
      elif defaults delete "$own_domain" >/dev/null 2>&1 </dev/null; then
        tell "  已删除偏好设置 / removed the preferences: $own_domain"
      else
        incomplete=1
        tell "  没能删除偏好设置 / could not remove the preferences: $own_domain" \
             "    请手动执行 / run it yourself: defaults delete $own_domain"
      fi
    done
  }

  # remove_folder PATH  One folder the system made for the app. A link, or something that is not
  # a folder, was not made that way and is left alone.
  remove_folder() {
    exists "$1" || return 0
    if [ -L "$1" ] || [ ! -d "$1" ]; then
      return 0
    fi
    if [ "$dry_run" -eq 1 ]; then
      tell "  [dry-run] 将删除 / would remove: $1"
      return 0
    fi
    rm -rf -- "$1" 2>/dev/null
    if exists "$1"; then
      incomplete=1
      tell "  没能删除 / could not remove: $1"
    else
      tell "  已删除 / removed: $1"
    fi
  }

  # remove_own_folders  What the system keeps for the app and its two helpers, by bundle
  # identifier. In this user's private cache and temporary folders: a folder named after the
  # identifier, and one per helper process of the web view, named "<helper>+<identifier>"
  # (measured on macOS 15, 26 and 27). Under ~/Library: the usual per-app places; none of them
  # was seen after a run there, they are removed should a system make them.
  remove_own_folders() {
    for own in app.zonecloak.ZoneCloak app.zonecloak.ZCProbe app.zonecloak.ZCProbeSandboxed; do
      for setting in DARWIN_USER_CACHE_DIR DARWIN_USER_TEMP_DIR; do
        private="$(getconf "$setting" 2>/dev/null)" || continue
        private="${private%/}"
        case "$private" in
          /?*/?*) ;;
          *) continue ;;
        esac
        remove_folder "$private/$own"
        for helper in "$private"/*+"$own"; do
          remove_folder "$helper"    # a pattern that matched nothing names nothing that exists
        done
      done
      [ -n "$home_dir" ] || continue
      remove_folder "$home_dir/Library/Caches/$own"
      remove_folder "$home_dir/Library/HTTPStorages/$own"
      remove_folder "$home_dir/Library/WebKit/$own"
      remove_folder "$home_dir/Library/Saved Application State/$own.savedState"
    done
  }

  # other_copies  Copies of the app that Spotlight knows of outside the Trash, one per line.
  # Nothing is printed when it knows of none, or cannot be asked.
  other_copies() {
    found="$(mdfind "kMDItemCFBundleIdentifier == '$bundle_id'" 2>/dev/null </dev/null)" || return 0
    [ -n "$found" ] || return 0
    printf '%s\n' "$found" | while IFS= read -r copy; do
      case "$copy" in
        /?*/"$app_name") ;;
        *) continue ;;
      esac
      case "$copy" in
        */.Trash/*|*/.Trashes/*) continue ;;
      esac
      if [ -d "$copy" ] && is_ours "$copy"; then printf '%s\n' "$copy"; fi
    done
  }

  # remove_app APP  Returns 1 if the bundle is still there afterwards.
  remove_app() {
    case "$1" in
      /?*/"$app_name") ;;
      *) return 1 ;;
    esac
    if [ "$dry_run" -eq 1 ]; then
      tell "  [dry-run] 将删除 / would remove: $1"
      return 0
    fi
    rm -rf -- "$1" 2>/dev/null
    if exists "$1"; then
      warn "  没能删除，请把它拖进废纸篓 / could not be removed; drag it to the Trash: $1"
      return 1
    fi
    tell "  已删除 / removed: $1"
  }

  # ===============================================================================================
  # root_part FORCE TEST_ROOT
  #
  # The part of a 0.3 uninstallation that needs an administrator, run as root through sudo as the
  # text of this function (declare -f), like the installer's. The helper first puts back what it
  # changed; only then are its job, its files, the authorization right and the app removed. Exit
  # status: 0 removed, 3 removed except for something it names, 6 the helper could not put
  # everything back (nothing removed), 1 stopped before anything was removed.
  # ===============================================================================================
  root_part() {
    r_force="$1"
    r_root="$2"
    set -u
    set -o pipefail
    r_tell() { printf '%s\n' "$@"; }
    r_warn() { printf '%s\n' "$@" >&2; }
    r_exists() { [ -e "$1" ] || [ -L "$1" ]; }
    if [ -n "$r_root" ]; then
      case "$r_root" in
        /?*) ;;
        *) r_warn "Error: the test root is not an absolute path"; exit 1 ;;
      esac
      [ -f "$r_root/.zonecloak-test-root" ] || { r_warn "Error: not a test root: $r_root"; exit 1; }
    fi
    PATH="${r_root:+$r_root/bin:}/usr/bin:/bin:/usr/sbin:/sbin"
    export PATH
    r_label='dev.lumen.helper'
    r_right='dev.lumen.helper.manage'
    r_helper="$r_root/Library/PrivilegedHelperTools/$r_label"
    r_plist="$r_root/Library/LaunchDaemons/$r_label.plist"
    r_data="$r_root/Library/Application Support/$r_label"
    r_pub="$r_root/Library/Application Support/$r_label.pub"
    r_apps="$r_root/Applications"
    r_plistbuddy="$r_root/usr/libexec/PlistBuddy"
    r_left=0
    r_keep_data=0
    r_salvage=0
    missing=''
    for tool in cat chown head launchctl mktemp rm security sleep; do
      command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
    done
    [ -x "$r_plistbuddy" ] || missing="$missing PlistBuddy"
    if [ -n "$missing" ]; then r_warn "缺少命令 / Missing commands:$missing"; exit 1; fi
    trap '' HUP INT TERM    # once it removes things, it removes them all

    # r_ours APP  The bundle says in its Info.plist that it is ZoneCloak.
    r_ours() {
      [ -d "$1" ] && [ ! -L "$1" ] && [ -f "$1/Contents/Info.plist" ] || return 1
      [ "$("$r_plistbuddy" -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null </dev/null)" = app.zonecloak.ZoneCloak ]
    }
    # r_b64 TEXT  The text a base64 field holds ("-": none). macOS's base64 decodes with -D,
    # others with -d.
    r_b64() {
      printf '%s' "$1" | base64 -D 2>/dev/null || printf '%s' "$1" | base64 -d 2>/dev/null
    }
    # r_b64_name FIELD  The name (a defaults domain or key) a base64 field holds, printed only
    # when the field is base64 and the name checks as UndoList's identifiers do: letters and
    # digits, then also ".", "_" and "-", 128 at most; never an option, never a path.
    r_b64_name() {
      case "$1" in ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=]*) return 1 ;; esac
      r_name="$(r_b64 "$1")" || return 1
      case "$r_name" in
        [ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789]*) ;;
        *) return 1 ;;
      esac
      case "$r_name" in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) return 1 ;; esac
      [ "${#r_name}" -le 128 ] || return 1
      printf '%s\n' "$r_name"
    }
    # r_b64_in TEXT FIELD  TEXT is one of the base64 values of FIELD (several are joined by ",").
    r_b64_in() {
      r_in_text="$1"
      r_in_rest="$2,"
      while [ -n "$r_in_rest" ]; do
        r_in_one="${r_in_rest%%,*}"
        r_in_rest="${r_in_rest#*,}"
        [ -n "$r_in_one" ] && [ "$(r_b64 "$r_in_one")" = "$r_in_text" ] && return 0
      done
      return 1
    }
    # r_undo_046  Puts back, three-way, what the helper of 0.4.6 or later changed, by the list it
    # keeps next to its record (undo-0.4.6.txt). Only fixed commands on names checked here; a line
    # of a kind it does not know, or whose names do not check, is said and left. Values are never
    # printed: they are the person's (a computer's name, a network's interface).
    r_undo_046() {
      r_undo="$r_data/undo-0.4.6.txt"
      [ -f "$r_undo" ] && [ ! -L "$r_undo" ] || return 0
      [ "$(head -n 1 "$r_undo" 2>/dev/null)" = 'zonecloak-undo 1' ] || {
        r_left=1
        r_warn "  0.4.6 的还原清单读不懂，没有照它改回 / 0.4.6's undo list is not one this script reads; nothing was put back by it"
        return 0
      }
      r_tell "==> 按记录改回 0.4.6 的改动 / Putting back what 0.4.6 changed, by its list"
      r_smb="$r_root/Library/Preferences/SystemConfiguration/com.apple.smb.server"
      r_tab="$(printf '\t')"
      r_userprefs=''
      r_first=1
      while IFS="$r_tab" read -r r_kind r_f1 r_f2 r_f3 r_f4 r_f5; do
        if [ "$r_first" -eq 1 ]; then r_first=0; continue; fi
        case "$r_kind" in
          '') continue ;;
          pf-anchor)
            [ "$r_f1" = com.apple/251.ZoneCloakTunnel ] || { r_warn "  未知的 pf 锚点，没有动 / an anchor of another name, left alone"; continue; }
            if pfctl -a "$r_f1" -F all >/dev/null 2>&1 </dev/null; then
              r_tell "  已清空 pf 锚点 / emptied the pf anchor $r_f1"
            else
              r_warn "  没能清空 / could not empty it:" "    sudo pfctl -a $r_f1 -F all"
            fi
            case "$r_f2" in
              ''|-|*[!0-9]*) ;;
              *) pfctl -X "$r_f2" >/dev/null 2>&1 </dev/null || r_warn "  没能交还 pf 的启用引用 / could not give back pf's reference (it ends when the Mac restarts)" ;;
            esac
            ;;
          wifi-power)
            case "$r_f1" in [abcdefghijklmnopqrstuvwxyz]*[0123456789]) ;; *) r_warn "  网卡名不对，没有动 / not an interface name, left alone"; continue ;; esac
            case "$r_f1" in *[!abcdefghijklmnopqrstuvwxyz0123456789]*) r_warn "  网卡名不对，没有动 / not an interface name, left alone"; continue ;; esac
            r_now="$(networksetup -getairportpower "$r_f1" 2>/dev/null </dev/null)"
            case "$r_now" in *': On') r_now=on ;; *': Off') r_now=off ;; *) r_now='' ;; esac
            if [ -z "$r_now" ]; then
              r_warn "  读不到无线局域网的电源，没有动 / could not read the Wi-Fi power, left it"
            elif [ "$r_now" != "$r_f3" ]; then
              r_tell "  无线局域网的电源后来被改过，保持现状 / the Wi-Fi power was changed since, left as it is"
            elif [ "$r_f2" != "$r_f3" ] && { [ "$r_f2" = on ] || [ "$r_f2" = off ]; }; then
              if networksetup -setairportpower "$r_f1" "$r_f2" >/dev/null 2>&1 </dev/null; then
                r_tell "  无线局域网的电源已改回 / put the Wi-Fi power back"
              else
                r_left=1
                r_warn "  没能改回无线局域网的电源 / could not put the Wi-Fi power back"
              fi
            fi
            ;;
          smb)
            case "$r_f1" in NetBIOSName|ServerDescription) ;; *) r_warn "  未知的文件共享设置，没有动 / an unknown file sharing setting, left alone"; continue ;; esac
            r_now="$(defaults read "$r_smb" "$r_f1" 2>/dev/null </dev/null)" || r_now=''
            if ! r_b64_in "$r_now" "$r_f3"; then
              r_tell "  $r_f1 后来被改过，保持现状 / $r_f1 was changed since, left as it is"
            elif if [ "$r_f2" = - ]; then
                   defaults delete "$r_smb" "$r_f1" >/dev/null 2>&1 </dev/null
                 else
                   defaults write "$r_smb" "$r_f1" -string "$(r_b64 "$r_f2")" >/dev/null 2>&1 </dev/null
                 fi; then
              r_tell "  $r_f1 已改回 / put back"
            else
              r_left=1
              r_warn "  没能改回 / could not put back: $r_f1"
            fi
            ;;
          defaults-user)
            # The person's own preferences: root does not write them. The line goes to the
            # person's part of the script (restore_user_prefs_046), which runs as them after this.
            case "$r_f1" in ''|*[!0123456789]*) r_warn "  账户号不对，没有动 / not an account number, left alone"; continue ;; esac
            if [ "$r_f1" != "${SUDO_UID:-}" ]; then
              r_warn "  另一个账户的偏好设置，留给那个账户 / another account's preferences, left to that account"
              continue
            fi
            if [ -z "$r_userprefs" ]; then
              r_userprefs="$(mktemp "$r_root/private/var/tmp/zonecloak-userprefs.XXXXXX" 2>/dev/null </dev/null)" || r_userprefs=''
              if [ -z "$r_userprefs" ] || ! chown "$r_f1" "$r_userprefs" >/dev/null 2>&1; then
                [ -z "$r_userprefs" ] || rm -f -- "$r_userprefs" 2>/dev/null
                r_userprefs=''
                r_left=1
                r_warn "  没能把浏览器策略交给你自己的部分去改回 / could not hand the browsers' policies to your own part"
                continue
              fi
            fi
            printf '%s\t%s\t%s\t%s\t%s\n' "$r_f1" "$r_f2" "$r_f3" "$r_f4" "$r_f5" >>"$r_userprefs"
            ;;
          defaults-user-manual)
            # A browser policy that is no text (Firefox's EnterprisePoliciesEnabled, a bool, and its
            # Preferences, a dictionary): the script cannot compare it, so it only names it (the
            # domain and the key are in base64). Nothing is written; the record's copy keeps it.
            r_mdom=''
            r_mkey=''
            case "$r_f1" in ''|*[!0123456789]*) r_f1='' ;; esac
            if [ -n "$r_f1" ] && [ -z "$r_f4" ]; then
              r_mdom="$(r_b64_name "$r_f2")" || r_mdom=''
              r_mkey="$(r_b64_name "$r_f3")" || r_mkey=''
            fi
            if [ -z "$r_mdom" ] || [ -z "$r_mkey" ]; then
              r_warn "  清单里有一项只报告的内容读不通，没有动 / a report-only line that does not check, left alone"
              continue
            fi
            r_left=1
            if [ "$r_f1" = "${SUDO_UID:-}" ]; then
              r_warn "  ${r_mdom} ${r_mkey}：只能手动改回（见记录的副本）/ ${r_mdom} ${r_mkey}: put back by hand (see the copy of the record)"
            else
              r_warn "  ${r_mdom} ${r_mkey}：只能在另一个账户里手动改回 / ${r_mdom} ${r_mkey}: put back by hand, in another account's preferences"
            fi
            ;;
          chrome-country)
            r_tell "  Chrome 记住的国家只记在记录里；Chrome 下次启动会自己重新写入 / Chrome's remembered country is only in the record; Chrome writes it again when it starts"
            ;;
          *)
            r_warn "  清单里有这个脚本不认识的一项，没有动 / a line of a kind this script does not know, left alone"
            ;;
        esac
      done <"$r_undo"
    }
    # r_gone PATH  Removes one thing; says so, or says that it could not.
    r_gone() {
      r_exists "$1" || return 0
      rm -rf -- "$1" 2>/dev/null
      if r_exists "$1"; then
        r_left=1
        r_warn "  没能删除 / could not remove: $1"
      else
        r_tell "  已删除 / removed: $1"
      fi
    }

    # The helper serves the account that installed it, recorded as its owner. Taken away from
    # another account, it would leave that account's agent job, state directory and own changes
    # behind, with nothing left to put them back: that account uninstalls it.
    r_owner=''
    if [ -f "$r_data/owner" ] && [ ! -L "$r_data/owner" ]; then
      IFS= read -r r_owner 2>/dev/null <"$r_data/owner"
    fi
    if [ -n "$r_owner" ] && [ "$r_owner" != "${SUDO_UID:-}" ]; then
      r_warn "这台 Mac 上的 ZoneCloak 系统助手属于另一个账户（用户号 ${r_owner}）。请在那个账户里卸载它：那个账户的代理和设置只能在那里还原。" \
             "ZoneCloak's system helper on this Mac belongs to another account (user id $r_owner). Uninstall it in that account: that account's agent and settings can only be put back there."
      if [ "$r_force" -ne 1 ]; then
        r_warn "什么都没有删除 / Nothing was removed."
        exit 1
      fi
      r_left=1
      r_warn "--force：照样删除；那个账户的代理和它自己的改动会留下 / --force: removing it all the same; that account's agent and its own changes stay behind"
    fi

    # An update that is under way is stopped before anything else: its job (the installer's own
    # root part, run once by launchd for the helper) leaves launchd, and puts back what it had
    # changed so far before it ends, which can take half a minute. The marker of a running update
    # goes as well, whoever left it: while it is there, a helper that is stopped does not let the
    # apps it froze go on, and below the helper is stopped for good. What else an update leaves
    # (its result, the directory it was checked in) is in the helper's two directories, and goes
    # with them.
    if launchctl print "system/$r_label.update" >/dev/null 2>&1 </dev/null; then
      r_tell "==> 停下正在进行的更新 / Stopping the update that is under way"
      launchctl bootout "system/$r_label.update" >/dev/null 2>&1 </dev/null
      r_polls=0
      while launchctl print "system/$r_label.update" >/dev/null 2>&1 </dev/null; do
        if [ "$r_polls" -ge 120 ]; then
          r_left=1
          r_warn "  launchd 还留着更新任务 / launchd still has the update's job: system/$r_label.update"
          break
        fi
        r_polls=$((r_polls + 1))
        sleep 0.5
      done
    fi
    rm -f -- "$r_data/update.marker" 2>/dev/null

    # What the helper changed goes back first, by the helper, which recorded it.
    r_tell "==> 系统助手还原它改过的一切 / The system helper puts back everything it changed"
    if [ -f "$r_helper" ] && [ -x "$r_helper" ]; then
      r_out="$("$r_helper" admin restore-all 2>&1 </dev/null)"
      r_code=$?
      [ -z "$r_out" ] || printf '%s\n' "$r_out" | while IFS= read -r line; do printf '    %s\n' "$line"; done
      if [ "$r_code" -ne 0 ]; then
        r_warn "系统助手没能还原全部改动（退出码 ${r_code}）/ The system helper could not put everything back (exit status $r_code)."
        if [ "$r_force" -ne 1 ]; then
          r_warn "系统助手和它的记录都没有删除 / The system helper and its record were kept."
          exit 6
        fi
        r_left=1
        r_warn "--force：照样删除；没有还原的改动会留下 / --force: removing it all the same; what was not put back stays as it is"
      fi
    else
      r_warn "系统助手的程序不在了，它改过的设置没法由它还原：系统时区、定位服务、电脑名称、IPv6；以及 0.4.5 起的：被它设成「手动」的网络服务（Wi‑Fi 或以太网：请在「系统设置」>「网络」>「详细信息」>「TCP/IP」里改回「使用 DHCP」）、/etc/ntp.conf 里的时间服务器、IPConfiguration 的 HideWiFiInfo，以及 pf 锚点 com.apple/250.ZoneCloak（加 --force 时清空）；0.4.6 起的：隧道外断网的 pf 锚点、无线局域网的电源、Windows 网络名和文件共享的描述、浏览器的 WebRTC 策略（加 --force 时，Chrome 的按助手留下的清单改回，后来被改过的保持现状；Firefox 的 EnterprisePoliciesEnabled 和 Preferences 只列出来，需要手动改回）" \
             "The system helper's program is gone, so what it changed cannot be put back by it: the system time zone, Location Services, the computer's name, IPv6; and, from 0.4.5 on, a network service it set up by hand (Wi-Fi or Ethernet: set it back to Using DHCP in System Settings > Network > Details > TCP/IP), the time server in /etc/ntp.conf, HideWiFiInfo in IPConfiguration's settings, and the pf anchor com.apple/250.ZoneCloak (emptied with --force); and, from 0.4.6 on, the pf anchor of the block outside the tunnel, the Wi-Fi power, the Windows network name and the file sharing description, and the browsers' WebRTC policies (with --force, Chrome's is put back by the list the helper kept, unless changed since; Firefox's EnterprisePoliciesEnabled and Preferences are only named, to put back by hand)."
      if [ "$r_force" -ne 1 ]; then
        r_warn "什么都没有删除。加 --force 照样删除，然后请到「系统设置」里检查这几项 / Nothing was removed. Pass --force to remove it all the same, then check these in System Settings."
        exit 1
      fi
      r_left=1
      # The anchor is emptied and the record copied once launchd has let go of the helper (below):
      # a helper still running could load the rules again or write its record after the copy.
      r_salvage=1
    fi

    r_tell "==> 取下并删除系统助手 / Taking the system helper out of launchd and removing it"
    if launchctl print "system/$r_label" >/dev/null 2>&1 </dev/null; then
      launchctl bootout "system/$r_label" >/dev/null 2>&1 </dev/null
      r_polls=0
      while launchctl print "system/$r_label" >/dev/null 2>&1 </dev/null; do
        if [ "$r_polls" -ge 40 ]; then
          r_left=1
          r_warn "  launchd 还留着系统助手 / launchd still has the system helper: system/$r_label"
          break
        fi
        r_polls=$((r_polls + 1))
        sleep 0.5
      done
    fi
    if [ "$r_salvage" -eq 1 ]; then
      # The router block's anchor (0.4.5) has a name that is ZoneCloak's alone: its rules go
      # without the record. The reference of pf's the helper took is in the record only; it ends
      # when the Mac restarts.
      if command -v pfctl >/dev/null 2>&1; then
        r_tell "==> 清空 pf 锚点 / Emptying the pf anchor com.apple/250.ZoneCloak"
        if ! pfctl -a com.apple/250.ZoneCloak -F all >/dev/null 2>&1 </dev/null; then
          r_warn "  没能清空 / could not empty it:" \
                 "    sudo pfctl -a com.apple/250.ZoneCloak -F all"
        fi
      fi
      # 0.4.6's changes, from the list the helper keeps next to its record (undo-0.4.6.txt, one
      # line per change, fields separated by a tab, texts in base64). Each goes back three-way:
      # only while it still holds the helper's value; one somebody changed since stays as it is.
      r_undo_046
      # The record says what the helper changed and what was there before (the network service it
      # set up by hand, its address, router and DNS among it): the person gets a copy before the
      # helper's data goes, in a file only they and root can read. Should none be made, the data
      # stays where it is.
      r_record="$r_data/record.json"
      if [ -f "$r_record" ] && [ ! -L "$r_record" ]; then
        r_tmp="$r_root/private/var/tmp"
        r_copy="$(mktemp "$r_tmp/zonecloak-record.XXXXXX" 2>/dev/null </dev/null)" || r_copy=''
        if [ -n "$r_copy" ] && cat -- "$r_record" >"$r_copy" 2>/dev/null </dev/null; then
          case "${SUDO_UID:-}" in
            ''|*[!0-9]*) ;;
            *) chown "$SUDO_UID" "$r_copy" >/dev/null 2>&1 || true ;;
          esac
          r_tell "  系统助手的记录（它改过什么、原来是什么）留了一份，手动改回时可以参考 / A copy of the system helper's record (what it changed, and what was there before) is kept, to put things back by hand: $r_copy"
        else
          [ -z "$r_copy" ] || rm -f -- "$r_copy" 2>/dev/null
          r_keep_data=1
          r_warn "  没能留下系统助手记录的副本，它的数据没有删除 / Could not keep a copy of the system helper's record; its data was kept: $r_data"
        fi
      fi
    fi
    r_gone "$r_plist"
    r_gone "$r_helper"
    [ "$r_keep_data" -eq 1 ] || r_gone "$r_data"
    r_gone "$r_pub"
    if security authorizationdb read "$r_right" >/dev/null 2>&1 </dev/null; then
      if security authorizationdb remove "$r_right" >/dev/null 2>&1 </dev/null; then
        r_tell "  已删除授权规则 / removed the authorization right: $r_right"
      else
        r_left=1
        r_warn "  没能删除授权规则 / could not remove the authorization right: $r_right" \
               "    security authorizationdb remove $r_right"
      fi
    fi

    # The region kext (0.4.5, opt-in): the helper's restore takes it out; one it could not, or one
    # a helper that is gone left behind, goes here. Unloading it makes it write back the region it
    # found. Only a bundle that says it is ours.
    r_kext="$r_root/Library/Extensions/ZoneCloakRegion.kext"
    if [ -d "$r_kext" ] && [ ! -L "$r_kext" ] && [ -f "$r_kext/Contents/Info.plist" ] &&
       [ "$("$r_plistbuddy" -c 'Print :CFBundleIdentifier' "$r_kext/Contents/Info.plist" 2>/dev/null </dev/null)" = dev.lumen.region ]; then
      r_tell "==> 取下地区内核扩展 / Taking out the region kernel extension"
      if command -v kmutil >/dev/null 2>&1; then
        kmutil unload -b dev.lumen.region >/dev/null 2>&1 </dev/null || true
      fi
      r_gone "$r_kext"
    fi

    # The app is root's: only root removes it. So are copies an interrupted installation left
    # under the names it gives them (a process number, dashes after it).
    r_tell "==> 删除 App / Removing the app"
    for r_copy in "$r_apps/ZoneCloak.app" "$r_apps"/ZoneCloak.app.old-* "$r_apps"/ZoneCloak.app.new-*; do
      r_exists "$r_copy" || continue
      case "${r_copy##*/}" in
        ZoneCloak.app) ;;
        ZoneCloak.app.old-[0-9]*|ZoneCloak.app.new-[0-9]*)
          r_suffix="${r_copy##*/ZoneCloak.app.???-}"
          case "$r_suffix" in *[!0-9-]*) continue ;; esac
          ;;
        *) continue ;;
      esac
      if r_ours "$r_copy"; then
        r_gone "$r_copy"
      else
        r_left=1
        r_warn "  不是 ZoneCloak，没有动它 / not ZoneCloak, left alone: $r_copy"
      fi
    done
    [ "$r_left" -eq 0 ] || exit 3
    exit 0
  }

  # uninstall_current  Takes a 0.3 installation away (see the top of this file). Ends the script.
  uninstall_current() {
    step "卸载 ZoneCloak / Uninstalling ZoneCloak"
    for copy in "$app" "$other_app"; do
      [ -n "$copy" ] || continue
      if [ ! -d "$copy" ] || ! is_ours "$copy"; then
        fail "$copy 没有说明自己是 ZoneCloak（Info.plist 缺失、读不出，或写着别的标识），没有运行它，也没有动它。如果它是一份损坏的 ZoneCloak，请把它拖进废纸篓，然后重新运行本脚本" \
             "$copy does not say that it is ZoneCloak (its Info.plist is missing, unreadable, or names something else); it was not run and it was left alone. If it is a damaged ZoneCloak, drag it to the Trash, then run this again"
      fi
    done
    cli=''
    [ -z "$app" ] || cli="$app/Contents/MacOS/zonecloak"

    if [ "$dry_run" -eq 1 ]; then
      tell "[dry-run] 不做任何改动，以下是将要做的事 / nothing is changed; this is what would be done:"
      if [ -n "$cli" ]; then
        tell "  还原 ZoneCloak 在你的偏好设置里做的改动 / undo what ZoneCloak changed in your preferences: $(printf '%q' "$cli") restore --wait"
      fi
      tell "  从 launchd 取下 ZoneCloak 的代理 / take ZoneCloak's agent out of launchd: gui/$user_id/$agent_label" \
          "  经 sudo（询问一次密码）/ through sudo (asks for your password once):" \
          "    停下正在进行的更新（如果有）/ stop an update that is under way, if there is one: system/$helper_label.update" \
          "    系统助手还原它改过的一切，然后解冻受保护的 App / the system helper puts back everything it changed, then lets the protected apps go: $helper_bin admin restore-all" \
          "    取下并删除系统助手 / take the system helper out of launchd and remove it: $helper_bin, $daemon_plist, $helper_data, $helper_pub" \
          "    删除授权规则 / remove the authorization right: dev.lumen.helper.manage" \
          "    删除 App / remove the app: $applications/$app_name" \
          "  删除代理的 launchd 配置 / remove the agent's launchd job: $agent_plist"
      remove_state_dir
      if [ -n "$other_app" ]; then remove_app "$other_app"; fi
      if [ -n "$app" ] && [ "$app" != "$applications/$app_name" ]; then remove_app "$app"; fi
      remove_own_preferences
      remove_own_folders
      tell "[dry-run] 没有做任何改动 / nothing was changed"
      exit 0
    fi

    # 1. The app's own changes, in this person's preferences.
    restore_failed=0
    if [ -n "$cli" ]; then
      step "还原 ZoneCloak 在你的偏好设置里做的改动 / Undoing what ZoneCloak changed in your preferences"
      if [ -x "$cli" ]; then
        restore_output="$("$cli" restore --wait 2>&1 </dev/null)"
        restore_code=$?
      else
        restore_output="不能执行 / cannot be run: $cli"
        restore_code=127
      fi
      if [ "$restore_code" -eq 0 ]; then
        [ -z "$restore_output" ] || tell "$restore_output"
      else
        restore_failed=1
        [ -z "$restore_output" ] || warn "$restore_output"
        if [ "$restore_code" -eq 6 ]; then
          warn "有改动没能还原（见上）/ Some changes could not be undone (see above)."
        else
          warn "还原没有完成（退出码 ${restore_code}）/ Restoring did not finish (exit status $restore_code)."
        fi
        if [ "$force" -ne 1 ]; then
          # The agent that took the request stopped its own fixes for good and put back what it
          # could (the stored city among it): a fresh process applies them again (review UNIN-2).
          launchctl kickstart -k "gui/$user_id/$agent_label" >/dev/null 2>&1 </dev/null
          warn "什么都没有删除。处理完上面各项后重新运行；或加 --force 照样卸载，那些改动会留下。" \
               "Nothing was removed. Deal with the items above and run this again, or pass --force to uninstall all the same and leave them behind."
          [ "$restore_code" -ne 6 ] || exit 6
          exit 1
        fi
        warn "--force：照样卸载 / uninstalling all the same"
      fi
    else
      incomplete=1
      warn "App 不在了：它在你的偏好设置里改过的地区格式没法由它还原；请到「系统设置 > 通用 > 语言与地区」检查。" \
           "The app is gone, so the region format it set in your preferences cannot be put back by it; check System Settings > General > Language & Region."
    fi

    # 2. The agent, out of launchd: nothing reports to the helper any more.
    step "从 launchd 取下 ZoneCloak 的代理 / Taking ZoneCloak's agent out of launchd"
    agent_was_loaded=0
    interrupted=0
    if launchctl print "gui/$user_id/$agent_label" >/dev/null 2>&1 </dev/null; then
      agent_was_loaded=1
      # From here an interruption (Ctrl-C, a closed Terminal) is noted and acted on where that is
      # safe. Before the part that needs an administrator, the agent goes back into launchd: the
      # helper would take its silence for a reason to freeze the protected apps. Once that part
      # runs, root finishes it whatever happens, and so does this script (review UNIN-1).
      trap 'interrupted=1' HUP INT TERM
      launchctl bootout "gui/$user_id/$agent_label" >/dev/null 2>&1 </dev/null
    fi
    still_running=0
    for copy in "$app" "$other_app"; do
      [ -n "$copy" ] || continue
      if ! wait_gone "$copy"; then
        # Opened by hand rather than by launchd: asked, as a person would ask it.
        "$copy/Contents/MacOS/zonecloak" quit >/dev/null 2>&1 </dev/null
        wait_gone "$copy" || still_running=1
      fi
    done
    if [ "$still_running" -ne 0 ]; then
      if [ "$force" -ne 1 ]; then
        restart_agent
        fail "ZoneCloak 没有退出，什么都没有删除。请从菜单栏图标退出它，然后重新运行" \
             "ZoneCloak did not quit; nothing was removed. Quit it from its menu-bar icon, then run this again"
      fi
      incomplete=1
      warn "ZoneCloak 没有退出；本脚本不会强行结束它，请在「活动监视器」里结束 zonecloak。" \
           "ZoneCloak did not quit. This script will not kill it; end \"zonecloak\" in Activity Monitor."
    fi

    if [ "$interrupted" -eq 1 ]; then
      restart_agent
      warn "卸载被中断，什么都没有删除 / The uninstallation was interrupted; nothing was removed."
      exit 130
    fi

    # 3. The part that needs an administrator.
    step "需要管理员权限的部分（sudo 会询问一次你的密码） / The part that needs an administrator: sudo asks for your password once"
    tell "  系统助手还原它改过的一切（系统时区、各项修正），受保护的 App 冻结着还原，然后解冻" \
        "  the system helper puts back everything it changed (the system time zone, the fixes) with the protected apps still frozen, then lets them go" \
        "  然后取下并删除系统助手、它的数据、授权规则 dev.lumen.helper.manage 和 App" \
        "  then the system helper, its data, the authorization right dev.lumen.helper.manage and the app are removed"
    "$sudo_tool" "$root_shell" -c "$(declare -f root_part)"'; root_part "$@"' zonecloak-root "$force" "$sysroot" </dev/null
    root_code=$?
    case "$root_code" in
      0) ;;
      3) incomplete=1 ;;
      6)
        restart_agent
        warn "系统助手没能还原全部改动，所以什么都没有删除。处理完上面各项后重新运行；或加 --force 照样卸载。" \
             "The system helper could not put everything back, so nothing was removed. Deal with the items above and run this again, or pass --force to uninstall all the same."
        exit 6
        ;;
      *)
        restart_agent
        fail "需要管理员权限的部分没有完成（退出码 ${root_code}），系统助手没有删除" \
             "The part that needs an administrator did not complete (exit status $root_code); the system helper was not removed"
        ;;
    esac

    # 4. This person's part.
    step "删除代理、状态目录和 App 自己的偏好设置 / Removing the agent, the state directory and the app's own preferences"
    restore_user_prefs_046
    if exists "$agent_plist"; then
      if rm -f -- "$agent_plist" 2>/dev/null && ! exists "$agent_plist"; then
        tell "  已删除 / removed: $agent_plist"
      else
        incomplete=1
        tell "  没能删除 / could not remove: $agent_plist"
      fi
    fi
    remove_state_dir || incomplete=1
    # The copy in /Applications was root's and is gone with the part above; one in the home
    # folder is this person's.
    for copy in "$app" "$other_app"; do
      [ -n "$copy" ] || continue
      [ "$copy" != "$applications/$app_name" ] || continue
      remove_app "$copy" || incomplete=1
    done
    remove_own_preferences
    remove_own_folders
    if [ "$restore_failed" -eq 1 ]; then
      incomplete=1
      tell "  ZoneCloak 自己的改动没有全部还原（见上）/ ZoneCloak's own changes were not all undone (see above)."
    fi
    if [ "$incomplete" -ne 0 ]; then
      warn "已卸载，但上面有几项需要你处理 / Uninstalled, except for the items above that need you."
      exit 3
    fi
    tell "ZoneCloak 已卸载 / ZoneCloak has been uninstalled."
    exit 0
  }

  # restart_agent  After a stop that removed nothing: the agent this script took out of launchd
  # runs again. A job that was switched off ("disabled" override: '"<label>" => disabled' on
  # macOS 15 to 27, '=> true' before) is switched on first, and only then: "launchctl enable"
  # writes an override of its own that no command takes away again (H1).
  restart_agent() {
    [ "${agent_was_loaded:-0}" -eq 1 ] && [ -f "$agent_plist" ] || return 0
    listing="$(launchctl print-disabled "gui/$user_id" 2>/dev/null </dev/null)" || listing=''
    case "$listing" in
      *"\"$agent_label\" => disabled"*|*"\"$agent_label\" => true"*)
        launchctl enable "gui/$user_id/$agent_label" >/dev/null 2>&1 </dev/null ;;
    esac
    if launchctl bootstrap "gui/$user_id" "$agent_plist" >/dev/null 2>&1 </dev/null; then
      warn "ZoneCloak 又在运行了 / ZoneCloak is running again."
    else
      warn "ZoneCloak 没能重新启动；注销再登录一次即可 / ZoneCloak could not be started again; logging out and in again starts it."
    fi
  }

  # --- options -----------------------------------------------------------------------------------
  dry_run=0
  force=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dry-run) dry_run=1 ;;
      --force) force=1 ;;
      -h|--help) usage; exit 0 ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done

  # --- where the system's own things are (and the test hook) -------------------------------------
  sysroot=''
  if [ -n "${ZC_TEST_ROOT:-}" ]; then
    case "$ZC_TEST_ROOT" in
      /?*) ;;
      *) fail "ZC_TEST_ROOT 不是绝对路径" "ZC_TEST_ROOT is not an absolute path" ;;
    esac
    if [ ! -f "$ZC_TEST_ROOT/.zonecloak-test-root" ]; then
      fail "设置了 ZC_TEST_ROOT，但 $ZC_TEST_ROOT 不是测试用的根目录" "ZC_TEST_ROOT is set, but $ZC_TEST_ROOT is not a test root"
    fi
    sysroot="${ZC_TEST_ROOT%/}"
    warn "TEST MODE: /Applications, /Library, PlistBuddy, sudo and commands are taken from $sysroot"
  fi
  # Only the system's own tools: a different rm or defaults earlier in the person's PATH must
  # not decide what this script does.
  PATH="${sysroot:+$sysroot/bin:}/usr/bin:/bin:/usr/sbin:/sbin"
  export PATH
  applications="$sysroot/Applications"
  plistbuddy="$sysroot/usr/libexec/PlistBuddy"
  helper_bin="$sysroot/Library/PrivilegedHelperTools/$helper_label"
  daemon_plist="$sysroot/Library/LaunchDaemons/$helper_label.plist"
  helper_data="$sysroot/Library/Application Support/$helper_label"
  helper_pub="$sysroot/Library/Application Support/$helper_label.pub"
  # Root's part is run by the system's sudo and the system's bash, never by whatever a PATH finds.
  # In a test the test directory's sudo stands in, which runs it as the same user.
  sudo_tool=/usr/bin/sudo
  root_shell=/bin/bash
  if [ -n "$sysroot" ]; then
    sudo_tool="$sysroot/bin/sudo"
    root_shell="$BASH"
  fi

  command -v uname >/dev/null 2>&1 || fail "缺少命令：uname" "Missing command: uname"
  system="$(uname -s 2>/dev/null)" || system=''
  [ "$system" = Darwin ] || fail "只支持 macOS" "This script is for macOS only"
  missing=''
  for tool in id defaults launchctl pgrep rm sleep mdfind getconf; do
    command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
  done
  [ -x "$plistbuddy" ] || missing="$missing PlistBuddy"
  [ -x "$sudo_tool" ] || missing="$missing sudo"
  [ -z "$missing" ] || fail "缺少命令：$missing" "Missing commands:$missing"

  # Preferences, session variables and the state directory are those of the person who uses the
  # app. Root has others, and would look in the wrong place.
  user_id="$(id -u 2>/dev/null)" || user_id=''
  if [ "$user_id" = 0 ]; then
    fail "不要用 sudo 或 root 运行：要清理的是当前用户自己的设置" \
         "Do not run this with sudo or as root: what is to be cleaned up belongs to the current user"
  fi

  # --- where the app and its state are ---------------------------------------------------------------
  home_dir=''
  case "${HOME:-}" in /?*) home_dir="${HOME%/}" ;; esac

  state_is_default=1
  state_dir=''
  case "${ZC_HOME:-}" in
    /*)   # like the app, which ignores a relative ZC_HOME
      state_dir="$ZC_HOME"
      while [ "${state_dir%/}" != "$state_dir" ]; do state_dir="${state_dir%/}"; done
      state_is_default=0
      case "$state_dir" in
        /?*/?*) ;;
        *) fail "ZC_HOME 不能是这个目录：$ZC_HOME" "ZC_HOME cannot be this directory: $ZC_HOME" ;;
      esac
      if [ "$state_dir" = "$home_dir" ]; then
        fail "ZC_HOME 不能是这个目录：$ZC_HOME" "ZC_HOME cannot be this directory: $ZC_HOME"
      fi
      ;;
  esac
  if [ -z "$state_dir" ]; then
    [ -n "$home_dir" ] || fail "没有可用的 HOME" "There is no usable HOME"
    state_dir="$home_dir/Library/Application Support/ZoneCloak"
  fi

  app=''
  other_app=''
  if [ -n "${ZC_INSTALL_DIR:-}" ]; then
    install_dir="$ZC_INSTALL_DIR"
    while [ "${install_dir%/}" != "$install_dir" ]; do install_dir="${install_dir%/}"; done
    case "$install_dir" in
      /?*) ;;
      *) fail "ZC_INSTALL_DIR 必须是绝对路径" "ZC_INSTALL_DIR must be an absolute path" ;;
    esac
    if exists "$install_dir/$app_name"; then app="$install_dir/$app_name"; fi
  else
    if exists "$applications/$app_name"; then app="$applications/$app_name"; fi
    if [ -n "$home_dir" ] && exists "$home_dir/Applications/$app_name"; then
      if [ -z "$app" ]; then
        app="$home_dir/Applications/$app_name"
      else
        other_app="$home_dir/Applications/$app_name"
      fi
    fi
  fi

  incomplete=0
  keys_seen=0

  # --- 0.3: the system helper and the agent ------------------------------------------------------
  # Any of its parts is enough: whatever an interrupted installation or uninstallation left is
  # taken away the same way.
  agent_plist=''
  [ -z "$home_dir" ] || agent_plist="$home_dir/Library/LaunchAgents/$agent_label.plist"
  current=0
  for part in "$daemon_plist" "$helper_bin" "$helper_data" "$helper_pub" "$agent_plist"; do
    [ -n "$part" ] || continue
    if exists "$part"; then current=1; fi
  done
  if [ "$current" -eq 1 ]; then
    uninstall_current
  fi

  if [ -n "$app" ]; then
    # --- the app is there: it undoes its own changes ------------------------------------------------
    step "卸载 / Uninstalling $app"
    for copy in "$app" "$other_app"; do
      [ -n "$copy" ] || continue
      if [ ! -d "$copy" ] || ! is_ours "$copy"; then
        fail "$copy 没有说明自己是 ZoneCloak（Info.plist 缺失、读不出，或写着别的标识），没有运行它，也没有动它。如果它是一份损坏的 ZoneCloak，请把它拖进废纸篓，然后重新运行本脚本" \
             "$copy does not say that it is ZoneCloak (its Info.plist is missing, unreadable, or names something else); it was not run and it was left alone. If it is a damaged ZoneCloak, drag it to the Trash, then run this again"
      fi
    done
    cli="$app/Contents/MacOS/zonecloak"

    if [ "$dry_run" -eq 1 ]; then
      tell "[dry-run] 不做任何改动，以下是将要做的事 / nothing is changed; this is what would be done:" \
          "  还原 ZoneCloak 对外做的全部改动 / undo every change ZoneCloak made outside itself: $(printf '%q' "$cli") restore --wait" \
          "  还原成功才继续：请 ZoneCloak 退出 / only if that succeeds: ask ZoneCloak to quit"
      remove_state_dir
      remove_app "$app"
      if [ -n "$other_app" ]; then remove_app "$other_app"; fi
      remove_own_preferences
      remove_own_folders
      exit 0
    fi

    step "还原 ZoneCloak 对外做的改动 / Undoing the changes ZoneCloak made outside itself"
    if [ -x "$cli" ]; then
      restore_output="$("$cli" restore --wait 2>&1 </dev/null)"
      restore_code=$?
    else
      restore_output="不能执行 / cannot be run: $cli"
      restore_code=127
    fi
    restore_failed=0
    if [ "$restore_code" -eq 0 ]; then
      [ -z "$restore_output" ] || tell "$restore_output"
    else
      restore_failed=1
      [ -z "$restore_output" ] || warn "$restore_output"
      if [ "$restore_code" -eq 6 ]; then
        warn "有改动没能还原（见上）/ Some changes could not be undone (see above)."
      else
        warn "还原没有完成（退出码 ${restore_code}）/ Restoring did not finish (exit status $restore_code)."
      fi
      if [ "$force" -ne 1 ]; then
        warn "什么都没有删除。处理完上面各项后重新运行；或加 --force 照样卸载，那些改动会留下。" \
             "Nothing was removed. Deal with the items above and run this again, or pass --force to uninstall all the same and leave them behind."
        [ "$restore_code" -ne 6 ] || exit 6
        exit 1
      fi
      warn "--force：照样卸载 / uninstalling all the same"
    fi

    step "请 ZoneCloak 退出 / Asking ZoneCloak to quit"
    still_running=0
    quit_output=''
    quit_code=0
    if [ -x "$cli" ]; then
      quit_output="$("$cli" quit 2>&1 </dev/null)"
      quit_code=$?
      [ "$quit_code" -eq 0 ] || still_running=1
    fi
    for copy in "$app" "$other_app"; do
      [ -n "$copy" ] || continue
      wait_gone "$copy" || still_running=1
    done
    if [ "$still_running" -ne 0 ]; then
      if [ "$quit_code" -ne 0 ]; then
        # What the command itself said: without it nobody can tell why.
        warn "quit: 退出码 ${quit_code} / quit: exit status ${quit_code}"
        [ -z "$quit_output" ] || warn "$quit_output"
      fi
      if [ "$force" -ne 1 ]; then
        # Any process from the bundle counts, also a command of the tool in another window.
        fail "ZoneCloak 没有退出，App 和状态目录都没有删除。请从菜单栏图标退出它（别的窗口里若还有 zonecloak 命令在运行，等它结束），然后重新运行" \
             "ZoneCloak did not quit; the app and the state directory were kept. Quit it from its menu-bar icon (and let any zonecloak command still running in another window finish), then run this again"
      fi
      incomplete=1
      warn "ZoneCloak 没有退出；本脚本不会强行结束它，请在「活动监视器」里结束 zonecloak。" \
           "ZoneCloak did not quit. This script will not kill it; end \"zonecloak\" in Activity Monitor."
    fi

    step "删除状态目录、App 和它自己的偏好设置 / Removing the state directory, the app and its own preferences"
    remove_state_dir || incomplete=1
    remove_app "$app" || incomplete=1
    if [ -n "$other_app" ]; then
      remove_app "$other_app" || incomplete=1
    fi
    remove_own_preferences
    remove_own_folders

    if [ "$restore_failed" -eq 1 ]; then
      # Only said, not removed: the app, which knew what it had written, left these alone or
      # could not finish, and this script knows less than the app did.
      step "还原没有完成，下面这些可能还留着 / Restoring did not finish; this may be left behind"
      check_fixed_list report
      tell "  登录项可能还登记着 / the login item may still be registered"
    fi
  else
    # --- the app is gone: the fixed list --------------------------------------------------------------
    step "没有找到 ${app_name}，按固定清单清理 / $app_name was not found; cleaning up by the fixed list"
    # Only this person's: somebody else's ZoneCloak on the same Mac has a state directory of its own.
    if pgrep -x -U "$user_id" zonecloak >/dev/null 2>&1; then
      if [ "$force" -ne 1 ]; then
        fail "ZoneCloak 还在运行（也许是废纸篓里的那份）。请先从菜单栏图标退出它，再运行本脚本" \
             "ZoneCloak is still running (perhaps the copy in the Trash). Quit it from its menu-bar icon first, then run this again"
      fi
      incomplete=1
      warn "ZoneCloak 还在运行；本脚本不会强行结束它，请在「活动监视器」里结束 zonecloak。" \
           "ZoneCloak is still running. This script will not kill it; end \"zonecloak\" in Activity Monitor."
    fi
    # Not in either Applications folder is not the same as gone: a copy somewhere else still
    # knows what it changed, and should be the one to undo it.
    strays="$(other_copies)"
    if [ -n "$strays" ]; then
      first="${strays%%"$newline"*}"
      warn "在别处还有一份 ZoneCloak / There is another copy of ZoneCloak elsewhere:"
      printf '%s\n' "$strays" | while IFS= read -r copy; do warn "    $copy"; done
      hint="ZC_INSTALL_DIR=$(printf '%q' "${first%/*}") bash uninstall.sh"
      if [ "$force" -ne 1 ]; then
        fail "卸载应当由那一份自己来还原它做过的改动，所以什么都没有删除。请这样重新运行：${hint}；那一份只是备份、不想动它的话，加 --force 照样清理" \
             "Uninstalling should let that copy undo its own changes, so nothing was removed. Run it like this: $hint  (if that copy is only a backup you want to keep, pass --force to clean up all the same)"
      fi
      incomplete=1
      warn "--force：照样清理，那一份没有动 / --force: cleaning up all the same; that copy was left alone"
    fi
    check_fixed_list clean
    # Looked up before the state directory, and the record in it, are removed.
    login_item_left=0
    if login_item_recorded; then login_item_left=1; fi
    remove_state_dir || incomplete=1
    remove_own_preferences
    remove_own_folders
    if [ "$login_item_left" -eq 1 ]; then
      # Only the app can take its own login item back, and the app is gone.
      incomplete=1
      tell "  ZoneCloak 登记过「登录时打开」，App 不在了，脚本没法替它注销。请到「系统设置 > 通用 > 登录项」里移除 ZoneCloak；那里没有列出它的话，就不用管。" \
          "  ZoneCloak had registered itself to open at login, and without the app this script cannot take that back. Remove ZoneCloak under System Settings > General > Login Items; if it is not listed there, there is nothing to do."
    fi
    tell "  如果你为 ZoneCloak 改过系统时区，请到「系统设置 > 通用 > 日期与时间」检查。" \
        "  If you changed the system time zone for ZoneCloak, check System Settings > General > Date & Time."
  fi

  if [ "$dry_run" -eq 1 ]; then
    tell "[dry-run] 没有做任何改动 / nothing was changed"
    exit 0
  fi
  if [ "$incomplete" -ne 0 ]; then
    warn "已卸载，但上面有几项需要你处理 / Uninstalled, except for the items above that need you."
    exit 3
  fi
  tell "ZoneCloak 已卸载 / ZoneCloak has been uninstalled."
}

main "$@"
