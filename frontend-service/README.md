# frontend-service

L'interface de BornToShare et son BFF (Backend For Frontend). C'est la seule entrée publique : le navigateur ne
parle qu'à lui, et lui seul appelle auth-service, core-service et le module 5S, en ajoutant son jeton et l'identité
signée de l'utilisateur.

| | |
|---|---|
| Image | `b2s-frontend-service` (SvelteKit, adapter-node, Node 26), utilisateur 10006 |
| Port | 3000, **publié** (`FRONTEND_PUBLISHED_PORT`) ; à placer derrière un proxy HTTPS |
| Appelle | auth-service (`B2S_AUTH_URL`), core-service (`B2S_CORE_URL`), le module 5S quand il est installé (`B2S_FIVES_URL`) |
| Santé | `GET /login` |

## Comment une requête passe

1. Le navigateur appelle `/api/<ressource>` avec ses cookies.
2. `src/hooks.server.ts` vérifie la session (cookie `b2s_principal` signé) et l'origine (`ORIGIN`).
3. `src/lib/server/bff/` choisit le service (`service-routes.ts`) et relaie la requête avec le jeton de l'interface
   (`X-Service-Token`, reconnu par core-service), le jeton partagé (`X-Internal-Token`, encore vérifié par
   auth-service et le module 5S) et l'identité signée de l'utilisateur (`X-B2S-Actor`).
4. La réponse revient dans une enveloppe commune ; une erreur du service est rendue avec son code métier.

## Organisation

Voir [docs/structure.md](docs/structure.md) (dossiers de `src/lib`) et [docs/ui-conventions.md](docs/ui-conventions.md)
(composants communs, erreurs, traductions).

## Écrans

Pas de menu latéral : la barre du haut (`AppHeader`) porte le bouton ☰, qui ouvre le menu en quatre sections
(`src/lib/components/layout/nav.ts`, chaque entrée avec ses pages et les pages récentes), la recherche ⌘K, les tâches en
cours, la cloche et le compte. Dessous, la barre de contexte (`ContextBar`) donne le fil d'Ariane et les onglets de
l'entrée. Les pages prennent toute la largeur ; leurs
panneaux collants partent de `--b2s-shell-top`.
Les noms du menu suivent la langue de l'interface, comme le reste des écrans.

| Section | Entrée | Pages |
|---|---|---|
| Espace de travail | Tableau de bord (`/dashboard`) | Journal du jour : chiffres clés (volume mesuré, fichiers, score 5S, demandes à décider), « À la une » (ce qui demande une action), fil du jour ; vue simplifiée pour les utilisateurs |
| | Assistant (`/assistant`, ex-`/pilot` redirigé ; administrateurs et gardiens) | questions en français sur les dossiers (« exporte-moi tous les utilisateurs du dossier TEST »), réponses en liste, export CSV, copie, historique |
| | Mes tâches (`/tasks`) | ce qui attend la personne connectée : demandes à décider, revues, alertes, recommandations, ses demandes à suivre |
| Gouvernance | Dossiers (`/storage-roots`) | liste (filtres, tri, actions groupées, aperçu latéral), fiche du dossier en onglets : vue d'ensemble, permissions, stockage · 5S, sensibilité, quota, activité |
| | Gestion des accès (`/access-requests`) | onglets Demandes et Revues (`/access-reviews` : campagnes de revue des accès) ; un dossier montre qui y accède et pourquoi dans son onglet Permissions |
| | Supervision (`/observability`) | vue d'ensemble, alertes, événements, jobs, santé |
| | Politiques (`/policies`, administrateurs) | automatismes de gouvernance : tags, alertes, scans sur une règle |
| Analyse du stockage | Explorateur (`/five-s/explore`) | recherche de fichiers dans tous les dossiers, puis la fiche d'un dossier en onglets : Contenu, Atelier 5S, Doublons, Droits à revoir, Rapport (module 5S, voir [docs/module-5s.md](../docs/module-5s.md)) |
| | Inventaire (`/five-s/scanner`) | onglets Scans, Dossiers (état de chaque mesure : complète, partielle, échantillonnée), Quarantaine (copies et archives de tous les dossiers, restauration), Réglages |
| | Analyses (`/five-s`) | score 5S des dossiers et « Quoi faire d'abord » |
| | Constats et recommandations (`/insights`) | poste de pilotage de la data, en onglets : Vue d'ensemble (chiffres clés, couverture en anneaux : dossiers mesurés, avec gardien, gouvernés, serveurs disponibles ; tendances sur 30 jours, 90 jours ou 1 an pour les administrateurs, d'après une photo quotidienne des indicateurs (`data_indicator_history`, prise par le contrôle de santé, gardée 400 jours) ; ce qu'il faut traiter d'abord), Recommandations (`/insights/recommendations`), Topology (`/insights/topology`, administrateurs : zone → serveur → volume connu par les quotas FSRM → partage → dossier géré, et espaces DFS, avec l'état de la dernière collecte), Exposition (`/insights/exposure`, gouvernance : jusqu'où chaque dossier est ouvert), Rapports (`/reports`). Les anciennes adresses `/exposure` et `/admin/storage-topology` redirigent |
| Administration | Serveurs de fichiers (`/admin/storage-endpoints`) | configuration des serveurs de fichiers et espaces DFS ; « Voir dans la topologie » ouvre leur état |
| | Zones (`/admin/zones`) | zones (OU de provisionnement, serveurs rattachés) |
| | Identités et utilisateurs (`/admin/identity`) | onglets Identités, Annuaires |
| | Réglages (`/admin/advanced-settings`) | onglets Réglages, en quatre groupes : Général (nommage, gouvernance), Sécurité (sessions, journalisation), Réseau et infrastructure (réseau et DNS, infrastructure, workers), Intégrations et licence (licence et modules, notifications, extensions) ; et Tags |

Les listes ont un menu au clic droit (dossiers, jobs, exposition, tags, politiques, identités). `/setup` sert au
premier démarrage. Interface pour poste de travail uniquement.

## Variables

`INTERNAL_TOKEN`, `B2S_SERVICE_TOKEN` (`B2S_TOKEN_FRONTEND`, créé par `make deploy`), `PRINCIPAL_SIGNING_KEY`
(obligatoire en production), `ORIGIN` (`FRONTEND_PUBLIC_ORIGIN`), `B2S_AUTH_URL`, `B2S_CORE_URL`, `B2S_FIVES_URL`.

## Développement

```bash
npm ci
npm run check                 # svelte-check : aucune nouvelle erreur
npm run test:error-normalize  # tests unitaires : npm run test:<nom> (voir package.json)
```
