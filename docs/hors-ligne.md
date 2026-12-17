# Installation hors ligne (RPM et kit)

BornToShare s'installe sur un serveur **sans aucun accès Internet**. Tout ce qui se téléchargeait au déploiement
(paquets Python depuis PyPI, paquets de l'interface depuis npm, images depuis docker.io) est fourni dans un
**bundle** préparé à l'avance. Le serveur n'a besoin que des dépôts de sa distribution (DVD, Satellite, miroir
local) pour ce que le système fournit : Python, Redis, httpd, Podman…

**PostgreSQL n'est jamais dans le bundle.** La base est externe, déjà installée et configurée
([installation.md](installation.md#serveur-postgresql)). BornToShare n'en installe ni n'en télécharge aucun
binaire, ni serveur ni client : les paquets SQL passent par l'outil de base de données du wizard, en Python.

Les trois façons d'installer fonctionnent hors ligne : **sans conteneur** (sur site, systemd), **tout en
conteneurs** et **hybride** (interface sur ce serveur ou sur un serveur web annexe).

## Le bundle

Deux variantes par version, jointes à chaque release (`vX.Y.Z`) par la CI (`.github/workflows/offline-bundle.yml`) :

| Fichier | Contenu | Pour |
|---|---|---|
| `borntoshare-<version>-el9-x86_64-offline.tar.gz` | le RPM et son dépôt dnf local, `install.sh`, `SHA256SUMS` | sans conteneur |
| `borntoshare-<version>-el9-x86_64-offline-images.tar.gz` | le même, plus les images de tous les services et de Redis (`images/`) | conteneurs, hybride |

Le RPM `borntoshare` contient :

| Emplacement | Contenu |
|---|---|
| `/usr/share/borntoshare` | la version (scripts, `Makefile`, paquets SQL, `podman-compose.yml`, documentation), en lecture seule |
| `/usr/share/borntoshare/offline/wheels` | les paquets Python de chaque service et du wizard, construits pour **Python 3.12** d'EL 9 (Kerberos du worker compris : aucun compilateur sur le serveur) |
| `/usr/share/borntoshare/offline/web` | l'interface déjà construite |
| `/usr/share/borntoshare/offline/node` | le Node.js qui sert l'interface (aucun Node.js du système n'est demandé, ni ici ni sur l'annexe) |
| `/usr/bin/b2s-ctl` | les commandes de BornToShare (`b2s-ctl help`) |

L'installation elle-même (`.env`, `secrets/`, `backups/`, environnements Python) vit dans un **dossier
d'installation** créé par `b2s-ctl init` : `/opt/borntoshare/install` par défaut. Une mise à jour du RPM n'y
touche jamais. `b2s-ctl sync` y apporte la nouvelle version, et `b2s-ctl deploy` la met en service.

## Vérifier le bundle

Sur une machine reliée à Internet, ou sur le serveur après la copie :

```bash
sha256sum -c borntoshare-<version>-el9-x86_64-offline.tar.gz.sha256
```

`install.sh` contrôle aussi chaque fichier du bundle (`SHA256SUMS`). Quand la release est signée, donner la clé
publique de l'éditeur **reçue par un autre canal** : `install.sh --gpg-key <clé>` vérifie alors `SHA256SUMS.asc`
et la signature du RPM. Sans cette option, seule l'intégrité est vérifiée, pas l'éditeur.

## Installer

### Sans conteneur (sur site, systemd)

En root :

```bash
tar -xzf borntoshare-<version>-el9-x86_64-offline.tar.gz
cd borntoshare-<version>-el9-x86_64-offline
./install.sh --mode native              # paquets du système depuis vos dépôts, puis le RPM du bundle
b2s-ctl init --db-host <serveur PostgreSQL>
b2s-ctl setup                           # le wizard, sans conteneur : ouvrir le lien affiché
```

`install.sh --mode native` installe depuis les dépôts du serveur : Python 3.12 (`python3.12` en EL 9, `python3` en
EL 10), **Valkey** (`valkey`, en EL 9 comme en EL 10), `httpd`, `mod_ssl`, `libatomic`,
`krb5-workstation`, `samba-client` et `policycoreutils-python-utils`.

**Valkey partout** : BornToShare utilise Valkey, le fork de Redis 7.2 maintenu par la Linux Foundation (licence BSD),
dans les trois modes : l'image `valkey/valkey` en conteneurs et hybride, le paquet `valkey` de l'AppStream en natif
(EL 9 et EL 10 ; Red Hat a retiré Redis d'EL 10). Même protocole, même configuration : les noms internes (service
`redis`, unité `b2s-redis`, secrets `b2s_redis*`) restent. Un serveur natif qui n'a que `redis-server` le garde.
En conteneurs et hybride, la mise à jour d'une installation sous Redis 8 repart d'une file vide (Valkey ne lit pas
ses fichiers) : les travaux en attente et les sessions sont perdus, se reconnecter. S'ils sont déjà installés (ou à installer
par vous), `--no-system-packages` : seul le dépôt du bundle est alors lu.

Le wizard affiche « Kit hors ligne » dans ses prérequis : il ne demande ni npm, ni Node.js, ni accès aux dépôts.
Le déploiement construit les environnements Python depuis le kit (`pip --no-index`) et publie l'interface avec le
Node.js du kit (`/opt/borntoshare/node`).

### Tout en conteneurs, ou hybride

Podman tourne avec un compte non root (rootless). Le dossier d'installation appartient donc à ce compte :

```bash
# en root
./install.sh --mode containers          # ou --mode hybrid ; Podman depuis vos dépôts, podman-compose du kit s'il manque
# avec le compte qui fera tourner Podman
b2s-ctl init --home ~/borntoshare --db-host <serveur PostgreSQL>
b2s-ctl load-images <bundle>/images/borntoshare-images-<version>.tar
b2s-ctl setup
```

`b2s-ctl load-images` charge les images (`podman load`) et écrit `B2S_PREBUILT_IMAGES=1` dans `.env`. Ensuite,
`make wizard` et `make deploy` utilisent ces images telles quelles : aucune image n'est construite ni tirée d'un
registre. En hybride, l'interface et son Node.js partent vers le serveur web annexe dans le même paquet (par SSH ou
paquet à copier) : l'annexe n'a besoin que de httpd, mod_ssl et libatomic (BaseOS, demandée par Node.js).

podman-compose n'est pas dans les dépôts de base d'EL 9 (il est dans EPEL). S'il manque, `install.sh` l'installe
depuis le kit dans `/opt/borntoshare/tools/podman-compose`, avec un lien `/usr/local/bin/podman-compose`.

## Mettre à jour

```bash
make backup                                     # depuis le dossier d'installation, ou : b2s-ctl backup
# en root, depuis le nouveau bundle
./install.sh --upgrade
# avec le compte de BornToShare
b2s-ctl load-images <bundle>/images/…tar        # conteneurs et hybride seulement
b2s-ctl upgrade                                 # la nouvelle version dans l'installation, puis make deploy
```

Le retour arrière est le même qu'avant ([exploitation.md](exploitation.md#mettre-à-jour)) : les images
`rollback-<date>` en conteneurs, `/opt/borntoshare/app/<service>.previous` sans conteneur. Pour revenir aussi à la
version précédente du RPM, garder le bundle précédent et faire `dnf downgrade` depuis son dossier `repo/`.

## Sauvegarder

`make backup` (ou `b2s-ctl backup`) sauvegarde `.env`, les secrets et la clé `b2s_master_key`. Les bases ne sont
incluses que si le serveur a déjà un `pg_dump` de la version du serveur PostgreSQL : BornToShare n'en installe
jamais. Sinon les bases relèvent des sauvegardes du serveur PostgreSQL, faites au même moment
([exploitation.md](exploitation.md#sauvegarder)).

## Retirer

```bash
b2s-ctl uninstall CONFIRM=yes      # services, unités, vhost ; jamais les bases
dnf remove borntoshare
```

Le dossier d'installation reste (`.env`, sauvegardes) : le supprimer à la main s'il ne sert plus.

## Commandes

```text
b2s-ctl init [--home DIR] [--db-host HOST] [--db-port PORT]   dossier d'installation et .env (jetons générés)
b2s-ctl load-images FICHIER                                   images du kit (conteneurs, hybride)
b2s-ctl setup                                                 le wizard (make wizard)
b2s-ctl sync | upgrade                                        nouvelle version dans l'installation (+ make deploy)
b2s-ctl version | home                                        versions, dossier d'installation
b2s-ctl <cible> [VAR=valeur]                                  une cible de make : deploy, backup, restore FROM=…,
                                                              reset-admin ACCOUNT=…, wizard-check, uninstall, ps, logs…
```

## Construire le bundle

Sur une machine **avec** Internet et Podman (c'est ce que fait la CI) :

```bash
packaging/offline/build-kit.sh                     # dist/borntoshare-<version>-el9-x86_64-offline.tar.gz
B2S_EL=10 packaging/offline/build-kit.sh           # pour EL 10 : dist/borntoshare-<version>-el10-x86_64-offline.tar.gz
packaging/offline/build-kit.sh --images            # avec les images (conteneurs, hybride)
packaging/offline/build-kit.sh --images --sign <id de clé GPG>
```

Tout se construit dans des conteneurs AlmaLinux 9, rien n'est installé sur la machine de construction :

- les wheels de chaque `requirements.txt`, Kerberos compris, avec la preuve que chaque environnement s'installe
  sans index ;
- Node.js 26, avec sa somme de contrôle vérifiée contre `SHASUMS256.txt` ;
- l'interface, tirée de l'image `frontend-service` (construite une fois, et reprise telle quelle dans le bundle avec
  images) ;
- le RPM (`packaging/rpm/borntoshare.spec`) et son dépôt (`createrepo_c`) ;
- en option, les images. Elles sont construites par `scripts/images.sh`, la seule façon de les construire, que
  `make deploy` et le labo utilisent aussi.

La version vient du tag `vX.Y.Z`, sinon `0.<date>` et la release `1.git<commit>` (`B2S_VERSION`, `B2S_RELEASE`
pour la forcer). Le module 5S est inclus seulement quand ses dossiers sont dans la copie de travail. Il vient d'un
dépôt privé : jamais dans un build public.

Signature dans la CI : secrets `B2S_GPG_PRIVATE_KEY` (clé privée en armure ASCII) et `B2S_GPG_KEY_ID`.

## Vérifié

- La CI installe chaque bundle de pull request dans AlmaLinux 9 **sans réseau** (`--network none`), sur un hôte qui
  n'a ni Node.js, ni npm, ni compilateur, ni client PostgreSQL. Elle vérifie `install.sh`, `b2s-ctl init`, les
  prérequis, les environnements Python et Kerberos depuis le kit, l'interface et Node.js
  (`packaging/offline/smoke.sh`).
- Le bundle « avec images » (release, ou lancement manuel du workflow) : son archive est chargée dans un stockage
  Podman vide, puis chaque image démarre **sans réseau** (code et paquets Python, Kerberos du worker, interface,
  Redis) : `smoke.sh images`.
- Les tests des services passent en Python 3.14 (images) et en Python 3.12 (installation native et hors ligne).
- Le labo d'installation commence par les mêmes étapes (`smoke.sh`), puis rejoue l'installation complète :
  `testing/install-lab/lab.sh run offline`. Il couvre le wizard, le déploiement systemd, les contrôles du mode sans
  conteneur, la sauvegarde et `make reset-admin` sans client PostgreSQL.
- Tout sur un seul serveur sans Internet (PostgreSQL 17 compris) : `testing/install-lab/lab.sh run allinone`, du
  bundle au premier démarrage (`/setup`) et au tableau de bord. Aussi lançable à la main dans GitHub Actions
  (workflow « Install lab »).
- SELinux reste en mode enforcing : les réglages faits par BornToShare (booléen, types de fichiers et de ports) sont dans [securite.md](securite.md#selinux), avec les commandes pour les vérifier.

## Limites

- **EL 9 ou EL 10, x86_64, un bundle par version.** Les wheels sont construites pour le Python 3.12 et la glibc de
  la version choisie (`B2S_EL`, 9 par défaut). Un worker sur un serveur d'une autre version (par exemple le core en
  EL 10, le worker en EL 9) reçoit les paquets Kerberos compilés pour la sienne : le bundle les contient pour EL 9 et
  EL 10 (`offline/wheels-el<N>`, `B2S_WORKER_ELS`), `gssapi` et `krb5` n'existant pas tout faits sur PyPI.
- **Python 3.12 sur le serveur.** Les services tournent avec le Python 3.12 de la distribution, alors que les
  images utilisent Python 3.14. Les versions épinglées des `requirements.txt` doivent rester compatibles avec 3.12 :
  la construction du kit échoue sinon, et le code aussi : la CI lance les tests dans les deux versions.
