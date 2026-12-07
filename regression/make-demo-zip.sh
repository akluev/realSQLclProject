#!/usr/bin/env bash
# Rebuild regression/sqlcl-regression-demo.zip from TEST_REPO: a copy with every branch except
# the configurations' and the remote removed, every configuration's branch reset to its baseline tag,
# a clean working tree. TEST_REPO itself is not changed. Usage: regression/make-demo-zip.sh
# (Python only writes the zip: Git Bash has no zip, and Compress-Archive drops .git.)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
source "$here/config.sh"
OUT=${OUT:-$here/sqlcl-regression-demo.zip}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
copy="$tmp/sqlcl-regression-demo"
cp -r "$TEST_REPO" "$copy"
cd "$copy"
git reset -q --hard
git clean -qfdx
git checkout -q --detach
first=
while IFS=$'\t' read -r branch tag; do
  first=${first:-$branch}
  git branch -f "$branch" "$tag"
done < <(jq -r '.[] | [.branch, .baselineTag] | @tsv' "$here/configurations.json" | tr -d '\r')
git checkout -q -f "$first"
keep=$(jq -r ".[].branch" "$here/configurations.json" | sed "s/[[:cntrl:]]//g")
git for-each-ref --format='%(refname:short)' refs/heads | grep -vxF "$keep" | xargs -r git branch -q -D
git remote | xargs -r -n1 git remote remove
git reflog expire --expire=now --all
git gc -q --prune=now
cd "$tmp"
rm -f "$OUT"
python -m zipfile -c "$OUT" sqlcl-regression-demo
echo "Wrote $OUT"; git -C "$copy" branch -v | cat
