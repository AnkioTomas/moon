#!/bin/bash
set -e
EMU=/Users/ankio/Documents/SourceCode/Java/moon/.emu
run() {
    rm -f "$EMU/ko_out.txt"
    printf '%s' "$1" > "$EMU/ko_cmd.lua.tmp" && mv "$EMU/ko_cmd.lua.tmp" "$EMU/ko_cmd.lua"
    for _i in $(seq 1 100); do
        [ -f "$EMU/ko_out.txt" ] && { cat "$EMU/ko_out.txt"; echo; return 0; }
        sleep 0.2
    done
    echo "TIMEOUT（驱动没装或模拟器没在跑）"; return 1
}
if [ "$1" = "--shot" ]; then
    run "local U=require('ui/uimanager') U:setDirty('all','full') U:forceRePaint() return 1" >/dev/null
    sleep 1.5
    run "require('ui/uimanager'):forceRePaint() return D.shot('$2')"
else
    run "$1"
fi
