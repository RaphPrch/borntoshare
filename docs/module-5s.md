# Module 5S (rangement des partages)

Module sous licence (activé par le wizard, étape « Licence et modules ») : il mesure les dossiers gouvernés sur
leurs serveurs de fichiers et note leur tenue selon les **5S** (Trier, Ranger, Nettoyer, Standardiser, Maintenir).
Ses écrans forment la section **Analyse du stockage** du menu (administrateurs et gardiens).

Le code du module (`fives-service`, `fives-scanner`, ses paquets SQL `wizard-ui/backend/app/sql/fives*`) est
livré sous licence dans un **dépôt privé à part** (`b2s-fives-module`) et n'est pas versionné ici : ces chemins sont
dans `.gitignore`. Ses écrans, eux, sont versionnés ici (`frontend-service/src/routes/(app)/five-s`) ; sans le
module, ils n'apparaissent pas dans le menu.

## Installer le module

1. Récupérer le dépôt du module (accès fourni avec la licence) à côté de celui-ci.
2. Copier `fives-service/` et `fives-scanner/` à la racine de ce dépôt, et `wizard-sql/fives/` dans
   `wizard-ui/backend/app/sql/`.
3. `make wizard`, étape « Licence et modules » : clé de licence, les noms des bases et du compte SQL, et où garder
   l'inventaire (ci-dessous). Le wizard crée la base, le compte `b2s_fives` et son secret `b2s_db_fives`.
4. `make deploy` démarre `fives-analytics`, puis `fives-service` et `fives-scanner`, dès que ce secret existe.

Mise à jour du module : recopier les dossiers depuis son dépôt, puis `make deploy` (les paquets SQL du module
sont appliqués à chaque déploiement). `fives-scanner` se construit depuis la racine de ce dépôt : il reprend le
code WinRM de `capsule-runner`.

| Conteneur | Rôle |
|---|---|
| fives-service | API du module (`/modules/fives/*` derrière le BFF) : arborescence, doublons, quarantaine, scores |
| fives-analytics | L'inventaire dans DuckDB (fichiers, empreintes, dossiers, historiques) : seul processus du fichier, appelé par les deux autres avec leur jeton |
| fives-scanner | Parcourt les dossiers **sur** leur serveur Windows (WinRM 5985, Kerberos, sans agent), un parcours complet planifié et des passages incrémentaux ; plusieurs instances possibles (une par site) |

Base : `b2s_fives` dans PostgreSQL (file des scans, décisions, quarantaine, réglages : la partie transactionnelle),
avec le compte SQL `b2s_fives` (lecture et écriture, jamais le schéma) ; l'inventaire est dans DuckDB.

### L'inventaire (DuckDB)

Fichiers, empreintes, chiffres des dossiers et historiques sont dans **fives-analytics** : un fichier DuckDB tenu par
un seul service (DuckDB n'accepte qu'un écrivain), que `fives-service` et `fives-scanner` appellent avec le jeton
`b2s_analytics_token`. Seules ces tables y sont accessibles, sans accès aux fichiers du serveur ; une écriture est une
transaction (tout ou rien). Les analyses sur tout l'inventaire y sont 30 à 130 fois plus rapides qu'en base transactionnelle.

Où : avec le module (par défaut, conteneur `fives-analytics`, volume `b2s-fives-analytics` ; sans conteneur, unité
`b2s-analytics`), ou sur un **serveur à lui** (étape Placement du wizard, `B2S_ANALYTICS_HOST` dans `.env`) :

1. Dans le wizard : son serveur, le dossier de ses données (`/var/lib/borntoshare-fives/analytics` par défaut), un
   compte SSH (`root` ou un compte avec sudo) et son mot de passe une fois ; « Vérifier le serveur de l'inventaire »
   lit Python 3.12+, sudo, la mémoire et **l'espace libre** du dossier (10 Go au moins, 50 conseillés).
2. `make deploy` y installe le code du module **sans conteneur** (Python, unité `b2s-fives-analytics`, compte
   `b2s-fives`) : dossier créé avec son propriétaire et son étiquette SELinux (`var_lib_t`, aussi hors de `/var/lib`),
   espace vérifié de nouveau avant tout changement ; HTTPS sur 8460 avec l'autorité de cette installation
   (`analytics-certs/`, sauvegardée), port ouvert au module et au lac seulement.

## Lac Parquet

Chaque jour (`B2S_LAKE_HOUR`, 7 h par défaut), l'inventaire et l'historique sont exportés en fichiers Parquet,
gardés `B2S_LAKE_KEEP_DAYS` jours (400 par défaut). Éteint par défaut ; dans le wizard, « Lac Parquet 5S » sur un
**serveur à lui**, l'inventaire étant sur le sien (le lac le lit) :

1. son serveur, son **dossier local** (`/var/lib/borntoshare-fives/lake` par défaut ; un disque à lui de préférence),
   un compte SSH ; la vérification lit l'espace libre du dossier (20 Go au moins, 200 conseillés) ;
2. `make deploy` y installe le module **sans conteneur** (unité `b2s-lake`, `python -m app.lake worker`), le dossier
   avec son propriétaire et son étiquette SELinux, `B2S_LAKE_URI=file://<dossier>` ; il joint la base du module
   (PostgreSQL doit l'accepter depuis son adresse : `pg_hba.conf`), l'inventaire (HTTPS, 8460) et le core (8102,
   ouvert à son adresse par le pare-feu de ce serveur).

Le lac n'est pas dans `make backup` : c'est un export, refait depuis la base et l'inventaire
(`python -m app.lake rebuild`). Stockage S3 : plus tard.

`make backup` en garde une copie cohérente (`fives-analytics.tar`, Parquet), `make restore` la rend avant le
redémarrage du module.

## Module utilisable ou non

Le module est utilisable quand trois conditions sont réunies : une licence valide qui l'ouvre, l'interrupteur
« activé » (Réglages › Licence et modules) et son conteneur qui répond avec ses bases (`/health`, vérifié au plus
toutes les 30 s). Sinon, partout dans l'application :

- la section **Analyse du stockage** disparaît du menu, et les pages 5S disparaissent de la recherche ⌘K ;
- les pages `/five-s/*` et les rapports `fives-*` affichent « Le module 5S n'est pas actif », sans appeler le
  module. L'administrateur y voit la raison (pas de licence valide, désactivé, ne répond pas) et un lien vers les
  réglages ;
- dans les autres écrans, les entrées 5S sont masquées : onglets « Stockage · 5S » et « Sensibilité » d'un dossier,
  « Explorer le contenu », recherche de secrets (unitaire et groupée), liens vers l'Explorateur ;
- côté serveur, le module refuse ses propres routes (`FEATURE_DISABLED`). Le core refuse la recherche de secrets et
  l'exclusion d'un fichier sensible (403). Les politiques n'envoient plus de recherche de secrets. La mesure d'un
  dossier passe par le worker du core.

## Écrans

| Menu Analyse du stockage | Contenu |
|---|---|
| Explorateur (`/five-s/explore`) | à gauche, l'**arborescence** du parc (zones › serveurs › dossiers mesurés, puis les sous-dossiers du dossier ouvert), toujours présente ; à droite, le **tableau** de la portée choisie : volume et courbe des dernières mesures, place prise par les doublons, fichiers sensibles, dernière mesure, score ; filtres (score sous 60, fichiers sensibles, doublons, en croissance, pas mesuré depuis 30 jours), tri, sélection (mesurer, analyser la sensibilité, exporter). Recherche de fichiers dans tous les dossiers mesurés : un résultat ouvre son dossier avec le fichier choisi |
| Contenu et Atelier 5S (`/five-s/explore/<dossier>`) | fiche d'un dossier en onglets (Contenu, Atelier 5S, Doublons, Droits à revoir, Rapport) ; ses sous-dossiers dans l'arborescence de gauche, le contenu au centre (dates, ancienneté, droits, doublons) ; à droite la fiche du sous-dossier (historique, ACL, chaîne d'héritage, actions) ou, au clic sur un fichier, la **fiche du fichier** (pourquoi il est signalé, ses copies, qui peut l'ouvrir) ; atelier des 5 piliers avec la tendance des scores. Juste après une première mesure, la page suit le scanner et affiche l'arborescence dès qu'elle arrive |
| Droits à revoir (`/five-s/access/<dossier>`) | tous les sous-dossiers à regarder : SID orphelin, écriture pour toute l'entreprise, contrôle total, droits posés à la main, héritage rompu ; « qui y a accès et pourquoi » pour celui qu'on choisit |
| Doublons (`/five-s/duplicates/<dossier>`) | groupes de fichiers identiques (empreinte), filtre par sous-dossier, décision par groupe |
| Inventaire (`/five-s/scanner`) | bandeau du scanner, puis trois onglets : **Scans** (file et parcours en cours), **Dossiers** (inventaire par dossier, mesure des jamais mesurés, clic droit : fiche, explorer, mesurer, annuler), **Quarantaine** (copies et dossiers archivés de tous les dossiers, filtres, restauration, durée de purge), **Réglages** (administrateurs : fréquence, parcours complet, scans simultanés par serveur, empreintes par morceau, propriétaires des fichiers, purge) |
| Analyses (`/five-s`) | score de chaque dossier sur 100, par pilier, sur tout le parc ou une branche de l'arborescence ; « Quoi faire d'abord » : les actions qui relèvent le plus de dossiers |
| Rapport (`/five-s/report/<dossier>`), avec « Depuis la mesure précédente » : dossiers apparus et disparus, ceux qui ont grossi ou diminué, droits et héritage modifiés | volumes, âges, types, et les trois mesures précédentes, rétablissables |

Dans l'Explorateur, chaque fichier montre sa taille, sa création, sa dernière modification, son dernier accès
(indicatif), son extension, son propriétaire NTFS si l'administrateur l'a demandé (Inventaire › Réglages : une
lecture de plus par fichier, désactivée par défaut) et la marque « Sensible » quand l'analyse de sensibilité du
Core l'a relevé. La fiche d'un sous-dossier dit **qui y a accès et pourquoi** : chaque entrée de ses droits est
résolue par le Core avec son annuaire (groupe et ses membres, groupes imbriqués compris ; compte ; comptes système ;
« tout le monde » ; SID orphelin ; compte inconnu), puis les personnes avec leur niveau et chaque chemin qui y mène,
les droits excessifs (écriture pour toute l'entreprise, contrôle total hors administrateurs, compte ajouté à la main,
SID orphelin, refus) et ce que le dossier change par rapport à son parent. Le module ne garde aucune identité : il
envoie les droits lus au Core (`POST /internal/modules/fives/folder-access`).

La fiche d'un dossier (Gouvernance › Dossiers) résume aussi le module dans son onglet **Stockage · 5S**, et
L'Assistant répond aux questions de volume (dossiers jamais mesurés, données froides, doublons, quotas).

## Actions

Réservées aux **administrateurs** et aux **gardiens du dossier** (vérifié par fives-service auprès du Core, quelle
que soit l'interface), et seulement **sous** le dossier gouverné : jamais le dossier lui-même, un dossier voisin du
même partage, ni les dossiers `_B2S_Quarantaine` et `_B2S_Archives`. Chaque demande et chaque résultat est inscrit
au **journal d'audit chaîné du Core** ; si le journal ne peut pas l'enregistrer, rien n'est fait.

| Action | Effet | Garde-fous |
|---|---|---|
| Écarter des doublons | les copies vont en **quarantaine** (`_B2S_Quarantaine\<date>\…` sur le même partage) | juste avant le déplacement, sur le serveur : SHA-256 **complet** de la copie et de la copie gardée, comparés ; taille et date de modification égales à celles de la mesure ; vérifiée de nouveau une fois déplacée (remise en place si elle a changé) ; confirmation au-delà de 50 Go ; rien n'est écrasé |
| Restaurer | la copie ou le dossier revient à sa place | refusé si quelque chose occupe la place ; signale une copie modifiée en quarantaine |
| Purger la quarantaine | suppression définitive des copies | **désactivée par défaut** ; un administrateur choisit un délai (Inventaire › Réglages) ; empreinte vérifiée avant suppression |
| Archiver un dossier | il part dans `_B2S_Archives\<date>\<chemin>` | jamais purgé ; restaurable |
| Rétablir l'héritage d'un sous-dossier | réactive l'héritage NTFS et retire les entrées en double | administrateurs ; chemin limité à l'intérieur du dossier gouverné |

Les chemins sont contrôlés deux fois : par fives-service (chemin relatif au partage, sans `..`, `:` ni caractère
générique) et par le script PowerShell, sur les chemins complets résolus, avant tout déplacement ou suppression.

## Fiabilité des mesures

- **Complète, partielle ou échantillonnée** : chaque mesure le dit, avec ses raisons et les dossiers concernés
  (Explorateur, Inventaire, fiche du dossier). Partielle : liste de fichiers coupée (300 000 par morceau), plus de
  50 000 dossiers ou ACL dans un morceau, dossiers illisibles, droits illisibles, morceau illisible (sa mesure
  précédente est gardée). Échantillonnée : doublons cherchés sur une partie des fichiers de même taille
  (`hash_files_max`) ou empreintes encore en cours. Les doublons **entre** dossiers sont toujours une estimation
  (plus gros fichiers de chaque dossier).
- Les droits sont lus en SID : un compte supprimé de l'annuaire reste visible comme SID orphelin, au lieu de faire
  disparaître tous les droits du dossier ; au plus 64 entrées gardées par dossier, le total est indiqué.
- Les dossiers vides ont leur ligne dans l'arborescence.
- Le dernier accès est indicatif : Windows le met à jour en différé, ou pas du tout s'il est désactivé.
- Un seul calcul du score 5S (fives-service) : la tendance de l'atelier enregistre, après chaque mesure, le même
  score que la page Analytics. Les anciens points (calcul du scanner, avant 11/2026) sont gardés mais pas mélangés.
- Une mesure vide ne remplace jamais une mesure pleine : le dossier passe en alerte « dossier illisible » et garde
  ses chiffres (`fives_unreadable:<dossier>`).
- Les trois mesures précédentes sont gardées, et rétablissables depuis le Rapport.
- Un parcours interrompu par un redémarrage reprend au démarrage du scanner ; les appels vers core-service sont
  relancés (2, 5, 15, 30, 60 s).
- `make deploy` refuse de redémarrer le module pendant un parcours (`FORCE=1` pour passer outre).
- Schéma : fives-service et fives-scanner vérifient toutes les tables et colonnes des paquets SQL du module. Tant
  qu'il en manque, le service répond 503 `SCHEMA_NOT_READY` (l'écran Réglages › Fonctionnalités dit lesquelles) et
  le scanner ne prend ni scan ni déplacement.

Le compte du serveur de fichiers doit pouvoir ouvrir une session WinRM en Kerberos et lire tout le dossier : voir
[droits-ad.md](droits-ad.md#le-compte-du-serveur-de-fichiers).
