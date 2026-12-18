# BornToShare, installable without Internet (RPM of the offline kit). Built by packaging/offline/build-kit.sh:
#   rpmbuild -bb --define "b2s_version 1.2.0" --define "b2s_release 1" --define "_sourcedir …" borntoshare.spec
# Source0 holds the release (the files of the repository) and offline/: the Python packages of every service built
# for Python %{b2s_python} (Kerberos included: no compiler on the server), the web interface already built and the
# Node.js runtime. Nothing is downloaded at the installation nor at the deployment. PostgreSQL is never in it: the
# database is external, already installed and configured.
#
# What it installs: /usr/share/borntoshare (read only) and /usr/bin/b2s-ctl. The installation itself (.env, secrets,
# backups) lives in the directory of « b2s-ctl init », never touched by an upgrade of this package.

%{!?b2s_version: %global b2s_version 0.0.0}
%{!?b2s_release: %global b2s_release 1}
%{!?b2s_python: %global b2s_python 3.14}

# The payload is installed as built: no debug package, no strip of Node.js, no byte-compilation with the Python of
# the build, no rewriting of shebangs, no requirement generated from the files (wheels and Node.js are self-contained)
%global debug_package %{nil}
%global __os_install_post %{nil}
%global __brp_mangle_shebangs %{nil}
AutoReqProv: no

Name:           borntoshare
Version:        %{b2s_version}
Release:        %{b2s_release}%{?dist}
Summary:        Access governance for Windows file shares, driven by Active Directory
License:        Apache-2.0
URL:            https://github.com/RaphPrch/borntoshare
Source0:        borntoshare-%{version}.tar.gz
ExclusiveArch:  x86_64

# What every way to install needs (scripts, make, wizard prerequisites). The rest depends on the way chosen and comes
# from the repositories of the distribution (install.sh of the kit installs it): Valkey, httpd, mod_ssl,
# krb5-workstation, samba-client without containers; Podman with them.
# /usr/bin/curl: curl or curl-minimal (the one of a minimal EL install; asking for « curl » would conflict with it)
Requires:       bash coreutils findutils grep sed gawk tar gzip xz make openssl /usr/bin/curl util-linux procps-ng iproute
Requires:       hostname diffutils python3 sudo
# The wizard and the database tool of the scripts run on the host in every mode, with the Python the wheels of the kit
# were built for: its executable (python3.14 in the AppStream of EL 9 and EL 10; python3 provides python3.12 on EL 10)
Requires:       /usr/bin/python%{b2s_python}
# The Node.js of the kit (official build) needs libatomic, in BaseOS
Requires:       libatomic

%description
BornToShare replaces e-mailed access requests and hand-made groups on Windows file shares: a user asks for access
to a folder, its guardian approves it, BornToShare applies it in Active Directory (group, member, NTFS ACL) and
records everything in a chained audit log. This package carries the release and its offline kit: the services
install without any access to Internet (Python packages, web interface, Node.js inside; container images in the
kit, beside the package). The PostgreSQL database is external and never installed by this package.

Start: b2s-ctl init --db-host <PostgreSQL server>, then b2s-ctl setup (docs/hors-ligne.md).

%prep
%setup -q

%build
# Everything was built by packaging/offline/build-kit.sh (wheels, interface): nothing to compile here

%install
install -d %{buildroot}%{_datadir}/borntoshare
cp -a . %{buildroot}%{_datadir}/borntoshare/
install -D -m 0755 packaging/rpm/b2s-ctl %{buildroot}%{_bindir}/b2s-ctl

%files
%license LICENSE NOTICE
%{_bindir}/b2s-ctl
%{_datadir}/borntoshare

%post
if [ "$1" -eq 1 ]; then
  echo "BornToShare $(cat %{_datadir}/borntoshare/offline/VERSION 2>/dev/null) : b2s-ctl init --db-host <serveur PostgreSQL>, puis b2s-ctl setup"
else
  echo "BornToShare mis à jour : b2s-ctl upgrade (nouvelle version dans l'installation, puis déploiement)"
fi

%preun
if [ "$1" -eq 0 ]; then
  echo "BornToShare retiré du système de paquets : l'installation (b2s-ctl home) et ses services restent ; b2s-ctl uninstall CONFIRM=yes avant, pour les retirer"
fi

%changelog
* Mon Dec 07 2026 RaphPrch <115169331+RaphPrch@users.noreply.github.com> - 0.0.0-1
- Offline kit as an RPM: release in /usr/share/borntoshare, b2s-ctl, no download at install nor deploy
