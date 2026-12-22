# Installation et exploitation

## Prérequis

| Élément | Attendu |
|---|---|
| Hôte | Linux EL 9 ou EL 10 (RHEL, AlmaLinux, Rocky), `make`, `git` ; 2 vCPU, 4 Go de RAM au minimum (8 Go avec le module 5S sur le même serveur). Selon la façon d'installer (section 2) : Podman 4+ et podman-compose ; ou Python 3.14, Valkey, Node.js 26+, httpd et mod_ssl. **Sans accès Internet** : le bundle hors ligne (RPM et kit), [hors-ligne.md](hors-ligne.md) |
| SELinux | Laissé en mode enforcing : l'installation règle seulement des booléens et des types (fichiers, ports) de la politique de la distribution, détaillés dans [securite.md](securite.md#selinux) |
| Autres serveurs | Interface web annexe, worker : sur chacun, un **compte de déploiement** (voir « Compte de déploiement » ci-dessous) ; le serveur du worker : Podman (conteneurs, hybride), ou Python 3.14, `krb5-workstation` et `samba-client` (sans conteneur), l'heure synchronisée (Kerberos) |
| Base | PostgreSQL 17 (16 au minimum), **externe** : déjà installé et configuré, joignable en 5432 ; un compte `CREATEDB CREATEROLE` (ou `postgres`) le temps du wizard : voir « Serveur PostgreSQL » ci-dessous. BornToShare n'installe ni ne télécharge jamais PostgreSQL, ni son serveur ni son client |
| Réseau | Les flux de [architecture.md](architecture.md#flux-à-ouvrir-vers-lextérieur) ouverts depuis l'hôte |
| Annuaire | Un AD joignable en LDAPS (636) et Kerberos (88) avec le certificat de son autorité ; un compte de lecture, un compte de connexion et, pour les accès, un compte délégué sur l'OU des groupes seulement (voir [droits-ad.md](droits-ad.md)) |
| Serveurs de fichiers | SMB 3 (445) et WinRM (5985, Kerberos) ; un compte administrateur local par serveur, sans droit dans l'AD (voir [droits-ad.md](droits-ad.md)) |
| Accès des utilisateurs | En conteneurs : un proxy inverse HTTPS devant le port 3000 ; `FRONTEND_PUBLIC_ORIGIN` = son URL. En hybride ou sans conteneur : httpd publié par l'installateur, en HTTP par défaut, en HTTPS avec votre certificat (dès l'installation, ou ensuite) |

## Compte de déploiement sur les autres serveurs

Quand un composant va sur un autre serveur que celui de l'installateur (interface web annexe, worker), l'installateur
s'y connecte en SSH avec un compte que vous créez avant, sur chacun de ces serveurs. Ce compte sert à installer et à
mettre à jour BornToShare ; les services, eux, tournent sous leurs propres comptes système (`b2s-web`, `b2s-worker`),
créés par le déploiement.

**Ce qu'il lui faut** :

| Droit | Pourquoi |
|---|---|
| Un compte local au nom libre (`b2s-deploy` ci-dessous, un compte existant, ou `root` si votre politique le permet), avec un répertoire personnel | `~/.ssh/authorized_keys` y reçoit la clé de BornToShare. Avec `root`, SSH doit l'accepter (`PermitRootLogin prohibit-password` suffit une fois la clé déposée ; le premier dépôt par mot de passe demande `PermitRootLogin yes` le temps de l'installation) |
| Connexion SSH (port 22) depuis le serveur de l'installateur, **par mot de passe une première fois** | « Vérifier l'annexe » ou « Vérifier le serveur du worker » s'en sert une seule fois pour déposer la clé, puis tout passe par cette clé (`PasswordAuthentication` peut être refusé ensuite) |
| `sudo` **sans mot de passe** | le déploiement installe en root : paquets du kit, services systemd, vhost httpd, SELinux, pare-feu. Si le compte n'a qu'un `sudo` avec mot de passe (groupe `wheel`), l'installateur ajoute lui-même `/etc/sudoers.d/b2s-deploy` (contrôlé par `visudo`) avec ce mot de passe saisi une fois |
| Aucun autre droit | pas de membre d'un groupe d'administration de l'annuaire, pas de clé de l'entreprise : c'est la clé de BornToShare qui l'ouvre |

**Le créer**, en root sur chaque serveur concerné (le mot de passe ne passe jamais en argument : `passwd` le demande) :

```bash
useradd -m -c "BornToShare deployment" b2s-deploy   # « : » interdit dans le commentaire
passwd b2s-deploy                    # le mot de passe saisi une fois dans l'installateur
# sudo sans mot de passe pour ce compte seulement (sinon l'installateur l'ajoute lui-même depuis un sudo avec mot de passe)
echo 'b2s-deploy ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/b2s-deploy
chmod 0440 /etc/sudoers.d/b2s-deploy && visudo -cf /etc/sudoers.d/b2s-deploy
```

Si la connexion SSH par mot de passe est fermée sur ce serveur, mettre à la place la clé publique de BornToShare dans
`~b2s-deploy/.ssh/authorized_keys` (0600, répertoire 0700) : sur le serveur de l'installateur, elle est dans
`secrets/ssh/b2s_deploy_ed25519.pub` après le premier « Vérifier » (ou créée par `ssh-keygen -t ed25519 -N '' -f
secrets/ssh/b2s_deploy_ed25519`), et laisser le mot de passe vide dans l'installateur.

Après l'installation, ce compte reste celui des mises à jour (`make deploy`) et de la désinstallation. Le retirer
coupe ces opérations sur ce serveur : `userdel -r b2s-deploy` et `rm /etc/sudoers.d/b2s-deploy` seulement après
`make uninstall`.

## Serveur PostgreSQL

BornToShare garde ses données dans trois bases PostgreSQL (`borntoshare`, `borntoshare_logging`, et `b2s_fives`
avec le module 5S), sur un serveur à part ou sur ce serveur. Ce serveur est **toujours externe à BornToShare** :
installé et maintenu avec vos propres dépôts (miroir PGDG, Satellite…) ; BornToShare n'en installe ni n'en
télécharge aucun binaire. Le wizard crée les bases et les comptes ; le serveur doit seulement être prêt. Deux façons
de le préparer :

> **PostgreSQL sur ce même serveur** : en conteneurs et en hybride, donner au wizard **`host.containers.internal`**.
> Vu d'un conteneur, `localhost` est le conteneur lui-même, et avec Podman sans root l'adresse IP de ce serveur ne
> mène pas non plus à lui : le wizard refuse les deux et propose ce nom. PostgreSQL doit écouter sur une adresse de
> ce serveur (`listen_addresses`) et `pg_hba.conf` accepter cette adresse. Sans conteneur, `localhost` convient.

**Par le script** (EL 9 : AlmaLinux, Rocky, RHEL), en root sur le serveur de la base, **une fois
PostgreSQL 17 installé** depuis le dépôt PGDG (postgresql.org) ou son miroir chez vous. Le script attend
l'organisation de PGDG (`/usr/pgsql-17`, service `postgresql-17`) ; l'AppStream d'EL 9 n'a pas de PostgreSQL 17
(15, 16 et 18 seulement) :

```bash
# le dépôt PGDG déjà déclaré (pgdg-redhat-repo, ou votre miroir)
dnf install postgresql17-server postgresql17-contrib
/root/prepare-postgres.sh <adresse du serveur BornToShare> [autres adresses…]
```

Le script est dans le dépôt (`scripts/db/`) et dans le RPM (`/usr/share/borntoshare/scripts/db/prepare-postgres.sh`)
du serveur BornToShare : le copier sur le serveur de la base (rien d'autre de BornToShare n'y est installé), par
exemple `scp /usr/share/borntoshare/scripts/db/prepare-postgres.sh root@<serveur de la base>:/root/`. L'adresse à
donner est celle du serveur BornToShare **vue du serveur de la base** (celle de son réseau), et avec un worker sur un
autre serveur, celle-ci n'est pas nécessaire : seul le core ouvre la base.

Il n'installe aucun paquet (il s'arrête s'ils manquent) ; il initialise le serveur en UTF-8,
le fait écouter sur le réseau avec des mots de passe SCRAM-SHA-256 seulement, n'ouvre le port 5432 (pg_hba.conf et
firewalld) qu'aux adresses données, et crée le compte du wizard `b2s_admin` (`CREATEDB CREATEROLE`, pas
superutilisateur) : son mot de passe est dans `/root/b2s_admin.pw` (0600), jamais affiché. Il peut être relancé ;
les adresses données s'ajoutent à celles déjà autorisées. **Sans firewalld
actif**, il le dit : seul `pg_hba.conf` filtre alors, le port 5432 reste joignable du réseau (votre pare-feu).

**À la main**, sur n'importe quel serveur PostgreSQL 16 ou plus récent :

1. Paquets : le serveur et `contrib` (l'extension `citext` doit être disponible ; elle est « trusted » : le
   propriétaire d'une base la crée lui-même).
2. `postgresql.conf` : `listen_addresses` sur l'interface joignable par BornToShare,
   `password_encryption = 'scram-sha-256'`, `timezone = 'UTC'` (les bases sont aussi réglées en UTC par le wizard),
   `max_connections = 200` (chaque processus du core ouvre jusqu'à 30 connexions : 10 en pool, 20 en débordement).
3. `pg_hba.conf` : `host all all <adresse du serveur BornToShare>/32 scram-sha-256`, rien de plus large ; puis
   recharger. Pare-feu : 5432 ouvert à cette adresse seulement.
4. Le compte du wizard, sans mot de passe en argument (dans `psql`, `\password b2s_admin`) :
   `CREATE ROLE b2s_admin LOGIN CREATEDB CREATEROLE;` (ou utiliser `postgres`).
5. Aucun client PostgreSQL n'est nécessaire sur le serveur BornToShare : `make deploy` (paquets SQL) et
   `make reset-admin` passent par l'outil de base de données du wizard (`wizard-ui/backend/app/db_tool.py`, en
   Python), dans l'environnement Python du wizard sur le serveur, quel que soit le mode. Seul `make backup` se sert d'un
   `pg_dump` **s'il est déjà là** et au moins de la version du serveur (`pg_dump` refuse un serveur plus récent que
   lui) ; sinon les bases relèvent des sauvegardes du serveur PostgreSQL ([exploitation.md](exploitation.md)).

**Réglages conseillés** (au choix du DBA ; les valeurs par défaut de PostgreSQL suffisent pour un essai) : pour un
serveur de base dédié, `shared_buffers` à 25 % de la mémoire, `effective_cache_size` à 50-75 %, `work_mem` entre
16 et 64 Mo, `maintenance_work_mem` entre 256 Mo et 1 Go ; sur disque SSD, `random_page_cost = 1.1`. Ces réglages
vont dans `conf.d/borntoshare.conf` (le fichier du script) ou dans `postgresql.conf`, puis redémarrage du service
pour `shared_buffers`.

Ce que fait ensuite le wizard avec ce compte : il crée les comptes `b2s_migrate` (propriétaire des bases : schéma et
données, utilisé par le wizard et `make deploy` seulement), `b2s_core` et `b2s_fives` (lecture et écriture sur leurs
tables, rien d'autre : ni création de table, ni accès aux autres bases), crée les bases (UTF-8, UTC), les ferme à
tout autre compte, et donne aux comptes des services les droits sur les tables présentes et à venir
(`ALTER DEFAULT PRIVILEGES`). Après l'installation, `b2s_admin` peut être désactivé : `ALTER ROLE b2s_admin NOLOGIN;`.

## 1. Le fichier `.env`

Un seul fichier à la racine du dépôt configure toute la pile. Il n'y a pas de mode « dev » ou « prod » : la pile se comporte toujours comme en production. Chaque conteneur ne reçoit que les variables
qu'il lit (`podman-compose.yml`).

```bash
cp .env.example .env
chmod 600 .env
```

| Variable | Lue par | Valeur |
|---|---|---|
| `INTERNAL_TOKEN` | tous | Jeton partagé entre les services, 32 caractères aléatoires au moins (appels vers auth-service, le worker et le module 5S ; preuve présentée aux agents des workers) |
| `B2S_TOKEN_FRONTEND`, `B2S_TOKEN_AUTH`, `B2S_TOKEN_CAPSULE`, `B2S_TOKEN_FIVES` | core-service et chaque service | Jeton propre à chaque service vers core-service : **créés par `make deploy`**, ne pas les écrire à la main (voir [securite.md](securite.md)) |
| `PRINCIPAL_SIGNING_KEY` | auth-service, frontend | Clé de signature du cookie de session, 32 caractères aléatoires au moins ; la clé par défaut est refusée |
| `DB_HOST` | tous | Serveur PostgreSQL : la seule ligne requise pour la base (`DB_PORT` : 5432 par défaut) |
| `DB_NAME`, `LOGGING_DB_NAME` | core-service | Facultatifs (`borntoshare`, `borntoshare_logging`) : bases des données et de l'audit, créées par le wizard |
| `DB_USER` | core-service | Facultatif (`b2s_core`) : compte SQL de l'application, lecture et écriture, créé par le wizard |
| `DB_MIGRATE_USER` | `make deploy`, `make backup` | Facultatif (`b2s_migrate`) : compte de migration, schéma et données, créé par le wizard |
| `FIVES_DB_NAME`, `FIVES_DB_USER` | module 5S | Base et compte du module (créés par le wizard quand la licence l'ouvre). `FIVES_INVENTORY_DB_NAME` ne sert plus qu'à une installation d'avant fives-analytics : l'inventaire est dans DuckDB |
| `B2S_DEPLOY_MODE` et `B2S_WEB_*`, `B2S_API_HOST`, `B2S_*_PORT`, `B2S_ANALYTICS_*` | `make deploy` | Écrits par le wizard : façon d'installer, interface web (ici ou sur un serveur annexe), ports publiés vers l'annexe, inventaire 5S sur le serveur de la base. Aucun mot de passe |
| `FRONTEND_PUBLIC_ORIGIN` | frontend | URL publique exacte (schéma, hôte, port) : sert de contrôle d'origine |
| `FRONTEND_PUBLISHED_PORT` | compose | Port publié sur l'hôte (3000) |
| `RUNNER_MAX_SCOPE` | worker | `write` (normal) ou `read` (worker de lecture seule) |
| `WIZARD_PORT` | wizard | Port du wizard |

**Aucun mot de passe dans `.env`.** Les mots de passe et les clés sont des secrets podman, montés en fichiers
(`/run/secrets`, mode 0400, à l'UID du service) dans les seuls conteneurs qui les lisent ; ils n'apparaissent ni
dans `.env` ni dans `podman inspect`. `make deploy` (`scripts/secrets.sh`) les crée :

| Secret | Lu par | Origine |
|---|---|---|
| `b2s_db_core`, `b2s_db_migrate`, `b2s_db_fives` | core ; `make deploy` et `make backup` ; module 5S | Générés par le wizard, écrits dans `secrets/` (0600), importés puis supprimés par `make deploy` |
| `b2s_valkey` | valkey, auth, core, worker | Généré par `make deploy` (ou repris de `VALKEY_PASSWORD` d'un ancien `.env`) |
| `b2s_master_key` | core-service | Généré par `make deploy` (ou repris de `B2S_SECRET_MASTER_KEY`) : chiffre les mots de passe stockés. Gardé par `make backup` ; **la sauvegarde doit donc quitter le serveur chiffrée** |
| `b2s_analytics_token` | module 5S, fives-analytics | Généré par `make deploy` quand le module est installé : jeton des appels vers l'inventaire DuckDB |

Générer un secret : `openssl rand -base64 48 | tr -d '/+=' | cut -c1-48`.

Les certificats ne passent pas par une variable : on les dépose dans `capsule-runner/certs/`, monté en lecture
seule dans `/etc/b2s/certs` par auth-service, core-service et capsule-runner. Chaque fichier est pris en compte
s'il existe :

| Fichier | Lu par | Effet |
|---|---|---|
| `agent.crt` + `agent.key` | worker | Agent en HTTPS sur 8443 ; sans eux, HTTP sur 8080 (réseau interne uniquement) |
| `agent-ca.pem` | core-service | Autorité privée des certificats d'agent |
| `oidc-ca.pem` | auth-service | Autorité privée des serveurs Keycloak (SSO) |
| `syslog-ca.pem`, `splunk-ca.pem` | core-service | Autorité privée du collecteur syslog (TLS) ou du HEC Splunk (Réglages › Extensions) |

## 2. L'installateur : trois façons d'installer

```bash
make wizard                    # affiche le lien http://<hôte>:8080/
```

Pour l'instant, le wizard propose **seulement l'installation sans conteneur** (services systemd). Les modes
« Tout en conteneurs » et « Hybride » sont affichés en gris, « Bientôt disponible » ; les scripts les gèrent
toujours.

Le wizard ne tourne **jamais en conteneur**, quel que soit le mode choisi (conteneurs, hybride, sans conteneur) :
son environnement Python sur le serveur (`.wizard-venv`, paquets du kit, rien de téléchargé). Il lui faut Python 3.14
(`python3.14`, en EL 9 comme en EL 10), dépendance du RPM dans tous les modes. En conteneurs et en hybride, l'étape « Prérequis » vérifie Podman avant
tout : version 4 ou plus, `podman-compose`, `podman info` utilisable par le compte, cgroups v2, réseau netavark,
stockage overlay et son espace libre, sous-UID/GID et linger du compte (Podman sans root), `container-selinux`
quand SELinux est appliqué. Docker n'est pas pris en charge : « Docker trouvé : Podman requis ».

Le wizard ne demande pas de jeton : son accès tient au pare-feu, ouvert au seul poste de l'administrateur (voir
ci-dessous), le temps de l'installation. Il permet de créer le premier administrateur : sans firewalld, ouvrir le
port à la main au seul poste de l'administrateur. Sans installation au bout de 24 h, le wizard s'arrête de
lui-même (`B2S_WIZARD_MAX_AGE` en secondes dans `.env`) : relancer `make wizard`.

Le wizard est en HTTP, sur le port 8080 (`WIZARD_PORT`). Avec firewalld, `make wizard` (et donc `b2s-ctl setup`)
**l'ouvre au seul poste de l'administrateur** : l'adresse d'où vient la session SSH qui le lance, ou celle donnée par
`WIZARD_FROM=<adresse ou réseau>` (par exemple `192.0.2.0/24`). La règle est temporaire (sans `--permanent`), notée dans `secrets/.wizard-firewall`, et
retirée à l'arrêt du wizard (installation terminée, 24 h sans installation, `make wizard-down`). Sans adresse connue,
sans root ni sudo sans mot de passe, rien n'est ouvert et la commande est affichée ; à la main :

```bash
sudo firewall-cmd --add-rich-rule='rule family=ipv4 source address=<poste>/32 port port=8080 protocol=tcp accept'
# après l'installation
sudo firewall-cmd --remove-rich-rule='rule family=ipv4 source address=<poste>/32 port port=8080 protocol=tcp accept'
```

`make wizard` lit d'abord ce que le serveur offre (`scripts/host-check.sh` → `secrets/.host-check.json` : podman,
Python, Node.js, httpd, mod_ssl, Valkey, `pg_dump` facultatif, SELinux, firewalld, sudo, disque, ports, heure
synchronisée, accès aux dépôts d'images, PyPI et npm ; ou, avec le kit hors ligne, sa version et ce qu'il fournit, et
alors aucun accès Internet n'est testé). L'installateur s'ouvre sur le choix de la façon d'installer :

| Façon | Ce serveur | Interface web | Demande |
|---|---|---|---|
| **Tout en conteneurs** (recommandé) | Podman : services, Valkey, interface | conteneur publié sur `FRONTEND_PUBLISHED_PORT`, ou derrière votre reverse proxy | podman, podman-compose |
| **Hybride** | Podman : services, Valkey | service Node.js `b2s-web` publié par Apache httpd, **sur ce serveur ou sur un serveur web annexe** | en plus : httpd, mod_ssl, Node.js 26+ (là où tourne l'interface) |
| **Sans conteneur** | unités systemd `b2s-*`, chacune avec son environnement Python, Valkey du système | idem hybride | Python 3.14, Valkey, Node.js 26+, httpd, mod_ssl ; `sudo make deploy` |

![Le choix de la façon d'installer](img/wizard-modes.png)

Puis, étape par étape (seules celles qui servent à la façon choisie apparaissent) :

1. **Modules** : la gouvernance des accès et le 5S (sa clé de licence, vérifiée ici sans connexion), l'un, l'autre ou les deux.
   La licence vient en premier : sans elle, le 5S n'apparaît nulle part ensuite.
2. **Placement** : **où tourne chaque composant** (authentification, core et Valkey, worker, interface web, bases
   PostgreSQL, et le module 5S quand la licence l'ouvre) ; ce serveur par défaut, plusieurs composants peuvent
   partager un même serveur. En hybride et sans conteneur, l'interface est publiée ici ou sur un **serveur annexe** :
   **un seul champ « Serveur »** (son nom ou son adresse IP : un nom est résolu par ce serveur, et l'adresse trouvée,
   celle des règles du pare-feu, s'affiche dessous), un compte SSH qui peut utiliser sudo et **son mot de passe, saisi
   une seule fois**.
   « Vérifier l'annexe » s'y connecte avec ce mot de passe, y dépose la clé de BornToShare (faite sur ce serveur,
   `secrets/ssh/b2s_deploy_ed25519`) et, si ce compte doit taper son mot de passe pour sudo, ajoute
   `/etc/sudoers.d/b2s-deploy` (sudo sans mot de passe pour ce compte, contrôlé par `visudo`). Le mot de passe passe
   par un fichier lisible du seul compte de l'installation, jamais par une ligne de commande, et il est effacé tout de
   suite ; ensuite tout passe par la clé (déploiement, mises à jour, désinstallation). Puis il lit ce que l'annexe
   offre : Node.js 26+, httpd et mod_ssl, sudo, SELinux, port 443. Un « serveur annexe » qui est en fait ce serveur
   (`localhost`, ou le même nom) est refusé : choisir « Ce serveur ».
   **Le serveur BornToShare** (authentification, core, Valkey, toujours ensemble) est ce serveur, ou **un autre
   serveur** : le wizard tourne alors sur un poste de pilotage (une station d'administration, un serveur de
   rebond), avec la même saisie que pour l'annexe et le worker (serveur, compte, mot de passe une fois, « Vérifier le
   serveur BornToShare »). Les prérequis lus sont ceux de ce serveur-là. Le poste prépare les bases et la
   configuration, puis **envoie l'installation** (code, `.env`, secrets, clé du déploiement, kit hors ligne ou images)
   dans `/opt/borntoshare/install` de ce serveur et y lance `make deploy` (en root sans conteneur ; avec le compte de
   déploiement et Podman rootless en conteneurs, maintenus après sa déconnexion par `loginctl enable-linger`). Le
   serveur BornToShare est ensuite autonome : sauvegardes, mises à jour (`make deploy`, `b2s-ctl upgrade`), rapport,
   s'y font ; il pousse lui-même le worker et l'annexe. Le poste ne garde que `.env` et la clé : les mots de passe
   des comptes qu'il a préparés y sont effacés après le déploiement. PostgreSQL doit accepter les deux adresses :
   `prepare-postgres.sh <poste> <serveur BornToShare>` (le poste crée les bases, le serveur les utilise).
   Avec la licence du 5S, **le module 5S** va avec le core ou sur **un autre serveur** (près des serveurs de
   fichiers que son scanner parcourt), avec la même saisie et « Vérifier le serveur du module 5S » : son API, son
   scanner et son inventaire y vont ensemble (`/var/log/borntoshare/install-fives.log` là-bas).
   Le **serveur PostgreSQL** (nom ou adresse IP, et port) se saisit dans ce tableau ; son compte d'installation, à
   l'étape suivante. Le **worker** va sur ce serveur ou sur un **autre serveur**, avec la même saisie (serveur, compte et mot de
   passe une fois) : « Vérifier le serveur du worker » y installe la clé de BornToShare, puis lit Podman (conteneurs,
   hybride) ou Python 3.14, `kinit` et `smbcacls` (sans conteneur), sudo, l'heure synchronisée et le port 8443. Le worker suit
   le type d'installation choisi.
3. **Prérequis** : ce que ce serveur (et l'annexe, et le serveur du worker) offre pour cette façon d'installer ; un point rouge bloque, un
   orange se règle pendant le déploiement.
   Mémoire et processeurs de chaque serveur, comparés à ce qu'il portera. **Vérifier l'accès à l'annuaire**
   (facultatif) : le contrôleur de domaine (le nom de son certificat LDAPS) et les serveurs de fichiers, vus de ce
   serveur (la connexion des utilisateurs : nom résolu, LDAPS 636) et du serveur du worker (LDAPS, Kerberos 88, écart
   d'heure avec le contrôleur, SMB 445 et WinRM 5985 des serveurs de fichiers) ; en orange ce qui manque, sans bloquer :
   l'annuaire se déclare au premier démarrage. Suivant reste bloqué tant que l'annexe n'est pas vérifiée (avec le paquet
   à copier : vérifiée sur l'annexe par `install-web.sh`).

   ![Prérequis : ce que le serveur offre](img/wizard-prerequis.png)

4. **Serveur PostgreSQL** : adresse et compte d'installation (`b2s_admin` ou `postgres`), testés ; Suivant demande
   des droits suffisants et l'extension `citext` disponible (paquet `contrib`). En conteneurs et en hybride, une base
   sur ce serveur se donne par `host.containers.internal` (voir « Serveur PostgreSQL » plus haut).
5. **Bases et comptes SQL** : `DB_NAME`, `LOGGING_DB_NAME`, `DB_USER` (lecture et écriture), `DB_MIGRATE_USER`
   (schéma), et avec le 5S sa base, son compte et l'emplacement de son inventaire ; mots de passe générés. Une base choisie qui contient déjà des tables est gardée telle quelle : il faut
   le confirmer (case « Je garde ces données »).
6. **Interface** : en conteneurs, l'adresse publique (`FRONTEND_PUBLIC_ORIGIN`) et le port publié ; sinon le nom
   d'hôte et le port ; le certificat et la clé (sur le serveur qui publie) sont **facultatifs** : sans eux,
   l'interface est publiée en **HTTP** (port 80), avec eux en HTTPS (443). Le HTTPS s'ajoute ensuite (voir « Passer
   l'interface en HTTPS » plus bas). Aperçu du vhost écrit dans `/etc/httpd/conf.d/borntoshare.conf`.
7. **Réseau entre serveurs** (serveur annexe ou worker sur un autre serveur) : l'adresse de ce serveur vue des autres (`B2S_API_HOST`), les ports de l'authentification, du core et du 5S (`B2S_AUTH_PORT` 8101,
   `B2S_CORE_PORT` 8102, `B2S_FIVES_PORT` 8105), publiés ici et ouverts **à l'adresse de l'annexe seulement**
   (firewalld). L'interface y est installée **par SSH** (la clé installée à l'étape Placement, compte
   `B2S_WEB_SSH_USER` ; `B2S_WEB_SSH_KEY` seulement pour garder la clé d'une installation précédente) ou par un
   **paquet à copier**
   (`dist/borntoshare-web.tar.gz`, puis `sudo borntoshare-web/install-web.sh` sur l'annexe ; il contient le jeton des
   services : à transférer par un canal sûr, puis à supprimer). Le trafic entre les deux serveurs est en HTTP sur le
   réseau interne ; TLS entre eux : plus tard. Par SSH, « Vérifier depuis l'annexe » contrôle avant de continuer :
   avec un certificat, le certificat et la clé présents sur l'annexe et allant ensemble, le nom publié couvert, le
   certificat non expiré ; dans tous les cas, l'adresse IP saisie bien celle de l'annexe, et le nom de ce serveur
   résolu par l'annexe.

   Pour un **worker sur un autre serveur** : le core (`B2S_CORE_PORT`) et Valkey sont publiés ici et ouverts à
   l'adresse du worker seulement. Valkey lui donne un **compte à lui** (`b2s_worker`, secret `b2s_valkey_worker`) limité
   aux clés de la file des travaux : ni les sessions, ni l'administration. Il peut lister les noms des clés (`KEYS`,
   dont dramatiq a besoin pour nettoyer les workers arrêtés) : ceux des sessions ne contiennent qu'une empreinte de leur
   identifiant, jamais le cookie. **Valkey en TLS** (recommandé, case cochée par
   défaut) : port 6380, seul port ouvert au worker ; sans TLS, 6379. Les **certificats** (Valkey, agent du worker en
   HTTPS sur 8443) viennent :
   - de l'**autorité de l'installation** (par défaut) : BornToShare la crée (`analytics-certs/ca.pem`, sauvegardée par
     `make backup`) et signe les certificats (`worker-certs/`) ; rien à fournir ;
   - ou de la **PKI de l'entreprise** (AD CS ou autre) : la chaîne de l'autorité et le certificat de Valkey (pour le nom
     de ce serveur vu du worker) sur ce serveur, le certificat de l'agent (pour le nom du worker) sur le serveur du
     worker (`B2S_TLS_CA_FILE`, `B2S_VALKEY_TLS_CERT`, `B2S_VALKEY_TLS_KEY`, `B2S_WORKER_TLS_CERT`, `B2S_WORKER_TLS_KEY`) ;
     ils sont vérifiés au déploiement (clé, nom, date, chaîne).

   Le déploiement envoie au serveur du worker son paquet par SSH (`scripts/worker/push-worker.sh`), qui y installe le
   worker en root (`install-worker.sh` : service `b2s-worker` en conteneur, ou `b2s-worker-agent`, `-jobs`, `-scans`
   sans conteneur) et ouvre le port 8443 à ce serveur seulement. Le serveur du worker reçoit seulement son compte
   Valkey, son jeton, `INTERNAL_TOKEN` (appels au core, preuve de son agent) et ses certificats : jamais la clé maître ni
   les mots de passe des bases. `make uninstall` l'en retire.
8. **Administrateur** : le premier compte local, mot de passe provisoire changé à la première connexion.
9. **Ce qui va être installé** : serveur par serveur.

La messagerie (SMTP) et le journal syslog ne sont pas demandés par l'installateur : ce sont des réglages de
l'application, faits après le premier démarrage (Réglages avancés › Notifications, › Extensions), avec leur envoi de
test.

   ![Récapitulatif, serveur par serveur](img/wizard-recapitulatif.png)

**Langue** : le wizard est en français ou en anglais (FR | EN dans sa barre, retenu par le navigateur ; par défaut
la langue du navigateur). Les messages techniques renvoyés par le serveur (PostgreSQL, SSH) restent en français.

**Recharger la page** reprend la saisie là où elle en était : le serveur garde un brouillon des champs
(`secrets/.wizard-draft.json`, 0600, effacé à l'arrêt du wizard), jamais un mot de passe ; les vérifications
(annexe, worker, annuaire) se refont, sans mot de passe puisque la clé est déjà posée.

**Étape 1, Préparer** (l'installateur) : bases et comptes, paquets SQL, administrateur, licence, modules,
vérification des droits. Une base déjà présente est conservée : rien n'est effacé.

**Rapport d'installation** : à la fin du déploiement, le dernier écran propose de le télécharger (Markdown, sans
aucun secret) : ce qui tourne sur chaque serveur, les ports ouverts et à qui, les comptes créés, les certificats,
SELinux et les journaux. Il reste à côté du journal (`/var/log/borntoshare/wizard/install-report.md`) ; `make report`
(ou `b2s-ctl report`) le refait à tout moment.

**Étape 2, Déployer** (automatique, `scripts/after-wizard.sh` sur le serveur) : l'installateur ajoute à `.env`
`B2S_DEPLOY_MODE` et les lignes de la façon choisie (aucun mot de passe), puis `make deploy` enchaîne ses phases,
suivies en direct par l'installateur : secrets, paquets SQL, point de retour, services, worker (sur un autre serveur), interface web (hybride et
sans conteneur), pare-feu (serveur annexe, worker), vérification. Une phase qui demande root sans
sudo dit la commande à lancer ; `make deploy` reprend ensuite tout, sans rien effacer.

![Fin du déploiement : l'adresse de BornToShare et le premier compte](img/wizard-fin.png)

| Façon | Où sont les secrets | Retour arrière |
|---|---|---|
| Conteneurs, hybride | secrets podman (`scripts/secrets.sh`) | images `rollback-<date>` (3 gardées par service) |
| Sans conteneur | `/etc/borntoshare/secrets` (0400, compte `b2s`) | `/opt/borntoshare/app/<service>.previous` |
| Interface sous httpd | `/etc/borntoshare/web.env` et `web.secrets` (0640 root:b2s-web) | `/opt/borntoshare/web.previous` |

Sans conteneur, l'agent du worker écoute sur `127.0.0.1:8180` (`B2S_AGENT_PORT`) : c'est l'adresse à déclarer dans
Infrastructure › Workers.

### Passer l'interface en HTTPS

Installée en HTTP (sans certificat), l'interface passe en HTTPS sans réinstaller. Sur le serveur qui publie
l'interface (ce serveur, ou l'annexe) : le certificat et sa clé, et `mod_ssl` (`dnf install mod_ssl`). Puis, dans
`.env` du serveur BornToShare :

```bash
B2S_WEB_CERT=/etc/pki/tls/certs/borntoshare.crt
B2S_WEB_KEY=/etc/pki/tls/private/borntoshare.key
B2S_WEB_HTTPS_PORT=443
```

et `make deploy` (ou `b2s-ctl deploy` avec le RPM) : le vhost passe en HTTPS (HTTP redirigé), l'adresse publique
(`FRONTEND_PUBLIC_ORIGIN`) devient `https://…`, les cookies sont marqués `Secure`. Les liens des e-mails déjà envoyés
gardent l'ancienne adresse. Retour en HTTP : vider les deux lignes, `B2S_WEB_HTTPS_PORT=80`, `make deploy`.

Dans l'application, **Réglages › Installation** (administrateurs, lecture seule) montre la version, la façon
d'installer, la date du dernier `make deploy`, qui publie l'interface, son adresse publique en HTTP ou HTTPS et, en
HTTPS, le certificat que reçoivent les utilisateurs (lu sur l'adresse publique : émetteur, noms couverts, expiration,
alerte à 30 jours), les étapes du premier démarrage laissées pour plus tard et les commandes à lancer sur le serveur.

Le module 5S peut aussi être ajouté plus tard : relancer `make wizard` et coller la clé à l'étape « Modules » ; il
crée ses bases et son compte, puis déploie de lui-même.

## 3. Premier démarrage dans l'application

À la première connexion avec le compte administrateur, l'assistant `/setup` guide la déclaration de :
l'annuaire (LDAPS, certificat, compte de service), le premier serveur de fichiers (compte, partages trouvés),
les identités autorisées à se connecter et les administrateurs, puis les premiers dossiers gouvernés. À la fin du
parcours, le worker de l'installation est déclaré dans Réglages › Infrastructure › Workers : son agent y est surveillé
(santé, version, portée). Les travaux et les contrôles de santé passent par la file, avec ou sans cette déclaration.

Ensuite, dans Administration › Réglages : Réseau et DNS (serveurs DNS de chaque domaine), Infrastructure (workers,
planifications), Politique de nommage des groupes AD, Gouvernance (durées et motif
des demandes, groupes « ouverts à tous » de l'entreprise), Sessions (durées, échecs de connexion), Notifications
(serveur SMTP, e-mails envoyés, bandeau de maintenance : voir [notifications.md](notifications.md)), Extensions
(syslog, Splunk, Centreon).

## 4. Mises à jour

```bash
git pull
make deploy
```

`make deploy` (scripts/deploy.sh) :

1. crée les jetons des services et les secrets qui manquent ;
2. rejoue tous les paquets SQL avec le compte de migration, dans l'ordre du wizard (tous rejouables ; les vues sont
   supprimées puis recréées) ;
3. étiquette les images en service `rollback-<date>` (en natif : le code en service devient `<service>.previous`) ;
4. reconstruit et recrée les services (core, worker, auth, l'interface en conteneurs, le module 5S s'il est
   installé) ; en hybride et sans conteneur, installe l'interface sous httpd, ici ou sur l'annexe, et ouvre le pare-feu ;
5. attend que les services soient sains.

Il refuse de redémarrer pendant un parcours du scanner 5S (`FORCE=1 make deploy` pour passer outre).

Un nouveau paquet SQL va dans `wizard-ui/backend/app/sql/schema/` (ou `views/`, `indexes/`, `logging/`) : `make deploy`
le prend de lui-même. Il doit pouvoir être rejoué sans erreur, y compris après les paquets suivants.

**Retour arrière** : la fin de `make deploy` affiche les commandes pour relancer les images
`rollback-<date>`. Les paquets SQL ne se défont pas : ils ne font qu'ajouter.

## 5. Sauvegarde et restauration

```bash
make backup                                                     # backups/<date> : tout ce qu'une restauration demande
B2S_BACKUP_PASSPHRASE_FILE=/root/b2s-backup.pass make backup     # secrets et configuration chiffrés
CONFIRM=yes make restore FROM=backups/<date>                    # restaure, redéploie et vérifie
```

La sauvegarde contient les bases, `.env`, les certificats, les secrets **dont la clé `b2s_master_key`** (sans elle,
les mots de passe stockés d'une base restaurée sont illisibles) et l'inventaire 5S. Elle doit donc quitter le
serveur chiffrée. Contenu, sauvegarde de chaque nuit et restauration : [exploitation.md](exploitation.md).

## 5 bis. Désinstaller

```bash
make uninstall                       # dit ce qui serait retiré, sans rien toucher
CONFIRM=yes make uninstall           # retire BornToShare de ce serveur
CONFIRM=yes PURGE=1 make uninstall   # et aussi les secrets, les données de Valkey, les images, les comptes système
```

Retirés : les services (conteneurs ou unités systemd `b2s-*`), le code (`/opt/borntoshare/app`), l'interface web
(service `b2s-web`, vhost `borntoshare.conf`, `/opt/borntoshare/web`, sur ce serveur ou sur l'annexe par SSH) et
les règles de pare-feu ouvertes à l'annexe. **Jamais les bases** : la commande affiche le SQL pour les supprimer.
Sans `PURGE=1`, les secrets restent, dont `b2s_master_key` : sans elle, les mots de passe chiffrés dans la base ne
sont plus lisibles. `make deploy` (ou `make wizard`) réinstalle ensuite sur les mêmes bases.

## 6. Vérifier

```bash
make ps              # tous les services « healthy » : /health vérifie la base et Valkey (core), Valkey (auth),
                     # Valkey et les processus Dramatiq (worker) ; un service « unhealthy » dit pourquoi dans /health
make logs-core-service
```

Les mêmes commandes dans tous les modes (`b2s-ctl ps`, `b2s-ctl logs`, `b2s-ctl restart` avec le RPM) : sans
conteneur, elles passent par systemd (`borntoshare.target`, unités `b2s-*` : `make logs-core`). Au redémarrage du
serveur, tout repart seul : `borntoshare.target` sans conteneur ; en conteneurs et en hybride, `make deploy` active
`podman-restart.service` et le linger du compte (avec `sudo`, sinon il affiche la commande à lancer).

Dans l'application : Réglages › Infrastructure (bases, file, workers, composants), et Supervision.
Tests de bout en bout sur un AD de test : [ad-lab.md](ad-lab.md).
