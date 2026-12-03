# BornToShare

[![CI](https://github.com/RaphPrch/borntoshare/actions/workflows/ci.yml/badge.svg)](https://github.com/RaphPrch/borntoshare/actions/workflows/ci.yml)
[![CodeQL](https://github.com/RaphPrch/borntoshare/actions/workflows/codeql.yml/badge.svg)](https://github.com/RaphPrch/borntoshare/actions/workflows/codeql.yml)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/RaphPrch/borntoshare?include_prereleases)](https://github.com/RaphPrch/borntoshare/releases)

> **English summary** — BornToShare is a self-hosted access governance application for Windows file shares (SMB,
> DFS). Users request access to a folder, the folder's guardian approves it, and BornToShare applies it in Active
> Directory: group created in the zone's OU, member added, NTFS ACL set; access is removed when it ends or is revoked.
> Everything is recorded in a chained audit log. Agentless on file servers (LDAPS, Kerberos, SMB3, WinRM), installed
> with Podman, a hybrid setup or systemd. Documentation is in French.

BornToShare gouverne l'accès aux dossiers partagés Windows (SMB et DFS) à partir de l'Active Directory.
Un utilisateur demande un accès à un dossier, un gardien du dossier le valide, et BornToShare l'applique :
groupe AD créé dans l'OU de la zone, membre ajouté, ACL NTFS posée sur le dossier. À la fin de l'accès
ou à la révocation, le membre est retiré. Tout est tracé dans un journal d'audit chaîné.

Autour de ce cycle : la sensibilité des dossiers (secrets et données personnelles, et qui peut les ouvrir), la carte
d'exposition, des politiques automatiques, des e-mails aux gardiens et aux demandeurs, et, sous licence, le module 5S
qui mesure et range les partages. Chaque compte de service n'a que les droits dont il a besoin.

## Interface

Un menu ☰ en haut à gauche, en quatre sections (la page garde toute la largeur) : **Workspace** (Dashboard avec le Journal du jour,
Assistant pour poser des questions sur les dossiers et exporter les réponses, ou poser / retirer un tag : « Ajoute le tag
Confidentiel au dossier Finance », les dossiers visés sont listés et rien ne change avant « Appliquer » ; My Tasks, ce qui
attend chacun : demandes à décider, revues, alertes, recommandations, ses demandes à suivre), **Governance** (Storage Roots,
Access Management avec ses onglets Demandes, Revues et Explorateur, Governance Jobs, Policies), **Storage Intelligence** (Explorer, Inventory et Analytics du
module 5S ; Insights & Recommendations, le poste de pilotage de la data en onglets — vue d'ensemble, recommandations, topologie, exposition, rapports —, qui reste sans le module) et **Administration** (Storage
Endpoints, Zones, Identity & Users, Settings). Détail des écrans :
[frontend-service/README.md](frontend-service/README.md#écrans).

## Vue d'ensemble

```mermaid
flowchart LR
  user([Navigateur]) -- HTTPS 3000 --> front[frontend-service<br/>interface + BFF]
  front --> auth[auth-service<br/>connexion, sessions]
  front --> core[core-service<br/>API, gouvernance, planificateur]
  core -- travaux --> redis[(Redis)]
  redis --> worker[capsule-runner<br/>actions AD, SMB, DFS]
  worker -- API interne --> core
  core --> db[(PostgreSQL<br/>borntoshare + borntoshare_logging)]
  auth --> redis
  worker -- LDAPS, Kerberos, SMB, WinRM, DNS --> ad[[Active Directory<br/>serveurs de fichiers, DFS]]
  auth -- LDAPS --> ad
  front --> fives[fives-service<br/>module 5S]
  fives --> core
  scanner[fives-scanner] -- WinRM --> ad
  scanner --> core
  core -- SMTP --> mail[[Serveur SMTP]]
```

| Conteneur | Rôle | Documentation |
|---|---|---|
| frontend-service | Interface SvelteKit et BFF (seule entrée publique) | [frontend-service/README.md](frontend-service/README.md) |
| auth-service | Connexion (comptes locaux, AD, SSO Keycloak), sessions | [auth-service/README.md](auth-service/README.md) |
| core-service | Données, gouvernance, audit, coffre des secrets, planificateur | [core-service/README.md](core-service/README.md) |
| capsule-runner | Worker : toutes les actions sur l'AD et les serveurs | [capsule-runner/README.md](capsule-runner/README.md) |
| redis | File des travaux et sessions | [docs/architecture.md](docs/architecture.md) |
| wizard-ui | Installation (bases, administrateur, licence, module 5S), une seule fois | [wizard-ui/README.md](wizard-ui/README.md) |
| fives-service, fives-scanner, fives-analytics | Module 5S, sous licence, livré dans un dépôt privé à part : mesures, doublons, archives, scores ; l'inventaire dans DuckDB (fives-analytics) | [docs/module-5s.md](docs/module-5s.md) |
| mailpit | Laboratoire seulement : serveur SMTP de test (`make mail-up`) | [docs/notifications.md](docs/notifications.md) |

## Démarrer

1. Préparer un serveur PostgreSQL 17 (`scripts/db/prepare-postgres.sh`, ou à la main) et un hôte Linux :
   [docs/installation.md](docs/installation.md). La base peut être sur ce même serveur.
2. `cp .env.example .env && chmod 600 .env`, puis renseigner `INTERNAL_TOKEN`, `PRINCIPAL_SIGNING_KEY` et `DB_HOST` ;
   le wizard ajoute le reste.
3. `make wizard` : ouvrir le lien affiché. On choisit la façon d'installer (conteneurs, hybride, sans conteneur) et
   où tourne chaque composant ; le wizard crée les bases, les comptes SQL et le premier administrateur, puis
   déploie de lui-même et s'arrête.
4. À la première connexion, l'assistant de premier démarrage (`/setup`) déclare l'annuaire, le premier serveur
   de fichiers et les premiers dossiers.

| | |
|---|---|
| ![Choix de la façon d'installer](docs/img/wizard-modes.png) | ![Prérequis et emplacement de chaque composant](docs/img/wizard-prerequis.png) |

Mises à jour : `make deploy` (paquets SQL, point de retour, reconstruction). Voir [docs/installation.md](docs/installation.md)
et [docs/exploitation.md](docs/exploitation.md).

## Documentation

| Sujet | Fichier |
|---|---|
| Architecture, réseaux, flux à ouvrir | [docs/architecture.md](docs/architecture.md) |
| Installation, `.env`, wizard, mises à jour | [docs/installation.md](docs/installation.md) |
| Exploitation : sauvegarde et restauration, journaux, santé, jobs, dépannage | [docs/exploitation.md](docs/exploitation.md) |
| Sécurité : jetons, secrets, protocoles, conteneurs | [docs/securite.md](docs/securite.md) |
| **Droits minimums des comptes dans l'AD et sur les serveurs** | [docs/droits-ad.md](docs/droits-ad.md) |
| Provisionnement AD (groupes, OU, adoption, aperçu d'approbation) | [docs/provisionnement-ad.md](docs/provisionnement-ad.md) |
| Revues des accès (campagnes, retraits, preuve) | [docs/revue-des-acces.md](docs/revue-des-acces.md) |
| Sensibilité des dossiers et carte d'exposition | [docs/sensibilite.md](docs/sensibilite.md) |
| Notifications par e-mail (SMTP, Gmail, Mailpit) | [docs/notifications.md](docs/notifications.md) |
| Module 5S : écrans, installation depuis son dépôt | [docs/module-5s.md](docs/module-5s.md) |
| Infrastructure : santé, planifications, workers, serveur injoignable | [docs/infrastructure.md](docs/infrastructure.md) |
| SSO Keycloak | [docs/keycloak.md](docs/keycloak.md) |
| Governance Jobs : alertes, événements, jobs, santé | [docs/observability.md](docs/observability.md) |
| Pilote sur un AD Windows | [docs/pilote-windows.md](docs/pilote-windows.md) |
| AD de test et tests de bout en bout | [docs/ad-lab.md](docs/ad-lab.md) |
| Qualification de la V1 : lots, tests, limites connues | [docs/qualification-v1.md](docs/qualification-v1.md) |
| Signaler une faille | [SECURITY.md](SECURITY.md) |
| Règles de travail sur le code | [Agents.md](Agents.md) |

## Commandes

```text
make up | down | restart | ps | logs | logs-<service>
make deploy            mise à jour : paquets SQL, point de retour, reconstruction (FORCE=1 pendant une mesure 5S)
make backup            sauvegarde complète dans backups/<date> : bases, .env, secrets dont la clé des mots de passe
make restore           FROM=backups/<date> : contrôle ; CONFIRM=yes pour restaurer
make wizard            wizard d'installation (lien affiché) ; make wizard-down pour l'arrêter
make wizard-binary     le wizard en un seul exécutable (dist/b2s-wizard), sans Python ni Podman
make reset-admin       nouveau mot de passe provisoire pour l'administrateur local
make uninstall         dit ce qui serait retiré ; CONFIRM=yes pour désinstaller (jamais les bases)
make test              toutes les suites de tests, chacune dans l'image de son service
make ad-lab-up         AD de test pour les tests de bout en bout (jamais en production)
make mail-up           serveur de mails de test Mailpit, http://<hôte>:8025 (jamais en production)
make lint              contrôle du code Python des quatre services (Ruff, règles dans ruff.toml)
```

