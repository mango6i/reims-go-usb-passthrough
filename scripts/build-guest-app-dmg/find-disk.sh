#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Find the whole-disk BSD name (disk4) of the USB device with the given hex
# vendor and product ids. system_profiler reports nothing for USB devices inside
# this VM, so the IORegistry tree is the source of truth.
# Exit 0 prints diskN, exit 1 means the device has no disk media, exit 2 means
# no device with those ids is attached.
set -u

vid_hex=$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')
pid_hex=$(printf '%s' "${2:-}" | tr 'A-Z' 'a-z')
case "$vid_hex" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) exit 2 ;;
esac
case "$pid_hex" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) exit 2 ;;
esac

/usr/sbin/ioreg -r -c IOUSBHostDevice -l -w0 2>/dev/null | awk -v vid=$((0x$vid_hex)) -v pid=$((0x$pid_hex)) '
function usb_id(line, key,   re) {
    re = "\"" key "\" = [0-9]+"
    if (match(line, re)) return substr(line, RSTART + 13, RLENGTH - 13) + 0
    return -1
}
BEGIN { cand = 0; tracking = 0; matched = 0; done = 0 }
/^[ \t|]*\+\-o / {
    pos = index($0, "+-o")
    if (tracking && pos <= dev_pos) tracking = 0
    if (index($0, "<class IOUSBHostDevice") > 0) {
        dev_pos = pos
        dev_vid = -1
        dev_pid = -1
        cand = 1
    } else {
        cand = 0
    }
    next
}
cand {
    value = usb_id($0, "idVendor")
    if (value >= 0) dev_vid = value
    value = usb_id($0, "idProduct")
    if (value >= 0) dev_pid = value
    if (dev_vid == vid && dev_pid == pid) {
        tracking = 1
        matched = 1
        cand = 0
    }
    next
}
tracking {
    if (match($0, /"disk[0-9]+/)) {
        print substr($0, RSTART + 1, RLENGTH - 1)
        done = 1
        exit 0
    }
}
END {
    if (done) exit 0
    if (matched) exit 1
    exit 2
}
'
