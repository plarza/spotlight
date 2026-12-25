#!/bin/bash
# Pictures of the launcher as it draws itself, its window unseen: Lab/shots.sh <folder> <light|dark> [--open] [--ask <searches>]
cd "$(dirname "$0")/.."; folder=$1 look=$2; shift 2
exec Lab/quiet.sh . --bench --review "$folder" --look "$look" "$@"
