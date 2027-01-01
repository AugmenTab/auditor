#!/bin/bash
# Run inside the pinned Linux image with absolute paths to release binaries.
set -euo pipefail
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
mkdir tools
cat > tools/git <<'SH'
#!/bin/sh
echo "$*" >> "${0%/*}/calls"
exec /usr/bin/git "$@"
SH
chmod +x tools/git
gcc -x c -o tools/measure - <<'C'
#include <sys/wait.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
#include <stdio.h>
double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC,&t);
  return t.tv_sec + 1e-9*t.tv_nsec;
}
int main(int argc, char **argv) {
  double start=now();
  pid_t child=fork();
  if(child==0){execv(argv[1],argv+1);_exit(127);}
  int status;
  struct rusage u;
  if(child<0 || wait4(child,&status,0,&u)<0 || status) return 1;
  fprintf(stderr,"%.4f seconds %ld KiB RSS %ld blocks written ",now()-start,u.ru_maxrss,u.ru_oublock);
}
C
export HOME=$PWD
git init -q -b main repo
cd repo
git config user.name Example
git config user.email example@example.test
git config gc.auto 0
echo '*.bin -diff' > .gitattributes
for i in $(seq 1 330); do
  echo "x = $i" >> code.py
  if ((i%3==0)); then echo "x$i = $i" >> Module.hs; fi
  if ((i%10==0)); then printf '\0%s' "$i" > data.bin; fi
  if ((i%25==0)); then mv code.py alt.py; fi
  git add -A
  export GIT_AUTHOR_DATE="@$((1609459200+i*3600)) +0000"
  GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE" git commit -qm change
  if ((i%25==0)); then mv alt.py code.py; fi
  if ((i==150)); then git branch duplicate; fi
  if ((i==300)); then git branch initial; fi
done
tip=$(git rev-parse HEAD)
cd ..
echo '{"ledger":"db","names":["Example"],"sources":[{"id":"demo","paths":["repo"]}]}' > auditor.json
measure() {
  : > tools/calls
  PATH="$PWD/tools:$PATH" tools/measure "$bin" "$1" >/dev/null
  echo "git $(wc -l < tools/calls) init $(grep -c ' init ' tools/calls) db $(stat -c%s db)"
}
for bin do
  echo "$bin $(stat -c%s "$bin")"
  git -C repo update-ref refs/heads/main refs/heads/initial
  measure scan
  measure scan
  git -C repo update-ref refs/heads/main "$tip"
  measure scan
  measure export
  sqlite3 db 'select count(*) from commits; select language,sum(additions),sum(deletions) from language_counts group by language;'
  rm db snapshot.sqlite summary.json
done
