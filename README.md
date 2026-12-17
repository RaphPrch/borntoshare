<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/img/logo-dark.svg">
    <img src="docs/img/logo-light.svg" alt="BornToShare" width="440">
  </picture>
</p>

<p align="center">
  <b>Gouvernance des accès aux partages Windows, pilotée par l'Active Directory.</b><br>
  <sub>Self-hosted access governance for Windows file shares: requests, guardian approval, AD groups and NTFS ACLs, chained audit.</sub>
</p>

<p align="center">
  <a href="https://github.com/RaphPrch/borntoshare/actions/workflows/ci.yml"><img src="https://github.com/RaphPrch/borntoshare/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/RaphPrch/borntoshare/actions/workflows/codeql.yml"><img src="https://github.com/RaphPrch/borntoshare/actions/workflows/codeql.yml/badge.svg" alt="CodeQL"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/RaphPrch/borntoshare?color=087f85" alt="Licence Apache-2.0"></a>
  <a href="docs/qualification-v1.md"><img src="https://img.shields.io/badge/statut-b%C3%AAta-78df35?labelColor=123b49" alt="Statut : bêta"></a>
</p>

<p align="center">
  <a href="https://github.com/RaphPrch/borntoshare/stargazers"><img src="https://img.shields.io/github/stars/RaphPrch/borntoshare?style=flat&color=079c9c" alt="Étoiles"></a>
  <a href="https://github.com/RaphPrch/borntoshare/graphs/commit-activity"><img src="https://img.shields.io/github/commit-activity/m/RaphPrch/borntoshare?label=commits&color=079c9c" alt="Activité des commits"></a>
  <a href="https://github.com/RaphPrch/borntoshare/commits/main"><img src="https://img.shields.io/github/last-commit/RaphPrch/borntoshare?color=079c9c" alt="Dernier commit"></a>
  <a href="https://github.com/RaphPrch/borntoshare/issues"><img src="https://img.shields.io/github/issues/RaphPrch/borntoshare?color=079c9c" alt="Issues"></a>
  <img src="https://img.shields.io/badge/Python-3.14-123b49?logo=python&logoColor=white" alt="Python 3.14">
  <img src="https://img.shields.io/badge/SvelteKit-5-123b49?logo=svelte&logoColor=white" alt="SvelteKit 5">
  <img src="https://img.shields.io/badge/PostgreSQL-17-123b49?logo=postgresql&logoColor=white" alt="PostgreSQL 17">
  <img src="https://img.shields.io/badge/Podman-rootless-123b49?logo=podman&logoColor=white" alt="Podman">
</p>

<p align="center">
  <a href="#démarrer">Démarrer</a> ·
  <a href="docs/installation.md">Installation</a> ·
  <a href="#documentation">Documentation</a> ·
  <a href="docs/architecture.md">Architecture</a> ·
  <a href="SECURITY.md">Sécurité</a> ·
  <a href="https://github.com/RaphPrch/borntoshare/issues">Signaler un problème</a>
</p>

> [!NOTE]
> **Bêta.** La V1 est qualifiée sur un Active Directory et des serveurs de fichiers Windows de laboratoire, et sur des
> installations simulées ([rapport de qualification](docs/qualification-v1.md)). Elle n'est pas encore éprouvée en production
> à grande échelle : vos retours sont les bienvenus.

## Pourquoi BornToShare

Sur un partage Windows, qui a accès à quoi, depuis quand, et qui l'a décidé ? BornToShare remplace les demandes par
e-mail et les groupes créés à la main par un cycle tracé de bout en bout :

1. un utilisateur **demande** un accès à un dossier ;
2. un **gardien** du dossier le valide, après avoir vu exactement ce qui va changer (groupe, ACL, risques) ;
3. BornToShare **l'applique** : groupe AD créé dans l'OU de la zone, membre ajouté, ACL NTFS posée ;
4. à la fin de l'accès ou à la **révocation**, le membre est retiré ;
5. tout est inscrit dans un **journal d'audit chaîné**, envoyé à votre SIEM si vous le souhaitez.

<details>
<summary><b>English summary</b></summary>

BornToShare is a self-hosted access governance application for Windows file shares (SMB, DFS). Users request access to a
folder, the folder's guardian approves it, and BornToShare applies it in Active Directory: group created in the zone's OU,
member added, NTFS ACL set; access is removed when it ends or is revoked. Everything is recorded in a chained audit log.
Agentless on file servers (LDAPS, Kerberos, SMB3, WinRM), installed with Podman, a hybrid setup or systemd, on PostgreSQL 17.
The documentation is in French.
</details>

## Fonctionnalités

| Domaine | Ce que fait BornToShare |
|---|---|
| **Demandes et décisions** | demande, validation par le gardien, aperçu de l'ACL avant décision, durées et prolongations, révocation |
| **Active Directory** | groupes créés dans une OU déléguée, nomenclature par zone, lecture paginée de l'annuaire, connexion AD, SSO Keycloak (OIDC) |
| **Serveurs de fichiers** | SMB 3, ACL NTFS, partages, DFS, quotas FSRM ; sans agent sur les serveurs (LDAPS, Kerberos, SMB, WinRM) |
| **Revues des accès** | campagnes, retraits, preuves exportables |
| **Sensibilité et exposition** | secrets et données personnelles repérés, qui peut les ouvrir, carte d'exposition |
| **Politiques** | étiquettes, alertes, e-mails et tâches appliqués d'eux-mêmes aux dossiers qui correspondent |
| **Audit et exploitation** | journal chaîné, syslog (RFC 5424, CEF, JSON), centre de diagnostic, jobs, sauvegarde et restauration |
| **Module 5S** (sous licence) | mesure et rangement des partages : doublons, âge des données, scores ; livré à part |

Chaque compte de service n'a que les droits dont il a besoin ([droits-ad.md](docs/droits-ad.md)), et chaque service
s'identifie auprès du core par son propre jeton ([securite.md](docs/securite.md)).

## Aperçu

| | |
|---|---|
| ![Une demande d'accès et ce que fera sa validation](docs/img/app-demande-apercu.png) | ![Un dossier gouverné : ACL, gardiens, demandes](docs/img/app-dossiers.png) |
| <sub>Une demande : ce que fera la validation, avant de décider</sub> | <sub>Un dossier gouverné sur son serveur : ACL conforme, gardiens, demandes</sub> |
| ![Le choix de la façon d'installer](docs/img/wizard-modes.png) | ![Prérequis : où tourne chaque composant](docs/img/wizard-prerequis.png) |
| <sub>Le wizard : conteneurs, hybride ou sans conteneur</sub> | <sub>Où tourne chaque composant, puis ce que le serveur offre</sub> |

### L'interface

Un menu ☰ en haut à gauche, en quatre sections (la page garde toute la largeur) : **Espace de travail** (Tableau de bord avec le Journal du jour,
Assistant pour poser des questions sur les dossiers et exporter les réponses, ou poser / retirer un tag : « Ajoute le tag
Confidentiel au dossier Finance », les dossiers visés sont listés et rien ne change avant « Appliquer » ; Mes tâches, ce qui
attend chacun : demandes à décider, revues, alertes, recommandations, ses demandes à suivre), **Gouvernance** (Dossiers,
Gestion des accès avec ses onglets Demandes, Revues et Explorateur, Supervision, Politiques), **Analyse du stockage** (Explorateur, Inventaire et Analyses du
module 5S ; Constats et recommandations, le poste de pilotage de la data en onglets — vue d'ensemble, recommandations, topologie, exposition, rapports —, qui reste sans le module) et **Administration** (Storage
Endpoints, Zones, Identités et utilisateurs, Réglages). Détail des écrans :
[frontend-service/README.md](frontend-service/README.md#écrans).

## Architecture

```mermaid
flowchart LR
  user([Navigateur]) -- HTTPS 3000 --> front[frontend-service<br/>interface + BFF]
  front --> auth[auth-service<br/>connexion, sessions]
  front --> core[core-service<br/>API, gouvernance, planificateur]
  core -- travaux --> valkey[(Valkey)]
  valkey --> worker[capsule-runner<br/>actions AD, SMB, DFS]
  worker -- API interne --> core
  core --> db[(PostgreSQL<br/>borntoshare + borntoshare_logging)]
  auth --> valkey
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
| valkey | File des travaux et sessions | [docs/architecture.md](docs/architecture.md) |
| wizard-ui | Installation (bases, administrateur, licence, module 5S), une seule fois | [wizard-ui/README.md](wizard-ui/README.md) |
| fives-service, fives-scanner, fives-analytics | Module 5S, sous licence, livré dans un dépôt privé à part : mesures, doublons, archives, scores ; l'inventaire dans DuckDB (fives-analytics) | [docs/module-5s.md](docs/module-5s.md) |
| mailpit | Laboratoire seulement : serveur SMTP de test (`make mail-up`) | [docs/notifications.md](docs/notifications.md) |

Détail des réseaux, des flux et du placement sur un ou plusieurs serveurs : [docs/architecture.md](docs/architecture.md).

## Démarrer

1. Préparer un serveur PostgreSQL 17 (`scripts/db/prepare-postgres.sh`, ou à la main) et un hôte Linux :
   [docs/installation.md](docs/installation.md). La base peut être sur ce même serveur (en conteneurs, elle se donne
   alors par `host.containers.internal`).
2. `cp .env.example .env && chmod 600 .env`, puis renseigner `INTERNAL_TOKEN`, `PRINCIPAL_SIGNING_KEY` et `DB_HOST` ;
   le wizard ajoute le reste.
3. `make wizard` : ouvrir le lien affiché. On choisit la façon d'installer et où tourne chaque composant ; le wizard
   crée les bases, les comptes SQL et le premier administrateur, puis déploie de lui-même et s'arrête.
4. À la première connexion, l'assistant de premier démarrage (`/setup`) déclare l'annuaire, le premier serveur
   de fichiers et les premiers dossiers, puis le worker de l'installation.

Mises à jour : `make deploy`. Sauvegarde, restauration et dépannage : [docs/exploitation.md](docs/exploitation.md).

**Sans accès Internet** : le bundle hors ligne de chaque release (un RPM avec son kit : paquets Python, interface,
Node.js ; les images en option) s'installe avec `install.sh`, puis `b2s-ctl init` et `b2s-ctl setup`, sans rien
télécharger. Les trois façons d'installer sont couvertes : [docs/hors-ligne.md](docs/hors-ligne.md). PostgreSQL reste
externe : BornToShare n'en installe ni n'en télécharge jamais aucun binaire.

## Documentation

| Sujet | Fichier |
|---|---|
| Architecture, réseaux, flux à ouvrir | [docs/architecture.md](docs/architecture.md) |
| Installation, `.env`, wizard, mises à jour | [docs/installation.md](docs/installation.md) |
| Installation hors ligne : bundle, RPM, `b2s-ctl` | [docs/hors-ligne.md](docs/hors-ligne.md) |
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
| Supervision : alertes, événements, jobs, santé | [docs/observability.md](docs/observability.md) |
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

Installé par le RPM hors ligne, les mêmes cibles passent par `b2s-ctl <cible>` (par exemple `b2s-ctl deploy`,
`b2s-ctl restore FROM=…`), depuis n'importe quel dossier.

## Qualité

Chaque changement passe la CI : lint (Ruff), tests de chaque service, interface (build, tests, types), CodeQL, Gitleaks,
pip-audit et npm audit, Trivy. Le bundle hors ligne est construit puis installé sur un hôte EL sans réseau à chaque
changement de l'installation. Le [labo d'installation](testing/install-lab/README.md) rejoue une vraie installation par
les écrans du wizard sur des hôtes simulés : conteneurs, hybride avec serveur web annexe, sans conteneur, hors ligne,
pannes, restauration, module 5S et mise à jour. La recette sur un Active Directory et des serveurs Windows réels est suivie dans
[docs/qualification-v1.md](docs/qualification-v1.md).

## Aide et contributions

- **Une question, un problème** : ouvrez une [issue](https://github.com/RaphPrch/borntoshare/issues) avec la version, la façon d'installer et le message
  affiché (son `request_id` relie l'erreur aux journaux).
- **Une faille de sécurité** : jamais en issue publique, voir [SECURITY.md](SECURITY.md).
- **Contribuer** : [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

BornToShare est distribué sous licence [Apache 2.0](LICENSE) ([NOTICE](NOTICE)). Le module 5S est sous licence
commerciale et livré à part.
