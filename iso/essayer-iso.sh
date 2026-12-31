#!/usr/bin/env bash
# Essai complet de l'ISO dans une machine virtuelle neuve :
#   1. menus de démarrage BIOS et UEFI ; 2. installation de Debian depuis l'ISO, adresse IP fixe ;
#   3. assistant du premier démarrage affiché ; 4. panneau web ; 5. vrai serveur 7 Days to Die téléchargé et démarré ;
#   6. redémarrage de la machine.
#   sudo bash iso/essayer-iso.sh dist/mcie-7d2d-manager-X.Y.Z-debian13-amd64.iso [dossier-des-resultats]
# Outils : qemu-system-x86 qemu-utils ovmf sshpass socat xorriso cpio imagemagick curl python3. Il faut /dev/kvm et Internet.
# AVEC_JEU=0 : sans télécharger le jeu.
set -euo pipefail
ISO="$(realpath "$1")"; R="${2:-essai}"; mkdir -p "$R"; R="$(realpath "$R")"; ICI="$(cd "$(dirname "$0")" && pwd)"; AVEC_JEU="${AVEC_JEU:-1}"
T="$(mktemp -d "${TMPDIR:-/var/tmp}/essai.XXXX")"; P=()
fin() { for p in "${P[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$T"; }; trap fin EXIT
dit() { printf '\n==> %s (%s)\n' "$*" "$(date +%T)"; }
photo() { printf 'screendump %s/v.ppm\n' "$T" | socat - "UNIX-CONNECT:$T/mon" >/dev/null 2>&1 || true; sleep 2; convert "$T/v.ppm" "$R/$1.png" 2>/dev/null || return 0
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "IMAGE $1 $(convert "$T/v.ppm" -resize 640x -quality 45 jpg:- | base64 -w0)"; fi; }
rate() { trap - ERR; echo "::error::$*"; photo echec; echo "--- console"; tail -c 5000 "$R/console.log" 2>/dev/null | tr -d '\000' | tail -30 || true; echo "--- installateur"; tail -n 50 "$R/installateur.log" 2>/dev/null || true; exit 1; }
trap 'rate "commande en échec, ligne $LINENO"' ERR
MDP="E$(openssl rand -hex 8)"; [ -z "${GITHUB_ACTIONS:-}" ] || echo "::add-mask::$MDP"
RAM=$(awk '/MemTotal/{m=int($2/1024)-3000; if(m>12288)m=12288; print m}' /proc/meminfo); echo "Machine virtuelle : $(nproc) cœurs, $RAM Mo"
VM=(qemu-system-x86_64 -enable-kvm -cpu host -smp "$(nproc)" -m "$RAM" -display none -vga std -monitor "unix:$T/mon,server,nowait" -device virtio-rng-pci)

dit "1. Menus de démarrage"
"${VM[@]}" -cdrom "$ISO" -net none & Q=$!; P+=($Q); sleep 12; photo menu-bios; kill $Q; wait $Q 2>/dev/null || true
cp /usr/share/OVMF/OVMF_VARS_4M.fd "$T/vars.fd"
"${VM[@]}" -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive if=pflash,format=raw,file="$T/vars.fd" -cdrom "$ISO" -net none & Q=$!; P+=($Q); sleep 20; photo menu-uefi; kill $Q; wait $Q 2>/dev/null || true

dit "2. Installation de Debian depuis l'ISO"
xorriso -osirrox on -indev "$ISO" -extract /install.amd/vmlinuz "$T/vmlinuz" -extract /install.amd/initrd.gz "$T/initrd.gz" >/dev/null 2>&1
chmod u+w "$T/initrd.gz"; mkdir "$T/a"; cp "$ICI/preseed.cfg" "$T/a/preseed.cfg"
# Seules les réponses données à la main sont ajoutées : adresse, mots de passe, disque
cat >> "$T/a/preseed.cfg" <<C

d-i netcfg/get_ipaddress string 10.0.2.15
d-i netcfg/get_netmask string 255.255.255.0
d-i netcfg/get_gateway string 10.0.2.2
d-i netcfg/get_nameservers string 10.0.2.3
d-i netcfg/confirm_static boolean true
d-i passwd/root-login boolean false
d-i passwd/user-fullname string Essai
d-i passwd/username string essai
d-i passwd/user-password password $MDP
d-i passwd/user-password-again password $MDP
d-i partman-auto/disk string /dev/vda
d-i partman-partitioning/confirm_write_new_label boolean true
d-i partman/choose_partition select finish
d-i partman/confirm boolean true
d-i partman/confirm_nooverwrite boolean true
d-i grub-installer/bootdev string /dev/vda
d-i debian-installer/exit/poweroff boolean true
C
(cd "$T/a" && echo preseed.cfg | cpio -H newc -o --quiet | gzip -9) >> "$T/initrd.gz"
qemu-img create -q -f qcow2 "$T/disque.qcow2" 70G
: > "$R/installateur.log"; socat -u UDP-RECV:5514,reuseaddr OPEN:"$R/installateur.log",creat,append & P+=($!)
DISQUE=(-drive "file=$T/disque.qcow2,if=virtio,cache=unsafe,discard=unmap")
"${VM[@]}" "${DISQUE[@]}" -cdrom "$ISO" -kernel "$T/vmlinuz" -initrd "$T/initrd.gz" -append "DEBIAN_FRONTEND=noninteractive log_host=10.0.2.2 log_port=5514 console=ttyS0,115200 --- quiet" \
  -nic user,model=virtio-net-pci -serial "file:$R/console.log" -no-reboot & Q=$!; P+=($Q)
F=$((SECONDS+2400)); while kill -0 $Q 2>/dev/null; do [ $SECONDS -lt $F ] || rate "l'installation de Debian n'est pas finie au bout de 40 minutes"; sleep 5; done
[ "$(du -m "$T/disque.qcow2" | cut -f1)" -gt 700 ] || rate "le disque est resté presque vide : l'installateur s'est arrêté"
grep -q mcie "$R/installateur.log" || echo "(les écrans MCIE ne sont pas cités dans le journal)"

dit "3. Premier démarrage"
demarrer() { "${VM[@]}" "${DISQUE[@]}" -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:8090-:8090 -serial "file:$R/console.log" & Q=$!; P+=($Q); }
vm() { sshpass -p "$MDP" ssh -q -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=8 essai@127.0.0.1 "$@"; }
racine() { vm "echo '$MDP' | sudo -S -p '' $*"; }
attendre_vm() { local f=$((SECONDS+300)); until vm true 2>/dev/null; do [ $SECONDS -lt $f ] || rate "la machine installée ne répond pas (réseau ou SSH)"; sleep 4; done; }
demarrer; attendre_vm; sleep 10; photo assistant
[ "$(vm systemctl is-active mcie-firstboot.service || true)" = activating ] || rate "l'assistant du premier démarrage n'est pas affiché"
vm "ip -4 addr show | grep -q 'inet 10.0.2.15/24'" || rate "l'adresse IP fixe n'est pas appliquée"
vm "grep -q 'XKBLAYOUT=\"\\?fr' /etc/default/keyboard" || rate "le clavier n'est pas en français"
echo "adresse fixe, clavier et assistant : bons ; choix de l'installation :"; racine "cat /etc/mcie-7d2d/install.conf"

dit "4. Panneau web (même commande que l'assistant)"
OPT=(--players 8 --world Navezgane --crossplay --password-stdin --yes); [ "$AVEC_JEU" != 1 ] || OPT+=(--with-game --start)
vm "printf '%s\n%s\n' '$MDP' '$MDP' | sudo -S -p '' /opt/mcie-7d2d-installer/install.sh ${OPT[*]}" > "$R/install.log" 2>&1 || { tail -40 "$R/install.log"; rate "install.sh a échoué"; }
tail -22 "$R/install.log" | tr -d '\r'
api() { curl -fsS --max-time 60 -u "admin:$MDP" -H 'X-MCIE-Panel: 1' "$@"; }
[ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8090/)" = 401 ] || rate "le panneau ne demande pas de mot de passe"
api http://127.0.0.1:8090/api/status > "$R/status.json" || rate "le panneau ne répond pas"
python3 - "$R/status.json" <<'Y'
import json,sys; s=json.load(open(sys.argv[1])); print('panneau', s['version'], '| serveur :', s['state'], '| jeu installé :', s['installed'])
Y
if [ "$AVEC_JEU" = 1 ]; then
  dit "5. Serveur 7 Days to Die"
  journal_jeu() { echo "--- configuration"; racine "grep -vE 'Password' /home/sdtd/serverconfig.xml" | grep '<property' | sed -E 's/<!--.*//' | grep property | tr -s ' \t' ' ' || true
    echo "--- service"; racine "journalctl -u 7dtd-server --no-pager -o cat" | tail -25 || true
    echo "--- journal du jeu"; racine "cat /home/sdtd/logs/output_log.txt.1 /home/sdtd/logs/output_log.txt" 2>/dev/null | grep -aE '^[0-9]{4}-|Exception|rror|FAIL' | grep -avE 'Block loaded|Loading (config|XML)' | cut -c1-220 > "$R/jeu.txt" || true; head -90 "$R/jeu.txt"; echo ...; tail -90 "$R/jeu.txt"; }
  F=$((SECONDS+1500)); until racine "grep -qE 'StartGame done|GameServer.Init successful' /home/sdtd/logs/output_log.txt" 2>/dev/null; do
    E="$(vm systemctl is-active 7dtd-server || true)"
    if [ -z "${SANS_EPIC:-}" ] && racine "grep -qa 'Failed initializing cross platform user' /home/sdtd/logs/output_log.txt" 2>/dev/null; then
      SANS_EPIC=1; echo "Epic refuse ce serveur ; ce que dit le panneau :"
      api http://127.0.0.1:8090/api/status | python3 -c "import json,sys; e=json.load(sys.stdin)['startError']; print('  ', e['why']); sys.exit(not e['epic'])" || rate "le panneau n'explique pas le refus d'Epic"
      sleep 40; [ "$(vm "systemctl show -p NRestarts --value 7dtd-server")" -ge 1 ] || rate "le serveur ne se relance pas tout seul"; echo "relance automatique : oui"
      echo "bouton Démarrer sans Epic :"; api -H 'Content-Type: application/json' --max-time 240 -d '{"enabled":false}' http://127.0.0.1:8090/api/epic; echo; sleep 5; continue
    fi
    case "$E" in active|activating|deactivating) ;; *) journal_jeu; rate "le serveur de jeu s'est arrêté tout seul (état : $E)";; esac
    [ $SECONDS -lt $F ] || { journal_jeu; rate "le serveur de jeu n'est pas prêt au bout de 25 minutes"; }; sleep 5; done
  sleep 60; [ "$(vm systemctl is-active 7dtd-server || true)" = active ] || { journal_jeu; rate "le serveur de jeu s'arrête juste après avoir démarré"; }
  echo "serveur prêt : $(racine "grep -m1 -oE 'Version: .*' /home/sdtd/logs/output_log.txt" || true)"
  api http://127.0.0.1:8090/api/mods > "$R/mods.json"
  python3 - "$R/mods.json" <<'Y' || rate "un dossier livré avec le jeu est encore compté comme un mod ajouté"
import json,sys
m=json.load(open(sys.argv[1]))['mods']; print('dossiers Mods :', ', '.join(f"{x['folder']} ({'jeu' if x['official'] else 'AJOUTÉ'})" for x in m)); sys.exit(any(not x['official'] for x in m))
Y
  api -H 'Content-Type: application/json' -d '{"command":"version"}' http://127.0.0.1:8090/api/console | head -c 600; echo
  vm "ss -Hlnu | grep -q ':26900 '" || rate "le port 26900/UDP n'est pas ouvert"
  racine "grep -nE 'ERR |Exception|S_API FAIL' /home/sdtd/logs/output_log.txt | head -15" > "$R/erreurs-jeu.txt" || true; echo "lignes d'erreur dans le journal du jeu :"; cat "$R/erreurs-jeu.txt"
  dit "Arrêt puis démarrage depuis le panneau"
  api -H 'Content-Type: application/json' --max-time 240 -d '{"action":"stop"}' http://127.0.0.1:8090/api/server; echo
  api -H 'Content-Type: application/json' -d '{"action":"start"}' http://127.0.0.1:8090/api/server; echo; sleep 20
  [ "$(vm systemctl is-active 7dtd-server || true)" = active ] || rate "le bouton Démarrer ne démarre pas le serveur"
fi

dit "6. Redémarrage de la machine"
racine "touch /etc/mcie-7d2d/firstboot.done"; racine "systemctl reboot" || true; sleep 30; attendre_vm
F=$((SECONDS+120)); until api http://127.0.0.1:8090/api/status >/dev/null 2>&1; do [ $SECONDS -lt $F ] || rate "le panneau ne revient pas après un redémarrage"; sleep 4; done
[ "$AVEC_JEU" != 1 ] || { sleep 15; [ "$(vm systemctl is-active 7dtd-server || true)" = active ] || rate "le serveur ne redémarre pas avec la machine"; }
photo redemarre
dit "ESSAI RÉUSSI : $(basename "$ISO")"
