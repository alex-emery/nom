# The preamble layers.sh sources first:
# unset variables are errors, the shell is at the repo's root, the locale is
# C, and words split on newlines only.
set -u
cd "$(dirname "$0")/.." || exit 1
LC_ALL=C
export LC_ALL
IFS='
'
