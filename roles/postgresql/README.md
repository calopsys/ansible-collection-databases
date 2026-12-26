# PostgreSQL Role

This Ansible role installs and configures PostgreSQL on Debian systems. It installs the PGDG packages.
The role manages a standalone server or a repmgr cluster. It can set up backups with pgbackrest.

## Usage

### Basic Installation

```yaml
- name: "Deploy PostgreSQL."
  hosts: all
  become: true
  tasks:
    - name: "Install PostgreSQL"
      ansible.builtin.import_role:
        name: calopsys.databases.postgresql
      vars:
        calopsys_postgresql_version: "18"
        calopsys_postgresql_listen_addresses: "localhost,10.0.0.10"
        calopsys_postgresql_settings:
          max_connections: 200
          shared_buffers: "1GB"
        calopsys_postgresql_hba_rules:
          - type: "host"
            databases: "app"
            users: "app"
            address: "10.0.0.0/24"
            method: "scram-sha-256"
        calopsys_postgresql_users:
          - name: "app"
            password: "{{ vault_app_password }}"
          - name: "reader"
            password: "{{ vault_reader_password }}"
            privs:
              - db: "app"
                privs: "SELECT"
        calopsys_postgresql_databases:
          - name: "app"
            owner: "app"
            encoding: "UTF8"
            lc_collate: "en_US.UTF-8"
            lc_ctype: "en_US.UTF-8"
            extensions:
              - pg_trgm
```

### Backups with pgbackrest

The role installs pgbackrest and enables WAL archiving. It also creates the stanza and the backup timers.

```yaml
calopsys_postgresql_pgbackrest_enabled: true
calopsys_postgresql_pgbackrest_stanza: "db01"
calopsys_postgresql_pgbackrest_repo_type: "s3"
calopsys_postgresql_pgbackrest_repo_path: "/pgbackrest"
calopsys_postgresql_pgbackrest_s3_endpoint: "s3.example.com"
calopsys_postgresql_pgbackrest_s3_region: "eu-west-1"
calopsys_postgresql_pgbackrest_s3_bucket: "backups"
calopsys_postgresql_pgbackrest_s3_accesskey: "{{ vault_s3_accesskey }}"
calopsys_postgresql_pgbackrest_s3_secretkey: "{{ vault_s3_secretkey }}"
calopsys_postgresql_pgbackrest_retention_full: 4
```

Enable alerts to get a message when a backup unit fails:

```yaml
calopsys_postgresql_pgbackrest_alert_enabled: true
calopsys_postgresql_pgbackrest_alert_mattermost_webhook: "{{ vault_mattermost_webhook }}"
```

### repmgr cluster

The repmgr mode installs streaming replication and repmgr. It requires pgbackrest.
The mode is for new clusters only. Each node needs a unique `node_id`.

```yaml
- name: "Deploy a PostgreSQL cluster."
  hosts: postgresql
  become: true
  tasks:
    - name: "Install PostgreSQL"
      ansible.builtin.import_role:
        name: calopsys.databases.postgresql
      vars:
        calopsys_postgresql_mode: "repmgr"
        calopsys_postgresql_listen_addresses: "localhost,{{ ansible_facts['default_ipv4']['address'] }}"
        calopsys_postgresql_repmgr_password: "{{ vault_repmgr_password }}"
        calopsys_postgresql_repmgr_nodes:
          - name: "db01"
            address: "10.0.0.11"
            node_id: 1
          - name: "db02"
            address: "10.0.0.12"
            node_id: 2
          - name: "db03"
            address: "10.0.0.13"
            node_id: 3
            never_primary: true
        calopsys_postgresql_pgbackrest_enabled: true
        calopsys_postgresql_pgbackrest_stanza: "cluster01"
        calopsys_postgresql_pgbackrest_s3_endpoint: "s3.example.com"
        calopsys_postgresql_pgbackrest_s3_region: "eu-west-1"
        calopsys_postgresql_pgbackrest_s3_bucket: "backups"
        calopsys_postgresql_pgbackrest_s3_accesskey: "{{ vault_s3_accesskey }}"
        calopsys_postgresql_pgbackrest_s3_secretkey: "{{ vault_s3_secretkey }}"
```

The role reads the SSH keys of every node of `calopsys_postgresql_repmgr_nodes` through delegation. Ansible must reach every node.
A node authorizes the SSH user keys of the other nodes only when it runs after them. A new cluster, or a migration from Ed25519 keys, needs one full run without `serial` or `--limit`, or a second run, before a switchover.

The role uses an ECDSA P-384 key (`id_ecdsa`) for the `postgres` user and the hybrid post-quantum key exchanges `mlkem768x25519-sha256` and `sntrup761x25519-sha512` for the SSH between nodes.
The role removes the old Ed25519 key of the `postgres` user and the `postgres@` Ed25519 lines of `authorized_keys`.
`sshd` must accept `ecdsa-sha2-nistp384` in `PubkeyAcceptedAlgorithms`. The role checks this with `sshd -T` and fails otherwise.
In both host key modes, the role also fails when `sshd -T` allows neither `mlkem768x25519-sha256` nor `sntrup761x25519-sha512` in `KexAlgorithms`.
The variable `calopsys_postgresql_repmgr_ssh_hostkey_type` selects the host key type of the nodes: `ecdsa` (default) or `ed25519`. The value must be the same on all nodes. The role checks the value of the nodes in the run and the inventory value of the other nodes.

With `ecdsa`, the role checks and replaces the ECDSA host key of every node with a P-384 key before any node reads it. The role restarts `sshd` at once. With `serial` or `--limit`, the host keys are correct on every run.
Other SSH clients that stored the old ECDSA host key of the node show a host key warning. The Ansible controller is one of these clients.
The role fails when `sshd -T` does not list `/etc/ssh/ssh_host_ecdsa_key` or `ecdsa-sha2-nistp384` in `HostKeyAlgorithms`. The role also fails when the host key file is a symlink.

With `ed25519`, the role uses the existing `/etc/ssh/ssh_host_ed25519_key`. Use this value when another tool manages `sshd` or the host keys, for example with a host certificate.
The role never creates, replaces or deletes a host key. The role never restarts `sshd`.
The role fails when the `.pub` file is missing, or when `sshd -T` does not list `/etc/ssh/ssh_host_ed25519_key` or `ssh-ed25519` in `HostKeyAlgorithms`.
The `postgres` client pins the plain `ssh-ed25519` algorithm. A host certificate does not need a `@cert-authority` line, because the client checks the plain key in `known_hosts`.
NSA PP-26-4956 flags EdDSA. For this reason, `ecdsa` stays the default.

```yaml
        calopsys_postgresql_repmgr_ssh_hostkey_type: "ed25519"
```

A change that needs a restart restarts every node at once. To avoid this, add `serial: 1` to the play.
Alternatively, set `calopsys_postgresql_restart_on_change` to `false` and restart the nodes by hand.

#### Cluster lifecycle

The role does not create or change the cluster roles by itself. The administrator runs the `pgmanage` script on each node.

1. Run `pgmanage init-primary` on the first node.
2. Run `pgmanage init-standby --force` on each other node.
3. Run `pgmanage status` to see the state of the cluster.
4. Run `pgmanage switchover` on the node that becomes the new primary.
5. Run `pgmanage register` on a node after a change of its priority.

#### Automatic failover

By default, the cluster fails over by hand (`calopsys_postgresql_repmgr_failover: "manual"`). To let `repmgrd` promote a standby when the primary fails, set the variable to `automatic`.

```yaml
        calopsys_postgresql_repmgr_failover: "automatic"
```

The role checks these rules before it changes a node:

- `calopsys_postgresql_repmgr_nodes` holds at least 3 nodes. A node with `never_primary: true` counts, because it votes.
- At least 2 nodes can become primary.

The role makes these changes in automatic mode:

- It adds `failover=automatic`, the promote and follow commands, and `primary_visibility_consensus=true` to `repmgr.conf`.
- It adds `repmgr` to `shared_preload_libraries`. This change needs one restart of PostgreSQL.
- It configures the `repmgrd@<version>-main` systemd unit with a drop-in. The role starts the unit only on a node that is registered in repmgr.

`repmgrd` starts after `pgmanage init-primary` or `pgmanage init-standby` registers the node. Both commands stop `repmgrd` on the local node before they start.
`pgmanage switchover` still works, because repmgr pauses `repmgrd` during a switchover.
After a failover, the administrator must stop PostgreSQL on the old primary first. Then the administrator must run `pgmanage init-standby --force` on it. The command refuses to run while two primaries are active.
The role refuses to start a stopped old primary when another node is primary. The run fails with a message that names `pgmanage init-standby --force`.
A reboot still starts PostgreSQL on that node, because the unit is enabled. The role gives no protection at boot. The administrator must stop and rebuild the old primary before it reboots or gets traffic.
When the role restarts PostgreSQL in automatic mode, it pauses `repmgrd` on the cluster during the restart (`repmgr service pause` and `repmgr service unpause`). Use `serial: 1` to restart one node at a time.
A custom `calopsys_postgresql_config_template` must add `repmgr` to `shared_preload_libraries` itself. When `calopsys_postgresql_restart_on_change` is `false`, the administrator must restart PostgreSQL before `repmgrd` can start.
A change of `repmgr.conf` reloads `repmgrd`. The `failover` value must be the same on all nodes. The role checks the value of the nodes in the run and the inventory value of the other nodes.
When the administrator sets the variable back to `manual`, the role stops and masks `repmgrd`.

The role has these limits:

- The role does no fencing. A restarted old primary starts as a primary again. The administrator must check and rebuild this node before it gets traffic.
- The role does not manage a virtual IP address.

The client must find the primary by itself. Use a connection string with all nodes and require a writable server.

```text
host=db01,db02,db03 port=5432 target_session_attrs=read-write
```

A Django application sets the same option in `DATABASES`:

```python
DATABASES = {
    "default": {
        "ENGINE": "django.db.backends.postgresql",
        "NAME": "app",
        "HOST": "db01,db02,db03",
        "PORT": "5432",
        "OPTIONS": {"target_session_attrs": "read-write"},
    }
}
```

When the application cannot set `OPTIONS`, set the libpq environment variable `PGTARGETSESSIONATTRS=read-write`.

A JDBC application uses this URL:

```text
jdbc:postgresql://db01:5432,db02:5432,db03:5432/app?targetServerType=primary
```

## Check mode

Check mode (`--check`) works on a host where the role ran once.
On a new host, check mode fails, because the packages, the service and the server do not exist yet.

## Variables

See `REFERENCE.md` for complete variable documentation.

## Testing

Run molecule tests:
```bash
make molecule role=postgresql
```
