#!/bin/bash
set -u
umask 077

# --- KONFIGURATION -----------------------------------------------------------
TS_DIR="/backup-intern/timeshift/snapshots"

# BackInTime-Profile (die drei Arrays müssen gleich lang sein)
# Snapshot-Ordner je Profil: <Backup-Ziel>/backintime/<Host>/<User>/<Profil-ID>
# ACHTUNG: Pfade (v.a. Synology) und Profil-IDs bitte anpassen!
BIT_NAME=("Hauptprofil" "Synology" "aur-intern")
BIT_ID=(1 2 3)
BIT_DIR=(
    "/backup-intern/backintime/LEGION/root/1"
    "/mnt/synology/backintime/LEGION/root/2"
    "/backup-intern/backintime/LEGION/root/3"
)
BIT_LABEL=("Hauptprofil" "Synology" "aur-intern")   # Kurzname in der Ausgabe

# Aufbewahrungsregeln für die Vorhersage "Nächste Bereinigung"
TS_CONF="/etc/timeshift/timeshift.json"   # Timeshift: schedule_* / count_* werden daraus gelesen
# BackInTime (aus /root/.config/backintime/config übernommen, gleiche Reihenfolge wie BIT_NAME):
BIT_KEEP_ALL=(2 1 1)       # smart_remove.keep_all        (Tage: alle behalten)
BIT_KEEP_DAY=(7 1 1)       # smart_remove.keep_one_per_day   (Tage: einer pro Tag)
BIT_KEEP_WEEK=(4 1 1)      # smart_remove.keep_one_per_week  (Wochen: einer pro Woche)
BIT_KEEP_MONTH=(2 1 1)     # smart_remove.keep_one_per_month (Monate: einer pro Monat)
BIT_MAX_AGE_DAYS=(0 1 0)   # remove_old_snapshots: älter als N Tage löschen (0 = aus)

WIDTH=58                      # Breite der Ausgabezeilen
COLOR_LAST="#cccccc"          # Farbe "Letztes ..."
COLOR_NEXT="#99ccff"          # Farbe "Nächstes ..."
COLOR_DUR="#aaddaa"           # Farbe "Dauer ..."
COLOR_CLEAN="#ff9933"         # Farbe "Nächste Bereinigung" (orange)
COLOR_SOON_OK="#66cc66"       # "Nächstes Backup": mehr als 10 Min entfernt (grün)
COLOR_SOON_WARN="#ffd633"     # "Nächstes Backup": 3 bis 10 Min entfernt (gelb)
COLOR_SOON_NOW="#ff6666"      # "Nächstes Backup": 2 Min oder weniger (rot)
DUR_SAMPLES=5                 # Anzahl letzter Snapshots für die Dauer-Schätzung (Median)
CRON_CACHE_MIN=10             # Cache-Dauer für 'sudo crontab -l' in Minuten
# -----------------------------------------------------------------------------

SEP=$(printf '%*s' "$WIDTH" '' | tr ' ' '-')
NPROF=${#BIT_NAME[@]}

# Pango-Markup escapen (&, <, >)
esc() {
    local s="$1"
    s="${s//&/&amp;}"
    s="${s//</&lt;}"
    s="${s//>/&gt;}"
    printf '%s' "$s"
}

# Zeile auf feste Breite bringen (erst padden, dann escapen)
line() {   # $1=Farbe  $2=Text
    local padded
    padded=$(printf "%${WIDTH}s" "$2")
    printf "<span font_family='monospace' size='small' foreground='%s'>%s</span>\n" "$1" "$(esc "$padded")"
}

# Zeile mit linksbündiger Beschreibung und rechtsbündigem Wert (Gesamtbreite = WIDTH)
line_lr() {   # $1=Farbe  $2=Beschreibung  $3=Wert
    local gap padded
    gap=$(( WIDTH - ${#2} - ${#3} ))
    (( gap < 1 )) && gap=1
    padded=$(printf '%s%*s%s' "$2" "$gap" '' "$3")
    printf "<span font_family='monospace' size='small' foreground='%s'>%s</span>\n" "$1" "$(esc "$padded")"
}

# Sekunden -> "~45 Sek" / "~12 Min" / "~1 Std 05 Min"
fmt_dur() {
    local s="$1" m
    if (( s < 60 )); then
        printf '~%d Sek' "$s"
    else
        m=$(( (s + 30) / 60 ))
        if (( m < 60 )); then printf '~%d Min' "$m"
        else printf '~%d Std %02d Min' $(( m / 60 )) $(( m % 60 )); fi
    fi
}

# Voraussichtliche Dauer = Median der letzten $DUR_SAMPLES Snapshots.
# Start = Zeitstempel im Ordnernamen, Ende = mtime einer Abschluss-Datei im Snapshot.
est_duration() {   # $1=Ordner  $2=ts|bit
    local dir="$1" kind="$2" name start end marker f secs median
    local -a vals=()
    [ -d "$dir" ] || { printf '–'; return; }
    while IFS= read -r name; do
        if [ "$kind" = ts ]; then
            # YYYY-MM-DD_HH-MM-SS
            start=$(date -d "${name:0:10} ${name:11:2}:${name:14:2}:${name:17:2}" +%s 2>/dev/null) || continue
            marker="$dir/$name/info.json"
        else
            # YYYYMMDD-HHMMSS[-ID]
            [ -e "$dir/$name/failed" ] && continue
            start=$(date -d "${name:0:8} ${name:9:2}:${name:11:2}:${name:13:2}" +%s 2>/dev/null) || continue
            marker=""
            for f in takesnapshot.log.bz2 takesnapshot.log.gz takesnapshot.log info; do
                [ -e "$dir/$name/$f" ] && { marker="$dir/$name/$f"; break; }
            done
        fi
        [ -n "$marker" ] && [ -e "$marker" ] || continue
        end=$(stat -c %Y "$marker" 2>/dev/null) || continue
        secs=$(( end - start ))
        (( secs > 0 && secs < 172800 )) && vals+=("$secs")
    done < <(
        if [ "$kind" = ts ]; then
            find "$dir" -mindepth 1 -maxdepth 1 -type d -name '20[0-9][0-9]-*' -printf '%f\n' 2>/dev/null
        else
            find "$dir" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended \
                 -regex '.*/[0-9]{8}-[0-9]{6}(-[0-9]+)?' -printf '%f\n' 2>/dev/null
        fi | sort -r | head -n "$DUR_SAMPLES"
    )
    (( ${#vals[@]} )) || { printf 'keine Daten'; return; }
    median=$(printf '%s\n' "${vals[@]}" | sort -n | sed -n "$(( (${#vals[@]} + 1) / 2 ))p")
    fmt_dur "$median"
}

# 1. Laufende Prozesse prüfen (am Anfang der Kommandozeile verankert) ----------
is_running() { pgrep -f "$1" >/dev/null 2>&1; }

TS_BACKUP=0; TS_CLEAN=0
PS_ALL=$(ps -eo args= 2>/dev/null)

# Direkter Aufruf von timeshift
grep -Eq -- '^(/usr/bin/|/usr/sbin/)?timeshift(-gtk)? .*--(create|restore)' <<<"$PS_ALL" && TS_BACKUP=1
grep -Eq -- '^(/usr/bin/|/usr/sbin/)?timeshift(-gtk)? .*--delete'           <<<"$PS_ALL" && TS_CLEAN=1

# Hilfsprozesse (laut Mitschnitt): rsync nach .../snapshots/<neu>/ = Backup,
# rm -rf .../snapshots/<alt>/ = Aufräumen
grep -Eq -- '^rsync .*/timeshift/snapshots' <<<"$PS_ALL" && TS_BACKUP=1
grep -Eq -- '^rm .*/timeshift/snapshots'    <<<"$PS_ALL" && TS_CLEAN=1

# Timeshift-Lauf aktiv, aber gerade ohne Hilfsprozess (kurze Pausen zwischen Backup und
# Bereinigung). Nur der CLI-Lauf zählt, ein offenes timeshift-gtk-Fenster nicht.
TS_ALIVE=0
grep -Eq -- '^(/usr/bin/|/usr/sbin/)?timeshift .*--(check|create|delete|restore)' <<<"$PS_ALL" && TS_ALIVE=1

# BackInTime: alle backintime-Prozesse einmal holen, dann je Profil filtern
BIT_PS=$(pgrep -af '^(/usr/bin/)?(python[0-9.]* .*)?backintime(\.py)? ' 2>/dev/null || true)

BIT_BACKUP=(); BIT_CLEAN=()
for ((i=0; i<NPROF; i++)); do
    id="${BIT_ID[i]}"; name="${BIT_NAME[i]}"
    # Zeilen dieses Profils (--profile-id N oder --profile "Name");
    # Hauptprofil (ID 1) läuft ggf. auch ganz ohne Profil-Angabe
    mine=$(grep -E -- "--profile(-id)? ['\"]?(${id}|${name})['\"]?( |\$)" <<<"$BIT_PS" || true)
    if [ "$id" = "1" ]; then
        mine+=$'\n'$(grep -vE -- '--profile(-id)? ' <<<"$BIT_PS" || true)
    fi
    BIT_BACKUP[i]=0; BIT_CLEAN[i]=0

    # Hauptprozess des Profils: Backup (die Bereinigung läuft darin mit)
    grep -Eq -- '(^| )(backup-job|backup)( |$)|--backup'   <<<"$mine" && BIT_BACKUP[i]=1
    # Explizite Aufräum-Kommandos (falls vorhanden)
    grep -Eq -- '(^| )(--delete|smart-remove|remove)( |$)' <<<"$mine" && BIT_CLEAN[i]=1

    # Hilfsprozesse im Snapshot-Ordner dieses Profils:
    # Ziel new_snapshot = Backup, anderer Snapshot-Ordner = Aufräumen
    bdir="${BIT_DIR[i]%/}"
    helpers=$(grep -E -- '(^|/)(rsync|rm|find) ' <<<"$PS_ALL" | grep -F -- "$bdir/" || true)
    if [ -n "$helpers" ]; then
        if grep -Fq -- '/new_snapshot' <<<"$helpers"; then
            BIT_BACKUP[i]=1
        else
            BIT_CLEAN[i]=1
        fi
    fi

    # Bereinigung hat Vorrang, nie beides gleichzeitig anzeigen
    (( BIT_CLEAN[i] )) && BIT_BACKUP[i]=0
done

# 2. Letzter Timeshift-Snapshot -------------------------------------------------
if [ -d "$TS_DIR" ]; then
    LAST_TS=$(find "$TS_DIR" -mindepth 1 -maxdepth 1 -type d -name '20[0-9][0-9]-*' -printf '%f\n' 2>/dev/null | sort -r | head -n 1)
    [ -z "$LAST_TS" ] && LAST_TS="Keine vorhanden"
else
    LAST_TS="Pfad nicht gemountet"
fi

# 3. Letzter BackInTime-Snapshot je Profil (Ordner: YYYYMMDD-HHMMSS[-ID]) ------
LAST_BIT=()
for ((i=0; i<NPROF; i++)); do
    dir="${BIT_DIR[i]}"
    if [ -d "$dir" ]; then
        RAW_BIT=$(find "$dir" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended \
                       -regex '.*/[0-9]{8}-[0-9]{6}(-[0-9]+)?' -printf '%f\n' 2>/dev/null | sort -r | head -n 1)
        if [[ "$RAW_BIT" =~ ^([0-9]{4})([0-9]{2})([0-9]{2})-([0-9]{2})([0-9]{2})([0-9]{2}) ]]; then
            LAST_BIT[i]="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}_${BASH_REMATCH[4]}-${BASH_REMATCH[5]}-${BASH_REMATCH[6]}"
        else
            LAST_BIT[i]="Keine vorhanden"
        fi
    else
        LAST_BIT[i]="Pfad nicht gemountet"
    fi
done

# 3b. Voraussichtliche Dauer (aus den letzten Snapshots) -----------------------
DUR_TS=$(est_duration "$TS_DIR" ts)
DUR_BIT=()
for ((i=0; i<NPROF; i++)); do
    DUR_BIT[i]=$(est_duration "${BIT_DIR[i]}" bit)
done

# 4. Root-Crontab gecacht holen (vermeidet sudo-Aufruf bei jedem Lauf) ----------
CACHE="${XDG_RUNTIME_DIR:-/tmp}/backup-status-rootcron.$(id -u)"
ROOT_OK=1
if [ ! -f "$CACHE" ] || [ -n "$(find "$CACHE" -mmin +"$CRON_CACHE_MIN" 2>/dev/null)" ]; then
    # User-Crontab + Root-Crontab (BackInTime kann in beiden eingetragen sein)
    USER_CRON=$(crontab -l 2>/dev/null)
    if ROOT_CRON=$(sudo -n crontab -l 2>/dev/null); then
        printf '%s\n%s\n' "$USER_CRON" "$ROOT_CRON" >"$CACHE"
    else
        # Fehlgeschlagenes Ergebnis NICHT cachen -> nächster Lauf versucht es erneut
        ROOT_OK=0
        rm -f "$CACHE"
        printf '%s\n' "$USER_CRON" >"$CACHE.user"
        CACHE="$CACHE.user"
    fi
fi

# 5. Nächste geplante Läufe (ein Python-Aufruf für alle Muster) -----------------
PY_ARGS=("timeshift")
for ((i=0; i<NPROF; i++)); do
    PY_ARGS+=("bit:${BIT_ID[i]}:${BIT_NAME[i]}")
done

mapfile -t NEXT < <(python3 - "$CACHE" "${PY_ARGS[@]}" <<'PY'
import sys, re, glob, subprocess, datetime

cachefile, *patterns = sys.argv[1:]
now = datetime.datetime.now().replace(second=0, microsecond=0)

MONTHS = {n: i + 1 for i, n in enumerate("jan feb mar apr may jun jul aug sep oct nov dec".split())}
DAYS   = {n: i for i, n in enumerate("sun mon tue wed thu fri sat".split())}
MACROS = {
    "@hourly":   "0 * * * *",
    "@daily":    "0 0 * * *",
    "@midnight": "0 0 * * *",
    "@weekly":   "0 0 * * 0",
    "@monthly":  "0 0 1 * *",
    "@yearly":   "0 0 1 1 *",
    "@annually": "0 0 1 1 *",
}

def num(tok, names):
    t = tok.lower()
    return names[t] if t in names else int(t)

def expand(expr, lo, hi, names=None):
    names = names or {}
    out = set()
    for part in expr.split(","):
        rng, sep, step = part.partition("/")
        step = int(step) if sep else 1
        if step < 1:
            raise ValueError("step")
        if rng == "*":
            a, b = lo, hi
        elif "-" in rng:
            x, y = rng.split("-", 1)
            a, b = num(x, names), num(y, names)
        else:
            a = num(rng, names)
            b = hi if sep else a
        out.update(range(a, b + 1, step))
    return {v for v in out if lo <= v <= hi}

def parse(line):
    line = line.strip()
    if not line or line.startswith("#") or re.match(r"^[A-Za-z_]\w*\s*=", line):
        return None
    parts = line.split()
    if parts[0].startswith("@"):
        spec = MACROS.get(parts[0].lower())
        if not spec:
            return None
        fields, rest = spec.split(), parts[1:]
    else:
        fields, rest = parts[:5], parts[5:]
    if len(fields) < 5 or not rest:
        return None
    try:
        mi  = expand(fields[0], 0, 59)
        h   = expand(fields[1], 0, 23)
        dom = expand(fields[2], 1, 31)
        mo  = expand(fields[3], 1, 12, MONTHS)
        dw  = {d % 7 for d in expand(fields[4], 0, 7, DAYS)}
    except (ValueError, KeyError):
        return None
    return mi, h, dom, mo, dw, fields[2].startswith("*"), fields[4].startswith("*")

def next_run(spec):
    mi, h, dom, mo, dw, dom_star, dow_star = spec
    for off in range(400):
        day = (now + datetime.timedelta(days=off)).date()
        if day.month not in mo:
            continue
        a = day.day in dom
        b = ((day.weekday() + 1) % 7) in dw
        # Vixie-Cron: ist eines der Felder '*', gilt UND, sonst ODER
        if not ((a and b) if (dom_star or dow_star) else (a or b)):
            continue
        for hh in sorted(h):
            for mm in sorted(mi):
                c = datetime.datetime.combine(day, datetime.time(hh, mm))
                if c > now:
                    return c
    return None

def bit_match(l, pid, name):
    """Gehört diese Cron-Zeile zum BackInTime-Profil (ID/Name)?"""
    if not re.search(r"backintime", l, re.I):
        return False
    # --profile bzw. --profile-id, gefolgt von ID oder Name (ggf. in Anführungszeichen)
    m = re.search(r"--profile(?:-id)?\s+(?:\"([^\"]+)\"|'([^']+)'|(\S+))", l)
    if m:
        val = next(g for g in m.groups() if g)
        return val == pid or val == name
    return pid == "1"   # ohne Profil-Angabe = Hauptprofil

# Cron-Quellen einsammeln
lines = []
for f in glob.glob("/etc/cron.d/*") + ["/etc/crontab", cachefile]:
    try:
        with open(f) as fp:
            lines.extend(fp.read().splitlines())
    except Exception:
        pass

# Systemd-Timer (nur die erste Spalte NEXT auswerten, nicht LAST)
timer_lines = []
try:
    out = subprocess.check_output(["systemctl", "list-timers", "--all", "--no-pager"],
                                  text=True, stderr=subprocess.DEVNULL)
    timer_lines = out.splitlines()
except Exception:
    pass

for pat in patterns:
    runs = []
    if pat.startswith("bit:"):
        _, pid, name = pat.split(":", 2)
        match = lambda l: bit_match(l, pid, name)
        use_timers = False
    else:
        match = lambda l, p=pat: re.search(p, l, re.I)
        use_timers = True

    if use_timers:
        for tl in timer_lines:
            if re.search(pat, tl, re.I):
                m = re.match(r"^\s*\w{3}\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})", tl)
                if m:
                    runs.append(datetime.datetime.strptime(m.group(1), "%Y-%m-%d %H:%M"))
    for l in lines:
        if not match(l):
            continue
        spec = parse(l)
        if spec:
            r = next_run(spec)
            if r:
                runs.append(r)
    runs = [r for r in runs if r > now]
    print(min(runs).strftime("%Y-%m-%d_%H-%M-00") if runs else "Nicht geplant / kein Zugriff")
PY
)

NONE="Nicht geplant / kein Zugriff"
# Root-Crontab nicht lesbar (sudo braucht Passwort) -> echte Ursache anzeigen
if (( ! ROOT_OK )); then
    NONE="kein sudo-Zugriff"
    for k in "${!NEXT[@]}"; do
        [ "${NEXT[k]}" = "Nicht geplant / kein Zugriff" ] && NEXT[k]="$NONE"
    done
fi
NEXT_TS="${NEXT[0]:-$NONE}"

# 5b. Voraussichtliche Bereinigung beim nächsten Lauf ---------------------------
# Timeshift: je Tag (hourly/daily/...) bleiben höchstens count_* Snapshots übrig.
# BackInTime: Simulation von smart_remove (+ "älter als N Tage") mit einem neuen Snapshot.
# Es werden nur die Anzahl und der Zeitpunkt (= nächster Lauf) geschätzt.
PY_DEL_ARGS=("$TS_DIR" "$TS_CONF" "${NEXT[0]:-}" "$NPROF")
for ((i=0; i<NPROF; i++)); do
    PY_DEL_ARGS+=("${BIT_DIR[i]}" "${NEXT[i+1]:-}" "${BIT_KEEP_ALL[i]}" "${BIT_KEEP_DAY[i]}" \
                  "${BIT_KEEP_WEEK[i]}" "${BIT_KEEP_MONTH[i]}" "${BIT_MAX_AGE_DAYS[i]}")
done
mapfile -t DEL < <(python3 - "${PY_DEL_ARGS[@]}" <<'PYDEL' 2>/dev/null
import sys, os, re, json, subprocess, calendar
from datetime import datetime, timedelta, date

args = sys.argv[1:]
ts_dir, ts_conf, ts_next, nprof = args[0], args[1], args[2], int(args[3])
rest = args[4:]

def parse_next(v):
    m = re.match(r"(\d{4})-(\d{2})-(\d{2})_(\d{2})-(\d{2})", v or "")
    return datetime(*map(int, m.groups())) if m else None

def add_months(d, n):
    y, m = divmod(d.year * 12 + d.month - 1 + n, 12)
    return date(y, m + 1, min(d.day, 28))

# ---- Timeshift ---------------------------------------------------------------
def timeshift_excess():
    T = parse_next(ts_next)
    if not T or not os.path.isdir(ts_dir):
        return "?"
    try:
        with open(ts_conf) as fp:
            conf = json.load(fp)
    except PermissionError:
        conf = json.loads(subprocess.check_output(
            ["sudo", "-n", "cat", ts_conf], text=True, stderr=subprocess.DEVNULL))
    # Timeshift legt einen Snapshot eines Tags an, wenn der letzte mit diesem Tag
    # mindestens eine Periode alt ist (gleitendes Fenster, keine Kalenderperiode).
    y, mo = divmod(T.year * 12 + T.month - 2, 12)
    last_month = T.replace(year=y, month=mo + 1,
                           day=min(T.day, calendar.monthrange(y, mo + 1)[1]))
    starts = {
        "hourly":  T - timedelta(hours=1),
        "daily":   T - timedelta(days=1),
        "weekly":  T - timedelta(weeks=1),
        "monthly": last_month,
    }
    slack = timedelta(minutes=2)   # Snapshots entstehen ein paar Sekunden nach dem Cron-Start
    snaps = []
    for name in os.listdir(ts_dir):
        if not re.match(r"\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}$", name):
            continue
        try:
            with open(os.path.join(ts_dir, name, "info.json")) as fp:
                info = json.load(fp)
            created = datetime.fromtimestamp(int(info["created"]))
            tags = re.findall(r"boot|hourly|daily|weekly|monthly", info.get("tags", ""))
        except Exception:
            continue
        snaps.append((created, tags))
    total = 0
    for tag in ("boot", "hourly", "daily", "weekly", "monthly"):
        if str(conf.get("schedule_" + tag, "false")).lower() != "true":
            continue
        limit = int(conf.get("count_" + tag, 0))
        mine = [c for c, t in snaps if tag in t]
        due = 0
        if tag != "boot":          # Boot-Snapshots entstehen nur beim Start
            due = 0 if any(c > starts[tag] + slack for c in mine) else 1
        total += max(0, len(mine) + due - limit)
    return total

# ---- BackInTime ----------------------------------------------------------------
def bit_excess(bdir, nxt, keep_all, k_day, k_week, k_month, max_age):
    T = parse_next(nxt)
    if not T or not os.path.isdir(bdir):
        return "?"
    snaps = []
    for name in os.listdir(bdir):
        m = re.match(r"(\d{8})-(\d{6})(-\d+)?$", name)
        if not m or os.path.exists(os.path.join(bdir, name, "failed")):
            continue
        try:
            snaps.append(datetime.strptime(m.group(1) + m.group(2), "%Y%m%d%H%M%S"))
        except ValueError:
            continue
    snaps.sort()
    deleted = 0
    # 1. Löschen nach Alter
    if max_age > 0:
        cutoff = T - timedelta(days=max_age)
        keep_age = [s for s in snaps if s >= cutoff]
        deleted += len(snaps) - len(keep_age)
        snaps = keep_age
    # 2. smart_remove mit dem neuen Snapshot (T); je Zeitraum bleibt der älteste
    snaps = snaps + [T]
    today = T.date()
    a0 = today - timedelta(days=max(keep_all, 1) - 1)    # ab hier: alles behalten
    b0 = a0 - timedelta(days=k_day)                      # [b0, a0): einer pro Tag
    c0 = b0 - timedelta(weeks=k_week)                    # [c0, b0): einer pro Woche
    d0 = add_months(c0, -k_month)                        # [d0, c0): einer pro Monat
    seen, kept = set(), 0
    for s in snaps:
        d = s.date()
        if d >= a0:
            kept += 1
            continue
        if d >= b0:   key = ("d", d)
        elif d >= c0: key = ("w",) + tuple(d.isocalendar()[:2])
        elif d >= d0: key = ("m", d.year, d.month)
        else:         key = ("y", d.year)               # ältere: einer pro Jahr
        if key not in seen:
            seen.add(key)
            kept += 1
    deleted += len(snaps) - kept
    return deleted

try:
    print(timeshift_excess())
except Exception:
    print("?")
for i in range(nprof):
    a = rest[i * 7:(i + 1) * 7]
    try:
        print(bit_excess(a[0], a[1], int(a[2]), int(a[3]), int(a[4]), int(a[5]), int(a[6])))
    except Exception:
        print("?")
PYDEL
)

# Text für "Nächste Bereinigung": $1 = nächster Termin, $2 = Anzahl oder ?
fmt_clean() {
    if [[ "$2" =~ ^[0-9]+$ ]]; then
        if (( $2 > 0 )); then printf '(%d löschen) %s' "$2" "$1"
        else                  printf 'nichts zu löschen'; fi
    else
        printf '%s' "$1"      # Berechnung nicht möglich -> nur nächster Lauf
    fi
}

# 6. Status setzen -------------------------------------------------------------
join_names() {   # $1=Array-Name (BIT_BACKUP|BIT_CLEAN) -> "A, B"
    local -n arr="$1"; local out="" i
    for ((i=0; i<NPROF; i++)); do
        (( arr[i] )) && out+="${out:+, }${BIT_LABEL[i]}"
    done
    printf '%s' "$out"
}
BIT_BACKUP_NAMES=$(join_names BIT_BACKUP)
BIT_CLEAN_NAMES=$(join_names BIT_CLEAN)

TS_ANY=$(( TS_BACKUP || TS_CLEAN || TS_ALIVE ))
BIT_ANY=0
[ -n "$BIT_BACKUP_NAMES$BIT_CLEAN_NAMES" ] && BIT_ANY=1

if   (( TS_ANY && BIT_ANY )); then STATUS="🔴  Timeshift & BackInTime AKTIV"
elif (( TS_CLEAN ));          then STATUS="🟡  Timeshift Bereinigung..."
elif (( TS_BACKUP ));         then STATUS="🟠  Timeshift Backup läuft..."
elif (( TS_ALIVE ));          then STATUS="🟠  Timeshift aktiv..."
elif [ -n "$BIT_CLEAN_NAMES" ];  then STATUS="🟡  BackInTime Bereinigung: $BIT_CLEAN_NAMES"
elif [ -n "$BIT_BACKUP_NAMES" ]; then STATUS="🟠  BackInTime Backup: $BIT_BACKUP_NAMES"
else                               STATUS="🟢  Backups bereit (inaktiv)"
fi

# 6b. Wann läuft das nächste Backup? (frühester Termin aller Jobs) --------------
NOW_EPOCH=$(date +%s)
SOON_EPOCH=0; SOON_NAME=""; SOON_COLOR="$COLOR_NEXT"
for ((k=0; k<=NPROF; k++)); do
    v="${NEXT[k]:-}"
    if [[ "$v" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})_([0-9]{2})-([0-9]{2}) ]]; then
        e=$(date -d "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} ${BASH_REMATCH[4]}:${BASH_REMATCH[5]}" +%s 2>/dev/null) || continue
        if (( e > NOW_EPOCH )) && { (( SOON_EPOCH == 0 )) || (( e < SOON_EPOCH )); }; then
            SOON_EPOCH=$e
            if (( k == 0 )); then SOON_NAME="Timeshift"; else SOON_NAME="BiT ${BIT_LABEL[k-1]}"; fi
        fi
    fi
done
if (( SOON_EPOCH > 0 )); then
    DIFF=$(( SOON_EPOCH - NOW_EPOCH ))
    MIN=$(( (DIFF + 59) / 60 ))     # aufgerundete Minuten nur für die Farbwahl
    if   (( MIN > 10 )); then SOON_COLOR="$COLOR_SOON_OK"
    elif (( MIN > 2 ));  then SOON_COLOR="$COLOR_SOON_WARN"
    else                      SOON_COLOR="$COLOR_SOON_NOW"
    fi
    IN_TXT=$(printf '%02d:%02d:%02d' $(( DIFF / 3600 )) $(( DIFF % 3600 / 60 )) $(( DIFF % 60 )))   # hh:mm:ss
    SOON_LINE_R="$IN_TXT ($SOON_NAME)"
else
    SOON_LINE_R="${NONE}"
fi

# 7. Ausgabe -------------------------------------------------------------------
printf "<span font_family='monospace'>%s</span>\n" "$(esc "$STATUS")"
printf '%s\n' "$SEP"
line_lr "$SOON_COLOR" "Nächstes Backup in:" "$SOON_LINE_R"
printf '%s\n' "$SEP"
line_lr "$COLOR_LAST" "Letztes  Timeshift:" "$LAST_TS"
line_lr "$COLOR_NEXT" "Nächstes Timeshift:" "$NEXT_TS"
line_lr "$COLOR_CLEAN" "Nächste Bereinigung:"  "$(fmt_clean "$NEXT_TS" "${DEL[0]:-?}")"
line_lr "$COLOR_DUR"  "Dauer    Timeshift:" "$DUR_TS"
for ((i=0; i<NPROF; i++)); do
    printf '%s\n' "$SEP"
    n="${NEXT[i+1]:-$NONE}"
    line_lr "$COLOR_LAST" "Letztes  BiT ${BIT_LABEL[i]}:" "${LAST_BIT[i]}"
    line_lr "$COLOR_NEXT" "Nächstes BiT ${BIT_LABEL[i]}:" "$n"
    line_lr "$COLOR_CLEAN" "Nächste Bereinigung:"  "$(fmt_clean "$n" "${DEL[i+1]:-?}")"
    line_lr "$COLOR_DUR"  "Dauer    BiT ${BIT_LABEL[i]}:" "${DUR_BIT[i]}"
done
