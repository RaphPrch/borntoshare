// The wizard in French (the text of the page) or in English (translated here, on the page as it is drawn). The
// language: the one chosen (FR | EN in the bar, kept by the browser), else the one of the browser. A text without
// translation stays in French: nothing breaks. The messages of the server (PostgreSQL, SSH) stay as they come.
const KEY = "b2s-wizard-lang";
export let LANG = localStorage.getItem(KEY) || ((navigator.language || "fr").toLowerCase().startsWith("fr") ? "fr" : "en");
export const LOCALE = () => (LANG === "en" ? "en-GB" : "fr-FR");

const EN = {
  // Window, steps, buttons
  "BornToShare · Installation": "BornToShare · Installation",
  "Comment installer BornToShare ?": "How to install BornToShare?",
  "Les bases restent sur votre PostgreSQL dans les trois cas. Ce qui change : où tournent les services, et qui publie l’interface web.": "The databases stay on your PostgreSQL in all three cases. What changes: where the services run, and who publishes the web interface.",
  "Tout en conteneurs": "All in containers", "Hybride": "Hybrid", "Sans conteneur": "Without containers", "Recommandé": "Recommended", "Bientôt disponible": "Coming soon",
  "Tous les services et l’interface dans Podman, sur ce serveur. Une mise à jour remplace les images ; un retour arrière est une commande.": "Every service and the interface in Podman, on this server. An update replaces the images; a rollback is one command.",
  "Les services en conteneurs ; l’interface en service Node.js publiée par votre Apache httpd, ici ou sur un serveur web annexe.": "The services in containers; the interface as a Node.js service published by your Apache httpd, here or on an annex web server.",
  "Chaque service en unité systemd avec son environnement Python ; Valkey du système ; l’interface publiée par httpd.": "Each service as a systemd unit with its own Python environment; the system Valkey; the interface published by httpd.",
  "Choisir →": "Choose →", "Demande": "Needs", "Mises à jour": "Updates", "Publication": "Publishing",
  "Podman": "Podman", "podman ; httpd, mod_ssl, Node.js 26+": "podman; httpd, mod_ssl, Node.js 26+",
  "Python 3.14, Node.js 26+, Valkey, httpd, droits root": "Python 3.14, Node.js 26+, Valkey, httpd, root rights",
  "nouvelles images, retour arrière possible": "new images, rollback possible", "services et interface ensemble": "services and interface together",
  "services systemd, Valkey système": "systemd services, system Valkey", "un port, ou votre reverse proxy": "a port, or your reverse proxy",
  "Node.js + httpd, ici ou en annexe": "Node.js + httpd, here or on an annex",
  "Installateur BornToShare — Étape 1 : Préparer": "BornToShare installer — Stage 1: Prepare",
  "Installateur BornToShare — Étape 2 : Déployer": "BornToShare installer — Stage 2: Deploy",
  "1 · Préparer": "1 · Prepare", "2 · Déployer": "2 · Deploy", "Étape 1 · Préparer": "Stage 1 · Prepare", "Étape 2 · Déployer": "Stage 2 · Deploy",
  "Étapes": "Steps", "Suivant": "Next", "Retour": "Back", "Changer de type": "Change type", "Préparer": "Prepare", "Relancer": "Run again",
  "Suivre le déploiement": "Follow the deployment", "Ouvrir BornToShare": "Open BornToShare", "Afficher le mot de passe": "Show the password",
  "Modules": "Modules", "gouvernance, 5S": "governance, 5S", "Placement": "Placement", "où tourne chaque composant": "where each component runs",
  "Prérequis": "Prerequisites", "ce serveur": "this server", "Serveur PostgreSQL": "PostgreSQL server", "compte d’installation": "installation account",
  "Bases et comptes SQL": "Databases and SQL accounts", "moindres droits": "least privilege", "Accès à l’interface": "Access to the interface",
  "adresse, port": "address, port", "Interface web (httpd)": "Web interface (httpd)", "serveur annexe": "annex server",
  "Réseau entre serveurs": "Network between servers", "ports, pare-feu": "ports, firewall", "ports, pare-feu, certificats": "ports, firewall, certificates",
  "Administrateur": "Administrator", "premier compte": "first account", "Ce qui va être installé": "What will be installed", "récapitulatif": "summary",
  "Déploiement": "Deployment", "en cours": "in progress", "Terminé": "Done", "ouvrir BornToShare": "open BornToShare",
  // Modules
  "Les fonctions de BornToShare à installer : la gouvernance des accès, le 5S avec sa licence, ou les deux. Un module laissé de côté s’ajoute plus tard en rejouant l’installateur. La messagerie et le journal syslog se règlent dans l’application (Réglages avancés).": "The functions of BornToShare to install: access governance, the 5S with its licence, or both. A module left aside is added later by running the installer again. E-mail and the syslog journal are set in the application (Advanced settings).",
  "Gouvernance des accès": "Access governance", "Demandes et décisions des gardiens, groupes créés dans l’annuaire, revues des accès.": "Requests and decisions of the guardians, groups created in the directory, access reviews.",
  "Inclus": "Included", "Réglages avancés › Fonctionnalités": "Advanced settings › Features", "5S et hygiène des données": "5S and data hygiene",
  "Score 5S, doublons, âge des données, scanner sans agent. Deux bases et son compte SQL.": "5S score, duplicates, data age, agentless scanner. Two databases and its SQL account.",
  "Licence": "Licence", "en rejouant l’installateur": "by running the installer again", "Choisir au moins la gouvernance ou le 5S.": "Choose at least the governance or the 5S.",
  "5S seul : BornToShare lit l’annuaire et les serveurs, sans rien y créer. Les demandes d’accès restent masquées.": "5S alone: BornToShare reads the directory and the servers without creating anything there. Access requests stay hidden.",
  "Clé de licence du 5S": "5S licence key", "Vérifier la clé": "Check the key", "Vérifiée ici, sans connexion : rien ne sort de ce serveur.": "Checked here, offline: nothing leaves this server.",
  "Cette clé n’ouvre pas le 5S.": "This key does not open the 5S.", "Clé refusée": "Key refused", "sans date de fin": "no end date",
  "Coller d’abord la clé de licence.": "Paste the licence key first.",
  // Placement
  "Où tourne chaque composant. Par défaut tout est sur ce serveur ; plusieurs composants peuvent partager un serveur.": "Where each component runs. By default everything is on this server; several components may share a server.",
  "Composant": "Component", "Serveur": "Server", "Remarque": "Note", "Authentification, core, Valkey": "Authentication, core, Valkey",
  "Ce serveur": "This server", "toujours ensemble": "always together", "Worker": "Worker", "Autre serveur": "Other server",
  "annuaire et serveurs de fichiers": "directory and file servers", "Interface web": "Web interface", "Serveur annexe": "Annex server",
  "Serveur de l'interface": "Server of the interface", "Serveur du worker": "Worker server", "Bases PostgreSQL": "PostgreSQL databases",
  "nom ou adresse IP ; son compte d’installation : étape Serveur PostgreSQL": "name or IP address; its installation account: step PostgreSQL server",
  "Module 5S": "5S module", "son inventaire peut aller sur le serveur de la base : étape Bases et comptes": "its inventory may go on the database server: step Databases and accounts",
  "Le serveur web annexe": "The annex web server", "nom ou adresse IP": "name or IP address", "Installer l’interface sur le serveur annexe": "Install the interface on the annex server",
  "Méthode": "Method", "Pousser par SSH": "Push over SSH", "Paquet à copier": "Package to copy", "Compte SSH (qui peut utiliser sudo)": "SSH account (allowed to use sudo)",
  "Son mot de passe": "Its password", "une fois": "once", "Vérifier l’annexe": "Check the annex",
  "Le mot de passe sert une seule fois, à « Vérifier l’annexe » : BornToShare y dépose sa propre clé (et sudo sans mot de passe pour ce compte s’il le faut), puis l’oublie. Ensuite tout passe par cette clé : déploiement, mises à jour. Vide si la clé est déjà installée.": "The password is used once, by « Check the annex »: BornToShare places its own key there (and passwordless sudo for this account if needed), then forgets it. Everything then goes through this key: deployment, updates. Empty if the key is already installed.",
  "Le déploiement prépare un paquet à copier sur l’annexe et à y installer en root ; il dit comment. Il contient le jeton des services : à transférer par un canal sûr, puis à supprimer.": "The deployment prepares a package to copy to the annex and install there as root; it says how. It holds the token of the services: transfer it through a safe channel, then delete it.",
  "Se connecte, installe la clé de BornToShare, puis lit ce que l’annexe offre.": "Connects, installs the BornToShare key, then reads what the annex offers.",
  "Le serveur du worker": "The worker server", "Vérifier le serveur du worker": "Check the worker server",
  "Se connecte, installe la clé de BornToShare, puis lit ce que ce serveur offre.": "Connects, installs the BornToShare key, then reads what this server offers.",
  "adresse IP": "IP address", "résolution…": "resolving…", "un nom ou une adresse IP": "a name or an IP address",
  "nom inconnu de ce serveur (DNS ou /etc/hosts) : donner son adresse IP": "name unknown to this server (DNS or /etc/hosts): give its IP address",
  // Prerequisites
  "Ce que ce serveur offre (": "What this server offers (", "). Un point rouge bloque la suite ; un orange se règle pendant le déploiement.": "). A red dot blocks the next step; an orange one is settled during the deployment.",
  "Relire": "Read again", "Après une correction sur le serveur : Relire.": "After a fix on the server: Read again.", "Prérequis relus.": "Prerequisites read again.",
  "Prérequis non lus": "Prerequisites not read", "Relire pour les lire sur ce serveur": "Read again to read them on this server", "pas encore lus": "not read yet",
  "Annuaire et serveurs de fichiers": "Directory and file servers", "facultatif": "optional", "Contrôleur de domaine": "Domain controller",
  "le nom de son certificat LDAPS": "the name of its LDAPS certificate", "Serveurs de fichiers": "File servers", "séparés par des virgules": "separated by commas",
  "Vérifier l’accès à l’annuaire": "Check access to the directory",
  "Depuis ce serveur (connexion des utilisateurs) et depuis le serveur du worker. Rien n’est enregistré : l’annuaire se déclare au premier démarrage.": "From this server (sign-in of the users) and from the worker server. Nothing is saved: the directory is declared at the first start.",
  "Dossier des mots de passe": "Password directory", "les mots de passe générés y attendent le déploiement, lisibles par root seulement": "the generated passwords wait there for the deployment, readable by root only",
  "oui": "yes", "non": "no", "Heure synchronisée (NTP)": "Clock synchronised (NTP)", "Kerberos refuse plus de 5 minutes d’écart avec l’annuaire": "Kerberos refuses more than 5 minutes of gap with the directory",
  "Kit hors ligne": "Offline kit", "paquets Python, interface et Node.js fournis : rien n’est téléchargé": "Python packages, interface and Node.js included: nothing is downloaded",
  "Images du kit": "Images of the kit", "chargées par b2s-ctl load-images (podman load), jamais construites ici": "loaded by b2s-ctl load-images (podman load), never built here",
  "chargées": "loaded", "non chargées : b2s-ctl load-images <images du kit>": "not loaded: b2s-ctl load-images <images of the kit>",
  "Accès aux dépôts": "Access to the repositories", "joignables": "reachable", "images et services": "images and services", "absent": "missing",
  "démarrage des services": "start of the services",
  // Storage of the 5S module
  "Inventaire 5S (DuckDB)": "5S inventory (DuckDB)", "Avec le module": "With the module", "Espace libre": "Free space",
  "sans conteneur sur son serveur": "without container on its server", "Lac Parquet 5S": "5S Parquet lake", "Aucun": "None",
  "export quotidien, dossier local de son serveur": "daily export, local folder of its server",
  "il lit l’inventaire : placer d’abord l’inventaire sur un autre serveur": "it reads the inventory: first place the inventory on another server",
  "API et scanner, toujours ensemble": "API and scanner, always together",
  "Le serveur de l’inventaire 5S (DuckDB)": "The server of the 5S inventory (DuckDB)", "Serveur de l’inventaire": "Inventory server",
  "Le serveur du lac Parquet 5S": "The server of the 5S Parquet lake", "Serveur du lac": "Lake server",
  "Dossier des données": "Data folder", "Connexion SSH": "SSH connection", "sur son serveur": "on its server", "Compte SSH (root, ou qui peut utiliser sudo)": "SSH account (root, or one that can use sudo)",
  "L’inventaire des fichiers mesurés par le 5S, dans DuckDB, sans conteneur (Python et systemd). En HTTPS sur le port 8460, ouvert au module et au lac seulement. Le mot de passe sert une seule fois.":
    "The inventory of the files measured by the 5S, in DuckDB, without container (Python and systemd). HTTPS on port 8460, open to the module and the lake only. The password is used once.",
  "Chaque jour, l’inventaire et l’historique exportés en fichiers Parquet dans ce dossier local (un disque à lui de préférence), sans conteneur. Il lit l’inventaire, la base du module et le core. Le mot de passe sert une seule fois.":
    "Every day, the inventory and the history exported as Parquet files into this local folder (preferably a disk of its own), without container. It reads the inventory, the database of the module and the core. The password is used once.",
  "Vérifier le serveur de l’inventaire": "Check the inventory server", "Vérifier le serveur du lac": "Check the lake server",
  "Se connecte, installe la clé de BornToShare, puis lit Python, sudo et l’espace libre du dossier.": "Connects, installs the BornToShare key, then reads Python, sudo and the free space of the folder.",
  "Serveur de l’inventaire 5S": "5S inventory server", "Serveur du lac Parquet 5S": "5S Parquet lake server", "Inventaire": "Inventory", "Lac": "Lake", "Données": "Data",
  "DuckDB, service b2s-fives-analytics (HTTPS :8460)": "DuckDB, service b2s-fives-analytics (HTTPS :8460)", "export Parquet quotidien, service b2s-lake": "daily Parquet export, service b2s-lake",
  "Serveur de l’inventaire 5S lu.": "5S inventory server read.", "Serveur du lac Parquet 5S lu.": "5S Parquet lake server read.",
  "Serveur, compte SSH et dossier requis.": "Server, SSH account and folder required.", "renseigner son serveur, puis le vérifier": "give its server, then check it",
  "l’environnement du module, sans conteneur": "the environment of the module, without container", "le déploiement y installe en root": "the deployment installs there as root",
  "non pris en charge : BornToShare tourne sous Podman": "not supported: BornToShare runs on Podman", "Podman 4 ou plus": "Podman 4 or later",
  "absent : dnf install podman": "missing: dnf install podman", "absent : dnf install podman-compose": "missing: dnf install podman-compose",
  "Podman utilisable par ce compte": "Podman usable by this account", "en échec": "failed",
  "limites de mémoire et de processeur des services": "memory and processor limits of the services",
  "Réseau de Podman": "Podman network", "réseaux internes des services (netavark)": "internal networks of the services (netavark)",
  "Stockage de Podman": "Podman storage", "pilote overlay": "overlay driver", "Sous-UID et sous-GID": "Sub-UIDs and sub-GIDs",
  "Podman sans root : /etc/subuid et /etc/subgid du compte": "rootless Podman: /etc/subuid and /etc/subgid of the account",
  "Linger du compte": "Linger of the account", "les services restent démarrés sans session ouverte": "the services stay up without an open session",
  "SELinux appliqué aux conteneurs": "SELinux applied to the containers", "absent : dnf install container-selinux": "missing: dnf install container-selinux",
  "images et 3 points de retour par service (stockage de Podman)": "images and 3 rollback points per service (Podman storage)", "Espace disque": "Disk space", "images et 3 points de retour par service": "images and 3 rollback points per service",
  "Port de l’interface": "Port of the interface", "publié pour les navigateurs": "published for the browsers", "libre": "free",
  "déjà pris (une installation existante sera remplacée)": "already taken (an existing installation will be replaced)",
  "un environnement par service, depuis les paquets du kit": "one environment per service, from the packages of the kit", "un environnement par service": "one environment per service",
  "Valkey": "Valkey", "file des travaux et sessions (valkey-server)": "job queue and sessions (valkey-server)",
  "construit l’interface sur ce serveur": "builds the interface on this server", "Droits root": "Root rights", "le déploiement crée le compte de service et les services système": "the deployment creates the service account and the system services",
  "à donner au déploiement": "to give to the deployment", "pg_dump (facultatif)": "pg_dump (optional)",
  "sauvegarde des bases par make backup ; sinon, les sauvegardes du serveur PostgreSQL": "backup of the databases by make backup; otherwise, the backups of the PostgreSQL server",
  "absent : bases laissées aux sauvegardes du serveur PostgreSQL": "missing: databases left to the backups of the PostgreSQL server",
  "l’interface, en service systemd : celui du kit": "the interface, as a systemd service: the one of the kit", "l’interface, en service systemd": "the interface, as a systemd service",
  "publication de l’interface": "publishing of the interface", "seulement pour HTTPS (HTTP par défaut)": "only for HTTPS (HTTP by default)", "présent": "present", "présente": "present",
  "absent : dnf install mod_ssl avant de passer en HTTPS": "missing: dnf install mod_ssl before switching to HTTPS",
  "SELinux : httpd vers l’interface": "SELinux: httpd to the interface", "booléen httpd_can_network_connect": "boolean httpd_can_network_connect",
  "SELinux inactif": "SELinux disabled", "Port 443": "Port 443", "le vhost de BornToShare en HTTPS": "the vhost of BornToShare in HTTPS", "le vhost de BornToShare": "the vhost of BornToShare",
  "déjà servi par httpd : le vhost s’ajoute": "already served by httpd: the vhost is added", "sudo": "sudo", "une commande à lancer en root pendant le déploiement": "a command to run as root during the deployment",
  "un autre serveur que celui-ci": "another server than this one", "c’est ce serveur : choisir « Ce serveur » pour l’interface": "it is this server: choose « This server » for the interface",
  "c’est ce serveur : choisir « Ce serveur » pour le worker": "it is this server: choose « This server » for the worker",
  "ouvre les ports des services à l’annexe seulement": "opens the ports of the services to the annex only", "Client SSH": "SSH client", "pousse l’interface sur le serveur annexe": "pushes the interface to the annex server",
  "à l’installation du paquet": "when the package is installed", "renseigner l’annexe, puis « Vérifier l’annexe »": "fill in the annex, then « Check the annex »", "pas encore vérifiée": "not checked yet",
  "Connexion SSH à l’annexe": "SSH connection to the annex", "le déploiement installe l’interface en root sur l’annexe": "the deployment installs the interface as root on the annex",
  "mot de passe demandé": "password asked", "celui du kit, envoyé avec l’interface": "the one of the kit, sent with the interface",
  "booléen httpd_can_network_connect, activé par le déploiement": "boolean httpd_can_network_connect, set by the deployment",
  "renseigner son serveur, puis « Vérifier le serveur du worker »": "fill in its server, then « Check the worker server »", "pas encore vérifié": "not checked yet",
  "Connexion SSH au worker": "SSH connection to the worker", "le déploiement y installe le worker en root": "the deployment installs the worker there as root",
  "le conteneur du worker": "the container of the worker", "l’environnement du worker": "the environment of the worker", "Kerberos vers les serveurs Windows": "Kerberos to the Windows servers", "ACL NTFS des serveurs de fichiers": "NTFS ACLs of the file servers", "absent : dnf install samba-client": "missing: dnf install samba-client",
  "l’agent du worker, que ce serveur surveille": "the agent of the worker, watched by this server",
  "déjà pris (une installation précédente du worker est remplacée)": "already taken (an earlier installation of the worker is replaced)",
  "ouvre le port de l’agent à ce serveur seulement": "opens the port of the agent to this server only",
  "Nom du contrôleur": "Name of the controller", "inconnu (DNS ou /etc/hosts) : le certificat LDAPS porte ce nom": "unknown (DNS or /etc/hosts): the LDAPS certificate carries this name",
  "lecture et écriture de l’annuaire": "reading and writing the directory", "connexion des utilisateurs de l’annuaire": "sign-in of the directory users",
  "ouvert": "open", "fermé": "closed", "fermé (pare-feu)": "closed (firewall)", "WinRM et SMB vers les serveurs Windows": "WinRM and SMB to the Windows servers",
  "Écart d’heure avec le contrôleur": "Clock gap with the controller", "Kerberos refuse plus de 5 minutes": "Kerberos refuses more than 5 minutes",
  "non lu (WinRM 5985 du contrôleur fermé)": "not read (WinRM 5985 of the controller closed)", "nom résolu": "name resolved", "inconnu (DNS ou /etc/hosts)": "unknown (DNS or /etc/hosts)",
  "Annuaire": "Directory", "lecture depuis ce serveur": "reading from this server", "pas de réponse": "no answer",
  // PostgreSQL, databases
  "Le serveur donné au placement (": "The server given in the placement (", "). Un compte qui peut créer des bases et des comptes (postgres, ou un rôle CREATEDB CREATEROLE). Il sert à cette installation seulement, jamais écrit.": "). An account that can create databases and accounts (postgres, or a role CREATEDB CREATEROLE). It serves this installation only, never written.",
  "Compte administrateur": "Administrator account", "Mot de passe": "Password", "Tester la connexion": "Test the connection", "Obligatoire pour continuer.": "Required to go on.",
  "Connecté": "Connected", "latence": "latency", "Droits suffisants": "Enough rights", "Droits à vérifier": "Rights to check", "aucun confirmé": "none confirmed",
  "citext disponible": "citext available", "citext absent": "citext missing", "extension des packs SQL": "extension of the SQL packs",
  "installer postgresqlNN-contrib sur le serveur": "install postgresqlNN-contrib on the server", "aucune": "none", "Connexion refusée": "Connection refused",
  "Serveur, compte et mot de passe requis.": "Server, account and password required.",
  "Ce compte ne peut pas créer les bases et les comptes : CREATEDB et CREATEROLE (ou postgres).": "This account cannot create the databases and the accounts: CREATEDB and CREATEROLE (or postgres).",
  "Extension citext absente : installer le paquet contrib de PostgreSQL sur le serveur de la base.": "Extension citext missing: install the contrib package of PostgreSQL on the database server.",
  "Chaque usage a son compte, avec le minimum de droits ; les mots de passe sont générés et ne sont jamais affichés.": "Each use has its account, with the least rights; the passwords are generated and never shown.",
  "Base des données": "Data database", "Base des journaux": "Journal database", "Compte de l’application": "Application account", "Compte de migration": "Migration account",
  "Je garde ces données : l’installation les complète sans rien effacer": "I keep these data: the installation completes them without erasing anything",
  "Compte": "Account", "Droits": "Rights", "Son mot de passe ": "Its password", "lecture et écriture sur": "read and write on", "; ajout, lecture et purge sur": "; insert, read and purge on",
  "sur ce serveur, jamais affiché": "on this server, never shown", "schéma et données, sur toutes les bases (installateur, mises à jour)": "schema and data, on every database (installer, updates)",
  "Une base déjà présente est conservée ; un compte qui existe reçoit un nouveau mot de passe et exactement ces droits.": "A database already there is kept; an account that exists gets a new password and exactly these rights.",
  "Base": "Database", "Inventaire (DuckDB)": "Inventory (DuckDB)", "Sur ce serveur": "On this server", "Sur le serveur de la base": "On the database server",
  "Compte SSH sur ce serveur": "SSH account on that server", "Clé SSH (sur ce serveur-ci)": "SSH key (on this server)", "Une fois, en root sur le serveur de la base :": "Once, as root on the database server:",
  "des tables (non lisibles avec ce compte)": "tables (not readable with this account)",
  // Web interface, network
  "Le conteneur de l’interface est publié sur un port de ce serveur. L’adresse publique est celle que les utilisateurs taperont : elle sert aux liens des e-mails et à la protection des formulaires.": "The container of the interface is published on a port of this server. The public address is the one the users will type: it serves the links of the e-mails and the protection of the forms.",
  "Adresse publique": "Public address", "Port publié": "Published port",
  "Un reverse proxy de l’entreprise (F5, HAProxy, httpd existant) peut se placer devant ce port : l’adresse publique est alors la sienne. Pour que BornToShare le publie lui-même avec httpd, choisissez le mode Hybride.": "A reverse proxy of the company (F5, HAProxy, an existing httpd) may stand in front of this port: the public address is then its own. For BornToShare to publish it itself with httpd, choose the Hybrid mode.",
  "L’interface tourne en service Node.js, sur 127.0.0.1:3000 ; Apache httpd la publie sous votre nom. Sans certificat, en HTTP : le HTTPS se configure ensuite (certificat et clé dans .env, puis make deploy). Avec votre certificat et sa clé, en HTTPS.": "The interface runs as a Node.js service on 127.0.0.1:3000; Apache httpd publishes it under your name. Without a certificate, in HTTP: HTTPS is set later (certificate and key in .env, then make deploy). With your certificate and its key, in HTTPS.",
  "Nom d’hôte": "Host name", "Port": "Port", "Certificat": "Certificate", "Clé privée": "Private key", "(sur l’annexe)": "(on the annex)", "(facultatif : HTTPS)": "(optional: HTTPS)", "vide : HTTP": "empty: HTTP",
  "httpd, Node.js et les services sur la même machine : rien à ouvrir entre serveurs.": "httpd, Node.js and the services on the same machine: nothing to open between servers.",
  "Le serveur web de l’entreprise (une DMZ par exemple) : seuls les ports des services lui sont ouverts ici.": "The web server of the company (in a DMZ for instance): only the ports of the services are opened to it here.",
  "Réseau entre les serveurs": "Network between the servers", "Les autres serveurs joignent des ports de ce serveur, publiés ici et ouverts à leur adresse seulement.": "The other servers reach ports of this server, published here and opened to their address only.",
  "Navigateurs": "Browsers", "réseau des utilisateurs": "network of the users", "Ce serveur, vu des autres serveurs": "This server, as the other servers see it",
  "Port de l’authentification": "Port of the authentication", "Port du core": "Port of the core", "Port du module 5S": "Port of the 5S module",
  "Vérifier depuis l’annexe": "Check from the annex", "Le certificat et la clé sur l’annexe, le nom publié, son adresse IP, et le nom de ce serveur vu d’elle.": "The certificate and the key on the annex, the published name, its IP address, and the name of this server as it sees it.",
  "Valkey en TLS (recommandé) : la file des travaux chiffrée entre les deux serveurs": "Valkey in TLS (recommended): the job queue encrypted between the two servers",
  "Certificats": "Certificates", "Source des certificats": "Source of the certificates", "Autorité de l’installation": "Authority of the installation", "PKI de l’entreprise (AD CS…)": "Company PKI (AD CS…)",
  "BornToShare crée sa propre autorité et signe les certificats de Valkey et de l’agent du worker : rien à fournir.": "BornToShare creates its own authority and signs the certificates of Valkey and of the agent of the worker: nothing to provide.",
  "Chaîne de l’autorité": "Chain of the authority", "sur ce serveur": "on this server", "sur le serveur du worker": "on the worker server",
  "Certificat de Valkey": "Valkey certificate", "Clé de Valkey": "Valkey key", "Certificat de l’agent": "Agent certificate", "Clé de l’agent": "Agent key",
  "Les certificats délivrés par votre PKI : celui de Valkey pour le nom de ce serveur vu du worker, celui de l’agent pour le nom du serveur du worker. Ils sont vérifiés au déploiement (clé, nom, date, chaîne).": "The certificates issued by your PKI: the one of Valkey for the name of this server as the worker sees it, the one of the agent for the name of the worker server. They are checked at the deployment (key, name, date, chain).",
  "Vérifier depuis le worker": "Check from the worker", "Le nom de ce serveur résolu par le serveur du worker.": "The name of this server resolved by the worker server.",
  "Le worker sur": "The worker on", "Annexe prête.": "Annex ready.", "Annexe lue.": "Annex read.", "À corriger : voir la liste.": "To fix: see the list.", "Annexe injoignable : voir la liste.": "Annex unreachable: see the list.",
  "Serveur du worker lu.": "Worker server read.", "Serveur du worker injoignable : voir la liste.": "Worker server unreachable: see the list.",
  "Serveur du worker, adresse IP et compte SSH requis.": "Worker server and SSH account required.", "Serveur annexe, adresse IP et compte SSH requis.": "Annex server and SSH account required.",
  "Donner d’abord le nom de ce serveur, vu des autres serveurs.": "Give first the name of this server, as the other servers see it.",
  "Donner d’abord le nom du contrôleur de domaine.": "Give first the name of the domain controller.", "Vérification…": "Checking…", "Connexion…": "Connecting…", "Lecture…": "Reading…", "Envoi…": "Sending…",
  "Serveurs de fichiers : des noms ou des adresses, séparés par des virgules.": "File servers: names or addresses, separated by commas.",
  "certificat, clé, adresse IP, nom de ce serveur": "certificate, key, IP address, name of this server", "Vérification depuis l’annexe": "Check from the annex",
  "sans certificat": "without a certificate", "HTTP ; HTTPS à configurer ensuite": "HTTP; HTTPS to set later", "Certificat (annexe)": "Certificate (annex)", "Clé privée (annexe)": "Private key (annex)",
  "introuvable": "not found", "Certificat et clé": "Certificate and key", "la clé est celle du certificat": "the key is the one of the certificate", "vont ensemble": "match", "ne vont pas ensemble": "do not match",
  "Nom publié": "Published name", "couvert": "covered", "non couvert (avertissement dans les navigateurs)": "not covered (warning in the browsers)", "Validité du certificat": "Validity of the certificate", "pas expiré": "not expired",
  "Adresse IP de l’annexe": "IP address of the annex", "c’est la sienne": "it is its own", "Ce serveur, vu de l’annexe": "This server, as the annex sees it", "nom inconnu de l’annexe (DNS ou /etc/hosts)": "name unknown to the annex (DNS or /etc/hosts)",
  "Ce serveur, vu du worker": "This server, as the worker sees it", "nom inconnu du worker (DNS ou /etc/hosts)": "name unknown to the worker (DNS or /etc/hosts)", "injoignable": "unreachable",
  // Administrator, summary, stages
  "Le premier compte local. Il ouvre l’assistant de premier lancement (annuaire, serveurs, dossiers). Mot de passe provisoire, changé à la première connexion.": "The first local account. It opens the first-start assistant (directory, servers, folders). Temporary password, changed at the first sign-in.",
  "Identifiant": "Login", "E-mail": "E-mail", "Confirmer": "Confirm", "12 caractères": "12 characters", "minuscule": "lowercase", "majuscule": "uppercase", "chiffre": "digit",
  "caractère spécial": "special character", "sans l’identifiant": "without the login", "confirmé": "confirmed",
  "Serveur par serveur. L’étape 1 prépare les bases et la configuration ; l’étape 2 démarre tout, d’elle-même. Rien n’est effacé, tout peut être rejoué.": "Server by server. Stage 1 prepares the databases and the configuration; stage 2 starts everything, by itself. Nothing is erased, everything can be run again.",
  "Ce serveur ": "This server", "Services": "Services", "Interface": "Interface", "Ports ouverts": "Open ports", "Pour le worker": "For the worker", "Installée par": "Installed by", "Installé par": "Installed by",
  "Accès": "Access", "Adresse": "Address", "celui de votre proxy": "the one of your proxy", "aucun : HTTP, HTTPS à configurer ensuite": "none: HTTP, HTTPS to set later",
  "Bases": "Databases", "Comptes": "Accounts", " · mots de passe générés": " · generated passwords", "Réglages": "Settings", "paquet à copier": "package to copy",
  "autorité de l’installation": "authority of the installation", "PKI de l’entreprise": "company PKI", "Préparation": "Preparation", "Bases, comptes et configuration, depuis l’installateur.": "Databases, accounts and configuration, from the installer.",
  "Installation en cours": "Installation in progress", "Préparation arrêtée": "Preparation stopped", "Corriger, puis relancer : rien n’est effacé.": "Fix, then run again: nothing is erased.",
  "L’installation s’est arrêtée : corriger puis relancer (rien n’est effacé).": "The installation stopped: fix, then run again (nothing is erased).", "Installation refusée": "Installation refused",
  "Étape 1 terminée": "Stage 1 done", "Bases, comptes, administrateur et configuration sont prêts. Le déploiement a démarré": "Databases, accounts, administrator and configuration are ready. The deployment has started",
  "Depuis ce serveur, sans commande à taper. Rien n’est effacé : tout peut être rejoué.": "From this server, without a command to type. Nothing is erased: everything can be run again.",
  "En attente du déploiement…": "Waiting for the deployment…", "Le déploiement ne démarre pas.": "The deployment does not start.", "Sur le serveur, lancer": "On the server, run",
  ": il reprend au même point.": ": it resumes at the same point.", "Le déploiement s’est arrêté": "The deployment stopped", "Corriger, puis": "Fix, then",
  "sur le serveur : il reprend tout, sans rien effacer.": "on the server: it takes everything again, without erasing anything.", "Arrêté": "Stopped",
  "BornToShare est prêt": "BornToShare is ready", "Connectez-vous avec": "Sign in with",
  "et changez son mot de passe provisoire : l’assistant de premier lancement prend le relais. L’installateur s’arrête de lui-même dans 3 minutes.": "and change its temporary password: the first-start assistant takes over. The installer stops by itself in 3 minutes.",
  "Télécharger le rapport d’installation": "Download the installation report",
  "Ce qui tourne où, les ports ouverts, les comptes créés, les certificats et les journaux ; il reste aussi sur le serveur, à côté du journal de l’installation, et": "What runs where, the ports opened, the accounts created, the certificates and the journals; it also stays on the server, beside the journal of the installation, and",
  "le refait.": "writes it again.", "Préparation en cours…": "Preparation in progress…", "Déploiement en cours…": "Deployment in progress…",
  "Saisie reprise là où elle en était (les mots de passe et les vérifications sont à refaire).": "Input resumed where it was (passwords and checks are to be done again).",
  "avec les droits root": "with root rights", "(compte sans sudo, Podman, port 8460 ouvert à ce serveur seulement).": "(account without sudo, Podman, port 8460 opened to this server only).",
  "Podman : services, Valkey": "Podman: services, Valkey", "Podman : services, Valkey, interface": "Podman: services, Valkey, interface",
  "le déploiement construit les images et l’interface (direct ou par le proxy du système) ; sans accès, installer le kit hors ligne": "the deployment builds the images and the interface (directly or through the proxy of the system); without access, install the offline kit",
  "Messagerie": "E-mail", "Gouvernance": "Governance", "plus tard": "later", "Conservée": "Kept",
  "Interface web annexe": "Annex web interface",
  "Heure synchronisée": "Clock synchronised", "sudo sans mot de passe": "sudo without password", "Python 3.14": "Python 3.14",
  "Node.js 26 ou plus": "Node.js 26 or later", "Port 8443": "Port 8443", "firewalld": "firewalld", "kinit": "kinit", "httpd": "httpd", "mod_ssl": "mod_ssl",
  "SELinux : httpd vers l’interface (annexe)": "SELinux: httpd to the interface (annex)", "httpd et l’interface": "httpd and the interface",
  "httpd et mod_ssl (Node.js vient dans le paquet)": "httpd and mod_ssl (Node.js comes in the package)", "httpd sur ce serveur": "httpd on this server",
  "httpd sur l’annexe": "httpd on the annex", "le worker": "the worker", "l’adresse de l’annexe": "the address of the annex", "l’annexe": "the annex",
  "publiée sur un port, ou par votre reverse proxy": "published on a port, or by your reverse proxy", "un conteneur Podman": "a Podman container",
  "Python et systemd": "Python and systemd",
  "Le serveur BornToShare": "The BornToShare server", "Serveur BornToShare": "BornToShare server", "Vérifier le serveur BornToShare": "Check the BornToShare server",
  "Ce poste prépare l’installation (bases, comptes, configuration), puis l’envoie à ce serveur par SSH et l’y déploie. Ensuite ce serveur est autonome : sauvegardes et mises à jour s’y font. Le mot de passe sert une seule fois, comme pour les autres serveurs.": "This workstation prepares the installation (databases, accounts, configuration), then sends it to that server over SSH and deploys it there. That server is then autonomous: backups and updates are done there. The password is used once, as for the other servers.",
  "le serveur BornToShare": "the BornToShare server", "renseigner son serveur, puis « Vérifier le serveur BornToShare »": "fill in its server, then « Check the BornToShare server »",
  "Connexion SSH au serveur BornToShare": "SSH connection to the BornToShare server", "le déploiement y installe BornToShare en root": "the deployment installs BornToShare there as root",
  "sudo sans mot de passe (serveur BornToShare)": "sudo without password (BornToShare server)", "Version d’EL": "EL version", "Ce poste": "This workstation", "Rôle": "Role", "Garde": "Keeps",
  "prépare l’installation, l’envoie par SSH et suit le déploiement": "prepares the installation, sends it over SSH and follows the deployment", ".env et la clé du déploiement": ".env and the key of the deployment",
  "Serveur BornToShare lu.": "BornToShare server read.", "Serveur BornToShare injoignable : voir la liste.": "BornToShare server unreachable: see the list.",
  "Serveur BornToShare et compte SSH requis.": "BornToShare server and SSH account required.",
  "Tester l’accès": "Test the access", "Test…": "Testing…", "Serveur PostgreSQL et port d’abord.": "PostgreSQL server and port first.",
  "Avec le core": "With the core", "API, scanner et inventaire, toujours ensemble": "API, scanner and inventory, always together",
  "Le serveur du module 5S": "The 5S module server", "Serveur du module 5S": "5S module server", "Vérifier le serveur du module 5S": "Check the 5S module server",
  "L’API du module, son scanner (il parcourt les serveurs de fichiers : près d’eux) et son inventaire, ensemble sur ce serveur. Il suit le type d’installation. Le mot de passe sert une seule fois.": "The API of the module, its scanner (it walks the file servers: close to them) and its inventory, together on this server. It follows the type of installation. The password is used once.",
  "renseigner son serveur, puis « Vérifier le serveur du module 5S »": "fill in its server, then « Check the 5S module server »", "Connexion SSH au module 5S": "SSH connection to the 5S module",
  "le déploiement y installe le module en root": "the deployment installs the module there as root", "les conteneurs du module": "the containers of the module",
  "les environnements du module": "the environments of the module", "Kerberos vers les serveurs Windows (scanner)": "Kerberos to the Windows servers (scanner)",
  "Serveur du module 5S lu.": "5S module server read.", "Serveur du module 5S injoignable : voir la liste.": "5S module server unreachable: see the list.",
  "Serveur du module 5S et compte SSH requis.": "5S module server and SSH account required.", "Serveur du worker ": "Worker server", "systemd : auth, core, Valkey (Valkey du système)": "systemd: auth, core, Valkey (system Valkey)",
};

// Texts with values in them: [French pattern, English replacement ($1… the values, translated when they are words)]
const PATTERNS = [
  [/^Étape (\d+) sur (\d+)$/, "Step $1 of $2"],
  [/^(.+) (\(worker\))$/, (m, a) => `${tr(a)} (worker)`],
  [/^(.+) \(annexe\)$/, (m, a) => `${tr(a)} (annex)`],
  [/^(.+) \(module 5S\)$/, (m, a) => `${tr(a)} (5S module)`],
  [/^(.+) \(inventaire 5S\)$/, (m, a) => `${tr(a)} (5S inventory)`], [/^(.+) \(lac Parquet\)$/, (m, a) => `${tr(a)} (Parquet lake)`],
  [/^Serveur de (l’inventaire 5S|le lac Parquet 5S)$/, (m, a) => (a.startsWith("l’") ? "5S inventory server" : "5S Parquet lake server")],
  [/^Serveur de (l’inventaire 5S|le lac Parquet 5S) injoignable : voir la liste\.$/, (m, a) => `${a.startsWith("l’") ? "5S inventory" : "5S Parquet lake"} server unreachable: see the list.`],
  [/^(.+) \((existe|créé par le déploiement), sur (.+)\) : (\d+) Go au moins, (\d+) Go conseillés$/, (m, path, state, on, a, b) => `${path} (${state === "existe" ? "exists" : "made by the deployment"}, on ${on}): ${a} GB at least, ${b} GB advised`],
  [/^(.+) \(serveur BornToShare\)$/, (m, a) => `${tr(a)} (BornToShare server)`],
  [/^(.+) \(ce serveur\)$/, (m, a) => `${tr(a)} (this server)`],
  [/^Mémoire$/, "Memory"], [/^Processeurs$/, "Processors"],
  [/^(.+) : ([\d,.]+ Go) au moins, ([\d,.]+ Go) conseillés$/, (m, a, b, c) => `${a} : ${b.replace("Go", "GB")} at least, ${c.replace("Go", "GB")} advised`],
  [/^(\d+) au moins, (\d+) conseillés$/, "$1 at least, $2 advised"],
  [/^PostgreSQL joignable : (.+), (\d+) ms(, TLS proposé)?$/, (m, a, b, c) => `PostgreSQL reachable: ${a}, ${b} ms${c ? ", TLS offered" : ""}`],
  [/^Injoignable(.*) : (.+)$/, "Unreachable$1: $2"],
  [/^([\d,.]+) Go : sous le minimum, l’installation peut continuer$/, "$1 GB: below the minimum, the installation can go on"],
  [/^([\d,.]+) Go$/, "$1 GB"], [/^(\d+) Go libres$/, "$1 GB free"],
  [/^Docker (.+) trouvé : Podman requis \((.+)\)$/, "Docker $1 found: Podman required ($2)"], [/^Docker (.+) présent, Podman utilisé$/, "Docker $1 present, Podman used"],
  [/^absents : (usermod .+)$/, "missing: $1"], [/^non : (loginctl enable-linger .+)$/, "no: $1"],
  [/^→ (.+), vu de ce serveur$/, "→ $1, as this server sees it"],
  [/^(.+) résolu sur (.+)$/, "$1 resolved on $2"],
  [/^(.+), avec la clé de BornToShare$/, "$1, with the BornToShare key"],
  [/^SMB (ouvert|fermé), WinRM (ouvert|fermé)$/, (m, a, b) => `SMB ${tr(a)}, WinRM ${tr(b)}`],
  [/^Serveur (.+)$/, "Server $1"],
  [/^(\d+) s$/, "$1 s"],
  [/^Lue? le (.+)\.$/, "Read on $1."],
  [/^jusqu’au (.+)$/, "until $1"],
  [/^expiré \((.+)\)$/, "expired ($1)"],
  [/^(.+) base\(s\)$/, "$1 database(s)"],
  [/^injoignable : (.+)$/, "unreachable: $1"],
  [/^absent : (.+)$/, "missing: $1"],
  [/^(.+) : ouverte par le pare-feu de ce serveur$/, "$1: opened by the firewall of this server"],
  [/^l’annexe a (.+)$/, "the annex has $1"],
  [/^le certificat couvre (.+)$/, "the certificate covers $1"],
  [/^SSH, compte (.+)$/, "SSH, account $1"],
  [/^ici, puis sur (.+)$/, "here, then on $1"],
  [/^Le worker joint ici le core \((\d+)\) et Valkey \((.+)\), ouverts à (.+) seulement ; ce serveur joint son agent en HTTPS sur 8443, ouvert à ce serveur seulement\.$/,
    "The worker reaches here the core ($1) and Valkey ($2), opened to $3 only; this server reaches its agent in HTTPS on 8443, opened to this server only."],
];

const original = new WeakMap();   // node → its French text
export function tr(text) {
  if (LANG === "fr" || typeof text !== "string") return text;
  const core = text.trim();
  if (!core) return text;
  const found = lookup(core);
  return found === null ? text : text.replace(core, found);
}
function lookup(core) {
  if (Object.prototype.hasOwnProperty.call(EN, core)) return EN[core];
  for (const [re, rep] of PATTERNS) if (re.test(core)) return core.replace(re, rep);
  return null;
}
const ATTRS = ["placeholder", "aria-label", "title"];
export function translate(root = document.body) {
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
    acceptNode: (n) => (n.parentElement && !n.parentElement.closest("script, style, code, .mono-keep") ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT),
  });
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    // The French text: the one kept when the node still shows what was written last, else the one the script put
    const seen = original.get(n);
    const fr = seen && seen.out === n.nodeValue ? seen.fr : n.nodeValue;
    const out = LANG === "fr" ? fr : tr(fr);
    original.set(n, { fr, out });
    if (n.nodeValue !== out) n.nodeValue = out;
  }
  root.querySelectorAll?.("[placeholder], [aria-label], [title]").forEach((el) => {
    for (const a of ATTRS) {
      if (!el.hasAttribute(a)) continue;
      const key = `data-fr-${a}`;
      if (!el.hasAttribute(key)) el.setAttribute(key, el.getAttribute(a));
      const out = LANG === "fr" ? el.getAttribute(key) : tr(el.getAttribute(key));
      if (el.getAttribute(a) !== out) el.setAttribute(a, out);
    }
  });
  document.documentElement.lang = LANG;
}
// The page as it changes (screens drawn by the script): translated as it comes
let pending = false;
const observer = new MutationObserver(() => {
  if (LANG === "fr" || pending) return;
  pending = true;
  queueMicrotask(() => { pending = false; observer.disconnect(); translate(); watch(); });
});
function watch() { observer.observe(document.body, { childList: true, subtree: true, characterData: true }); }
export function setLang(lang) {
  LANG = lang === "en" ? "en" : "fr";
  localStorage.setItem(KEY, LANG);
  observer.disconnect();
  translate();
  watch();
  document.querySelectorAll("[data-lang]").forEach((b) => b.classList.toggle("is-on", b.dataset.lang === LANG));
}
export function startI18n() { setLang(LANG); }
