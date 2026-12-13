#!/bin/zsh
set -euo pipefail

resources="$(cd "$(dirname "$0")" && pwd -P)"
binary="$resources/../MacOS/DesignerNotchChromeHost"
[[ -x "$binary" ]] || { print -u2 "请先安装带 Chrome 接收端的设计岛。"; exit 1; }
binary="$(cd "$(dirname "$binary")" && pwd -P)/${binary:t}"

name='io.github.piggyfrog.designer_notch'
origin='chrome-extension://dgpabhjfibiflookbppmkecahclbdhbd/'
directory="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
destination="$directory/$name.json"
/bin/mkdir -p "$directory"
[[ ! -L "$destination" ]] || { print -u2 "接收端配置是符号链接，注册已停止。"; exit 1; }

temporary="$(/usr/bin/mktemp "$directory/.designer-notch.XXXXXXXX")"
trap '/bin/rm -f "$temporary"' EXIT
/usr/bin/plutil -create xml1 "$temporary"
/usr/bin/plutil -insert name -string "$name" "$temporary"
/usr/bin/plutil -insert description -string '设计岛 Chrome 收藏接收端' "$temporary"
/usr/bin/plutil -insert path -string "$binary" "$temporary"
/usr/bin/plutil -insert type -string 'stdio' "$temporary"
/usr/bin/plutil -insert allowed_origins -json '[]' "$temporary"
/usr/bin/plutil -insert allowed_origins.0 -string "$origin" "$temporary"
/usr/bin/plutil -convert json "$temporary"
/bin/mv -f "$temporary" "$destination"
print "设计岛的 Chrome Web Store 接收端已注册。"
