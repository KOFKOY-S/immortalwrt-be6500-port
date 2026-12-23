#!/bin/sh
# 兼容旧接口：等价于 boot-switch.sh immortal [check|switch|rollback]
exec /usr/bin/boot-switch.sh immortal "$@"