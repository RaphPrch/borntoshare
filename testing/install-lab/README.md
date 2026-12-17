# Labo d'installation (tests du wizard)

Joue une vraie installation de BornToShare (`make wizard`, l'API du wizard, puis `scripts/after-wizard.sh` et
`scripts/deploy.sh`) sur des **hôtes simulés** : un conteneur par machine, avec son nom d'hôte, son adresse, son
propre Podman et ses volumes, sur un réseau isolé **sans accès Internet**. Rien de ce dossier ne fait partie d'une
installation.

```bash
testing/install-lab/lab.sh run containers   # lab-db + lab-app (tout en conteneurs)
testing/install-lab/lab.sh run hybrid       # lab-db + lab-app + lab-web (interface sur un serveur annexe, par SSH)
testing/install-lab/lab.sh run faults       # installation hybride puis pannes une à une (message attendu, puis reprise)
testing/install-lab/lab.sh run native       # lab-db + lab-app en natif (systemd), essai partiel, accès Internet (pip, npm)
testing/install-lab/lab.sh run restore      # installation, make backup, perte du serveur et des bases, make restore
testing/install-lab/lab.sh run offline      # lab-db + lab-app SANS Internet : bundle hors ligne (install.sh, RPM, b2s-ctl), natif
testing/install-lab/lab.sh run allinone     # un seul serveur SANS Internet : PostgreSQL 17 et le bundle hors ligne sur lab-app
testing/install-lab/lab.sh run worker       # le worker sur lab-worker (conteneur), Valkey en TLS, clé et sudo depuis un mot de passe
testing/install-lab/lab.sh run worker-native  # le même, sans conteneur (services systemd sur lab-worker)
testing/install-lab/lab.sh run fives-remote # le module 5S sur lab-fives (licence et module comme pour « fives »)
testing/install-lab/lab.sh run core         # le wizard sur lab-pilot, le serveur BornToShare (lab-app) installé par SSH
B2S_LAB_KEEP=1 …                            # les hôtes restent après les contrôles (diagnostic), puis lab.sh down <scénario>
B2S_LAB_DRIVE=api testing/install-lab/lab.sh run containers   # le wizard par son API au lieu de ses écrans
testing/install-lab/lab.sh report           # synthèse par mode
testing/install-lab/lab.sh down hybrid      # nettoyage après une interruption
```

Un scénario crée son environnement, installe, vérifie, puis détruit tout (conteneurs, réseau, stockage, mots de
passe et clé SSH de l'exécution) et vérifie qu'il ne reste rien. Le rapport, la configuration générée (secrets
masqués) et le journal du déploiement restent dans `~/.cache/b2s-install-lab/runs/<date>-<scénario>/`
(`B2S_LAB_CACHE` pour un autre dossier).

| Hôte | Rôle | Image |
|---|---|---|
| `lab-db` | PostgreSQL 17, mot de passe de postgres propre à l'exécution | `postgres:17` |
| `lab-app` | serveur BornToShare : Podman imbriqué, `podman-compose`, `make` | `Containerfile.app-host` |
| `lab-app` (natif) | systemd, Python 3.14, Valkey du système, Node.js 26 + npm, httpd, gcc et krb5 pour le worker | `Containerfile.native-host` |
| `lab-app` (hors ligne) | systemd et les seuls paquets de la distribution (Python 3.14, Valkey, httpd, krb5, samba-client) ; ni Node.js, ni npm, ni compilateur, ni client PostgreSQL ; réseau interne sans Internet | `Containerfile.offline-host` |
| `lab-app` (un seul serveur) | l'hôte hors ligne, plus PostgreSQL 17 installé d'avance (paquets PGDG `postgresql17-server` et `-contrib`) | `Containerfile.allinone-host` |
| `lab-web` | serveur web annexe (hybride) : systemd, httpd + mod_ssl, Node.js 26, sshd, compte `labdeploy` (sudo) | `Containerfile.web-host` |
| contrôleur | joue le wizard par ses écrans (ou son API) et le premier parcours dans un navigateur (Playwright) | `localhost/b2s-pw` |

Les images produit sont celles du dépôt (`localhost/b2s-*:latest`) : archivées une fois (`lab.sh images`), puis
chargées dans chaque hôte ; rien n'est construit dans le labo (`podman-compose-lab` ignore `build`). Le code
déployé est celui de la copie de travail, fichiers suivis et indexés (`git stash create`, sinon `HEAD`), donné dans le rapport.

Contrôles : prérequis, base vérifiée, installation, phases du déploiement, `.env` complété, secrets podman,
images en service, healthchecks, connectivité (core → base, Valkey, auth, worker ; annexe → API), bases
initialisées, page de connexion et première connexion, premier démarrage (`/setup`, ci-dessous), en hybride le vhost, le certificat et les unités systemd de
l'annexe ; puis une deuxième installation (`make deploy`), un redémarrage, une panne de la base et son retour.

Pannes (`faults`) : DNS faux et port fermé au Wizard, base arrêtée pendant un déploiement, Valkey et worker
arrêtés, image absente sans registre, annexe injoignable, clé SSH inconnue, compte sans sudo, clé d'hôte changée,
certificat introuvable, `.env` incomplet ; chacune doit échouer avec sa cause, puis `make deploy` reprend.

Hors ligne (`offline`) : le bundle (`B2S_LAB_BUNDLE=<fichier>`, sinon construit depuis la copie de travail par
`packaging/offline/build-kit.sh`, ce qui demande Internet sur la machine du labo) est copié sur `lab-app`, puis
installé et contrôlé par `packaging/offline/smoke.sh`, les mêmes étapes que la CI : `install.sh --mode native
--no-system-packages` (le RPM depuis le seul dépôt du bundle), `b2s-ctl init --db-host lab-db`, puis le kit. Le wizard
et le déploiement suivent comme en natif. Contrôles en plus : aucun accès
Internet, environnements Python et Kerberos venus du kit, interface servie par le Node.js du kit, paquets SQL sans
client PostgreSQL, `make backup` qui laisse les bases au serveur PostgreSQL, `make reset-admin` sans conteneur.

Un seul serveur (`allinone`) : comme `offline`, mais sans `lab-db`. PostgreSQL 17 est déjà installé sur `lab-app`
(comme le client le fait avant BornToShare, depuis ses dépôts), puis préparé par `scripts/db/prepare-postgres.sh`
apporté par le RPM (`127.0.0.1`, compte `b2s_admin`) ; `b2s-ctl init --db-host localhost`, le wizard sur `localhost`
avec ce compte, le déploiement et les contrôles du natif. Contrôles en plus : PostgreSQL actif sur le même serveur,
`DB_HOST=localhost`, et `make backup` qui prend les bases avec le `pg_dump` du serveur.

Premier démarrage : après la première connexion, le contrôleur joue `/setup` comme un administrateur, en français :
modules (gouvernance), une zone (« Zone du labo »), annuaire et serveur de fichiers laissés pour plus tard (comptes
locaux ; le labo n'a ni AD ni serveur de fichiers), « BornToShare est prêt », puis le tableau de bord, qui ne renvoie
plus vers `/setup`. Le labo vérifie ensuite la zone en base. Captures dans `runs/<…>/screens/`. Pas pour `faults`,
`upgrade` ni le module 5S ; `B2S_LAB_FIRST_SETUP=0` s'arrête à la première connexion.

Dans GitHub Actions : workflow **Install lab** (`.github/workflows/install-lab.yml`), lancé à la main avec le
scénario à jouer ; le rapport, la configuration masquée et les captures sont joints à l'exécution.

Restauration (`restore`) : un mot de passe chiffré en base, `make backup` (manifeste, droits, sauvegarde altérée
refusée), puis BornToShare purgé, `.env` retiré et bases vidées ; `make restore` sans puis avec `CONFIRM=yes` doit
rendre `.env`, les secrets, les données, l'interface, et relire le mot de passe avec la clé restaurée. `lab-app` n'a
pas de client PostgreSQL : `make backup` laisse les bases au serveur, et le labo joue son administrateur (`pg_dump`
puis `psql` sur `lab-db`, au même moment).

Limites : le natif est un essai partiel (un conteneur avec systemd n'est pas un serveur) ; SELinux et firewalld ne
sont actifs dans aucun hôte simulé : à valider sur une vraie VM.
