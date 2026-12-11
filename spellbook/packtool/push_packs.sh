#!/bin/sh
# Publishes /home/claude/packs/out to the 'packs' branch (history-free).
set -e
W=/home/claude/packs/branch
rm -rf $W && mkdir -p $W && cd $W
git init -q -b packs
cp /home/claude/packs/out/* .
cat > README.md <<'R'
Ready-made site indexes for Spellbook. The app downloads these itself.
R
git add -A
git -c user.name="Spellbook packs" -c user.email="packs@users.noreply.github.com" commit -qm "Index packs $(date -u +%F)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01BV9trx2qdhHAUJsFwQ33ii"
git remote add origin "$(git -C /home/claude/spellbook-ios remote get-url origin)"
git push -q -f origin packs
echo pushed
