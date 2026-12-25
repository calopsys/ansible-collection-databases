# Calopsys Ansible Collection - databases

An Ansible collection that installs, manages and configures databases on Debian systems.

## Roles

| Role | Description |
|------|-------------|
| `calopsys.databases.postgresql` | PostgreSQL - standalone server or repmgr cluster, with pgbackrest backups |

## Requirements

- Ansible Core >= 2.20.0
- Target: Debian-based systems

## Installation

Create a `galaxy_requirements.yml` file:

```yaml
collections:
  - name: git@github.com:calopsys/ansible-collection-databases.git
    type: git
    version: "1.0.0"
```

Then run:
```bash
ansible-galaxy collection install -r galaxy_requirements.yml
```

## Usage

### PostgreSQL

Deploy a standalone PostgreSQL server:

```yaml
- name: "Deploy PostgreSQL."
  hosts: all
  become: true
  roles:
    - role: calopsys.databases.postgresql
      vars:
        calopsys_postgresql_version: "18"
        calopsys_postgresql_databases:
          - name: "app"
            owner: "app"
        calopsys_postgresql_users:
          - name: "app"
            password: "{{ vault_app_password }}"
```

## Role Variables

Each role has its own set of variables documented in the respective `REFERENCE.md` files.

- [PostgreSQL](roles/postgresql/REFERENCE.md)

## Development

### Testing
```bash
make test.sanity              # Run ansible-test sanity
make molecule                 # Run molecule tests for all roles
make molecule role=rolename   # Run molecule tests for a specific role
make test                     # Run lint, sanity, and molecule tests
```

Molecule tests use podman and include idempotency verification (runs the role twice to ensure no changes on second run).

### Building
```bash
make build
```

### Documentation
```bash
make docs
make docs role=rolename
```

## License

MIT License - see [LICENSE](LICENSE) for details.
