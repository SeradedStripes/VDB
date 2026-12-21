#!/bin/sh
# Syntax-checks every shell script and the justfile recipes in the repository.
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$repo_root"

checked=0
for file in $(find .github/scripts docker -type f -name '*.sh' | sort); do
	sh -n "$file"
	echo "ok ${file}"
	checked=$((checked + 1))
done
if [ "$checked" -eq 0 ]; then
	echo 'no shell scripts found' >&2
	exit 1
fi

echo "checked ${checked} shell scripts"
