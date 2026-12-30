# homelab-bootstrap

Offentlige oppstart-script for ferske maskiner i homelab-en, ting som
kjøres FØR maskinen har det private `homelab`-repoet. Ingen hemmeligheter her.

## vedlikehold-oppsett.sh

Setter opp automatisk selvvedlikehold på Debian (12 eller 13) og Ubuntu (24.04):
installerer git og unattended-upgrades, fjerner gamle kjerner og ubrukte
pakker, og begrenser journald-loggen. Idempotent, kan kjøres om igjen.

Kjør på en fersk maskin (last ned, se på det, kjør som root):

    curl -fsSL https://raw.githubusercontent.com/hanseinar/homelab-bootstrap/main/vedlikehold-oppsett.sh -o /tmp/vedlikehold-oppsett.sh
    sudo bash /tmp/vedlikehold-oppsett.sh

Innstillinger via miljøvariabler, se toppen av scriptet:
`AUTO_REBOOT`, `REBOOT_TID`, `AUTO_UPDATES`, `JOURNAL_MAKS`.
