#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
	echo "Usage: $0 v<version>" >&2
	exit 2
fi

tag=$1
remote=main
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null) || {
	echo 'release tag script must live inside a Git worktree' >&2
	exit 1
}
cd "$repo_root"

if ! printf '%s\n' "$tag" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
	echo 'release tag must use the form vMAJOR.MINOR.PATCH' >&2
	exit 2
fi

git check-ref-format "refs/tags/${tag}" || {
	echo "invalid Git tag: ${tag}" >&2
	exit 2
}

if git rev-parse --quiet --verify "refs/tags/${tag}" >/dev/null; then
	echo "tag already exists: ${tag}" >&2
	exit 1
fi

if [ -n "$(git status --porcelain)" ]; then
	echo 'refusing to tag with uncommitted changes' >&2
	exit 1
fi

branch=$(git branch --show-current)
if [ -z "$branch" ]; then
	echo 'release tag script must run on a branch, not detached HEAD' >&2
	exit 1
fi
if ! git remote get-url "$remote" >/dev/null 2>&1; then
	echo "Git remote does not exist: ${remote}" >&2
	exit 1
fi

version=${tag#v}
version_file=VDB/v.mod
constants_file=VDB/vdb/vdb.v
current_version=$(sed -n "s/^[[:space:]]*version: '\\([^']*\\)'/\\1/p" "$version_file")
constants_version=$(sed -n "s/^pub const version = '\([^']*\)'/\1/p" "$constants_file")
if [ "$constants_version" != "$current_version" ]; then
	echo "version in ${constants_file} does not match ${version_file}" >&2
	exit 1
fi
if ! printf '%s\n' "$current_version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
	echo "could not read version from ${version_file}" >&2
	exit 1
fi
if ! awk -F. -v current="$current_version" -v target="$version" '
	BEGIN {
		split(current, old_parts, ".")
		split(target, new_parts, ".")
		for (i = 1; i <= 3; i++) {
			if (new_parts[i] > old_parts[i]) exit 0
			if (new_parts[i] < old_parts[i]) exit 1
		}
		exit 1
	}
'; then
	echo "release version ${version} must be newer than ${current_version}" >&2
	exit 1
fi

tmp_file="${version_file}.new-$$"
trap 'rm -f "$tmp_file"' EXIT INT TERM
sed -E "s/^([[:space:]]*version:[[:space:]]*)'[^']*'/\\1'${version}'/" "$version_file" > "$tmp_file"
if ! grep -q "^[[:space:]]*version: '${version}'$" "$tmp_file"; then
	echo "could not update the module version in ${version_file}" >&2
	exit 1
fi

chmod --reference="$version_file" "$tmp_file" 2>/dev/null || chmod 0644 "$tmp_file"
mv "$tmp_file" "$version_file"

sed -E "s/^pub const version = '[^']*'/pub const version = '${version}'/" "$constants_file" > "$tmp_file"
if ! grep -q "^pub const version = '${version}'$" "$tmp_file"; then
	echo "could not update the version constant in ${constants_file}" >&2
	exit 1
fi
chmod --reference="$constants_file" "$tmp_file" 2>/dev/null || chmod 0644 "$tmp_file"
mv "$tmp_file" "$constants_file"
trap - EXIT INT TERM

git add "$version_file" "$constants_file"
git commit -m "Bump version to ${version}"
git tag --annotate "$tag" --message "Release ${tag}"
git push --atomic "$remote" "HEAD:refs/heads/${branch}" "refs/tags/${tag}"

echo "Committed version ${version}, created tag ${tag}, and pushed both to ${remote}."