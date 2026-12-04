#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Eject a passed-through disk before Windows drops the route. An unmounted but
# not ejected USB disk still counts as an unsafe removal in macOS, so the
# volumes must be unmounted and the media ejected.
# Exit 0 when the disk is safely ejected, 1 when a volume refused to unmount.
set -u

case "${1:-}" in
    disk[0-9]|disk[0-9][0-9]|disk[0-9][0-9][0-9]|disk[0-9][0-9][0-9][0-9]) ;;
    *) exit 3 ;;
esac

# Keep the messages in English so the status text below is stable.
export LC_ALL=C
output=$(/usr/sbin/diskutil eject "/dev/$1" 2>&1)
status=$?
if [ "$status" -ne 0 ]; then
    case "$output" in
        *"not mounted"*|*"already ejected"*|*"Unable to find disk"*) ;;
        *) exit 1 ;;
    esac
fi

# Eject can report success while something remounts a volume right away, for
# example a file indexer or a backup agent. Detaching after that still yanks a
# mounted volume, so only trust the mount table.
if /sbin/mount | grep -E "^/dev/${1}s?[0-9]* on " >/dev/null 2>&1; then
    exit 1
fi
exit 0
