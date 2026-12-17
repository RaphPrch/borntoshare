"""Where BornToShare runs: this server, an annex web server, a worker on another server.

Three ways to install, each checked here and turned into .env lines (read by scripts/deploy.sh, never a password):

- containers  every service and the web interface in Podman on this host (the web interface on a published port);
- hybrid      the services in Podman; the web interface a Node.js service published by Apache httpd, on this host or
              on an annex web server (then the ports of auth and core are published here, open to that server only);
- native      every service a systemd unit with its own Python environment, Valkey of the system, the web interface
              published by httpd (on this host or an annex web server).
"""
from __future__ import annotations

import ipaddress
import re
import socket
from typing import Any

MODES = ("containers", "hybrid", "native")
_HOST = re.compile(r"^(?=.{1,253}$)[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$")
_PATH = re.compile(r"^/[A-Za-z0-9._/-]{1,250}$")
_USER = re.compile(r"^[a-z_][a-z0-9_.-]{0,31}$")
_EMAIL = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
SMTP_SECURITY = ("starttls", "tls", "none")
SYSLOG_TRANSPORTS = ("udp", "tcp", "tls")
SYSLOG_FORMATS = ("rfc5424", "cef", "json")
SYSLOG_FACILITIES = ("local0", "local1", "local2", "local3", "local4", "local5", "local6", "local7", "user", "auth", "daemon")
SEVERITIES = ("info", "warning", "high", "critical")
# Ports of the services published to the annex web server (hybrid), or their local ports (native)
DEFAULT_PORTS = {"auth": 8101, "core": 8102, "fives": 8105}


class PlanError(ValueError):
    pass


LOOPBACK_NAMES = {"localhost", "localhost.localdomain", "ip6-localhost"}
# The host seen from a container (rootless Podman, pasta): a service of this server published on its ports. Its own
# IP address does not reach it from a container (pasta gives the container the host's address)
HOST_FROM_CONTAINERS = "host.containers.internal"


def host_from_here(host: str) -> str:
    """The address the wizard and its database tool (on the host, where host.containers.internal does not resolve)
    connect to: for host.containers.internal, the address of this server that pasta gives the containers (the one of
    the default route, so the same rule of pg_hba.conf applies); else host."""
    if str(host or "").strip().lower() != HOST_FROM_CONTAINERS:
        return host
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.connect(("192.0.2.1", 9))  # no packet sent: only the choice of the route
        return probe.getsockname()[0]


def is_loopback(host: Any) -> bool:
    """localhost, 127.x or ::1: this machine as a program sees it (in a container, the container itself)."""
    text = str(host or "").strip().strip("[]").lower()
    if text in LOOPBACK_NAMES:
        return True
    try:
        return ipaddress.ip_address(text).is_loopback
    except ValueError:
        return False


def is_this_server(host: Any, this_server: dict[str, Any] | None) -> bool:
    """localhost, or the name or one of the addresses of this server (as scripts/host-check.sh read them)."""
    text = str(host or "").strip().strip("[]").lower()
    if is_loopback(text):
        return True
    this_server = this_server or {}
    name = str(this_server.get("host") or "").lower()
    if name and text and (text == name or text.split(".")[0] == name.split(".")[0]):
        return True
    return text in {str(a).lower() for a in this_server.get("addresses") or []}


def check_database_host(db_host: Any, deploy: dict[str, Any] | None, this_server: dict[str, Any] | None = None) -> None:
    """PostgreSQL on this server is fine, but the services in containers reach it by host.containers.internal only."""
    if deploy and deploy["mode"] in ("containers", "hybrid") and is_this_server(db_host, this_server):
        raise PlanError(f"Serveur PostgreSQL : sur ce serveur, indiquez {HOST_FROM_CONTAINERS}. Vu d'un conteneur, localhost "
                        "est le conteneur lui-même, et l'adresse de ce serveur ne mène pas à lui (Podman sans root) ; "
                        "PostgreSQL doit écouter sur une adresse de ce serveur (listen_addresses, pg_hba.conf).")


def _host(value: Any, label: str) -> str:
    text = str(value or "").strip()
    try:
        ipaddress.ip_address(text)
        return text
    except ValueError:
        pass
    if not _HOST.match(text):
        raise PlanError(f"{label} : un nom d'hôte ou une adresse IP.")
    return text


def _port(value: Any, label: str, default: int) -> int:
    try:
        port = int(value if value not in (None, "") else default)
    except (TypeError, ValueError) as exc:
        raise PlanError(f"{label} : un port de 1 à 65535.") from exc
    if not 1 <= port <= 65535:
        raise PlanError(f"{label} : un port de 1 à 65535.")
    return port


def _path(value: Any, label: str) -> str:
    text = str(value or "").strip()
    if not _PATH.match(text) or "/../" in text or text.endswith("/.."):
        raise PlanError(f"{label} : un chemin absolu (lettres, chiffres, . _ - /).")
    return text


def _origin(value: Any) -> str:
    text = str(value or "").strip().rstrip("/")
    match = re.match(r"^(https?)://([^/:\s]+)(?::(\d{1,5}))?$", text)
    if not match:
        raise PlanError("Adresse publique : https://nom[:port], sans chemin.")
    _host(match.group(2), "Adresse publique")
    if match.group(3):
        _port(match.group(3), "Adresse publique", 443)
    return text


def validate_deploy(raw: dict[str, Any] | None, fives: bool) -> dict[str, Any] | None:
    """The deployment checked and normalized (None: not given, the .env stays as it is)."""
    if not raw:
        return None
    mode = str(raw.get("mode") or "containers")
    if mode not in MODES:
        raise PlanError("Type d'installation : conteneurs, hybride ou sans conteneur.")
    out: dict[str, Any] = {"mode": mode, "worker": validate_worker(raw.get("worker")), "core": validate_core(raw.get("core")),
                           "fives_server": validate_fives_server(raw.get("fives_server"), fives)}
    web = raw.get("web") or {}
    if mode == "containers":
        out["web"] = {"origin": _origin(web.get("origin")), "published_port": _port(web.get("published_port"), "Port publié", 3000)}
        return out
    location = "annex" if web.get("location") == "annex" else "local"
    server_name = _host(web.get("server_name"), "Nom d'hôte de l'interface")
    # HTTP by default: without certificate the interface is published in HTTP (port 80), HTTPS is set later
    # (B2S_WEB_CERT, B2S_WEB_KEY, then make deploy: docs/installation.md); with both, HTTPS (port 443)
    cert, key = str(web.get("cert") or "").strip(), str(web.get("key") or "").strip()
    if bool(cert) != bool(key):
        raise PlanError("Certificat et clé privée : les deux pour HTTPS, ou aucun pour HTTP (HTTPS configurable ensuite).")
    tls = bool(cert)
    https_port = _port(web.get("https_port"), "Port de l'interface", 443 if tls else 80)
    if tls and https_port == 80:
        raise PlanError("Port 80 avec un certificat : HTTPS se publie sur 443 (ou un autre port).")
    scheme, default_port = ("https", 443) if tls else ("http", 80)
    out["web"] = {
        "location": location, "server_name": server_name, "https_port": https_port,
        "cert": _path(cert, "Certificat") if tls else "", "key": _path(key, "Clé privée") if tls else "",
        "origin": f"{scheme}://{server_name}" + ("" if https_port == default_port else f":{https_port}"),
    }
    ports = {name: _port((raw.get("network") or {}).get(f"{name}_port"), f"Port {name}", default) for name, default in DEFAULT_PORTS.items()}
    if len(set(ports.values())) != len(ports):
        raise PlanError("Chaque service a son propre port.")
    network: dict[str, Any] = {"ports": ports}
    if location == "annex":
        net = raw.get("network") or {}
        network.update({
            "web_host": _host(net.get("web_host"), "Serveur annexe"),
            "web_ip": str(ipaddress.ip_address(str(net.get("web_ip") or "").strip())) if _is_ip(net.get("web_ip")) else _fail("Adresse IP du serveur annexe : une adresse IP (règle de pare-feu)."),
            "api_host": _host(net.get("api_host"), "Ce serveur, vu de l'annexe"),
            "push": "bundle" if net.get("push") == "bundle" else "ssh",
        })
        if network["push"] == "ssh":
            user = str(net.get("ssh_user") or "").strip()
            if not _USER.match(user):
                raise PlanError("Compte SSH : un nom de compte (root, ou un compte avec sudo).")
            network["ssh_user"] = user
            # The key of the deployment is made and installed by the wizard (scripts/remote/ssh-setup.sh): a path is
            # only kept from an earlier installation that named its own
            key = str(net.get("ssh_key") or "").strip()
            if key:
                if not re.match(r"^(~/|/)[A-Za-z0-9._/-]{1,250}$", key):
                    raise PlanError("Clé SSH : un chemin sur ce serveur (~/.ssh/id_ed25519).")
                network["ssh_key"] = key
    if location == "annex" and (is_loopback(network["web_host"]) or is_loopback(network["web_ip"])):
        raise PlanError("Serveur annexe : c'est ce serveur. Choisissez « Ce serveur » pour l'interface.")
    out["network"] = network
    out["fives"] = bool(fives)
    worker = out["worker"]
    if worker and location == "annex" and worker["api_host"] != network["api_host"]:
        raise PlanError("Ce serveur, vu des autres serveurs : un seul nom pour l'annexe et le worker.")
    return out


def _abs_path(value: Any, label: str) -> str:
    path = str(value or "").strip()
    if not re.match(r"^/[A-Za-z0-9._/-]{1,250}$", path):
        raise PlanError(f"{label} : un chemin absolu.")
    return path


def validate_fives_server(raw: dict[str, Any] | None, fives: bool) -> dict[str, Any] | None:
    """The 5S module on another server (None: with the core). Its three processes there (scripts/fives/), its packs
    played from the server of BornToShare; this server as the module names it (api_host) for the core it calls."""
    if not fives or not raw or raw.get("location") != "remote":
        return None
    host = _host(raw.get("host"), "Serveur du module 5S")
    if is_loopback(host):
        raise PlanError("Serveur du module 5S : c'est ce serveur. Choisissez « Avec le core ».")
    if not _is_ip(raw.get("ip")):
        raise PlanError("Serveur du module 5S : son adresse IP (vérifier le serveur).")
    user = str(raw.get("ssh_user") or "").strip()
    if not _USER.match(user):
        raise PlanError("Compte SSH du module 5S : un nom de compte (root, ou un compte avec sudo).")
    return {"host": host, "ip": str(ipaddress.ip_address(str(raw["ip"]).strip())), "ssh_user": user,
            "api_host": _host(raw.get("api_host"), "Ce serveur, vu du serveur du module 5S")}


def validate_core(raw: dict[str, Any] | None) -> dict[str, Any] | None:
    """Authentication, core and Valkey on another server than the one of the wizard (None: here). The wizard prepares the
    installation here, then sends it there and deploys it there (scripts/remote/push-install.sh)."""
    if not raw or raw.get("location") != "remote":
        return None
    host = _host(raw.get("host"), "Serveur BornToShare")
    if is_loopback(host):
        raise PlanError("Serveur BornToShare : c'est ce serveur. Choisissez « Ce serveur ».")
    if not _is_ip(raw.get("ip")):
        raise PlanError("Serveur BornToShare : son adresse IP (vérifier le serveur).")
    user = str(raw.get("ssh_user") or "").strip()
    if not _USER.match(user):
        raise PlanError("Compte SSH du serveur BornToShare : un nom de compte (root, ou un compte avec sudo).")
    return {"host": host, "ip": str(ipaddress.ip_address(str(raw["ip"]).strip())), "ssh_user": user}


def validate_worker(raw: dict[str, Any] | None) -> dict[str, Any] | None:
    """A worker on another server (None: on this server). Its server, its address (firewall of this server), the SSH
    account of the deployment (its key installed by « Vérifier le serveur du worker »), this server as the worker names
    it, Valkey in TLS or not, and the source of the certificates: the authority of this installation, or the PKI of the
    company (the files given: on this server for Valkey and the chain, on the worker server for its agent)."""
    if not raw or raw.get("location") != "remote":
        return None
    host = _host(raw.get("host"), "Serveur du worker")
    if is_loopback(host):
        raise PlanError("Serveur du worker : c'est ce serveur. Choisissez « Ce serveur » pour le worker.")
    if not _is_ip(raw.get("ip")):
        raise PlanError("Adresse IP du serveur du worker : une adresse IP (règle de pare-feu).")
    user = str(raw.get("ssh_user") or "").strip()
    if not _USER.match(user):
        raise PlanError("Compte SSH du worker : un nom de compte (root, ou un compte avec sudo).")
    out: dict[str, Any] = {"host": host, "ip": str(ipaddress.ip_address(str(raw["ip"]).strip())), "ssh_user": user,
                           "api_host": _host(raw.get("api_host"), "Ce serveur, vu du worker"),
                           "valkey_tls": bool(raw.get("valkey_tls")), "tls_source": "pki" if raw.get("tls_source") == "pki" else "ca"}
    if out["tls_source"] == "pki":
        out["ca_file"] = _abs_path(raw.get("ca_file"), "Chaîne de l'autorité de l'entreprise")
        out["agent_cert"] = _abs_path(raw.get("agent_cert"), "Certificat de l'agent (sur le serveur du worker)")
        out["agent_key"] = _abs_path(raw.get("agent_key"), "Clé de l'agent (sur le serveur du worker)")
        if out["valkey_tls"]:
            out["valkey_cert"] = _abs_path(raw.get("valkey_cert"), "Certificat de Valkey (sur ce serveur)")
            out["valkey_key"] = _abs_path(raw.get("valkey_key"), "Clé de Valkey (sur ce serveur)")
    return out


def worker_env_lines(worker: dict[str, Any] | None) -> list[list[str]]:
    """The .env lines of a worker on another server (scripts/worker/, scripts/deploy.sh); none on this server."""
    if not worker:
        return [["B2S_WORKER_LOCATION", "local"]]
    lines = [["B2S_WORKER_LOCATION", "remote"], ["B2S_WORKER_HOST", worker["host"]], ["B2S_WORKER_IP", worker["ip"]],
             ["B2S_WORKER_SSH_USER", worker["ssh_user"]], ["B2S_API_HOST", worker["api_host"]],
             ["B2S_VALKEY_TLS", "1" if worker["valkey_tls"] else "0"], ["B2S_TLS_SOURCE", worker["tls_source"]]]
    if worker["tls_source"] == "pki":
        lines += [["B2S_TLS_CA_FILE", worker["ca_file"]], ["B2S_WORKER_TLS_CERT", worker["agent_cert"]], ["B2S_WORKER_TLS_KEY", worker["agent_key"]]]
        if worker["valkey_tls"]:
            lines += [["B2S_VALKEY_TLS_CERT", worker["valkey_cert"]], ["B2S_VALKEY_TLS_KEY", worker["valkey_key"]]]
    return lines


# The storage of the 5S module: its inventory in DuckDB (fives-analytics) with the module, or on a server of its own;
# its Parquet lake (the daily export) off, or in a local folder of a server of its own. On their own servers both run
# without container (scripts/fives/, roles analytics and lake), installed over SSH with the key of the deployment.
STORAGE_DEFAULT_DIRS = {"analytics": "/var/lib/borntoshare-fives/analytics", "lake": "/var/lib/borntoshare-fives/lake"}
_DIR = re.compile(r"^/[A-Za-z0-9._/-]{1,200}$")
_SYSTEM_DIR = re.compile(r"^/(tmp|proc|sys|dev|run)(/|$)")


def _storage_server(raw: dict[str, Any], role: str, label: str) -> dict[str, Any]:
    host = _host(raw.get("host"), label)
    if is_loopback(host):
        raise PlanError(f"{label} : c'est ce serveur. Choisissez un autre serveur.")
    if not _is_ip(raw.get("ip")):
        raise PlanError(f"{label} : son adresse IP (vérifier le serveur).")
    user = str(raw.get("ssh_user") or "").strip()
    if not _USER.match(user):
        raise PlanError(f"Compte SSH ({label}) : un nom de compte (root, ou un compte avec sudo).")
    folder = str(raw.get("dir") or STORAGE_DEFAULT_DIRS[role]).strip().rstrip("/")
    if not _DIR.match(folder) or ".." in folder or folder.count("/") < 2 or _SYSTEM_DIR.match(folder):
        raise PlanError(f"{label} : son dossier, un chemin absolu à au moins deux niveaux (/data/b2s-lake), hors /tmp, /proc, /sys, /dev, /run.")
    return {"location": "remote", "host": host, "ip": str(ipaddress.ip_address(str(raw["ip"]).strip())), "ssh_user": user, "dir": folder}


def validate_analytics(raw: dict[str, Any] | None, db_host: str = "") -> dict[str, Any]:
    """The inventory of the 5S module: with the module (podman-compose.yml, profile fives-analytics-local; native: the
    unit b2s-analytics), or on a server of its own."""
    raw = raw or {}
    location = str(raw.get("location") or "local")
    if location not in ("local", "remote"):
        raise PlanError("Inventaire 5S : avec le module ou sur un autre serveur.")
    if location == "local":
        return {"location": "local"}
    return _storage_server(raw, "analytics", "Serveur de l'inventaire 5S")


def validate_lake(raw: dict[str, Any] | None, analytics: dict[str, Any], db_host: str) -> dict[str, Any]:
    """The Parquet lake of the 5S module: off, or on a server of its own. It reads the inventory (on its server, then),
    the database of the module and the core."""
    raw = raw or {}
    location = str(raw.get("location") or "off")
    if location not in ("off", "remote"):
        raise PlanError("Lac Parquet 5S : aucun, ou sur un autre serveur.")
    if location == "off":
        return {"location": "off"}
    lake = _storage_server(raw, "lake", "Serveur du lac Parquet 5S")
    if analytics.get("location") != "remote":
        raise PlanError("Lac Parquet 5S : il lit l'inventaire du 5S, à placer alors sur un serveur à lui.")
    if analytics.get("host") == lake["host"] or analytics.get("ip") == lake["ip"]:
        raise PlanError("Lac Parquet 5S : un autre serveur que celui de l'inventaire.")
    if is_loopback(db_host) or str(db_host or "").strip().lower() == HOST_FROM_CONTAINERS:
        raise PlanError("Lac Parquet 5S : il joint PostgreSQL depuis son serveur ; donnez au serveur PostgreSQL un nom ou une adresse joignable du réseau.")
    lake["api_host"] = _host(raw.get("api_host"), "Ce serveur, vu du serveur du lac")
    return lake


def analytics_env_lines(analytics: dict[str, Any], db_host: str = "", lake: dict[str, Any] | None = None) -> list[list[str]]:
    """The .env lines of the storage of the module: none for an inventory with the module and no lake."""
    lines: list[list[str]] = []
    if analytics.get("location") == "remote":
        lines += [["B2S_ANALYTICS_HOST", analytics["host"]], ["B2S_ANALYTICS_IP", analytics["ip"]],
                  ["B2S_ANALYTICS_SSH_USER", analytics["ssh_user"]], ["B2S_ANALYTICS_DIR", analytics["dir"]]]
    if lake and lake.get("location") == "remote":
        lines += [["B2S_LAKE_LOCATION", "remote"], ["B2S_LAKE_HOST", lake["host"]], ["B2S_LAKE_IP", lake["ip"]],
                  ["B2S_LAKE_SSH_USER", lake["ssh_user"]], ["B2S_LAKE_DIR", lake["dir"]], ["B2S_API_HOST", lake["api_host"]]]
    return lines


def _is_ip(value: Any) -> bool:
    try:
        ipaddress.ip_address(str(value or "").strip())
        return True
    except ValueError:
        return False


def _fail(message: str) -> str:
    raise PlanError(message)


def env_lines(deploy: dict[str, Any] | None) -> list[list[str]]:
    """The .env lines of the deployment (no password): scripts/deploy.sh follows B2S_DEPLOY_MODE."""
    if not deploy:
        return []
    web = deploy["web"]
    lines = [["B2S_DEPLOY_MODE", deploy["mode"]], ["FRONTEND_PUBLIC_ORIGIN", web["origin"]]]
    core = deploy.get("core")
    worker = worker_env_lines(deploy.get("worker")) + (
        [["B2S_CORE_LOCATION", "remote"], ["B2S_CORE_HOST", core["host"]], ["B2S_CORE_IP", core["ip"]], ["B2S_CORE_SSH_USER", core["ssh_user"]]]
        if core else [["B2S_CORE_LOCATION", "local"]])
    fives_server = deploy.get("fives_server")
    worker += ([["B2S_FIVES_LOCATION", "remote"], ["B2S_FIVES_HOST", fives_server["host"]], ["B2S_FIVES_IP", fives_server["ip"]],
                ["B2S_FIVES_SSH_USER", fives_server["ssh_user"]]]
               + ([] if any(line[0] == "B2S_API_HOST" for line in worker) else [["B2S_API_HOST", fives_server["api_host"]]])
               if fives_server else [["B2S_FIVES_LOCATION", "local"]])
    if deploy["mode"] == "containers":
        return lines + [["FRONTEND_PUBLISHED_PORT", str(web["published_port"])]] + worker
    net = deploy["network"]
    lines += [["B2S_WEB_LOCATION", web["location"]], ["B2S_WEB_SERVER_NAME", web["server_name"]], ["B2S_WEB_HTTPS_PORT", str(web["https_port"])],
              ["B2S_WEB_CERT", web["cert"]], ["B2S_WEB_KEY", web["key"]],
              ["B2S_AUTH_PORT", str(net["ports"]["auth"])], ["B2S_CORE_PORT", str(net["ports"]["core"])], ["B2S_FIVES_PORT", str(net["ports"]["fives"])]]
    if web["location"] == "annex":
        lines += [["B2S_WEB_HOST", net["web_host"]], ["B2S_WEB_IP", net["web_ip"]], ["B2S_API_HOST", net["api_host"]], ["B2S_WEB_PUSH", net["push"]]]
        if net["push"] == "ssh":
            lines += [["B2S_WEB_SSH_USER", net["ssh_user"]]] + ([["B2S_WEB_SSH_KEY", net["ssh_key"]]] if net.get("ssh_key") else [])
    # B2S_API_HOST once: the annex and the worker name this server the same way (validate_deploy)
    return lines + [line for line in worker if not (line[0] == "B2S_API_HOST" and web["location"] == "annex")]
