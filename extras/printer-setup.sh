#!/bin/bash
# Printing: sets up CUPS (the print system every app prints through: Ctrl+P) with drivers
# for as many printers as the official repositories have, and adds your printers, of any
# make. install.sh runs it (with --no-packages --no-test); run it again from the repo any
# time, as your normal user, for printers it didn't find then. It asks for your password
# for the system changes:
#   extras/printer-setup.sh [--paper A4|Letter] [--address IP] [--no-printers]
#                           [--no-packages] [--no-test]
# Installing needs internet, once; adding printers doesn't (printers' own networks often
# have none). install.sh installs it all, so on a fresh install just connect to the
# printer's network and run this. Otherwise: run it once where there's internet with
# --no-printers (installs and sets up only), then again on the printer's network. It
# only installs what's missing, so it never needs the internet after that.
# Everything comes from the official Arch repositories (nothing from the AUR):
#   cups                      the print system; with it, printing to most printers made in
#                             the last ten years or so needs no driver at all (driverless:
#                             IPP Everywhere, AirPrint, Mopria)
#   nss-mdns                  names like printer.local, which network printers go by
#   ipp-usb                   USB printers driverless too (IPP over USB)
#   hplip                     HP's drivers (its closed-source plugin is never installed)
#   gutenprint                drivers for many inkjets and lasers: Epson, Canon, ...
#   foomatic-db-*             the drivers manufacturers publish (mostly PostScript and PCL
#                             lasers: Brother, Kyocera, Ricoh, Xerox, Lexmark, ...)
#   system-config-printer     Print Settings (in the launcher): adding, changing, checking
#                             printers and their queues
# It turns on Avahi (finds printers on your network) and CUPS, lets them reach printers on
# your local network through OpenSnitch when it's installed, and then adds each printer it
# finds that isn't set up yet, the best way there is for it: HP's own driver for an HP
# printer it knows, else driverless if the printer can do it, else a driver made for that
# model, else a generic PostScript or PCL driver if the printer speaks either (each tried
# in turn, if the printer turns one down; finding several, it asks which). The first
# becomes the default, on A4 paper (--paper Letter for US Letter). Run it again any time,
# e.g. for a printer that was off.
# Some networks (big campus or office Wi-Fi) don't let printers be found this way: then
# give the printer's address (its IP, on its configuration report, from the printer's own
# menu) with --address; it's asked what it is, and added the same way.
set -euo pipefail

paper=A4
address=""
packages=1
printers=1
test_page=1
while [ $# -gt 0 ]; do
    case $1 in
        --paper) paper=${2:?--paper needs A4 or Letter}; shift ;;
        --address) address=${2:?--address needs an IP address}; shift ;;
        --no-packages) packages=0 ;;            # (install.sh: they're in packages.txt)
        --no-test) test_page=0 ;;               # (no question about a test page at the end)
        --no-printers) printers=0 ;;            # (install and set up only: add them later)
        -h|--help) sed -n '2,36p' "$0"; exit 0 ;;
        *) echo "unknown option: $1 (see --help)" >&2; exit 1 ;;
    esac
    shift
done

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m  ! %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31merror: %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(id -u)" -ne 0 ] || die "run as your normal user (it asks for sudo when needed)"

# ---------------------------------------------------------------- 1. packages
# (only what's missing: once it's all there, no internet is needed)
wanted=(cups nss-mdns ipp-usb hplip gutenprint foomatic-db-engine foomatic-db foomatic-db-ppds
        foomatic-db-nonfree foomatic-db-nonfree-ppds system-config-printer)
mapfile -t missing < <(pacman -T "${wanted[@]}" 2>/dev/null || true)
if [ ${#missing[@]} -gt 0 ] && [ $packages = 1 ]; then
    say "Installing the print system and printer drivers (official repositories): ${missing[*]}"
    sudo pacman -S --needed "${missing[@]}" \
        || die "couldn't install them. That needs internet (and an up-to-date system: sudo pacman -Syu): run this once on a network that has it, with --no-printers, then again on the printer's network, where no internet is needed."
fi
command -v lpadmin >/dev/null || die "CUPS isn't installed: run this once on a network with internet, without --no-packages"

# ---------------------------------------------------------------- 2. .local names
# Network printers announce themselves as NAME.local: look those up over mDNS (Avahi)
# before anything else on the hosts line, as the Arch wiki has it. (The old file is
# kept beside it.)
if ! grep -q '^hosts:.*mdns' /etc/nsswitch.conf; then
    say "Letting this machine find .local names (network printers go by them)"
    sudo cp -n /etc/nsswitch.conf /etc/nsswitch.conf.before-printing
    sudo sed -i -E '/^hosts:/ s/ (resolve|dns)( |$)/ mdns_minimal [NOTFOUND=return] \1\2/' /etc/nsswitch.conf
    grep -q '^hosts:.*mdns' /etc/nsswitch.conf \
        || warn "couldn't add mdns_minimal to the hosts line of /etc/nsswitch.conf; printers can still be found, by address"
fi

# ---------------------------------------------------------------- 3. the firewall
# OpenSnitch holds new connections until they're allowed: let the print system (CUPS,
# its backends and lpadmin, which asks a printer what it can do) and Avahi reach this
# local network, and nothing further. If it's running, it's restarted to load the rule
# (that also drops rules you gave a limited time, like "until restart"); if it's only
# installed (a fresh install), it reads the rule when it starts.
if command -v opensnitchd >/dev/null || [ -d /etc/opensnitchd ]; then
    rule=/etc/opensnitchd/rules/allow-printing.json
    if ! sudo grep -qs 'printer-setup rule 1' "$rule"; then
        say "Allowing printing through OpenSnitch, on your local network only"
        python3 - "$(date -Iseconds)" <<'RULE' | sudo tee "$rule" >/dev/null
import json, sys
checks = [
    {"type": "regexp", "operand": "process.path", "sensitive": False,
     "data": r"^(/usr/bin/(cupsd|lpadmin|avahi-daemon)|/usr/lib/cups/(backend|daemon)/[^/]+)$", "list": None},
    # private IPv4 ranges, link-local, mDNS and broadcast; IPv6 link-local, unique local, mDNS
    {"type": "regexp", "operand": "dest.ip", "sensitive": False,
     "data": r"^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.|224\.0\.0\.251$|255\.255\.255\.255$|fe80:|f[cd][0-9a-f]{2}:|ff02::fb$)",
     "list": None},
]
print(json.dumps({
    "created": sys.argv[1],
    "updated": sys.argv[1],
    "name": "allow-printing",
    "description": "printer-setup rule 1: CUPS, lpadmin and Avahi reaching printers on the local network; see extras/printer-setup.sh",
    "enabled": True,
    "precedence": True,
    "nolog": False,
    "action": "allow",
    "duration": "always",
    # (the list both ways: as OpenSnitch's own interface saves it)
    "operator": {"type": "list", "operand": "list", "sensitive": False, "data": json.dumps(checks), "list": checks},
}, indent=2))
RULE
        sudo chmod 600 "$rule"
        if systemctl is-active --quiet opensnitchd 2>/dev/null; then
            sudo systemctl restart opensnitchd
            sleep 3
        fi
    fi
fi

# ---------------------------------------------------------------- 4. services
# Avahi finds printers; CUPS starts when something prints (and right now, to add them).
# (ipp-usb starts by itself when a USB printer that can use it is plugged in.)
say "Turning on Avahi and CUPS"
sudo systemctl enable --now avahi-daemon.service cups.socket
sudo systemctl start cups.service

if [ $printers = 0 ]; then
    say "Printing is set up. Now connect to the printer's network (no internet needed there) and run this again to add it"
    echo "  (a printer that prints driverless may well be in the print dialog, Ctrl+P, already)"
    exit 0
fi

# ---------------------------------------------------------------- 5. printers
devices=$(mktemp)
trap 'rm -f "$devices"' EXIT

if [ -n "$address" ]; then
    # Ask the printer at that address what it is (over SNMP, through CUPS's own snmp
    # backend: its make, model and the languages it speaks), and offer it both ways: its
    # print port for a driver, and IPP for driverless.
    say "Asking the printer at $address what it is"
    /usr/lib/cups/backend/snmp "$address" 2>/dev/null | python3 -c '
import shlex, sys
address = sys.argv[1]
made = device_id = ""
for line in sys.stdin:
    try:
        f = shlex.split(line)
    except ValueError:
        continue
    if len(f) >= 5 and f[1].startswith(("socket://", "lpd://")):
        print(f"Device: uri = {f[1]}\n        make-and-model = {f[2]}\n        device-id = {f[4]}")
        made, device_id = made or f[2], device_id or f[4]
print(f"Device: uri = ipp://{address}/ipp/print\n        make-and-model = {made or f"Printer at {address}"}\n        device-id = {device_id}")
' "$address" >"$devices"
else
    say "Looking for printers on your network and USB (about 20 seconds)..."
    sleep 3         # (Avahi hears from the printers on the network first)
    sudo lpinfo -l -v --timeout 20 --include-schemes hp,dnssd,usb,snmp >"$devices" 2>/dev/null || true
fi

# Which to add, and how: for each printer, "name<TAB>description<TAB>candidate..." where
# each candidate is "uri<US>driver<US>how", the best first.
plan=$(python3 - "$devices" <<'PLAN'
import re, subprocess, sys

def key(text):
    """'Brother HL-L2350DW' -> 'brotherhll2350dw', to compare models."""
    return re.sub(r"[^a-z0-9]", "", text.lower().replace("hewlett-packard", "hp"))

def model_key(text):
    """The same, without the words some printers add to their model ('series', ...)."""
    return key(re.sub(r"\b(series|printer|mfp series)\b", "", text, flags=re.I))

def field(device_id, *names):
    for part in device_id.split(";"):
        name, _, value = part.partition(":")
        if name.strip().upper() in names:
            return value.strip()
    return ""

def run(*args):
    return subprocess.run(args, capture_output=True, text=True).stdout

# the devices found: "Device: uri = ..." then indented "name = value" lines
devices, current = [], None
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    line = line.rstrip("\n")
    if line.startswith("Device: uri = "):
        current = {"uri": line[len("Device: uri = "):]}
        devices.append(current)
    elif current is not None and " = " in line:
        name, _, value = line.strip().partition(" = ")
        current[name] = value
for d in devices:
    did = d.get("device-id", "")
    made = field(did, "MFG", "MANUFACTURER")
    model = field(did, "MDL", "MODEL") or d.get("make-and-model", "") or d.get("info", "")
    if made and key(made) not in key(model):
        model = made + " " + model
    d["model"] = re.sub(r"\s+", " ", model).strip()

# printers set up already (by address, or by model)
names, uris, models = set(), set(), []
for line in run("lpstat", "-v").splitlines():
    m = re.match(r"device for (\S+): (.+)$", line)
    if m:
        names.add(m[1])
        uris.add(m[2].strip())
        mm = re.search(r"printer-make-and-model='([^']*)'", run("lpoptions", "-p", m[1]))
        if mm:
            models.append(model_key(mm[1]))

def drivers(group, model):
    """The installed drivers made for this model: [(ppd, its description)], HP's first, then
    the ones the database recommends, then the rest."""
    want, found = model_key(model), {}
    for d in group:
        for args in (["--device-id", d.get("device-id", "")], ["--make-and-model", d["model"]]):
            if not args[1]:
                continue
            for line in run("lpinfo", "-m", *args).splitlines():
                ppd, _, made = line.partition(" ")
                # (driverless:... are made up on the fly for driverless printers: those get
                # "everywhere" below instead)
                if ppd and not ppd.startswith("driverless:") and want and want in key(made):
                    found.setdefault(ppd, made)
    hp = lambda p: bool(re.match(r"(HP/|drv:///hp|hplip:)", p))
    return sorted(found.items(), key=lambda pm: (not hp(pm[0]), "recommended" not in pm[1].lower(), pm[1]))

def speaks(group):
    """The printer languages it says it understands (its device ID's command set)."""
    cmds = " ".join(field(d.get("device-id", ""), "CMD", "COMMAND SET") for d in group).upper()
    return {"ps": bool(re.search(r"\b(POSTSCRIPT|PS|BR-SCRIPT|KPDL)\b", cmds)),
            "pcl": bool(re.search(r"\bPCL", cmds))}

groups = {}
for d in devices:
    if d["uri"] in uris or d["uri"].startswith("hpfax:"):      # (a fax "printer")
        continue
    k = model_key(d["model"]) or d["uri"]
    if k and any(k in m for m in models):
        continue
    groups.setdefault(k, []).append(d)

for k, group in groups.items():
    model = max((d["model"] for d in group), key=len) or "Printer"
    uris_ = [d["uri"] for d in group]
    def pick(*tests):
        for test in tests:
            for u in uris_:
                if test(u):
                    return u
        return None
    # the way in for a driver (it sends the printer's own language), and for driverless
    raw = pick(lambda u: u.startswith("hp:/"),
               lambda u: u.startswith("dnssd://") and "._pdl-datastream._tcp" in u,
               lambda u: u.startswith(("socket://", "usb://")),
               lambda u: u.startswith("lpd://") or (u.startswith("dnssd://") and "._printer._tcp" in u),
               lambda u: u.startswith(("ipp://", "ipps://")) or (u.startswith("dnssd://") and "._ipp" in u))
    ipp = pick(lambda u: u.startswith("dnssd://") and "._ipps._tcp" in u,
               lambda u: u.startswith("dnssd://") and "._ipp._tcp" in u,
               lambda u: u.startswith(("ipps://", "ipp://")))
    found = drivers(group, model)
    hp_first = [c for c in found if re.match(r"(HP/|drv:///hp|hplip:)", c[0])][:1]
    candidates = []
    if hp_first and raw:
        candidates.append((raw, hp_first[0][0], "HP's driver"))
    if ipp:
        candidates.append((ipp, "everywhere", "driverless"))
    for ppd, made in found[:2]:
        if raw and ppd not in [c[1] for c in candidates]:
            candidates.append((raw, ppd, f"a driver for it ({made})"))
    lang = speaks(group)
    if raw and lang["ps"]:
        candidates.append((raw, "drv:///sample.drv/generic.ppd", "the generic PostScript driver"))
    if raw and lang["pcl"]:
        candidates.append((raw, "drv:///sample.drv/generpcl.ppd", "the generic PCL driver"))
    if not candidates:
        print(f"{model}: no way to print to it here; add it in Print Settings", file=sys.stderr)
        continue
    name = re.sub(r"_+", "_", re.sub(r"[^A-Za-z0-9]", "_", model)).strip("_")[:100] or "Printer"
    base, n = name, 2
    while name in names:
        name, n = f"{base}_{n}", n + 1
    names.add(name)
    print("\t".join([name, model] + ["\x1f".join(c) for c in candidates]))
PLAN
)

# Several found (a big network, say) and someone to ask: which?
count=$(grep -c . <<<"$plan" || true)
declined=0
if [ "$count" -gt 1 ] && [ -t 0 ]; then
    echo "  Found $count printers:"
    i=0
    while IFS=$'\t' read -r -a fields; do
        i=$((i + 1))
        echo "    $i) ${fields[1]}"
    done <<<"$plan"
    read -rp "  Add which? (numbers like 1 3, or all, or none; Enter: all) " pick
    case ${pick,,} in
        ""|all) ;;
        none|n) plan="" declined=1 ;;
        *) plan=$(awk -v pick=" $pick " 'index(pick, " " NR " ")' <<<"$plan") ;;
    esac
fi

added=()
while IFS=$'\t' read -r -a fields; do
    [ ${#fields[@]} -ge 3 ] || continue
    name=${fields[0]} description=${fields[1]} done=0
    for candidate in "${fields[@]:2}"; do
        IFS=$'\x1f' read -r uri driver how <<<"$candidate"
        echo "  adding $description, with $how: $uri"
        if why=$(sudo lpadmin -p "$name" -D "$description" -E -v "$uri" -m "$driver" \
                -o PageSize="$paper" -o printer-error-policy=retry-job 2>&1); then
            added+=("$name") done=1
            break
        fi
        echo "    (that didn't work: ${why:-no reason given}; trying the next way)"
    done
    [ $done = 1 ] || warn "couldn't add $description; try Print Settings (system-config-printer)"
done <<<"$plan"

if [ ${#added[@]} -eq 0 ]; then
    if [ $declined = 1 ]; then
        echo "  none added (run this again any time to add one)"
    elif [ -n "$address" ]; then
        die "couldn't add the printer at $address: is it switched on, and is that its address? (Print Settings can add it too)"
    elif lpstat -v 2>/dev/null | grep -q .; then
        echo "  no new printers (the ones set up already:)"
        lpstat -v | sed 's/^/    /'
    else
        warn "no printers found. Switch yours on and check it's on the same network (or plugged in), then run this again. Some networks don't let printers be found: then run it with --address and the printer's IP (on its configuration report, from the printer's own menu), or add it in Print Settings."
    fi
    exit 0
fi

# the first one added is the default, unless there is one
if ! lpstat -d 2>/dev/null | grep -q 'system default destination:'; then
    sudo lpadmin -d "${added[0]}"
fi
say "Ready to print: it's in the print dialog (Ctrl+P) of every app"
lpstat -d -v | sed 's/^/  /'
if [ $test_page = 1 ]; then
    read -rp "  Print a test page on ${added[0]}? [y/N] " answer
    if [[ $answer =~ ^[Yy] ]]; then
        lp -d "${added[0]}" /usr/share/cups/data/testprint >/dev/null && echo "  sent"
    fi
fi
