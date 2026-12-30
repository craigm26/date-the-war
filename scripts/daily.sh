#!/usr/bin/env bash
# The daily job: fetch candidates, draft entries, rebuild, test, push, and
# publish through the personalsite copy. Runs from the systemd user timer
# date-the-war-daily.timer on the Pi. Log: ~/date-the-war-daily.log
set -uo pipefail
export PATH="$HOME/.nvm/versions/node/v24.16.0/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
REPO="$HOME/projects/craigm26/date-the-war"
SITE="$HOME/projects/craigm26/personalsite"
SITE_COPY="$HOME/.cache/date-the-war/site"
TODAY="$(date -u +%F)"
cd "$REPO" || exit 1

# Mail the operator when a step fails so a red test cannot stall the job for
# days unnoticed (it did, 2026-09-09 and 09-10). Uses the same smtp.env as
# send_reels.py; without it the failure only goes to the log.
alert() {
  echo "ALERT: $1"
  python3 - "$1" <<'PY' || echo "alert mail failed"
import os, sys, smtplib, ssl
from email.message import EmailMessage
p = os.path.expanduser('~/.config/date-the-war/smtp.env')
if not os.path.exists(p): sys.exit(0)
env = dict(l.rstrip('\n').split('=', 1) for l in open(p) if '=' in l and not l.startswith('#'))
env = {k: v.strip().strip('"') for k, v in env.items()}
m = EmailMessage(); m['From'] = env.get('MAIL_FROM', env['SMTP_USER']); m['To'] = 'craigm26@gmail.com'
m['Subject'] = 'Date the war daily job failed: ' + sys.argv[1]
log = os.path.expanduser('~/date-the-war-daily.log')
tail = open(log).read()[-4000:] if os.path.exists(log) else ''
m.set_content(sys.argv[1] + '\n\nLast log lines:\n' + tail)
with smtplib.SMTP(env.get('SMTP_HOST', 'smtp.gmail.com'), int(env.get('SMTP_PORT', '587')), timeout=60) as s:
    s.starttls(context=ssl.create_default_context()); s.login(env['SMTP_USER'], env['SMTP_PASS']); s.send_message(m)
PY
}
echo "== $(date -Is) daily start ($TODAY)"
git pull -q --ff-only origin main || echo "pull failed, continuing on local state"
node scripts/fetch-candidates.mjs "$TODAY" || { echo "fetch failed"; exit 0; }
node scripts/draft-daily.mjs "$TODAY" || echo "draft step returned $?"
node scripts/build-events.mjs || { alert "build failed"; exit 1; }
npm test >/tmp/dtw-test.log 2>&1 || { tail -30 /tmp/dtw-test.log; alert "tests failed"; exit 1; }
if git status --porcelain | grep -qE 'data/(daily|inbox|all-events)'; then
  N=$(node -e "const f='data/daily/$TODAY.json';try{console.log(require('fs').existsSync(f)?JSON.parse(require('fs').readFileSync(f,'utf8')).length:0)}catch{console.log(0)}")
  git add data/daily data/inbox data/all-events.json data/meta.json data/reels.json reels.xml
  git -c user.name="Craig Merry" -c user.email="craigm26@gmail.com" commit -q -m "Daily: $N auto-drafted events for $TODAY

Fetched from the day's feeds and drafted by the daily job; every entry is
marked auto and unreviewed. Reel: https://craigmerry.com/date-the-war/#day@$TODAY@reel" && git push -q origin main && echo "pushed date-the-war ($N events)" || alert "repo commit or push failed"
  # Publish from a private clean copy of the site, never from the main checkout:
  # uncommitted work there would block the pull or ship by accident. DigitalOcean
  # runs the site build itself, so only this experiment's files are committed.
  if [ ! -e "$SITE_COPY/.git" ]; then
    mkdir -p "$(dirname "$SITE_COPY")"
    git -C "$SITE" worktree prune
    git -C "$SITE" worktree add -q --detach "$SITE_COPY" origin/master || { alert "site copy could not be created"; exit 1; }
  fi
  cd "$SITE_COPY" || { alert "site copy missing"; exit 1; }
  git fetch -q origin master && git checkout -q --force --detach origin/master || { alert "site fetch failed"; exit 1; }
  DATE_THE_WAR_SRC="$REPO" ./scripts/sync-date-the-war.sh && mkdir -p dist/date-the-war && rsync -a --delete public/date-the-war/ dist/date-the-war/ || { alert "site sync failed"; exit 1; }
  git add -A public/date-the-war dist/date-the-war
  if git diff --cached --quiet; then
    echo "site already current"
  else
    git -c user.name="Craig Merry" -c user.email="craigm26@gmail.com" commit -q -m "Date the war: daily events for $TODAY" && git push -q origin HEAD:master && echo "pushed personalsite" || { alert "site commit or push failed"; exit 1; }
  fi
  cd "$REPO" && python3 scripts/send_reels.py "$TODAY" || echo "send step returned $?"
else
  echo "no changes"
fi
echo "== $(date -Is) daily done"
