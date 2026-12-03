# Security policy

BornToShare changes Active Directory groups and NTFS permissions: security reports are taken seriously.

## Reporting a vulnerability

Please **do not open a public issue**. Report it privately through GitHub:
**Security › Report a vulnerability** on this repository (private vulnerability reporting).

Include the affected component (frontend-service, auth-service, core-service, capsule-runner, wizard-ui), the
version or commit, the steps to reproduce and the impact you observed. You will get an answer within a few days;
a fix is published with a security advisory once it is available.

## Supported versions

| Version | Supported |
|---|---|
| latest release and `main` | ✅ |
| older releases | ❌ |

## Scope

In scope: the code of this repository and its deployment scripts. The licensed 5S module, Active Directory, Windows
file servers and the infrastructure of an installation are out of scope.
