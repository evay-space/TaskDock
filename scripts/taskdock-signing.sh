#!/bin/zsh
# Use the installed build's exact signing identity. On a clean machine use the
# established development certificate, never the first identity in the keychain.
taskdock_signing_identity() {
  local reference="/Applications/TaskDock.app"
  local expected="189F7745C8434F4BF8470F56847BF39157F2F320"
  local identity name records
  records="$(security find-identity -v -p codesigning)" || return 1
  if [[ -d "$reference" ]]; then
    name="$(codesign -dv --verbose=4 "$reference" 2>&1 | sed -n 's/^Authority=//p' | sed -n '1p')" || return 1
    expected="$(awk -F '"' -v cn="$name" 'cn != "" && $2 == cn {split($1,a," "); print a[2]}' <<< "$records")"
  fi
  identity="${TASKDOCK_SIGNING_IDENTITY:-$expected}"
  if [[ -z "$expected" || "$expected" == *$'\n'* || ( "$identity" != "$expected" && "$identity" != "$name" ) ]] ||
     ! awk -v hash="$expected" '$2 == hash {found=1} END {exit !found}' <<< "$records"; then
    echo "未找到唯一匹配的 TaskDock 签名证书或指定身份不符，已停止构建。" >&2
    return 1
  fi
  print -r -- "$expected"
}

taskdock_verify_identity() {
  local app="$1" reference="/Applications/TaskDock.app" req
  codesign --verify --deep --strict "$app" || return 1
  codesign --verify -R='identifier "com.taskdock.app" and anchor apple generic and certificate leaf[subject.OU] = "2PCQL56J4A"' "$app" || return 1
  if [[ -d "$reference" ]]; then
    req="$(codesign -dr - "$reference" 2>&1 | sed -n 's/^designated => //p')" || return 1
    [[ -n "$req" ]] && codesign --verify -R="$req" "$app" || return 1
  fi
}
