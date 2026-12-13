#!/bin/bash
# The SSH access of the deployment to another server (the annex web server), set up from a password typed ONCE in the
# wizard, so that nobody has to make, copy or name a key:
#   scripts/remote/ssh-setup.sh <host> <account>    the password in secrets/.ssh-password (0600), removed here, always
# 1. the key of the deployment, made once on this server: secrets/ssh/b2s_deploy_ed25519 (0600, no passphrase);
# 2. with the password (given to ssh by SSH_ASKPASS from its file: never in an argument nor in the environment), the
#    public key added to ~/.ssh/authorized_keys of the account;
# 3. when the account needs a password for sudo: /etc/sudoers.d/b2s-deploy (this account, NOPASSWD), checked by visudo
#    before it is put in place (the password reaches sudo -S on standard input).
# Then every connection (checks, deployment, updates, uninstall) goes with the key alone (BatchMode). Without a password
# file, only checks that the key already opens the account. Prints one line: « ok <what> » or « error <reason> ».
set -uo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

HOST="${1:-}" USER_NAME="${2:-}"
PASSWORD_FILE="$PWD/secrets/.ssh-password"
ASKPASS=""
cleanup() { rm -f "$PASSWORD_FILE"; [ -z "$ASKPASS" ] || rm -f "$ASKPASS"; }
trap cleanup EXIT
error() { echo "error $1"; exit 1; }

[[ "$HOST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]] || error "Nom ou adresse du serveur invalide"
[[ "$USER_NAME" =~ ^[a-z_][a-z0-9_.-]{0,31}$ ]] && [ "$USER_NAME" != root ] || error "Compte SSH invalide (root refusé)"
command -v ssh >/dev/null && command -v ssh-keygen >/dev/null || error "Client SSH absent sur ce serveur (dnf install openssh-clients)"

KEY="$(b2s_ssh_key)"
if [ ! -f "$KEY" ]; then
  install -d -m 700 "$(dirname "$KEY")"
  ssh-keygen -q -t ed25519 -N '' -C "b2s-deploy@$(hostname -s 2>/dev/null || echo borntoshare)" -f "$KEY" >/dev/null || error "Clé SSH : création impossible ($KEY)"
fi
PUB="$(cat "$KEY.pub" 2>/dev/null)"
[[ "$PUB" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+ && "$PUB" != *"'"* ]] || error "Clé publique illisible ($KEY.pub)"
mapfile -t OPTIONS < <(b2s_ssh_options)

if [ ! -s "$PASSWORD_FILE" ]; then
  ssh "${OPTIONS[@]}" "$USER_NAME@$HOST" true 2>/dev/null || error "La clé de BornToShare n'ouvre pas encore $USER_NAME@$HOST : donner son mot de passe une fois"
  echo "ok clé déjà installée"
  exit 0
fi

# The password, for ssh: a program that prints its file (SSH_ASKPASS_REQUIRE=force, OpenSSH 8.4 or later)
ASKPASS="$(mktemp "$PWD/secrets/.askpass.XXXXXX")"
printf '#!/bin/sh\nexec cat %q\n' "$PASSWORD_FILE" > "$ASKPASS"
chmod 0700 "$ASKPASS"

# On the server: the public key, then sudo when it asks for a password. Sent encoded (any login shell runs it), its
# two inputs on standard input: the public key, then the password (for sudo -S only, never written there)
REMOTE='set -u
IFS= read -r pub; IFS= read -r pw
umask 077
mkdir -p "$HOME/.ssh" && touch "$HOME/.ssh/authorized_keys" && chmod 700 "$HOME/.ssh" && chmod 600 "$HOME/.ssh/authorized_keys" || { echo "R_KEY=failed"; exit 0; }
grep -qxF "$pub" "$HOME/.ssh/authorized_keys" || printf "%s\n" "$pub" >> "$HOME/.ssh/authorized_keys"
command -v restorecon >/dev/null 2>&1 && restorecon -R "$HOME/.ssh" 2>/dev/null
echo "R_KEY=installed"
if sudo -n true 2>/dev/null; then echo "R_SUDO=already"; exit 0; fi
me=$(id -un)
printf "%s\n" "$pw" | sudo -S -p "" sh -c '"'"'f=/etc/sudoers.d/b2s-deploy; printf "%s ALL=(ALL) NOPASSWD: ALL\n" "$1" > "$f.tmp" && chmod 0440 "$f.tmp" && visudo -cqf "$f.tmp" && mv -f "$f.tmp" "$f" || { rm -f "$f.tmp"; exit 1; }'"'"' _ "$me" 2>/dev/null && echo "R_SUDO=set" || echo "R_SUDO=refused"'
encoded="$(printf '%s' "$REMOTE" | base64 -w0)"

out="$( { printf '%s\n' "$PUB"; cat "$PASSWORD_FILE"; printf '\n'; } |
  SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY="${DISPLAY:-none}" ssh \
    -o PreferredAuthentications=keyboard-interactive,password -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 \
    -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "$USER_NAME@$HOST" "bash -c \"\$(echo $encoded | base64 -d)\"" 2>&1)"
grep -q '^R_KEY=installed' <<<"$out" || error "Connexion à $USER_NAME@$HOST refusée : $(grep -v '^R_' <<<"$out" | tail -1 | cut -c1-160)"
ssh "${OPTIONS[@]}" "$USER_NAME@$HOST" true 2>/dev/null || error "Clé déposée sur $HOST mais refusée ensuite (droits de ~/.ssh, ou AuthorizedKeysFile du serveur SSH)"
case "$(grep -m1 '^R_SUDO=' <<<"$out" | cut -d= -f2)" in
  already) echo "ok clé installée" ;;
  set) echo "ok clé installée, sudo sans mot de passe (/etc/sudoers.d/b2s-deploy)" ;;
  *) error "Clé installée, mais sudo refusé à $USER_NAME sur $HOST (le compte doit pouvoir utiliser sudo)" ;;
esac
