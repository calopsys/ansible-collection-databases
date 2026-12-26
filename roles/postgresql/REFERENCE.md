<!-- BEGIN_ANSIBLE_DOCS -->
# Ansible Role: calopsys.databases.postgresql
Version: 0.0.2
This role installs, manages and configures PostgreSQL on Debian systems, as a standalone server or as a repmgr cluster.

Tags: postgresql, database, repmgr, pgbackrest

## Requirements

| Platform | Versions |
| -------- | -------- |
| Debian | trixie |

## Role Arguments

### Entrypoint: main

Install and configure PostgreSQL on Debian systems, as a standalone server or as a repmgr cluster.

|Option|Description|Type|Required|Default|
|---|---|---|---|---|
| calopsys_postgresql_version | The PostgreSQL major version to install from the PGDG apt repository. | str | no | `18` |
| calopsys_postgresql_port | The TCP port of the PostgreSQL server. In repmgr mode, every node must use the same port. | int | no | `5432` |
| calopsys_postgresql_listen_addresses | The value of the PostgreSQL listen_addresses setting. In repmgr mode, the value must include the address of the node in calopsys_postgresql_repmgr_nodes. | str | no | `localhost` |
| calopsys_postgresql_config_template | Local path to the template of the PostgreSQL configuration file. The role deploys it to conf.d/calopsys.conf in the cluster configuration directory. The built-in template writes the port, listen_addresses, the archive settings, the replication settings and calopsys_postgresql_settings. | str | no | `postgresql.conf.j2` |
| calopsys_postgresql_settings | Additional PostgreSQL settings, as a dict of setting names and values. The built-in configuration template writes them last, so they override the settings of the role. | dict | no |  |
| calopsys_postgresql_restart_on_change | Restart PostgreSQL when a configuration change needs a restart (pending_restart in pg_settings). When false, the role only shows a warning, and skips the pgbackrest checks and the creation of databases that need a new locale. In repmgr mode, use serial or --limit for a rolling restart. | bool | no | `True` |
| calopsys_postgresql_hba_rules | The rules to add to pg_hba.conf. The role does not remove rules. The community.postgresql.postgresql_pg_hba module sorts the rules of the file, with the most specific address first. The order of the list has no effect. | list of dicts of `calopsys_postgresql_hba_rules` [options](#options-for-main--calopsys_postgresql_hba_rules) | no | `[]` |
| calopsys_postgresql_users | The PostgreSQL roles to create. In repmgr mode, the role creates them on the primary only. | list of dicts of `calopsys_postgresql_users` [options](#options-for-main--calopsys_postgresql_users) | no | `[]` |
| calopsys_postgresql_databases | The databases to create. In repmgr mode, the role creates them on the primary only. A database with an encoding or a locale uses template0. | list of dicts of `calopsys_postgresql_databases` [options](#options-for-main--calopsys_postgresql_databases) | no | `[]` |
| calopsys_postgresql_mode | The cluster mode. standalone installs a single server. repmgr adds streaming replication, repmgr and the pgmanage lifecycle script. It requires pgbackrest, and is for new clusters only. | str | no | `standalone` |
| calopsys_postgresql_pgbackrest_enabled | Install and configure pgbackrest, WAL archiving and the backup timers. The repmgr mode requires true. | bool | no | `False` |
| calopsys_postgresql_pgbackrest_stanza | The pgbackrest stanza name. Required when pgbackrest is enabled. Each standalone server or cluster must have its own stanza in a repository. | str | no |  |
| calopsys_postgresql_pgbackrest_config_template | Local path to the pgbackrest configuration template. | str | no | `pgbackrest.conf.j2` |
| calopsys_postgresql_pgbackrest_repo_type | The type of the pgbackrest repository. posix is a local or mounted directory. In repmgr mode, a posix repository must be shared storage that every node mounts, so that a standby can restore from the backups of the primary. | str | no | `s3` |
| calopsys_postgresql_pgbackrest_repo_path | The path of the repository, in the bucket for s3 or on the host for posix. | str | no | `/pgbackrest` |
| calopsys_postgresql_pgbackrest_s3_endpoint | The S3 endpoint. Required for the s3 repository type. | str | no |  |
| calopsys_postgresql_pgbackrest_s3_region | The S3 region. Required for the s3 repository type. | str | no |  |
| calopsys_postgresql_pgbackrest_s3_bucket | The S3 bucket. Required for the s3 repository type. | str | no |  |
| calopsys_postgresql_pgbackrest_s3_accesskey | The S3 access key. Required for the s3 repository type. | str | no |  |
| calopsys_postgresql_pgbackrest_s3_secretkey | The S3 secret key. Required for the s3 repository type. | str | no |  |
| calopsys_postgresql_pgbackrest_s3_uri_style | The S3 URI style. Most S3-compatible providers other than AWS need path. | str | no | `path` |
| calopsys_postgresql_pgbackrest_s3_verify_tls | Verify the TLS certificate of the S3 endpoint. | bool | no | `True` |
| calopsys_postgresql_pgbackrest_retention_full | The number of full backups to keep. | int | no | `4` |
| calopsys_postgresql_pgbackrest_process_max | The maximum number of pgbackrest processes for compression and transfer. | int | no | `2` |
| calopsys_postgresql_pgbackrest_options | Additional pgbackrest options for the global section, as a dict of option names and values. For example repo1-cipher-type and repo1-cipher-pass for an encrypted repository. | dict | no |  |
| calopsys_postgresql_pgbackrest_full_timer | The systemd OnCalendar value of the full backup timer. | str | no | `Sun 6:00:00` |
| calopsys_postgresql_pgbackrest_diff_timer | The systemd OnCalendar value of the differential backup timer. | str | no | `Mon..Sat 6:00:00` |
| calopsys_postgresql_pgbackrest_alert_enabled | Send an alert when a backup systemd unit fails. | bool | no | `False` |
| calopsys_postgresql_pgbackrest_alert_mattermost_webhook | The mattermost webhook URL to send alerts to. Required when alerts are enabled. | str | no |  |
| calopsys_postgresql_replication_archive_timeout | In repmgr mode, the archive_timeout setting, in seconds. | int | no | `300` |
| calopsys_postgresql_replication_wal_keep_size | In repmgr mode, the wal_keep_size setting. | str | no | `1GB` |
| calopsys_postgresql_replication_max_wal_senders | In repmgr mode, the max_wal_senders setting. | int | no | `10` |
| calopsys_postgresql_repmgr_nodes | The nodes of the repmgr cluster. Required in repmgr mode. Every name must be an inventory hostname that Ansible can reach, also when the node is not in the play. | list of dicts of `calopsys_postgresql_repmgr_nodes` [options](#options-for-main--calopsys_postgresql_repmgr_nodes) | no | `[]` |
| calopsys_postgresql_repmgr_user | The repmgr PostgreSQL role. It is also the replication role. | str | no | `repmgr` |
| calopsys_postgresql_repmgr_database | The database that holds the repmgr metadata. | str | no | `repmgr` |
| calopsys_postgresql_repmgr_password | The password of the repmgr role. Required in repmgr mode. | str | no |  |
| calopsys_postgresql_repmgr_config_template | Local path to the repmgr configuration template. | str | no | `repmgr.conf.j2` |
| calopsys_postgresql_repmgr_failover | In repmgr mode, the failover mode. manual does not run repmgrd. An operator promotes a standby with pgmanage. automatic runs repmgrd on each registered node for automatic failover. automatic requires at least 3 nodes in calopsys_postgresql_repmgr_nodes. A node with never_primary counts, because it votes. automatic also requires at least 2 nodes that can become primary. Clients must use a libpq multi-host connection with target_session_attrs=read-write. The role does no fencing and manages no virtual IP address. | str | no | `manual` |
| calopsys_postgresql_repmgr_ssh_hostkey_type | In repmgr mode, the type of the sshd host key that the postgres ssh client trusts. ecdsa makes the role replace the ECDSA host key with a P-384 key when needed, and restart sshd. ed25519 makes the role use the existing /etc/ssh/ssh_host_ed25519_key. The role never creates, replaces or deletes a host key, and never restarts sshd. ed25519 works with a host certificate, because the client pins the plain ssh-ed25519 algorithm. In both modes the postgres user key is ECDSA P-384, so sshd must accept ecdsa-sha2-nistp384 in PubkeyAcceptedAlgorithms. The value must be the same on all nodes. | str | no | `ecdsa` |
| calopsys_postgresql_repmgr_standby_wait_timeout | The time in seconds that pgmanage init-standby waits for the standby to stream. | int | no | `600` |
| calopsys_postgresql_pgmanage_path | In repmgr mode, the path of the pgmanage lifecycle script. | str | no | `/usr/local/sbin/pgmanage` |

#### Options for main > calopsys_postgresql_hba_rules

|Option|Description|Type|Required|Default|
|---|---|---|---|---|
| type | The connection type. | str | yes |  |
| databases | The comma-separated database names. | str | no | `all` |
| users | The comma-separated user names. | str | no | `all` |
| address | The client address in CIDR notation, or a host name. Not used for the local type. The default for a host type is samehost. | str | no |  |
| method | The authentication method. | str | yes |  |
| options | The authentication options, separated by spaces. | str | no |  |

#### Options for main > calopsys_postgresql_users

|Option|Description|Type|Required|Default|
|---|---|---|---|---|
| name | The name of the role. | str | yes |  |
| password | The password of the role. | str | no |  |
| role_attr_flags | The role attributes, separated by commas. | str | no | `LOGIN` |
| conn_limit | The maximum number of connections of the role. | int | no |  |
| expires | The expiry date of the password. | str | no |  |
| privs | The table privileges to grant on the public schema of a database. The role also gets these privileges by default on the tables that the owner of the database creates later. | list of dicts of `privs` [options](#options-for-main--calopsys_postgresql_users--privs) | no |  |

#### Options for main > calopsys_postgresql_users > privs

|Option|Description|Type|Required|Default|
|---|---|---|---|---|
| db | The database name. The database must have an owner in calopsys_postgresql_databases. | str | yes |  |
| privs | The privileges, separated by commas. For example SELECT,INSERT. | str | yes |  |

#### Options for main > calopsys_postgresql_databases

|Option|Description|Type|Required|Default|
|---|---|---|---|---|
| name | The name of the database. | str | yes |  |
| owner | The owner of the database. Define the owner in calopsys_postgresql_users. | str | no |  |
| encoding | The encoding of the database. | str | no |  |
| lc_collate | The collation locale of the database. The role generates the locale on the host. | str | no |  |
| lc_ctype | The character type locale of the database. The role generates the locale on the host. | str | no |  |
| extensions | The extensions to create in the database. The extension packages must be installed. | list of `str` | no |  |

#### Options for main > calopsys_postgresql_repmgr_nodes

|Option|Description|Type|Required|Default|
|---|---|---|---|---|
| name | The inventory hostname of the node. It is also the repmgr node name. | str | yes |  |
| address | The IP address or DNS name that the other nodes use to reach the node. The default is the name. A DNS name in pg_hba.conf needs a working reverse DNS for the client address. | str | no |  |
| node_id | The repmgr node id. Each node must have a unique id. Do not change it after the node is registered. | int | yes |  |
| never_primary | Prevent the node from becoming primary. pgmanage refuses init-primary and switchover on the node. | bool | no | `False` |

#### Choices for main > calopsys_postgresql_hba_rules > type

|Choice|
|---|
| local |
| host |
| hostssl |
| hostnossl |
| hostgssenc |
| hostnogssenc |

#### Choices for main > calopsys_postgresql_mode

|Choice|
|---|
| standalone |
| repmgr |

#### Choices for main > calopsys_postgresql_pgbackrest_repo_type

|Choice|
|---|
| s3 |
| posix |

#### Choices for main > calopsys_postgresql_pgbackrest_s3_uri_style

|Choice|
|---|
| host |
| path |

#### Choices for main > calopsys_postgresql_repmgr_failover

|Choice|
|---|
| manual |
| automatic |

#### Choices for main > calopsys_postgresql_repmgr_ssh_hostkey_type

|Choice|
|---|
| ecdsa |
| ed25519 |

## Dependencies

None.

## Example Playbook

```yaml
- hosts: all
  tasks:
    - name: Importing role: calopsys.databases.postgresql
      ansible.builtin.import_role:
        name: calopsys.databases.postgresql
      vars:
```

## License

MIT

## Author and Project Information

Calopsys @ Calopsys

Issues: [tracker](https://github.com/calopsys/ansible-collection-databases/issues)
<!-- END_ANSIBLE_DOCS -->
