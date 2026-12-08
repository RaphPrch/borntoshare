# wizard-ui

Installe BornToShare, **une seule fois**, avant le premier démarrage. Il crée :
- les bases de l'application et de son journal d'audit, avec le compte SQL de l'application ;
- le premier administrateur ;
- la licence ;
- la base du module 5S et son compte, quand la licence ouvre ce module ;
- la façon d'installer (conteneurs, hybride, sans conteneur) et l'emplacement de chaque composant, écrits dans `.env`.

Puis il déploie de lui-même et s'arrête : les mises à jour passent par `make deploy`.

| | |
|---|---|
| Image | `b2s-wizard-ui` (Python 3.14, FastAPI ; page statique `backend/app/static`), lancée en root du conteneur (voir Sécurité) |
| Sans Podman | `make wizard-binary` → `dist/b2s-wizard`, un seul exécutable ; sinon un environnement Python (`scripts/wizard-native.sh`) |
| Port | 8080, **publié** (`WIZARD_PORT`) le temps de l'installation |
| Profil | `wizard` : ne démarre pas avec `make up` |
| Appelle | PostgreSQL (compte d'installation saisi à l'écran, jamais enregistré) |
| Outil des scripts | `python -m backend.app.db_tool` (ou `b2s-wizard db`) : paquets SQL de `make deploy`, mot de passe provisoire de `make reset-admin`, version du serveur pour `make backup` ; aucun client PostgreSQL |

## Utilisation

```bash
make wizard          # lit les prérequis du serveur, affiche le lien http://<hôte>:8080/?token=…
# … les étapes du wizard : .env, make deploy et l'arrêt du wizard suivent d'eux-mêmes
```

Le mot de passe de l'administrateur est provisoire : il le change à sa première connexion. Perdu plus tard,
`make reset-admin` (sur le serveur, `ACCOUNT=` pour un autre compte local) en pose un nouveau, provisoire lui aussi.

`make wizard` lance aussi `scripts/after-wizard.sh` sur l'hôte (le wizard, dans son conteneur, ne peut pas lancer
podman). Quand l'installation réussit, le wizard écrit `secrets/.installed` (les lignes de `.env`, aucun mot de
passe) ; le script les ajoute à `.env`, lance `scripts/deploy.sh`, écrit sa progression dans
`secrets/.deploy-status` (affichée par la dernière étape, `GET /api/deploy`), puis arrête le wizard trois minutes
après la fin. Sans installation, il s'arrête avec le wizard.

Le wizard s'ouvre sur la façon d'installer, puis n'affiche que les étapes utiles à ce choix :

| Étape | Ce qui est demandé |
|---|---|
| Prérequis | **Où tourne chaque composant** (ce serveur par défaut ; l'interface web ici ou sur un serveur annexe en hybride et sans conteneur), puis ce que le serveur offre (`scripts/host-check.sh`). Serveur annexe : nom, IP, SSH ou paquet, « Vérifier l'annexe » ; refusé s'il s'agit de ce serveur |
| Serveur PostgreSQL | Adresse, port et compte d'installation (`b2s_admin` ou `postgres`) : connexion, version, droits, `citext`, bases présentes. en conteneurs et en hybride, une base sur ce serveur se donne par `host.containers.internal` (`localhost` et l'adresse du serveur refusés) |
| Bases et comptes SQL | `DB_NAME`, `LOGGING_DB_NAME`, comptes de l'application (`DB_USER`) et des migrations (`DB_MIGRATE_USER`) ; une base qui a déjà des tables est gardée sur confirmation |
| Interface | En conteneurs : adresse publique et port publié. Sinon : nom d'hôte, port HTTPS, certificat et clé |
| Réseau entre les serveurs | (annexe) ce serveur vu de l'annexe, ports de l'authentification, du core et du 5S, « Vérifier depuis l'annexe » |
| Modules | Gouvernance des accès (incluse), 5S (clé de licence vérifiée hors ligne, `FIVES_DB_NAME`, `FIVES_DB_USER`, inventaire sur ce serveur ou sur le serveur de la base), messagerie, syslog. 5S seul : la gouvernance reste éteinte (aucune demande d'accès, rien créé dans l'annuaire) ; elle se rallume dans Réglages › Fonctionnalités |
| Messagerie, Syslog | (si choisis) serveur et envoi de test ; « Passer » les laisse aux Réglages avancés |
| Administrateur | Identifiant, e-mail (facultatif) et mot de passe **provisoire** du premier compte local : il est à changer à la première connexion |
| Ce qui va être installé | Récapitulatif serveur par serveur |
| Préparer, puis Déployer | Le résultat de chaque action, puis les phases de `make deploy` suivies en direct |

![Prérequis : où tourne chaque composant](../docs/img/wizard-prerequis.png)

Les champs partent des noms déjà dans `.env` (`podman-compose.yml` les passe au wizard). Seul le mot de passe
du compte d'installation PostgreSQL se saisit : il sert à créer les bases et les comptes, jamais enregistré.

## Comptes SQL

Un compte par usage, avec le minimum de droits ; leurs mots de passe (40 caractères) sont générés par le wizard
et écrits dans `secrets/` (`SECRETS_DIR`, fichiers 0600), jamais affichés. `make deploy` en fait des secrets
podman et supprime les fichiers.

| Compte | Droits | Utilisé par |
|---|---|---|
| `b2s_migrate` (`DB_MIGRATE_USER`) | schéma et données sur toutes les bases | le wizard (paquets SQL), `make deploy`, `make backup` |
| `b2s_core` (`DB_USER`) | lecture et écriture sur `DB_NAME` ; ajout, lecture et purge sur `LOGGING_DB_NAME` | core-service |
| `b2s_fives` (`FIVES_DB_USER`) | lecture et écriture sur la base du module | fives-service, fives-scanner |

Un compte qui existe déjà reçoit un nouveau mot de passe et exactement ces droits. La dernière étape vérifie que
chaque compte ouvre ses bases et que ceux de l'application ne peuvent pas modifier le schéma.

## API

| Route | Rôle |
|---|---|
| `GET /api/defaults` | Les noms de `.env` (serveur, bases, comptes, façon d'installer) |
| `GET /api/host-check`, `POST /api/host-check/refresh` | Les prérequis du serveur (`secrets/.host-check.json`), relus à la demande |
| `POST /api/annex/check` | Le serveur web annexe lu par SSH (rien n'y est installé) |
| `POST /api/server/check` | Connexion avec le compte administrateur : version, droits, `citext`, bases présentes |
| `POST /api/license/check` | La clé : client, échéance, modules (clés publiques de `license_keys.py`, les mêmes que core-service) |
| `POST /api/smtp/test`, `POST /api/syslog/test` | Un e-mail ou un message syslog de test |
| `POST /api/install` | Toutes les actions dans l'ordre ; s'arrête à la première erreur et dit laquelle |
| `GET /api/deploy` | Le déploiement automatique qui suit : en attente, en cours (sa phase), terminé ou arrêté |

## Paquets SQL

`backend/app/sql/` contient :
- `schema/` : tables et contraintes, numérotées ;
- `views/` ;
- `indexes/` ;
- `logging/` : la base d'audit.

`migrations_runner.py` les applique dans l'ordre des noms.

`scripts/deploy.sh` rejoue tous les paquets à chaque mise à jour, dans le même ordre : un paquet doit donc pouvoir
être appliqué plusieurs fois. Les vues sont supprimées puis recréées à chaque rejeu.

Les tables du module 5S sont dans `sql/fives/` (base `b2s_fives`), appliquées par le compte de migration (wizard,
`make deploy`) : fives-service vérifie seulement qu'elles existent. Son inventaire est dans DuckDB (fives-analytics).

## Données

Le wizard ne crée que la structure et le premier administrateur, sans aucune donnée de démonstration. Il peut
être relancé sur des bases existantes : elles sont conservées et chaque paquet SQL s'applique à nouveau. Un compte
SQL qui existe déjà reçoit un nouveau mot de passe généré.

## Sécurité

- Le mot de passe du compte d'installation PostgreSQL reste dans la page le temps de l'installation : ni sur disque, ni dans
  les journaux.
- Les mots de passe des comptes ne quittent pas le serveur : générés, écrits dans `secrets/` (0600), jamais affichés.
- Le wizard n'écrit pas `.env` lui-même : `scripts/after-wizard.sh`, sur l'hôte, y ajoute ses lignes (des noms seulement).
- Le conteneur tourne en root pour que les fichiers de `secrets/` appartiennent à l'utilisateur de l'hôte (podman
  sans privilèges : root du conteneur = cet utilisateur).
- Il ne répond qu'à qui a son lien (jeton de `secrets/.wizard-token`, puis un cookie HttpOnly) : sans lui, rien
  d'autre que `/health`.
- Il ne reste pas exposé : arrêté de lui-même après le déploiement (sinon `make wizard-down`), son jeton retiré.

## Outil de base de données des scripts

La base est externe : ni le serveur de BornToShare ni ses scripts n'ont de client PostgreSQL (plus d'image
`postgres:17`). Le travail des scripts sur la base passe par `backend/app/db_tool.py`, le même code que le wizard
(`migrations_runner.py` : mêmes fichiers, même ordre, une transaction par base) :

```text
python -m backend.app.db_tool --host H [--port P] --user U --password-file F COMMANDE
  packs BASE main|logging|fives…     paquets SQL (make deploy)            [--sql-dir DIR]
  scalar BASE                        première valeur de la requête lue sur l'entrée standard
  server-version [BASE]              version du serveur (make backup : pg_dump assez récent ?)
  reset-password BASE COMPTE         mot de passe provisoire lu sur l'entrée standard (make reset-admin)
```

Le mot de passe est lu dans un fichier (secret podman monté, ou `/etc/borntoshare/secrets`), jamais en argument.
`scripts/lib.sh` (`b2s_dbtool`) le lance dans l'image du wizard (conteneurs, hybride) ou avec son environnement
Python sur l'hôte (sans conteneur : `.wizard-venv`, depuis le kit hors ligne quand il est là, ou `b2s-wizard db`).
