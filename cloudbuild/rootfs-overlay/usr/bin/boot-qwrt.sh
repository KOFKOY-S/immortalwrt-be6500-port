#!/bin/sh
# 兼容旧接口：等价于 boot-switch.sh qwrt [check|switch|rollback]
exec /usr/bin/boot-switch.sh qwrt "$@"