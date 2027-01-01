# part.py : the results of a long bug injection kept one by one, so that a run that was stopped goes on
# where it was: PART=<file> ./mutate_cpu.py (without PART nothing is kept). The file is used only as
# long as the script and the RTL are the ones it was begun with; otherwise it is begun again.
import hashlib, json, os, sys, threading

LOCK = threading.Lock()


def keep(run, script, rtl):
    p = os.environ.get('PART')
    if not p or os.path.abspath(sys.argv[0]) != os.path.abspath(script):     # (a script that is imported by another: not its file)
        return run
    h = hashlib.sha256(open(script, 'rb').read())
    for d, sub, fs in sorted(os.walk(rtl)):
        for f in sorted(fs):
            h.update(open(os.path.join(d, f), 'rb').read())
    key, done = h.hexdigest(), {}
    lines = open(p).read().split('\n') if os.path.exists(p) else []
    if lines and lines[0] == key:
        for l in lines[1:]:
            try:
                r = json.loads(l)
                done[r[0]] = tuple(r)
            except ValueError:                       # (the last line, cut off)
                pass
    with open(p, 'w') as o:
        o.write(key + '\n' + ''.join(json.dumps(r) + '\n' for r in done.values()))

    def kept(i, m):
        if i in done:
            return done[i]
        r = run(i, m)
        with LOCK, open(p, 'a') as o:
            o.write(json.dumps(r) + '\n')
        return r
    return kept
