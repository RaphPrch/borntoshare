# Architecture

## Composants

| Conteneur | Image | Port | Réseaux | Rôle |
|---|---|---|---|---|
| frontend-service | `b2s-frontend-service` (Node, SvelteKit adapter-node) | 3000, **publié** | app | Interface et BFF : toutes les requêtes du navigateur passent par lui |
| auth-service | `b2s-auth-service` (Python, FastAPI) | 8000, interne | app, jobs | Connexion : comptes locaux, AD (LDAP/LDAPS), SSO Keycloak (OIDC) ; sessions dans Valkey |
| core-service | `b2s-core-service` (Python, FastAPI) | 8000, interne | app, data, jobs | API métier, gouvernance, audit, coffre des secrets, planificateur ; publie les travaux |
| capsule-runner | `b2s-capsule-runner` (Python, Dramatiq + agent) | 8443 ou 8080, interne | app, jobs | Worker : exécute toutes les actions sur l'AD, les serveurs de fichiers et le DFS |
| valkey | `valkey/valkey:9.2` (Valkey) | 6379, interne | jobs | File des travaux (base 2) et sessions (base 1), persistée (AOF) |
| wizard-ui | sur l'hôte, jamais en conteneur (Python, FastAPI) | 8080, **publié** le temps de l'installation | — | Crée les bases et les comptes (application, audit, module 5S), applique les paquets SQL, crée le premier administrateur, enregistre la licence |
| fives-service | `b2s-fives-service` (Python, FastAPI) | 8000, interne | app, data | Module 5S (sous licence, profil `fives`) : API `/modules/fives/*` derrière le BFF |
| fives-scanner | `b2s-fives-scanner` (Python) | aucun | app, data | Module 5S : parcourt les dossiers sur leurs serveurs Windows (WinRM), déplace doublons et archives |
| fives-analytics | `b2s-fives-service` (même image) | 8460, interne | data | Module 5S : l'inventaire dans DuckDB, seul processus du fichier ; sur ce serveur (profil `fives-analytics-local`) ou sur le serveur de la base, en HTTPS |
| mailpit | `axllent/mailpit` | 1025 interne, 8025 publié | app | Laboratoire seulement (profil `mail`) : reçoit les e-mails sans les envoyer |
| PostgreSQL 17 | externe | 5432 | — | Bases `borntoshare` (données), `borntoshare_logging` (audit chaîné), `b2s_fives` (module 5S) |

Le worker est le **seul** conteneur qui modifie l'AD, et le seul avec le scanner du module 5S à agir sur les
serveurs. core-service ne parle jamais à l'AD : il publie un travail, le worker l'exécute avec le compte de service
du serveur ou de l'annuaire, puis rend le résultat à core-service par son API interne.

Détail du module 5S : [module-5s.md](module-5s.md).

## Réseaux Podman

```mermaid
flowchart TB
  subgraph host[Hôte Linux Podman]
    subgraph app[b2s-app]
      front[frontend-service :3000]
      auth[auth-service :8000]
      core[core-service :8000]
      worker[capsule-runner :8443/8080]
      wizard[wizard-ui :8080]
    end
    subgraph jobs[b2s-jobs · interne]
      valkey[(valkey :6379)]
    end
    subgraph data[b2s-data · interne]
    end
  end
  browser([Navigateurs]) -- 3000 --> front
  admin([Poste d'installation]) -. 8080 le temps du wizard .-> wizard
  front --> auth & core
  core & auth & worker --> valkey
  worker --> core
  core --> worker
  core & wizard --> postgres[(PostgreSQL :5432)]
  worker --> ad[[AD, serveurs, DFS]]
  auth --> ad
  auth --> kc[[Keycloak]]
```

- `b2s-app` : réseau des services ; c'est par lui que les conteneurs sortent vers l'extérieur (PostgreSQL, AD, Keycloak).
- `b2s-jobs` (interne, sans sortie) : Valkey n'est joignable que par auth-service, core-service et capsule-runner.
- `b2s-data` (interne) : réservé aux échanges avec une base hébergée dans un conteneur sur le même hôte.

## Flux entre conteneurs

| De | Vers | Port | Contenu | Authentification |
|---|---|---|---|---|
| Navigateur | frontend-service | 3000 (HTTPS via le proxy) | Pages, `/api/*` du BFF | Cookie de session signé |
| frontend-service | auth-service | 8000 | Connexion, session, SSO | Jeton interne |
| frontend-service | core-service | 8000 `/api` | Toutes les routes métier | Jeton de l'interface (`B2S_TOKEN_FRONTEND`) + identité signée de l'utilisateur |
| core-service | Valkey | 6379 base 2 | Publication des travaux (Dramatiq) | Mot de passe Valkey |
| auth-service | Valkey | 6379 base 1 | Sessions | Mot de passe Valkey |
| capsule-runner | Valkey | 6379 base 2 | Lecture des travaux | Mot de passe Valkey |
| capsule-runner | core-service | 8000 `/api/internal/*` | Début et fin de travail, résolution d'un secret, DNS des domaines | Jeton du worker (`B2S_TOKEN_CAPSULE`), limité à ses routes |
| core-service | capsule-runner | 8443 (HTTPS) ou 8080 | Agent : santé du worker | Preuve dérivée de `INTERNAL_TOKEN` |
| core-service, wizard-ui | PostgreSQL | 5432 | Données et audit | Compte SQL de l'application |
| fives-service, fives-scanner | PostgreSQL | 5432 | Base du module 5S | Compte SQL `b2s_fives` |
| fives-service, fives-scanner | core-service | 8000 `/api/internal/*` | Dossiers, comptes, résultats des mesures | Jeton du module (`B2S_TOKEN_FIVES`), limité à ses routes |
| fives-service, fives-scanner | fives-analytics | 8460 (HTTPS hors de ce serveur) | Inventaire DuckDB | Jeton `b2s_analytics_token` |

## Flux à ouvrir vers l'extérieur

L'hôte BornToShare doit pouvoir joindre :

| Destination | Port | Protocole | Utilisé par | Pour |
|---|---|---|---|---|
| PostgreSQL | 5432/TCP | PostgreSQL (SCRAM-SHA-256) | core-service, wizard-ui | Données et journal d'audit |
| Contrôleurs de domaine | 636/TCP | LDAPS | worker, auth-service | Annuaire : lecture, groupes, membres ; connexion des utilisateurs |
| Contrôleurs de domaine | 389/TCP | LDAP | worker (découverte) | Lecture du rootDSE ; le bind simple en clair est refusé par un AD durci |
| Contrôleurs de domaine | 88/TCP+UDP | Kerberos | worker, fives-scanner | Tickets pour WinRM, test Kerberos |
| Serveurs DNS des domaines | 53/TCP+UDP | DNS | worker | Résolution des serveurs (Réglages › Réseau et DNS) |
| Serveurs de fichiers | 445/TCP | SMB 3 | worker | Partages, dossiers, ACL NTFS, création et suppression de partages, droits des fichiers sensibles |
| Serveurs de fichiers Windows | 5985/TCP | WinRM (HTTP, message chiffré par Kerberos) | worker, fives-scanner | Mesures, sensibilité, quotas FSRM, module 5S |
| Serveurs racine DFS et contrôleurs | 445/TCP | SMB + RPC netdfs | worker | Lecture des espaces de noms, référencements, dossiers DFS |
| Keycloak (si SSO) | 443/TCP | HTTPS OIDC | auth-service, navigateurs | Connexion SSO |
| Serveur SMTP | 587/TCP (ou 465) | SMTP STARTTLS (ou TLS) | core-service | E-mails ([notifications.md](notifications.md)) |

Ouvert vers l'hôte : 3000/TCP (ou 443 via un proxy inverse) pour les utilisateurs ; 8080/TCP pour le wizard,
seulement pendant l'installation. Rien d'autre n'est publié.

```mermaid
flowchart LR
  users([Utilisateurs]) -- 443/3000 --> host[Hôte BornToShare]
  host -- 5432 --> db[(PostgreSQL)]
  host -- 636, 389, 88, 53 --> dc[Contrôleurs de domaine]
  host -- 445, 5985 --> fs[Serveurs de fichiers]
  host -- 445 --> dfs[Serveurs racine DFS]
  host -- 443 --> kc[Keycloak]
  host -- 587 --> smtp[Serveur SMTP]
```

## Données

- `borntoshare` : zones, annuaires, serveurs, dossiers, profils d'accès (groupes AD), demandes, travaux
  (`provisioning_jobs`), planifications (`infra_schedules`), secrets chiffrés (`secret_items`), alertes.
- `borntoshare_logging` : `audit_event`, chaîné par hachage (`hash_prev`, `hash_current`) ; une ligne ne se
  réécrit jamais.
- Valkey : file des travaux et sessions ; un redémarrage ne perd ni l'une ni les autres (AOF).

- `b2s_fives` (module 5S) : file des parcours, réglages, quarantaine ; l'inventaire (fichiers, empreintes,
  historiques) est dans DuckDB, tenu par fives-analytics.

Les paquets SQL sont dans `wizard-ui/backend/app/sql` (`schema`, `views`, `indexes`, `logging`, `fives`). Le wizard
les applique tous à l'installation, et `make deploy` les rejoue tous à chaque mise à jour (les vues sont supprimées
puis recréées) : chaque paquet doit donc pouvoir être appliqué plusieurs fois.

## Sur un ou plusieurs serveurs

Le wizard dit où tourne chaque composant ; par défaut tout est sur ce serveur, et plusieurs composants peuvent
partager un même serveur.

| Composant | Où | Comment |
|---|---|---|
| Authentification, core, Valkey | ce serveur, ou un **autre serveur** que celui du wizard | toujours ensemble ; sur un autre serveur, le wizard (sur un poste de pilotage) prépare l'installation, l'y envoie par SSH et l'y déploie (`scripts/remote/push-install.sh`) : ce serveur est ensuite autonome (sauvegardes, mises à jour), le poste ne garde que `.env` et la clé du déploiement |
| Worker | ce serveur, ou un **autre serveur** (près des contrôleurs de domaine et des serveurs de fichiers) | installé par SSH dans le même mode (conteneur Podman, ou Python et systemd) ; il joint ici le core (8102) et Valkey (6380 en TLS, ou 6379), ouverts à son adresse seulement, avec un compte Valkey limité à la file des travaux ; ce serveur joint son agent en HTTPS (8443). Il ne reçoit ni la clé maître, ni les mots de passe des bases |
| Interface web | ce serveur, ou un **serveur web annexe** (hybride, sans conteneur) | installée par SSH ou par un paquet à copier ; les ports de l'authentification, du core et du 5S (8101, 8102, 8105) sont publiés ici et ouverts à l'adresse de l'annexe seulement |
| Bases PostgreSQL | un serveur à part, ou ce serveur | un autre serveur par son nom ou son adresse ; ce serveur par `host.containers.internal` en conteneurs et en hybride (ni `localhost` ni son adresse ne le joignent depuis un conteneur Podman sans root) |
| Module 5S (API, scanner, et l'inventaire quand il n'a pas son serveur) | avec le core, ou un **autre serveur** | ensemble, installés par SSH dans le même mode (`scripts/fives/`) ; ses paquets SQL joués depuis le serveur BornToShare ; il joint le core (8102, ouvert à son adresse) et la base ; son API (8105) est ouverte au serveur BornToShare et à l'annexe seulement ; il ne reçoit que ses secrets (son compte SQL, le jeton de son inventaire, son jeton de service) |
| Inventaire 5S (fives-analytics, DuckDB) | avec le module, ou un **serveur à lui** | sur son serveur : sans conteneur (unité `b2s-fives-analytics`), installé par SSH (`scripts/fives/push-fives.sh analytics`), HTTPS sur 8460 avec l'autorité de l'installation, ouvert au module et au lac seulement ; son dossier choisi dans le wizard, l'espace libre vérifié |
| Lac Parquet 5S (export quotidien) | aucun, ou un **serveur à lui** (l'inventaire sur le sien) | sans conteneur (unité `b2s-lake`, `python -m app.lake worker`), installé par SSH (`scripts/fives/push-fives.sh lake`) ; un dossier local (`B2S_LAKE_URI=file://…`), l'espace libre vérifié ; il lit l'inventaire, la base du module et le core (8102, ouvert à son adresse) |

**Exemple, chaque rôle sur son serveur, sans conteneur** (installation depuis le RPM) :

| Serveur | Ce qu'il porte | Ce qu'il faut y préparer |
|---|---|---|
| Serveur BornToShare (EL 9 ou 10) | le wizard (lancé là par `b2s-ctl setup`), authentification, core, Valkey, interface (httpd), module 5S | le bundle hors ligne (`install.sh --mode native`) ; 4 Go de RAM, 8 avec le 5S |
| Serveur du worker | le worker (`b2s-worker-agent`, `-jobs`, `-scans`), installé par SSH | le compte de déploiement ([installation.md](installation.md#compte-de-déploiement-sur-les-autres-serveurs)), Python 3.14, `krb5-workstation`, `samba-client`, l'heure synchronisée ; il doit joindre l'AD et les serveurs de fichiers |
| Serveur PostgreSQL | les bases | PostgreSQL 17 et `prepare-postgres.sh <adresse du serveur BornToShare>` ([installation.md](installation.md#serveur-postgresql)) |

Les noms des autres serveurs doivent se résoudre depuis le serveur BornToShare (DNS ou `/etc/hosts`), sinon on
donne leur adresse IP.

```mermaid
flowchart LR
  users([Navigateurs]) -- 443 --> web[Serveur annexe<br/>httpd + interface]
  web -- 8101, 8102, 8105 --> app[Ce serveur<br/>auth, core, Valkey, worker, 5S]
  app -- 5432 --> db[(Serveur de la base<br/>PostgreSQL + inventaire 5S)]
  app -- 8460 HTTPS --> db
```

## Travaux

Une action sur l'AD ou un serveur suit toujours le même chemin :

```mermaid
sequenceDiagram
  participant UI as Interface
  participant C as core-service
  participant R as Valkey
  participant W as capsule-runner
  participant X as AD / serveur
  UI->>C: action (ex. valider une demande)
  C->>C: contrôles, audit, ligne provisioning_jobs
  C->>R: travail (type, action, cible, référence du secret)
  R->>W: travail
  W->>C: début du travail, résolution du secret
  W->>X: LDAPS / SMB / RPC
  W->>C: fin (succès ou échec, code d'erreur)
  C->>C: audit, état, alertes
  C-->>UI: résultat
```

Le contrat des travaux (type, file, action par défaut) n'existe qu'une fois : `shared/b2s_common/job_contracts.py`,
partagé par core-service (qui publie, `app/jobs/b2s_job_contracts/actors.py`) et le worker (qui consomme,
`app/shared/b2s_job_contracts/actors.py`). Les règles de nommage Windows (`windows_names.py`) et le chargeur des
secrets (`secret_files.py`) sont dans le même paquet `b2s_common`, copié à côté de `app/` dans chaque image et chaque
installation sans conteneur. Un test vérifie que chaque action est déclarée partout où elle doit l'être.

## Planificateur

core-service exécute toutes les 30 s les tâches dues de `infra_schedules`. Un verrou consultatif PostgreSQL garantit qu'une
seule instance les lance.

| Tâche | Intervalle par défaut | Rôle |
|---|---|---|
| `health_check` | 5 min | Bases, file, workers, puis chaque annuaire et serveur depuis un worker ; secrets perdus |
| `data_sync` | 6 h | Instantanés d'annuaire, découverte des partages, dérive des ACL et des groupes |
| `access_expiry` | 15 min | Retire des groupes AD les accès arrivés à échéance |
| `dfs_read` | 6 h | Relit chaque espace de noms DFS |
| `policies` | 15 min | Applique les politiques (étiquettes, alertes, e-mails, tâches) aux dossiers qui y correspondent |

Un serveur qui ne répond plus n'est pas relancé en boucle : après 3 échecs de connexion de suite, les tâches
automatiques qui le visent attendent (voir [infrastructure.md](infrastructure.md#serveur-injoignable)).

Les intervalles se règlent dans Réglages › Infrastructure › Planification.
