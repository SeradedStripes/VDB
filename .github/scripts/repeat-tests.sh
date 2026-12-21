#!/bin/sh
# Repeats the concurrency-sensitive test suites to catch flaky or racy failures.
# Set VDB_REPEAT_RUNS to change the number of runs.
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$repo_root"

runs=${VDB_REPEAT_RUNS:-3}
i=1
while [ "$i" -le "$runs" ]; do
	echo "repeat run ${i}/${runs}"
	v -cc gcc test VDB/networking/ VDB/zero_downtime/ VDB/lifecycle/
	i=$((i + 1))
done
