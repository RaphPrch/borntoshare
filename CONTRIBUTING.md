# Contribuer à BornToShare

Merci de votre intérêt. BornToShare est une V1 en cours de stabilisation : les corrections, les tests et la
documentation passent avant les nouvelles fonctions.

## Signaler un problème

Ouvrez une [issue](https://github.com/RaphPrch/borntoshare/issues) avec :

- la version (tag ou commit) et la façon d'installer (conteneurs, hybride, sans conteneur) ;
- ce que vous avez fait, ce que vous attendiez, ce qui s'est passé ;
- le message affiché et son identifiant de requête (`request_id`), qui se retrouve dans les journaux.

Ne joignez jamais de mot de passe, de jeton, de `.env` ni de contenu de `secrets/`. **Une faille de sécurité ne se
signale pas en issue publique** : voir [SECURITY.md](SECURITY.md).

## Proposer un changement

1. Une branche par sujet, partie de `main` ; un changement petit et ciblé, sans refonte au passage.
2. Lire d'abord le code concerné et les règles du dépôt : [Agents.md](Agents.md) et
   [frontend-service/docs/ui-conventions.md](frontend-service/docs/ui-conventions.md) pour l'interface.
3. Respecter l'architecture : le navigateur ne parle qu'aux routes `/api/*` du BFF ; core-service orchestre, le worker
   (capsule-runner) agit sur l'AD et les serveurs ; le contrat des travaux est un seul fichier, partagé
   par les deux (`shared/b2s_common/job_contracts.py`).
4. Base de données : pas de migration automatique. Un changement de schéma est un paquet SQL **rejouable** dans
   `wizard-ui/backend/app/sql/` (PostgreSQL 17), que `make deploy` rejoue.
5. Interface : tout texte visible passe par l'i18n (français et anglais) ; réutiliser les composants et les jetons CSS
   existants.
6. Sécurité : aucun secret dans le code, les journaux ou les arguments de commande ; ne pas affaiblir TLS, l'authentification
   ni les contrôles d'autorisation.

## Tester

```bash
make lint            # Ruff sur les services Python
make test            # toutes les suites, chacune dans l'image de son service
testing/install-lab/lab.sh run containers   # une vraie installation par le wizard, sur des hôtes simulés
```

Une correction vient avec le test qui l'aurait détectée. Indiquez dans la pull request les tests lancés et leur
résultat ; la CI (lint, tests, interface, CodeQL, Gitleaks, audits de dépendances, Trivy) doit être verte.

## Licence

En contribuant, vous acceptez que votre contribution soit distribuée sous la licence [Apache 2.0](LICENSE) du projet.
