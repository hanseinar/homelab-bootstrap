#!/bin/bash
# vedlikehold-oppsett: setter opp automatisk selvvedlikehold paa en Debian- eller Ubuntu-maskin.
# Virker paa Debian 12 (bookworm) og 13 (trixie), og Ubuntu 24.04 (noble). Idempotent: kan kjoeres om igjen uten skade.
#
# Gjoer:
#   - reparerer en eventuell avbrutt dpkg-tilstand (dpkg --configure -a)
#   - installerer git (trengs for homelab-workflowen: git pull) og unattended-upgrades
#   - fjerner gamle kjerner og ubrukte avhengigheter automatisk
#   - begrenser systemd-journalen til en fast stoerrelse
#   - kjoerer en opprydding (autoremove/autoclean) med en gang
#
# Bruk: sudo vedlikehold-oppsett.sh
#   Innstillinger kan overstyres med miljoevariabler, se KONFIG under.
#   Eksempel paa en liten maskin uten auto-reboot:
#     sudo JOURNAL_MAKS=20M AUTO_REBOOT=false vedlikehold-oppsett.sh
#
# Maa kjoeres som root (med mindre VEDLIKEHOLD_TORR=1).
# Testvariabler:
#   VEDLIKEHOLD_ROT   skriv konfig under denne roten i stedet for / (f.eks. /tmp/test)
#   VEDLIKEHOLD_TORR  1 = toerrkjoering: ingen skriving, ingen apt, bare vis hva som ville skjedd
# Avslutter med 0 naar alt gikk bra, ellers 1.

set -u
set -o pipefail

# --- KONFIG (kan overstyres med miljoevariabler per maskin) ---
AUTO_REBOOT="${AUTO_REBOOT:-false}"   # true = maskinen rebooter selv etter oppdatering som krever det
REBOOT_TID="${REBOOT_TID:-04:30}"     # klokkeslett for auto-reboot (brukes bare naar AUTO_REBOOT=true)
AUTO_UPDATES="${AUTO_UPDATES:-false}" # true = ta ogsaa -updates (punktutgaver), ikke bare -security
JOURNAL_MAKS="${JOURNAL_MAKS:-100M}"  # maks diskbruk for systemd-journalen (f.eks. 20M paa smaa maskiner)

ROT="${VEDLIKEHOLD_ROT:-}"
TORR="${VEDLIKEHOLD_TORR:-0}"

logg() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
feil() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] FEIL: $*" >&2; }

feilet=0

# --- Sjekk: root (hoppes over ved toerrkjoering) ---
if [ "$TORR" != "1" ] && [ "$(id -u)" -ne 0 ]; then
    feil "Maa kjoeres som root. Proev: sudo $0"
    exit 1
fi

# --- Sjekk: er dette Debian eller Ubuntu, og hvilken utgave? ---
OSREL="${ROT}/etc/os-release"
if [ ! -r "$OSREL" ]; then
    feil "Finner ikke $OSREL. Er dette Debian eller Ubuntu?"
    exit 1
fi
# shellcheck disable=SC1090
. "$OSREL"
case "${ID:-}" in
    debian) DISTRO="Debian"; PAKKER=(git unattended-upgrades apt-listchanges) ;;
    ubuntu) DISTRO="Ubuntu"; PAKKER=(git unattended-upgrades) ;;
    *)
        feil "Dette scriptet er for Debian og Ubuntu (fant ID=${ID:-ukjent})."
        exit 1
        ;;
esac
KODENAVN="${VERSION_CODENAME:-ukjent}"
logg "$DISTRO $KODENAVN (${VERSION_ID:-?}) oppdaget."

# --- Idempotent filskriving: skriv bare naar innholdet faktisk endres ---
skriv_fil() {
    local sti="$1" innhold="$2" full
    full="${ROT}${sti}"
    if [ "$TORR" = "1" ]; then
        logg "[torr] ville skrevet $full"
        return 0
    fi
    mkdir -p "$(dirname "$full")"
    if [ -f "$full" ] && [ "$(cat "$full")" = "$innhold" ]; then
        logg "uendret: $sti"
        return 0
    fi
    printf '%s\n' "$innhold" > "$full" || { feil "kunne ikke skrive $full"; return 1; }
    logg "skrev:   $sti"
}

# --- 1. Installer pakkene som mangler ---
install_pakker() {
    local mangler=() p
    for p in "${PAKKER[@]}"; do
        if ! dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed"; then
            mangler+=("$p")
        fi
    done
    if [ "${#mangler[@]}" -eq 0 ]; then
        logg "pakker paa plass: ${PAKKER[*]}"
        return 0
    fi
    if [ "$TORR" = "1" ] || [ -n "$ROT" ]; then
        logg "[torr] ville installert: ${mangler[*]}"
        return 0
    fi
    logg "installerer: ${mangler[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 update -qq || { feil "apt-get update feilet"; return 1; }
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y -qq "${mangler[@]}" || { feil "install feilet"; return 1; }
}

# --- Reparer en eventuell avbrutt dpkg-tilstand (vanlig etter en avbrutt oppdatering) ---
reparer_dpkg() {
    if [ "$TORR" = "1" ] || [ -n "$ROT" ]; then
        logg "[torr] hopper over dpkg --configure -a"
        return 0
    fi
    # Trygt og idempotent: gjoer ingenting hvis alt er i orden.
    if DEBIAN_FRONTEND=noninteractive dpkg --configure -a; then
        logg "dpkg-tilstand i orden"
        return 0
    fi
    feil "dpkg --configure -a klarte ikke rydde opp helt"
    return 1
}

# --- 2-4. Skriv konfigurasjonen ---
sett_opp_konfig() {
    # Slaa paa periodisk oppdatering og opprydding
    skriv_fil /etc/apt/apt.conf.d/20auto-upgrades \
'APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";' || return 1

    # Rydding + reboot-policy. Egen fil (52) som overstyrer 50unattended-upgrades der noeklene er like.
    # 50unattended-upgrades slaar paa -security som standard i begge, saa det trenger vi ikke sette her.
    local konf
    konf="Unattended-Upgrade::Remove-Unused-Kernel-Packages \"true\";
Unattended-Upgrade::Remove-New-Unused-Dependencies \"true\";
Unattended-Upgrade::Remove-Unused-Dependencies \"true\";
Unattended-Upgrade::Automatic-Reboot \"${AUTO_REBOOT}\";
Unattended-Upgrade::Automatic-Reboot-Time \"${REBOOT_TID}\";"
    if [ "$AUTO_UPDATES" = "true" ]; then
        # Legg til -updates (punktutgaver) i tillegg til -security. Appenderes til lista fra 50-fila.
        # Debian og Ubuntu bruker hver sin liste der.
        if [ "$DISTRO" = "Ubuntu" ]; then
            konf="${konf}
Unattended-Upgrade::Allowed-Origins {
    \"\${distro_id}:\${distro_codename}-updates\";
};"
        else
            konf="${konf}
Unattended-Upgrade::Origins-Pattern {
    \"origin=Debian,codename=\${distro_codename}-updates\";
};"
        fi
    fi
    skriv_fil /etc/apt/apt.conf.d/52homelab-vedlikehold "$konf" || return 1

    # Begrens systemd-journalen
    skriv_fil /etc/systemd/journald.conf.d/99-homelab.conf \
"[Journal]
SystemMaxUse=${JOURNAL_MAKS}" || return 1
}

# --- 5. Aktiver journald-endringen ---
aktiver_journald() {
    if [ "$TORR" = "1" ] || [ -n "$ROT" ]; then
        logg "[torr] hopper over restart av systemd-journald"
        return 0
    fi
    systemctl restart systemd-journald 2>/dev/null || { feil "kunne ikke restarte systemd-journald"; return 1; }
    logg "systemd-journald startet paa nytt (ny grense gjelder)"
}

# --- 6. Opprydding naa ---
rydd_na() {
    if [ "$TORR" = "1" ] || [ -n "$ROT" ]; then
        logg "[torr] hopper over apt autoremove/autoclean"
        return 0
    fi
    logg "fjerner gamle kjerner og ubrukte pakker (autoremove --purge)"
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 autoremove --purge -y -qq || { feil "autoremove feilet"; return 1; }
    apt-get -o DPkg::Lock::Timeout=300 autoclean -qq || true
}

# --- 7. Tørrtest at oppsettet er gyldig ---
test_unattended() {
    if [ "$TORR" = "1" ] || [ -n "$ROT" ]; then
        return 0
    fi
    if command -v unattended-upgrade >/dev/null 2>&1; then
        if unattended-upgrade --dry-run >/dev/null 2>&1; then
            logg "unattended-upgrade --dry-run: OK"
        else
            feil "unattended-upgrade --dry-run feilet, sjekk konfigurasjonen"
            return 1
        fi
    fi
}

# --- Kjøring ---
logg "Starter oppsett av selvvedlikehold."
logg "Innstillinger: AUTO_REBOOT=$AUTO_REBOOT REBOOT_TID=$REBOOT_TID AUTO_UPDATES=$AUTO_UPDATES JOURNAL_MAKS=$JOURNAL_MAKS"

reparer_dpkg     || feilet=1
install_pakker   || feilet=1
sett_opp_konfig  || feilet=1
aktiver_journald || feilet=1
rydd_na          || feilet=1
test_unattended  || feilet=1

if [ "$TORR" != "1" ] && [ -z "$ROT" ] && [ -f /var/run/reboot-required ]; then
    logg "MERK: maskinen trenger en reboot for aa fullfoere (ny kjerne e.l.)."
fi

if [ "$feilet" -eq 0 ]; then
    logg "Ferdig. Selvvedlikehold er satt opp."
    exit 0
else
    feil "Ferdig, men noe gikk galt over. Se linjene merket FEIL."
    exit 1
fi
