#!/bin/bash
# The installation sent to the server of BornToShare and deployed there, when the wizard runs elsewhere
# (B2S_CORE_LOCATION=remote: a workstation or a pilot server). Run by scripts/after-wizard.sh in place of
# scripts/deploy.sh; its output is the one of make deploy on that server (the wizard follows its phases).
#   1. the installation directory (code, .env, the secrets the wizard wrote, the SSH key of the deployment, the offline
#      kit when there is one) to /opt/borntoshare/install there, over SSH (the account B2S_CORE_SSH_USER, its key);
#   2. in containers and hybrid, the images of this server (podman save | podman load there, for that account);
#   3. make deploy there: as root without container, as that account (rootless Podman, its services kept after its
#      logout: loginctl enable-linger) with containers;
#   4. on success, the passwords the wizard left in secrets/ are removed here: that server holds them now.
# Afterwards that server is autonomous: backups, updates (make deploy), the report, are done there. This one keeps
# only .env and the key of the deployment.
set -uo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

HOST=$(env_value B2S_CORE_HOST)
USER_NAME=$(env_value B2S_CORE_SSH_USER)
MODE=$(deploy_mode)
TARGET=/opt/borntoshare/install
[ -n "$HOST" ] && [ -n "$USER_NAME" ] || { echo "B2S_CORE_HOST et B2S_CORE_SSH_USER requis dans .env" >&2; exit 1; }
mapfile -t OPTIONS < <(b2s_ssh_options)
SSH=(ssh "${OPTIONS[@]}" "$USER_NAME@$HOST")
"${SSH[@]}" true || { echo "Connexion SSH à $USER_NAME@$HOST impossible : « Vérifier le serveur BornToShare » dans le wizard" >&2; exit 1; }

echo "Installation envoyée au serveur BornToShare $HOST ($MODE)"
# 1. The installation, without what belongs to this server or to the wizard (its token, its draft, its journals)
owner=$([ "$MODE" = native ] && echo root || echo "$USER_NAME")
tar -C "$PWD" -czf - --exclude=.git --exclude=build --exclude=dist --exclude=logs --exclude=.wizard-venv \
    --exclude=node_modules --exclude=__pycache__ --exclude='secrets/.wizard*' --exclude='secrets/.ssh-password' \
    --exclude='secrets/.after-wizard*' --exclude='secrets/.deploy*' --exclude='secrets/.*-check.*' --exclude='secrets/.resolve.*' . |
  "${SSH[@]}" "sudo -n install -d -m 0755 '$TARGET' && sudo -n tar -xzf - -C '$TARGET' && sudo -n chown -R '$owner' '$TARGET' &&
               sudo -n chmod 0700 '$TARGET/secrets' && sudo -n sed -i 's/^B2S_CORE_LOCATION=.*/B2S_CORE_LOCATION=local/' '$TARGET/.env'" ||
  { echo "Envoi de l'installation vers $HOST impossible" >&2; exit 1; }
echo "  installation dans $TARGET ($HOST)"

# 2. The images (containers, hybrid): those of this server, loaded there for the account that runs Podman
if [ "$MODE" != native ]; then
  mapfile -t images < <(scripts/images.sh list)
  present=()
  for image in "${images[@]}"; do podman image exists "$image" && present+=("$image"); done
  if [ ${#present[@]} -gt 0 ]; then
    echo "  images envoyées (${#present[@]})"
    podman save -m "${present[@]}" | gzip -1 | "${SSH[@]}" 'gunzip | podman load -q >/dev/null' || { echo "Envoi des images vers $HOST impossible" >&2; exit 1; }
    "${SSH[@]}" "sed -i '/^B2S_PREBUILT_IMAGES=/d' '$TARGET/.env' && echo B2S_PREBUILT_IMAGES=1 >> '$TARGET/.env'"
  fi
  # Rootless Podman: its containers kept after the logout of the account, and started again at boot
  "${SSH[@]}" 'sudo -n loginctl enable-linger "$(id -un)" && XDG_RUNTIME_DIR=/run/user/$(id -u) systemctl --user enable podman-restart.service >/dev/null 2>&1 || true'
fi

# 3. The deployment there: its phases come back here as they go
if [ "$MODE" = native ]; then
  "${SSH[@]}" "cd '$TARGET' && sudo -n make deploy"
else
  "${SSH[@]}" "cd '$TARGET' && make deploy"
fi
rc=$?
[ $rc -eq 0 ] || { echo "Le déploiement sur $HOST s'est arrêté (code $rc) : son journal, /var/log/borntoshare/deploy.log sur $HOST" >&2; exit $rc; }

# 4. The passwords of the accounts: on that server now, not here any more
for file in secrets/b2s_*; do [ -f "$file" ] && { shred -u "$file" 2>/dev/null || rm -f "$file"; }; done
echo "Déploiement terminé sur $HOST : ce serveur ne garde que .env et la clé du déploiement"
