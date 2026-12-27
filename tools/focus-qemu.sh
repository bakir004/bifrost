#!/bin/sh
# Focus QEMU's window once it appears, using AeroSpace (the window manager).
# Started in the background by `make run`, so QEMU keeps the terminal for the
# serial port. Gives up quietly after ~5 s, or if AeroSpace isn't installed.
command -v aerospace >/dev/null 2>&1 || exit 0

for _ in $(seq 1 25); do
    sleep 0.2
    pid=$(pgrep -n qemu-system-aarch64) || continue
    # Each line: window-id|pid. Pick the window that belongs to QEMU.
    win=$(aerospace list-windows --all --format '%{window-id}|%{app-pid}' 2>/dev/null \
          | awk -F'|' -v p="$pid" '$2 == p { print $1; exit }')
    if [ -n "$win" ]; then
        aerospace focus --window-id "$win"
        exit 0
    fi
done
