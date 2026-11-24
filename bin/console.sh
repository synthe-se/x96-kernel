#!/usr/bin/env bash
# A command on the box's bring-up shell (telnet X96_IP:2323, 192.168.2.77 by default, root), its output here.
# Usage: bin/console.sh '<commands>' [seconds to wait for the output, 5]
{ sleep 1; printf '%s\n' "$1"; sleep "${2:-5}"; printf 'exit\n'; } | timeout $(( ${2:-5} + 10 )) nc "${X96_IP:-192.168.2.77}" 2323 |
	LC_ALL=C tr -d '\377\373\374\375\376\001\003\030\037' | sed -e 's/\x1b\[6n//g'
