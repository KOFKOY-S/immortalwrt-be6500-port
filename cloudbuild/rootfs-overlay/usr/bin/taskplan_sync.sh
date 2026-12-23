#!/bin/sh
# taskplan config watcher: config changed -> regenerate crontab
STAMP=/tmp/taskplan_cfg_stamp
CUR=$(md5sum /etc/config/taskplan 2>/dev/null | cut -d' ' -f1)
[ -z "$CUR" ] && exit 0
if [ -f "$STAMP" ] && [ "$(cat $STAMP)" = "$CUR" ]; then
    exit 0
fi
echo "$CUR" > "$STAMP"
/etc/init.d/taskplan start >/dev/null 2>&1
