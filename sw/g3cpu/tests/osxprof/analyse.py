#!/usr/bin/env python3
"""analyse.py RUNDIR [--split N (last boot without the logger, default 8)] [--boots a-b] [--per-boot]: OS X 10.1 boot timing over the boots osxprof.sh wrote.

Every time is in seconds after "0 bootr" (the board's progress line that sends the OF boot command):
  board epoch of bootr from b<i>/t0.txt; Mac clock = board clock + mac_minus_board (mean of offset_pre/post.txt);
  the guest clock is the Mac clock to the second (TZ GMT on both), so guest epoch - (bootr + mac_minus_board).
Phases: kernel start (kern.boottime, 1 s), syslogd and daemon pid files (ls -lTc mtime, 1 s), auto-login (last wtmp
"console nshearma"), BootStamp login item (start, first ps poll that sees Dock / Finder / SystemUIServer, settle = first
second from which the wake latency stays low), menu bar / Dock from the HDMI shots (osx_mbdock.py thresholds, each shot
at its real board epoch), per-process CPU time at the guest read (~bootr+235 s), and the largest system.log gaps.
Boots 1..split (default 8) ran without the logger, split+1.. with the BootStamp StartupItem (StartupItem/BootStamp:
SystemStarter forks a perl that logs start / first-seen WindowServer, loginwindow, Dock, Finder, SystemUIServer / wake
latency to /Users/Shared/bootstamp.log; the log is appended across boots and dumped by every guest read, so a boot's
full log is read in the next boot). Boots whose guest read failed still give board and HDMI times. Prints markdown.
"""
import calendar, os, re, statistics, subprocess, sys, time
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
MBDOCK = os.path.join(HERE, '..', '..', 'tools', 'osx_mbdock.py')
MON = {m: i for i, m in enumerate('Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec'.split(), 1)}
MARKERS = {'private/tmp': 'f:/tmp link (rc: root fs rw)', 'IntlDataCache.tecx.0': 'f:IntlDataCache.tecx.0',
           'pppconfd': 'f:pppconfd', 'resolv.conf': 'f:resolv.conf', 'niconfig_local.xml': 'f:niconfig_local.xml',
           'IntlDataCache.0': 'f:IntlDataCache.0', 'IntlDataCache.501': 'f:IntlDataCache.501',
           'console.log': 'f:console.log'}
PIDFILES = ['syslog.pid', 'netinfo_local.pid', 'lookupd.pid', 'inetd.pid', 'automount.pid', 'sshd.pid', 'cron.pid',
            'utmp']
SETTLE_MS, SETTLE_RUN = 30.0, 15   # settled: every lat second for SETTLE_RUN s has max late < SETTLE_MS


def gmt(y, mon, d, hms):
    h, m, s = map(int, hms.split(':'))
    return calendar.timegm((int(y), MON[mon], int(d), h, m, s))


def sections(path):
    sec, cur = defaultdict(list), 'head'
    for ln in open(path, errors='replace'):
        ln = ln.rstrip('\n')
        m = re.match(r'== (\w+)', ln)
        if m:
            cur = m.group(1); continue
        sec[cur].append(ln)
    return sec


def read_t0(d):
    bootr, shots = None, {}
    for ln in open(os.path.join(d, 't0.txt')):
        f = ln.split()
        if f[0] == 'bootr': bootr = float(f[1])
        elif f[0] == 'shot' and (len(f) < 5 or f[4] != 'none'): shots[int(f[1])] = float(f[2])
    return bootr, shots


def mmb(d):
    v = []
    for n in ('offset_pre.txt', 'offset_post.txt'):
        p = os.path.join(d, n)
        if os.path.exists(p): v.append(float(open(p).read().split()[1]))
    return sum(v) / len(v) if v else 0.0


def syslog_year(sec):
    for ln in sec['head']:
        m = re.search(r'kern.boottime = \w+ (\w+) +(\d+) ([\d:]+) (\d+)', ln)
        if m: return m.group(4)
    return time.strftime('%Y')


def shot_flags(d):
    """{slot: {stage: bool}} for the real 1152x870 HDMI shots (osx_mbdock.py's menu-bar test, Dock / clock tests moved
    to where they sit at 1152x870). Shots of any other size are stale files the old tb1.sh picked up and are skipped."""
    from PIL import Image, ImageStat
    sd = os.path.join(d, 'shots'); r = {}
    if not os.path.isdir(sd): return r
    for f in sorted(os.listdir(sd)):
        if not re.match(r't\d{4}\.png$', f): continue
        rgb = Image.open(os.path.join(sd, f)).convert('RGB'); im = rgb.convert('L'); W, H = im.size
        if (W, H) != (1152, 870): continue
        st = lambda box: ImageStat.Stat(im.crop(box))
        panel = st((W // 2 - 100, 300, W // 2 + 100, 560)).mean[0] > 180               # SystemStarter panel
        r[int(f[1:5])] = {
            'panel_gone': not panel,
            'picture': not panel and (lambda c: c.stddev[2] > 8 and c.mean[2] > c.mean[0] + 40)(  # blue desktop picture drawn
                ImageStat.Stat(rgb.crop((0, 40, W, H - 40)))),
            'menubar': st((60, 3, W // 2, 16)).mean[0] > 170,                         # Finder menu bar
            'dock': st((W // 2 - 120, H - 26, W // 2 + 120, H - 4)).stddev[0] > 30,  # Dock strip
            'clock': st((W - 200, 4, W - 10, 16)).stddev[0] > 30}                     # SystemUIServer menu extras
    return r


def proc_name(cmd):
    c = cmd.strip().split()[0] if cmd.strip() else '?'
    m = re.search(r'/([^/]+)\.app/', cmd)
    if m: return m.group(1)
    if 'ApplicationServices.f' in cmd: return 'ATSServer?'
    return os.path.basename(c)


def cpu_s(t):
    p = t.split(':'); s = 0.0
    for x in p: s = s * 60 + float(x)
    return s


def norm_msg(msg):
    msg = re.sub(r'\[\d+\]', '', msg)
    msg = re.sub(r'\b0x[0-9a-f]+\b|\b\d[\d.:]*\b', '#', msg)
    return msg[:70]


def bootstamp_blocks(run, dirs):
    """All BootStamp runs from every guest.txt (the log is appended across boots): {start_epoch: block dict}."""
    blocks = {}
    for d in dirs:
        p = os.path.join(d, 'guest.txt')
        if not os.path.exists(p): continue
        cur = None
        for ln in sections(p).get('bootstamp', []):
            f = ln.split()
            if not f: continue
            if f[0] == 'start':
                st = float(f[1]); cur = blocks.setdefault(st, {'start': st, 'seen': {}, 'lat': {}, 'end': False,
                                                               'poll': float(f[f.index('poll') + 1]) if 'poll' in f else 1.0})
            elif cur is None: continue
            elif f[0] == 'seen' and len(f) >= 3:   # ps -c names WindowServer "Window Manager"
                n = ' '.join(f[1:-1]); cur['seen'][{'Window Manager': 'WindowServer'}.get(n, n)] = float(f[-1])
            elif f[0] == 'lat' and len(f) >= 5: cur['lat'][int(f[1])] = (int(f[2]), float(f[3]), float(f[4]))
            elif f[0] == 'end': cur['end'] = True
    return blocks


def settle(lat):
    ks = sorted(lat)
    for i, k in enumerate(ks):
        run = [lat[j][1] for j in ks if k <= j < k + SETTLE_RUN]
        if len(run) >= SETTLE_RUN - 1 and max(run) < SETTLE_MS: return k
    return None


def analyse_boot(d, blocks):
    b = {'dir': os.path.basename(d)}
    bootr, shots = read_t0(d); off = mmb(d); org = bootr + off
    b['mmb'] = off
    sec = sections(os.path.join(d, 'guest.txt'))
    yr = syslog_year(sec)
    for ln in sec['head']:
        m = re.search(r'kern.boottime = \w+ (\w+) +(\d+) ([\d:]+) (\d+)', ln)
        if m: b['kernel'] = gmt(m.group(4), m.group(1), m.group(2), m.group(3)) - org
        m = re.match(r'guest_date (\d+)', ln)
        if m: b['read'] = int(m.group(1)) - org
        m = re.match(r'ssh_exit (\d+)', ln)
        if m: b['ssh_exit'] = int(m.group(1))
    # pid files etc.
    for ln in sec['files']:
        m = re.search(r'(\w{3}) +(\d+) ([\d:]{8}) (\d{4}) (\S+)$', ln)
        if m and m.group(5) in PIDFILES:
            b['f:' + m.group(5)] = gmt(m.group(4), m.group(1), m.group(2), m.group(3)) - org
        m2 = re.search(r'(\w{3}) +(\d+) ([\d:]{8}) (\d{4}) /tmp -> private/tmp$', ln)
        if m2: b[MARKERS['private/tmp']] = gmt(m2.group(4), m2.group(1), m2.group(2), m2.group(3)) - org
        if m and m.group(5) in MARKERS: b[MARKERS[m.group(5)]] = gmt(m.group(4), m.group(1), m.group(2), m.group(3)) - org
    # auto-login: last "console nshearma" after the last reboot record
    lastboot = None
    for ln in sec['wtmp']:
        f = ln.split()
        if len(f) >= 2 and f[1] == '~': lastboot = int(f[0])
        if len(f) >= 3 and f[1] == 'console' and f[2] == 'nshearma' and (lastboot is None or int(f[0]) >= lastboot):
            b['login'] = int(f[0]) - org
        if len(f) >= 2 and f[1] == '~': b['wtmp_reboot'] = int(f[0]) - org
    # CPU per process
    cpu = defaultdict(float)
    for ln in sec['ps'][1:]:
        m = re.match(r'\s*(\d+)\s+(\d+)\s+(\S+)\s+([\d:.]+)\s+(.*)', ln)
        if m: cpu[proc_name(m.group(5))] += cpu_s(m.group(4))
    b['cpu'] = dict(cpu)
    # system.log
    ev = []
    for ln in sec['syslog']:
        m = re.match(r'(\w{3}) +(\d+) ([\d:]{8}) \S+ (.*)', ln)
        if m: ev.append((gmt(yr, m.group(1), m.group(2), m.group(3)) - org, m.group(4)))
    b['syslog'] = ev
    if ev: b['syslogd'] = ev[0][0]
    for t, msg in ev:
        if 'Root power domain' in msg: b.setdefault('rootpower', t)
        if 'Accepted' in msg and 'sshd' in msg: b.setdefault('first_ssh', t)
        if 'Kicker.bundle' in msg: b.setdefault('kicker', t)
    endt = b.get('login', 1e9) + 40
    be = [(t, m) for t, m in ev if t <= endt and not re.match(r'sshd\[\d+\]: (?!Server listening)', m)]
    gaps = sorted(((be[i + 1][0] - be[i][0], be[i][0], be[i][1], be[i + 1][1]) for i in range(len(be) - 1)), reverse=True)
    b['gaps'] = gaps
    b['extra_ssh'] = sum(1 for t, m in ev if 'Accepted' in m and t < b.get('read', 1e9) - 10)
    # BootStamp: the block that started during this boot
    for st, blk in blocks.items():
        if org < st < org + 180:   # a StartupItem start; later ones (a manual test after the read) are not this boot's
            b['bs_start'] = st - org; b['poll'] = blk['poll']
            for p, t in blk['seen'].items(): b['bs_seen_' + p] = t - org
            s = settle(blk['lat'])
            if s is not None: b['bs_settle'] = s - org
            if blk['lat']:
                b['bs_lat_total_s'] = sum(v[2] for v in blk['lat'].values()) / 1000
    # HDMI shots at their real board epochs
    fl = shot_flags(d)
    b['shot_fmt'] = 'new' if any(len(l.split()) >= 5 for l in open(os.path.join(d, 't0.txt'))) else 'old'
    for slot in sorted(fl):
        if slot not in shots: continue
        t = shots[slot] - bootr
        for k, v in fl[slot].items():
            if v and 'hdmi_' + k not in b: b['hdmi_' + k] = t
            if not v and 'hdmi_' + k not in b: b['hdmi_pre_' + k] = t   # last real shot without it (lower bound)
    b['shots_real'] = len(fl)
    prog = os.path.join(d, 'progress.txt')
    if os.path.exists(prog):
        for ln in open(prog):
            m = re.search(r'Shut Down \(Cuda POWER_DOWN\) after (\d+)s', ln)
            if m: b['shutdown'] = int(m.group(1))
    return b


PHASES = [
    ('kernel', 'kernel start (kern.boottime)'),
    ('f:/tmp link (rc: root fs rw)', '/tmp symlink made (rc, root fs rw)'),
    ('f:IntlDataCache.tecx.0', 'IntlDataCache.tecx.0 (root, ~6 MB)'),
    ('f:pppconfd', 'pppconfd socket (configd up)'),
    ('f:resolv.conf', 'resolv.conf / niconfig (configd network)'),
    ('syslogd', 'syslogd restart (first system.log line)'),
    ('f:syslog.pid', 'syslog.pid'),
    ('f:netinfo_local.pid', 'netinfod local pid'),
    ('f:lookupd.pid', 'lookupd pid'),
    ('f:inetd.pid', 'inetd pid'),
    ('f:automount.pid', 'automount pid'),
    ('f:sshd.pid', 'sshd pid'),
    ('f:cron.pid', 'cron pid (last SystemStarter item)'),
    ('f:IntlDataCache.0', 'IntlDataCache.0 (loginwindow as root)'),
    ('rootpower', '"Root power domain" (loginwindow)'),
    ('login', 'auto-login (wtmp console nshearma)'),
    ('f:IntlDataCache.501', 'IntlDataCache.501 (user session)'),
    ('f:console.log', '/var/tmp/console.log (user session)'),
    ('bs_start', 'BootStamp StartupItem started'),
    ('bs_seen_WindowServer', 'WindowServer seen by ps'),
    ('bs_seen_loginwindow', 'loginwindow seen by ps'),
    ('bs_seen_Finder', 'Finder seen by ps'),
    ('bs_seen_Dock', 'Dock seen by ps'),
    ('bs_seen_SystemUIServer', 'SystemUIServer seen by ps'),
    ('hdmi_panel_gone', 'startup panel gone on HDMI'),
    ('hdmi_picture', 'desktop picture on HDMI'),
    ('hdmi_menubar', 'Finder menu bar on HDMI'),
    ('hdmi_dock', 'Dock on HDMI'),
    ('hdmi_clock', 'menu bar clock on HDMI'),
    ('hdmi_pre_menubar', '  last shot without the menu bar (lower bound)'),
    ('hdmi_pre_dock', '  last shot without the Dock (lower bound)'),
    ('bs_settle', 'guest settled (wake latency < %d ms for %d s)' % (SETTLE_MS, SETTLE_RUN)),
    ('shutdown', 'Shut Down to Cuda POWER_DOWN (s)'),
]


def stats(v):
    if not v: return None
    return (len(v), statistics.mean(v), min(v), max(v), statistics.stdev(v) if len(v) > 1 else 0.0)


def fmt(s):
    if s is None: return '–'
    n, m, lo, hi, sd = s
    return '%.1f ±%.1f [%.0f–%.0f] (%d)' % (m, sd, lo, hi, n)


def main():
    a = sys.argv[1:]
    run = a[0]; split = 8; rng = None; per_boot = '--per-boot' in a
    if '--split' in a: split = int(a[a.index('--split') + 1])
    if '--boots' in a: lo, hi = a[a.index('--boots') + 1].split('-'); rng = (int(lo), int(hi))
    dirs = sorted((os.path.join(run, x) for x in os.listdir(run) if re.match(r'b\d+$', x)),
                  key=lambda p: int(os.path.basename(p)[1:]))
    dirs = [d for d in dirs if os.path.exists(os.path.join(d, 'done')) and os.path.exists(os.path.join(d, 'guest.txt'))]
    if rng: dirs = [d for d in dirs if rng[0] <= int(os.path.basename(d)[1:]) <= rng[1]]
    blocks = bootstamp_blocks(run, dirs)
    boots = [analyse_boot(d, blocks) for d in dirs]
    num = lambda b: int(b['dir'][1:])
    def grp(b):
        if num(b) <= split: return 'no logger'
        return 'logger, ps every %g s' % b.get('poll', 1.0) if 'poll' in b else 'logger, poll ?'
    G = defaultdict(list)
    for b in boots: G[grp(b)].append(b)
    G = [(k + ' (' + ','.join(b['dir'][1:] for b in v) + ')', v) for k, v in G.items()]

    print('# OS X 10.1 boot timing: %d boots (%s)\n' % (len(boots), ', '.join(b['dir'] for b in boots)))
    print('Seconds after `0 bootr`. Cell: mean ±stdev [min–max] (n). Δ: group mean minus the first group\'s.\n')
    print('| phase | ' + ' | '.join(g[0] for g in G) + ''.join(' | Δ ' + g[0].split(' (')[0] for g in G[1:]) + ' |')
    print('|---' + '|---:' * (2 * len(G) - 1) + '|')
    for k, label in PHASES:
        ss = [stats([b[k] for b in g[1] if k in b]) for g in G]
        if not any(ss): continue
        dm = ['%+.1f' % (x[1] - ss[0][1]) if x and ss[0] else '–' for x in ss[1:]]
        print('| %s | ' % label + ' | '.join(fmt(x) for x in ss) + ''.join(' | ' + d for d in dm) + ' |')

    # derived intervals
    print('\n## Phase lengths (s)\n')
    IV = [('bootr → kernel', None, 'kernel'), ('kernel → syslogd', 'kernel', 'syslogd'),
          ('syslogd → sshd pid', 'syslogd', 'f:sshd.pid'), ('sshd → cron pid', 'f:sshd.pid', 'f:cron.pid'),
          ('cron → auto-login', 'f:cron.pid', 'login'), ('auto-login → Dock seen (ps)', 'login', 'bs_seen_Dock'),
          ('auto-login → picture (HDMI)', 'login', 'hdmi_picture'), ('auto-login → menu bar (HDMI)', 'login', 'hdmi_menubar'),
          ('auto-login → Dock (HDMI)', 'login', 'hdmi_dock'),
          ('auto-login → settled', 'login', 'bs_settle')]
    print('| interval | ' + ' | '.join(g[0] for g in G) + ''.join(' | Δ ' + g[0].split(' (')[0] for g in G[1:]) + ' |')
    print('|---' + '|---:' * (2 * len(G) - 1) + '|')
    for label, x, y in IV:
        ss = [stats([b[y] - (b[x] if x else 0) for b in g[1] if y in b and (x is None or x in b)]) for g in G]
        if not any(ss): continue
        dm = ['%+.1f' % (v[1] - ss[0][1]) if v and ss[0] else '–' for v in ss[1:]]
        print('| %s | ' % label + ' | '.join(fmt(v) for v in ss) + ''.join(' | ' + d for d in dm) + ' |')

    if per_boot:
        print('\n## Per boot\n')
        cols = ['kernel', 'syslogd', 'f:sshd.pid', 'f:cron.pid', 'login', 'bs_start', 'bs_seen_Dock', 'hdmi_picture', 'hdmi_menubar',
                'hdmi_dock', 'shot_fmt',
                'bs_settle', 'poll', 'shutdown', 'extra_ssh', 'mmb']
        print('| boot | ' + ' | '.join(c.replace('f:', '').replace('bs_seen_', 'seen ') for c in cols) + ' |')
        print('|---' + '|---:' * len(cols) + '|')
        for b in boots:
            print('| %s | ' % b['dir'] + ' | '.join(('%.1f' % b[c] if isinstance(b.get(c), float) else str(b.get(c, '–')))
                                               for c in cols) + ' |')

    print('\n## CPU time at the guest read (s, ps TIME)\n')
    names = defaultdict(list); G = [(n, [b for b in g if b['cpu']]) for n, g in G]
    for b in boots:
        for n, t in b['cpu'].items(): names[n].append(t)
    top = sorted(names, key=lambda n: -statistics.mean(names[n]))[:20]
    print('| process | ' + ' | '.join(g[0] + ' mean [min–max]' for g in G) + ' |')
    print('|---' + '|---:' * len(G) + '|')
    for n in top:
        print('| %s | ' % n + ' | '.join('%.2f [%.2f–%.2f]' % (statistics.mean(v), min(v), max(v)) for v in
                                       ([b['cpu'].get(n, 0.0) for b in g[1]] for g in G)) + ' |')
    for g in G:
        tot = [sum(b['cpu'].values()) for b in g[1]]
        rd = [b['read'] for b in g[1] if 'read' in b]
        print('\n%s: total process CPU %.1f s (min %.1f, max %.1f) at read time %.1f s after bootr' %
              (g[0], statistics.mean(tot), min(tot), max(tot), statistics.mean(rd) if rd else 0))

    print('\n## Largest system.log gaps (s; gap ending at the next message)\n')
    agg = defaultdict(list)
    for b in boots:
        for gap, t, prev, nxt in b['gaps'][:8]:
            if gap >= 3: agg[(norm_msg(prev), norm_msg(nxt))].append((gap, t))
    rows = sorted(agg.items(), key=lambda kv: -sum(g for g, _ in kv[1]) / len(boots))
    print('| mean gap | boots | at (mean) | after | before |')
    print('|---:|---:|---:|---|---|')
    for (p, n), v in rows[:15]:
        print('| %.1f | %d | %.0f | `%s` | `%s` |' % (statistics.mean(g for g, _ in v), len(v),
                                                     statistics.mean(t for _, t in v), p, n))

    bs = [b for b in boots if 'bs_lat_total_s' in b]
    if bs:
        print('\n## BootStamp\n')
        for name, g in G:
            pc = [b['cpu']['perl'] for b in g if 'perl' in b['cpu']]
            ps = [b['cpu'].get('ps', 0) for b in g if b['cpu']]
            lt = [b['bs_lat_total_s'] for b in g if 'bs_lat_total_s' in b]
            if pc or lt:
                print('%s: perl CPU at read %.2f s (n %d); summed wake lateness over the 200 s lat window %.1f s (n %d)' %
                      (name, statistics.mean(pc) if pc else 0, len(pc), statistics.mean(lt) if lt else 0, len(lt)))
    conf = [b['dir'] for b in boots if b['extra_ssh'] > 1]
    if conf: print('\nBoots with extra ssh logins before the read (load during boot): ' + ', '.join(conf))


if __name__ == '__main__':
    main()
