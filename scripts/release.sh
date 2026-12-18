#!/bin/zsh
set -eu
exec /usr/bin/python3 -I "${0:A:h}/matte.py" release "$@"
